#!/bin/sh
# Universal Aurora Linux upgrader for Apple Silicon Macs running Linux.
# Moves existing Asahi or Gravity installs onto Aurora Linux packages for the
# same distribution:
#   - Fedora Asahi Remix / Gravity-on-Fedora -> Aurora Fedora (44/45)
#   - Asahi Arch Linux ARM / Gravity-on-Arch -> Aurora ALARM
#   - Asahi/community Debian / Gravity-on-Debian -> Aurora Debian
#   - NixOS on Apple Silicon (nixos-apple-silicon) -> Aurora NixOS
#
#   curl -fsSL https://aurorasilicon.org/upgrade.sh | sh
#
# Preview what the upgrade would do without making changes:
#   curl -fsSL https://aurorasilicon.org/upgrade.sh | sh -s -- --dry-run
#
# Answer yes to confirmation prompts (including the reboot):
#   curl -fsSL https://aurorasilicon.org/upgrade.sh | sh -s -- --yes
#
# Flow:
#   1. Detect distribution, origin (Asahi/Gravity/Aurora), and boot chain.
#   2. Check the boot stub and Aura. An older boot stub stays as it is; an older
#      Aura gets the one-shot command printed (never run silently).
#   3. Switch package sources to Aurora and remove Asahi/Gravity repositories.
#   4. Perform the full upgrade (kernel, aura, U-Boot, update-aura,
#      aurora-stub-tools, userland) while keeping the prior kernel for recovery.

set -eu

FEED=https://aurorasilicon.org/fedora-aurora
ALARM_FEED=https://aurorasilicon.org/alarm-aurora
ALARM_REPO=$ALARM_FEED/testing/aarch64
ALARM_KEY=A33623FB30665BEFAA0FFB6DE35EC749219B20F7
OMARCHY_REPO=https://aurorasilicon.org/omarchy-aurora/testing/aarch64
DEBIAN_FEED=https://aurorasilicon.org/debian-aurora
DEBIAN_REPO=$DEBIAN_FEED/testing
DEBIAN_SUITE=aurora
DEBIAN_KEY=EC1D8379B48ADD58D5C8A74E52BF31CC0019FCFE
NIXOS_FLAKE_URL=github:aurora-silicon/nixos-aurora/channel-testing
NIXOS_CACHE_URL=https://pkgs.aurorasilicon.org/nixos-aurora/cache
NIXOS_CACHE_KEY=aurora-nixos-1:ZxmPNEWsrzgXai+W+dlTE8cachb1xaatfXKK8X8go14=

ESP=/boot/efi
BOOT=/boot
GRUB_EFI=$ESP/EFI/BOOT/BOOTAA64.EFI
GRUB_CFG=$BOOT/grub/grub.cfg
GRUB_D=/etc/grub.d
OS_RELEASE=/etc/os-release
DT_COMPAT=/proc/device-tree/compatible
DT_CHOSEN=/proc/device-tree/chosen
PACMAN_CONF=/etc/pacman.conf
PACMAN_LOCK=/var/lib/pacman/db.lck
UPDATE_M1N1_DEFAULT=/etc/default/update-m1n1
UPDATE_AURA_DEFAULT=/etc/default/update-aura
AURORA_IMAGE_LAYOUT=/etc/aurora/image-layout
SYSCONFIG_KERNEL=/etc/sysconfig/kernel
AURORA_LIMINE_UPDATE=/usr/lib/aurora/aurora-limine-update
UPGRADE_ORIGIN=/var/lib/aurora/upgrade-origin
UPGRADE_STATS_STATE=/var/lib/aurora/upgrade-report
STATS_URL=${AURORA_UPGRADE_STATS_URL:-https://telemetry.aurorasilicon.org/api/report}
STATS_PRIVACY_URL=https://github.com/aurora-silicon/telemetry/blob/main/PRIVACY.md
DMI_PRODUCT_SKU=/sys/class/dmi/id/product_sku
UUID_FILE=/proc/sys/kernel/random/uuid
STATS_TTY=/dev/tty
STATS_TIMEOUT=5
OMARCHY_BOOT=/usr/lib/omarchy-aurora/boot
APT_SOURCES_LIST=/etc/apt/sources.list
APT_SOURCES_D=/etc/apt/sources.list.d
APT_PREF_D=/etc/apt/preferences.d
APT_KEYRINGS=/usr/share/keyrings
NIXOS_DIR=/etc/nixos
NIXOS_HOST=
NIXOS_FLAKE_ARG=

OFFER_TARGET_FW=27.2
OFFER_TARGET_AURA=v1.0.0b23
STAGE2=
STAGE2_TRIAL=
STAGE2_JUST_UPDATED=0
BACKUP=
STAGE2_UPDATER=
BOOT_CHAIN=
DISTRO=
SOURCE=
FEDORA=
REPO_CHECK=
STUB_OFFER=
STUB_NEXT_CMD=
STUB_OS_FW=
STUB_SYS_FW=
STUB_S1=
STUB_S2=
MIN_ROOT_MB=4096
MIN_BOOT_MB=300
SHARE_STATS_FLAG=0
SHARE_STATS=0
STATS_REPORT_ID=
STATS_SOURCE=unknown
STATS_SOURCE_VERSION=unknown
STATS_TARGET=unknown
STATS_MODEL=unknown
STATS_FW_BEFORE=unknown
STATS_CONSENT=
STATS_SENT=0
STATS_LOADED=0
UPGRADE_REPORT_ARMED=0
UPGRADE_FINISHED=0
UPGRADE_REPORT_DONE=0
UPGRADE_STEP=other
FAIL_REASON=

# The package set an Aurora Fedora system installs on upgrade.
PACKAGES="
    kernel-aurora kernel-aurora-modules-extra aurora-userpages aura uboot-aurora
    update-aura aurora-stub-tools
    aurora-platform aurora-release aurora-logos aurora-remix-scripts aurora-firstboot
    aurora-sep aurora-firmware aurora-audio avd-fw alsa-ucm-conf-aurora speakerguardd-v2
    mesa-aurora-dri-drivers mesa-aurora-vulkan-drivers
    aurora-flatpak-gl
"

# Gravity Linux RPM packages replaced by Aurora's Fedora stack (never includes kernel-16k*).
GRAVITY_REMOVE_CANDIDATES="
    gravity-platform-metapackage gravity-platform-metapackage-core
    gravity-platform-metapackage-audio gravity-platform-metapackage-desktop
    gravity-platform-metapackage-mesa gravity-platform-metapackage-plasma
    gravity-platform-metapackage-fex
    gravity-release gravity-repos gravity-repos-experimental
    gravity-logos gravity-remix-scripts gravity-bootloader
    gravity-scripts gravity-fwupdate dracut-gravity python3-gravity_firmware
    gravity-audio beatdropd
    gravity-flatpak-graphics gravity-appstream-metadata
    gravity-x86 gravity-x86-mesa
"

# Prior Fedora kernels preserved in /boot and GRUB for recovery.
FEDORA_RECOVERY_KERNELS="
    kernel-16k kernel-16k-core kernel-16k-modules kernel-16k-modules-extra
    kernel-asahi kernel-asahi-core kernel-asahi-modules kernel-asahi-modules-extra
"

# Aurora's package set for Arch Linux ARM, without imposing a desktop.
ALARM_PACKAGES="
    aurora-keyring linux-aurora aurora-userpages aurora-boot aurora-firstboot
    aurora-sep libfprint-aurora aurora-firmware aura uboot-aurora
    update-aura aurora-stub-tools
    avd-fw libva-v4l2-request-avd upower-aurora
    mesa-aurora vulkan-aurora mesa-aurora-fex-guest aurora-flatpak-gl
    aurora-system-fixes aurora-logos
    aurora-audio speakerguardd-v2 aurora-speaker-upgrade
    alsa-utils-aurora alsa-ucm-conf-aurora
    aurora-bless aurora-nvram aurora-btsync aurora-wifisync aurora-wifi-firmware
    aurora-panel-nits aurora-camera-denoise aurora-kbd-light
    aurora-secboot aurora-fido aurora-sep-sk aurora-sep-luks
"

# Packages in Omarchy's repository that fight Aurora's own (comma list for
# pacman --ignore): aurora-scripts (replaces asahi-scripts like update-aura)
# and speakerguardd 0.1 (aurora-audio replaces it; speakerguardd-v2 only).
OMARCHY_SHADOWED=aurora-scripts,speakerguardd

# Speaker daemons replaced by speakerguardd-v2, removed if still installed after the swap.
LEGACY_SPEAKER_DAEMONS="speakersafetyd speakersafetyd-aurora-profiles speakerguardd"

# Asahi ALARM metapackages removed before the swap (they depend on replaced packages).
ASAHI_ALARM_META="asahi-meta asahi-desktop-meta"

# Gravity packages removed on Arch Linux ARM if a Gravity-on-Arch install is present.
GRAVITY_ALARM_REMOVE_CANDIDATES="
    gravity-repos gravity-repos-experimental gravity-platform-metapackage
    gravity-bootloader gravity-scripts gravity-audio beatdropd gravity-logos
"

# Aurora's package set for Debian, without imposing a desktop.
DEBIAN_PACKAGES="
    aurora-archive-keyring linux-image-aurora aurora-userpages aurora-boot
    aurora-firstboot aurora-firmware aura uboot-aurora
    update-aura aurora-stub-tools
    aurora-sep aurora-audio speakerguardd-v2 aurora-speaker-upgrade
    alsa-ucm-conf-aurora avd-fw libva-v4l2-request
    mesa-vulkan-drivers libgl1-mesa-dri libegl-mesa0 mesa-aurora-fex-guest
    aurora-flatpak-gl aurora-system-fixes aurora-logos
    aurora-bless aurora-nvram aurora-btsync aurora-wifisync aurora-wifi-firmware
    aurora-panel-nits aurora-camera-denoise aurora-kbd-light
    aurora-secboot aurora-fido aurora-sep-sk aurora-sep-luks
"

# Conflicting Asahi/Gravity Debian packages cleaned up after Aurora packages install.
DEBIAN_LEGACY_REMOVE_CANDIDATES="
    bananas-archive-keyring asahi-audio alsa-ucm-conf-asahi speakersafetyd
    beatdropd gravity-repos gravity-audio gravity-platform-metapackage
"

say() { printf '\n==> %s\n' "$*"; }
die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}
die_reason() {
    FAIL_REASON=$1
    shift
    die "$@"
}

usage() {
    cat <<'EOF'
Usage: upgrade.sh [OPTIONS]

Upgrades existing Apple Silicon Linux installs (Asahi or Gravity) onto Aurora
Linux packages for the same distribution:
  - Fedora Asahi Remix / Gravity-on-Fedora -> Aurora Fedora (44/45)
  - Asahi Arch Linux ARM / Gravity-on-Arch -> Aurora ALARM
  - Asahi/community Debian / Gravity-on-Debian -> Aurora Debian
  - NixOS on Apple Silicon (nixos-apple-silicon) -> Aurora NixOS

Options:
  -n, --dry-run          Detect the system and print the 4-step plan without changes
  -y, --yes              Answer yes to confirmation prompts (including reboot)
      --share-stats      Share one anonymous upgrade report without prompting (off by default)
      --flake DIR[#HOST] NixOS flake directory (and optional host) instead of /etc/nixos
  -h, --help             Show this help message and exit
EOF
}

free_mb() { df -Pm "$1" | awk 'NR == 2 { print $4 }'; }

find_aura_bin() {
    for p in /usr/lib/aurora-boot/aura.bin /usr/lib64/aura/aura.bin /usr/lib64/m1n1/m1n1.bin /usr/lib/asahi-boot/m1n1.bin /usr/lib/m1n1/m1n1.bin; do
        if $SUDO test -s "$p"; then
            printf '%s\n' "$p"
            return 0
        fi
    done
    return 1
}

stage2_hash() {
    if $SUDO test -f "$1"; then
        $SUDO sha256sum "$1" | awk '{ print $1 }'
    fi
}

stage2_newer() {
    t_a=$($SUDO stat -c '%.9Y' "$1")
    t_b=$($SUDO stat -c '%.9Y' "$2")
    awk -v a="$t_a" -v b="$t_b" 'BEGIN { exit !(a + 0 > b + 0) }'
}

pick_stage2() {
    pre_a=${1:-}
    pre_m=${2:-}
    bin=${3:-}
    pre_ac=${4:-}
    pre_mc=${5:-}
    has_ac=0
    has_mc=0
    has_a=0
    has_m=0
    $SUDO test -s "$ESP/aurora/boot-ctxr.bin" && has_ac=1
    $SUDO test -s "$ESP/m1n1/boot-ctxr.bin" && has_mc=1
    $SUDO test -s "$ESP/aurora/boot.bin" && has_a=1
    $SUDO test -s "$ESP/m1n1/boot.bin" && has_m=1

    present_count=$((has_ac + has_mc + has_a + has_m))
    [ "$present_count" -gt 0 ] || return 1
    if [ "$present_count" -eq 1 ]; then
        [ "$has_ac" = 1 ] && { printf '%s\n' "$ESP/aurora/boot-ctxr.bin"; return 0; }
        [ "$has_mc" = 1 ] && { printf '%s\n' "$ESP/m1n1/boot-ctxr.bin"; return 0; }
        [ "$has_a" = 1 ] && { printf '%s\n' "$ESP/aurora/boot.bin"; return 0; }
        printf '%s\n' "$ESP/m1n1/boot.bin"
        return 0
    fi

    if [ -n "$pre_a" ] || [ -n "$pre_m" ] || [ -n "$pre_ac" ] || [ -n "$pre_mc" ]; then
        changed=
        changed_count=0
        if [ "$has_ac" = 1 ]; then
            now_ac=$(stage2_hash "$ESP/aurora/boot-ctxr.bin")
            if [ "$now_ac" != "$pre_ac" ]; then
                changed="$ESP/aurora/boot-ctxr.bin"
                changed_count=$((changed_count + 1))
            fi
        fi
        if [ "$has_mc" = 1 ]; then
            now_mc=$(stage2_hash "$ESP/m1n1/boot-ctxr.bin")
            if [ "$now_mc" != "$pre_mc" ]; then
                changed="$ESP/m1n1/boot-ctxr.bin"
                changed_count=$((changed_count + 1))
            fi
        fi
        if [ "$has_a" = 1 ]; then
            now_a=$(stage2_hash "$ESP/aurora/boot.bin")
            if [ "$now_a" != "$pre_a" ]; then
                changed="$ESP/aurora/boot.bin"
                changed_count=$((changed_count + 1))
            fi
        fi
        if [ "$has_m" = 1 ]; then
            now_m=$(stage2_hash "$ESP/m1n1/boot.bin")
            if [ "$now_m" != "$pre_m" ]; then
                changed="$ESP/m1n1/boot.bin"
                changed_count=$((changed_count + 1))
            fi
        fi
        if [ "$changed_count" -eq 1 ]; then
            printf '%s\n' "$changed"
            return 0
        fi
    fi

    if [ -n "$bin" ]; then
        sz=$($SUDO stat -L -c %s "$bin")
        matched=
        matched_count=0
        for rel in aurora/boot-ctxr.bin m1n1/boot-ctxr.bin aurora/boot.bin m1n1/boot.bin; do
            cand="$ESP/$rel"
            if $SUDO test -s "$cand" && $SUDO cmp -s -n "$sz" "$bin" "$cand"; then
                matched="$cand"
                matched_count=$((matched_count + 1))
            fi
        done
        if [ "$matched_count" -eq 1 ]; then
            printf '%s\n' "$matched"
            return 0
        fi
    fi

    # Prefer the most recently modified image; break ties by updater preference.
    best=
    for rel in aurora/boot-ctxr.bin m1n1/boot-ctxr.bin aurora/boot.bin m1n1/boot.bin; do
        cand="$ESP/$rel"
        $SUDO test -s "$cand" || continue
        if [ -z "$best" ]; then
            best=$cand
        elif stage2_newer "$cand" "$best"; then
            best=$cand
        elif stage2_newer "$best" "$cand"; then
            :
        else
            case "${STAGE2_UPDATER:-}" in
            update-aura) ;;
            update-m1n1)
                case $cand in
                "$ESP/m1n1/"*) best=$cand ;;
                esac
                ;;
            *)
                if ! command -v update-aura >/dev/null 2>&1; then
                    case $cand in
                    "$ESP/m1n1/"*) best=$cand ;;
                    esac
                fi
                ;;
            esac
        fi
    done
    [ -n "$best" ] || return 1
    printf '%s\n' "$best"
}

