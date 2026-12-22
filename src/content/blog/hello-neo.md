---
title: Hello World, Hello Neo ft. Linux
description: An early release of Linux on MacBook Neo, built by the Aurora Silicon and Omarchy Mac teams.
date: 2026-12-22
authors: [Dj, Ryan Murray]
---

We're proud to finally present to you an early release of Linux support for MacBook Neo. It is possible due to the extensive efforts of the Aurora Silicon and Omarchy Mac teams working together. While it is still early, it is (_hopefully_) a super-polished experience offering full access to the range of Neo's hardware and subsystems. This includes, but is not limited to:

- Full-featured display controller with support for an external display up to 4K @ 60 Hz.
- GPU drivers featuring Vulkan 1.4 and OpenGL 4.6 (passing CTS - not certified) with amazing performance & efficiency in games, on top of daily use productivity apps.
- Full media stack: Speakers (protected by speakerguardd, our own safety daemon), Mics (high-quality array and low-power for developers), Webcam (ISP), and 3.5mm audio jack (including support for Apple's EarPods remote).
- Wi-Fi and Bluetooth via a fullmac MediaTek driver (MediaTek being a Neo only/first for Apple Silicon Macs).
- Touch ID (on models that have it), and yes, it works alongside macOS.
- Support for both USB3 and USB2 ports, with graceful hotplug support and platform quirk handling.
- Hardware Video Decoding (AVD, including AV1) and Encoding (AVE, including ProRes).
- Deep sleep at about 0.05 W, about 1/28 of the previous draw.

Beyond Neo, for every Mac we support:

- Native 4 KiB userspace processes on a 16 KiB kernel, no `muvm` needed, M1 and M2 series included.
- Hardware TSO and Apple's x86 flag extensions (APFLG) for faster x86 emulation in FEX (through Aura on M4 and later).

And it goes without saying, much thanks to the Asahi team & its contributors for all the incredible work they've done. This project does rest strongly on the shoulders of giants. We provide clear attribution throughout all our work, and respect where it is due.

Omarchy is the flagship experience on Neo, and we can't thank David and the Omarchy team[^omacom] enough for the support they've given us, in both tokens and hardware.

Our team has put in a huge amount of work, going from zero to 100% (and possibly beyond) in the bring-up of new and undocumented hardware. We're all very stoked to share this experience with you all.

This is only the beginning. Our vision is big and clear. All Macs must run the operating system of your choice, and with full support for the hardware it has, exceeding wherever possible the native experience. We're also doing work on making gaming on Apple Silicon hardware better. Want to try it right away? Back up your Mac, then grab the installer from [aurorasilicon.org](https://aurorasilicon.org). Otherwise, keep reading. You're in for a whole lot of fun!

**The Aurora Beta is here, too:** [read the announcement](/blog/aurora-beta).

## Once upon a time...

Funny enough, before we began work on Neo, we were porting NT (more colloquially known as the Windows kernel) to Apple Silicon under the project Aurora Silicon — now [Glass](https://github.com/aurora-silicon/Glass). That's a story (with provenance and attribution) to share for another day. We knew we'd eventually tackle new Macs, but it came sooner rather than later. Ryan[^ryan] got his hands on a new MacBook Neo thanks to a Marketplace deal, and started poking around using m1n1, on top of Yureka's great foundational work[^yuka]. Yureka wrote the initial T8140 support that landed upstream in [m1n1 #572](https://github.com/AsahiLinux/m1n1/pull/572), and a build from that tree was our Stage 1 for most of the bring-up. It was very early at that point - we had single core working, no WFI, no USB (just DebugUSB/KIS for proxy - USB on Neo was a _pain_).

But anything is possible!

![Neo first m1n1](/blog/macbook-neo/neo_first_m1n1.webp)

We expect(ed) it to be smooth sailing from there, since agents can just iterate over proxy and, realistically, get anything working, including loading the kernel over USB. That's pretty much how it goes for most subsystems as soon as you have a little idea of what you're doing or a strong will to "just figure it out" (we all came with no prior knowledge about the platform initially). m1n1 proxy + `macvdmtool` go _brrr_!

## But, it's Apple!

There were however some quirks with SMP (err, AMP, as Ryan corrected, but we can just use it ~interchangeably) handling, and especially WFI since the secondary cores lose their state after wake. Yureka has since written up the [same quirk on M4](https://yuka.dev/blog-2026-10-02-linux-m4.html).

After a couple of iterations (and days), Ryan got both SMP and NVMe stable in Linux. NVMe had a few new quirks and resetting it became more complex, which is essential for handing it off in a clean state across different boot stages.

![Linux Neo](/blog/macbook-neo/image.png)

From there on, to get anything working further at all (at a hardware parity level), we needed to trace macOS and it was clearly not going to be easy (thanks Apple!). SPTM has been enforced on newer Macs since macOS 15, and that makes running macOS as an m1n1 hypervisor guest _really_ difficult. What we ended up doing was building our own SPTM emulator utilizing Cody Ho's work as a reference point[^cody]. It was an awful amount of work. But, alas, Ryan got it working and macOS ran under HV and reached userspace! It was enough to trace all the things we cared about. With a little extra work, Dj[^dj] was able to boot into the GUI and trace the GPU after fixing up a few things (after all, every IOMMU mapping goes through it).

Liam[^liam] handled SMC and trackpad quirks - which for some reason differed in format. Eryk[^eryk] helped on both and did the early SMC thermal guard for cpufreq, which Ryan then took the rest of the way. Liam also did a lot of the early audio work (more on that below). Miguel (Ace)[^ace] brought the MediaTek radios up in our public tree, with the PCIe bootstrap they sit behind and Bluetooth on top.

Wi-Fi was a proper team effort. Ryan wrote the driver, and Eryk, who already had his own MT7932 driver going before he joined us, brought that experience to the many hours he spent cleaning it up and validating it for the public tree. He also got the Omarchy Mac installer working on Neo. Satya (satchlj)[^satchlj] fixed G17P GL bugs and made m1n1 read from the SSD faster. We've had help from the community as well, with Bartosz (niteria)[^niteria] fixing s2idle timekeeping on Neo (and getting NixOS running on it), and iconidentify's AVD fixes[^iconidentify] feeding into the video decoder we ship.

Onto Dj for the GPU fun, since going from zero to Vulkan is not an easy path!

Dj here! In parallel to Ryan's effort, as soon as I got a Neo, I got compute working through GPU and wired it up to the Vulkan driver pretty quickly.

Rendering was a PITA. Apple changed how the rendering scheduler works in A18 Pro GPU - which is actually just a smaller M4 Pro / Max GPU as we found out later. Compute was very similar to M3 / M4 and M1 / M2 even. After a lot of trial and error and trying to trace macOS, I finally rendered the first triangle using Vulkan on Neo:

![Neo Triangle](/blog/macbook-neo/image-1.png)

It's not pretty because the choice of colors was... Codex.

Initially, the approach I took with GPU was to just make enough things work to render GNOME, which should be simple, right?

It wasn't. But we got there.

![GNOME + Firefox](/blog/macbook-neo/image-3.png)

Yeah, it's just an offscreen render, since DCP was still being brought up. There were a few bugs at first as expected, but they all got smoothed out.

## GPU was pain but fun

At a high level, GPUs run two kinds of jobs: rendering and compute. Both can be submitted asynchronously, and on Apple GPUs they go to different kinds of firmware queues. We never talk to the GPU directly, only through its firmware.

At this point I knew the kernel driver would look significantly different. Getting basic stuff to render is one thing, but now we have a whole new architecture to implement for render work submission and the whole concurrency/asynchronous submission model needs to be built around it. To make it weirder, compute work is still the classic queue style from M1 / M2 era, but now we need to support both asynchronously!

Compute on Neo was the simpler half, because architecture-wise it looked like what the Asahi GPU driver already does. The structures and ABI had still changed, since we're on a much newer macOS firmware (27.2, up from 26.6.2 when we started) than M1 (13.5). It's still the same AGX GPU, just a newer generation, so at a higher level a lot of the Asahi GPU driver still applies, such as memory management. But the interface around the actual work submission, and what even runs on the GPU, has changed significantly.

Things get simpler with M5 and M6 GPUs, which are entirely on the new architecture for both compute and rendering work (the "SKSM queues", as Apple calls them).

The firmware itself changed a lot too, of course. Previously there was a single mailbox, but on A18 Pro it is split in two, `gfx` and `gfx1`. The primary takes all of our submissions and control messages. We set up the secondary at boot, and from then on we only read events and traces back from it. Whatever else it does inside the firmware hasn't mattered to us yet.

M1 / M2 were AGX2, and M3-M6 are all AGX3 so far, with a new variant each generation since M5. We can call them branches of AGX3 ISA, since there are pretty significant changes. M3, M4, and A18 Pro are all AGX3b, M5 is AGX3c and M6 is AGX3d.

The new ISA is very different. The instruction packing has changed significantly. I had to make a whole new compiler backend in Mesa. Command streams look very different as well - HAL200 for M3, M4 and A18 Pro & HAL300 for M5 and M6; launch programs are different... the userspace GPU drivers, simply put, were a huge undertaking. I wouldn't wish hand-writing this on any human, but if you really must, go ahead. My best wishes will be with you.

The encoding is much bigger. AGX2 has 136 instruction forms, 2-10 bytes long. AGX3b on the other hand has 333 forms, 2-20 bytes. AGX3c has 404 such forms (!), up to 22 bytes.

For example, `iadd` is 8 bytes on AGX2 with a 6-bit opcode, and 10 bytes on AGX3b with an 11-bit one. On M5 (AGX3c) it splits into `iadd32` / `iadd64` at 12 bytes, with the opcode spread across four separate bit fields.

Furthermore, on AGX2 `wait` was its own instruction, with 2 scoreboard slots. AGX3b puts a 6-bit wait mask inside _every instruction_, and AGX3c has 8 such slots. Instruction scheduling and load latency now work in a completely different way.

The shader cores were significantly reworked too, around what Apple calls Dynamic Caching: on-chip memory for registers is allocated as shaders run, so register usage no longer decides how many threads fit on a core the way it did on M1.

For the kernel driver, it took a long, long time to get this right. Agents would need continuous hand holding and be told where to profile what, but by asking what I would call the "right questions", you can genuinely make rocks think and write a full-fledged GPU driver. Usually once they see where the cost is coming from, it's easy to optimize.

Honestly, it was more of an engineering problem than reverse engineering because we know how to drive the GPU, but how do we make the driver squeeze out maximum juice? Except for some bits, of course, where you have to send the magic values for certain power/state control commands, in the right sequence, or you'll be scratching your head over why the GPU is performing badly. This is where AGX tracing under the m1n1 HV came in handy. To capture AGX traces with minimal noise, I booted BaseSystem with basic SSH and traced Metal workloads in isolation. This way you wouldn't be capturing the whole macOS GUI rendering during startup or while you trace your workloads, so the traces are easier for agents to make sense of.

If you have worked on similar systems at a low-level before and tried to squeeze out every bit of performance, you already think like a computer. Agents, trust me, are really good at this - but in bigger projects with lots of surface area they seem to get distracted easily and focus on the wrong thing.

If you can break problems down into smaller sets of "get X working with `{constraints}`", it will _eventually_ get there. Now obviously you don't want that eventually to be 2 months and burning a billion tokens every day. You have to monitor it. If you have too many tokens you can make an agent monitor it too. But in my experience, they're too easily convinced of anything. So I manually monitored and hand held a lot throughout the GPU driver development. I would describe most of it as decision making and catching where the agent goes off the road. It did things like letting the GPU power on/off between each submission, because it misunderstood the power management commands macOS submits to the GPU firmware, so I don't think it can be trusted to `/goal Make Neo GPU drivers, make no mistake`.

While I bet on doing Vulkan 1.4 first since GL support comes easy with Zink (with its own set of bugs that we had to patch...), Miguel did a lot of the base OpenGL work, getting us to 3.3.

After roughly 6 weeks, what we had is a GPU driver that supports Vulkan 1.4 and it performs on par with macOS in terms of raw performance[^gpubench]. Optimizing the compiler is still a long-term problem which cannot be solved at once. You need to throw many resources at it. After hitting a 100% pass rate on the Vulkan 1.4 CTS, Gallium came easy. In a matter of a few hours, OpenGL 4.6 was fully supported. However, further testing showed its CTS isn't enough on its own (I mean, compared to the scale of 3.2 million tests in Vulkan 1.4 suite!) and you can run into trivial bugs in browsers, and I fixed all of the ones I could find.

Relying on Zink early on also turned up a few Zink bugs. For example, the [Three.js WebGL clipping demo](https://threejs.org/examples/webgl_clipping.html) crashed the GPU in Chromium when it ran through Zink, but not when Chromium used its Vulkan backend directly. (Our native Gallium driver had already been fixed separately.)

## Security, security

That's what Apple is known for, and we have to say, they do a great job at it. But they make OUR job harder :D

We have SPTM, the Secure Page Table Monitor, resident at GL2. It owns every page table on the system, for the CPU and the IOMMUs (DARTs) alike, so XNU can only change a mapping by asking it. That's an additional layer of security (after all, it's all layers...) such that an XNU kernel escalation is not enough to take over everything. And then you have the Secure Kernel (which Apple calls cL4) at GL1 and its exclave services (basically, userspace of the Secure Kernel) that are like applets handling different parts, such as the camera indicator light. Neo has no hardware indicator for it, so it must be drawn on screen, securely, isolated even from XNU.

Making all of this run alongside our SPTM emulator, so the mic and webcam would work in macOS under HV and we could trace them, was the hard part. I'll let Ryan take this one. It was his rabbit hole.

Ryan here! Getting macOS to userspace under the HV was only half of it. As soon as you open the camera or play a sound, macOS stops talking to the hardware directly and asks an exclave to do it instead. With an emulated SPTM and no Secure Kernel, nothing answers. No webcam, no mic, no light sensor, not even the speakers. The AOP (the always-on co-processor that owns all of audio) is powered on through a secure mailbox, and without an exclave macOS never sees a single audio device.

Liam was the first to pin this down for audio, finding that the AOP announces its audio endpoints but the exclave is what turns them on. Working from my HV traces and research, he then got the first tones out of the speakers and the 3.5mm jack straight from m1n1, and had the mic recording too. That proved we could drive the hardware without macOS, and the Linux audio drivers grew from there. The high-quality mic array turned out not to be an exclave device at all, just a normal AOP audio device (`hpai`) sitting next to the speakers. The exclave only guards the DMA channel it uses.

So the HV had to host the Secure Kernel too. That meant bringing up cL4 and ExclaveOS inside m1n1's HV next to the SPTM emulator, and keeping it alive while XNU booted. The secure scheduler deadlocked because we dropped a lock at the wrong time, and opening About This Mac crashed the kernel because our emulator only had room for 32 GPU address spaces and the desktop was already using 30. Hundreds of runs later, macOS finally reported AllExclavesBooted under our HV.

Along the way Dj and I decided we weren't going to run Linux on top of any of this. Instead, we'd trace what the Secure Kernel and its exclaves actually do to the hardware and write that as normal Linux drivers. Raw boot has no exclaves at all, so if we could see the writes, we could do them ourselves.

The webcam's secure side ended up being small, just a fixed set of register writes and a watchdog that needs petting 30 times a second. macOS only pets it while the camera indicator is healthy, so on Linux the ISP driver pets it itself. The ambient light sensor needs one 80-byte calibration message through the AOP's secure mailbox before it reports anything. We captured it once from macOS, and Linux sends the same bytes every boot.

This was the first still with no macOS in the picture at all, straight from m1n1. That's my Logitech BRIO in the corner, which spent a lot of the bring-up watching the Neo's screen for me.

![First ISP still on raw m1n1](/blog/macbook-neo/neo_first_isp.jpg)

About a week after we made that call, all of it was working on Linux, with the webcam running at 30 fps.

One of my favorite moments of the whole bring-up was staring at a black screen on the Neo under m1n1 and watching the little camera dot pop up in the top right corner. That's the exclave drawing it itself, straight into a secure layer of the display pipe. On Linux there's no exclave to draw it by design (instead, we draw a normal on-screen camera/mic privacy indicator on the desktop). Staring at black screens and a KIS DebugUSB serial log is good fun, as most of the Linux on Apple Silicon community will likely agree.

Speakers needed their own bit of care. On the MacBooks Asahi supports, the amps report back the voltage and current going into each speaker, and speakersafetyd uses those V/I sense lines to keep an eye on how hot the voice coils are getting. Neo's amps (a fixed-gain MAX98360A per channel) don't have those lines at all. macOS gets away with it by running a model on the CPU instead, working out how hot the coils should be from what it's sending them.

~~So we wrote [speakerguardd](https://github.com/aurora-silicon/speakerguardd), our own speaker protection daemon that does the same on Linux. It reads back the exact audio the amps are being fed and runs it through a thermal model of the coil and magnet, turning the volume down before anything gets too hot. The constants come from the Neo's own speaker tuning, read through Apple's public AudioUnit API. It speaks the same interlock as speakersafetyd, so until it's running the kernel keeps the speakers locked 20 dB below full scale, and if it ever stops they lock again within 250 ms.~~ And for the record, my test song through all of this was La La Land by Bryce Vine (ft. YG).

**Edit:** that was v1. We threw it out and started over, and [speakerguardd v2](https://github.com/aurora-silicon/speakerguardd) is a very different beast. Instead of a daemon watching from the side, the protection now sits right in the audio path, in the same spot macOS puts it. It covers all three of Apple's protection models, so it works out how hot the coils get on Macs like the Neo, and also listens to what the amps report back on the MacBooks that have those sense lines. Every limit comes from your own Mac, its tuning and factory calibration, set up on the first start, so we can't go past Apple's and we don't redistribute any of their work. All the daemon does now is hold the lock: if it dies, the kernel pulls the speakers within milliseconds. It ships across our Macs, and the test song hasn't changed.

<video src="/blog/macbook-neo/neo_speaker_demo.mp4" poster="/blog/macbook-neo/neo_speaker_demo_poster.webp" controls playsinline preload="metadata" width="960" height="600"></video>

Back over to Dj for the fun stuff!

## Gaming, duh

OK, Neo has amazing Vulkan drivers (you're welcome), but can it run games!?

Yes, it can. In fact, we went above and beyond to make it happen. Neo's GPU is quite underpowered. It's barely on par with M1 even raw performance wise. But we still squeezed out performance as much as we could in this time frame and it works pretty darn well.

Native games using Vulkan/OpenGL run great.

![Minecraft on Neo](/blog/macbook-neo/image-4.webp)

When it comes to Windows games, they'd usually run under Wine and FEX, and well, muvm for 4 KiB page size. That's a recipe for disaster on a device like Neo! Running a VM on 8 GB of RAM is crippling. And exactly as expected, Portal 2 ran like crap on it.

I looked further into it. Rosetta on macOS supports 4 KiB page size for apps, and Nick Chan[^nick] confirmed the hardware supports per-process page sizes. Kernel must be 16 KiB page size because of hardware interfaces like GPU, but userspace has no such restrictions, and clearly, Rosetta does just fine?

The Linux kernel, however, supports a single page size that you pick at build time. But you have to be ambitious! So we set out on an adventure to add support for what I coined "mixed userspace ABI". A 16 KiB kernel should be able to run both 16 KiB and 4 KiB userspace processes, if the hardware permits. But this breaks a lot of assumptions in the kernel, and AI was exactly the kind of tool to relentlessly work on this feature, test it thoroughly, and review it. Not only that, we also made sure it supports AArch32 and 64 KiB kernels to allow 64, 16, 4 KiB userspace support. It's a well executed series of patches for Linux kernel memory management in general that we plan to upstream. ~~For now, it's available as an experimental option in the kernel (`CONFIG_ARM64_USER4K_EXPERIMENTAL`) and you pick 4 KiB per process with our `userpages` launcher.~~

**Edit:** we now ship with 4 KiB userspace on by default, on every distro. Steam and the games you start from it use 4 KiB pages by themselves, everything else stays at 16 KiB. For other x86 apps, start them with `userpages 4k`. If you'd rather opt out, boot with `user4k=off`.

After like 2 days, I was able to run Steam under just FEX and Wine and run a couple of games through it like Portal 2, Fallout: New Vegas, Subnautica and Geometry Dash. Ryan validated quite a few other games such as The Binding of Isaac: Afterbirth, Five Nights at Freddy's 1, Firewatch, Goat Simulator, The Stanley Parable Ultra Deluxe and Undertale. He also spent time packaging and validating native Steam under arm64 utilizing patches where needed for FEX and Proton.

They all ran quite well out of the box given the nature of a mobile processor!

![Portal 2](/blog/macbook-neo/image-5.webp)

And yes, this is shipping in all devices we will support, not just Neo, including the M1 and M2 series. This has serious unlocks for gaming on Linux. It eliminates the need for `muvm` on Apple Silicon!

There are more applications of this. Not only does legacy or ARM software from other platforms run more seamlessly, with less fragmentation, it also lets ports from, say, other ARM-based handhelds run natively, as has been seen on macOS recently.

Note: It came to my attention _after_ I had developed this feature that Google engineers over at Android had come out with [something similar](https://lpc.events/event/20/contributions/2630/) for per-process page size, coincidentally literally 1-2 days later! But I'm confident what we have here is solid and upstreamable, so an RFC will be posted after more review and testing. It's merged in our main kernel tree now, and the standalone branch is [up here](https://github.com/aurora-silicon/linux/tree/mm-mixed-userspace-abi).

Neo is of course not a gaming device by any means. It doesn't have that many resources, so AAA games won't run that well without lowering resolution to mobile scales, and expect lower FPS as you would on an iPhone. It handles light games really well, even with an external display connected. I played Minecraft at 2K @ 120 Hz output and got a solid 120–150 FPS during gameplay! Just make sure to switch to the native Vulkan renderer :)

## Newer GPU features

Yes, we added hardware ray tracing extensions as well as native mesh shading!

![Ray Tracing on Neo](/blog/macbook-neo/image-6.webp)

One heads-up: we have since moved Neo to our new GPU kernel driver, and ray tracing is not hooked up there yet. It will be back in a later update.

## x86 emulation is rough

[FEX does an incredible job](https://fex-emu.com/Scourge-of-emulation/). On M1/M2/M3 we're able to enable TSO (Total Store Ordering) which lets FEX do more efficient x86 emulation since memory semantics of x86 are pretty much built into the CPU and just need to be enabled (Rosetta uses it). But since M4, Apple has locked that sysreg. So it's no longer available under raw boot on M4 and later, including A18 Pro. (And as Nick Chan pointed out, Apple Silicon aliases FEAT_LRCPC to the older atomic instructions, so it performs terribly and isn't a viable replacement for hardware TSO.)

But worry not! We built [Aura](https://github.com/aurora-silicon/aura), our boot loader based on m1n1 that runs in normal boot mode. KVM support for Linux guests is still there, and since the virtual FIQ timer register is unlocked, VMs work fine. The HACR bits can be reconfigured too, which fixes Windows VMs that are otherwise broken. Yep, it unlocks ACTLR_EL1 too, which turns on the CPU features Rosetta uses for fast x86 emulation (TSO, APFLG, AFP and PRSV, more on these below) :D

Aura actually started on my M5 Pro, where raw boot mode wouldn't let the secondary CPUs run any code at all (Apple has since fixed that in the macOS 27.3 beta, more on that shortly). A normal boot object could start them just fine. This actually solves a lot of problems. Raw boot mode, which Asahi Linux has used for most of its life, has been constantly broken by Apple since M4. Sysreg access is restricted, which not only takes away features but also causes bugs, such as broken virtual timers / PMU in VMs, and Windows VMs being entirely broken. Normal boot has one catch of its own, CTXR, but more on that in a bit.

Jeff Queisser[^jq], our hero, came to our Discord having got the secondary CPUs running on his M5 Ultra Mac Studio, and I was really interested in that. Hmm... that must use the normal boot mode then, but that's a lot of effort to bring up DART/SART under that mode especially due to SPTM. But he had figured out something new: normal boot object with a special `kcbz` property set to 0 - this made iBoot jump to our boot object just like a raw object, but with the sysregs unlocked. Not only did this fix SMP on M5 Pro/Max/Ultra before Apple did, it also comes with all the goodies we talked about earlier. This lets us not have to deal with SPTM and just have a raw boot object-like environment. And no, this isn't a bug. It's how XNU booted before SPTM: the Mach-O is laid out that way, and it's perfectly valid. Asahi Linux booted m1n1 as a Mach-O in its very early days too, until macOS 12.1 added raw boot objects.

So every Mac on the latest Aura has TSO now, and x86 emulation is much faster. Aura also unlocks the sysreg we need for deep sleep, which ships on Neo in this release (more on that below).

And since then, Apple has actually fixed the SMP issue on M5 Pro / Max / Ultra for raw boot objects!

Quote from [macOS 27.3 beta](https://developer.apple.com/documentation/macos-release-notes/macos-27_3-release-notes#mBoot):

> Fixed: Only a single core is available when you boot Linux or other third-party operating systems from a custom raw boot object on Mac computers with M5 Pro, M5 Max, and M5 Ultra chips. (182898702) (FB23916610)

It references the feedback I posted 3 months ago :D So cool to see Apple recognizing Linux on Apple Silicon. For now raw boot object is still quite limited and has other bugs, but we will try to submit more such reports to Apple and see if we can bring it on par with normal boot.

### What the heck is CTXR?

You might have heard of its sibling, CTRR. Both are hardware-level protections for executable pages at EL2.

CTRR (configurable text read-only region) marks the region iBoot loads for execution at EL2 and locks it down as read-only, so XNU's kernelcache code can never be overwritten by a bad actor, even with kernel access. It's a great security feature, but it means the kernel code must be purely static and part of what iBoot loads. On Linux, iBoot only loads our stage 1 boot loader, and stage 1 can only ever be updated from Recovery. That's just how the security model of Apple Silicon Macs is. Baking the kernel into it would mean a trip to Recovery for every kernel update, which I'm sure anyone would hate. Fortunately, CTRR can be disabled, and it seems to only be set up for SPTM-enabled kernels anyway. From stage 1 onwards the boot chain is our own, so secure boot later on means custom, SEP-backed signing for stage 2, which is totally doable since we have a SEP driver! (**Edit:** and it works. We've since had the whole chain running on a Neo, from stage 2 to the kernel. It's not switched on by default yet.)

CTXR (configurable text executable region), however, is unconditional. It defines which pages can be mapped executable and run at EL2 at all, and iBoot locks it after loading stage 1, so it can never change. Put plainly: the region is set by the size of the stage 1 boot object. So we pad stage 1 with empty space, sized to however big we want the region to be, and Linux later loads its kernel text into that padding.

There's another catch: executable pages in this region can't be executed at any other exception level either. It's a clear boundary between kernel and userspace code, which is honestly really nice, but making Linux run under these conditions takes a few patches. We read the region at runtime from the implementation-defined CTXR registers, pass it down in the device tree, and make U-Boot and Linux aware of it, so they only ever execute from there. This worked until it didn't: the vDSO crashed, because userspace was calling into a page that is only executable at EL2. The fix was to copy that executable page out to userspace. Modules and eBPF have to be confined to the region as well. After all these fixes, the Linux kernel runs perfectly well at EL2 and KVM works too! This is much better than shoving it into EL1 and losing out on VHE.

The padding does force a hard choice. We can't map too much of this space, because it takes memory away from userspace. So we came up with 128 MiB of padding for most Macs and 96 MiB for those with less than 16 GiB of memory, like the 8 GiB Neo. Of that, the kernel normally seems to use roughly 60 MiB, leaving the rest for modules and eBPF if needed.

## Rosetta has more tricks than TSO

TSO isn't the only thing Rosetta leans on. Apple's cores hide a few more x86 helpers behind implementation-defined (impdef) bits, which Nick pointed us to along with how the related sysregs behave.

- **APFLG** makes ordinary `ADDS`/`SUBS`/`CMP` also compute x86's parity and adjust flags (PF and AF) into two spare bits of the NZCV register
- **AFP** switches the FPU to x86 SSE behavior (NaNs, min/max, and DAZ/FTZ for denormals)
- **PRSV** makes scalar FP ops keep the upper vector lanes, like `addss` does

Without APFLG, an emulator has to work out PF and AF in software after nearly every arithmetic instruction, because `lahf` and `pushf` read both flags, while `setp` and `jp` read only parity.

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
| Octane | 48-58% |
| zstd | 45-48% |
| SQLite | 41.5% |

With both, FEX runs compression workloads at 85-92% of native arm64 speed, and Python, SQLite and Lua at 70-75%.

M3 and later, including Neo's A18 Pro, have Arm's own FEAT_AFP, which replaces both AFP and PRSV, so on Neo the two Apple bits that matter are TSO and APFLG. Like the rest of Apple's bits above, both live in ACTLR_EL1, which is locked under raw boot on M4 and later (Neo included). Aura unlocks it.

All in all, we believe TSO and APFLG support and native 4 KiB userspace processes without `muvm` will be huge for gaming on Linux on Apple Silicon. We're also going to keep optimizing our drivers to ensure a smooth experience all across the board.

## We can fix anything

This is real. In a few days, Neo's Vulkan driver was ported to M5 Pro (thanks to Sol 6.1 ultrafast!) and it can run some AAA games.

Here is The Elder Scrolls V: Skyrim Special Edition. Running on M5 Pro, under FEX and Wine, utilizing native 4 KiB pages. It delivers a smooth 50-60 FPS, usually leaning on the upper end[^gpubench].

<video src="/blog/macbook-neo/skyrim_m5pro.mp4" poster="/blog/macbook-neo/skyrim_m5pro_poster.webp" aria-label="Skyrim on M5 Pro" controls playsinline preload="metadata" width="960" height="540"></video>

Minecraft runs at a solid 780-800 FPS (for now, can be more!).

<video src="/blog/macbook-neo/minecraft_m5pro.mp4" poster="/blog/macbook-neo/minecraft_m5pro_poster.webp" aria-label="Minecraft on M5 Pro" controls playsinline preload="metadata" width="960" height="540"></video>

Many other games work already. Counter-Strike 2 runs at 70 FPS (for now) on High settings, and more on Medium and Low on M5 Pro.

<video src="/blog/macbook-neo/cs2_m5pro.mp4" poster="/blog/macbook-neo/cs2_m5pro_poster.webp" aria-label="CS2 on M5 Pro" controls playsinline preload="metadata" width="960" height="540"></video>

Moreover, our Vulkan driver works really well on base M5, M5 Max and M5 Ultra too, thanks to Thomas[^sithglan], Erik[^erik] and Jeff[^jq]. On top of Borealis Vulkan, GPU matrix units (NAX), and ANE prefill, Erik's [aurora-lily](https://github.com/aurora-silicon/aurora-lily) port on M5 Max now hits 139 tokens/sec on Qwen3.8-Flash-Next (q4-xl) and 165–208 tokens/sec on 8-bit Qwen4-35B-A3B across 1K–16K context, outpacing macOS Metal/MLX on 8 of 9 benchmarked models (1.39× geomean; full benchmarks [here](https://weirdware.io/aurora/lily.html))!

## What's in flight

A lot has moved since we started writing this.

Ryan ported macOS's speaker tuning on top of Saku's[^saku] proof-of-concept scripts into speakerguardd v2, so Linux sounds like macOS too and new Macs get protected speakers on day one.

Ryan brought the Neural Engine up across M1 through M6 and Neo, building on Joshua Warren's[^joshua] driver, and shipped [camera-denoise](https://github.com/aurora-silicon/camera-denoise) (matching macOS's temporal + low-light webcam denoising), with background blur, Center Stage framing, mic noise suppression, and local live captions in progress. On top of that, Bartosz (niteria)[^niteria] built [vane](https://github.com/aurora-silicon/vane), a formally verified Lean 4 compiler and runner for the Apple Neural Engine on Linux.

All of the M5 work builds on Dj's[^dj] groundwork on M5 Pro. Thomas Glanzmann (sithglan)[^sithglan] has the MacBook Air M5 and Mac mini M6, Erik[^erik] the M5 Max MacBook Pro, and Jeff[^jq] with Erik the M5 Ultra Mac Studio. Miguel (Ace)[^ace] wrote the first Mac mini M6 GPU backend — and the Mac mini M6 is now installer-tested with working GPU, ray tracing, ANE, video decode/encode, Bluetooth, and SEP. The OLED M5 Pro MacBook Pro is also up with HDR, VRR, touchscreen, and GPU neural accelerators.

The M4 Pro MacBook Pro runs our kernel daily. Jonathan Goyvaerts[^jonathan] started it, and he and Ryan are taking it much further, for example refining, polishing and adding features such as working HDR and VRR on internal and external panels. Jonathan also has D3D12 fixes for vkd3d-proton and compile fixes from games like Astro Bot and Diablo IV. AxxzyWasTaken[^axxzy] has been testing and improving gaming on M4 Max and Erik is working on M3 Pro MacBook Pro and M4 MacBook Air, while Justin Pfister[^jjrpf] and Satya[^satchlj] are working on M2 and M3. Artyom Astafurov[^astaff] did much of the M4 Max bring-up: the GPU, Touch ID, external displays, camera, Neural Engine and parts of sleep.

On Neo, hardware video encoding, AV1, and ProRes are in and the thermal framework follows macOS's policy. Deep sleep made it in just in time, more on that next. SEP and Touch ID are supported across the lineup (including multi-user support, LUKS disk unlock, and Passkeys), and Thunderbolt/USB4 PCIe tunneling and eGPUs are working too. Fedora, Arch Linux ARM, Omarchy, Debian, Ubuntu, and NixOS (with Michal[^michal] maintaining NixOS) all share our unified kernel and installer, with live binary packages. Beyond Linux, we've also started open-sourcing pieces like a Rust [APFS kernel driver](https://github.com/aurora-silicon/apfs) and [isim](https://github.com/aurora-silicon/isim) for running Apple's iOS Simulator natively on arm64 Linux.

## One more thing...

A long-standing problem in the Apple Silicon Linux ecosystem has been power management. Sleep on Linux has never been real sleep, which makes the standby time ridiculous, and you can never leave it asleep overnight. It cannot be that hard to poke the right things and make the system _actually_ sleep. This is 100% one of the most essential features of MacBooks. Unless you shut it down, but let's be real, no one is doing that each time.

How do we start? Let's look at what we've got here. Asahi supports at least `s2idle`: the cores can sleep using `wfi`, and a lot of hardware is stopped or put to sleep, like the display, Wi-Fi and Bluetooth. On MacBook Neo, that still leaves you at around 1.4 W, and no matter how many more knobs you turn, there is a limit to this. The furthest that got us was turning off DCP's power domain itself, literally shutting the coprocessor and related power domains down, which brings power usage down to around 0.7 W during sleep.

If you ask an agent to do this, it will try cutting corners like this. But the real deal is deep sleep that macOS does. We _have_ to learn how it does that and just implement it in Linux!

My initial goal was to get macOS running under the hypervisor. We already had that using an SPTM emulator - but I wanted to redo it for the sake of a cleaner approach. In normal boot mode, GXF is unlocked and hardware SPRR is available, and as Nick noted, Apple Silicon's nested virtualization supports the private ISA features needed to virtualize the entire macOS stack including real SPTM. We can set up GXF and have real GL2 going in Aura. It took about 2 days to get this thing going, and here is the new approach in a nutshell:

- Instead of emulating SPTM, we run the real SPTM binary, virtualized at GL1 (as we run XNU at EL1 under hypervisor)
- Using nested virtualization, we can make XNU think it's running in EL2 normally, and SPTM think it's in GL2 but both are physically in EL1 and GL1 respectively
- We need to have context switching between TXM/XNU/SPTM since all run at the same physical exception level, so some sort of save/restore is needed there otherwise there is state loss/corruption
- Secure Kernel / Exclaves also needed a bit more handling for context switching but mostly worked out of the box

With everything in place cleanly, macOS boots under the Aura hypervisor with Secure Kernel up. Great. Now that I feel happy about the hypervisor, let's see what happens when macOS tries to sleep.

The screen goes off and then it resets in 5 s, back to proxy. WTF!?

I was stuck there for some time until I realized one thing: when committing sleep, macOS essentially does this:

- Tells all coprocessors to shut down / sleep, so they stop cleanly
- Arms a 5 s watchdog in the AON (always-on) domain, which resets the machine if it doesn't reach a proper sleep state
- Commits the sleep which is essentially a few PMIC (what Apple calls the PMU) writes, arms wake sources (it's just like a filter, what can wake up the AP) + sets `S3_5_C15_C6_2` bits 0 and 63 to enable deep WFI, then all cores just do WFI
- PMIC cuts off the power rail to the SoC after the cluster is down in deep WFI

Essentially, most of the things which can be powered off, go off. What needs to stay awake are explicitly AON domains so we don't touch them. A lot of coprocessors like MTP (which can wake the AP), AOP, etc. are always on, and some USB domains with an `_AON` suffix stay on for purposes like wake from USB.

Now clearly, macOS knows how to program its sleep. The only difference is the hypervisor here. It had something to do with Aura not power gating the boot core, and keeping the DebugUSB link on, which makes AON panic and think the system is in an inconsistent state. The sleep engine program which you can read from NUB SRAM is tiny and predictable. It has a couple of endless waits, and if the program doesn't end, that's what makes AON panic. That's the 5 s reset. Trapping too much to trace could make the 5 s timeout hit on macOS because the sleep commit was too slow, but it's possible to just not arm that watchdog entirely.

After fixing those, macOS gets into sleep. But it doesn't wake up, great. Fortunately, it puts together some nice panic reports for us telling us what exactly broke! The very first one was a Secure Kernel state corruption, which turned out to be, again, the hypervisor just not saving the state of the register banks it maintains for each world, XNU / SPTM / TXM, so it caused some state loss. A couple more fixes like that later, and wow, macOS can sleep under the hypervisor! And when it wakes, Aura's debug link comes right back on letting us trace the wake sequence as well.

There's more going on behind the scenes. On wake, a reconfig engine restores SoC state, and iBoot jumps back to its reset vector and enters Aura stage 1 at RVBAR. One special case needs handling here: Linux needs a way to resume, but RVBAR is locked and set in stage 1, so Aura implements an S2R mailbox which lets Linux resume. Like the sleep program, the reconfig engine's program is readable from NUB SRAM, where iBoot builds it.

Now that we could trace what macOS does to commit sleep and to wake, we could implement deep sleep in Linux. That was pretty much it, but agents still miss a lot of the little things. I'm glad I hand held them, otherwise it would have taken way longer. There are many little gotchas. Linux doesn't talk to everything macOS does, and skips many messages it doesn't need. After wiring up all of those fixes in each driver to implement a suspend / wake sequence for all coprocessors, and all the MMIO to properly restore state, everything just works. The system goes to real deep sleep, and it wakes up perfectly.

How did I automate most of this? `sudo pmset relative wake 10 && pmset sleepnow`! This lets you schedule a wakeup in X seconds (X = 10) and make the system sleep, on macOS. Under the hood, it writes to the PMIC, so by tracing the PMIC, I figured out how to replicate it on Linux as well. There are some other useful pmset options, like disabling Wi-Fi wake, to get clean, interruption-free measurements.

There were some painful things when doing bring-up on the Linux side. At first the ANS (NVMe controller) firmware would not talk, but that was because of missing GPIO state save/restore across suspend. Then it wouldn't train PCIe links due to, again, state not being restored. Debugging the vague silent errors or errors that make no sense in firmware was tricky. Another interesting bit here is that sleeping PMP or `gfx`/`gfx1` is a one-shot thing and they never come back until a full SoC power reset that the PMIC does on deep suspend. But I think this might be a way to improve GPU iteration times too, if GFX firmware crashes, could we just sleep and wake to fresh GFX? Not sure, maybe.

Neo now averages 0.05 W in sleep, down from 1.4 W, about 1/28 of the previous draw. Yeah, that's a pretty damn big difference and a huge deciding factor whether you would ever put Linux on your MacBook or not.

Deep sleep ships on day one, in this release. It runs on Aura, since raw boot keeps the sysreg it needs locked (on M1–M3 it doesn't, so nothing ever stood in the way there). Thanks to Bartosz[^niteria] and Axxzy[^axxzy], it has been ported to the M4 series and verified to work on M4, M4 Pro and M4 Max, and it has since been brought up across M1, M2, M3, and M5 Macs as well. It is still rough on some of them: M4 Pro gets it with the first update after the beta, M4 Max follows later, and a few models can restart instead of waking, so save your work before closing the lid.

## That's a wrap (for now)

There's a lot we've glossed over here. Touch ID bring-up, Aura and its normal boot mode, and the M5 and M6 bring-up sagas all really deserve write-ups of their own.

It's not perfect yet, but we've polished it as much as we could in such a short time, and we'll keep at it.

Give us a little more time. We will not disappoint. We use AI heavily and we're open about it: agents do a lot of the legwork, and we steer, review and test.

The community is welcome to experiment with everything we've made so far at a larger scale, make improvements, send PRs, and push the performance and experience of Linux on Apple Silicon further.

To try it yourself, download the installer from [aurorasilicon.org](https://aurorasilicon.org). The [beta announcement](/blog/aurora-beta) has all the details.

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
[^iconidentify]: [iconidentify](https://github.com/chriskearney/omarchy-m1-video) on GitHub.
[^cody]: Cody Ho's M4+ hypervisor work in m1n1 #622 and his [SPTM and exclaves docs](https://github.com/ADevWithAnIdea/apple-silicon-re). He later wrote up his side in [I Came, I Prompted, I Left Part 1](https://codyho.dev/blog/hypervisor-macbook-neo/).
[^jq]: Jeff Queisser, [funkzy](https://github.com/funkzy) on GitHub.
[^erik]: Erik, [erikwb](https://github.com/erikwb) on GitHub.
[^joshua]: Joshua Warren, [joshuaswarren](https://github.com/joshuaswarren) on GitHub.
[^sithglan]: Thomas Glanzmann, [sithglan](https://github.com/sithglan) on GitHub.
[^astaff]: Artyom Astafurov, [astaff](https://github.com/astaff) on GitHub.
[^axxzy]: [AxxzyWasTaken](https://github.com/AxxzyWasTaken) on GitHub.
[^jjrpf]: Justin Pfister, [JJRPF](https://github.com/JJRPF) on GitHub.
[^jonathan]: Jonathan Goyvaerts, [jgoyvaerts](https://github.com/jgoyvaerts) on GitHub.
[^michal]: Michal S., mchalunderscore.
[^saku]: Saku, whose proof-of-concept scripts are the basis of our speaker tuning extraction.
[^nick]: Nick Chan ([asdfugil](https://github.com/asdfugil) on GitHub), who shared Apple Silicon hardware facts (without looking at our code) around per-process page sizes, Rosetta CPU features, system registers, FEAT_LRCPC behavior, and virtualizing SPTM via nested virtualization.
[^gpubench]: Benchmarks and results are published in [aurora-silicon/gpubench](https://github.com/aurora-silicon/gpubench).
