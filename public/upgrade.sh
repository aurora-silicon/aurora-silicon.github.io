#!/bin/sh
# Upgrades a Fedora Asahi Remix, Asahi Arch Linux ARM, or Gravity Linux install
# to Aurora Linux's Stage 2, kernel, boot tools and packages.
#
#   curl -fsSL https://aurorasilicon.org/upgrade.sh | sh
#
# Preview what the upgrade would do without making changes:
#   curl -fsSL https://aurorasilicon.org/upgrade.sh | sh -s -- --dry-run
#
# Answer yes to confirmation prompts (including the reboot):
#   curl -fsSL https://aurorasilicon.org/upgrade.sh | sh -s -- --yes
#
# Stage 1 stays as it is. Nothing changes until you confirm, existing Stage 2
# images are kept on the ESP with a .pre-aurora suffix, and any boot-stub or
# Stage 1 upgrade is only printed as a next-step command, never run automatically.

set -eu

FEED=https://aurorasilicon.org/fedora-aurora
ALARM_FEED=https://aurorasilicon.org/alarm-aurora
ALARM_REPO=$ALARM_FEED/testing/aarch64
ALARM_KEY=A33623FB30665BEFAA0FFB6DE35EC749219B20F7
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
OFFER_TARGET_FW=27.2
OFFER_TARGET_AURA=v1.0.0b23
STAGE2=
STAGE2_TRIAL=
BACKUP=
STAGE2_UPDATER=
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

# The package set an Aurora Fedora system installs on upgrade.
PACKAGES="
    kernel-aurora kernel-aurora-modules-extra aurora-userpages aura uboot-aurora
    update-aura aurora-stub-tools
    aurora-platform aurora-release aurora-logos aurora-remix-scripts aurora-firstboot
    aurora-sep aurora-firmware aurora-audio avd-fw alsa-ucm-conf-aurora speakerguardd-v2
    mesa-aurora-dri-drivers mesa-aurora-vulkan-drivers
    aurora-flatpak-gl
"

# Gravity Linux packages replaced by Aurora's Fedora stack (never includes kernel-16k*).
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

# Prior kernels preserved in /boot and the GRUB menu for recovery.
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

say() { printf '\n==> %s\n' "$*"; }
die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<'EOF'
Usage: upgrade.sh [OPTIONS]

Upgrades Fedora Asahi Remix (44/45), Asahi Arch Linux ARM, or Gravity Linux
(Fedora 44/45) to Aurora Linux (kernel, Aura Stage 2, U-Boot, update-aura,
aurora-stub-tools, and packages).

Options:
  -n, --dry-run   Check the system and print the upgrade plan without changes
  -y, --yes       Answer yes to confirmation prompts (including reboot)
  -h, --help      Show this help message and exit
EOF
}

free_mb() { df -Pm "$1" | awk 'NR == 2 { print $4 }'; }

find_aura_bin() {
    for p in /usr/lib/aurora-boot/aura.bin /usr/lib64/aura/aura.bin /usr/lib64/m1n1/m1n1.bin /usr/lib/asahi-boot/m1n1.bin; do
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
            # Equal mtime: prefer aurora/* when update-aura is active, m1n1/* otherwise.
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

run_stage2_updater() {
    if command -v update-aura >/dev/null 2>&1; then
        STAGE2_UPDATER=update-aura
        $SUDO update-aura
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

fw_ge() {
    a1=${1%%.*}
    case $1 in
    *.*) a2=${1#*.}; a2=${a2%%.*} ;;
    *) a2=0 ;;
    esac
    b1=${2%%.*}
    case $2 in
    *.*) b2=${2#*.}; b2=${b2%%.*} ;;
    *) b2=0 ;;
    esac
    case "$a1$a2$b1$b2" in
    "" | *[!0-9]*) return 1 ;;
    esac
    [ "$a1" -gt "$b1" ] || { [ "$a1" -eq "$b1" ] && [ "$a2" -ge "$b2" ]; }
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
# for Ryan's three boot-stub / Aura upgrade cases. Never runs aurora-stub.
detect_stub_handoff() {
    STUB_OFFER=unknown
    STUB_NEXT_CMD=
    STUB_OS_FW=$(read_dt_chosen "aurora,os-fw-version" "asahi,os-fw-version" "os-fw-version" || true)
    [ -n "$STUB_OS_FW" ] || return 0
    STUB_SYS_FW=$(read_dt_chosen "aurora,system-fw-version" "asahi,system-fw-version" "system-fw-version" || true)

    auth_s1=$(read_dt_chosen "aura,stage1-version" || true)
    aura_s1=$(read_dt_chosen "aurora,aura-stage1-version" "aura-stage1-version" || true)
    m1n1_s1=$(read_dt_chosen "asahi,m1n1-stage1-version" "m1n1-stage1-version" || true)
    aura_s2=$(read_dt_chosen "aurora,aura-stage2-version" "aura,stage2-version" "aura-stage2-version" || true)
    m1n1_s2=$(read_dt_chosen "asahi,m1n1-stage2-version" "m1n1-stage2-version" || true)

    STUB_S1=${auth_s1:-${aura_s1:-${m1n1_s1:-unknown}}}
    STUB_S2=${aura_s2:-${m1n1_s2:-unknown}}

    if ! fw_ge "$STUB_OS_FW" "$OFFER_TARGET_FW"; then
        STUB_OFFER=upgrade-stub
        STUB_NEXT_CMD="sudo aurora-stub upgrade-stub"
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
    if [ -n "$aura_s2" ]; then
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
    upgrade-stub)
        if [ -n "$STUB_SYS_FW" ] && ! fw_ge "$STUB_SYS_FW" "$OFFER_TARGET_FW"; then
            cat <<EOF
