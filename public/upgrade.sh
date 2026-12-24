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
#   2. Check the boot stub and Aura Stage 1/2 against Beta 1 (macOS 27.2 stub,
#      Aura v1.0.0b23) and plan the stub step shown in the confirmation.
#   3. Switch package sources to Aurora and remove Asahi/Gravity repositories.
#   4. Perform the full upgrade (kernel, aura, U-Boot, update-aura,
#      aurora-stub-tools, userland) while keeping the prior kernel for recovery.
#   5. Run the stub step (aurora-stub upgrade-stub or upgrade-aura): in this
#      session when the running kernel already has Aurora's APFS module and
#      /dev/sep-pnon and no Stage 2 trial is pending, otherwise once at the next
#      boot on the console before the login screen. It asks for the Mac owner's
#      password and then needs one Recovery visit.

set -eu

FEED=https://aurorasilicon.org/fedora-aurora
ALARM_FEED=https://aurorasilicon.org/alarm-aurora
ALARM_REPO=$ALARM_FEED/testing/aarch64
ALARM_KEY=A33623FB30665BEFAA0FFB6DE35EC749219B20F7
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
# Stub step: none | now | next-boot | manual | blocked (see plan_stub_step).
STUB_STEP=none
STUB_STEP_WHY=
STUB_RUN=
STUB_ALLOW=1
# Stub container size for upgrades and fresh installs (Ryan 2026-12-20):
# 6 GB = 5722 MiB, the same constant as aurora-stub and aurora-installer.
STUB_GROW_TARGET_MB=5722
STUB_STATE_DIR=/var/lib/aurora-upgrade
STUB_UNIT_DIR=/etc/systemd/system
STUB_UNIT=aurora-upgrade-stub.service
SEP_DEV=/dev/sep-pnon
# aurora-stub refusals meaning the stub can't grow from the running system:
# the partitions after it (EFI, /boot, root) must move first.
STUB_RELOCATE_RE='requires LUKS2\+Btrfs|offline relocation|contiguous unallocated space|refusing to shrink Linux|protected/non-movable|pass --disk <whole-disk>'
PROC_FILESYSTEMS=/proc/filesystems
STUB_TTY=/dev/tty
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
      --flake DIR[#HOST] NixOS flake directory (and optional host) instead of /etc/nixos
      --no-stub-step     Upgrade packages only; leave the boot stub / Aura Stage 1
                         step for later (sudo aurora-stub upgrade-stub|upgrade-aura)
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
# Detection only; plan_stub_step and run_stub_step decide how the step runs.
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

# The firmware floor: a 27.2 stub needs macOS system firmware 27.2 or newer.
stub_sysfw_blocked() {
    [ "$STUB_OFFER" = upgrade-stub ] && [ -n "$STUB_SYS_FW" ] || return 1
    sys_cmp=0
    fw_cmp "$STUB_SYS_FW" "$OFFER_TARGET_FW" || sys_cmp=$?
    [ "$sys_cmp" -eq 1 ]
}

# The aurora-stub arguments for the offered step. upgrade-stub grows a smaller
# stub to the 6 GB target in place (never shrinks a bigger one) and stages the
# Beta 1 Stage 1 from the beta channel; upgrade-aura replaces Stage 1 only.
stub_run_args() {
    case $STUB_OFFER in
    upgrade-stub) STUB_RUN="upgrade-stub --version beta --grow-stub --grow-target-mb $STUB_GROW_TARGET_MB" ;;
    upgrade-aura) STUB_RUN="upgrade-aura --version beta" ;;
    *) STUB_RUN= ;;
    esac
}

# aurora-stub reads the owner's records through Aurora's APFS kernel module
# (APFS_IOC_OWNER_RECORDS on a read-only Preboot mount), commits the boot
# policies through /dev/sep-pnon and finds the booted stub by the Aura Stage 2
# apfs-preboot-uuid property. Asahi kernels and m1n1 have none of these, so
# on those installs the step runs after the reboot into Aurora's kernel.
stub_kernel_ready() {
    [ -e "$SEP_DEV" ] || return 1
    [ -r "$DT_CHOSEN/apfs-preboot-uuid" ] || return 1
    grep -qw apfs "$PROC_FILESYSTEMS" 2>/dev/null && return 0
    command -v modinfo >/dev/null 2>&1 && modinfo apfs >/dev/null 2>&1
}

# aurora-stub confirms and reads the owner password on a terminal.
stub_has_tty() {
    { : <"$STUB_TTY"; } 2>/dev/null
}

