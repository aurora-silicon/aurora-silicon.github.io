#!/bin/sh
# Live integration check for https://aurorasilicon.org/upgrade.sh against the
# live Aurora repositories. Sources the live script (minus trailing main "$@")
# and executes its real repository-switch, package-transaction, and kernel-name
# lookup logic inside a native arm64 container for each supported distribution.
#
# Usage:
#   SCRIPT_URL=https://aurorasilicon.org/upgrade.sh sh scripts/check-upgrade-live.sh fedora 45
#   SCRIPT_URL=local sh scripts/check-upgrade-live.sh debian
set -eu

DISTRO_TARGET=${1:-}
RELEASE=${2:-}
SCRIPT_URL=${SCRIPT_URL:-https://aurorasilicon.org/upgrade.sh}
WORK_TMP=$(mktemp -d)
trap 'rm -rf "${WORK_TMP:?}"' EXIT

fetch_script() {
    out=$1
    if [ "$SCRIPT_URL" = local ]; then
        cp public/upgrade.sh "$out"
    else
        curl -fsSL --retry 3 "$SCRIPT_URL" -o "$out"
    fi
    sh -n "$out"
    # Strip only the final `main "$@"` line using pure POSIX shell (works even in minimal nixos/nix).
    last_nonempty=
    : > "$WORK_TMP/upgrade-lib.sh"
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] && last_nonempty=$line
        if [ "$line" != 'main "$@"' ]; then
            printf '%s\n' "$line" >> "$WORK_TMP/upgrade-lib.sh"
        fi
    done < "$out"
    if [ "$last_nonempty" != 'main "$@"' ]; then
        echo 'error: expected trailing main "$@" in upgrade.sh' >&2
        exit 1
    fi
}

check_fedora_live() {
    rel=$1
    curl -fsSL "https://copr.fedorainfracloud.org/coprs/g/asahi/fedora-remix-branding/repo/fedora-${rel}/group_asahi-fedora-remix-branding-fedora-${rel}.repo" \
        -o /etc/yum.repos.d/_copr_asahi_branding.repo
    dnf -y install asahi-repos
    rm -f /etc/yum.repos.d/_copr_asahi_branding.repo
    dnf -y install --allowerasing --allow-vendor-change \
        fedora-asahi-remix-release-kde \
        fedora-asahi-remix-release-identity-kde \
        asahi-platform-metapackage-core \
        dracut grubby

    fetch_script "$WORK_TMP/upgrade.sh"

    # Run the live script's real add_repository + switch_packages + kernel lookup.
    sh -eu -c '
        . "$1"
        SUDO=
        FEDORA=$2
        SOURCE=asahi-fedora
        add_repository
        switch_packages

        # Extract the exact kernel= assignment from check_boot_chain() in the live script.
        eval "$(awk "/^check_boot_chain\(\)/,/^}/ { print }" "$1" |
            awk "/^[[:space:]]*kernel=/{flag=1} flag{print; if (!/\\\\$/ && !/\|[[:space:]]*$/) flag=0}")"
        echo "RESOLVED_KERNEL=$kernel"
        [ -n "$kernel" ] || die "check_boot_chain resolved empty kernel"
        test -s "/boot/vmlinuz-$kernel" || die "/boot/vmlinuz-$kernel is missing"
        test -d "/usr/lib/modules/$kernel" || die "/usr/lib/modules/$kernel is missing"
        test -d "/boot/dtb-$kernel" || die "/boot/dtb-$kernel is missing"
        rpm -q aurora-release >/dev/null || die "aurora-release not installed"
        if rpm -qa "fedora-asahi-remix-release*" | grep -q .; then
            die "fedora-asahi-remix-release* still installed"
        fi
        echo "FEDORA_${FEDORA}_LIVE_CHECK=PASS (kernel=$kernel)"
    ' _ "$WORK_TMP/upgrade-lib.sh" "$rel"
}