foreign_stage2_still_live() {
    # Shared by Fedora, Debian and ALARM. Decided from the bytes, so a rerun
    # after an interrupted run (which already looks like an Aurora install)
    # still moves the Stage 2: the live image is byte-identical to the
    # *.pre-aurora copy this script saved, and that copy is not an Aura build
    # (no ##aura_ver## marker; Aurora images, old and new, carry it). Asahi's
    # and Gravity's m1n1 never do, so an Aurora install's Stage 2 is never
    # forced.
    [ -n "$STAGE2" ] && [ -n "$BACKUP" ] || return 1
    $SUDO test -s "$BACKUP" || return 1
    $SUDO cmp -s "$STAGE2" "$BACKUP" || return 1
    ! $SUDO grep -aq '##aura_ver##' "$BACKUP"
}

record_upgrade_origin() {
    # The install this script first found, so a rerun after an interrupted
    # run (which already sees [aurora] and linux-aurora) still knows the
    # Stage 2 on the ESP came from Asahi or Gravity.
    $SUDO test -s "$UPGRADE_ORIGIN" && return 0
    $SUDO mkdir -p "${UPGRADE_ORIGIN%/*}"
    printf '%s\n' "$SOURCE" | $SUDO tee "$UPGRADE_ORIGIN" >/dev/null
}

run_stage2_updater() {
    if command -v update-aura >/dev/null 2>&1; then
        STAGE2_UPDATER=update-aura
        if foreign_stage2_still_live; then
            # The live Stage 2 is still the Asahi or Gravity one this script
            # found: its U-Boot has no Aurora source key, so update-aura holds
            # the swap as a possible downgrade. This is the one-time move to
            # Aurora's Stage 2 (the old one is saved as *.pre-aurora).
            $SUDO update-aura --allow-downgrade
        else
            $SUDO update-aura
        fi
    else
        STAGE2_UPDATER=update-m1n1
        $SUDO update-m1n1
    fi
}

read_dt_chosen() {
    for key in "$@"; do
        if [ -r "$DT_CHOSEN/$key" ]; then
            val=$(tr -d '\0\r\n' <"$DT_CHOSEN/$key" 2>/dev/null || true)
            if [ -n "$val" ]; then
                printf '%s' "$val"
                return 0
            fi
        fi
    done
    return 1
}

# Compare macOS firmware versions (handles beta suffixes such as "27.3 beta").
# Returns: 0 if $1 >= $2, 1 if $1 < $2, 2 if either value is unparseable.
fw_cmp() {
    raw_a=${1:-}
    raw_b=${2:-}
    while :; do
        case $raw_a in " "* | "	"*) raw_a=${raw_a#?} ;; *) break ;; esac
    done
    while :; do
        case $raw_a in *" " | *"	") raw_a=${raw_a%?} ;; *) break ;; esac
    done
    while :; do
        case $raw_b in " "* | "	"*) raw_b=${raw_b#?} ;; *) break ;; esac
    done
    while :; do
        case $raw_b in *" " | *"	") raw_b=${raw_b%?} ;; *) break ;; esac
    done
    [ -n "$raw_a" ] && [ -n "$raw_b" ] || return 2

    a1=${raw_a%%.*}
    a2_raw=0
    a3_raw=0
    case $raw_a in
    *.*)
        a_rest=${raw_a#*.}
        a2_raw=${a_rest%%.*}
        case $a_rest in
        *.*) a3_raw=${a_rest#*.}; a3_raw=${a3_raw%%.*} ;;
        esac
        ;;
    esac
    a2=${a2_raw%%[!0-9]*}
    a3=${a3_raw%%[!0-9]*}
    a_beta=0
    case $raw_a in
    *[Bb][Ee][Tt][Aa]* | *[0-9][Bb][0-9]* | *[0-9][Bb]) a_beta=1 ;;
    esac

    b1=${raw_b%%.*}
    b2_raw=0
    b3_raw=0
    case $raw_b in
    *.*)
        b_rest=${raw_b#*.}
        b2_raw=${b_rest%%.*}
        case $b_rest in
        *.*) b3_raw=${b_rest#*.}; b3_raw=${b3_raw%%.*} ;;
        esac
        ;;
    esac
    b2=${b2_raw%%[!0-9]*}
    b3=${b3_raw%%[!0-9]*}
    b_beta=0
    case $raw_b in
    *[Bb][Ee][Tt][Aa]* | *[0-9][Bb][0-9]* | *[0-9][Bb]) b_beta=1 ;;
    esac

    [ -n "$a1" ] && [ -n "$a2" ] && [ -n "$a3" ] && [ -n "$b1" ] && [ -n "$b2" ] && [ -n "$b3" ] || return 2
    case "$a1$a2$a3$b1$b2$b3" in
    *[!0-9]*) return 2 ;;
    esac

    if [ "$a1" -gt "$b1" ]; then
        return 0
    elif [ "$a1" -lt "$b1" ]; then
        return 1
    elif [ "$a2" -gt "$b2" ]; then
        return 0
    elif [ "$a2" -lt "$b2" ]; then
        return 1
    elif [ "$a3" -gt "$b3" ]; then
        return 0
    elif [ "$a3" -lt "$b3" ]; then
        return 1
    elif [ "$a_beta" = 1 ] && [ "$b_beta" = 0 ]; then
        return 1
    fi
    return 0
}

fw_ge() {
    fw_cmp "$1" "$2"
}

aura_ge_b23() {
    v=$1
    auth=$2
    [ -n "$v" ] || return 1
    case $v in
    aura-*) auth=1; v=${v#aura-} ;;
    "aura "*) auth=1; v=${v#"aura "} ;;
    aura[0-9v]*) auth=1; v=${v#aura} ;;
    esac
    v=${v#v}
    case $v in
    1.0.0b[0-9]*)
        rest=${v#1.0.0b}
        num=${rest%%[!0-9]*}
        [ -n "$num" ] && [ "$num" -ge 23 ]
        return $?
        ;;
    1.0.0 | 1.0.0-rc[0-9]* | 1.0.0-g* | 1.0.0-[0-9]*-g* | 1.0.0-dirty)
        return 0
        ;;
    1.0.[1-9]* | 1.[1-9]* | [2-9].*)
        [ "$auth" = 1 ]
        return $?
        ;;
    *) return 1 ;;
    esac
}

# Inspect /proc/device-tree/chosen (canonical aurora,* and legacy asahi,* keys)
# for boot chain identity (m1n1 vs Aura) and Ryan's three stub/Aura cases.
# Never runs aurora-stub automatically.
detect_stub_handoff() {
    STUB_OFFER=unknown
    STUB_NEXT_CMD=
    BOOT_CHAIN=unknown
    STUB_OS_FW=$(read_dt_chosen "aurora,os-fw-version" "asahi,os-fw-version" "os-fw-version" || true)
    STUB_SYS_FW=$(read_dt_chosen "aurora,system-fw-version" "asahi,system-fw-version" "system-fw-version" || true)

    auth_s1=$(read_dt_chosen "aura,stage1-version" || true)
    aura_s1=$(read_dt_chosen "aurora,aura-stage1-version" "aura-stage1-version" || true)
    m1n1_s1=$(read_dt_chosen "asahi,m1n1-stage1-version" "m1n1-stage1-version" || true)
    aura_s2=$(read_dt_chosen "aurora,aura-stage2-version" "aura,stage2-version" "aura-stage2-version" || true)
    m1n1_s2=$(read_dt_chosen "asahi,m1n1-stage2-version" "m1n1-stage2-version" || true)

    if [ -n "$auth_s1" ] || [ -n "$aura_s1" ] || [ -n "$aura_s2" ]; then
        BOOT_CHAIN=aura
    elif [ -n "$m1n1_s1" ] || [ -n "$m1n1_s2" ]; then
        BOOT_CHAIN=m1n1
    fi

    STUB_S1=${auth_s1:-${aura_s1:-${m1n1_s1:-unknown}}}
    STUB_S2=${aura_s2:-${m1n1_s2:-unknown}}

    [ -n "$STUB_OS_FW" ] || return 0

    os_cmp=0
    fw_cmp "$STUB_OS_FW" "$OFFER_TARGET_FW" || os_cmp=$?
    if [ "$os_cmp" -eq 2 ]; then
        STUB_OFFER=unknown
        STUB_NEXT_CMD=
        return 0
    elif [ "$os_cmp" -eq 1 ]; then
        # The packaged aurora-stub can't move this firmware forward yet. Aurora
        # runs on it, so there is nothing for the user to do.
        STUB_OFFER=keep
        STUB_NEXT_CMD=
        return 0
    fi

    s1_ok=0
    if [ -n "$auth_s1" ]; then
        aura_ge_b23 "$auth_s1" 1 && s1_ok=1
    elif [ -n "$aura_s1" ]; then
        aura_ge_b23 "$aura_s1" 0 && s1_ok=1
    elif [ -n "$m1n1_s1" ]; then
        aura_ge_b23 "$m1n1_s1" 0 && s1_ok=1
    fi

    s2_ok=0
    if [ "${STAGE2_JUST_UPDATED:-0}" = 1 ]; then
        # Stage 2 on the ESP was just refreshed and verified in this run; the
        # still-running boot's DT only reflects the pre-upgrade Stage 2.
        s2_ok=1
    elif [ -n "$aura_s2" ]; then
        aura_ge_b23 "$aura_s2" 1 && s2_ok=1
    elif [ -n "$m1n1_s2" ]; then
        aura_ge_b23 "$m1n1_s2" 0 && s2_ok=1
    fi

    if [ "$s1_ok" != 1 ] || [ "$s2_ok" != 1 ]; then
        STUB_OFFER=upgrade-aura
        STUB_NEXT_CMD="sudo aurora-stub upgrade-aura --version beta"
        return 0
    fi

    STUB_OFFER=none
    STUB_NEXT_CMD=
}

print_stub_handoff() {
    detect_stub_handoff
    case $STUB_OFFER in
    keep)
        cat <<EOF
Your Mac's boot firmware stays on macOS $STUB_OS_FW for now. Aurora runs on it, and
there is nothing you need to do.

EOF
        ;;
    upgrade-aura)
        cat <<EOF
Aura bootloader upgrade available (boot stub is macOS $STUB_OS_FW; Stage 1 is $STUB_S1, Stage 2 is $STUB_S2; target is $OFFER_TARGET_AURA).
After rebooting into Aurora, run this one-shot command when ready:
  $STUB_NEXT_CMD
This handles Stage 1 in one Recovery visit; nothing is staged or run silently.

EOF
        ;;
    none | unknown)
        ;;
    esac
}

has_rpm_any() {
    command -v rpm >/dev/null 2>&1 || return 1
    for pkg in "$@"; do
        rpm -q "$pkg" >/dev/null 2>&1 && return 0
    done
    return 1
}

has_pacman_any() {
    command -v pacman >/dev/null 2>&1 || return 1
    for pkg in "$@"; do
        pacman -Q "$pkg" >/dev/null 2>&1 && return 0
    done
    return 1
}

has_dpkg_any() {
    command -v dpkg-query >/dev/null 2>&1 || return 1
    for pkg in "$@"; do
        dpkg-query -W -f '${Status}\n' "$pkg" 2>/dev/null | grep -qx 'install ok installed' && return 0
    done
    return 1
}

has_dpkg_pattern() {
    command -v dpkg-query >/dev/null 2>&1 || return 1
    dpkg-query -W -f '${Status}\t${Package}\n' "$1" 2>/dev/null | grep -q '^install ok installed	'
}

has_debian_legacy_sources() {
    for f in "$APT_SOURCES_LIST" "$APT_SOURCES_D"/*.list "$APT_SOURCES_D"/*.sources; do
        [ -r "$f" ] || continue
        case ${f##*/} in
        aurora.sources | aurora-*.sources | *.pre-aurora*) continue ;;
        esac
        if grep -vE '^[[:space:]]*#' "$f" 2>/dev/null | grep -qiE 'bananas-archive\.debian\.net|bananas\.debian\.net|asahi|gravitylinux'; then
            return 0
        fi
    done
    return 1
}