# The systemd boot continuation needs a writable /etc/systemd/system.
stub_can_arm() {
    [ "$DISTRO" != nixos ] && command -v systemctl >/dev/null 2>&1
}

# Decide how the stub step runs (STUB_STEP):
#   none       stub, Stage 1 and Stage 2 are already Beta 1 (or no stub data)
#   blocked    macOS system firmware is below 27.2; update macOS first
#   now        run in this session after the packages (kernel already ready)
#   next-boot  run once on the console at the next boot, before the login screen
#   manual     print the command (opted out, NixOS, or no systemd)
plan_stub_step() {
    stub_run_args
    STUB_STEP_WHY=
    case $STUB_OFFER in
    upgrade-stub | upgrade-aura) ;;
    *)
        STUB_STEP=none
        return 0
        ;;
    esac
    if stub_sysfw_blocked; then
        STUB_STEP=blocked
        STUB_STEP_WHY="macOS system firmware $STUB_SYS_FW is older than $OFFER_TARGET_FW"
    elif [ "$STUB_ALLOW" != 1 ]; then
        STUB_STEP=manual
        STUB_STEP_WHY="--no-stub-step"
    elif stub_kernel_ready && [ -z "$STAGE2_TRIAL" ] && stub_has_tty; then
        STUB_STEP=now
    elif stub_can_arm; then
        STUB_STEP=next-boot
        if ! stub_kernel_ready; then
            STUB_STEP_WHY="the running kernel has no Aurora APFS module or /dev/sep-pnon yet"
        elif [ -n "$STAGE2_TRIAL" ]; then
            STUB_STEP_WHY="the new Stage 2 trial must commit on the next boot first"
        else
            STUB_STEP_WHY="no terminal for the owner password"
        fi
    else
        STUB_STEP=manual
        STUB_STEP_WHY="this system cannot arm a boot-time step"
    fi
}

stub_target_text() {
    case $STUB_OFFER in
    upgrade-stub)
        printf 'boot stub macOS %s -> %s (grown to 6 GB if smaller) + Aura %s Stage 1 & Stage 2' \
            "$STUB_OS_FW" "$OFFER_TARGET_FW" "$OFFER_TARGET_AURA"
        ;;
    upgrade-aura)
        printf 'Aura Stage 1 %s -> %s (boot stub macOS %s stays)' "$STUB_S1" "$OFFER_TARGET_AURA" "$STUB_OS_FW"
        ;;
    esac
}

stub_step_text() {
    case $STUB_OFFER in
    upgrade-stub)
        printf '%s\n%s' "It asks for the Mac owner's (macOS administrator's) password, stages the" \
            "upgrade and offers to power off for one Recovery visit."
        ;;
    *)
        printf '%s\n%s' "It stages Stage 1 and offers to power off for one Recovery visit, where" \
            "Finish Installation asks for the Mac owner's password."
        ;;
    esac
}

stub_blocked_text() {
    cat <<EOF
Stub step blocked: offline relocation needed.
The boot stub must grow to 6 GB first, and the partitions after it (EFI,
/boot and the Linux root) have to move to make room. That move can't run on
this install's running, unencrypted root yet.
Your Linux install is fully upgraded and keeps booting on its current boot
stub; you don't need to do anything now. Run this upgrade command again
after a later Aurora update:
  curl -fsSL https://aurorasilicon.org/upgrade.sh | sh
Progress on moving unencrypted roots: https://github.com/aurora-silicon/apfs/issues/200
EOF
}

# Run aurora-stub on the terminal and keep a copy of what it printed, so a
# refusal can be explained. script(1) gives it the terminal it needs.
run_stub_logged() {
    $SUDO install -d -m 0700 "$STUB_STATE_DIR"
    if command -v script >/dev/null 2>&1; then
        # shellcheck disable=SC2086
        $SUDO script -qec "aurora-stub $STUB_RUN" "$STUB_STATE_DIR/stub-step.log" <"$STUB_TTY"
    else
        # shellcheck disable=SC2086
        $SUDO aurora-stub $STUB_RUN <"$STUB_TTY"
    fi
}

stub_needs_relocation() {
    $SUDO grep -Eq "$STUB_RELOCATE_RE" "$STUB_STATE_DIR/stub-step.log" 2>/dev/null
}

print_recovery_visit() {
    cat <<EOF
The Recovery visit: when the Mac has powered off, hold the power button until
Startup Options appears, select this Linux install's startup disk and click
Continue. In the Recovery window, run Finish Installation and enter the Mac
owner's password. The Mac then restarts into Aurora Linux.
EOF
}

