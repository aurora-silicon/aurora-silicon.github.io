---
title: Troubleshooting
description: Known Aurora Beta 4 problems, what you may notice, and what to do about them.
---

These are known problems in Aurora Beta 4, with a workaround for each. The [Beta 4 release notes](https://github.com/aurora-silicon/aurora-installer/releases/tag/v0.2.0-beta.4) list every known issue. Check the [hardware validation board](https://github.com/aurora-silicon/hardware-validation) for your Mac's current status before you report a new problem.

## MacBook Neo: updating macOS and Wi-Fi during downloads

**Affected:** MacBook Neo (J700), all distributions.

**What you may notice:**

- An older Aurora installation on some MacBook Neo units can stop at the Aurora logo after a macOS update. New installations from the Aurora installer use the fixed images again (with software video encoding on affected units for now). Omarchy images from omarchy.org do not have this fix yet, so MacBook Neo owners should wait before installing Omarchy from omarchy.org.
- Wi-Fi can disconnect during large downloads. The system update of 27 December repairs this for Fedora 45, Arch Linux ARM, Debian, Ubuntu and NixOS. The installation images still have the old driver.

**What to do:**

- If Aurora already runs on your MacBook Neo, install all Aurora updates and restart **before** updating macOS.
- If an earlier installation stopped at the Aurora logo, hold the power button until the Mac turns off, hold it again until the startup options appear, choose macOS, and install with the current installer (`v0.2.0-beta.4.1`).
- After a new installation, install all updates first and restart; until then, a USB-C network adapter or a phone connected by USB helps if Wi-Fi drops during downloads.

## External drives on a USB-C dock or hub

**Affected:** All Macs with a drive connected through a USB-C dock or hub.

**What you may notice:** after waking from sleep, replugging, or unplugging or turning off a monitor on the dock, a drive on the dock may disconnect once more after a few seconds. This was found in the driver code; no data loss has been reported.

**What to do:** with a drive on a dock, eject it before you put the Mac to sleep or unplug the screen, until the fix is out.

## Recovery user missing after choosing Startup Disk

**Affected:** Installations where Aurora was chosen in macOS Startup Disk and the Mac restarted before the installer's last step in Recovery was finished.

**What you may notice:** macOS Recovery may not list your Aurora account, or may ask to activate the Mac. Aurora itself still starts.

**What to do:** Keep macOS on the disk. The next installer version is planned to finish setting up the recovery user from macOS, without needing to return to Recovery.

## The Mac starts the wrong installation or seems stuck at startup

**What you may notice:** after an install, or after a macOS update, the Mac starts macOS, another Linux installation, or an installation that never finishes starting, instead of your Aurora installation.

**Why:** the Mac starts its default startup volume. With more than one installation on the Mac, the default can be a different volume from the one you expect. A macOS update can also make macOS the default startup disk again. If your next start into Aurora is a one-time start (for example, choosing Aurora in Startup Options without **Always Use**), the change only shows up on a later restart, which can look as if an Aurora update caused it.

**What to do:** set the Aurora volume as the default. It is named "Aurora", or "Aurora" followed by the distribution name.

- **From macOS:** open System Settings > General > Startup Disk, select the Aurora volume, then click Restart.
- **From Startup Options:** shut down the Mac. Press and hold the power button until "Loading startup options" appears. Select the Aurora volume, hold the Option key and click **Always Use** to make it the default, then start up from it.
- **From Linux, once Aurora is running:** list the startup volumes (the default is marked with `*`), then set the default by name or number:

  ```sh
  sudo aurora-bless --list-volumes
  sudo aurora-bless --set-boot "Aurora"
  sudo aurora-bless --get-boot
  ```

  Use the name from your own list. `--get-boot` prints the current default. To pick a volume for the next startup only, add `--next` to `--set-boot`. `sudo aurora-bless --set-boot-macos` makes macOS the default again.

**Tracker:** [debian-aurora#247](https://github.com/aurora-silicon/debian-aurora/issues/247) (startup disk falls through to another installation)

## MacBook Neo: does not charge from a monitor or dock

**Affected:** MacBook Neo (J700) with a USB-C monitor or dock that can also supply power.

**What you may notice:** the battery shows "Not charging" and slowly runs down, although the monitor or dock is connected. This can happen after you plug it back in, and sometimes after a start. The Mac may then also ignore a charger in the other port.

**What to do:** unplug the monitor or dock and use the charger alone. Check that the battery shows "Charging". If you only have the monitor, shut the Mac down and start it again. That works more often than a restart.

macOS also failed to charge from the monitor we tested.

**Tracker:** [linux#7091](https://github.com/aurora-silicon/linux/issues/7091)

## External GPU: sleep and unplugging

**Affected:** Macs with an external GPU (eGPU) connected over Thunderbolt or USB4.

**What you may notice:** with an eGPU attached, the Mac can fail to wake from sleep, or wake with the eGPU no longer working. Disconnecting an eGPU while the system is running can hang the Mac.

**What to do:**

- While an eGPU is attached, turn off automatic suspend in your desktop's power settings, and don't put the Mac to sleep.
- Shut down before you connect or disconnect an eGPU.

Sleep and hot-unplug with an eGPU are still being tested. The [external GPU results](https://github.com/aurora-silicon/hardware-validation/blob/main/Features.md#egpu) on the hardware validation board show what has been verified on each Mac.

On some Macs, restarting or shutting down with an eGPU still attached can also hang until the Mac resets itself. If that happens, wait for it, or hold the power button to turn the Mac off.

**Trackers:** [linux#5793](https://github.com/aurora-silicon/linux/issues/5793) (unplugging an eGPU while running), [linux#4767](https://github.com/aurora-silicon/linux/issues/4767) (restart or shutdown with an eGPU attached). Sleep with an eGPU attached has no tracker of its own yet.

## External GPU only: no picture until the system has started

**Affected:** Macs whose only monitor is connected to an external GPU.

**What you may notice:** the screen stays blank until the system has started. If your disk is encrypted, the passphrase prompt is not shown.

**What to do:** unlock using the built-in display or a monitor on one of the Mac's own ports. Or type your passphrase blind and press Return.

**Tracker:** [fedora-aurora#977](https://github.com/aurora-silicon/fedora-aurora/issues/977)

## Reporting a problem

If your problem is not listed here, follow the [support records guide](/docs/hardware/#reporting-a-test). Include your Mac's model and device ID, the distribution and software version, what you did, what you expected and what happened.
