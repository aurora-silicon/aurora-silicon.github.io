---
title: Support records
description: How Aurora Silicon records support per machine, feature, and tested software revision.
---

Support is recorded **per machine and per feature**, rather than inferred from a chip generation. A successful result on one Mac does not automatically apply to another Mac with the same chip.

## What a support record needs

| Detail | Why it matters |
| --- | --- |
| Exact Mac model and device ID | Identifies the board and device configuration tested. |
| Operating system and software revision | Makes the result traceable to a particular build. |
| Feature tested | Separates boot, display, input, storage, and networking results. |
| Test method and logs | Helps another contributor reproduce the observation. |
| Limitations | Records partial behavior and known failures. |

## Reading a result

- **Working:** The reported feature worked in the recorded test, within its documented limits.
- **Partial:** Some behavior worked, but there are recorded restrictions or failures.
- **Not working:** The feature was tested and failed in the recorded conditions.
- **Untested:** There is no recorded test. This means unknown.

The device page groups features by the hardware in each Mac. Its current support snapshot uses **Working**, **Partial**, **Untested**, **Not working**, and **Not recorded**. **Untested** means the hardware is described in the kernel but nobody has run it on that Mac yet. Where only an earlier development report is available, it shows **Reported**.

Each Mac also shows whether the Aurora installer has been tested on it: **Installer tested** or **Installer untested**. **Installer untested** means this site has no confirmed installer test for that Mac. Linux may still boot there, and someone may already have used the installer on one.

Open a feature pill for any restrictions and earlier dated reports. Historical results describe their named software revisions and may differ from the current status.

:::note[Device reports]
Use the [device page](/devices/) to find your Mac’s report. Check its software revision and known issues before installing.
:::

## Reporting a test

Hardware support status and historical reports are tracked in [aurora-silicon/hardware-validation](https://github.com/aurora-silicon/hardware-validation). Follow its [contributing guide](https://github.com/aurora-silicon/hardware-validation/blob/main/CONTRIBUTING.md) or the relevant repository’s issue template, and include the exact device, revision, steps, expected result, actual result, and logs. Clearly separate observed behavior from assumptions.

Read the [contributor guide](/docs/contributing/) and [project policies](/docs/policies/) before sharing a report.
