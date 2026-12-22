---
title: "The Aurora Beta is here"
description: Linux for Apple silicon Macs, from M1 to M6 and the MacBook Neo, with the distribution you like.
date: 2026-12-22
authors: [Ryan Murray]
---

**The Aurora Beta is open to everyone.** Aurora brings Linux to Apple silicon Macs, and today you can install it on yours. It sits next to macOS, so you keep both.

## Your Mac

Aurora runs on Macs with **M1, M2, M3, M4, M5 and M6** chips, and on the **MacBook Neo**. You need macOS 27.2 or later. The [hardware validation board](https://github.com/aurora-silicon/hardware-validation) shows what works on each model. Check yours first. The M3 Ultra Mac Studio has no picture yet.

## What works

- **Graphics:** our own Vulkan 1.4 and OpenGL 4.6 drivers, with hardware ray tracing and mesh shading on most Macs with M3 or newer (not yet on the MacBook Neo).
- **Games and x86 apps:** Steam, Proton and Windows games, sped up by the same processor features Rosetta uses. No virtual machine needed.
- **Displays:** ProMotion on the MacBook Pros that have it, HDR on the built-in screen of MacBook Pros with M3 or newer, and external monitors over USB-C, Thunderbolt and HDMI, with sound.
- **A desktop that fits your screen:** Linux knows the exact shape of your screen, and our GNOME top bar wraps neatly around the notch or pill and the rounded corners. Don't want it? `aurora-control notch off` hides it live, `on` brings it back.
- **Video:** hardware decoding of H.264, HEVC, VP9, and AV1 where the chip has it, plus hardware encoding and ProRes.
- **Sleep:** real deep sleep on many Macs, though not yet on those with M3 Max, M3 Ultra, M4 Pro, M4 Max or M6. A MacBook Neo uses about 0.06 W with the lid closed.
- **Sound and camera:** speakers with our own protection, microphones, headphones, and the webcam with an on-screen privacy indicator.
- **Touch ID and the Secure Enclave** on every Mac that has them, side by side with macOS.
- **Neural Engine,** for on-device machine learning.
- **Thunderbolt and USB4** on every Mac that has it: docks, monitors, fast drives, a direct link between two Macs, and even external graphics cards. Macs with Thunderbolt 5 run at up to 80 Gb/s.
- **The everyday things:** Wi-Fi, Bluetooth, USB, SD cards, charging, battery limits, keyboard backlight and the trackpad.

## Pick your Linux

| Distribution | Desktops |
| --- | --- |
| **Omarchy** | Hyprland |
| **Fedora** | GNOME, KDE Plasma, minimal |
| **Arch Linux ARM** | GNOME, KDE Plasma, minimal |
| **Debian** | GNOME, KDE Plasma, minimal |
| **NixOS** | GNOME, KDE Plasma, minimal |
| **Ubuntu-based** | GNOME, minimal |

They all share one kernel, so your Mac's hardware works nearly the same whichever you choose. **Omarchy** is our flagship, made together with the [Omarchy team](https://omarchy.org).

## Please read this first

**This is a beta.** Expect bugs, quirks, the occasional regression, and in rare cases a Mac that has trouble starting Linux. Features may be missing if your Mac isn't marked on the [hardware validation board](https://github.com/aurora-silicon/hardware-validation).

We work hard to make every install as stable and reliable as we can. But we can only fully support the Macs our development team has, along with those our wider community helps us test.

## Get it

- **New to Aurora:** back up your Mac, download the installer from [aurorasilicon.org](https://aurorasilicon.org/download) and open it in macOS.
- **Coming from Asahi Linux:** you don't need to reinstall. [One command moves you to Aurora](https://aurorasilicon.org/download), and tells you if your boot loader needs one more step.
- **Already on Aurora:** update your packages.

**Save your work often, especially before you close the lid.** The [known issues](https://github.com/aurora-silicon/aurora-installer/releases/tag/v0.2.0-beta.3) list what to expect on each Mac. New builds will follow throughout the beta.

## Join in

Tell us how it runs on [Discord](https://discord.gg/DXmsSSc5aY) or [r/AuroraSilicon](https://www.reddit.com/r/AuroraSilicon), report bugs on [GitHub](https://github.com/aurora-silicon), and add your Mac to the [validation board](https://github.com/aurora-silicon/hardware-validation/blob/main/CONTRIBUTING.md). If you'd like to support the work, we're on [Open Collective](https://opencollective.com/aurora-silicon).

Aurora is the work of a lot of people. Thank you to Dj[^dj], Thomas[^sithglan], Erik[^erik], Bartosz[^niteria], Miguel[^ace], Satya[^satchlj], Joshua[^joshua], Jonathan[^jonathan], Axxzy[^axxzy], Liam[^liam], Eryk[^eryk], Jeff[^jq], Justin[^jjrpf], Michal[^michal], Saku[^saku] and Nick[^nick], and to everyone else who has written code, tested or reported bugs. Thank you to DHH[^dhh] and the [Omarchy team](https://omarchy.org), and to the Asahi Linux project, whose work Aurora is built on.

Want the introductory story behind it? Read [Hello World, Hello Neo](https://aurorasilicon.org/blog/hello-neo). Keep a close eye out in the following weeks for an in-depth dive into M1-M6 ;)

Ryan[^ryan]

<sub>The Ubuntu-based edition is not provided or endorsed by Canonical. Ubuntu is a registered trademark of Canonical Ltd.</sub>

[^ryan]: Ryan Murray, [RyanTheTide](https://github.com/RyanTheTide) on GitHub.
[^dj]: Dj, [DjDeveloperr](https://github.com/DjDeveloperr) on GitHub.
[^sithglan]: Thomas Glanzmann, [sithglan](https://github.com/sithglan) on GitHub.
[^erik]: Erik, [erikwb](https://github.com/erikwb) on GitHub.
[^niteria]: Bartosz Nitka, [niteria](https://github.com/niteria) on GitHub.
[^ace]: Miguel Cruz, [Acelogic](https://github.com/Acelogic) on GitHub.
[^satchlj]: Satya Benson, [satchlj](https://github.com/satchlj) on GitHub.
[^joshua]: Joshua Warren, [joshuaswarren](https://github.com/joshuaswarren) on GitHub.
[^jonathan]: Jonathan Goyvaerts, [jgoyvaerts](https://github.com/jgoyvaerts) on GitHub.
[^axxzy]: [AxxzyWasTaken](https://github.com/AxxzyWasTaken) on GitHub.
[^liam]: Liam, [LiamRay11](https://github.com/LiamRay11) on GitHub.
[^eryk]: Eryk Wieliczko, [erykwieliczko](https://github.com/erykwieliczko) on GitHub.
[^jq]: Jeff Queisser, [funkzy](https://github.com/funkzy) on GitHub.
[^jjrpf]: Justin Pfister, [JJRPF](https://github.com/JJRPF) on GitHub.
[^michal]: Michal S., mchalunderscore.
[^saku]: Saku, whose proof-of-concept scripts are the basis of our speaker tuning extraction.
[^nick]: Nick Chan ([asdfugil](https://github.com/asdfugil) on GitHub), who shared Apple Silicon hardware facts (without looking at our code) around per-process page sizes, Rosetta CPU features, system registers, FEAT_LRCPC behavior, and virtualizing SPTM via nested virtualization.
[^dhh]: David Heinemeier Hansson, creator of Omarchy, [dhh](https://github.com/dhh) on GitHub.