Boot stub upgrade available (macOS $STUB_OS_FW -> $OFFER_TARGET_FW + Aura $OFFER_TARGET_AURA Stage 1 & Stage 2).
macOS system firmware $OFFER_TARGET_FW+ is required first (currently $STUB_SYS_FW).
Update macOS first, then after rebooting into Aurora run:
  $STUB_NEXT_CMD
Nothing is staged or run automatically.

EOF
        else
            cat <<EOF
Boot stub upgrade available (macOS $STUB_OS_FW -> $OFFER_TARGET_FW + Aura $OFFER_TARGET_AURA Stage 1 & Stage 2).
After rebooting into Aurora, run this one-shot command when ready:
  $STUB_NEXT_CMD
Nothing is staged or run automatically.

EOF
        fi
        ;;
    upgrade-aura)
        cat <<EOF
Aura bootloader upgrade available (boot stub is macOS $STUB_OS_FW; Stage 1 is $STUB_S1, Stage 2 is $STUB_S2; target is $OFFER_TARGET_AURA).
After rebooting into Aurora, run this one-shot command when ready:
  $STUB_NEXT_CMD
Nothing is staged or run automatically.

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

check_gravity() {
    DISTRO=fedora
    SOURCE=gravity-fedora

    is_fedora_base=0
    case " ${ID_LIKE:-} " in
    *" fedora "*) is_fedora_base=1 ;;
    esac
    if [ "$is_fedora_base" = 0 ] && has_rpm_any gravity-release fedora-repos; then
        is_fedora_base=1
    fi
    if [ "$is_fedora_base" != 1 ] || ! command -v rpm >/dev/null 2>&1 || ! command -v dnf >/dev/null 2>&1; then
        die "cannot map Gravity Linux base (${PRETTY_NAME:-${ID:-unknown}}, ID_LIKE=${ID_LIKE:-none}) safely to an Aurora repository; back up your files and install Aurora with the Aurora installer (https://aurorasilicon.org)"
    fi

    FEDORA=${VERSION_ID:-}
    case $FEDORA in
    44 | 45) ;;
    *)
        die "this script supports Gravity Linux on Fedora 44 and 45 (found: ${FEDORA:-unknown}); upgrade to Fedora 44 or 45 first, or back up your files and install Aurora with the Aurora installer (https://aurorasilicon.org)"
        ;;
    esac
    REPO_CHECK=$FEED/$FEDORA/testing/aarch64/repodata/repomd.xml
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
        die "unsupported distribution (${PRETTY_NAME:-${ID:-unknown}}); this script upgrades Fedora Asahi Remix (44/45), Asahi Arch Linux ARM, and Gravity Linux (Fedora 44/45) to Aurora Linux"
    fi
    FEDORA=${VERSION_ID:-}
    # The releases the Aurora feed publishes.
    case $FEDORA in
    44 | 45) ;;
    *) die "this script supports Fedora Asahi Remix 44 and 45 (found: ${FEDORA:-unknown})" ;;
    esac
    REPO_CHECK=$FEED/$FEDORA/testing/aarch64/repodata/repomd.xml
}

