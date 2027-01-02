---
title: Finish installation in Recovery
description: What to do after the Aurora Installer shuts down your Mac to finish setup in macOS Recovery.
---

Keep this page open on your phone before you shut down your Mac. Once your Mac turns off, the installer window is no longer visible.

## Steps

1. **Shut down your Mac** using the **Shut Down…** button in the installer (or Apple menu > Shut Down). Wait until the screen is completely off.
2. **Press and hold the power button** — don't just tap it. Keep holding until the screen says **Loading startup options**, then let go.
   - **MacBook:** the Touch ID / power key at the top right of the keyboard.
   - **Mac mini / Mac Studio / iMac:** the power button on the back (or underside on the 2024 or later Mac mini).
3. **Pick your Aurora volume** in Startup Options (named **Aurora** or your chosen Linux distribution), then click **Continue**.
4. **Click Finish Installation** (or **Approve**) in Recovery and sign in with your macOS administrator password.
   - If your Mac prompts for a recovery password for a new recovery account, enter it twice and click **Continue**.
5. **Wait for approval to finish** (this can take up to a minute), then let your Mac restart into Linux.

## If you see a boot loop / "macOS needs to be reinstalled"

**Don't reinstall macOS.** That screen appears if the power button was tapped briefly instead of held, so your Mac tried to start Aurora before Recovery approved its startup software.

This is a common user error. It is very finicky to get into the right recoveryOS environment.

To recover:

1. Press and **hold** the power button until your Mac turns completely off.
2. Wait two seconds.
3. Press and **hold** the power button again until **Loading startup options** appears.
4. Pick your Aurora volume, click **Continue**, then finish setup as above.

If you let go and re-press even once in between the installer's second step (which runs in recoveryOS environment), the installer will tell you to shut down once again. At that point, you can follow the steps again.

If you end up back in macOS before finishing installation, reopen the Aurora Installer and use its shutdown/Recovery repair workflow. It can reselect the intended Aurora volume after checking the installation and asking for owner authorization. Then hold the power button continuously from a fully shut-down Mac and follow the steps above.

## Switching back to macOS or changing the default later

Your macOS installation stays untouched.

- **Switch systems once:** shut down, hold the power button for **Startup Options**, and pick **Macintosh HD** or your Aurora volume.
- **Change the default system:** in **Startup Options**, select a volume, hold the **Option** key, and click **Always Use** — or change it in macOS under **System Settings > General > Startup Disk**.
- **Do it from Linux:** use `sudo aurora-bless` if it is installed. Without flags, it opens an interactive menu. First use `sudo aurora-bless --list-volumes` to identify the correct system. See [Troubleshooting](/docs/troubleshooting/#the-mac-starts-the-wrong-installation-or-seems-stuck-at-startup) for more options.

### Advanced: select a completed installation from the macOS terminal

Prefer **System Settings > General > Startup Disk** for normal use. If you need the command-line equivalent for an already completed and approved Linux installation, list APFS volumes with `diskutil apfs list` and inspect the intended Aurora **System** volume with `diskutil info /dev/diskXsY`. Confirm the exact volume and APFS volume group, especially if more than one Linux installation exists. Do not use a Data, Preboot, Recovery, whole-disk or Linux filesystem identifier.

On Apple Silicon, the installer uses the following form of `bless`. Replace `diskXsY` and `your-owner-short-name` with the verified System volume identifier and the macOS volume owner's short account name. The example uses Bash to collect the owner password without displaying it or passing it in the command arguments. First enter Bash by running this command on its own:

```bash
/bin/bash
```

Once the Bash prompt appears, paste the next block separately. Type the volume owner password when prompted:

```bash
# Replace both placeholders before continuing.
target=/dev/diskXsY
owner=your-owner-short-name
if sudo -v && IFS= read -r -s -p 'Volume owner password: ' owner_password; then
    printf '\n'
    printf '%s\n' "$owner_password" | sudo -n /usr/sbin/bless \
        --setBoot --device "$target" --user "$owner" --stdinpass
    result=$?
    unset owner_password
    if [ "$result" -eq 0 ]; then
        sudo /usr/sbin/bless --getBoot --plist
    else
        printf 'Startup volume selection failed; do not restart.\n' >&2
    fi
fi
```

After the command finishes, type `exit` manually to return to your previous shell. Do not paste it with the password prompt.

This changes the default startup selection.

For other startup issues, see [Troubleshooting](/docs/troubleshooting/).