print_stub_handoff() {
    detect_stub_handoff
    plan_stub_step
    case $STUB_STEP in
    blocked)
        cat <<EOF
Boot stub upgrade available ($(stub_target_text)).
macOS system firmware $OFFER_TARGET_FW+ is required first (currently $STUB_SYS_FW).
Update macOS first, then after rebooting into Aurora run:
  sudo aurora-stub $STUB_RUN

EOF
        ;;
    now)
        cat <<EOF
Boot stub step: $(stub_target_text).
After the packages, this script runs:
  sudo aurora-stub $STUB_RUN
$(stub_step_text)

EOF
        ;;
    next-boot)
        cat <<EOF
Boot stub step: $(stub_target_text).
It runs once at the next boot, on the screen before the login window, because
$STUB_STEP_WHY:
  sudo aurora-stub $STUB_RUN
$(stub_step_text)

EOF
        ;;
    manual)
        cat <<EOF
Boot stub step available: $(stub_target_text).
Not run by this script ($STUB_STEP_WHY). After rebooting into Aurora, run:
  sudo aurora-stub $STUB_RUN
It needs the Mac owner's password and one Recovery visit.

EOF
        ;;
    esac
}

# The boot continuation: a one-shot console unit before the display manager.
# The script removes its own unit first, so it never runs twice, even after a
# power cut. Skipping it or a refusal leaves Linux booting normally.
arm_stub_step() {
    $SUDO install -d -m 0700 "$STUB_STATE_DIR"
    $SUDO tee "$STUB_STATE_DIR/stub-step.sh" >/dev/null <<EOF
#!/bin/bash
# Aurora Linux upgrade, boot stub step. Armed by upgrade.sh on $(date -u +%Y-%m-%dT%H:%MZ 2>/dev/null || echo unknown).
# One shot: the unit is removed before anything else runs.
rm -f '$STUB_UNIT_DIR/$STUB_UNIT' '$STUB_UNIT_DIR/multi-user.target.wants/$STUB_UNIT'
command -v plymouth >/dev/null 2>&1 && plymouth quit 2>/dev/null
result() { printf '%s %s\\n' "\$(date -u +%Y-%m-%dT%H:%M:%SZ)" "\$1" >>'$STUB_STATE_DIR/stub-step.result'; }
cat <<'TEXT'

Aurora Linux upgrade: last step
  $(stub_target_text)

$(stub_step_text)
Then hold the power button until Startup Options appears, select this Linux
install's startup disk, click Continue, run Finish Installation in Recovery
and enter the owner's password. The Mac restarts into Aurora Linux.
TEXT
printf '\\nUpgrade the boot stub now? [Y/n] (Linux starts normally in 10 minutes) '
if ! read -r -t 600 answer; then answer=n; fi
case \$answer in
n | N | no | NO)
    result skipped
    printf '\\nSkipped. Your system is upgraded. Run it later with:\\n  sudo aurora-stub $STUB_RUN\\n'
    sleep 5
    exit 0
    ;;
esac
modprobe apfs 2>/dev/null
if command -v script >/dev/null 2>&1; then
    script -qec 'aurora-stub $STUB_RUN' '$STUB_STATE_DIR/stub-step.log'
else
    aurora-stub $STUB_RUN
fi
rc=\$?
result "rc=\$rc"
if [ "\$rc" = 0 ]; then
    printf '\\nStaged. If the Mac did not power off, power it off now (sudo poweroff) and make the Recovery visit.\\n'
elif grep -Eq '$STUB_RELOCATE_RE' '$STUB_STATE_DIR/stub-step.log' 2>/dev/null; then
    result blocked-relocation
    printf '\\n'
    cat <<'TEXT'
$(stub_blocked_text)
TEXT
else
    printf '\\nThe boot stub step stopped (exit %s). Linux starts normally and your packages are upgraded.\\n' "\$rc"
    printf 'Check: sudo aurora-stub upgrade-stub --status\\nRetry: sudo aurora-stub $STUB_RUN\\n'
fi
printf 'Press Enter to continue. '
read -r -t 120 _ || :
exit 0
EOF
    $SUDO chmod 0700 "$STUB_STATE_DIR/stub-step.sh"
    $SUDO tee "$STUB_UNIT_DIR/$STUB_UNIT" >/dev/null <<EOF