check_alarm() {
    DISTRO=alarm
    SOURCE=asahi-alarm
    [ ! -e "$AURORA_IMAGE_LAYOUT" ] ||
        die "this is already an Aurora Linux install; update it with: sudo pacman -Syu"
    command -v pacman >/dev/null 2>&1 ||
        die "pacman not found; cannot upgrade Arch Linux ARM"

    has_asahi_pkg=0
    has_pacman_any asahi-meta asahi-desktop-meta linux-asahi asahi-scripts && has_asahi_pkg=1
    has_asahi_repo=0
    grep -q '^\[asahi-alarm\]' "$PACMAN_CONF" 2>/dev/null && has_asahi_repo=1
    has_aurora_rerun=0
    if grep -q '^\[aurora\]' "$PACMAN_CONF" 2>/dev/null && pacman -Q linux-aurora >/dev/null 2>&1; then
        has_aurora_rerun=1
    fi

    if [ "$has_aurora_rerun" != 1 ]; then
        if [ "$has_asahi_repo" != 1 ] && [ "$has_asahi_pkg" != 1 ]; then
            die "this script is for Asahi Arch Linux ARM, but neither [asahi-alarm] in $PACMAN_CONF nor Asahi packages (asahi-meta, asahi-desktop-meta, linux-asahi) were found"
        fi
        if [ "$has_asahi_pkg" != 1 ]; then
            die "this script is for Asahi Arch Linux ARM, but no Asahi meta or kernel package (asahi-meta, asahi-desktop-meta, linux-asahi, linux-aurora) is installed"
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
    PRETTY_NAME=
    # shellcheck disable=SC1090
    . "$OS_RELEASE"

    if [ "${ID:-}" = gravity ] || has_rpm_any gravity-release gravity-repos gravity-repos-experimental gravity-platform-metapackage; then
        check_gravity
    elif [ "${ID:-}" = archarm ] || { [ "${ID:-}" = arch ] && { has_pacman_any asahi-meta asahi-desktop-meta linux-asahi asahi-scripts || grep -q '^\[asahi-alarm\]' "$PACMAN_CONF" 2>/dev/null; }; }; then
        check_alarm
    elif [ "${ID:-}" = fedora-asahi-remix ] || has_rpm_any aurora-release asahi-platform-metapackage asahi-repos fedora-asahi-remix-release; then
        check_fedora
    else
        die "unsupported distribution (${PRETTY_NAME:-${ID:-unknown}}); this script upgrades Fedora Asahi Remix (44/45), Asahi Arch Linux ARM, and Gravity Linux (Fedora 44/45) to Aurora Linux"
    fi

    findmnt -n "$ESP" >/dev/null || die "the EFI system partition isn't mounted at $ESP"

    [ "$(free_mb /)" -ge "$MIN_ROOT_MB" ] || die "need ${MIN_ROOT_MB} MB free on /"
    [ "$(free_mb "$BOOT")" -ge "$MIN_BOOT_MB" ] || die "need ${MIN_BOOT_MB} MB free on $BOOT"

    curl -fsSL -o /dev/null "$REPO_CHECK" ||
        die "cannot reach the Aurora package repository ($REPO_CHECK)"
}

confirm() {
    case $SOURCE in
    asahi-alarm)
        cat <<EOF

This upgrades your Asahi Arch Linux ARM install to Aurora Linux: it adds
Aurora's repository ahead of other repositories in /etc/pacman.conf, installs
Aurora's Stage 2, GRUB, kernel, update-aura, aurora-stub-tools, Mesa and audio
stack (using the testing channel), preserves the previous kernel for recovery,
and updates the rest of the system. Your files and settings stay.
EOF
        ;;
    gravity-fedora)
        cat <<EOF

This upgrades your Gravity Linux (Fedora $FEDORA) install to Aurora Linux: it
adds Aurora's repository (testing channel), installs Aurora's Stage 2, kernel,
U-Boot, update-aura, aurora-stub-tools, Mesa, speakerguardd-v2 audio stack and
system identity, removes Gravity's repositories and platform packages while
keeping your previous kernel in the boot menu for recovery, and updates the
rest of the system. Your files and settings stay.
EOF
        ;;
    *)
        cat <<EOF