check_gravity() {
    # Map Gravity Linux onto the matching Aurora distribution repository based
    # on its underlying base distro (Fedora, Arch/ALARM, or Debian).
    base=
    case " ${ID_LIKE:-} " in
    *" fedora "*) base=fedora ;;
    *" arch "* | *" archarm "*) base=alarm ;;
    *" debian "*) base=debian ;;
    esac

    if [ -z "$base" ]; then
        if has_rpm_any gravity-release fedora-repos gravity-repos gravity-platform-metapackage; then
            base=fedora
        elif command -v pacman >/dev/null 2>&1 && { has_pacman_any gravity-repos gravity-bootloader linux-gravity || grep -q '^\[gravity\]' "$PACMAN_CONF" 2>/dev/null; }; then
            base=alarm
        elif command -v apt-get >/dev/null 2>&1 && { has_dpkg_any gravity-repos gravity-audio beatdropd || has_debian_legacy_sources; }; then
            base=debian
        fi
    fi

    case $base in
    fedora)
        DISTRO=fedora
        SOURCE=gravity-fedora
        command -v rpm >/dev/null 2>&1 && command -v dnf >/dev/null 2>&1 ||
            die "cannot map Gravity Linux base (${PRETTY_NAME:-${ID:-unknown}}) safely without rpm and dnf; back up your files and install Aurora with the Aurora installer (https://aurorasilicon.org)"
        FEDORA=${VERSION_ID:-}
        case $FEDORA in
        44 | 45) ;;
        *)
            die "this script supports Gravity Linux on Fedora 44 and 45 (found: ${FEDORA:-unknown}); upgrade to Fedora 44 or 45 first, or back up your files and install Aurora with the Aurora installer (https://aurorasilicon.org)"
            ;;
        esac
        REPO_CHECK=$FEED/$FEDORA/testing/aarch64/repodata/repomd.xml
        ;;
    alarm)
        check_alarm gravity-alarm
        ;;
    debian)
        check_debian gravity-debian
        ;;
    *)
        die "cannot map Gravity Linux base (${PRETTY_NAME:-${ID:-unknown}}, ID_LIKE=${ID_LIKE:-none}) safely to an Aurora repository; back up your files and install Aurora with the Aurora installer (https://aurorasilicon.org)"
        ;;
    esac
}

check_fedora() {
    DISTRO=fedora
    command -v rpm >/dev/null 2>&1 && command -v dnf >/dev/null 2>&1 ||
        die "rpm and dnf are required to upgrade Fedora installs"
    if has_rpm_any asahi-platform-metapackage asahi-repos fedora-asahi-remix-release || [ "${ID:-}" = fedora-asahi-remix ]; then
        SOURCE=asahi-fedora
    elif rpm -q aurora-release >/dev/null 2>&1; then
        SOURCE=aurora-fedora
    else
        die "unsupported distribution (${PRETTY_NAME:-${ID:-unknown}}); this script upgrades Fedora Asahi Remix (44/45), Asahi Arch Linux ARM, Asahi/community Debian, NixOS on Apple Silicon, and Gravity Linux to Aurora Linux"
    fi
    FEDORA=${VERSION_ID:-}
    case $FEDORA in
    44 | 45) ;;
    4[0-3])
        # The Asahi installer still offers Fedora Asahi Remix 43; move it to 44
        # with Fedora's own release upgrade first (one reboot), then rerun.
        die "this script supports Fedora Asahi Remix 44 and 45 (found: $FEDORA); upgrade to Fedora 44 first:
  sudo dnf upgrade --refresh
  sudo dnf system-upgrade download --releasever=44
  sudo dnf offline reboot
then run this script again"
        ;;
    *) die "this script supports Fedora Asahi Remix 44 and 45 (found: ${FEDORA:-unknown})" ;;
    esac
    REPO_CHECK=$FEED/$FEDORA/testing/aarch64/repodata/repomd.xml
}

is_arch_family() {
    command -v pacman >/dev/null 2>&1 || return 1
    case ${ID:-} in
    archarm | arch | omarchy) return 0 ;;
    esac
    case " ${ID_LIKE:-} " in
    *" arch "* | *" archarm "*) return 0 ;;
    esac
    return 1
}

is_aurora_alarm() {
    [ -e "$AURORA_IMAGE_LAYOUT" ] && return 0
    grep -q '^\[aurora\]' "$PACMAN_CONF" 2>/dev/null && pacman -Q linux-aurora >/dev/null 2>&1
}

is_omarchy_install() {
    [ "${ID:-}" = omarchy ] && return 0
    grep -Eq '^\[(omarchy|omarchy-aurora)\]' "$PACMAN_CONF" 2>/dev/null && return 0
    has_pacman_any omarchy omarchy-aurora omarchy-mac omarchy-settings
}

check_alarm() {
    DISTRO=alarm
    SOURCE=${1:-asahi-alarm}
    command -v pacman >/dev/null 2>&1 ||
        die "pacman not found; cannot upgrade Arch Linux ARM"

    if [ "$SOURCE" = asahi-alarm ]; then
        if is_aurora_alarm; then
            # An Aurora ALARM or Aurora Omarchy install (an image, or an earlier
            # run of this script) takes the same path, so the repository order,
            # the package set, Stage 2 and the stub offer are brought current.
            SOURCE=aurora-alarm
        else
            has_asahi_pkg=0
            has_pacman_any asahi-meta asahi-desktop-meta linux-asahi asahi-scripts && has_asahi_pkg=1
            has_asahi_repo=0
            grep -q '^\[asahi-alarm\]' "$PACMAN_CONF" 2>/dev/null && has_asahi_repo=1
            if [ "$has_asahi_repo" != 1 ] && [ "$has_asahi_pkg" != 1 ]; then
                die "this script is for Asahi Arch Linux ARM, but neither [asahi-alarm] in $PACMAN_CONF nor Asahi packages (asahi-meta, asahi-desktop-meta, linux-asahi) were found"
            fi
            if [ "$has_asahi_pkg" != 1 ]; then
                die "this script is for Asahi Arch Linux ARM, but no Asahi meta or kernel package (asahi-meta, asahi-desktop-meta, linux-asahi, linux-aurora) is installed"
            fi
        fi
        if is_omarchy_install; then
            case $SOURCE in
            aurora-alarm) SOURCE=aurora-omarchy ;;
            *) SOURCE=asahi-omarchy ;;
            esac
        fi
    fi

    # Custom pins would keep a Stage 2, U-Boot or device trees other than Aurora's.
    for cfg in "$UPDATE_M1N1_DEFAULT" "$UPDATE_AURA_DEFAULT"; do
        if grep -Eq '^[[:space:]]*(M1N1|AURA|U_BOOT|DTBS|M1N1_UPDATE_DISABLED|AURA_UPDATE_DISABLED)=' "$cfg" 2>/dev/null; then
            die "$cfg sets its own Stage 2, U-Boot or device trees; remove those settings and run this again"
        fi
    done

    [ ! -e "$PACMAN_LOCK" ] ||
        die "pacman is running; run this again when it has finished (if it isn't, remove $PACMAN_LOCK)"

    REPO_CHECK=$ALARM_REPO/aurora.db
}

check_debian() {
    DISTRO=debian
    SOURCE=${1:-asahi-debian}
    command -v dpkg-query >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1 ||
        die "dpkg-query and apt-get are required to upgrade Debian installs"
    command -v gpg >/dev/null 2>&1 ||
        die "gpg is required to verify Aurora's Debian archive signing key ($DEBIAN_KEY); install gpg and run this again"

    if [ "$SOURCE" = asahi-debian ]; then
        has_asahi_deb=0
        if has_dpkg_any asahi-scripts asahi-audio asahi-fwextract alsa-ucm-conf-asahi m1n1 bananas-archive-keyring linux-image-asahi ||
            has_dpkg_pattern 'linux-image-*-asahi*' ||
            has_debian_legacy_sources; then
            has_asahi_deb=1
        fi
        if [ "$has_asahi_deb" != 1 ]; then
            if has_dpkg_any aurora-archive-keyring linux-image-aurora; then
                SOURCE=aurora-debian
            else
                die "this Debian install does not appear to be an Asahi/Bananas or Aurora Apple Silicon install (no asahi-scripts, bananas source, or Asahi kernel found)"
            fi
        fi
    fi

    for cfg in "$UPDATE_M1N1_DEFAULT" "$UPDATE_AURA_DEFAULT"; do
        if grep -Eq '^[[:space:]]*(M1N1|AURA|U_BOOT|DTBS|M1N1_UPDATE_DISABLED|AURA_UPDATE_DISABLED)=' "$cfg" 2>/dev/null; then
            die "$cfg sets its own Stage 2, U-Boot or device trees; remove those settings and run this again"
        fi
    done

    REPO_CHECK=$DEBIAN_REPO/dists/$DEBIAN_SUITE/InRelease
}

check_nixos() {
    DISTRO=nixos
    command -v nixos-rebuild >/dev/null 2>&1 ||
        die "nixos-rebuild not found; cannot upgrade NixOS"

    if [ -n "$NIXOS_FLAKE_ARG" ]; then
        case $NIXOS_FLAKE_ARG in
        *#*)
            NIXOS_DIR=${NIXOS_FLAKE_ARG%%#*}
            NIXOS_HOST=${NIXOS_FLAKE_ARG#*#}
            ;;
        *)
            NIXOS_DIR=$NIXOS_FLAKE_ARG
            ;;
        esac
    fi
    if [ -z "$NIXOS_HOST" ]; then
        NIXOS_HOST=$(hostname 2>/dev/null || cat /proc/sys/kernel/hostname 2>/dev/null || echo aurora)
    fi

    if [ -r "$NIXOS_DIR/flake.nix" ]; then
        if grep -qE 'aurora-silicon/nixos-aurora' "$NIXOS_DIR/flake.nix"; then
            SOURCE=aurora-nixos
        elif grep -qE 'nixos-apple-silicon|apple-silicon' "$NIXOS_DIR/flake.nix"; then
            SOURCE=asahi-nixos
        else
            die "$NIXOS_DIR/flake.nix does not reference nixos-apple-silicon or nixos-aurora; pass --flake DIR#HOST pointing at your Apple Silicon flake"
        fi
    elif [ -r "$NIXOS_DIR/configuration.nix" ]; then
        if grep -qE 'apple-silicon|asahi|m1n1|aurora' "$NIXOS_DIR/configuration.nix"; then
            SOURCE=asahi-nixos
        else
            die "$NIXOS_DIR/configuration.nix does not reference Apple Silicon / Asahi modules; pass --flake DIR#HOST or add aurora.nixosModules.hardware manually"
        fi
    else
        die "no $NIXOS_DIR/flake.nix or $NIXOS_DIR/configuration.nix found; pass --flake DIR#HOST pointing at your NixOS configuration"
    fi

    REPO_CHECK=$NIXOS_CACHE_URL/nix-cache-info
}

check_system() {
    [ "$(uname -m)" = aarch64 ] || die "this script is for Apple Silicon Macs running Linux"

    # Any Apple Silicon Mac (M1, M2, M3, M4, M5, M6, Neo).
    tr '\0' '\n' <"$DT_COMPAT" 2>/dev/null |
        grep -qE '^apple,' ||
        die "this script is for Apple Silicon Macs running Linux"

    [ -r "$OS_RELEASE" ] || die "cannot read $OS_RELEASE"
    ID=
    ID_LIKE=
    VERSION_ID=
    VERSION_CODENAME=
    PRETTY_NAME=
    # shellcheck disable=SC1090
    . "$OS_RELEASE"

    if [ "${ID:-}" = gravity ] ||
        has_rpm_any gravity-release gravity-repos gravity-repos-experimental gravity-platform-metapackage ||
        has_pacman_any gravity-repos gravity-bootloader ||
        has_dpkg_any gravity-repos beatdropd; then
        check_gravity
    elif [ "${ID:-}" = nixos ]; then
        check_nixos
    elif [ "${ID:-}" = debian ] || { case " ${ID_LIKE:-} " in *" debian "*) true ;; *) false ;; esac; }; then
        check_debian asahi-debian
    elif is_arch_family; then
        check_alarm asahi-alarm
    elif [ "${ID:-}" = fedora-asahi-remix ] || has_rpm_any aurora-release asahi-platform-metapackage asahi-repos fedora-asahi-remix-release; then
        check_fedora
    else
        die "unsupported distribution (${PRETTY_NAME:-${ID:-unknown}}); this script upgrades Fedora Asahi Remix (44/45), Asahi Arch Linux ARM, Asahi/community Debian, NixOS on Apple Silicon, and Gravity Linux to Aurora Linux"
    fi

    findmnt -n "$ESP" >/dev/null || die "the EFI system partition isn't mounted at $ESP"

    [ "$(free_mb /)" -ge "$MIN_ROOT_MB" ] || die "need ${MIN_ROOT_MB} MB free on /"
    [ "$(free_mb "$BOOT")" -ge "$MIN_BOOT_MB" ] || die "need ${MIN_BOOT_MB} MB free on $BOOT"

    curl -fsSL -o /dev/null "$REPO_CHECK" ||
        die "cannot reach the Aurora package repository ($REPO_CHECK)"

    detect_stub_handoff
}

confirm() {
    say "This upgrades your system to Aurora now. Your files and settings stay."
    say "[1/4] Detected: $SOURCE (${PRETTY_NAME:-${ID:-unknown}}, boot chain: $BOOT_CHAIN)"
    say "[2/4] Boot stub and Aura check"
    if [ "$STUB_OFFER" = none ]; then
        echo "Boot stub ($STUB_OS_FW) and Aura ($STUB_S1 / $STUB_S2) are already current."
    elif [ "$STUB_OFFER" = unknown ]; then
        echo "Boot stub firmware properties not present in $DT_CHOSEN."
    else
        echo "Boot stub: macOS $STUB_OS_FW. This upgrade doesn't change it."
    fi

    case $DISTRO in
    alarm)
        cat <<EOF

[3/4 & 4/4] Next, this script will add Aurora's ALARM repository ahead of other
repositories in /etc/pacman.conf (removing any Gravity sections), install
Aurora's Stage 2, GRUB, kernel, update-aura, aurora-stub-tools, Mesa and
speakerguardd-v2 audio stack (testing channel), preserve the previous kernel
for recovery, and upgrade the rest of the system. Your files and settings stay.
EOF
        ;;
    debian)
        cat <<EOF

[3/4 & 4/4] Next, this script will verify and install Aurora's Debian archive
signing key, add Aurora's APT source and pin, disable legacy Asahi/Bananas or
Gravity APT sources, install Aurora's kernel, aura, U-Boot, update-aura,
aurora-stub-tools, Mesa and speakerguardd-v2 audio stack while keeping your
previous kernel for recovery, and run apt-get full-upgrade. Your files stay.
EOF
        ;;
    nixos)
        cat <<EOF