[Unit]
Description=Aurora Linux upgrade: boot stub and Aura Stage 1 step
ConditionPathExists=$STUB_STATE_DIR/stub-step.sh
After=local-fs.target systemd-user-sessions.service network-online.target aurora-stage2-commit.service
Wants=network-online.target
Before=display-manager.service getty@tty1.service

[Service]
Type=oneshot
ExecStart=/bin/bash $STUB_STATE_DIR/stub-step.sh
StandardInput=tty
StandardOutput=tty
StandardError=tty
TTYPath=/dev/tty1
TTYReset=yes
TTYVHangup=yes
TimeoutStartSec=infinity
RemainAfterExit=no

[Install]
WantedBy=multi-user.target
EOF
    $SUDO systemctl enable "$STUB_UNIT" >/dev/null 2>&1 ||
        $SUDO ln -sfn "$STUB_UNIT_DIR/$STUB_UNIT" "$STUB_UNIT_DIR/multi-user.target.wants/$STUB_UNIT"
    $SUDO test -e "$STUB_UNIT_DIR/multi-user.target.wants/$STUB_UNIT" || return 1
}

# Returns 0 when the Mac is staged and must power off for the Recovery visit
# (no ordinary reboot), 1 when the ordinary reboot should follow.
run_stub_step() {
    # Recheck now that Stage 2 is on the ESP: a Stage 2-only gap is closed and
    # an armed Stage 2 trial must commit before Stage 1 can change.
    detect_stub_handoff
    plan_stub_step
    say "Boot stub and Aura Stage 1 step"
    case $STUB_STEP in
    none)
        echo "Boot stub and Aura Stage 1 are current; nothing to do."
        return 1
        ;;
    blocked | manual)
        print_stub_handoff
        return 1
        ;;
    next-boot)
        if arm_stub_step; then
            print_stub_handoff
            return 1
        fi
        echo "Could not arm the boot-time step."
        STUB_STEP=manual
        STUB_STEP_WHY="arming the boot-time step failed"
        print_stub_handoff
        return 1
        ;;
    esac
    print_stub_handoff
    $SUDO modprobe apfs 2>/dev/null || :
    if run_stub_logged; then
        echo
        print_recovery_visit
        return 0
    fi
    echo
    if stub_needs_relocation; then
        stub_blocked_text
        return 1
    fi
    echo "The boot stub step stopped; your packages are upgraded."
    # The new kernel and Stage 2 may provide what this session lacked. Try
    # once more at the next boot; aurora-stub refuses anything unsafe to repeat.
    if stub_can_arm && arm_stub_step; then
        echo "It runs once more at the next boot, before the login screen."
    else
        echo "After rebooting into Aurora, run: sudo aurora-stub $STUB_RUN"
    fi
    return 1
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
    *) die "this script supports Fedora Asahi Remix 44 and 45 (found: ${FEDORA:-unknown})" ;;
    esac
    REPO_CHECK=$FEED/$FEDORA/testing/aarch64/repodata/repomd.xml
}

check_alarm() {
    DISTRO=alarm
    SOURCE=${1:-asahi-alarm}
    [ ! -e "$AURORA_IMAGE_LAYOUT" ] ||
        die "this is already an Aurora Linux install; update it with: sudo pacman -Syu"
    command -v pacman >/dev/null 2>&1 ||
        die "pacman not found; cannot upgrade Arch Linux ARM"

    if [ "$SOURCE" = asahi-alarm ]; then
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
    elif [ "${ID:-}" = archarm ] || { [ "${ID:-}" = arch ] && { has_pacman_any asahi-meta asahi-desktop-meta linux-asahi asahi-scripts || grep -q '^\[asahi-alarm\]' "$PACMAN_CONF" 2>/dev/null; }; }; then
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
    plan_stub_step
}