This upgrades your Fedora install to Aurora Linux: it adds Aurora's repository
(testing channel), installs Aurora's Stage 2, kernel, U-Boot, update-aura,
aurora-stub-tools, Mesa, audio stack and system identity, removes the Asahi
repositories while keeping the previous kernel in the boot menu for recovery,
and updates the rest of the system. Your files and settings stay.
EOF
        ;;
    esac
    cat <<EOF

Don't use the system until it has finished and rebooted. It replaces the
graphics libraries, so applications started before the reboot may fail to
open or draw wrongly.

EOF
    [ "$YES" = 1 ] && return
    printf 'Continue? [y/N] '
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
    printf 'Source install: %s (%s)\n' "$SOURCE" "${PRETTY_NAME:-${ID:-unknown}}"
    if [ "$DISTRO" = alarm ]; then
        printf 'Target repository: %s\n' "$ALARM_REPO"
        printf 'Packages to install: %s\n' "$(echo "$ALARM_PACKAGES" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
        printf 'Boot recovery: back up existing Stage 2 (*.pre-aurora), GRUB EFI, and linux-asahi under %s/pre-aurora\n' "$BOOT"
        printf 'Boot chain: mkinitcpio -p linux-aurora, grub-install, grub-mkconfig, update-aura\n'
    else
        printf 'Target repository: %s/%s/testing/aarch64\n' "$FEED" "$FEDORA"
        printf 'Packages to install: %s\n' "$(echo "$PACKAGES" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
        if [ "$SOURCE" = gravity-fedora ]; then
            # shellcheck disable=SC2086
            rem=$(installed_rpms $GRAVITY_REMOVE_CANDIDATES)
            [ -z "$rem" ] || printf 'Gravity packages to remove: %s\n' "$rem"
        elif has_rpm_any asahi-repos; then
            printf 'Asahi repositories to remove: asahi-repos\n'
        fi
        printf 'Boot recovery: keep existing Stage 2 (*.pre-aurora) and prior kernel entries in GRUB\n'
        printf 'Boot chain: dracut --no-hostonly, grubby default, /boot/dtb link, update-aura\n'
    fi
    printf '\n'
    print_stub_handoff
}

back_up_stage2() {
    # Only root can read the ESP. Back up every existing Stage 2 image so
    # aurora/*, m1n1/*, boot-ctxr.bin, boot.bin, and dual-layout ESPs all work.
    backed=0
    for rel in aurora/boot-ctxr.bin m1n1/boot-ctxr.bin aurora/boot.bin m1n1/boot.bin; do
        src="$ESP/$rel"
        dst="$src.pre-aurora"
        if $SUDO test -s "$src"; then
            # update-aura keeps only the previous image, and it may run several times here.
            $SUDO test -e "$dst" || $SUDO cp --preserve=timestamps "$src" "$dst"
            backed=1
        fi
    done
    [ "$backed" = 1 ] ||
        die "Stage 2 image not found on $ESP (checked aurora/ and m1n1/ boot.bin and boot-ctxr.bin)"
    STAGE2=$(pick_stage2) || die "Stage 2 image not found on $ESP"
    BACKUP="$STAGE2.pre-aurora"
}

back_up_grub() {
    $SUDO test -s "$GRUB_EFI" || die "$GRUB_EFI not found"
    $SUDO test -e "$GRUB_EFI.pre-aurora" || $SUDO cp --preserve=timestamps "$GRUB_EFI" "$GRUB_EFI.pre-aurora"
}