[3/4 & 4/4] Next, this script will back up $NIXOS_DIR, switch your NixOS
configuration to Aurora NixOS ($NIXOS_FLAKE_URL, using aurora.nixosModules.hardware
for existing flakes or updating your existing aurora input), and run
nixos-rebuild switch with Aurora's binary cache. Previous NixOS generations
stay in GRUB for rollback. Your files and settings stay.
EOF
        ;;
    *)
        if [ "$SOURCE" = gravity-fedora ]; then
            cat <<EOF

[3/4 & 4/4] Next, this script will add Aurora's Fedora $FEDORA repository
(testing channel), install Aurora's Stage 2, kernel, U-Boot, update-aura,
aurora-stub-tools, Mesa, speakerguardd-v2 audio stack and system identity,
remove Gravity's repositories and platform packages while keeping your previous
kernel in GRUB for recovery, and upgrade the rest of the system. Your files stay.
EOF
        else
            cat <<EOF

[3/4 & 4/4] Next, this script will add Aurora's Fedora $FEDORA repository
(testing channel), install Aurora's Stage 2, kernel, U-Boot, update-aura,
aurora-stub-tools, Mesa, audio stack and system identity, remove the Asahi
repositories while keeping the previous kernel in GRUB for recovery, and
upgrade the rest of the system. Your files and settings stay.
EOF
        fi
        ;;
    esac
    cat <<EOF

Don't use the system until it has finished and rebooted. It replaces the
graphics libraries, so applications started before the reboot may fail to
open or draw wrongly.

EOF
    print_stub_handoff
    [ "$YES" = 1 ] && return
    printf 'Upgrade to Aurora now? [y/N] '
    { read -r answer </dev/tty; } 2>/dev/null || {
        echo
        die "no terminal to confirm on; pass --yes to continue without one"
    }
    case $answer in
    y | Y | yes | YES) ;;
    *) die "nothing was changed" ;;
    esac
}

dry_run_summary() {
    say "Dry run: no changes were made"
    printf '[1/4] Source install: %s (%s)\n' "$SOURCE" "${PRETTY_NAME:-${ID:-unknown}}"
    printf '      Boot chain: %s (stub=%s, Stage 1=%s, Stage 2=%s)\n' \
        "$BOOT_CHAIN" "${STUB_OS_FW:-unknown}" "${STUB_S1:-unknown}" "${STUB_S2:-unknown}"
    if [ "$STUB_OFFER" = keep ]; then
        printf '[2/4] Boot stub: stays on macOS %s, nothing to do\n' "$STUB_OS_FW"
    else
        printf '[2/4] Boot stub / Aura offer: %s\n' "${STUB_NEXT_CMD:-none needed (current or unavailable)}"
    fi
    case $DISTRO in
    alarm)
        printf '[3/4] Target repository: %s\n' "$ALARM_REPO"
        printf '[4/4] Packages to install: %s\n' "$(echo "$ALARM_PACKAGES" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
        printf '      Boot recovery: back up existing Stage 2 (*.pre-aurora), GRUB EFI, and prior kernel under %s/pre-aurora\n' "$BOOT"
        printf '      Boot chain: mkinitcpio -p linux-aurora, %s, update-aura\n' "$(case $SOURCE in aurora-*) echo 'keep the current loader (GRUB: grub-mkconfig; Limine: refresh its menu)' ;; *) echo 'grub-install, grub-mkconfig' ;; esac)"
        ;;
    debian)
        printf '[3/4] Target repository: %s (suite=%s, key=%s)\n' "$DEBIAN_REPO" "$DEBIAN_SUITE" "$DEBIAN_KEY"
        printf '      Legacy sources: disable matching Asahi/Bananas/Gravity APT sources (*.pre-aurora.disabled)\n'
        printf '[4/4] Packages to install: %s\n' "$(echo "$DEBIAN_PACKAGES" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
        printf '      Boot recovery: mark existing linux-image-* manual, back up Stage 2 (*.pre-aurora), GRUB EFI\n'
        printf '      Boot chain: dracut/update-initramfs, grub-install, update-grub, update-aura\n'
        ;;
    nixos)
        printf '[3/4] Target flake: %s (config dir: %s, host: %s)\n' "$NIXOS_FLAKE_URL" "$NIXOS_DIR" "$NIXOS_HOST"
        printf '      Binary cache: %s\n' "$NIXOS_CACHE_URL"
        printf '[4/4] Upgrade command: nixos-rebuild switch --flake %s#%s\n' "$NIXOS_DIR" "$NIXOS_HOST"
        printf '      Boot recovery: previous NixOS generations and kernel stay in GRUB (--rollback)\n'
        ;;
    *)
        printf '[3/4] Target repository: %s/%s/testing/aarch64\n' "$FEED" "$FEDORA"
        printf '[4/4] Packages to install: %s\n' "$(echo "$PACKAGES" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
        if [ "$SOURCE" = gravity-fedora ]; then
            # shellcheck disable=SC2086
            rem=$(installed_rpms $GRAVITY_REMOVE_CANDIDATES)
            [ -z "$rem" ] || printf '      Gravity packages to remove: %s\n' "$rem"
        elif has_rpm_any asahi-repos; then
            printf '      Asahi repositories to remove: asahi-repos\n'
        fi
        if [ "$SOURCE" != gravity-fedora ]; then
            ids=$(installed_asahi_release)
            [ -z "$ids" ] || printf '      Release identity replaced by aurora-release: %s\n' "$ids"
        fi
        printf '      Boot recovery: keep existing Stage 2 (*.pre-aurora) and prior kernel entries in GRUB\n'
        printf '      Boot chain: dracut --no-hostonly, grubby default, /boot/dtb link, update-aura\n'
        ;;
    esac
    printf '\n'
    print_stub_handoff
}

back_up_stage2() {
    UPGRADE_STEP=stage2_missing
    # Only root can read the ESP. Back up every existing Stage 2 image so
    # aurora/*, m1n1/*, boot-ctxr.bin, boot.bin, and dual-layout ESPs all work.
    backed=0
    for rel in aurora/boot-ctxr.bin m1n1/boot-ctxr.bin aurora/boot.bin m1n1/boot.bin; do
        src="$ESP/$rel"
        dst="$src.pre-aurora"
        if $SUDO test -s "$src"; then
            $SUDO test -e "$dst" || $SUDO cp --preserve=timestamps "$src" "$dst"
            backed=1
        fi
    done
    [ "$backed" = 1 ] ||
        die_reason stage2_missing "Stage 2 image not found on $ESP (checked aurora/ and m1n1/ boot.bin and boot-ctxr.bin)"
    STAGE2=$(pick_stage2) || die_reason stage2_missing "Stage 2 image not found on $ESP"
    BACKUP="$STAGE2.pre-aurora"
}

back_up_grub() {
    UPGRADE_STEP=grub_missing
    $SUDO test -s "$GRUB_EFI" || die_reason grub_missing "$GRUB_EFI not found"
    $SUDO test -e "$GRUB_EFI.pre-aurora" || $SUDO cp --preserve=timestamps "$GRUB_EFI" "$GRUB_EFI.pre-aurora"
}

back_up_alarm_kernel() {
    # linux-aurora conflicts with linux-asahi, so pacman removes linux-asahi.
    # Copy the prior kernel under $BOOT/pre-aurora/ (outside $BOOT/vmlinuz-*
    # so update-aura's DTB check is unaffected) and register a GRUB recovery entry.
    prior_name=
    for cand in linux-asahi linux-gravity; do
        if $SUDO test -s "$BOOT/vmlinuz-$cand"; then
            prior_name=$cand
            break
        fi
    done
    [ -n "$prior_name" ] || return 0
    if ! $SUDO test -s "$BOOT/pre-aurora/vmlinuz-$prior_name"; then
        say "Backing up previous $prior_name kernel for GRUB recovery"
        $SUDO mkdir -p "$BOOT/pre-aurora"
        $SUDO cp --preserve=timestamps "$BOOT/vmlinuz-$prior_name" "$BOOT/pre-aurora/vmlinuz-$prior_name"
        if $SUDO test -s "$BOOT/initramfs-$prior_name.img"; then
            $SUDO cp --preserve=timestamps "$BOOT/initramfs-$prior_name.img" "$BOOT/pre-aurora/initramfs-$prior_name.img"
        fi
        if $SUDO test -s "$BOOT/initramfs-$prior_name-fallback.img"; then
            $SUDO cp --preserve=timestamps "$BOOT/initramfs-$prior_name-fallback.img" "$BOOT/pre-aurora/initramfs-$prior_name-fallback.img"
        fi
    fi

    if $SUDO test -d "$GRUB_D"; then
        tmp_grub=$(mktemp)
        cat <<EOF >"$tmp_grub"
#!/bin/sh
set -e
PRIOR="$prior_name"
# Initramfs-only emergency recovery entry (pacman removes the old kernel's
# /usr/lib/modules tree when linux-aurora replaces linux-asahi).
[ -s "/boot/pre-aurora/vmlinuz-\$PRIOR" ] || exit 0
boot_uuid=\$(grub-probe --target=fs_uuid /boot 2>/dev/null || true)
root_uuid=\$(grub-probe --target=fs_uuid / 2>/dev/null || true)
# grub-mkrelpath handles both a separate /boot partition and btrfs subvolumes.
prefix=\$(grub-mkrelpath /boot/pre-aurora 2>/dev/null || true)
if [ -z "\$prefix" ]; then
    prefix=/pre-aurora
    if [ -n "\$boot_uuid" ] && [ "\$boot_uuid" = "\$root_uuid" ]; then
        prefix=/boot/pre-aurora
    fi
fi
# Carry root=/rootflags=/cryptdevice=/rd.luks.* args from the running boot so
# btrfs subvolumes and LUKS-encrypted roots boot cleanly in recovery.
kargs=
if [ -r /proc/cmdline ]; then
    for tok in \$(cat /proc/cmdline); do
        case \$tok in
        root=* | rootflags=* | cryptdevice=* | rd.luks.*)
            kargs="\${kargs:+\$kargs }\$tok"
            ;;
        esac
    done
fi
if [ -z "\$kargs" ]; then
    [ -n "\$root_uuid" ] || exit 0
    kargs="root=UUID=\$root_uuid"
fi
cat <<ENTRY
menuentry 'Previous Linux kernel (\$PRIOR recovery)' --class gnu-linux --class gnu --class os {
    insmod gzio
    insmod part_gpt
    insmod ext2
    insmod btrfs
ENTRY
if [ -n "\$boot_uuid" ]; then
    printf '    search --no-floppy --fs-uuid --set=root %s\n' "\$boot_uuid"
fi
printf '    linux %s/vmlinuz-%s %s rw\n' "\$prefix" "\$PRIOR" "\$kargs"
if [ -s "/boot/pre-aurora/initramfs-\$PRIOR-fallback.img" ]; then
    printf '    initrd %s/initramfs-%s-fallback.img\n' "\$prefix" "\$PRIOR"
elif [ -s "/boot/pre-aurora/initramfs-\$PRIOR.img" ]; then
    printf '    initrd %s/initramfs-%s.img\n' "\$prefix" "\$PRIOR"
fi
printf '}\n'
EOF
        $SUDO install -m 0755 "$tmp_grub" "$GRUB_D/41_aurora_previous_kernel"
        rm -f "${tmp_grub:?}"
    fi
}

installed_rpms() {
    out=
    for pkg in "$@"; do
        if rpm -q "$pkg" >/dev/null 2>&1; then
            out="${out:+$out }$pkg"
        fi
    done
    printf '%s' "$out"
}

# Fedora Asahi Remix release packages in every flavour (fedora-asahi-remix-release,
# -common, -kde, -workstation, -identity-basic/-kde/-workstation/-server, ...).
# The identity packages own /usr/lib/os-release, which aurora-release replaces
# in the same transaction (an rpm file conflict otherwise).
installed_asahi_release() {
    rpm -qa --qf '%{NAME}\n' 'fedora-asahi-remix-release*' 2>/dev/null | sort -u | tr '\n' ' ' | sed 's/ *$//'
}

installed_pacman() {
    out=
    for pkg in "$@"; do
        if pacman -Q "$pkg" >/dev/null 2>&1; then
            out="${out:+$out }$pkg"
        fi
    done
    printf '%s' "$out"
}

installed_dpkg() {
    out=
    for pkg in "$@"; do
        if dpkg-query -W -f '${Status}\n' "$pkg" 2>/dev/null | grep -qx 'install ok installed'; then
            out="${out:+$out }$pkg"
        fi
    done
    printf '%s' "$out"
}

add_repository() {
    UPGRADE_STEP=repo_config
    rpm -q aurora-repos >/dev/null 2>&1 && return
    say "[3/4] Adding the Aurora Fedora repository"
    $SUDO dnf -y --repofrompath="aurora,$FEED/$FEDORA/testing/aarch64" \
        --setopt=aurora.gpgcheck=1 --setopt=aurora.gpgkey="$FEED/RPM-GPG-KEY-aurora" \
        install aurora-repos
}

