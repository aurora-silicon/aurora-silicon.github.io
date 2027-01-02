---
title: Aurora Linux FAQ
description: Common questions about installing, using, updating and troubleshooting Aurora Linux.
---

## Before installing

### 1. What version of macOS do I need?

Install all available macOS updates before starting. A fresh Aurora installation requires macOS 27.2 or newer. See [Download](https://aurorasilicon.org/docs/download/).

### 2. Is my Mac supported?

Check the [device support page](https://aurorasilicon.org/devices/) and the release notes for your exact model. The installer does its own compatibility check before proceeding. Support varies between models and individual features.

### 3. How much disk space should I allocate?

Leave enough room for your games, applications and files, as well as space for macOS updates. The installer recommends about 38 GB of free space for macOS. Its available-space figure can differ from Finder's.

The installer reserves space on macOS side to keep updates functional. It is not possible to bypass that limit for safety reasons. Before installing Linux, Aurora Installer needs to use Apple's tools to shrink APFS and make space. Those tools can sometimes allow less shrinkable size due to stuff like Time Machine backups.

### 4. Can I enlarge my Linux partition later?

The supported route is to back up your Linux data, remove the existing installation, then reinstall with more space. Simply shrinking macOS again does not necessarily create contiguous space that Linux can use.

In future, we will consider an easier route since it is a common ask. Contributions are welcome.

### 5. Can I install Aurora on an external SSD?

The current installer is intended for installations on the internal drive, alongside macOS. Do not assume an external-drive boot installation is supported.

In future, we will consider making this an officially supported option. Contributions are welcome.

### 6. Can I remove macOS and dedicate the whole disk to Linux?

Keep macOS installed. Removing it risks losing the supported recovery path and could leave a full device erase as the only way to recover. See [installer #423](https://github.com/aurora-silicon/aurora-installer/issues/423).

We are working on adding support for Single Boot installs.

### 7. What happens after the installer finishes?

Follow [Finish installation in Recovery](https://aurorasilicon.org/docs/recovery/). Shut down completely, then hold the power button until Startup Options appears. Select Aurora and complete its approval process. If the Mac says macOS needs reinstalling during this step, do not reinstall or erase it; follow the recovery guide instead.

## Sound

### 8. Why are my built-in speakers silent?

First check whether your model's speakers are supported, then install the latest Aurora updates. On supported models that do not need manual setup, the January 1 update prepares speakers after the first sign-in. For other models, try `sudo aurora-speaker-upgrade` if the speakers are not working. Do not select the raw speaker device.

### 9. Which Macs have working speakers and headphone jacks?

Use the current [device support page](https://aurorasilicon.org/devices/). Bluetooth or USB audio, wired headphones where supported, and audio through an appropriate external display are alternatives.

### 10. Do I have to re-pair AirPods when switching operating systems?

Aurora's Bluetooth synchronization is intended to import compatible pairings from macOS. Whether a particular AirPods pairing survives switching both ways is not yet established. Avoid re-pairing repeatedly until the supported workflow is confirmed.

Confirm with [aurora-btsync](https://github.com/aurora-silicon/aurora-btsync) and physical AirPods testing.

## Steam and gaming

### 11. How do I install Steam?

Install all Aurora updates first. The package commands in the candidate notes are:

| Distribution | Command or configuration |
| --- | --- |
| Fedora 45 | `sudo dnf install steam` |
| Arch Linux ARM | `sudo pacman -Syu steam` |
| Debian and Ubuntu | `sudo apt install steam` |
| NixOS | `programs.steam.enable = true;` in your system configuration |

On Ubuntu, new installations may also need the x86 root filesystem package, `fex-emu-rootfs-ubuntu`, for native x86 Linux games.

### 12. A Windows game closes immediately. What should I try?

Update Aurora and Steam together, restart, and check the game's Compatibility settings. Use the Aurora Proton version available for your distribution rather than assuming a version number remains current.

### 13. Why is the first game launch slow or stuttery?

The driver and game may need to compile shaders when they encounter them for the first time. Later runs can reuse cached work, but driver updates may invalidate some caches and trigger compilation again. The time varies considerably by game and computer.

### 14. Can I play games that use anti-cheat?

It depends on the game publisher's Linux and compatibility-layer support. [Are We Anti-Cheat Yet?](https://areweanticheatyet.com/) is a useful starting point, but a working result on another Linux PC is not proof that the game runs on Aurora. Check game-specific compatibility reports. Typically, Linux ARM64 Anti-Cheat is non-existent.

### 15. Why does pacman return a 404?

The repository database may be older than the files on the server. On Arch Linux ARM, refresh and upgrade the installed system while installing the package, using `sudo pacman -Syu package-name`. Avoid a partial upgrade. Omarchy users should normally use its own updater.

## Wi-Fi and Bluetooth

### 16. Why isn't my 6 GHz Wi-Fi network visible?

The regulatory country code must be configured. Try connecting to a 2.4 or 5 GHz network first. On platforms with iw installed, `sudo iw reg set XX` sets the regulatory domain for the current session; replace XX with your actual country code. Your access point must use a security mode permitted for 6 GHz, such as WPA3.

### 17. Why is Wi-Fi slower on my M5 MacBook Air?

Install current Aurora updates. The recent releasees included improvements to Wi-Fi downloads and latency. This does not establish a fix for every slow connection, especially where the access point or signal quality differs. Report any issues on GitHub/Discord if you encounter on latest version.

## Display, keyboard and trackpad

### 18. Can I use the screen area beside the notch?

The candidate notes document `aurora-control notch on` to enable it and `aurora-control notch off` to restore the normal behavior. See the [Aurora platform tools](https://github.com/aurora-silicon/aurora-platform) for current options.

### 19. How do I make everything on screen larger?

Use your desktop's display scaling setting rather than lowering the physical resolution. If a resolution change causes a black screen or a missing pointer, check [Troubleshooting](https://aurorasilicon.org/docs/troubleshooting/) and the known issues for your model.

### 20. Where is Alt on my Mac keyboard? How do I open a text console?

Option (⌥) acts as Alt. To reach a Linux text console on a MacBook, try Control + Option + fn + F3. Some models and desktop setups may behave differently.

### 21. How do I set up Touch ID?

Where fingerprint authentication is supported, look in KDE/GNOME's Users settings or use the fprintd tools. The usual terminal commands are `fprintd-enroll` and `fprintd-verify`. You may still need your password at startup/first login.

## Battery, sleep and memory

### 22. How long does the battery last compared with macOS?

Battery life depends on your Mac, desktop, brightness and workload. Try the power-saving profile and a comfortable lower brightness. If your Mac's battery life is shorter than expected, please open an issue with details on GitHub or report on our Discord.

### 23. Can I stop charging at 80%?

On supported GNOME systems, look for battery charging or battery-health options in Settings > Power. The candidate notes observed a “Preserve Battery Health” option. Availability depends on the desktop, model and power-management software.

### 24. Is my Mac using deep sleep?

Run `cat /sys/power/mem_sleep`. The mode shown in square brackets is the selected suspend mode. After a sleep cycle, `sudo dmesg | grep "suspend entry"` can help identify the mode used. Check the model's supported sleep states in the device reports.

### 25. Why does Linux report less RAM than the Mac's advertised capacity?

The firmware and hardware reserve some memory, and Linux reports usable memory rather than the full installed amount. The amount varies by model and configuration; a modest difference is expected.

On M5 and later especially with MTE enabled, the kernel reserves a larger portion of memory for security and integrity. This is normal and expected behavior.

## Updating, recovery and removal

### 26. How do I update Aurora?

Use the normal updater for your distribution, then restart when the update requires it. A new installer is not necessary for existing installations.

| Distribution | Update method |
| --- | --- |
| Fedora 45 | `sudo dnf upgrade --refresh` |
| Arch Linux ARM | `sudo pacman -Syu` |
| Omarchy | `omarchy update` in a terminal |
| Debian and Ubuntu | `sudo apt update && sudo apt upgrade` |
| NixOS | `sudo aurora-update` |

### 27. Can I update macOS after installing Aurora?

Usually it is safe. But wait for us to confirm first for major macOS releases. Minor/patch releases will be okay.

Due to the way platform is designed with multiple OSes in mind, system firmware is always backwards compatible, and OS firmware is pinned in our stub.

### 28. How do I remove Aurora and reclaim its disk space?

Back up anything you want to keep. Open the current Aurora Installer in macOS and use its Erase Linux workflow for the correct installation. Read the removal warnings before proceeding; if the installer refuses or leaves a partition, do not delete it manually without identifying it.

### 29. Why is Omarchy no longer installed by the Aurora app?

Omarchy offers a separate [installer for Apple silicon](https://omarchy.org/#install).

### 30. Can I install Windows through the Aurora Installer?

Not with the currently released installer. Windows support is still developmental.
