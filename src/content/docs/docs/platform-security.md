---
title: Platform Security
description: How Aurora implements secure interfaces (Secure Boot, Attestation, etc)
---

Usually on Linux devices you'd have TPM which handles security, but Apple Silicon employs something custom - the Secure Enclave. Secure Enclave is separate and isolated from the AP (Application Processor), and the two talk through a single mailbox.

Fortunately for us, understanding the Secure Enclave led to many realizations about how exactly we can use it to implement measures like Secure Boot on Apple Silicon devices. There are places where it diverges, but all in all, this works:

- **Secure Boot:** It works and is close to standard UEFI 2.10. There are some gaps, such as there is no LVFS `dbx` and `fwupd` right now, but they will be added.
- **Measured Boot:** It is based on SEP CSR, uses Apple's Secure Enclave hardware latch (`sealedHashes`) + Apple factory DAK remote attestation. It provides hardware-backed evidence for a verifier that understands the Apple certificate chain, attestation record format and Aurora's measured-boot references. This is not a standard TCG TPM 2.0 quote; tools that expect one need a SEP-aware verifier.

Note: Apple Silicon uses DARTs (Device Address Resolution Tables) for IOMMU functionality. That is relevant to security requirements such as DMA isolation.

## Prior Art

You have Standard UEFI Secure Boot, which prevents bad code from executing. Every stage verifies next one and refuses to run if the signature doesn't check out.

1. **Hardware Root of Trust:** CPU ROM verifies SPI flash firmware (Intel Boot Guard / AMD PSB).
2. **Tamper-Resistant Key Store:** Authenticated UEFI NVRAM holds `PK` (Platform Key) -> `KEK` (Key Exchange Key) -> `db` (allowed certs/hashes) and `dbx` (revoked certs/hashes).
3. **PE/COFF Authenticode:** Firmware verifies each EFI binary against `db` and rejects anything in `dbx`.
4. **Linux Chain:** Usually Microsoft-signed `shim` (with SBAT revocation and `MOK`) -> GRUB or `systemd-boot` UKI -> Linux with `lockdown=integrity` and signed kernel modules.

And then there is Measured Boot, which proves what ran.

Instead of blocking execution, a measured-boot implementation hashes components before running them, extends hardware-protected Platform Configuration Registers (PCRs), and records the corresponding events in a log. The log is ordinary data, not itself tamper-proof: a verifier replays it and checks the result against signed PCR values.