back_up_alarm_kernel() {
    # linux-aurora conflicts with linux-asahi, so pacman removes linux-asahi.
    # Copy the prior Asahi kernel under $BOOT/pre-aurora/ (outside $BOOT/vmlinuz-*
    # so update-aura's DTB check is unaffected) and register a GRUB recovery entry.
    $SUDO test -s "$BOOT/vmlinuz-linux-asahi" || return 0
    if ! $SUDO test -s "$BOOT/pre-aurora/vmlinuz-linux-asahi"; then
        say "Backing up previous Asahi kernel for GRUB recovery"
        $SUDO mkdir -p "$BOOT/pre-aurora"
        $SUDO cp --preserve=timestamps "$BOOT/vmlinuz-linux-asahi" "$BOOT/pre-aurora/vmlinuz-linux-asahi"
        if $SUDO test -s "$BOOT/initramfs-linux-asahi.img"; then
            $SUDO cp --preserve=timestamps "$BOOT/initramfs-linux-asahi.img" "$BOOT/pre-aurora/initramfs-linux-asahi.img"
        fi
        if $SUDO test -s "$BOOT/initramfs-linux-asahi-fallback.img"; then
            $SUDO cp --preserve=timestamps "$BOOT/initramfs-linux-asahi-fallback.img" "$BOOT/pre-aurora/initramfs-linux-asahi-fallback.img"
        fi
    fi

    if $SUDO test -d "$GRUB_D"; then
        tmp_grub=$(mktemp)
        cat <<'EOF' >"$tmp_grub"
#!/bin/sh
set -e
[ -s /boot/pre-aurora/vmlinuz-linux-asahi ] || exit 0
boot_uuid=$(grub-probe --target=fs_uuid /boot 2>/dev/null || true)
root_uuid=$(grub-probe --target=fs_uuid / 2>/dev/null || true)
prefix=/pre-aurora
if [ -n "$boot_uuid" ] && [ "$boot_uuid" = "$root_uuid" ]; then
    prefix=/boot/pre-aurora
fi
# Carry root=/rootflags=/cryptdevice=/rd.luks.* args from the running boot so
# btrfs subvolumes and LUKS-encrypted roots boot cleanly in recovery.
kargs=
if [ -r /proc/cmdline ]; then
    for tok in $(cat /proc/cmdline); do
        case $tok in
        root=* | rootflags=* | cryptdevice=* | rd.luks.*)
            kargs="${kargs:+$kargs }$tok"
            ;;
        esac
    done
fi
if [ -z "$kargs" ]; then
    [ -n "$root_uuid" ] || exit 0
    kargs="root=UUID=$root_uuid"