check_alarm_live() {
    sed -i 's/^#*DisableSandbox/DisableSandbox/' /etc/pacman.conf
    grep -q '^DisableSandbox' /etc/pacman.conf || sed -i '/^\[options\]/a DisableSandbox' /etc/pacman.conf
    pacman-key --init >/dev/null 2>&1 || true
    pacman-key --populate archlinuxarm >/dev/null 2>&1 || true
    cat <<'EOF' >> /etc/pacman.conf

[asahi-alarm]
SigLevel = Optional TrustAll
Server = https://asahi-alarm.org/repo/$arch
EOF
    pacman -Sy --noconfirm --disable-download-timeout
    pacman -S --noconfirm --disable-download-timeout asahi-scripts asahi-fwextract m1n1 || true

    fetch_script "$WORK_TMP/upgrade.sh"

    sh -eu -c '
        . "$1"
        SUDO=
        SOURCE=asahi-alarm
        add_alarm_repository
        switch_alarm_packages
        kernel=$(pacman -Q linux-aurora | cut -d" " -f2)
        echo "RESOLVED_KERNEL=$kernel"
        mkinitcpio -p linux-aurora
        test -s "$BOOT/vmlinuz-linux-aurora" || die "$BOOT/vmlinuz-linux-aurora is missing"
        test -s "$BOOT/initramfs-linux-aurora.img" || die "$BOOT/initramfs-linux-aurora.img is missing"
        echo "ALARM_LIVE_CHECK=PASS (kernel=$kernel)"
    ' _ "$WORK_TMP/upgrade-lib.sh"
}

check_debian_family_live() {
    kind=$1
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq curl gnupg ca-certificates dracut || apt-get install -y -qq curl gnupg ca-certificates initramfs-tools

    fetch_script "$WORK_TMP/upgrade.sh"

    sh -eu -c '
        . "$1"
        SUDO=
        . /etc/os-release
        case "$2" in
        debian) check_debian asahi-debian ;;
        ubuntu) check_debian asahi-debian ;;
        esac
        add_debian_repository
        switch_debian_packages

        # Extract the exact kernel= lookup from check_debian_boot_chain() in the live script.
        eval "$(awk "/^check_debian_boot_chain\(\)/,/^}/ { print }" "$1" |
            awk "/^[[:space:]]*kernel=/{flag=1} flag{print; if (/\)[[:space:]]*$/) flag=0}")"
        echo "RESOLVED_KERNEL=$kernel"
        [ -n "$kernel" ] || die "check_debian_boot_chain resolved empty kernel"
        test -s "$BOOT/vmlinuz-$kernel" || die "$BOOT/vmlinuz-$kernel is missing"
        test -d "/lib/modules/$kernel" || die "/lib/modules/$kernel is missing"
        echo "${2}_LIVE_CHECK=PASS (kernel=$kernel)"
    ' _ "$WORK_TMP/upgrade-lib.sh" "$kind"
}

check_nixos_live() {
    fetch_script "$WORK_TMP/upgrade.sh"
    mkdir -p "$WORK_TMP/nixos/firmware"
    cat <<'EOF' > "$WORK_TMP/nixos/flake.nix"
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    apple-silicon = {
      url = "github:nix-community/nixos-apple-silicon";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
  outputs = { self, nixpkgs, apple-silicon, ... }: {
    nixosConfigurations.mac = nixpkgs.lib.nixosSystem {
      system = "aarch64-linux";
      modules = [
        apple-silicon.nixosModules.apple-silicon-support
        ./configuration.nix
      ];
    };
  };
}
EOF
    cat <<'EOF' > "$WORK_TMP/nixos/configuration.nix"
{ ... }: {
  networking.hostName = "mac";
  fileSystems."/" = { device = "/dev/nvme0n1p5"; fsType = "btrfs"; };
  boot.loader.efi.canTouchEfiVariables = false;
  hardware.asahi.peripheralFirmwareDirectory = ./firmware;
  system.stateVersion = "25.05";
}
EOF

    sh -eu -c '
        . "$1"
        SUDO=
        SOURCE=asahi-nixos
        NIXOS_DIR=$2
        NIXOS_HOST=mac
        switch_nixos_sources
        kver=$(nix --extra-experimental-features "nix-command flakes" eval --raw \
            "$NIXOS_DIR#nixosConfigurations.mac.config.boot.kernelPackages.kernel.version" \
            --option extra-substituters "$NIXOS_CACHE_URL" \
            --option extra-trusted-public-keys "$NIXOS_CACHE_KEY")
        echo "NIXOS_RESOLVED_KERNEL=$kver"
        echo "NIXOS_LIVE_CHECK=PASS (kernel=$kver)"
    ' _ "$WORK_TMP/upgrade-lib.sh" "$WORK_TMP/nixos"
}

case "$DISTRO_TARGET" in
fedora) check_fedora_live "${RELEASE:?missing fedora release (44 or 45)}" ;;
alarm) check_alarm_live ;;
debian | ubuntu) check_debian_family_live "$DISTRO_TARGET" ;;
nixos) check_nixos_live ;;
*)
    echo "usage: $0 <fedora <44|45>|alarm|debian|ubuntu|nixos>" >&2
    exit 2
    ;;
esac
