---
title: Finish installation in Recovery
description: What to do after the Aurora Installer shuts down your Mac to finish setup in macOS Recovery.
---

Keep this page open on your phone before you shut down your Mac. Once your Mac turns off, the installer window is no longer visible.

## Steps

1. **Shut down your Mac** using the **Shut Down…** button in the installer (or Apple menu > Shut Down). Wait until the screen is completely off.
2. **Press and hold the power button** — don't just tap it. Keep holding until the screen says **Loading startup options**, then let go.
   - **MacBook:** the Touch ID / power key at the top right of the keyboard.
   - **Mac mini / Mac Studio / iMac:** the power button on the back (or underside on the 2024 Mac mini).
3. **Pick your Aurora volume** in Startup Options (named **Aurora** or your chosen Linux distribution), then click **Continue**.
4. **Click Finish Installation** (or **Approve**) in Recovery and sign in with your macOS administrator password.
   - If your Mac prompts for a recovery password for a new recovery account, enter it twice and click **Continue**.
5. **Wait for approval to finish** (this can take up to a minute), then let your Mac restart into Linux.

## If you see "macOS needs to be reinstalled"

**Don't reinstall macOS.** That screen appears if the power button was tapped briefly instead of held, so your Mac tried to start Aurora before Recovery approved its startup software.

To recover:

1. Press and **hold** the power button until your Mac turns completely off.
2. Wait two seconds.
3. Press and **hold** the power button again until **Loading startup options** appears.
4. Pick your Aurora volume, click **Continue**, then finish setup as above.

## Switching back to macOS or changing the default later

Your macOS installation stays untouched.

- **Switch systems once:** shut down, hold the power button for **Startup Options**, and pick **Macintosh HD** or your Aurora volume.
- **Change the default system:** in **Startup Options**, select a volume, hold the **Option** key, and click **Always Use** — or change it in macOS under **System Settings > General > Startup Disk**.

For other startup issues, see [Troubleshooting](/docs/troubleshooting/).
