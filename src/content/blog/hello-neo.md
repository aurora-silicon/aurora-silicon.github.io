---
title: Hello World, Hello Neo ft. Linux
description: An alpha release of Linux on MacBook Neo, built by the Aurora Silicon and Omarchy Mac teams.
date: 2026-10-19
authors: [Dj, Ryan Murray]
---

We're proud to share an alpha release of Linux support for MacBook Neo, built by the Aurora Silicon and Omarchy Mac teams. Even at the alpha stage, we're aiming for a polished experience across Neo's hardware. Here's what you can use today.

- Full-featured display controller with support for an external display up to 4K at 60 Hz.
- Vulkan 1.4 and OpenGL 4.6 drivers for games and everyday apps. Both pass their conformance test suites and have yet to receive formal certification.
- Speakers protected by our speakerguardd safety daemon, a high-quality microphone array and a low-power microphone for developers, the webcam (ISP), and a 3.5 mm audio jack with support for Apple's EarPods remote.
- Wi-Fi and Bluetooth via a full-MAC MediaTek driver. Neo is the first Apple Silicon Mac with MediaTek radios.
- Touch ID (on models that have it), and yes, it works alongside macOS.
- USB 3 and USB 2 support, including hotplug and platform quirk handling.
- Hardware video decoding via AVD.
- Deep sleep at about 0.05 W, down from about 1.4 W with `s2idle`.

Beyond Neo, for every Mac we support:

- Native 4 KiB userspace processes on a 16 KiB kernel without `muvm`, including on the M1 and M2 series.
- Hardware TSO and Apple's x86 flag extensions (APFLG) for faster x86 emulation in FEX (through Aura on M4 and later).

A huge thank-you to the Asahi team and its contributors for all the incredible work our project builds on. We credit that work throughout the project.

Omarchy is the flagship experience on Neo, and we can't thank David and the Omarchy team[^omacom] enough for supporting us with tokens and hardware.

Our team has put a huge amount of work into bringing up new, undocumented hardware from scratch. We're stoked to share the result with you.

This is only the beginning. We want every Mac to run the operating system of your choice, with full hardware support and an experience that surpasses macOS wherever possible. That includes better gaming on Apple Silicon. Want to try it right away? Grab the installer from the [download page](/docs/download/). Otherwise, keep reading. You're in for a whole lot of fun!

## Once upon a time...

Funny enough, before we began work on Neo, we were porting NT (the Windows kernel) to Apple Silicon under the Aurora Silicon project. That's a story for another day, complete with provenance and attribution. We knew we'd eventually tackle new Macs, and the chance came sooner than expected. Ryan[^ryan] got his hands on a MacBook Neo thanks to a Marketplace deal and started poking around with m1n1, building on Yureka's foundational work[^yuka]. Yureka wrote the initial T8140 support that landed upstream in [m1n1 #572](https://github.com/AsahiLinux/m1n1/pull/572), and a build from that tree was our Stage 1 for most of the bring-up. We had one core working, no WFI, and no USB beyond DebugUSB/KIS for the proxy. USB on Neo was a _pain_.

But anything is possible!

![Neo first m1n1](/blog/macbook-neo/neo_first_m1n1.webp)

We expected smooth sailing from there. With the proxy, we could iterate quickly and even load the kernel over USB. That's how it goes for most subsystems once you have some idea of what you're doing or the will to just figure it out. All of us came in without prior knowledge of the platform. m1n1 proxy + `macvdmtool` go _brrr_!

## But, it's Apple!