fi
cat <<ENTRY
menuentry 'Previous Asahi Linux kernel (recovery)' --class gnu-linux --class gnu --class os {
    insmod gzio
    insmod part_gpt
    insmod ext2
    insmod btrfs
ENTRY
if [ -n "$boot_uuid" ]; then
    printf '    search --no-floppy --fs-uuid --set=root %s\n' "$boot_uuid"
fi
printf '    linux %s/vmlinuz-linux-asahi %s rw\n' "$prefix" "$kargs"
if [ -s /boot/pre-aurora/initramfs-linux-asahi-fallback.img ]; then
    printf '    initrd %s/initramfs-linux-asahi-fallback.img\n' "$prefix"
elif [ -s /boot/pre-aurora/initramfs-linux-asahi.img ]; then
    printf '    initrd %s/initramfs-linux-asahi.img\n' "$prefix"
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

add_repository() {
    rpm -q aurora-repos >/dev/null 2>&1 && return
    say "Adding the Aurora repository"
    $SUDO dnf -y --repofrompath="aurora,$FEED/$FEDORA/testing/aarch64" \
        --setopt=aurora.gpgcheck=1 --setopt=aurora.gpgkey="$FEED/RPM-GPG-KEY-aurora" \
        install aurora-repos
}

add_alarm_repository() {
    say "Adding the Aurora repository"
    # Add the key, then sign it locally by pinned fingerprint (fails if key differs).
    key=$(mktemp)
    curl -fsSL -o "$key" "$ALARM_FEED/aurora-alarm.asc" || {
        rm -f "${key:?}"
        die "cannot download Aurora's signing key"
    }
    $SUDO pacman-key --add "$key" >/dev/null
    rm -f "${key:?}"
    $SUDO pacman-key --lsign-key "$ALARM_KEY" >/dev/null ||
        die "the downloaded key isn't Aurora's ($ALARM_KEY)"

    grep -q '^\[aurora\]' "$PACMAN_CONF" && return
    conf=$(mktemp)
    # List [aurora] first so Aurora's builds win over Asahi's and Arch's packages.
    awk -v server="$ALARM_REPO" '
        !done && /^\[/ && $0 != "[options]" {
            print "[aurora]"
            print "SigLevel = Required DatabaseRequired"
            print "Server = " server
            print ""
            done = 1
        }
        { print }
        END { exit !done }' "$PACMAN_CONF" >"$conf" || {
        rm -f "${conf:?}"
        die "$PACMAN_CONF lists no repositories"
    }
    $SUDO test -e "$PACMAN_CONF.pre-aurora" || $SUDO cp -p "$PACMAN_CONF" "$PACMAN_CONF.pre-aurora"
    $SUDO cp "$conf" "$PACMAN_CONF"
    rm -f "${conf:?}"
}

switch_packages() {
    say "Installing Aurora's packages"

    # Keep prior kernels user-installed so metapackage swaps never prune them.
    # shellcheck disable=SC2086
    prior_kernels=$(installed_rpms $FEDORA_RECOVERY_KERNELS)
    if [ -n "$prior_kernels" ]; then
        # shellcheck disable=SC2086
        $SUDO dnf -y mark user $prior_kernels
    fi

    extra=
    # Only systems with a boot splash get Aurora's.
    rpm -q plymouth >/dev/null 2>&1 && extra=plymouth-theme-aurora
    # Bring Aurora's x86 rootfs + Mesa overlay when FEX or Gravity x86 is present.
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
            # One transaction: install Aurora's full stack while replacing Gravity's
            # protected metapackage, repos, logos, bootloader, and audio stack.
            # shellcheck disable=SC2086
            $SUDO dnf -y --refresh --setopt=protected_packages= --allow-vendor-change \
                do --allowerasing --action=install $PACKAGES $extra --action=remove $gravity_remove
        else
            # shellcheck disable=SC2086
            $SUDO dnf -y --refresh install --allowerasing --allow-vendor-change $PACKAGES $extra
        fi

        # Clean up any remaining Gravity or Asahi repo packages without pruning old kernels.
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

    # One transaction, so a failure leaves the system as it was. The vendor
    # switch is needed once: Asahi's protected metapackage blocks it otherwise.
    # shellcheck disable=SC2086
    $SUDO dnf -y --refresh install --allowerasing --allow-vendor-change $PACKAGES $extra

    # Asahi's kernels and bootloader must not replace Aurora's on a later update.
    if rpm -q asahi-repos >/dev/null 2>&1; then
        say "Removing the Asahi repositories"
        $SUDO dnf -y remove asahi-repos
    fi

    say "Updating the rest of the system"
    $SUDO dnf -y upgrade
}

switch_alarm_packages() {
    say "Installing Aurora's packages"
    extra=
    # Module builds need the headers of the kernel they build for.
    pacman -Q linux-asahi-headers >/dev/null 2>&1 && extra=linux-aurora-headers
    pacman -Q plymouth >/dev/null 2>&1 && extra="${extra:+$extra }plymouth-theme-aurora"

    if pacman -Q speakersafetyd >/dev/null 2>&1 && command -v systemctl >/dev/null 2>&1; then
        $SUDO systemctl disable --now speakersafetyd.service >/dev/null 2>&1 || true
    fi

    # One transaction with the full upgrade Arch expects, so a failure leaves
    # the system as it was. --ask=4 answers pacman's conflict-removal prompts.
    # shellcheck disable=SC2086
    $SUDO pacman -Syu --noconfirm --needed --ask=4 $ALARM_PACKAGES $extra

    # pacman applies no unit presets; apply Aurora's presets and enable FEX Mesa.
    # shellcheck disable=SC2086
    units=$(pacman -Qlq $ALARM_PACKAGES |
        sed -nE 's#^/usr/lib/systemd/system/([^/@]+[.](service|socket|timer|path))$#\1#p')
    # shellcheck disable=SC2086
    [ -z "$units" ] || $SUDO systemctl preset --preset-mode=enable-only $units
    if $SUDO test -f /usr/lib/systemd/system/aurora-fex-mesa.service; then
        $SUDO systemctl enable aurora-fex-mesa.service
    fi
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
    pre_a=$1
    pre_m=$2
    pre_ac=$3
    pre_mc=$4
    AURA=$(find_aura_bin) || die "Aurora Stage 2 binary not found"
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
                die "$ESP/$trial_rel is not Aurora's Stage 2"
            STAGE2_TRIAL="$ESP/$trial_rel"
            STAGE2=$(pick_stage2 "$pre_a" "$pre_m" "$AURA" "$pre_ac" "$pre_mc" || true)
            resolve_backup
            return 0
        fi
    fi

    STAGE2=$(pick_stage2 "$pre_a" "$pre_m" "$AURA" "$pre_ac" "$pre_mc") ||
        die "Stage 2 image not found on $ESP"
    resolve_backup
    # Stage 2 starts with the Aura binary, followed by device trees and U-Boot.
    $SUDO cmp -s -n "$aura_sz" "$AURA" "$STAGE2" || die "$STAGE2 is not Aurora's Stage 2"
}

check_boot_chain() {
    say "Checking the boot chain"
    kernel=$(rpm -q kernel-aurora-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -V | tail -n 1)
    # A host-only image would be fitted to the running kernel, not this one.
    $SUDO dracut -f --no-hostonly --kver "$kernel"
    $SUDO test -s "$BOOT/vmlinuz-$kernel" || die "$BOOT/vmlinuz-$kernel is missing"
    $SUDO test -s "$BOOT/initramfs-$kernel.img" || die "$BOOT/initramfs-$kernel.img is missing"
    $SUDO test -d "$BOOT/dtb-$kernel" || die "$BOOT/dtb-$kernel is missing"

    case $($SUDO grubby --default-kernel) in
    *"/vmlinuz-$kernel") ;;
    *) $SUDO grubby --set-default="$BOOT/vmlinuz-$kernel" ;;
    esac
    [ "$(readlink "$BOOT/dtb" 2>/dev/null || true)" = "dtb-$kernel" ] || $SUDO ln -sfn "dtb-$kernel" "$BOOT/dtb"

    pre_a=$(stage2_hash "$ESP/aurora/boot.bin")
    pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")
    pre_ac=$(stage2_hash "$ESP/aurora/boot-ctxr.bin")
    pre_mc=$(stage2_hash "$ESP/m1n1/boot-ctxr.bin")
    run_stage2_updater
    verify_stage2_written "$pre_a" "$pre_m" "$pre_ac" "$pre_mc"
}