confirm() {
    say "[1/4] Detected: $SOURCE (${PRETTY_NAME:-${ID:-unknown}}, boot chain: $BOOT_CHAIN)"
    say "[2/4] Boot stub and Aura check"
    if [ "$STUB_OFFER" = none ]; then
        echo "Boot stub ($STUB_OS_FW) and Aura ($STUB_S1 / $STUB_S2) are already current."
    elif [ "$STUB_OFFER" = unknown ]; then
        echo "Boot stub firmware properties not present in $DT_CHOSEN."
    else
        print_stub_handoff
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
    printf '[1/4] Source install: %s (%s)\n' "$SOURCE" "${PRETTY_NAME:-${ID:-unknown}}"
    printf '      Boot chain: %s (stub=%s, Stage 1=%s, Stage 2=%s)\n' \
        "$BOOT_CHAIN" "${STUB_OS_FW:-unknown}" "${STUB_S1:-unknown}" "${STUB_S2:-unknown}"
    printf '[2/4] Boot stub / Aura offer: %s\n' "${STUB_NEXT_CMD:-none needed (current or unavailable)}"
    if [ -n "$STUB_RUN" ]; then
        printf '      Stub step: %s: aurora-stub %s%s\n' "$STUB_STEP" "$STUB_RUN" "${STUB_STEP_WHY:+ ($STUB_STEP_WHY)}"
    fi
    case $DISTRO in
    alarm)
        printf '[3/4] Target repository: %s\n' "$ALARM_REPO"
        printf '[4/4] Packages to install: %s\n' "$(echo "$ALARM_PACKAGES" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
        printf '      Boot recovery: back up existing Stage 2 (*.pre-aurora), GRUB EFI, and prior kernel under %s/pre-aurora\n' "$BOOT"
        printf '      Boot chain: mkinitcpio -p linux-aurora, grub-install, grub-mkconfig, update-aura\n'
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
        printf '      Boot recovery: keep existing Stage 2 (*.pre-aurora) and prior kernel entries in GRUB\n'
        printf '      Boot chain: dracut --no-hostonly, grubby default, /boot/dtb link, update-aura\n'
        ;;
    esac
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
    rpm -q aurora-repos >/dev/null 2>&1 && return
    say "[3/4] Adding the Aurora Fedora repository"
    $SUDO dnf -y --repofrompath="aurora,$FEED/$FEDORA/testing/aarch64" \
        --setopt=aurora.gpgcheck=1 --setopt=aurora.gpgkey="$FEED/RPM-GPG-KEY-aurora" \
        install aurora-repos
}