We ran into some quirks bringing up the secondary cores, especially around WFI. The secondary cores lost their state on wake. Yureka has since written up the [same quirk on M4](https://yuka.dev/blog-2026-10-02-linux-m4.html).

After a couple of iterations (and days), Ryan got both SMP and NVMe stable in Linux. New NVMe quirks made resetting the controller more complex. A clean reset is essential when handing it off between boot stages.

![Linux Neo](/blog/macbook-neo/image.png)

To get closer to hardware parity, we needed to trace macOS. Newer Macs have enforced SPTM since macOS 15, which makes running macOS as an m1n1 hypervisor guest _really_ difficult. We built our own SPTM emulator, using Cody Ho's work as a reference[^cody]. It was a lot of work, but Ryan got macOS to reach userspace under the hypervisor. With a few more fixes, Dj[^dj] got the GUI to boot and could trace the GPU. Every IOMMU mapping goes through SPTM, so getting that piece right really mattered.

Liam[^liam] handled SMC and trackpad quirks, including unexpected differences in their formats. Eryk[^eryk] helped with both and did the early SMC thermal guard work for cpufreq, which Ryan then finished. Liam also did a lot of the early audio work (more on that below). Miguel (Ace)[^ace] brought up the MediaTek radios in our public tree, from the PCIe bootstrap through Bluetooth support.

Wi-Fi was a proper team effort. Ryan wrote the driver, and Eryk, who already had his own MT7932 driver going before he joined us, brought that experience to the many hours he spent cleaning it up and validating it for the public tree. He also got the Omarchy Mac installer working on Neo. Satya (satchlj)[^satchlj] fixed G17P GL bugs and made m1n1 read from the SSD faster. We've had help from the community as well, with Bartosz (niteria)[^niteria] fixing s2idle timekeeping on Neo (and getting NixOS running on it), and iconidentify's AVD fixes[^iconidentify] feeding into the video decoder we ship.

Onto Dj for the GPU fun, since going from zero to Vulkan is not an easy path!

Dj here! While Ryan was working on that, I got my hands on a Neo, brought up GPU compute, and wired it into the Vulkan driver.

Rendering was a PITA. Apple changed the rendering scheduler on the A18 Pro GPU, which we later found was a smaller version of the M4 Pro and Max GPU. Compute still worked much like it did on M3 and M4, and even on M1 and M2. After a lot of trial and error tracing macOS, I finally rendered the first triangle using Vulkan on Neo.

![Neo Triangle](/blog/macbook-neo/image-1.png)

The color palette could use some work.

My first goal was to get just enough of the GPU working to render GNOME. That should be simple, right?

It wasn't. But we got there.

![GNOME + Firefox](/blog/macbook-neo/image-3.png)

Yeah, it's an offscreen render. We were still bringing up the display coprocessor (DCP). There were a few bugs at first, but we worked them out.

## GPU was pain but fun

At a high level, GPUs run two kinds of jobs: rendering and compute. Both can be submitted asynchronously, and on Apple GPUs they go to different kinds of firmware queues. We never talk to the GPU directly, only through its firmware.

At this point I knew the kernel driver would have to change significantly. Getting basic rendering to work was one thing. We needed a whole new path for render submissions and had to make it work asynchronously alongside compute, which still used the classic M1 and M2 queues.

Compute on Neo was the simpler half because it resembled what the Asahi GPU driver already does. The structures and ABI had still changed. We were working with much newer firmware on Neo (26.6.2) than on M1 (13.5). A lot of the Asahi driver's design still applies to the newer AGX generation, including memory management. The work submission interface and what runs on the GPU have changed significantly.

Things get simpler with M5 and M6 GPUs, which are entirely on the new architecture for both compute and rendering work (the "SKSM queues", as Apple calls them).

The firmware itself changed a lot too, of course. Previously there was a single mailbox, but on A18 Pro it is split in two, `gfx` and `gfx1`. The primary takes all of our submissions and control messages. We set up the secondary at boot, and from then on we only read events and traces back from it. Whatever else it does inside the firmware hasn't mattered to us yet.

M1 and M2 use AGX2. M3 through M6 use AGX3, with a new variant each generation starting with M5. M3, M4, and A18 Pro use AGX3b. M5 uses AGX3c, and M6 uses AGX3d. The differences go well beyond adding new instructions.

The AGX3 instruction set packs instructions differently enough that I had to write a whole new compiler backend in Mesa. Command streams and launch programs changed too. The userspace GPU drivers were a huge undertaking. I wouldn't wish hand-writing this on anyone, but if you really must, go ahead. My best wishes are with you.

The encoding is much bigger. AGX2 has 136 instruction forms, 2–10 bytes long. AGX3b has 333 forms, 2–20 bytes long. AGX3c has 404 forms (!), up to 22 bytes long.

For example, `iadd` is 8 bytes on AGX2 with a 6-bit opcode and 10 bytes on AGX3b with an 11-bit opcode. On M5 (AGX3c) it splits into `iadd32` and `iadd64`, each 12 bytes long, with the opcode spread across four bit fields.

Furthermore, on AGX2 `wait` was its own instruction, with 2 scoreboard slots. AGX3b puts a 6-bit wait mask inside _every instruction_, and AGX3c has 8 such slots. Instruction scheduling and load latency now work in a completely different way.

The shader cores were significantly reworked too, around what Apple calls Dynamic Caching: on-chip memory for registers is allocated as shaders run, so register usage no longer decides how many threads fit on a core the way it did on M1.

For the kernel driver, it took a long, long time to get this right. I had to keep pointing agents at the right thing to profile. Once we could see where the driver was spending its time, it was usually easier to optimize.

Once we knew how to drive the GPU, the hard part was squeezing out more performance. Some power and state control commands need particular values in the right order, or you'll be scratching your head over poor performance. This is where AGX tracing under the m1n1 hypervisor came in handy. I booted BaseSystem with just SSH and traced Metal workloads in isolation. That kept macOS desktop rendering out of the traces and made them easier to read.

If you've worked on low-level systems and tried to squeeze out every bit of performance, you know how much focus it takes. Agents can be good at this, but on bigger projects they can easily end up chasing the wrong thing.

Breaking the work into small problems with clear constraints helped. I still had to stay involved, make decisions, and catch wrong turns. At one point, for instance, the GPU was cycling power between submissions because the power management commands in the macOS traces had been misread.

I bet on Vulkan 1.4 first because Zink could give us OpenGL on top of it, once we patched a few bugs. Meanwhile, Miguel did much of the groundwork for native OpenGL, getting us to 3.3.

After roughly six weeks, Borealis supported Vulkan 1.4 and matched macOS in our raw GPU benchmarks[^gpubench]. Compiler optimization is still a long-term effort. Once we hit a 100% pass rate on the Vulkan 1.4 conformance test suite (CTS), the Gallium work came together quickly. We got OpenGL 4.6 working in a few hours. Further testing turned up browser bugs the OpenGL suite missed, and I fixed all the ones I could find. The Vulkan 1.4 suite alone had 3.2 million tests!

Relying on Zink early on also turned up a few Zink bugs. For example, the [Three.js WebGL clipping demo](https://threejs.org/examples/webgl_clipping.html) crashed the GPU in Chromium when it ran through Zink, but not when Chromium used its Vulkan backend directly. (Our native Gallium driver had already been fixed separately.)

## Security, security

That's what Apple is known for, and we have to say, they do a great job at it. But they make OUR job harder :D

We have SPTM, the Secure Page Table Monitor, resident at GL2. It owns every page table on the system, for the CPU and the IOMMUs (DARTs) alike, so XNU can only change a mapping by asking it. That's an additional layer of security (after all, it's all layers...) such that an XNU kernel escalation is not enough to take over everything. And then you have the Secure Kernel (which Apple calls cL4) at GL1 and its exclave services (basically, userspace of the Secure Kernel) that are like applets handling different parts, such as the camera indicator light. Neo has no hardware indicator for it, so it must be drawn on screen, securely, isolated even from XNU.

Making all of this run alongside our SPTM emulator was the hard part. We needed the mic and webcam to work in macOS under the hypervisor so we could trace them. I'll let Ryan take this one. It was his rabbit hole.

Ryan here! Getting macOS to userspace under the HV was only half of it. As soon as you open the camera or play a sound, macOS stops talking to the hardware directly and asks an exclave to do it instead. With an emulated SPTM and no Secure Kernel, nothing answers. No webcam, no mic, no light sensor, not even the speakers. The AOP (the always-on co-processor that owns all of audio) is powered on through a secure mailbox, and without an exclave macOS never sees a single audio device.

Liam was the first to pin this down for audio. He found that the AOP announces its audio endpoints and the exclave turns them on. Working from my hypervisor traces and research, he got the first tones out of the speakers and the 3.5 mm jack straight from m1n1 and got the mic recording too. That proved we could drive the hardware without macOS, and the Linux audio drivers grew from there. The high-quality mic array turned out to be a regular AOP audio device (`hpai`) alongside the speakers. The exclave guards its DMA channel.

So the HV had to host the Secure Kernel too. That meant bringing up cL4 and ExclaveOS inside m1n1's HV next to the SPTM emulator, and keeping it alive while XNU booted. The secure scheduler deadlocked because we dropped a lock at the wrong time, and opening About This Mac crashed the kernel because our emulator only had room for 32 GPU address spaces and the desktop was already using 30. Hundreds of runs later, macOS finally reported AllExclavesBooted under our HV.

Along the way Dj and I decided we weren't going to run Linux on top of any of this. Instead, we'd trace what the Secure Kernel and its exclaves actually do to the hardware and write that as normal Linux drivers. Raw boot has no exclaves at all, so if we could see the writes, we could do them ourselves.

The webcam's secure side was small. It uses a fixed set of register writes and a watchdog that needs petting 30 times a second. macOS pets it while the camera indicator is healthy. On Linux, the ISP driver handles the watchdog. The ambient light sensor needs an 80-byte calibration message through the AOP's secure mailbox before it reports anything. We captured it once from macOS, and Linux sends the same bytes every boot.

This was the first still with no macOS in the picture at all, straight from m1n1. That's my Logitech BRIO in the corner, which spent a lot of the bring-up watching the Neo's screen for me.

![First ISP still on raw m1n1](/blog/macbook-neo/neo_first_isp.jpg)

About a week after we made that call, all of it was working on Linux, with the webcam running at 30 fps.

One of my favorite moments of the whole bring-up was staring at a black screen on the Neo under m1n1 and watching the little camera dot pop up in the top right corner. That's the exclave drawing it itself, straight into a secure layer of the display pipe. On Linux there's no exclave to draw it by design. Staring at black screens and a KIS DebugUSB serial log is good fun, as most of the Linux on Apple Silicon community will likely agree.

Speakers needed their own bit of care. On the MacBooks Asahi supports, the amps report back the voltage and current going into each speaker, and speakersafetyd uses those V/I sense lines to keep an eye on how hot the voice coils are getting. Neo's amps (a fixed-gain MAX98360A per channel) don't have those lines at all. macOS gets away with it by running a model on the CPU instead, working out how hot the coils should be from what it's sending them.

So we wrote [speakerguardd](https://github.com/aurora-silicon/speakerguardd), our own speaker protection daemon for Linux. It reads back the exact audio the amps receive and runs it through a thermal model of the coil and magnet, turning the volume down before anything gets too hot. The constants come from Neo's own speaker tuning, read through Apple's public AudioUnit API. It uses the same interlock as speakersafetyd. The kernel limits the speakers to 20 dB below full scale until the daemon is running and restores that limit within 250 ms if it stops. And for the record, my test song through all of this was “La La Land” by Bryce Vine (ft. YG).

speakerguardd v2 is already on its way. It's a clean-room take on how macOS protects its speakers, covering all three of Apple's protection models. Every safety value comes from the Mac it runs on, read at install from its device tree, factory calibration and tuning, so we can't go past Apple's limits and we don't redistribute any of Apple's work. If the daemon dies, the kernel pulls the speakers within milliseconds. It goes live on every Mac at once, as soon as testing and validation are complete.

<video src="/blog/macbook-neo/neo_speaker_demo.mp4" poster="/blog/macbook-neo/neo_speaker_demo_poster.webp" controls playsinline preload="metadata" width="960" height="600"></video>

Back over to Dj for the fun stuff!

## Gaming, duh

OK, Neo has amazing Vulkan drivers (you're welcome), but can it run games!?

Yes, it can. Neo's GPU barely matches M1 in raw performance. We squeezed as much out of it as we could in the time we had, and it works pretty darn well.

Native games using Vulkan or OpenGL run great.

![Minecraft on Neo](/blog/macbook-neo/image-4.webp)

Windows games would usually run under Wine and FEX, with `muvm` providing 4 KiB pages. That's a recipe for disaster on a device like Neo! Running a VM on 8 GB of RAM is crippling. Sure enough, Portal 2 ran like crap.

I looked into it. Rosetta on macOS already supports 4 KiB pages for apps, so the hardware can clearly do it. The kernel needs 16 KiB pages for hardware interfaces like the GPU. What if userspace could use 4 KiB pages on the same kernel?

Linux normally uses a single page size that you pick at build time. So we set out to add what I called a “mixed userspace ABI.” A 16 KiB kernel should be able to run both 16 KiB and 4 KiB userspace processes if the hardware permits. That breaks a lot of assumptions in the kernel. We used AI to iterate on the patches and help test and review them. We also added AArch32 support and made the patches work with 64 KiB kernels, which can run userspace processes with 64, 16, or 4 KiB pages. We plan to upstream this work. For now, it's an experimental kernel option (`CONFIG_ARM64_USER4K_EXPERIMENTAL`), and you can select 4 KiB pages per process with our `userpages` launcher.

After about two days, I could run Steam with FEX and Wine and play Portal 2, Fallout: New Vegas, Subnautica, and Geometry Dash. Ryan validated quite a few other games, including The Binding of Isaac: Afterbirth, Five Nights at Freddy's 1, Firewatch, Goat Simulator, The Stanley Parable: Ultra Deluxe, and Undertale. He also packaged and tested native Steam on arm64, applying patches where needed for FEX and Proton.

They all ran quite well out of the box given the nature of a mobile processor!

![Portal 2](/blog/macbook-neo/image-5.webp)

And yes, we're shipping this on every Mac we support, including the M1 and M2 series. Running these games without `muvm` is a big deal for gaming on Linux.

Games are only one use for it. Support for 4 KiB pages can make legacy and cross-platform Arm software easier to run. It can also let ports from Arm-based handhelds run natively, as we've recently seen on macOS.

A day or two after I developed this feature, Google engineers working on Android shared a [similar approach](https://lpc.events/event/20/contributions/2630/) to per-process page sizes. We'll post an RFC after more review and testing. Our [mixed userspace ABI branch](https://github.com/aurora-silicon/linux/tree/mm-mixed-userspace-abi) is already up.

For AAA games on Neo, expect to lower the resolution and see frame rates closer to what you'd get on an iPhone. Neo handles lighter games well, even with an external display connected. I played Minecraft at 2K with 120 Hz output and saw 120–150 FPS during gameplay. Just make sure to switch to the native Vulkan renderer :)

## Newer GPU features

Yes, we added hardware ray tracing extensions as well as native mesh shading!

![Ray Tracing on Neo](/blog/macbook-neo/image-6.webp)

## x86 emulation is rough

[FEX does an incredible job](https://fex-emu.com/Scourge-of-emulation/). On M1 through M3, we can enable hardware Total Store Ordering (TSO). FEX can then rely on the CPU to provide x86-style memory ordering, just as Rosetta does. On M4 and later, including A18 Pro, raw boot leaves the system register that enables TSO locked.

We're developing [Aura](https://github.com/aurora-silicon/aura), a new bootloader based on m1n1 that can run in normal boot mode. KVM still supports Linux guests, and the virtual FIQ timer register is unlocked. Aura can also reconfigure the HACR bits to get Windows VMs working. And yep, it unlocks `ACTLR_EL1` too, so we can enable the CPU features Rosetta uses for fast x86 emulation. We'll get to TSO, APFLG, AFP, and PRSV below :D

Aura started on my M5 Pro, where raw boot mode wouldn't let the secondary CPUs run any code. A normal boot object could start them just fine. Asahi Linux has used raw boot mode for most of its life, but restrictions on system register access since M4 have broken virtual timers and the PMU in VMs, and prevented Windows VMs from working at all. Normal boot has a catch of its own called CTXR. More on that in a bit.

Jeff Queisser[^jq], our hero, came to our Discord after getting the secondary CPUs running on his M5 Ultra Mac Studio. I figured he'd used normal boot mode, where bringing up DART and SART usually means dealing with SPTM. But he'd found something new. With `kcbz` set to 0 in a normal boot object, iBoot jumped to it as it would a raw object, with the system registers unlocked. That got SMP working on M5 Pro, M5 Max, and M5 Ultra before Apple fixed raw boot, and it gave us the unlocked registers without needing SPTM. It's how XNU booted before SPTM, using a valid Mach-O layout. Asahi Linux booted m1n1 as a Mach-O in its early days too, until macOS 12.1 added raw boot objects.

So every Mac on the latest Aura has TSO now, and x86 emulation is much faster. Aura also unlocks the sysreg we need for deep sleep, which ships on Neo in this release (more on that below).

Apple later fixed the single-core limit for custom raw boot objects on M5 Pro, M5 Max, and M5 Ultra, as it notes in the [macOS 27.3 beta release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes#mBoot). I'd reported it three months earlier (FB23916610). It's so cool to see Apple recognizing Linux on Apple Silicon :D Raw boot still has limitations, and we'll keep reporting issues to Apple to see if we can bring it closer to normal boot.

### What the heck is CTXR?

You might have heard of its sibling, CTRR. Both are hardware-level protections for executable pages at EL2.

CTRR (configurable text read-only region) makes the region iBoot loads for execution at EL2 read-only. Even with kernel access, an attacker can't overwrite XNU's kernelcache code. That protection means the kernel code has to be static and part of what iBoot loads. For Linux, iBoot loads only our Stage 1 bootloader, which can be updated only from Recovery. Baking the kernel into it would mean a trip to Recovery for every kernel update. Fortunately, CTRR can be disabled, and it appears to be set up only for SPTM-enabled kernels. We control the boot chain from Stage 1 onward. Secure boot could use custom, SEP-backed signing for Stage 2, which is possible because we have a SEP driver!

CTXR (configurable text executable region) is unconditional in normal boot. It defines which pages can be mapped as executable at EL2. iBoot sets the region based on the size of the Stage 1 boot object and locks it after loading Stage 1. We pad Stage 1 to make the region large enough for Linux to load its kernel text into the reserved space later.

There's another catch. Code in the region can execute only at EL2. That separates kernel and userspace code, but Linux needs a few patches to work within that boundary. We read the implementation-defined CTXR registers at runtime and pass the region to U-Boot and Linux in the device tree so they can keep their EL2 code inside it. The vDSO initially crashed because userspace called into a page that could execute only at EL2. We fixed it by copying the page out of the region for userspace. Kernel modules and eBPF code have to stay inside the region too. With those fixes, Linux runs at EL2, keeps VHE, and can still run KVM guests.

The padding takes memory away from userspace. We settled on 128 MiB for most Macs and 96 MiB for Macs with less than 16 GiB of memory, like the 8 GiB Neo. The kernel typically uses roughly 60 MiB, leaving the rest for modules and eBPF.

## Rosetta has more tricks than TSO

TSO isn't the only thing Rosetta leans on. Apple's cores hide a few more x86 helpers behind implementation-defined (impdef) bits.

- **APFLG** makes ordinary `ADDS`/`SUBS`/`CMP` also compute x86's parity and adjust flags (PF and AF) into two spare bits of the NZCV register
- **AFP** switches the FPU to x86 SSE behavior (NaNs, min/max, and DAZ/FTZ for denormals)
- **PRSV** makes scalar FP ops keep the upper vector lanes, like `addss` does

Without APFLG, an emulator has to compute parity and adjust flags in software. Instructions such as `lahf` and `pushf` read both flags, while `setp` and `jp` read parity.

APFLG has one catch: on every exception the CPU stashes PF/AF in a separate register (ASPSR), and Linux never saves it, so a context switch silently corrupts the flags. We taught the kernel to save and restore all of this per task, KVM guests included, and taught [FEX](https://github.com/aurora-silicon/fex/pull/6) to keep PF/AF in hardware with APFLG.

On an M2 Pro, with the same FEX build and APFLG turned on:

| Workload | Faster by |
| --- | --- |
| `lahf` | 40% |
| Recursive calls | 20% |
| `pushf` | 14% |
| `setnp` (parity) | 12.5% |
| Octane Crypto | 9% |
| gzip -6 | 5.7% |

Hardware TSO does even more. On the same Mac, compared with FEX's software TSO:

| Workload | Faster by |
| --- | --- |
| Python | 85% |
| 7-Zip (multithreaded) | 50% |
| Octane | 48–58% |
| zstd | 45–48% |
| SQLite | 41.5% |

With both enabled, FEX runs compression workloads at 85–92% of native arm64 speed, and Python, SQLite, and Lua at 70–75%.

M3 and later, including Neo's A18 Pro, have Arm's own FEAT_AFP, which covers the floating-point part, so on Neo the two Apple bits that matter are TSO and APFLG. Like the rest of Apple's bits above, both live in ACTLR_EL1, which is locked under raw boot on M4 and later (Neo included). Aura unlocks it.

All in all, we believe TSO and APFLG support and native 4 KiB userspace processes without `muvm` will be huge for gaming on Linux on Apple Silicon. We're also going to keep optimizing our drivers to ensure a smooth experience all across the board.

## We can fix anything

This is real. We ported Neo's Vulkan driver to M5 Pro in a few days, and it can run some AAA games.

Here's The Elder Scrolls V: Skyrim Special Edition running on an M5 Pro with FEX, Wine, and native 4 KiB pages. It delivers a smooth 50–60 FPS, usually near the upper end[^gpubench].

<video src="/blog/macbook-neo/skyrim_m5pro.mp4" poster="/blog/macbook-neo/skyrim_m5pro_poster.webp" aria-label="Skyrim on M5 Pro" controls playsinline preload="metadata" width="960" height="540"></video>

Minecraft runs at a solid 780–800 FPS, with room for more!

<video src="/blog/macbook-neo/minecraft_m5pro.mp4" poster="/blog/macbook-neo/minecraft_m5pro_poster.webp" aria-label="Minecraft on M5 Pro" controls playsinline preload="metadata" width="960" height="540"></video>

Many other games already work. On M5 Pro, Counter-Strike 2 reaches 70 FPS on High settings and runs faster on Medium and Low.

<video src="/blog/macbook-neo/cs2_m5pro.mp4" poster="/blog/macbook-neo/cs2_m5pro_poster.webp" aria-label="CS2 on M5 Pro" controls playsinline preload="metadata" width="960" height="540"></video>

Our Vulkan driver also works well on base M5, M5 Max, and M5 Ultra, thanks to Thomas[^sithglan], Erik[^erik], and Jeff[^jq]. I gave the Splash inference engine a Vulkan backend with optimized SPIR-V kernels. Using our driver, it runs Qwen 3.8 27B with 6-bit quantization at about 50 tokens per second on an M5 Pro with 64 GB of memory. Erik took it further on the M5 Max, which has twice the bandwidth, and reached just shy of 100 tokens per second!

## What's in flight

A lot has moved since we started writing this.

Ryan is porting macOS's speaker tuning, built on Saku's[^saku] proof-of-concept scripts, so Linux sounds like macOS too and new Macs get protected speakers on day one.

Ryan brought up the Neural Engine on our machines, building on Joshua Warren's[^joshua] driver. He's putting it to work on webcam denoising, background blur, Center Stage–style framing, mic noise suppression, and local live captions.

All of the M5 work builds on Dj's[^dj] groundwork on M5 Pro. Thomas Glanzmann (sithglan)[^sithglan] is working on the M5 MacBook Air, Erik[^erik] on the M5 Max MacBook Pro, and Jeff[^jq] and Erik on the M5 Ultra Mac Studio. Miguel (Ace)[^ace] wrote the first Mac mini M6 GPU backend.

The M4 Pro MacBook Pro runs our kernel daily. Jonathan Goyvaerts[^jonathan] started the bring-up, and he and Ryan have since gotten HDR and VRR working on internal and external displays. Jonathan also has D3D12 fixes for vkd3d-proton and compile fixes from games like Astro Bot and Diablo IV. AxxzyWasTaken[^axxzy] has been testing and improving gaming on M4 Max. Erik is working on the M3 Pro MacBook Pro and M4 MacBook Air, while Justin Pfister[^jjrpf] and Satya[^satchlj] are working on M2 and M3.

On Neo, hardware video encoding is in, and the thermal framework now follows macOS's policy. Deep sleep made it in just in time. More on that next. Ryan is working on a big Touch ID rework, starting with multi-user support. Fedora, Arch Linux ARM, and NixOS are moving to a unified kernel. Fedora 45 packages are live, and Michal[^michal] is getting NixOS 26.11 ready.

## One more thing...

Power management has been a long-standing problem for Linux on Apple Silicon. Without deep sleep, standby drains enough battery that you think twice about leaving the Mac asleep overnight. We wanted closing the lid to work the way you expect, without shutting down every time. How hard could it be to get the system to _actually_ sleep?

We started with `s2idle`, which Asahi already supports. The CPU cores can sleep using `wfi`, and hardware like the display, Wi-Fi, and Bluetooth can power down or sleep. On MacBook Neo, that still drew around 1.4 W. Shutting down the display coprocessor and its related power domains took us down to around 0.7 W.

To get to the power draw we wanted, we had to figure out how macOS enters deep sleep and implement that in Linux.

My initial goal was to get macOS running under the hypervisor. We'd already done that with an SPTM emulator, but I wanted to try a cleaner approach. Normal boot mode unlocks GXF and makes hardware SPRR available, so Aura can set up GXF and run at GL2. It took about two days to get this approach working.

- We run the real SPTM binary at GL1 and XNU at EL1 under the hypervisor.
- Nested virtualization presents EL2 to XNU and GL2 to SPTM.
- The hypervisor saves and restores state when switching between TXM, XNU, and SPTM, which share a physical exception level.
- The Secure Kernel and exclaves needed some extra context-switch handling, but mostly worked out of the box.

With everything in place cleanly, macOS boots under the Aura hypervisor with Secure Kernel up. Great. Now that I feel happy about the hypervisor, let's see what happens when macOS tries to sleep.

The screen goes off and then it resets in 5 s, back to proxy. WTF!?

I was stuck there for some time until I realized one thing: when committing sleep, macOS essentially does this:

- Tells all coprocessors to shut down / sleep, so they stop cleanly
- Arms a 5 s watchdog in the AON (always-on) domain, which resets the machine if it doesn't reach a proper sleep state
- Commits the sleep which is essentially a few PMU writes, arms wake sources (it's just like a filter, what can wake up the AP) + sets `S3_5_C15_C6_2` bits 0 and 63 to enable deep WFI, then all cores just do WFI
- PMU cuts off the power rail to the SoC after the cluster is down in deep WFI

Essentially, most of the things which can be powered off, go off. What needs to stay awake are explicitly AON domains so we don't touch them. A lot of coprocessors like MTP (which can wake the AP), AOP, etc. are always on, and some USB domains with an `_AON` suffix stay on for purposes like wake from USB.

macOS already knew how to sleep, so the hypervisor was the difference. Aura was keeping the boot core powered and the DebugUSB link active, which left the system in a state the always-on domain rejected. The sleep engine program in NUB SRAM is tiny and predictable. It has a couple of waits with no timeout of their own. If the program hangs, the watchdog resets the machine. Trapping too many events while tracing could also slow the sleep sequence enough to hit that five-second timeout.

After fixing those issues, macOS went to sleep. Then it failed to wake. Fortunately, it gave us panic reports that pointed to what broke. The first showed Secure Kernel state corruption. The hypervisor wasn't saving the register banks for XNU, SPTM, and TXM correctly. A few fixes later, macOS could sleep and wake under the hypervisor! Aura's debug link came back up on wake, so we could trace that sequence too.

There's more going on behind the scenes. On wake, a reconfig engine restores SoC state, and iBoot jumps back to its reset vector and enters Aura stage 1 at RVBAR. One special case needs handling here: Linux needs a way to resume, but RVBAR is locked and set in stage 1, so Aura implements an S2R mailbox which lets Linux resume. Like the sleep program, the reconfig engine's program is readable from NUB SRAM, where iBoot builds it.

With traces of macOS entering and leaving sleep, we could implement deep sleep in Linux. Linux doesn't use all the same hardware or need all the same messages, so there were plenty of details to work through. We added suspend and resume sequences to the coprocessor drivers and restored the MMIO state they needed. With those fixes in place, Neo could go into deep sleep on Linux and wake back up.

How did I automate most of this? `sudo pmset relative wake 10 && pmset sleepnow`! This lets you schedule a wakeup in X seconds (X = 10) and make the system sleep, on macOS. Under the hood, it writes to the PMU, so by tracing the PMU, I figured out how to replicate it on Linux as well. There are some other useful pmset options, like disabling Wi-Fi wake, to get clean, interruption-free measurements.

There were some painful things when doing bring-up on the Linux side. At first the ANS (NVMe controller) firmware would not talk, but that was because of missing GPIO state save/restore across suspend. Then it wouldn't train PCIe links due to, again, state not being restored. Debugging the vague silent errors or errors that make no sense in firmware was tricky. Another interesting bit here is that sleeping PMP or `gfx`/`gfx1` is a one-shot thing and they never come back until a full SoC power reset that PMU does on deep suspend. But I think this might be a way to improve GPU iteration times too, if GFX firmware crashes, could we just sleep and wake to fresh GFX? Not sure, maybe.

Neo now averages 0.05 W in deep sleep, down from 1.4 W with `s2idle`. That's a drop of about 96% and a pretty damn big difference if you want to use Linux on your MacBook.

Deep sleep ships on Neo in this release. It runs on Aura because raw boot locks the system register it needs on M4 and later. Thanks to Bartosz[^niteria] and Axxzy[^axxzy], it's been ported to the M4 series and verified on M4, M4 Pro, and M4 Max. I've also gotten it working across M5 Macs.

## That's a wrap (for now)

There's a lot we've glossed over here. Touch ID bring-up, Aura and its normal boot mode, and the M5 and M6 bring-up sagas all really deserve write-ups of their own.

It's not perfect yet, but we've polished it as much as we could in such a short time, and we'll keep at it.

Give us a little more time. We will not disappoint. We use AI heavily and we're open about it: agents do a lot of the legwork, and we steer, review and test.

The community is welcome to experiment with everything we've made so far at a larger scale, make improvements, send PRs, and push the performance and experience of Linux on Apple Silicon further.

To try it yourself, get the installer from the [download page](/docs/download/).

## Support us

Everything we do lives on [GitHub](https://github.com/aurora-silicon). If you'd like to support the work, you can sponsor us directly:

- @djdev - [here](https://github.com/sponsors/djdeveloperr)
- @rttdev - [here](https://github.com/sponsors/RyanTheTide) or [here](https://www.paypal.com/donate/?hosted_button_id=A6XCX8AUBZZDG)

Aurora's Open Collective is [here](https://opencollective.com/aurora-silicon).

Anyone else on the team can be reached through our [Discord](https://discord.gg/DXmsSSc5aY), whether you'd like to chat or grab a donation link for them. Except Miguel, who "does it for the love of the game".

![Miguel declining a sponsor link](/blog/macbook-neo/miguel_sponsor_nope.png)

More to come!

[^omacom]: [Omacom](https://github.com/omacom), the home of [Omarchy](https://omarchy.org/foundation).
[^ryan]: Ryan Murray, [RyanTheTide](https://github.com/RyanTheTide) on GitHub.
[^yuka]: Yureka on [GitHub](https://github.com/yuyuyureka) and at [yuka.dev](https://yuka.dev).
[^dj]: Dj, [DjDeveloperr](https://github.com/DjDeveloperr) on GitHub.
[^liam]: Liam, [LiamRay11](https://github.com/LiamRay11) on GitHub.
[^eryk]: Eryk Wieliczko, [erykwieliczko](https://github.com/erykwieliczko) on GitHub.
[^ace]: Miguel Cruz, [Acelogic](https://github.com/Acelogic) on GitHub.
[^satchlj]: Satya Benson, [satchlj](https://github.com/satchlj) on GitHub.
[^niteria]: Bartosz Nitka, [niteria](https://github.com/niteria) on GitHub.
[^iconidentify]: [iconidentify's AVD patches](https://github.com/chriskearney/omarchy-m1-video) for Omarchy.
[^cody]: Cody Ho's [SPTM and exclaves docs](https://github.com/ADevWithAnIdea/apple-silicon-re) and his account of the [MacBook Neo hypervisor bring-up](https://codyho.dev/blog/hypervisor-macbook-neo/).
[^jq]: Jeff Queisser, [funkzy](https://github.com/funkzy) on GitHub.
[^erik]: Erik, [erikwb](https://github.com/erikwb) on GitHub.
[^joshua]: Joshua Warren, [joshuaswarren](https://github.com/joshuaswarren) on GitHub.
[^sithglan]: Thomas Glanzmann, [sithglan](https://github.com/sithglan) on GitHub.
[^axxzy]: [AxxzyWasTaken](https://github.com/AxxzyWasTaken) on GitHub.
[^jjrpf]: Justin Pfister, [JJRPF](https://github.com/JJRPF) on GitHub.
[^jonathan]: Jonathan Goyvaerts, [jgoyvaerts](https://github.com/jgoyvaerts) on GitHub.
[^michal]: Michal S. (`mchalunderscore`).
[^saku]: Saku, whose proof-of-concept scripts are the basis of our speaker tuning extraction.
[^gpubench]: Benchmarks and results will be published in [aurora-silicon/gpubench](https://github.com/aurora-silicon/gpubench).