add_alarm_repository() {
    UPGRADE_STEP=repo_config
    say "[3/4] Adding the Aurora ALARM repository"
    key=$(mktemp)
    curl -fsSL -o "$key" "$ALARM_FEED/aurora-alarm.asc" || {
        rm -f "${key:?}"
        die_reason key_download "cannot download Aurora's signing key"
    }
    $SUDO pacman-key --add "$key" >/dev/null
    rm -f "${key:?}"
    $SUDO pacman-key --lsign-key "$ALARM_KEY" >/dev/null ||
        die_reason key_mismatch "the downloaded key isn't Aurora's ($ALARM_KEY)"

    conf=$(mktemp)
    $SUDO test -e "$PACMAN_CONF.pre-aurora" || $SUDO cp -p "$PACMAN_CONF" "$PACMAN_CONF.pre-aurora"

    # pacman takes a package from the FIRST repository that carries its name,
    # whatever the version, so [aurora] (and [omarchy-aurora] on Omarchy) must
    # come before every other repository or a later `pacman -Syu` puts the
    # stock package back over Aurora's fork. Strip [gravity] /
    # [gravity-experimental], take out any existing [aurora] / [omarchy-aurora]
    # section wherever it is (keeping its body if it points at
    # aurorasilicon.org or uses an Include) and put them back in front of
    # the first repository.
    omarchy=0
    case ${SOURCE:-} in *omarchy*) omarchy=1 ;; esac
    grep -q '^\[omarchy-aurora\]' "$PACMAN_CONF" && omarchy=1
    awk -v server="$ALARM_REPO" -v om_server="$OMARCHY_REPO" -v omarchy="$omarchy" '
        function flush_held() {
            if (held == "") return
            if (held_ok) body[held] = held_body "\n"
            held = ""
            # Comments and blank lines after the section stay where they were.
            for (j = 1; j <= npend; j++) if (pend[j] !~ /^[[:space:]]*$/) keep[++n] = pend[j]
            npend = 0
        }
        function emit(name, srv,    b) {
            print "[" name "]"
            if (name in body) { printf "%s", body[name]; return }
            print "SigLevel = Required DatabaseRequired"
            print "Server = " srv
            print ""
        }
        /^\[/ { flush_held(); skip = 0 }
        /^\[gravity(-experimental)?\]$/ { skip = 1; next }
        /^\[(aurora|omarchy-aurora)\]$/ {
            held = substr($0, 2, length($0) - 2); held_body = ""; held_ok = 0; skip = 2; next
        }
        skip == 2 && /^[[:space:]]*(#|$)/ { pend[++npend] = $0; next }
        skip == 2 {
            for (j = 1; j <= npend; j++) if (pend[j] !~ /^[[:space:]]*$/) held_body = held_body pend[j] "\n"
            npend = 0
            held_body = held_body $0 "\n"
            if ($0 ~ /^[[:space:]]*Server[[:space:]]*=[[:space:]]*https:\/\/aurorasilicon\.org\//) held_ok = 1
            # A mirrorlist the owner chose (channel or mirror) stays.
            if ($0 ~ /^[[:space:]]*Include[[:space:]]*=/) held_ok = 1
            next
        }
        skip { next }
        { keep[++n] = $0 }
        END {
            flush_held()
            for (i = 1; i <= n; i++) {
                line = keep[i]
                if (!done && line ~ /^\[/ && line != "[options]") {
                    emit("aurora", server)
                    if (omarchy) emit("omarchy-aurora", om_server)
                    done = 1
                }
                print line
            }
            if (!done) exit 1
        }' "$PACMAN_CONF" >"$conf" || {
        rm -f "${conf:?}"
        die "$PACMAN_CONF lists no repositories"
    }
    $SUDO cp "$conf" "$PACMAN_CONF"
    rm -f "${conf:?}"
}

add_debian_repository() {
    UPGRADE_STEP=repo_config
    say "[3/4] Switching Debian APT sources to Aurora"
    key_asc=$(mktemp)
    key_gpg=$(mktemp)
    curl -fsSL -o "$key_asc" "$DEBIAN_FEED/aurora-debian-archive.asc" || {
        rm -f "${key_asc:?}" "${key_gpg:?}"
        die_reason key_download "cannot download Aurora's Debian archive signing key"
    }
    fpr=$(gpg --show-keys --with-colons "$key_asc" 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    if [ "$fpr" != "$DEBIAN_KEY" ]; then
        rm -f "${key_asc:?}" "${key_gpg:?}"
        die_reason key_mismatch "the downloaded Debian archive key fingerprint ($fpr) does not match Aurora's ($DEBIAN_KEY)"
    fi
    gpg --batch --yes --dearmor -o "$key_gpg" "$key_asc" || {
        rm -f "${key_asc:?}" "${key_gpg:?}"
        die_reason key_mismatch "failed to dearmor Aurora's Debian archive key"
    }
    rm -f "${key_asc:?}"
    $SUDO install -d -m 0755 "$APT_KEYRINGS" "$APT_SOURCES_D" "$APT_PREF_D"
    $SUDO install -m 0644 "$key_gpg" "$APT_KEYRINGS/aurora-archive-keyring.gpg"
    rm -f "${key_gpg:?}"

    # Disable legacy Asahi/Bananas/Gravity APT sources so they cannot override Aurora.
    for f in "$APT_SOURCES_D"/*.list "$APT_SOURCES_D"/*.sources; do
        [ -f "$f" ] || continue
        case ${f##*/} in
        aurora.sources | aurora-*.sources | *.pre-aurora*) continue ;;
        esac
        if grep -vE '^[[:space:]]*#' "$f" 2>/dev/null | grep -qiE 'bananas-archive\.debian\.net|bananas\.debian\.net|asahi|gravitylinux'; then
            $SUDO mv "$f" "$f.pre-aurora.disabled"
        fi
    done
    if [ -f "$APT_SOURCES_LIST" ] && grep -vE '^[[:space:]]*#' "$APT_SOURCES_LIST" 2>/dev/null | grep -qiE 'bananas-archive\.debian\.net|bananas\.debian\.net|asahi|gravitylinux'; then
        $SUDO test -e "$APT_SOURCES_LIST.pre-aurora" || $SUDO cp -p "$APT_SOURCES_LIST" "$APT_SOURCES_LIST.pre-aurora"
        tmp_src=$(mktemp)
        sed -E '/^[[:space:]]*#/! { /bananas-archive\.debian\.net|bananas\.debian\.net|asahi|gravitylinux/I s/^/# disabled-by-aurora-upgrade: /; }' "$APT_SOURCES_LIST" >"$tmp_src"
        $SUDO cp "$tmp_src" "$APT_SOURCES_LIST"
        rm -f "${tmp_src:?}"
    fi

    tmp_aurora=$(mktemp)
    cat <<EOF >"$tmp_aurora"
Types: deb
URIs: $DEBIAN_REPO
Suites: $DEBIAN_SUITE
Components: main
Signed-By: $APT_KEYRINGS/aurora-archive-keyring.gpg
EOF
    $SUDO install -m 0644 "$tmp_aurora" "$APT_SOURCES_D/aurora.sources"
    rm -f "${tmp_aurora:?}"

    tmp_pref=$(mktemp)
    cat <<'EOF' >"$tmp_pref"
Explanation: Aurora's builds of hardware and desktop packages replace Debian's
Explanation: packages of the same name, even when Debian has a newer version or
Explanation: a target release (priority 990) is set; Aurora rebases its builds
Explanation: onto Debian's updates.
Package: *
Pin: release o=Aurora Silicon
Pin-Priority: 995

Explanation: Debian's own Asahi speaker stack never replaces Aurora's: its
Explanation: profiles and daemon do not carry Aurora's protection.
Package: asahi-audio alsa-ucm-conf-asahi speakersafetyd
Pin: release o=Debian
Pin-Priority: -1
EOF
    $SUDO install -m 0644 "$tmp_pref" "$APT_PREF_D/aurora.pref"
    rm -f "${tmp_pref:?}"
}

switch_packages() {
    UPGRADE_STEP=package_upgrade
    say "[4/4] Installing Aurora's Fedora packages"

    # Keep prior kernels user-installed so metapackage swaps never prune them.
    # shellcheck disable=SC2086
    prior_kernels=$(installed_rpms $FEDORA_RECOVERY_KERNELS)
    if [ -n "$prior_kernels" ]; then
        # shellcheck disable=SC2086
        $SUDO dnf -y mark user $prior_kernels
    fi

    extra=
    rpm -q plymouth >/dev/null 2>&1 && extra=plymouth-theme-aurora
    if rpm -q fex-emu >/dev/null 2>&1 || rpm -q gravity-x86 >/dev/null 2>&1 || rpm -q gravity-x86-mesa >/dev/null 2>&1; then
        extra="${extra:+$extra }fex-emu-rootfs-fedora mesa-aurora-fex-guest"
    fi

    if [ "${SOURCE:-}" = gravity-fedora ]; then
        if rpm -q beatdropd >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1; then
            $SUDO systemctl disable --now beatdropd.service >/dev/null 2>&1 || true
        fi
        # shellcheck disable=SC2086
        gravity_remove=$(installed_rpms $GRAVITY_REMOVE_CANDIDATES)
        if [ -n "$gravity_remove" ]; then
            # shellcheck disable=SC2086
            $SUDO dnf -y --refresh --setopt=protected_packages= \
                --setopt=clean_requirements_on_remove=False --allow-vendor-change \
                do --allowerasing --action=install $PACKAGES $extra --action=remove $gravity_remove
        else
            # shellcheck disable=SC2086
            $SUDO dnf -y --refresh install --allowerasing --allow-vendor-change $PACKAGES $extra
        fi

        rem_repos=$(installed_rpms gravity-repos gravity-repos-experimental asahi-repos)
        if [ -n "$rem_repos" ]; then
            say "Removing old distribution repositories"
            # shellcheck disable=SC2086
            $SUDO dnf -y remove --noautoremove $rem_repos
        fi

        say "Updating the rest of the system"
        $SUDO dnf -y --allow-vendor-change upgrade
        return
    fi

    asahi_identity=$(installed_asahi_release)
    if [ -n "$asahi_identity" ]; then
        # One transaction: aurora-release takes over /usr/lib/os-release.
        # shellcheck disable=SC2086
        $SUDO dnf -y --refresh --allow-vendor-change \
            do --allowerasing --action=install $PACKAGES $extra --action=remove $asahi_identity
    else
        # shellcheck disable=SC2086
        $SUDO dnf -y --refresh install --allowerasing --allow-vendor-change $PACKAGES $extra
    fi

    if rpm -q asahi-repos >/dev/null 2>&1; then
        say "Removing the Asahi repositories"
        $SUDO dnf -y remove asahi-repos
    fi

    say "Updating the rest of the system"
    $SUDO dnf -y upgrade
}

switch_alarm_packages() {
    UPGRADE_STEP=package_upgrade
    say "[4/4] Installing Aurora's ALARM packages"
    extra=
    pacman -Q linux-asahi-headers >/dev/null 2>&1 && extra=linux-aurora-headers
    pacman -Q plymouth >/dev/null 2>&1 && extra="${extra:+$extra }plymouth-theme-aurora"

    for svc in speakersafetyd.service beatdropd.service; do
        pkg=${svc%.service}
        if pacman -Q "$pkg" >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1; then
            $SUDO systemctl disable --now "$svc" >/dev/null 2>&1 || true
        fi
    done

    if [ "${SOURCE:-}" = gravity-alarm ]; then
        # shellcheck disable=SC2086
        grav_rem=$(installed_pacman $GRAVITY_ALARM_REMOVE_CANDIDATES)
        if [ -n "$grav_rem" ]; then
            # shellcheck disable=SC2086
            $SUDO pacman -Rns --noconfirm $grav_rem || $SUDO pacman -R --noconfirm $grav_rem
        fi
    fi

    # Asahi's metapackages depend on the Asahi packages Aurora's replace
    # (asahi-meta needs asahi-fwextract, which aurora-firmware conflicts with),
    # so pacman cannot resolve the swap while they are installed. They only
    # pull packages in; drop them first.
    # shellcheck disable=SC2086
    asahi_meta=$(installed_pacman $ASAHI_ALARM_META)
    if [ -n "$asahi_meta" ]; then
        # shellcheck disable=SC2086
        $SUDO pacman -R --noconfirm $asahi_meta || $SUDO pacman -Rdd --noconfirm $asahi_meta
    fi

    # Omarchy's own repository carries aurora-scripts (Omarchy Mac's
    # asahi-scripts fork, which replaces asahi-scripts like Aurora's
    # update-aura) and speakerguardd 0.1 (which aurora-audio replaces). Offered
    # an upgrade of either, pacman finds "unresolvable package conflicts"
    # (real Aurora Omarchy 2026-11-18 image). Aurora's packages win.
    ignore=
    grep -q '^\[omarchy\]' "$PACMAN_CONF" 2>/dev/null && ignore="--ignore $OMARCHY_SHADOWED"

    # One retry: a dropped download fails the whole transaction, and pacman
    # keeps what it already fetched in its cache.
    # shellcheck disable=SC2086
    $SUDO pacman -Syu --noconfirm --needed --ask=4 $ignore $ALARM_PACKAGES $extra || {
        say "pacman failed; trying once more"
        # shellcheck disable=SC2086
        $SUDO pacman -Syu --noconfirm --needed --ask=4 $ignore $ALARM_PACKAGES $extra
    }
    reinstall_aurora_forks
    remove_legacy_speaker_daemons

    # shellcheck disable=SC2086
    units=$(pacman -Qlq $ALARM_PACKAGES |
        sed -nE 's#^/usr/lib/systemd/system/([^/@]+[.](service|socket|timer|path))$#\1#p')
    # shellcheck disable=SC2086
    [ -z "$units" ] || $SUDO systemctl preset --preset-mode=enable-only $units
    if $SUDO test -f /usr/lib/systemd/system/aurora-fex-mesa.service; then
        $SUDO systemctl enable aurora-fex-mesa.service
    fi
}

remove_legacy_speaker_daemons() {
    # Aurora's speakers are speakerguardd-v2 only. aurora-audio replaces
    # only some speakersafetyd builds, and Omarchy's repository upgrades
    # speakersafetyd to 3.x in the same transaction (real Aurora Omarchy
    # 2026-11-18 image: speakersafetyd 3.0.0 ended up installed next to
    # speakerguardd-v2), so remove whatever is left.
    # shellcheck disable=SC2086
    legacy=$(installed_pacman $LEGACY_SPEAKER_DAEMONS)
    [ -n "$legacy" ] || return 0
    say "Removing the old speaker daemons: $legacy"
    for svc in speakersafetyd.service speakerguardd.service; do
        $SUDO systemctl disable --now "$svc" >/dev/null 2>&1 || true
    done
    # shellcheck disable=SC2086
    $SUDO pacman -Rns --noconfirm $legacy || $SUDO pacman -Rdd --noconfirm $legacy
}

reinstall_aurora_forks() {
    # pacman -Syu never downgrades: a stock package installed before [aurora]
    # was first (pipewire, udisks2, firefox, ffmpeg, omarchy...) and newer than
    # Aurora's fork of it stays. Put Aurora's build of every such package in.
    forks=
    for repo in aurora omarchy-aurora; do
        grep -q "^\\[$repo\\]" "$PACMAN_CONF" 2>/dev/null || continue
        forks="$forks $(pacman -Sl "$repo" 2>/dev/null | awk '$4 == "[installed:" { printf "%s/%s ", $1, $2 }')"
    done
    # shellcheck disable=SC2086
    set -- $forks
    [ $# -gt 0 ] || return 0
    say "Replacing stock builds of Aurora's forks: $*"
    $SUDO pacman -S --noconfirm --ask=4 "$@" ||
        echo "warning: pacman could not put Aurora's builds of $* in; run: sudo pacman -S $*" >&2
}

switch_debian_packages() {
    UPGRADE_STEP=package_upgrade
    say "[4/4] Installing Aurora's Debian packages"

    # Keep prior kernels installed for GRUB recovery.
    prior_debs=$(dpkg-query -W -f '${Status}\t${Package}\n' 'linux-image-*' 2>/dev/null |
        awk -F'\t' '$1 == "install ok installed" && $2 !~ /^linux-image-(.*-)?aurora[0-9]*$/ { print $2 }' | tr '\n' ' ')
    if [ -n "$prior_debs" ] && command -v apt-mark >/dev/null 2>&1; then
        # shellcheck disable=SC2086
        $SUDO apt-mark manual $prior_debs
    fi

    for svc in speakersafetyd.service beatdropd.service; do
        pkg=${svc%.service}
        if has_dpkg_any "$pkg" && command -v systemctl >/dev/null 2>&1; then
            $SUDO systemctl disable --now "$svc" >/dev/null 2>&1 || true
        fi
    done

    extra=
    has_dpkg_any plymouth && extra=plymouth-theme-aurora
    has_dpkg_pattern 'linux-headers-*' && extra="${extra:+$extra }linux-headers-aurora"

    $SUDO apt-get update
    # shellcheck disable=SC2086
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get install -y --allow-downgrades $DEBIAN_PACKAGES $extra

    # shellcheck disable=SC2086
    legacy_rem=$(installed_dpkg $DEBIAN_LEGACY_REMOVE_CANDIDATES)
    if [ -n "$legacy_rem" ]; then
        say "Removing conflicting Asahi/Gravity packages"
        # shellcheck disable=SC2086
        $SUDO env DEBIAN_FRONTEND=noninteractive apt-get remove -y $legacy_rem
    fi

    say "Updating the rest of the system"
    $SUDO env DEBIAN_FRONTEND=noninteractive apt-get full-upgrade -y
}

switch_nixos_sources() {
    UPGRADE_STEP=nixos_config
    say "[3/4] Switching NixOS configuration to Aurora NixOS"
    if [ -r "$NIXOS_DIR/flake.nix" ]; then
        $SUDO test -e "$NIXOS_DIR/flake.nix.pre-aurora" || $SUDO cp -p "$NIXOS_DIR/flake.nix" "$NIXOS_DIR/flake.nix.pre-aurora"
        if [ -r "$NIXOS_DIR/flake.lock" ]; then
            $SUDO test -e "$NIXOS_DIR/flake.lock.pre-aurora" || $SUDO cp -p "$NIXOS_DIR/flake.lock" "$NIXOS_DIR/flake.lock.pre-aurora"
        fi
        if [ "$SOURCE" = aurora-nixos ]; then
            if command -v nix >/dev/null 2>&1; then
                $SUDO nix flake update aurora --flake "$NIXOS_DIR" --extra-experimental-features "nix-command flakes"
            fi
            return 0
        fi
        command -v python3 >/dev/null 2>&1 ||
            die "python3 is required to rewrite $NIXOS_DIR/flake.nix; add inputs.aurora.url = \"$NIXOS_FLAKE_URL\" and import aurora.nixosModules.hardware manually"
        tmp_flake=$(mktemp)
        if ! python3 - "$NIXOS_DIR/flake.nix" "$tmp_flake" "$NIXOS_FLAKE_URL" <<'EOF'
import re, sys

src_path, dst_path, aurora_url = sys.argv[1:4]
text = open(src_path, encoding='utf-8').read()

if 'aurora-silicon/nixos-aurora' in text:
    open(dst_path, 'w', encoding='utf-8').write(text)
    sys.exit(0)

# Identify the existing Apple Silicon flake input name.
m = re.search(
    r'(?m)^\s*([A-Za-z0-9_-]+)\.url\s*=\s*"[^"]*nixos-apple-silicon[^"]*"\s*;',
    text,
)
if not m:
    m = re.search(
        r'(?m)^\s*([A-Za-z0-9_-]+)\s*=\s*\{[^}]*url\s*=\s*"[^"]*nixos-apple-silicon[^"]*"',
        text,
        re.DOTALL,
    )
if not m:
    sys.exit(2)
old_input = m.group(1)

# Add aurora input if absent.
if not re.search(r'(?m)^\s*aurora(?:\.url|\s*=)', text):
    text, n = re.subn(
        r'(\binputs\s*=\s*\{)',
        r'\1\n    aurora.url = "' + aurora_url + '";',
        text,
        count=1,
    )
    if n == 0:
        # Handle inputs.foo.url = ... top-level style.
        text, n = re.subn(
            r'(?m)^(\s*inputs\.' + re.escape(old_input) + r'\.url\s*=[^\n]*\n)',
            r'\1  inputs.aurora.url = "' + aurora_url + '";\n',
            text,
            count=1,
        )
        if n == 0:
            sys.exit(2)

# Add aurora to outputs = { ... }: argument set if not already present.
def add_output_arg(match):
    args = match.group(1)
    if re.search(r'\baurora\b', args):
        return match.group(0)
    return 'outputs = { aurora, ' + args.lstrip() + ' }:'

text, n_out = re.subn(r'outputs\s*=\s*\{([^}]*)\}\s*:', add_output_arg, text, count=1)
if n_out == 0:
    sys.exit(2)

# Swap the old Apple Silicon nixosModule for aurora.nixosModules.hardware.
text, n_mod = re.subn(
    r'\b' + re.escape(old_input) + r'\.nixosModules\.(?:apple-silicon-support|default)\b',
    'aurora.nixosModules.hardware',
    text,
)
if n_mod == 0:
    sys.exit(2)

# Drop legacy nixos-apple-silicon overlay references so they do not conflict with
# aurora.nixosModules.hardware's self-contained cached packages.
text = re.sub(
    r'\b' + re.escape(old_input) + r'\.overlays\.(?:apple-silicon-overlay|default)\b[ \t]*',
    '',
    text,
)

open(dst_path, 'w', encoding='utf-8').write(text)
EOF
        then
            rm -f "${tmp_flake:?}"
            die "could not safely rewrite custom $NIXOS_DIR/flake.nix; add inputs.aurora.url = \"$NIXOS_FLAKE_URL\"; replace your nixos-apple-silicon module with aurora.nixosModules.hardware, and run: sudo nixos-rebuild switch --flake $NIXOS_DIR#$NIXOS_HOST"
        fi
        $SUDO cp "$tmp_flake" "$NIXOS_DIR/flake.nix"
        rm -f "${tmp_flake:?}"
        if command -v nix >/dev/null 2>&1; then
            $SUDO nix flake update aurora --flake "$NIXOS_DIR" --extra-experimental-features "nix-command flakes"
        fi
    else
        # Legacy channel-based configuration.nix: wrap it cleanly in a thin flake.
        $SUDO test -e "$NIXOS_DIR/configuration.nix.pre-aurora" || $SUDO cp -p "$NIXOS_DIR/configuration.nix" "$NIXOS_DIR/configuration.nix.pre-aurora"
        tmp_flake=$(mktemp)
        cat <<EOF >"$tmp_flake"
{
  description = "Aurora NixOS (upgraded from existing Apple Silicon configuration)";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    aurora.url = "$NIXOS_FLAKE_URL";
  };
  outputs = { nixpkgs, aurora, ... }: {
    nixosConfigurations."$NIXOS_HOST" = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        aurora.nixosModules.hardware
        ./configuration.nix
      ];
    };
  };
}
EOF
        $SUDO install -m 0644 "$tmp_flake" "$NIXOS_DIR/flake.nix"
        rm -f "${tmp_flake:?}"
    fi
}

