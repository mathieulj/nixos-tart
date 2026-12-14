#!/usr/bin/env bash
# Installs the `nixos-tart` configuration from this repository onto the VM's
# disk. Run as root from the NixOS installer ISO; see `README.md`.
#
# Given the type and base64 fields of an SSH public key as arguments, also
# installs it as the key that `admin` offers GitHub first.
set -euo pipefail

if [[ $# -ne 0 && $# -ne 2 ]]; then
    echo "usage: $0 [<github-key-type> <github-key-base64>]" >&2
    exit 2
fi

disk=/dev/vda

if [[ -n "$(lsblk --noheadings --output FSTYPE "$disk")" ]]; then
    echo "$disk already holds a filesystem, refusing to overwrite it" >&2
    exit 1
fi

parted --script "$disk" -- \
    mklabel gpt \
    mkpart ESP fat32 1MiB 1GiB \
    set 1 esp on \
    mkpart nixos ext4 1GiB 100%
mkfs.fat -F 32 -n ESP "${disk}1"
mkfs.ext4 -L nixos "${disk}2"

mount "${disk}2" /mnt
mount --mkdir -o umask=077 "${disk}1" /mnt/boot

nixos-install --no-root-passwd --flake "path:$(dirname "$(realpath "$0")")#nixos-tart"

if [[ $# -eq 2 ]]; then
    nixos-enter --root /mnt --command "
        install -d -o admin -g users -m 700 /home/admin /home/admin/.ssh
        install -o admin -g users -m 644 /dev/stdin /home/admin/.ssh/github.pub
    " <<<"$1 $2"
fi

echo "Installed. Powering off so the VM can be started without the ISO."
poweroff