1. **Hash Chain (PCRs):** `PCR_new = SHA256(PCR_old || measurement)` for the SHA-256 PCR bank. Static PC boot PCRs cannot be reset arbitrarily by normal OS software. Other PCRs may allow resets according to their attributes and locality rules, including `TPM2_PCR_Reset` or a dynamic root-of-trust sequence. See the [TCG TPM 2.0 architecture specification](https://trustedcomputinggroup.org/wp-content/uploads/Trusted-Platform-Module-2.0-Library-Part-1-Architecture_Version-185_pub.pdf).
2. **TCG PC Client Specification:** Firmware measures itself (0–1), EFI applications (4), GPT and boot transitions (5), and Secure Boot policy and signing authority (7), and records the corresponding events through `EFI_TCG2_PROTOCOL`, including separators and the event-log format identifier.
3. **Linux userspace conventions:** Examples include kernel initrd (9), IMA runtime measurements (10), `systemd-stub` UKI sections (11), externally supplied command line and credentials (12), and shim's MOK state (14). PCR 15 can include system identity or other deployment-specific measurements; it is not universally a LUKS root-key register. See [systemd-stub's PCR documentation](https://www.freedesktop.org/software/systemd/man/257/systemd-stub.html). These TPM conventions are not a claim that SEP CSR exposes the same PCR interface.

What does it give? Local disk unlock (`systemd-cryptenroll` / `systemd-pcrlock`) and remote quotes (`TPM2_Quote` signed by a manufacturer EK-endorsed AK).

## TPM does not exist on Apple Silicon, but

We have the Secure Enclave. We can repurpose it to implement similar security features, given the primitives exist.

Let's look at what our boot chain roughly looks like:

1. Apple BootROM - hardware verifies system firmware and latches TBPM in SEP.
2. iBoot LLB (system firmware) - verifies stage 2 firmware in the APFS stub.
3. iBoot Stage 2 (OS firmware) - verifies the Aura Stage 1 via SEP `LocalPolicy`.
4. Aura Stage 1 verifies Aura Stage 2 that sits in EFI partition + U-Boot's embedded UEFI key seed (`PK/KEK/db`), which verifies a `systemd-stub` signed UKI and locks down Linux.

We have a pretty solid chain of trust here, but it falls apart when you think about _who_ can modify Aura Stage 1. Then it all falls apart. To verify Stage 1 itself, we can ask SEP nicely about the `LocalPolicy` quote and it'll give us the signature.

In fact, we can get attestation quotes from the Secure Enclave for `LocalPolicy` + custom measured `sealedHashes` (equivalent of TPM PCRs) and verify them against Apple's root CA. This is also how we implement Measured Boot on Apple Silicon.

Fortunately, SEP has primitives for most of the things we need. SEP CSR which we found in Apple's Private Cloud Compute isn't really used by macOS typically. macOS' kernelcache is verified by iBoot Stage 2. In our case, we need to locally-sign our own boot object and verify further custom stages with SEP.

SEP has all the other standard stuff too: sealing/unsealing keys, secrets that are locked to certain `sealedHashes` (PCRs).

These primitives provide SEP-backed alternatives to some TPM use cases, but they are not a one-to-one implementation of TPM 2.0. Aurora's published kernel provides the non-standard `/dev/sep-attest` interface for SEP hardware evidence. Native TPM2 quotes and a general-purpose SEP-backed `/dev/tpm0` are not claimed as shipped capabilities here; TPM-compatible interfaces require separate implementation and release verification.

## Fundamental limitations

SEP CSR mechanism is similar to PCRs but it still does not have all the primitives. There are 10 slots for example to us, and 1 extra slot that is used by firmware itself. We can, use just 1 and leave 9 other available for application PCR registers.

But the issue is we can only lock secrets to the whole `sealedHashes` array - not just certain indices like TPM can. So for example the boot gets measured, and some secret is locked to the whole array, it will be fine until some application makes use of PCRs. It is still useful for FDE because its unlock happens once at boot & we lock the measured boot CSR slot in Aura Stage 2, but it is not as flexible. There also isn't a programmable policy engine. We can only make it so a secret is locked to `sealedHashes` or not.

This describes SEP CSR policy primitives, not every SEP-backed key API. The published Linux [`trusted.source=applesep` documentation](https://github.com/aurora-silicon/linux/blob/9a13b0f009c125d7077fddde33f5e1a4610bc32a/Documentation/security/keys/apple-sep.rst) explicitly says that the generic trusted-key source does not implement PCR binding, a password requirement, or user presence, and that unsealed plaintext is present in kernel memory. SEP-backed disk-unlock integrations have their own policy and recovery requirements; keep a separate recovery passphrase.

TPM2 quotes have a standard record format, but SEP uses Apple-specific ASN.1 attestation records. Rather than synthesizing a TPM2 quote or parsing those records in the kernel, we expose the original hardware evidence through `/dev/sep-attest` and verify it in userspace.

One good thing is that quotes include the whole `sealedHashes` array, so we can verify just the boot chain measurements and ignore application PCRs if they were used.

## The `/dev/sep-attest` interface

Aurora exposes a dedicated, read-only attestation character device rather than translating Apple's attestation records into a TPM2 quote. The public kernel ABI is defined in [`include/uapi/linux/apple_sep_attest.h`](https://github.com/aurora-silicon/linux/blob/9a13b0f009c125d7077fddde33f5e1a4610bc32a/include/uapi/linux/apple_sep_attest.h) (ABI version 1, little-endian fields). The driver creates the device with mode `0600` and requires administrator capability both when opening it and for each ioctl.

| ioctl | Purpose |
| --- | --- |
| `ATTEST_INFO_CMD` | Reports ABI version, SEP service readiness, machine-reference-key availability, whether the boot handoff exists, CSR lock state, measured-boot-log length, CSR slot UUID, flags and SHA-384 digest. These fields describe available evidence; they are not themselves a signed attestation. |
| `ATTEST_OSKA_DAK_CMD` | Requests the raw DAK-backed attestation of the driver's cached machine reference key using a caller-provided fresh challenge of 16–32 bytes. Userspace supplies a nonce and output buffer, not a private key or arbitrary attestation request. |
| `ATTEST_PNON_RO_CMD` | Retrieves permitted read-only LocalPolicy-related records, including the Owner Identity Certificate (OIC) and booted LocalPolicy. It accepts only the allowlisted selectors, not arbitrary commands or policy modifications. |
| `ATTEST_MBL_READ_CMD` | Reads the measured-boot log from the recorded boot handoff at a caller-specified byte offset, returning the number of bytes copied; zero bytes at the end of the log. |

The DAK and PNON operations return the original firmware records for verification in userspace. The caller supplies an output buffer and its capacity; the ABI returns the actual length or an error. There is no TPM command passthrough, generic signing API or private-key export in this interface. A missing handoff, unavailable SEP service, rejected challenge or failed request is not successful attestation.

For remote verification, use a fresh verifier-issued nonce, validate the Apple certification chain against trusted pinned roots, and check the expected machine and boot measurements against independently approved reference values. A measured-boot log alone is not proof: the verifier must validate its relationship to the signed hardware evidence and reject missing or mismatched measurements. The [Aurora attestation reference verifier](https://github.com/aurora-silicon/aurora-platform/tree/main/attestation) documents the supported SEP CSR and CoRIM profiles, and the [kernel implementation](https://github.com/aurora-silicon/linux/blob/9a13b0f009c125d7077fddde33f5e1a4610bc32a/drivers/soc/apple/attest.rs) documents the exact ABI behavior.

Availability depends on the kernel, SEP firmware and successful boot handoff. The reference verifier is an opt-in development integration and does not establish game entitlement or universal anti-cheat support. Attestation records can identify a device; share raw blobs only with an intended trusted verifier, not in public diagnostic reports.

## Attestation trust model

The SEP-aware verifier treats the Linux client and its transmitted logs as untrusted inputs. The hardware's DAK-backed evidence authenticates the relevant measurements and fresh challenge; the verifier must independently validate that evidence and bind the accompanying policy and measured-boot log to it.

```text
Trusted verifier                            Mac being checked
  pinned Apple roots                       Apple boot chain
  approved release measurements                   |
  expected machine identity                SEP hardware + DAK
              |                                    |
              |------ fresh, single-use nonce ---->|
              |                                    |
              |<----- signed attestation ----------|
              |<----- LocalPolicy + boot log -------|
              |
  Validate certification chain and nonce
  Match machine and approved boot measurements
  Validate policy and log against signed evidence
  Missing or mismatched evidence -> no approval
```

The nonce prevents replay when the verifier issues unpredictable challenges and consumes them once. The certification chain and independently pinned reference values establish what the verifier is willing to trust, not what the client claims. A result only covers the evidence and policy checked by that profile; it does not establish the absence of all runtime compromise, DMA isolation, or entitlement to an anti-cheat service.

See the [Stage 1 SEP DAK verifier and threat model](https://github.com/aurora-silicon/aurora-platform/blob/db67f0f98d17b2e26beeca008a277bd49693c23c/attestation/sep_stage1/README.md) and the [opt-in SEP CSR/CoRIM reference service](https://github.com/aurora-silicon/aurora-platform/blob/db67f0f98d17b2e26beeca008a277bd49693c23c/attestation/README.md). The reference service is not a claim of production fleet enrollment or universal platform certification.

## What ships today

1. **Boot Chain and UKIs:** support for a verified boot chain with enforcement enabled, `systemd-stub` signed UKIs, `aurora.vendorfw` hash pin + `aurora-dma-audit`. By default during beta testing, Secure Boot is off while Measured Boot remains on. On a future stable version, Secure Boot will be on by default.
2. **SEP driver and Touch ID:** `apple_sep` kernel driver, in-enclave Touch ID exposed via `fprintd`.
3. **SEP FDE and Hardware Keys:** Linux `trusted.source=applesep`, `aurora-sep-cryptenroll` (auto-unlock), `aurora-sep-fde` (FileVault-model multi-user FDE), OpenSSH `ecdsa-sk` (libaurora-sep-sk.so), and virtual CTAP 2.1 FIDO2/Passkeys (`aurora-fidod`) with SEP-enforced Touch ID ACLs.
4. **SEP CSR and Remote Attestation:** Stage 2 supports SEP CSR ratchet-lock (`flags=0x06`) when the device and boot handoff support it. The published kernel exposes `/dev/sep-attest`; the `oska(DAK)` verifier and CoRIM reference service are opt-in integrations. Verify the actual CSR lock state rather than assuming it for every boot or model. See [Aura's published Stage 2 source](https://github.com/aurora-silicon/aura/blob/v1.0.0b23.1/src/sep_csr.c) for the handoff policy.