upgrade_nixos_system() {
    UPGRADE_STEP=nixos_rebuild
    say "[4/4] Upgrading NixOS to Aurora NixOS"
    $SUDO nixos-rebuild switch \
        --flake "$NIXOS_DIR#$NIXOS_HOST" \
        --extra-experimental-features "nix-command flakes" \
        --option extra-substituters "$NIXOS_CACHE_URL" \
        --option extra-trusted-public-keys "$NIXOS_CACHE_KEY"
}

# muvm mounted FEX's root filesystem at /run/fex-emu/rootfs inside its VM. A
# user config that names that path would override Aurora's global RootFS.
drop_muvm_fex_rootfs() {
    for config in "$HOME/.fex-emu/Config.json" "${XDG_CONFIG_HOME:-$HOME/.config}/fex-emu/Config.json"; do
        grep -qs '"/run/fex-emu/' "$config" || continue
        if ! command -v python3 >/dev/null 2>&1; then
            echo "warning: remove RootFS from $config; it names muvm's root filesystem" >&2
            continue
        fi
        say "Removing muvm's RootFS from $config"
        cp -p "$config" "$config.pre-aurora"
        python3 - "$config" <<'EOF'
import json, sys
path = sys.argv[1]
with open(path) as f:
    data = json.load(f)
config = data.get("Config", {})
if str(config.get("RootFS", "")).startswith("/run/fex-emu/"):
    del config["RootFS"]
    with open(path, "w") as f:
        json.dump(data, f, indent=2)
        f.write("\n")
EOF
    done
}

resolve_backup() {
    if [ -n "$STAGE2" ] && $SUDO test -s "$STAGE2.pre-aurora"; then
        BACKUP="$STAGE2.pre-aurora"
    elif [ -z "$BACKUP" ] || ! $SUDO test -s "$BACKUP"; then
        for rel in aurora/boot-ctxr.bin.pre-aurora m1n1/boot-ctxr.bin.pre-aurora aurora/boot.bin.pre-aurora m1n1/boot.bin.pre-aurora; do
            if $SUDO test -s "$ESP/$rel"; then
                BACKUP="$ESP/$rel"
                break
            fi
        done
    fi
}

verify_stage2_written() {
    UPGRADE_STEP=stage2_verify
    pre_a=$1
    pre_m=$2
    pre_ac=$3
    pre_mc=$4
    AURA=$(find_aura_bin) || die_reason stage2_verify "Aurora Stage 2 binary not found"
    aura_sz=$($SUDO stat -L -c %s "$AURA")
    STAGE2_TRIAL=

    # When Stage 1 supports aura-try, update-aura arms <stage2>.next instead of
    # overwriting the live image in place. aura-try format: line 1 = armed|spent,
    # line 2 = ESP-relative path to the trial image.
    if $SUDO test -s "$ESP/aura-try"; then
        trial_state=$($SUDO sed -n '1p' "$ESP/aura-try" | tr -d '\r\n')
        trial_rel=$($SUDO sed -n '2p' "$ESP/aura-try" | tr -d '\r\n')
        trial_rel=${trial_rel#/}
        if [ "$trial_state" = armed ] && [ -n "$trial_rel" ] && $SUDO test -s "$ESP/$trial_rel"; then
            $SUDO cmp -s -n "$aura_sz" "$AURA" "$ESP/$trial_rel" ||
                die_reason stage2_verify "$ESP/$trial_rel is not Aurora's Stage 2"
            STAGE2_TRIAL="$ESP/$trial_rel"
            STAGE2=$(pick_stage2 "$pre_a" "$pre_m" "$AURA" "$pre_ac" "$pre_mc" || true)
            STAGE2_JUST_UPDATED=1
            resolve_backup
            return 0
        fi
    fi

    STAGE2=$(pick_stage2 "$pre_a" "$pre_m" "$AURA" "$pre_ac" "$pre_mc") ||
        die_reason stage2_verify "Stage 2 image not found on $ESP"
    resolve_backup
    $SUDO cmp -s -n "$aura_sz" "$AURA" "$STAGE2" || die_reason stage2_verify "$STAGE2 is not Aurora's Stage 2"
    STAGE2_JUST_UPDATED=1
}

set_fedora_default_kernel_type() {
    # Fedora Asahi Remix sets DEFAULTKERNEL=kernel-16k-core. GRUB's
    # kernel-install hook (20-grub.install) then only makes a new kernel the
    # default if its version contains "16k", so every later kernel-aurora
    # update would leave GRUB on the previous kernel. Point it at Aurora's.
    $SUDO test -f "$SYSCONFIG_KERNEL" || return 0
    cur=$($SUDO sed -n 's/^DEFAULTKERNEL=//p' "$SYSCONFIG_KERNEL" | tail -n 1)
    case $cur in
    kernel-aurora-core | kernel-aurora | kernel-core | kernel | '') return 0 ;;
    esac
    $SUDO test -e "$SYSCONFIG_KERNEL.pre-aurora" || $SUDO cp -p "$SYSCONFIG_KERNEL" "$SYSCONFIG_KERNEL.pre-aurora"
    $SUDO sed -i 's/^DEFAULTKERNEL=.*/DEFAULTKERNEL=kernel-aurora-core/' "$SYSCONFIG_KERNEL"
}

check_boot_chain() {
    UPGRADE_STEP=kernel_missing
    say "Checking the boot chain"
    set_fedora_default_kernel_type
    # The kernel's name comes from its files: from 7.4 on it is no longer the
    # package's version, release and architecture.
    kernel=$(rpm -ql kernel-aurora-core 2>/dev/null |
        sed -n 's#^/usr/lib/modules/\([^/]*\)/vmlinuz$#\1#p' | sort -V | tail -n 1)
    [ -n "$kernel" ] || die_reason kernel_missing "no installed kernel found in kernel-aurora-core"
    UPGRADE_STEP=initramfs
    $SUDO dracut -f --no-hostonly --kver "$kernel"
    UPGRADE_STEP=kernel_missing
    $SUDO test -s "$BOOT/vmlinuz-$kernel" || die_reason kernel_missing "$BOOT/vmlinuz-$kernel is missing"
    $SUDO test -s "$BOOT/initramfs-$kernel.img" || die_reason initramfs "$BOOT/initramfs-$kernel.img is missing"
    $SUDO test -d "$BOOT/dtb-$kernel" || die_reason kernel_missing "$BOOT/dtb-$kernel is missing"

    UPGRADE_STEP=boot_loader
    case $($SUDO grubby --default-kernel) in
    *"/vmlinuz-$kernel") ;;
    *) $SUDO grubby --set-default="$BOOT/vmlinuz-$kernel" ;;
    esac
    [ "$(readlink "$BOOT/dtb" 2>/dev/null || true)" = "dtb-$kernel" ] || $SUDO ln -sfn "dtb-$kernel" "$BOOT/dtb"

    UPGRADE_STEP=stage2_update
    pre_a=$(stage2_hash "$ESP/aurora/boot.bin")
    pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")
    pre_ac=$(stage2_hash "$ESP/aurora/boot-ctxr.bin")
    pre_mc=$(stage2_hash "$ESP/m1n1/boot-ctxr.bin")
    run_stage2_updater
    verify_stage2_written "$pre_a" "$pre_m" "$pre_ac" "$pre_mc"
}

