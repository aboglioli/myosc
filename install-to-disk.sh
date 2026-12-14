#!/usr/bin/env bash
# Writes an image to a block device: a USB stick to boot from, or an internal disk to install on. First
# boot grows the partitions to the size of the device.
#
# Everything that can be checked is checked before the device is touched: the checksum of a downloaded
# image, that its stream decompresses completely, that it fits, and that the device is an idle whole disk
# that the running system does not use. After the write, the GPT and the written bytes are verified.
#
# Usage: install-to-disk.sh [--unverified] <device> [image]
#   device       whole disk, for example /dev/sdb; everything on it is erased
#   image        a .raw, a .raw.zst, or the first part (.raw.zst.part00) of a split image; default: the
#                newest in out/. An image given explicitly needs a SHA256SUMS file next to it that lists
#                it, unless --unverified is given.

set -euo pipefail

readonly OUTPUT_DIR=out
SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
IMAGE_CONFIG=$SCRIPT_DIR/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source "$SCRIPT_DIR/scripts/lib/image-identity.sh"

unverified=false

newest_image() {
    find "$SCRIPT_DIR/$OUTPUT_DIR" -name "${IMAGE_NAME}-*_*.raw" -printf '%T@ %p\n' 2> /dev/null | sort -nr | head -1 | cut -d' ' -f2
}

# image_files <image>: the files that make up the image, one per line.
image_files() {
    local image=$1 prefix
    case $image in
        *.raw.zst.part00)
            prefix=${image%00}
            find "$(dirname "$image")" -maxdepth 1 -name "$(basename "$prefix")[0-9][0-9]" | sort
            ;;
        *.raw | *.raw.zst) echo "$image" ;;
        *) die "Unsupported image '$image': expected .raw, .raw.zst or .raw.zst.part00" ;;
    esac
}

# image_stream <image>: the raw disk image on stdout.
image_stream() {
    local image=$1 file
    local -a files
    mapfile -t files < <(image_files "$image")
    case $image in
        *.raw) cat "$image" ;;
        *) for file in "${files[@]}"; do cat "$file"; done | zstd --decompress --stdout --quiet ;;
    esac
}

# verify_manifest_signature <SHA256SUMS>: the manifest must be signed by the key in config/trust, which is
# also the key the installed images use to verify their updates.
verify_manifest_signature() {
    local sums=$1 keyring=$SCRIPT_DIR/config/trust/manifest-keyring.pgp
    [ -s "$keyring" ] || return 0
    [ -f "$sums.gpg" ] || die "No $(basename "$sums").gpg next to the manifest; download it too or pass --unverified"
    gpgv --keyring "$keyring" "$sums.gpg" "$sums" 2> /dev/null || die "The signature of $sums is not valid for the manifest key"
}

verify_checksums() {
    local image=$1 file sums line
    sums=$(dirname "$image")/SHA256SUMS
    [ -f "$sums" ] || die "No SHA256SUMS next to $image; download it with the image or pass --unverified"
    verify_manifest_signature "$sums"
    while IFS= read -r file; do
        line=$(grep --fixed-strings " $(basename "$file")" "$sums" || true)
        [ -n "$line" ] || die "$(basename "$file") is not listed in $sums"
        (cd "$(dirname "$file")" && echo "$line" | sha256sum --check --quiet) || die "Checksum mismatch: $file"
    done < <(image_files "$image")
}

require_idle_whole_disk() {
    local device=$1 mountpoints swap types
    [ -b "$device" ] || die "$device is not a block device"
    [ "$(lsblk --nodeps --noheadings --output TYPE "$device")" = disk ] || die "$device is not a whole disk"
    mountpoints=$(lsblk --noheadings --output MOUNTPOINTS "$device" | tr -d '[:space:]')
    [ -z "$mountpoints" ] || die "$device has mounted filesystems, or the running system is on it"
    swap=$(swapon --noheadings --show=NAME)
    [[ $swap != *"$device"* ]] || die "$device holds active swap"
    types=$(lsblk --noheadings --raw --output TYPE "$device")
    ! grep --quiet --extended-regexp '^(crypt|lvm|raid[0-9]*|dm|mpath|verity)$' <<< "$types" \
        || die "$device has active device-mapper or RAID holders; close them first"
}

require_capacity() {
    local device=$1 image_size=$2 device_size
    device_size=$(blockdev --getsize64 "$device")
    [ "$device_size" -ge "$image_size" ] || die "$device holds $device_size bytes, the image needs $image_size"
}

confirm_erase() {
    local device=$1 image=$2 answer
    echo "Image:  $(basename "$image")"
    lsblk --output NAME,SIZE,MODEL,SERIAL,TRAN,WWN "$device"
    udevadm info --query=property --name="$device" | grep --extended-regexp '^(ID_SERIAL|ID_PATH)=' || true
    read -r -p "Erase $device and write the image? Type the device name to confirm: " answer
    [ "$answer" = "$device" ] || die "not confirmed"
}

write_image() {
    local image=$1 device=$2
    image_stream "$image" | sudo dd of="$device" bs=4M conv=fsync status=progress
    sudo partprobe "$device"
}

verify_written_disk() {
    local image=$1 device=$2 size=$3
    sudo sfdisk --verify "$device" > /dev/null || die "The partition table of $device is invalid after the write"
    cmp --bytes="$size" <(image_stream "$image") "$device" || die "$device does not match the image after the write"
}

main() {
    local image size device
    while [ "${1:-}" = --unverified ]; do
        unverified=true
        shift
    done
    device=${1:?usage: install-to-disk.sh [--unverified] <device> [image]}
    if [ -n "${2:-}" ]; then
        image=$(realpath -- "$2")
        [ -f "$image" ] || die "$image does not exist"
        [ "$unverified" = true ] || verify_checksums "$image"
    else
        image=$(newest_image)
        [ -n "$image" ] || die "no image in $OUTPUT_DIR, build one first"
    fi
    image_files "$image" > /dev/null
    require_idle_whole_disk "$device"
    size=$(image_stream "$image" | wc -c)
    [ "$size" -gt 0 ] || die "$image is empty or does not decompress"
    require_capacity "$device" "$size"
    confirm_erase "$device" "$image"
    write_image "$image" "$device"
    verify_written_disk "$image" "$device" "$size"
    echo "Wrote $(basename "$image") to $device and verified it."
}

main "$@"