check_alarm_boot_chain() {
    say "Checking the boot chain"
    kernel=$(pacman -Q linux-aurora | cut -d' ' -f2)
    $SUDO mkinitcpio -p linux-aurora
    $SUDO test -s "$BOOT/vmlinuz-linux-aurora" || die "$BOOT/vmlinuz-linux-aurora is missing"
    $SUDO test -s "$BOOT/initramfs-linux-aurora.img" || die "$BOOT/initramfs-linux-aurora.img is missing"

    # GRUB as Aurora's images install it.
    $SUDO grub-install --target=arm64-efi --efi-directory="$ESP" --removable --no-nvram
    $SUDO grub-mkconfig -o "$GRUB_CFG"
    $SUDO grep -q 'vmlinuz-linux-aurora' "$GRUB_CFG" || die "$GRUB_CFG has no entry for linux-aurora"

    pre_a=$(stage2_hash "$ESP/aurora/boot.bin")
    pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")
    pre_ac=$(stage2_hash "$ESP/aurora/boot-ctxr.bin")
    pre_mc=$(stage2_hash "$ESP/m1n1/boot-ctxr.bin")
    run_stage2_updater
    verify_stage2_written "$pre_a" "$pre_m" "$pre_ac" "$pre_mc"
}

finish() {
    stage2_rel=${STAGE2#"$ESP"/}
    backup_rel=${BACKUP#"$ESP"/}
    if [ "$DISTRO" = alarm ]; then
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
The previous Asahi kernel is saved in the GRUB menu for recovery.

EOF
    else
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
    fi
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
    # Aurora's Mesa needs Aurora's kernel, so new applications fail until then.
    $SUDO systemctl reboot || echo "Reboot as soon as you can with: systemctl reboot"
}

main() {
    YES=0
    DRY_RUN=0
    for arg in "$@"; do
        case $arg in
        -y | --yes) YES=1 ;;
        -n | --dry-run) DRY_RUN=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        *) die "unknown option: $arg" ;;
        esac
    done

    SUDO=
    [ "$(id -u)" = 0 ] || SUDO=sudo

    check_system
    if [ "$DRY_RUN" = 1 ]; then
        dry_run_summary
        exit 0
    fi

    confirm
    # sh reads this script from a pipe; keep child processes off it.
    exec </dev/null
    back_up_stage2
    if [ "$DISTRO" = alarm ]; then
        back_up_grub
        back_up_alarm_kernel
        add_alarm_repository
        switch_alarm_packages
        drop_muvm_fex_rootfs
        check_alarm_boot_chain
    else
        add_repository
        switch_packages
        drop_muvm_fex_rootfs
        check_boot_chain
    fi
    finish
    reboot_now
}

# Last, so a truncated download runs nothing.
main "$@"