check_alarm_boot_chain() {
    UPGRADE_STEP=kernel_missing
    say "Checking the boot chain"
    kernel=$(pacman -Q linux-aurora | cut -d' ' -f2)
    UPGRADE_STEP=initramfs
    if pacman -Q limine-mkinitcpio-hook >/dev/null 2>&1; then
        # Omarchy: limine-mkinitcpio-hook (an omarchy-aurora dependency)
        # replaces mkinitcpio's install hook and preset and builds UKIs on the
        # ESP; /boot gets no kernel. GRUB would then boot nothing (real Aurora
        # Omarchy 2026-11-18 install, still on GRUB), so switch this install to
        # Omarchy's Limine the way its owner would. The takeover keeps the
        # previous loader under /var/lib/omarchy-aurora/pre-limine.
        if [ "$(alarm_boot_loader)" = grub ]; then
            UPGRADE_STEP=boot_loader
            [ -x "$OMARCHY_BOOT" ] ||
                die_reason boot_loader "limine-mkinitcpio-hook is installed but GRUB is the boot loader and $OMARCHY_BOOT is missing; install omarchy-aurora and run: sudo $OMARCHY_BOOT takeover"
            say "Moving this Omarchy install from GRUB to Omarchy's Limine (its kernels are now UKIs on the ESP)"
            $SUDO "$OMARCHY_BOOT" takeover
        fi
        UPGRADE_STEP=initramfs
        $SUDO limine-mkinitcpio
    else
        $SUDO mkinitcpio -p linux-aurora
        $SUDO test -s "$BOOT/vmlinuz-linux-aurora" || die_reason kernel_missing "$BOOT/vmlinuz-linux-aurora is missing"
        $SUDO test -s "$BOOT/initramfs-linux-aurora.img" || die_reason initramfs "$BOOT/initramfs-linux-aurora.img is missing"
    fi

    UPGRADE_STEP=boot_loader
    case $(alarm_boot_loader) in
    limine)
        # Limine is the loader (Aurora's aurora-limine-migrate or Omarchy's
        # takeover). Never put GRUB back in U-Boot's loader slot: refresh
        # Limine's ESP copies and menu, and keep grub.cfg current if present.
        if $SUDO test -f "$GRUB_CFG" && command -v grub-mkconfig >/dev/null 2>&1; then
            $SUDO grub-mkconfig -o "$GRUB_CFG"
        fi
        if $SUDO test -s "$ESP/Aurora/limine/state" && [ -x "$AURORA_LIMINE_UPDATE" ]; then
            $SUDO "$AURORA_LIMINE_UPDATE"
        elif command -v limine-update >/dev/null 2>&1; then
            $SUDO limine-update
        fi
        limine_conf=$(find_limine_conf) || die_reason boot_loader "Limine is the boot loader but no limine.conf was found"
        $SUDO grep -q 'linux-aurora' "$limine_conf" || die_reason boot_loader "$limine_conf has no entry for linux-aurora"
        ;;
    *)
        # An Aurora image's GRUB is built by the image (disk-scoped search for
        # its own /boot); only an Asahi or Gravity install gets a new GRUB.
        case $SOURCE in
        aurora-*) ;;
        *) $SUDO grub-install --target=arm64-efi --efi-directory="$ESP" --removable --no-nvram ;;
        esac
        $SUDO grub-mkconfig -o "$GRUB_CFG"
        $SUDO grep -q 'vmlinuz-linux-aurora' "$GRUB_CFG" || die_reason boot_loader "$GRUB_CFG has no entry for linux-aurora"
        ;;
    esac

    UPGRADE_STEP=stage2_update
    pre_a=$(stage2_hash "$ESP/aurora/boot.bin")
    pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")
    pre_ac=$(stage2_hash "$ESP/aurora/boot-ctxr.bin")
    pre_mc=$(stage2_hash "$ESP/m1n1/boot-ctxr.bin")
    run_stage2_updater
    verify_stage2_written "$pre_a" "$pre_m" "$pre_ac" "$pre_mc"
}

find_limine_conf() {
    for f in "$ESP/limine.conf" "$ESP/EFI/BOOT/limine.conf" "$ESP/EFI/limine/limine.conf" "$ESP/limine/limine.conf" "$BOOT/limine.conf" "$BOOT/limine/limine.conf"; do
        if $SUDO test -s "$f"; then
            printf '%s\n' "$f"
            return 0
        fi
    done
    return 1
}

alarm_boot_loader() {
    # Which loader U-Boot starts from its slot: limine or grub.
    state=
    if $SUDO test -s "$ESP/Aurora/limine/state"; then
        state=$($SUDO cat "$ESP/Aurora/limine/state" | tr -d '[:space:]')
    fi
    case $state in
    switched | native)
        echo limine
        return 0
        ;;
    pending)
        echo grub
        return 0
        ;;
    esac
    if find_limine_conf >/dev/null && $SUDO test -s "$GRUB_EFI" && $SUDO grep -aqi 'limine' "$GRUB_EFI"; then
        echo limine
    else
        echo grub
    fi
}

check_debian_boot_chain() {
    UPGRADE_STEP=kernel_missing
    say "Checking the boot chain"
    # linux-image-7.3.0-10-aurora, and linux-image-7.4.0-aurora2 from 7.4 on.
    kernel=$(dpkg-query -W -f '${Status}\t${Package}\n' 'linux-image-*' 2>/dev/null |
        awk -F'\t' '$1 == "install ok installed" && $2 ~ /^linux-image-[0-9].*-aurora[0-9]*$/ {
            sub(/^linux-image-/, "", $2); print $2 }' | sort -V | tail -n 1)
    [ -n "$kernel" ] || die_reason kernel_missing "installed Aurora linux-image package not found"
    UPGRADE_STEP=initramfs
    if command -v dracut >/dev/null 2>&1; then
        $SUDO dracut --force --no-hostonly "$BOOT/initrd.img-$kernel" "$kernel"
    elif command -v update-initramfs >/dev/null 2>&1; then
        $SUDO update-initramfs -u -k "$kernel"
    else
        die_reason missing_tool "neither dracut nor update-initramfs found"
    fi
    $SUDO test -s "$BOOT/vmlinuz-$kernel" || die_reason kernel_missing "$BOOT/vmlinuz-$kernel is missing"
    $SUDO test -s "$BOOT/initrd.img-$kernel" || die_reason initramfs "$BOOT/initrd.img-$kernel is missing"

    UPGRADE_STEP=boot_loader
    $SUDO grub-install --target=arm64-efi --efi-directory="$ESP" --removable --no-nvram
    $SUDO update-grub
    $SUDO grep -q "vmlinuz-$kernel" "$GRUB_CFG" || die_reason boot_loader "$GRUB_CFG has no entry for vmlinuz-$kernel"

    UPGRADE_STEP=stage2_update
    pre_a=$(stage2_hash "$ESP/aurora/boot.bin")
    pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")
    pre_ac=$(stage2_hash "$ESP/aurora/boot-ctxr.bin")
    pre_mc=$(stage2_hash "$ESP/m1n1/boot-ctxr.bin")
    run_stage2_updater
    verify_stage2_written "$pre_a" "$pre_m" "$pre_ac" "$pre_mc"
}

# ---- Anonymous opt-in upgrade statistics ----
# Sends one report to telemetry.aurorasilicon.org/api/report if the owner
# opts in (interactively, or via --share-stats). Off by default, never blocks
# or fails the upgrade, and never sends free text, names, serials, paths or logs.

stats_valid_uuid() {
    printf '%s\n' "${1:-}" |
        grep -Eq '^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
}

stats_generate_uuid() {
    id=
    if [ -r "$UUID_FILE" ]; then
        id=$(tr -d '\0\r\n ' <"$UUID_FILE" 2>/dev/null | tr 'A-Z' 'a-z' || true)
    fi
    if ! stats_valid_uuid "$id" && command -v uuidgen >/dev/null 2>&1; then
        id=$(uuidgen -r 2>/dev/null | tr -d '\r\n ' | tr 'A-Z' 'a-z' || true)
    fi
    if ! stats_valid_uuid "$id" && command -v python3 >/dev/null 2>&1; then
        id=$(python3 -c 'import uuid; print(uuid.uuid4())' 2>/dev/null | tr -d '\r\n ' || true)
    fi
    if ! stats_valid_uuid "$id" && [ -r /dev/urandom ]; then
        id=$(od -An -tx1 -N16 /dev/urandom 2>/dev/null | tr -d ' \n' | awk '
            length($0) == 32 {
                s = tolower($0)
                v = substr(s, 17, 1)
                var = (index("0123456789abcdef", v) - 1) % 4
                vh = substr("89ab", var + 1, 1)
                printf "%s-%s-4%s-%s%s-%s\n",
                    substr(s, 1, 8), substr(s, 9, 4), substr(s, 14, 3),
                    vh, substr(s, 18, 3), substr(s, 21, 12)
            }' || true)
    fi
    stats_valid_uuid "$id" && printf '%s' "$id"
}

stats_sanitize_source() {
    case ${1:-} in
    asahi-fedora | asahi-alarm | asahi-omarchy | asahi-debian | asahi-ubuntu | asahi-nixos | \
        gravity-fedora | gravity-alarm | gravity-debian | \
        aurora-fedora | aurora-alarm | aurora-omarchy | aurora-debian | aurora-ubuntu | aurora-nixos)
        printf '%s' "$1"
        ;;
    *) printf 'unknown' ;;
    esac
}

stats_sanitize_target() {
    case ${1:-} in
    fedora | arch | omarchy | debian | ubuntu | nixos) printf '%s' "$1" ;;
    *) printf 'unknown' ;;
    esac
}

stats_sanitize_version() {
    v=${1:-}
    v=${v%%[!0-9.]*}
    while :; do
        case $v in *.) v=${v%.} ;; *) break ;; esac
    done
    if printf '%s\n' "$v" | grep -Eq '^[0-9]{1,2}(\.[0-9]{1,2})?$'; then
        printf '%s' "$v"
        return 0
    fi
    c=$(printf '%s' "${2:-}" | tr 'A-Z' 'a-z')
    case $c in
    rolling | bookworm | trixie | forky | duke | sid) printf '%s' "$c" ;;
    *) printf 'unknown' ;;
    esac
}

stats_sanitize_model() {
    m=$(printf '%s' "${1:-}" | tr -d '\0\r\n ')
    if printf '%s\n' "$m" | grep -Eq '^(Mac|MacBookAir|MacBookPro|Macmini|iMac)[0-9]{1,2},[0-9]{1,2}$'; then
        printf '%s' "$m"
        return 0
    fi
    if printf '%s\n' "$m" | grep -Eq '^[jk][0-9]{3}[a-z]{0,2}$'; then
        printf '%s' "$m"
        return 0
    fi
    printf 'unknown'
}

stats_detect_model() {
    if [ -r "$DMI_PRODUCT_SKU" ]; then
        m=$(stats_sanitize_model "$(cat "$DMI_PRODUCT_SKU" 2>/dev/null || true)")
        if [ "$m" != unknown ]; then
            printf '%s' "$m"
            return 0
        fi
    fi
    if [ -r "$DT_COMPAT" ]; then
        b=$(tr '\0' '\n' <"$DT_COMPAT" 2>/dev/null |
            sed -nE 's/^apple,([jk][0-9]{3}[a-z]{0,2})$/\1/p' | head -n 1 || true)
        if [ -n "$b" ]; then
            stats_sanitize_model "$b"
            return 0
        fi
    fi
    printf 'unknown'
}

stats_sanitize_fw() {
    fw=${1:-}
    while :; do
        case $fw in " "* | "	"*) fw=${fw#?} ;; *) break ;; esac
    done
    fw=${fw%%[!0-9.]*}
    while :; do
        case $fw in *.) fw=${fw%.} ;; *) break ;; esac
    done
    if printf '%s\n' "$fw" | grep -Eq '^[0-9]{2}(\.[0-9]{1,2}){0,2}$'; then
        printf '%s' "$fw"
    else
        printf 'unknown'
    fi
}

stats_sanitize_reason() {
    case ${1:-} in
    not_apple_silicon | unsupported_distro | unsupported_version | missing_tool | \
        custom_boot_pin | package_manager_locked | esp_not_mounted | disk_space | \
        repo_unreachable | stage2_missing | grub_missing | key_download | key_mismatch | \
        repo_config | package_upgrade | nixos_config | nixos_rebuild | initramfs | \
        kernel_missing | boot_loader | stage2_update | stage2_verify | interrupted)
        printf '%s' "$1"
        ;;
    *) printf 'other' ;;
    esac
}

stats_detect_fields() {
    ubuntu_like=0
    case "${ID:-}" in ubuntu) ubuntu_like=1 ;; esac
    case " ${ID_LIKE:-} " in *" ubuntu "*) ubuntu_like=1 ;; esac

    raw_source=${SOURCE:-unknown}
    raw_target=unknown
    case ${DISTRO:-} in
    fedora) raw_target=fedora ;;
    alarm)
        case $raw_source in
        *omarchy*) raw_target=omarchy ;;
        *) raw_target=arch ;;
        esac
        ;;
    debian)
        if [ "$ubuntu_like" = 1 ]; then
            raw_target=ubuntu
            case $raw_source in
            asahi-debian) raw_source=asahi-ubuntu ;;
            aurora-debian) raw_source=aurora-ubuntu ;;
            esac
        else
            raw_target=debian
        fi
        ;;
    nixos) raw_target=nixos ;;
    esac

    STATS_SOURCE=$(stats_sanitize_source "$raw_source")
    STATS_TARGET=$(stats_sanitize_target "$raw_target")
    case $STATS_TARGET in
    arch | omarchy) STATS_SOURCE_VERSION=rolling ;;
    *) STATS_SOURCE_VERSION=$(stats_sanitize_version "${VERSION_ID:-}" "${VERSION_CODENAME:-}") ;;
    esac
    STATS_MODEL=$(stats_detect_model)
    STATS_FW_BEFORE=$(stats_sanitize_fw "${STUB_OS_FW:-}")
}