add_alarm_repository() {
    say "[3/4] Adding the Aurora ALARM repository"
    key=$(mktemp)
    curl -fsSL -o "$key" "$ALARM_FEED/aurora-alarm.asc" || {
        rm -f "${key:?}"
        die "cannot download Aurora's signing key"
    }
    $SUDO pacman-key --add "$key" >/dev/null
    rm -f "${key:?}"
    $SUDO pacman-key --lsign-key "$ALARM_KEY" >/dev/null ||
        die "the downloaded key isn't Aurora's ($ALARM_KEY)"

    conf=$(mktemp)
    $SUDO test -e "$PACMAN_CONF.pre-aurora" || $SUDO cp -p "$PACMAN_CONF" "$PACMAN_CONF.pre-aurora"

    # Strip any [gravity] / [gravity-experimental] sections so Gravity repos
    # cannot shadow Aurora, and prepend [aurora] before the first repository.
    has_aurora=0
    grep -q '^\[aurora\]' "$PACMAN_CONF" && has_aurora=1
    awk -v server="$ALARM_REPO" -v has_aurora="$has_aurora" '
        /^\[gravity(-experimental)?\]$/ { skip = 1; next }
        /^\[/ { skip = 0 }
        skip { next }
        !has_aurora && !done && /^\[/ && $0 != "[options]" {
            print "[aurora]"
            print "SigLevel = Required DatabaseRequired"
            print "Server = " server
            print ""
            done = 1
        }
        { print }
        END { if (!has_aurora && !done) exit 1 }' "$PACMAN_CONF" >"$conf" || {
        rm -f "${conf:?}"
        die "$PACMAN_CONF lists no repositories"
    }
    $SUDO cp "$conf" "$PACMAN_CONF"
    rm -f "${conf:?}"
}

add_debian_repository() {
    say "[3/4] Switching Debian APT sources to Aurora"
    key_asc=$(mktemp)
    key_gpg=$(mktemp)
    curl -fsSL -o "$key_asc" "$DEBIAN_FEED/aurora-debian-archive.asc" || {
        rm -f "${key_asc:?}" "${key_gpg:?}"
        die "cannot download Aurora's Debian archive signing key"
    }
    fpr=$(gpg --show-keys --with-colons "$key_asc" 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }')
    if [ "$fpr" != "$DEBIAN_KEY" ]; then
        rm -f "${key_asc:?}" "${key_gpg:?}"
        die "the downloaded Debian archive key fingerprint ($fpr) does not match Aurora's ($DEBIAN_KEY)"
    fi
    gpg --batch --yes --dearmor -o "$key_gpg" "$key_asc" || {
        rm -f "${key_asc:?}" "${key_gpg:?}"
        die "failed to dearmor Aurora's Debian archive key"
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

    # shellcheck disable=SC2086
    $SUDO dnf -y --refresh install --allowerasing --allow-vendor-change $PACKAGES $extra

    if rpm -q asahi-repos >/dev/null 2>&1; then
        say "Removing the Asahi repositories"
        $SUDO dnf -y remove asahi-repos
    fi

    say "Updating the rest of the system"
    $SUDO dnf -y upgrade
}

switch_alarm_packages() {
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

    # shellcheck disable=SC2086
    $SUDO pacman -Syu --noconfirm --needed --ask=4 $ALARM_PACKAGES $extra

    # shellcheck disable=SC2086
    units=$(pacman -Qlq $ALARM_PACKAGES |
        sed -nE 's#^/usr/lib/systemd/system/([^/@]+[.](service|socket|timer|path))$#\1#p')
    # shellcheck disable=SC2086
    [ -z "$units" ] || $SUDO systemctl preset --preset-mode=enable-only $units
    if $SUDO test -f /usr/lib/systemd/system/aurora-fex-mesa.service; then
        $SUDO systemctl enable aurora-fex-mesa.service
    fi
}

switch_debian_packages() {
    say "[4/4] Installing Aurora's Debian packages"

    # Keep prior kernels installed for GRUB recovery.
    prior_debs=$(dpkg-query -W -f '${Status}\t${Package}\n' 'linux-image-*' 2>/dev/null |
        awk -F'\t' '$1 == "install ok installed" && $2 !~ /^linux-image-(.*-)?aurora$/ { print $2 }' | tr '\n' ' ')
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
            STAGE2_JUST_UPDATED=1
            resolve_backup
            return 0
        fi
    fi

    STAGE2=$(pick_stage2 "$pre_a" "$pre_m" "$AURA" "$pre_ac" "$pre_mc") ||
        die "Stage 2 image not found on $ESP"
    resolve_backup
    $SUDO cmp -s -n "$aura_sz" "$AURA" "$STAGE2" || die "$STAGE2 is not Aurora's Stage 2"
    STAGE2_JUST_UPDATED=1
}

check_boot_chain() {
    say "Checking the boot chain"
    kernel=$(rpm -q kernel-aurora-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -V | tail -n 1)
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

check_debian_boot_chain() {
    say "Checking the boot chain"
    kernel=$(dpkg-query -W -f '${Status}\t${Package}\n' 'linux-image-*-aurora' 2>/dev/null |
        awk -F'\t' '$1 == "install ok installed" { sub(/^linux-image-/, "", $2); print $2 }' | sort -V | tail -n 1)
    [ -n "$kernel" ] || die "installed linux-image-*-aurora package not found"
    if command -v dracut >/dev/null 2>&1; then
        $SUDO dracut --force --no-hostonly "$BOOT/initrd.img-$kernel" "$kernel"
    elif command -v update-initramfs >/dev/null 2>&1; then
        $SUDO update-initramfs -u -k "$kernel"
    else
        die "neither dracut nor update-initramfs found"
    fi
    $SUDO test -s "$BOOT/vmlinuz-$kernel" || die "$BOOT/vmlinuz-$kernel is missing"
    $SUDO test -s "$BOOT/initrd.img-$kernel" || die "$BOOT/initrd.img-$kernel is missing"

    $SUDO grub-install --target=arm64-efi --efi-directory="$ESP" --removable --no-nvram
    $SUDO update-grub
    $SUDO grep -q "vmlinuz-$kernel" "$GRUB_CFG" || die "$GRUB_CFG has no entry for vmlinuz-$kernel"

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
The previous kernel is saved in the GRUB menu for recovery.

EOF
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
    while [ $# -gt 0 ]; do
        case $1 in
        -y | --yes) YES=1 ;;
        -n | --dry-run) DRY_RUN=1 ;;
        --no-stub-step) STUB_ALLOW=0 ;;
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
    # sh reads this script from a pipe; keep child processes off it.
    exec </dev/null
    # Load the running kernel's APFS module before the package upgrade can
    # replace that kernel's module tree.
    if [ "$STUB_STEP" = now ]; then
        $SUDO modprobe apfs 2>/dev/null || :
    fi
    back_up_stage2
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
    # A staged stub upgrade powers off for the Recovery visit instead of an
    # ordinary reboot.
    if run_stub_step; then
        exit 0
    fi
    reboot_now
}

# Last, so a truncated download runs nothing.
main "$@"
