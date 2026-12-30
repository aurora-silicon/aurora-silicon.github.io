#!/bin/sh
# Opens the Aurora Installer on an Apple Silicon Mac, in macOS or in Recovery.
#
#   curl -fsSL https://aurorasilicon.org/install.sh | sh
#
# It downloads the installer, checks it, and opens it. The script itself
# changes nothing on your disk layout: every step happens in the installer's
# window, after you agree to it there.
#
# In macOS it puts "Aurora Installer" into your Applications folder.
# In Recovery (open Terminal from the Utilities menu) it runs the installer
# from memory. That part is EXPERIMENTAL: the installer may not open there.

main() {
	set -eu

	name="Aurora Installer"
	version="0.2.0-beta.4.1.1"
	file="Aurora-Installer-0.2.0.dmg"
	sha="64a5a42510a5b207b49590d77036a14e905d2b0f87ac95f8e2a6ad685064a377"
	team="B55DTZ6VSU"
	url="https://github.com/aurora-silicon/aurora-installer/releases/download/v$version/$file"

	say() { printf '%s\n' "$*"; }
	die() {
		printf '\nStopped: %s\n' "$*" >&2
		exit 1
	}

	[ "$(uname -s)" = Darwin ] ||
		die "run this in macOS or in Recovery. To move an existing Linux on a Mac to Aurora, see https://aurorasilicon.org/upgrade.sh"
	# A Terminal under Rosetta reports x86_64 on Apple Silicon.
	[ "$(uname -m)" = arm64 ] || [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" = 1 ] ||
		die "Aurora needs a Mac with Apple Silicon."

	recovery=no
	[ -e "${AURORA_CDIS:-/System/Installation/CDIS}" ] && recovery=yes

	if [ "$recovery" = no ]; then
		os=$(sw_vers -productVersion)
		[ "${os%%.*}" -ge 15 ] ||
			die "the installer needs macOS 15 or later. This Mac has macOS $os. Update it in System Settings first."
	else
		say "Recovery: EXPERIMENTAL. If no window opens, install from macOS instead."
		# mBoot-20457 is the system firmware of macOS 27.
		fw=$(ioreg -p IODeviceTree -r -d 1 -n chosen 2>/dev/null |
			sed -n 's/.*"system-firmware-version" = <"\{0,1\}[A-Za-z]*-\([0-9]*\).*/\1/p' | sed -n 1p)
		if [ -z "$fw" ]; then
			say "Note: this Mac's firmware version could not be read here."
		elif [ "$fw" -lt 20457 ]; then
			say "Note: this Mac's firmware is older than macOS 27. Keep macOS and update it before you install Aurora."
		fi
	fi

	dir=$(mktemp -d "${TMPDIR:-/tmp}/aurora-install.XXXXXX") || die "there is no room for temporary files."
	mnt="$dir/dmg"
	cleanup() {
		hdiutil detach "$mnt" -quiet >/dev/null 2>&1 || true
		rm -f "${dir:?}/$file"
		rm -rf "${dir:?}/app"
		rmdir "$mnt" "$dir" 2>/dev/null || true
	}
	trap cleanup EXIT
	trap 'exit 1' HUP INT TERM

	say "Downloading $name $version (17 MB) ..."
	curl -fL --proto '=https' --retry 3 --progress-bar -o "$dir/$file" "$url" ||
		die "the download failed. Check the internet connection, and in Recovery the date too (type: date)."

	if command -v shasum >/dev/null 2>&1; then
		got=$(shasum -a 256 "$dir/$file")
	elif command -v sha256sum >/dev/null 2>&1; then
		got=$(sha256sum "$dir/$file")
	elif command -v openssl >/dev/null 2>&1; then
		got=$(openssl dgst -sha256 -r "$dir/$file")
	else
		got=
	fi
	got=${got%% *}
	if [ -n "$got" ]; then
		[ "$got" = "$sha" ] ||
			die "the download is damaged or was changed. Nothing was opened. Please try again."
		say "Checksum is right."
	fi

	mkdir "$mnt"
	hdiutil attach "$dir/$file" -nobrowse -readonly -mountpoint "$mnt" -quiet ||
		die "the installer image could not be opened."
	[ -d "$mnt/$name.app" ] || die "the installer image has no \"$name\" in it."

	signed=no
	if command -v codesign >/dev/null 2>&1; then
		codesign --verify --deep --strict \
			-R "=anchor apple generic and certificate leaf[subject.OU] = \"$team\"" "$mnt/$name.app" ||
			die "the installer's signature is not ours. Nothing was opened."
		signed=yes
		say "Signature is right."
	fi
	[ -n "$got" ] || [ "$signed" = yes ] ||
		die "neither the checksum nor the signature can be checked here. Nothing was opened."

	mkdir "$dir/app"
	cp -R "$mnt/$name.app" "$dir/app/" || die "there is not enough room to unpack the installer."

	if [ "$recovery" = yes ]; then
		say "Opening the installer. Leave this Terminal window open."
		rc=0
		"$dir/app/$name.app/Contents/MacOS/AuroraInstaller" </dev/null || rc=$?
		[ "$rc" = 0 ] ||
			die "the installer closed with error $rc. If the lines above name a missing library, this Recovery can't run it. Please send us a photo of this window."
		return 0
	fi

	if pgrep -x AuroraInstaller >/dev/null 2>&1; then
		die "\"$name\" is already open. Quit it, then run this again."
	fi
	apps=${AURORA_APPS:-/Applications}
	dest="$apps/$name.app"
	[ -w "$apps" ] || die "this account may not add apps. Sign in with an administrator account."
	if [ -e "$dest" ]; then
		old="$HOME/.Trash/$name $(date +%Y%m%d-%H%M%S).app"
		mv "$dest" "$old" ||
			die "the older \"$name\" in Applications could not be moved to the Trash. Move it there yourself, then run this again."
		say "Moved the older \"$name\" to the Trash."
	fi
	mv "$dir/app/$name.app" "$dest" || die "\"$name\" could not be put into Applications."
	open "$dest"
	say "Opened \"$name\". You'll find it in Applications."
}

# On the last line, so that a download that breaks off runs nothing.
main "$@"
