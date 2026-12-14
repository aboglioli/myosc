#!/usr/bin/env bash
# Writes the newest image from out/ to a block device: a USB stick to boot from, or an internal disk to
# install on. First boot grows the partitions to the size of the device.
#
# Usage: install-to-disk.sh <device> [image]
#   device   whole disk, for example /dev/sdb; everything on it is erased
#   image    a .raw or .raw.zst file, for example one downloaded from a release; default: the newest in out/

set -euo pipefail

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

IMAGE_CONFIG=$PWD/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh

readonly OUTPUT_DIR=out

newest_image() {
    find "$OUTPUT_DIR" -name "${IMAGE_NAME}_*.raw" -printf '%T@ %p\n' | sort -nr | head -1 | cut -d' ' -f2
}

require_removable_target() {
    local device=$1
    [ -b "$device" ] || die "$device is not a block device"
    [ "$(lsblk --nodeps --noheadings --output TYPE "$device")" = disk ] || die "$device is not a whole disk"
    local mountpoints
    mountpoints=$(lsblk --noheadings --output MOUNTPOINTS "$device" | tr -d '[:space:]')
    [ -z "$mountpoints" ] || die "$device has mounted filesystems"
}

confirm_erase() {
    local device=$1 answer
    lsblk --output NAME,SIZE,MODEL,TRAN "$device"
    read -r -p "Erase $device and write the image? Type the device name to confirm: " answer
    [ "$answer" = "$device" ] || die "not confirmed"
}

write_image() {
    local image=$1 device=$2
    case $image in
        *.zst) zstd --decompress --stdout "$image" | sudo dd of="$device" bs=4M conv=fsync status=progress ;;
        *) sudo dd if="$image" of="$device" bs=4M conv=fsync status=progress ;;
    esac
}

main() {
    local device=${1:?usage: install-to-disk.sh <device> [image]} image=${2:-}
    [ -n "$image" ] || image=$(newest_image)
    [ -n "$image" ] || die "no image in $OUTPUT_DIR, build one first"
    [ -f "$image" ] || die "$image does not exist"
    require_removable_target "$device"
    confirm_erase "$device"
    write_image "$image" "$device"
    sudo partprobe "$device"
    echo "Wrote $image to $device."
}

main "$@"
