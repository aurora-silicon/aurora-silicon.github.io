#!/bin/sh
# Download the same Aurora Installer as the website. Keep all work inside
# this function and the completion marker at the very end of the stream.
aurora_install() (
  PATH=/usr/bin:/bin:/usr/sbin:/sbin
  export PATH
  umask 077
  fail() { printf 'Aurora Installer: %s\n' "$1" >&2; exit 1; }
  case $# in
    1) [ "$1" = end-of-script ] || exit 1; channel=beta ;;
    2) [ "$2" = end-of-script ] || exit 1; channel=$1 ;;
    *) fail 'Choose beta or stable.' ;;
  esac
  case "$channel" in beta|stable) ;; *) fail 'Choose beta or stable.' ;; esac

  # Keep version, file and sha in sync with the download button. The app
  # chooses among its signed catalogs. The channel never changes this URL.
  version="0.2.0-beta.4.1"
  file="Aurora-Installer-0.2.0.dmg"
  sha="779f7b70425622aa6b0bb738fb2a32bef5fc92c7b797439105b151bbaafd4f0e"
  team="B55DTZ6VSU"
  url="https://github.com/aurora-silicon/aurora-installer/releases/download/v$version/$file"
  bundle=org.aurorasilicon.installer

  [ "$(uname -s)" = Darwin ] ||
    fail 'Run this on macOS. To upgrade an existing Linux installation, see https://aurorasilicon.org/docs/download/'
  [ "$(uname -m)" = arm64 ] || [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ] ||
    fail 'Run this on an Apple silicon Mac in macOS or macOS Recovery.'
  os=$(sw_vers -productVersion) || fail 'Cannot read the system version.'
  major=${os%%.*}
  case "$major" in ''|*[!0-9]*) fail 'Cannot read the system version.' ;; esac
  check_running() {
    if pgrep -x AuroraInstaller >/dev/null 2>&1; then
      fail 'Quit the running Aurora Installer before opening another copy.'
    fi
  }
  check_running
  uid=$(id -u) || fail 'Cannot check the current user.'
  recovery=no
  if [ -d /System/Installation/CDIS ]; then
    recovery=yes
    [ "$uid" = 0 ] || fail 'Open Terminal from the Utilities menu in Recovery.'
    at_least() {
      awk -v actual="$1" -v minimum="$2" 'BEGIN {
        if (actual !~ /^[0-9]+([.][0-9]+)*$/) exit 1
        split(actual, a, "[.]")
        n = split(minimum, b, "[.]")
        for (i = 1; i <= n; i++)
          if (a[i]+0 != b[i]+0) exit (a[i]+0 < b[i]+0)
      }' </dev/null
    }
    # The GUI targets macOS 15. Firmware comes from the machine, not sw_vers.
    at_least "$os" 15 ||
      fail 'This installer requires macOS 15 frameworks or later, including SwiftUI. Restart in macOS.'
    # Use the 27.2 system firmware floor in NativeInspectionPolicySource.
    # The app still checks the selected release and this Mac.
    # Pass the exit status down the pipe so a partial read cannot qualify.
    firmware=$(
      { ioreg -p IODeviceTree -r -n chosen -d 1 -l -w 0 2>/dev/null; printf '\nioreg=%s\n' "$?"; } |
        LC_ALL=C awk -F'"' '
          $2 == "system-firmware-version" {
            count++
            data = ($3 ~ /^[[:space:]]*=[[:space:]]*<$/ && $5 ~ /^>[[:space:]]*$/)
            string = ($3 ~ /^[[:space:]]*=[[:space:]]*$/ && $5 ~ /^[[:space:]]*$/)
            if (NF != 5 || !(data || string) || $4 !~ /^[im]Boot-[0-9]+([.][0-9]+)*$/) next
            # Match the numeric limits in NativeInspectionPolicy.Version.
            version = $4
            sub(/^[im]Boot-/, "", version)
            n = split(version, parts, "[.]")
            for (i = 1; i <= n; i++) if (length(parts[i]) > 9) next
            if (length(version) <= 128) value = $4
          }
          END {
            if ($0 != "ioreg=0" || count != 1 || value == "") exit 1
            print value
          }'
    ) || fail 'Cannot confirm system firmware. Restart in macOS and check Software Update.'
    # Match MacHostInspection's board names. Keep the common minimum if
    # sysctl fails, even when it printed a plausible value before failing.
    minimum=20457.41.3
    if board=$(sysctl -n hw.targettype 2>/dev/null); then
      board=$(printf '%s\n' "$board" | LC_ALL=C awk '{print tolower($0)}') || board=
      case "${board#apple,}" in
        j804|j833ct) minimum=20457.1.29 ;;
        k114c|k114s|k116c|k116s) minimum=13822.120.5 ;;
      esac
    fi
    at_least "${firmware#*-}" "$minimum" ||
      fail 'Aurora needs macOS 27.2 system firmware or later. Update macOS in Software Update, then restart into Recovery.'
    printf '%s\n' 'Recovery: EXPERIMENTAL. If no window opens, install from macOS instead.' \
      "Installing from Recovery isn't possible yet. Restart into macOS and open the installer there." \
      'For FileVault or Activation Lock, follow Apple’s prompts. Only a volume owner can authorize installation.'
    printf '%s' 'Open the installer just to look around? [y/N] ' >&2
    if ! IFS= read -r reply </dev/tty; then
      fail 'Open Terminal in Recovery to confirm the preview.'
    fi
    case "$reply" in [yY]|[yY][eE][sS]) ;; *) exit 0 ;; esac
  else
    [ "$uid" != 0 ] || fail 'Run this in Terminal as your usual Mac user without sudo.'
    [ "$major" -ge 15 ] || fail 'Update to macOS 15 or later to open Aurora Installer.'
  fi

  fetch() {
    curl -q --fail --silent --show-error --location --max-redirs 5 \
      --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 300 \
      --max-filesize "$3" --output "$2" "$1" ||
      fail "$4"
  }

  # Only use a detached signature if codesign is absent. A failed native
  # check always stops the launch.
  verify_signature() {
    # Aurora installer Release/trust-root.ed25519.pub, encoded as SPKI.
    command -v openssl >/dev/null 2>&1 ||
      fail 'Signature verification is unavailable. Restart in macOS and try again.'
    printf '%s\n' '-----BEGIN PUBLIC KEY-----' \
      'MCowBQYDK2VwAyEAeG2M8p2eUqsWH4xrfF+sPHuZplMfiPeHmOoCo++F9MM=' \
      '-----END PUBLIC KEY-----' >"$stage/key.pem" || fail 'Cannot write verification key.'
    fetch "$url.sig" "$stage/image.sig" 64 'No release signature could be downloaded. Restart in macOS and try again.'
    openssl pkeyutl -verify -pubin -inkey "$stage/key.pem" -rawin \
      -in "$image" -sigfile "$stage/image.sig" >/dev/null 2>&1 ||
      fail 'Cannot verify Aurora’s release signature. Restart in macOS and try again.'
  }

  verify_code() {
    # Same Developer ID requirements as Packaging/notarize-app.sh, plus
    # explicit notarization for both the disk image and the app.
    requirement="anchor apple generic and identifier \"$2\" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"$team\" and notarized"
    codesign --verify --strict -R="$requirement" "$1" >/dev/null 2>&1 ||
      fail 'Developer ID or notarization could not be verified. Check the date and time or restart in macOS.'
  }

  # Finder or the app may briefly keep a file open after the window closes.
  # Retry once. Never force an eject or remove a mounted image's backing file.
  release_mount() {
    "$@" 2>/dev/null || { sleep 1 && "$@"; }
  }

  cleanup() {
    result=$?
    trap '' HUP INT TERM
    trap - 0
    if [ "$attached" = yes ]; then
      release_mount hdiutil detach -quiet "$point" || fail 'Could not eject Aurora Installer. Quit the app and eject its disk image.'
    fi
    # A failed attach can leave the mount point occupied. Keep the backing
    # file and its RAM disk until we know the mount point is gone.
    if [ -d "$point" ] && ! release_mount rmdir "$point" 2>/dev/null; then
      fail 'Could not release the installer mount point. The download was kept. Quit the app and eject Aurora Installer.'
    fi
    rm -f "$image" "$stage/key.pem" "$stage/image.sig" || result=1
    if [ "$ram" = yes ]; then
      release_mount umount "$stage" || fail 'Could not release the temporary RAM disk. Restart Recovery.'
    fi
    [ ! -d "$stage" ] || rmdir "$stage" || result=1
    rmdir "$work" || fail 'Could not remove the temporary download folder.'
    exit "$result"
  }

  # A missing cleanup tool would otherwise surface only after the app quits.
  require_cleanup_tool() {
    tool_path=$(command -v "$1" 2>/dev/null) && [ -f "$tool_path" ] && [ -x "$tool_path" ] ||
      fail "Cannot clean up temporary files without $1. Download the app from the website in macOS."
  }
  require_cleanup_tool rm
  require_cleanup_tool rmdir
  if [ "$recovery" = yes ]; then require_cleanup_tool umount; fi

  # Record cancellation until the private directory has a cleanup trap.
  interrupted=no
  trap 'interrupted=yes' HUP INT TERM
  work=$(trap '' HUP INT TERM; exec mktemp -d -t aurora-installer) || fail 'Cannot create a private download folder. Check free space.'
  stage=$work/download
  point=$work/installer
  image=$stage/installer.dmg
  attached=no
  ram=no
  trap cleanup 0
  mkdir "$stage" || fail 'Cannot create the download folder.'
  # A terminal signal also reaches the mount tool. Let it report whether
  # it mounted anything before acting on the parent's pending cancellation.
  finish_mount() (
    trap '' HUP INT TERM
    exec "$@"
  )
  resume_interrupts() {
    # Closing Terminal can send another signal while the exit trap starts.
    trap 'trap "" HUP INT TERM; exit 1' HUP INT TERM
    [ "$interrupted" = no ] || exit 1
  }
  [ "$interrupted" = no ] || exit 1
  if [ "$recovery" = yes ]; then
    finish_mount mount_tmpfs -s 64m "$stage" || fail 'Cannot create a RAM disk. Restart in macOS and try again.'
    ram=yes
  fi
  resume_interrupts
  # Check df itself before accepting a number from its output.
  report=$(LC_ALL=C df -Pk "$stage" 2>/dev/null) ||
    fail 'Cannot check free space for the download. Restart in macOS and try again.'
  available=$(printf '%s\n' "$report" | LC_ALL=C awk '
    NR == 2 && NF >= 6 && $4 ~ /^-?[0-9]+$/ && $5 ~ /^[0-9]+%$/ { blocks = $4 }
    END { if (NR != 2 || blocks == "") exit 1; print blocks }') ||
    fail 'Cannot read the free space for the download. Restart in macOS and try again.'
  [ "$available" -ge 32768 ] ||
    fail 'Free at least 32 MB for the download. If macOS fills the disk, free space in macOS and keep its volume.'

  printf 'Downloading Aurora Installer (%s)…\n' "$channel"
  fetch "$url" "$image" 33554432 'Download failed. Connect to the internet, check the date and time, and try again.'
  if command -v sha256sum >/dev/null 2>&1; then
    digest=$(sha256sum "$image") || fail 'Cannot read the download.'
  elif command -v sha256 >/dev/null 2>&1; then
    digest=$(sha256 -q "$image") || fail 'Cannot read the download.'
  elif command -v shasum >/dev/null 2>&1; then
    digest=$(shasum -a 256 "$image") || fail 'Cannot read the download.'
  elif command -v openssl >/dev/null 2>&1; then
    digest=$(openssl dgst -sha256 -r "$image") || fail 'Cannot read the download.'
  else
    fail 'SHA-256 is unavailable. Restart in macOS and try again.'
  fi
  [ "${digest%% *}" = "$sha" ] || fail 'The download does not match this release. Nothing was opened.'
  native=no
  if command -v codesign >/dev/null 2>&1; then
    native=yes
    verify_code "$image" "$bundle.diskimage"
  else
    verify_signature
  fi

  mkdir "$point" || fail 'Cannot create a private mount point.'
  trap 'interrupted=yes' HUP INT TERM
  finish_mount hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$point" "$image" ||
    fail 'Cannot mount the verified installer image.'
  attached=yes
  resume_interrupts
  app="$point/Aurora Installer.app"
  executable="$app/Contents/MacOS/AuroraInstaller"
  [ -d "$app" ] && [ ! -L "$app" ] && [ -x "$executable" ] && [ ! -L "$executable" ] ||
    fail 'The installer app is missing or incomplete.'
  if [ "$native" = yes ]; then
    verify_code "$app" "$bundle"
    codesign --verify --deep --strict "$app" >/dev/null 2>&1 ||
      fail 'The installer contains invalid signed components.'
  fi
  if command -v spctl >/dev/null 2>&1; then
    spctl --assess --type execute "$app" >/dev/null 2>&1 ||
      fail 'macOS could not approve the installer. Check the date and time or restart in macOS.'
  fi

  # A copy started during the download may be on a different channel.
  # The app still holds the instance lock for simultaneous launches.
  check_running
  printf '%s\n' 'Opening Aurora Installer. Leave Terminal open until you quit the app.'
  # Keep the waiting process alive until the GUI quits, even if Terminal closes.
  trap '' HUP INT TERM
  if [ "$recovery" = yes ]; then
    "$executable" --channel "$channel" </dev/null >/dev/null 2>&1 ||
      fail 'This Recovery may lack SwiftUI or other required services. Restart in macOS to install.'
  else
    open -n -W "$app" --args --channel "$channel" </dev/null ||
      fail 'Could not open Aurora Installer. Try the download from the website.'
  fi
)
aurora_install "$@" 'end-of-script'
