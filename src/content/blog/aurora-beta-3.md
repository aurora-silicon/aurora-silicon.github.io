---
title: "Aurora Beta 3"
description: One kernel for every distribution, Ubuntu in the installer, working USB-C monitors on the MacBook Neo, and many fixes.
date: 2026-12-22
authors: [Ryan Murray]
---

Aurora Beta 3 is out. New here? Back up your Mac, then download the installer from [aurorasilicon.org](https://aurorasilicon.org/download) and run it from macOS 27.2 or later. Already on Aurora? Update your packages; you don't need to reinstall.

## What changed

- **One core for every distribution.** Fedora, Arch Linux ARM, Omarchy, Debian, Ubuntu and NixOS now share the same kernel (Linux 7.3) and the same speaker protection.
- **Ubuntu** is in the installer, with GNOME or as a minimal system.
- **MacBook Neo:** USB-C monitors work, open Wi-Fi networks work, and sound and microphone no longer fail on some Neos.
- **Graphics:** a new Mesa fixes corrupted textures on the M6 Mac mini, a ray tracing crash on M3, and wrong colours in some 3D games (Debian and Ubuntu get that last fix with their first update). Our own GPU driver now supports M1 and M2 too, and is about twice as fast as the Asahi driver in our benchmarks. It is opt-in there for now.
- **Sleep and restarts:** the M5 Pro no longer comes back from sleep with black screens, and restarting an M4 Pro or M5 Pro MacBook Pro several times in a row no longer ends on Apple's recovery screen.
- **Everyday fixes:** older Electron apps no longer crash, M1 and M2 GPUs no longer stall under heavy compute work, Hyprland no longer freezes on M4, and Omarchy joins the Wi-Fi networks you saved in macOS.
- **Installer:** pick the release channel on the first page, and continue an install after a restart. Install statistics are off unless you turn them on. Only the macOS installer sends them, and you can see the report first.

## Before you install

- **Save your work before you close the lid.** If something changes on a USB-C port just as the Mac goes to sleep, it can restart instead of waking. We saw this on an M4 MacBook Air; other Macs may be affected. Plug or unplug USB-C before you close the lid, or wait a few seconds after closing it.
- **M4 Pro, M4 Max and the 16-inch M3 Max with 16 CPU cores** stay on with the lid closed. Shut them down before you put them in a bag. An update for the M4 Pro is being tested now; the others follow later.
- **M4 Mac mini:** turn off automatic suspend. Sleep can end in a restart.
- **No sound from the speakers after installing?** Connect to the internet, then restart. They stay off until their protection is set up.
- **MacBook Neo:** it may not charge from a USB-C monitor or dock. Use the charger alone. Ray tracing isn't available in this Beta.

Every known issue, with what to do about it, is in the [release notes](https://github.com/aurora-silicon/aurora-installer/releases/tag/v0.2.0-beta.3). They also show which Macs we tested with which distribution.

## Tell us how it goes

Report bugs on [Discord](https://discord.gg/DXmsSSc5aY), [r/AuroraSilicon](https://www.reddit.com/r/AuroraSilicon) or [GitHub](https://github.com/aurora-silicon). If you run Aurora on a Mac we don't have, tell others what works on the [hardware validation board](https://github.com/aurora-silicon/hardware-validation) ([how](https://github.com/aurora-silicon/hardware-validation/blob/main/CONTRIBUTING.md)).

Thanks to everyone who tested Beta 2 and sent reports, and to Dj, Thomas, Erik, niteria and the Omarchy team for their work on this one.

Ryan
