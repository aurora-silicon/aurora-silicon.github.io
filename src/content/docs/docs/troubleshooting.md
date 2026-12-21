---
title: Troubleshooting
description: Known Aurora Beta 2 problems, what you may notice, and what to do about them.
---

These are known problems in Aurora Beta 2, with a workaround for each. The release notes list every known issue. Check the [hardware validation board](https://github.com/aurora-silicon/hardware-validation) for your Mac's current status before you report a new problem.

## The Mac starts the wrong installation or seems stuck at startup

**What you may notice:** after an install, the Mac starts macOS, another Linux installation, or an installation that never finishes starting, instead of the Aurora installation you just made.

**Why:** the Mac starts its default startup volume. With more than one installation on the Mac, the default can be a different volume from the one you expect.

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

**What to do:** unplug the monitor or dock and use the charger alone. Check that the battery shows "Charging". Restarting with the dock attached sometimes helps, but not reliably.

macOS also failed to charge from the monitor we tested.

**Tracker:** [linux#7091](https://github.com/aurora-silicon/linux/issues/7091)

## Debian: "Disk Capacity: Unknown" in GNOME Settings

**Affected:** Debian installations with GNOME. Other distributions are not affected.

**What you may notice:** the About page in GNOME Settings shows "Disk Capacity: Unknown".

**Why:** the UDisks version in the Debian images reports the size of the Mac's internal SSD as 0. Only the displayed value is wrong: the disk and your files are fine.

**What to do:** nothing is needed. The fix is a rebuilt `udisks2` package (`2.11.2-1+aurora2`) that arrives with your normal updates once it is published. To see which version you have:

```sh
apt policy udisks2
```

Versions `2.11.2-1+aurora2` and `2.12.0` or later report the correct capacity.

**Tracker:** [debian-aurora#259](https://github.com/aurora-silicon/debian-aurora/pull/259)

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