stats_build_json() {
    res=$1
    rsn=${2:-}
    pretty=${3:-0}
    if [ "$pretty" = 1 ]; then
        printf '{\n'
        printf '  "type": "upgrade",\n'
        printf '  "schema": 1,\n'
        printf '  "report_id": "%s",\n' "$STATS_REPORT_ID"
        printf '  "source": "%s",\n' "$STATS_SOURCE"
        printf '  "source_version": "%s",\n' "$STATS_SOURCE_VERSION"
        printf '  "target": "%s",\n' "$STATS_TARGET"
        printf '  "model": "%s",\n' "$STATS_MODEL"
        printf '  "boot_firmware_before": "%s",\n' "$STATS_FW_BEFORE"
        if [ "$res" = failed ]; then
            printf '  "result": "failed",\n'
            printf '  "reason": "%s"\n' "$(stats_sanitize_reason "$rsn")"
        else
            printf '  "result": "finished"\n'
        fi
        printf '}\n'
    else
        if [ "$res" = failed ]; then
            printf '{"type":"upgrade","schema":1,"report_id":"%s","source":"%s","source_version":"%s","target":"%s","model":"%s","boot_firmware_before":"%s","result":"failed","reason":"%s"}' \
                "$STATS_REPORT_ID" "$STATS_SOURCE" "$STATS_SOURCE_VERSION" "$STATS_TARGET" \
                "$STATS_MODEL" "$STATS_FW_BEFORE" "$(stats_sanitize_reason "$rsn")"
        else
            printf '{"type":"upgrade","schema":1,"report_id":"%s","source":"%s","source_version":"%s","target":"%s","model":"%s","boot_firmware_before":"%s","result":"finished"}' \
                "$STATS_REPORT_ID" "$STATS_SOURCE" "$STATS_SOURCE_VERSION" "$STATS_TARGET" \
                "$STATS_MODEL" "$STATS_FW_BEFORE"
        fi
    fi
}

stats_load_state() {
    STATS_LOADED=0
    state_text=
    if [ -r "$UPGRADE_STATS_STATE" ]; then
        state_text=$(cat "$UPGRADE_STATS_STATE" 2>/dev/null || true)
    elif [ -n "${SUDO:-}" ] && $SUDO test -r "$UPGRADE_STATS_STATE" 2>/dev/null; then
        state_text=$($SUDO cat "$UPGRADE_STATS_STATE" 2>/dev/null || true)
    fi
    [ -n "$state_text" ] || return 0

    s_id=
    s_src=
    s_ver=
    s_tgt=
    s_mod=
    s_fw=
    s_con=
    s_sent=0
    while IFS='=' read -r k v; do
        case $k in
        id) s_id=$v ;;
        source) s_src=$v ;;
        source_version) s_ver=$v ;;
        target) s_tgt=$v ;;
        model) s_mod=$v ;;
        boot_firmware_before) s_fw=$v ;;
        consent) s_con=$v ;;
        sent) s_sent=$v ;;
        esac
    done <<EOF
$state_text
EOF
    if stats_valid_uuid "$s_id"; then
        STATS_LOADED=1
        STATS_REPORT_ID=$s_id
        STATS_SOURCE=$(stats_sanitize_source "$s_src")
        STATS_SOURCE_VERSION=$(stats_sanitize_version "$s_ver" "$s_ver")
        STATS_TARGET=$(stats_sanitize_target "$s_tgt")
        STATS_MODEL=$(stats_sanitize_model "$s_mod")
        STATS_FW_BEFORE=$(stats_sanitize_fw "$s_fw")
        case $s_con in yes | no) STATS_CONSENT=$s_con ;; esac
        case $s_sent in 1) STATS_SENT=1 ;; *) STATS_SENT=0 ;; esac
    fi
}

stats_save_state() {
    [ -n "$STATS_REPORT_ID" ] || return 0
    tmp_st=$(mktemp 2>/dev/null) || return 0
    cat <<EOF >"$tmp_st"
id=$STATS_REPORT_ID
source=$STATS_SOURCE
source_version=$STATS_SOURCE_VERSION
target=$STATS_TARGET
model=$STATS_MODEL
boot_firmware_before=$STATS_FW_BEFORE
consent=${STATS_CONSENT:-no}
sent=$STATS_SENT
EOF
    $SUDO mkdir -p "${UPGRADE_STATS_STATE%/*}" >/dev/null 2>&1 || true
    $SUDO install -m 0600 "$tmp_st" "$UPGRADE_STATS_STATE" >/dev/null 2>&1 || true
    rm -f "${tmp_st:?}" >/dev/null 2>&1 || true
}

ask_share_stats() {
    if ! ( : <"$STATS_TTY" ) 2>/dev/null; then
        SHARE_STATS=0
        STATS_CONSENT=no
        return 0
    fi
    cat <<EOF

Share an anonymous report about this upgrade?
It sends only your source system and version, target, Mac model, boot firmware
version, and whether the upgrade finished or failed (with a one-word reason if
it fails). No names, serial numbers, paths or logs are sent.
Privacy details: $STATS_PRIVACY_URL
EOF
    prompt='Share anonymous upgrade statistics? [y/N/s(how)] '
    answer=n
    {
        while :; do
            printf '%s' "$prompt"
            if ! IFS= read -r answer; then
                echo
                answer=n
                break
            fi
            case $answer in
            s | S | show | SHOW)
                printf '\nEndpoint: %s\n' "$STATS_URL"
                printf 'Report to be sent (if the upgrade fails, "result" is "failed" with one reason word):\n'
                stats_build_json finished "" 1
                printf '\n'
                prompt='Share anonymous upgrade statistics? [y/N] '
                ;;
            *) break ;;
            esac
        done
    } <"$STATS_TTY"
    case $answer in
    y | Y | yes | YES)
        SHARE_STATS=1
        STATS_CONSENT=yes
        ;;
    *)
        SHARE_STATS=0
        STATS_CONSENT=no
        ;;
    esac
}

prepare_upgrade_stats() {
    stats_load_state
    if [ "$STATS_LOADED" = 1 ] && [ "$STATS_SENT" = 1 ]; then
        SHARE_STATS=0
        return 0
    fi
    if [ "$STATS_LOADED" != 1 ]; then
        stats_detect_fields
        STATS_REPORT_ID=$(stats_generate_uuid || true)
    fi
    if ! stats_valid_uuid "$STATS_REPORT_ID"; then
        SHARE_STATS=0
        STATS_CONSENT=no
        return 0
    fi
    if [ "$SHARE_STATS_FLAG" = 1 ]; then
        SHARE_STATS=1
        STATS_CONSENT=yes
        return 0
    fi
    case ${STATS_CONSENT:-} in
    yes)
        SHARE_STATS=1
        return 0
        ;;
    no)
        SHARE_STATS=0
        return 0
        ;;
    esac
    if [ "$YES" = 1 ]; then
        SHARE_STATS=0
        STATS_CONSENT=no
        return 0
    fi
    ask_share_stats
}

send_upgrade_report() {
    res=$1
    rsn=${2:-}
    [ "$SHARE_STATS" = 1 ] && [ "$STATS_SENT" != 1 ] && [ "$UPGRADE_REPORT_DONE" != 1 ] || return 0
    UPGRADE_REPORT_DONE=1
    stats_valid_uuid "$STATS_REPORT_ID" || return 0
    command -v curl >/dev/null 2>&1 || return 0

    proto=
    case $STATS_URL in
    https://*) proto='=https' ;;
    http://127.0.0.1:* | http://localhost:* | http://\[::1\]:*) proto='=http' ;;
    *) return 0 ;;
    esac

    payload=$(stats_build_json "$res" "$rsn" 0)
    code=$(curl --silent --connect-timeout 3 --max-time "$STATS_TIMEOUT" \
        --max-redirs 0 --proto "$proto" \
        -H 'Content-Type: application/json' \
        -H 'User-Agent: AuroraUpgrade' \
        -H 'Accept-Language: en' \
        -X POST --data-binary "$payload" \
        -o /dev/null -w '%{http_code}' "$STATS_URL" 2>/dev/null || true)
    case $code in
    200 | 201)
        STATS_SENT=1
        stats_save_state || true
        ;;
    esac
    return 0
}

on_upgrade_exit() {
    rc=$?
    trap - EXIT INT TERM
    if [ "$UPGRADE_REPORT_ARMED" = 1 ] && [ "$UPGRADE_FINISHED" != 1 ] && [ "$rc" -ne 0 ]; then
        send_upgrade_report failed "${FAIL_REASON:-${UPGRADE_STEP:-other}}" || true
    fi
    exit "$rc"
}

finish() {
    stage2_rel=${STAGE2#"$ESP"/}
    backup_rel=${BACKUP#"$ESP"/}
    case $DISTRO in
    alarm)
        cat <<EOF

Done: linux-aurora $kernel with Aurora's Stage 2.

Touch ID sets itself up on the next boot. Enroll with: fprintd-enroll
EOF
        if [ -n "$STAGE2_TRIAL" ]; then
            printf '\nStage 2 trial armed at %s (committed automatically on next boot).\n' "${STAGE2_TRIAL#"$ESP"/}"
        fi
        cat <<EOF

If the Mac doesn't boot Linux after this, boot macOS or recoveryOS, mount this
install's EFI system partition and copy ${backup_rel:-m1n1/boot.bin.pre-aurora} over
${stage2_rel:-m1n1/boot.bin} and EFI/BOOT/BOOTAA64.EFI.pre-aurora over EFI/BOOT/BOOTAA64.EFI.
Running this script again after that moves to Aurora's Stage 2 again.
EOF
        if $SUDO test -s "$GRUB_D/41_aurora_previous_kernel" && $SUDO find "$BOOT/pre-aurora" -name 'vmlinuz-*' 2>/dev/null | grep -q .; then
            echo "The previous kernel is saved in the GRUB menu for recovery."
        fi
        echo
        ;;
    debian)
        cat <<EOF

Done: linux-image-$kernel with Aurora's Stage 2.

Touch ID sets itself up on the next boot. Enroll with: fprintd-enroll
EOF
        if [ -n "$STAGE2_TRIAL" ]; then
            printf '\nStage 2 trial armed at %s (committed automatically on next boot).\n' "${STAGE2_TRIAL#"$ESP"/}"
        fi
        cat <<EOF

If the Mac doesn't boot Linux after this, boot macOS or recoveryOS, mount this
install's EFI system partition and copy ${backup_rel:-m1n1/boot.bin.pre-aurora} over
${stage2_rel:-m1n1/boot.bin} and EFI/BOOT/BOOTAA64.EFI.pre-aurora over EFI/BOOT/BOOTAA64.EFI.
Your previous kernel remains in the GRUB menu for recovery.

EOF
        ;;
    nixos)
        cat <<EOF

Done: switched NixOS ($NIXOS_DIR#$NIXOS_HOST) to Aurora NixOS.

Previous NixOS generations and kernels remain in the GRUB menu for recovery
(press Esc at boot, or run: sudo nixos-rebuild switch --rollback).
If the Mac doesn't boot Linux after this, boot macOS or recoveryOS, mount this
install's EFI system partition and copy ${backup_rel:-m1n1/boot.bin.pre-aurora} over
${stage2_rel:-m1n1/boot.bin}.

EOF
        ;;
    *)
        cat <<EOF

Done: kernel $kernel with Aurora's Stage 2.

Touch ID sets itself up on the next boot. Enroll with: fprintd-enroll
EOF
        if [ -n "$STAGE2_TRIAL" ]; then
            printf '\nStage 2 trial armed at %s (committed automatically on next boot).\n' "${STAGE2_TRIAL#"$ESP"/}"
        fi
        cat <<EOF

If the Mac doesn't boot Linux after this, boot macOS or recoveryOS, mount this
install's EFI system partition and copy ${backup_rel:-m1n1/boot.bin.pre-aurora} over
${stage2_rel:-m1n1/boot.bin}. The previous kernel is still in the GRUB menu for repairs, but
its graphics don't work with Aurora's Mesa.

EOF
        ;;
    esac
    print_stub_handoff
}

reboot_now() {
    if [ "$YES" != 1 ]; then
        printf 'The system must reboot now. Reboot? [Y/n] '
        { read -r answer </dev/tty; } 2>/dev/null || {
            echo
            answer=n
        }
        case $answer in
        '' | y | Y | yes | YES) ;;
        *)
            echo "Reboot as soon as you can with: systemctl reboot"
            return
            ;;
        esac
    fi
    $SUDO systemctl reboot || echo "Reboot as soon as you can with: systemctl reboot"
}

main() {
    YES=0
    DRY_RUN=0
    SHARE_STATS_FLAG=0
    while [ $# -gt 0 ]; do
        case $1 in
        -y | --yes) YES=1 ;;
        -n | --dry-run) DRY_RUN=1 ;;
        --share-stats) SHARE_STATS_FLAG=1 ;;
        --flake)
            shift
            [ $# -gt 0 ] || die "--flake requires a DIR[#HOST] argument"
            NIXOS_FLAKE_ARG=$1
            ;;
        --flake=*)
            NIXOS_FLAKE_ARG=${1#--flake=}
            [ -n "$NIXOS_FLAKE_ARG" ] || die "--flake requires a DIR[#HOST] argument"
            ;;
        -h | --help)
            usage
            exit 0
            ;;
        *) die "unknown option: $1" ;;
        esac
        shift
    done

    SUDO=
    [ "$(id -u)" = 0 ] || SUDO=sudo

    check_system
    if [ "$DRY_RUN" = 1 ]; then
        dry_run_summary
        exit 0
    fi

    confirm
    prepare_upgrade_stats
    # sh reads this script from a pipe; keep child processes off it.
    exec </dev/null
    UPGRADE_REPORT_ARMED=1
    trap 'FAIL_REASON=interrupted; exit 130' INT
    trap 'FAIL_REASON=interrupted; exit 143' TERM
    trap on_upgrade_exit EXIT
    back_up_stage2
    record_upgrade_origin
    stats_save_state || true
    case $DISTRO in
    alarm)
        back_up_grub
        back_up_alarm_kernel
        add_alarm_repository
        switch_alarm_packages
        drop_muvm_fex_rootfs
        check_alarm_boot_chain
        ;;
    debian)
        back_up_grub
        add_debian_repository
        switch_debian_packages
        drop_muvm_fex_rootfs
        check_debian_boot_chain
        ;;
    nixos)
        switch_nixos_sources
        upgrade_nixos_system
        ;;
    *)
        add_repository
        switch_packages
        drop_muvm_fex_rootfs
        check_boot_chain
        ;;
    esac
    finish
    UPGRADE_FINISHED=1
    send_upgrade_report finished "" || true
    reboot_now
}

# Last, so a truncated download runs nothing.
main "$@"
