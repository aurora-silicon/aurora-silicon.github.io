---
title: "Aurora Beta 3"
description: One kernel, one Mesa and one speaker stack for every distribution, Ubuntu on the Beta channel, and most Beta 2 issues fixed.
date: 2026-12-22
authors: [Ryan Murray]
---

Aurora Beta 3 is out. Download the installer from [aurorasilicon.org](https://aurorasilicon.org/download) and run it from macOS 27.2 or later. Already on Aurora? Update your packages; you don't need to reinstall.

## What changed

**Every distribution now shares the same core:** the same kernel, the same Mesa and the same speaker protection, whether you pick Fedora, Arch Linux ARM, Omarchy, Debian, Ubuntu or NixOS.

- **Ubuntu is on the Beta channel,** in GNOME and Minimal, next to Fedora, Arch Linux ARM, Debian and NixOS (each in KDE, GNOME and Minimal) and Omarchy.
- **Graphics:** new Mesa on every distribution. It fixes the M6 Mac mini's texture corruption and a ray tracing crash on M3, and Flatpak apps now use the system's GPU driver. Our own GPU kernel driver, drm/aurora, runs M3 and newer. Its M1 and M2 support is merged too: it fails no conformance test the Asahi driver passes and is about twice as fast in our benchmarks. On M1 and M2 it is opt-in for now and becomes the default in a later update.
- **Speakers:** speakerguardd v2 is the only speaker stack, everywhere. Debian and Ubuntu no longer carry the old Asahi speaker graphs. The switch to v2 now works on the second try, and sound no longer goes to an external monitor by default.
- **MacBook Neo:** every Neo gets sound, microphone and a fast login, also when its light sensor calibration can't be read.
- **Fixes:** older Electron apps no longer crash, the M1/M2 GPU no longer stalls under heavy compute, Hyprland no longer freezes on M4, Omarchy joins your saved Wi-Fi on first boot, an interrupted disk encryption resumes, and NixOS opens the firewall when you turn on SSH.
- **Installer:** you can pick the release channel on the first page. Install statistics are optional and off unless you turn them on; you can see the report before it is sent.

## Tested on

We are booting every Beta 3 image on our eight lab Macs: M1 Pro, M2 (MacBook Air and Mac mini), M3, M4, M4 Pro, M5 Pro and the MacBook Neo. So far 28 of 120 image-and-Mac checks have passed (two clean boots to the desktop each). Another 4, all on the M4 Pro, also started twice, but only after we reset the Mac by hand (see Known issues). The rest are not finished; the final count goes here on release day. The full table is in the [release notes](https://github.com/aurora-silicon/aurora-installer/releases/tag/v0.2.0-beta.3), and every Mac model's status is on the [hardware validation board](https://github.com/aurora-silicon/hardware-validation).

## Known issues

The full list with workarounds is in the [release notes](https://github.com/aurora-silicon/aurora-installer/releases/tag/v0.2.0-beta.3). The ones you're most likely to hit:

- **Just set up macOS 27.3 with FileVault?** Restart macOS once before you run the installer, or it can keep asking for your password.
- **Deep sleep can restart some Macs:** the M4 Mac mini, an M2 MacBook Air with a USB-C monitor and charger attached, and M1 Pro MacBook Pros with the lid closed. The release notes say what to do on each.
- **M4 Pro MacBook Pro, and probably M5 Pro:** after about five restarts within a few minutes, the Mac can stop on Apple's screen saying macOS needs to be reinstalled. It waits there until you restart it. Don't reinstall or erase anything: hold the power button until it turns off, then start it again.
- **M4 Pro, M4 Max and the 16-inch M3 Max with 16 CPU cores:** deep sleep doesn't work yet, so the Mac may stay awake with the lid closed. The release notes show how to use light sleep.
- **M5 Pro and M5 Max:** after some deep sleeps the screens can stay black, and only a forced shutdown helps. Save your work before you close the lid, or use light sleep.
- **MacBook Neo on a USB-C monitor or dock that also supplies power:** the Neo may not charge from it (after a re-plug, sometimes after a start), and may then also ignore a charger in its other port. Unplug the monitor or dock and use the charger alone. macOS also didn't charge from the monitor we tested.
- **MacBook Neo:** ray tracing isn't available in this Beta. Games run without it.
- **MacBook Neo with a monitor attached at start-up:** now and then the monitor isn't detected. Unplug its USB-C cable and plug it in again.
- **No sound from the speakers after installing?** Connect to the internet, then restart. The speakers stay off until their protection is set up.
- **M3 Pro MacBook Pro and 15-inch M5 MacBook Air:** turn the speakers on once with `sudo aurora-speaker-upgrade` and a restart.
- **Volume keys do nothing after the speakers turn on:** pick your Mac's speakers once in Sound settings.

## Next

Linux 7.4 is on our kernel's main branch and boots on all eight lab Macs. It comes as an update after Beta 3.

## Tell us how it goes

Bugs go to [Discord](https://discord.gg/DXmsSSc5aY), [r/AuroraSilicon](https://www.reddit.com/r/AuroraSilicon) or [GitHub](https://github.com/aurora-silicon). If Aurora runs on a Mac we don't have, a pull request on [hardware-validation](https://github.com/aurora-silicon/hardware-validation) ([how](https://github.com/aurora-silicon/hardware-validation/blob/main/CONTRIBUTING.md)) helps the next person decide.

Thanks to everyone who tested Beta 2 and sent reports, and to Dj, Thomas, Erik, niteria and the Omarchy team for the work in this one.

Ryan
