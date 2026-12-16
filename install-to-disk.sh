#!/usr/bin/env bash
# Writes an image to a block device: a USB stick to boot from, or an internal disk to install on. First
# boot grows the partitions to the size of the device.
#
# Everything that can be checked is checked before the device is touched: that a downloaded image is the
# one its signed manifest lists, that its stream decompresses completely, that the installed system fits,
# and that the device is an idle whole disk that the running system does not use. After the write, the GPT
# and the written bytes are verified, and the image files are checked once more so a file replaced during
# the installation is noticed.
#
# Usage: install-to-disk.sh [--unverified] <device> [image]
#   device       whole disk, for example /dev/sdb; everything on it is erased
#   image        a .raw, a .raw.zst, or the first part (.raw.zst.part00) of a split image; default: the
#                local build selected by VARIANT and MYOSC_VERSION, without manifest verification. An image
#                given explicitly needs SHA256SUMS and SHA256SUMS.gpg next to it, as a release has them.
#   --unverified install an image without a signed manifest. Nothing then proves where it comes from.
#   MYOSC_INSTALL_TMPDIR   trusted writable directory for the verified copy (default: beside the image)

set -euo pipefail
shopt -s inherit_errexit

readonly OUTPUT_DIR=out
SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
IMAGE_CONFIG=$SCRIPT_DIR/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source "$SCRIPT_DIR/scripts/lib/image-identity.sh"

unverified=false
readonly PARTITION_TABLE_BYTES=$((2 * 1024 * 1024))
IMAGE_FILES=()
SNAPSHOT=

# A private leaf alone does not prevent another user renaming it or an ancestor
# during confirmation. Check from the root down; sticky directories protect owned entries.
trusted_directory() {
    local path=$1 parent=${1%/*} owner mode
    if [ "$path" != / ]; then
        trusted_directory "${parent:-/}" || return 1
    fi
    [ -d "$path" ] && [ ! -L "$path" ] || return 1
    read -r owner mode < <(stat -c '%u %a' -- "$path") || return 1
    (( owner == 0 || owner == EUID )) || return 1
    (( (8#$mode & 0022) == 0 || (8#$mode & 01000) != 0 ))
}

prepare_snapshot() {
    local parent
    parent=$(realpath -e -- "${MYOSC_INSTALL_TMPDIR:-$(dirname -- "$1")}") || fatal 'Cannot resolve snapshot directory'
    trusted_directory "$parent" || fatal "Unsafe snapshot path: $parent; set MYOSC_INSTALL_TMPDIR to a trusted directory"
    umask 077
    SNAPSHOT=$(mktemp -d -p "$parent" .install.XXXXXX) \
        || fatal "Cannot create a copy in $parent; set MYOSC_INSTALL_TMPDIR to a writable directory"
    trap 'rm -rf -- "$SNAPSHOT"' EXIT
    [ "$(stat -c '%u:%a' -- "$SNAPSHOT")" = "$EUID:700" ] || fatal 'Cannot guarantee a private snapshot directory'
}

# manifest_digest <SHA256SUMS> <name>: the checksum of the one line that lists exactly this file.
manifest_digest() {
    local sums=$1 name=$2 line digest=
    while IFS= read -r line; do
        [[ $line =~ ^([0-9a-f]{64})\ [\ *](.+)$ ]] || fatal "$sums: not a checksum line: $line"
        [ "${BASH_REMATCH[2]}" = "$name" ] || continue
        [ -z "$digest" ] || fatal "$name is listed more than once in $sums"
        digest=${BASH_REMATCH[1]}
    done < "$sums"
    [ -n "$digest" ] || fatal "$name is not listed in $sums"
    echo "$digest"
}

# manifest_parts <SHA256SUMS> <name-without-index>: the parts the manifest lists for a split image.
manifest_parts() {
    local sums=$1 prefix=$2 line
    while IFS= read -r line; do
        [[ ${line:66} == "$prefix"[0-9][0-9] ]] && echo "${line:66}"
    done < "$sums"
    return 0
}

# require_contiguous_parts <name-without-index> <part>...: part00, part01, ... without a gap.
require_contiguous_parts() {
    local prefix=$1 index=0 part
    shift
    [ "$#" -gt 0 ] || fatal "No parts of $prefix"
    for part in "$@"; do
        [ "$(basename "$part")" = "$prefix$(printf '%02d' "$index")" ] || fatal "$prefix$(printf '%02d' "$index") is missing: the image is incomplete"
        index=$((index + 1))
    done
}

# select_image_files <image> <SHA256SUMS or empty>: fills IMAGE_FILES with the files that make up the image.
# With a manifest the parts are the ones it lists; a part that was not downloaded is then noticed.
select_image_files() {
    local image=$1 sums=$2 directory prefix names name
    directory=$(dirname "$image")
    IMAGE_FILES=()
    case $image in
        *.raw.zst.part00)
            prefix=$(basename "${image%00}")
            if [ -n "$sums" ]; then
                names=$(manifest_parts "$sums" "$prefix" | sort)
            else
                names=$(find "$directory" -maxdepth 1 -name "${prefix}[0-9][0-9]" -printf '%f\n' | sort)
            fi
            while IFS= read -r name; do
                [ -z "$name" ] || IMAGE_FILES+=("$directory/$name")
            done <<< "$names"
            require_contiguous_parts "$prefix" "${IMAGE_FILES[@]}"
            ;;
        *.raw | *.raw.zst) IMAGE_FILES=("$image") ;;
        *) fatal "Unsupported image '$image': expected .raw, .raw.zst or .raw.zst.part00" ;;
    esac
    for name in "${IMAGE_FILES[@]}"; do
        { [ -f "$name" ] && [ -r "$name" ]; } || fatal "$name is missing or cannot be read"
    done
}

# image_stream <image>: the raw disk image on stdout.
image_stream() {
    case $1 in
        *.raw) cat -- "$1" ;;
        *) cat -- "${IMAGE_FILES[@]}" | zstd --decompress --stdout --quiet ;;
    esac
}

# verify_manifest_signature <SHA256SUMS>: the manifest must be signed by the key in config/trust, which is
# also the key the installed images use to verify their updates.
verify_manifest_signature() {
    local sums=$1 keyring=$SCRIPT_DIR/config/trust/manifest-keyring.pgp
    [ -s "$keyring" ] || fatal "$keyring is missing, so no manifest can be trusted; pass --unverified to install anyway"
    [ -f "$sums.gpg" ] || fatal "No $(basename "$sums").gpg next to the manifest; download it too or pass --unverified"
    gpgv --keyring "$keyring" "$sums.gpg" "$sums" 2> /dev/null || fatal "The signature of $sums is not valid for the manifest key"
}

# verify_checksums <SHA256SUMS>: every file of the image has the checksum the manifest lists for it.
verify_checksums() {
    local sums=$1 file expected actual
    for file in "${IMAGE_FILES[@]}"; do
        expected=$(manifest_digest "$sums" "$(basename "$file")")
        actual=$(sha256sum -- "$file") || fatal "Cannot read $file"
        [ "${actual%% *}" = "$expected" ] || fatal "Checksum mismatch: $file"
    done
}

warn_unverified() {
    cat >&2 << 'WARNING'
WARNING: --unverified. This image is not checked against a signed manifest: nothing
proves that it is a myosc release or that it arrived intact.
WARNING
}

# device_identity <device>: what tells this disk from another one, to notice a device that changed.
device_identity() {
    lsblk --nodeps --noheadings --bytes --output SIZE,MODEL,SERIAL,WWN "$1"
}

require_idle_whole_disk() {
    local device=$1 nodes mountpoints swap node types
    [ -b "$device" ] || fatal "$device is not a block device"
    [ "$(lsblk --nodeps --noheadings --output TYPE "$device")" = disk ] || fatal "$device is not a whole disk"
    nodes=$(lsblk --noheadings --list --paths --output NAME "$device") || fatal "Cannot list the devices on $device"
    mountpoints=$(lsblk --noheadings --output MOUNTPOINTS "$device" | tr -d '[:space:]')
    [ -z "$mountpoints" ] || fatal "$device has mounted filesystems, or the running system is on it"
    swap=$(swapon --noheadings --raw --show=NAME) || fatal "Cannot list the active swap"
    while IFS= read -r node; do
        [ -z "$node" ] || ! grep --quiet --line-regexp --fixed-strings "$(realpath -- "$node")" <<< "$nodes" || fatal "$device holds active swap"
    done <<< "$swap"
    types=$(lsblk --noheadings --raw --output TYPE "$device")
    ! grep --quiet --extended-regexp '^(crypt|lvm|raid[0-9]*|dm|mpath|verity)$' <<< "$types" \
        || fatal "$device has active device-mapper or RAID holders; close them first"
}

size_bytes() {
    local value=$1
    case $value in
        *K) echo $((${value%K} * 1024)) ;;
        *M) echo $((${value%M} * 1024 * 1024)) ;;
        *G) echo $((${value%G} * 1024 * 1024 * 1024)) ;;
        *) echo "$value" ;;
    esac
}

# installed_size_bytes: the smallest disk first boot can partition. The image only holds the boot partition
# and one root slot; first boot adds the second slot and the data partition, each at least its SizeMinBytes.
installed_size_bytes() {
    local definition value total=$PARTITION_TABLE_BYTES
    for definition in "$SCRIPT_DIR"/config/partitions/*.conf; do
        value=$(sed -n 's/^SizeMinBytes=//p' "$definition")
        [ -n "$value" ] || fatal "$definition has no SizeMinBytes"
        total=$((total + $(size_bytes "$value")))
    done
    echo "$total"
}

require_capacity() {
    local device=$1 image_size=$2 device_size installed_size
    device_size=$(sudo blockdev --getsize64 "$device") || fatal "Cannot read the size of $device"
    installed_size=$(installed_size_bytes)
    [ "$device_size" -ge "$image_size" ] || fatal "$device holds $device_size bytes, the image needs $image_size"
    [ "$device_size" -ge "$installed_size" ] \
        || fatal "$device holds $device_size bytes, the installed system needs $installed_size: first boot could not create its partitions"
}

confirm_erase() {
    local device=$1 image=$2 answer
    echo "Image:  $(basename "$image")"
    lsblk --output NAME,SIZE,MODEL,SERIAL,TRAN,WWN "$device"
    udevadm info --query=property --name="$device" | grep --extended-regexp '^(ID_SERIAL|ID_PATH)=' || true
    read -r -p "Erase $device and write the image? Type the device name to confirm: " answer
    [ "$answer" = "$device" ] || fatal "not confirmed"
}

write_image() {
    local image=$1 device=$2
    image_stream "$image" | sudo dd of="$device" bs=4M conv=fsync status=progress
    sudo partprobe "$device"
}

verify_written_disk() {
    local image=$1 device=$2 size=$3
    sudo sfdisk --verify "$device" > /dev/null || fatal "The partition table of $device is invalid after the write"
    image_stream "$image" | sudo cmp --bytes="$size" - "$device" || fatal "$device does not match the image after the write"
}

main() {
    local image size device identity sums="" file index
    while [ "${1:-}" = --unverified ]; do
        unverified=true
        shift
    done
    { [ "$#" -ge 1 ] && [ "$#" -le 2 ]; } || fatal "usage: install-to-disk.sh [--unverified] <device> [image]"
    device=$1
    if [ -n "${2:-}" ]; then
        image=$(realpath -- "$2")
        [ -f "$image" ] || fatal "$image does not exist"
        if [ "$unverified" = true ]; then
            warn_unverified
        else
            sums=$(dirname "$image")/SHA256SUMS
            [ -f "$sums" ] || fatal "No SHA256SUMS next to $image; download it with the image or pass --unverified"
            # Authenticate private copies. Confirmation may leave a long window before the write.
            prepare_snapshot "$image"
            [ -f "$sums.gpg" ] || fatal "No SHA256SUMS.gpg next to the manifest"
            cp -- "$sums" "$sums.gpg" "$SNAPSHOT/"
            sums=$SNAPSHOT/SHA256SUMS
            verify_manifest_signature "$sums"
        fi
    else
        image=$(local_build_image "$SCRIPT_DIR/$OUTPUT_DIR/builds")
        [ -n "$image" ] || fatal "no image in $OUTPUT_DIR, build one first"
        echo 'Local build selected; no signed release manifest is checked.' >&2
    fi
    select_image_files "$image" "$sums"
    if [ -n "$sums" ]; then
        for index in "${!IMAGE_FILES[@]}"; do
            file=${IMAGE_FILES[index]}
            cp --reflink=auto -- "$file" "$SNAPSHOT/"
            IMAGE_FILES[index]=$SNAPSHOT/${file##*/}
        done
        image=${IMAGE_FILES[0]}
        verify_checksums "$sums"
    fi
    require_idle_whole_disk "$device"
    size=$(image_stream "$image" | wc -c)
    [ "$size" -gt 0 ] || fatal "$image is empty or does not decompress"
    require_capacity "$device" "$size"
    identity=$(device_identity "$device")
    confirm_erase "$device" "$image"
    require_idle_whole_disk "$device"
    [ "$(device_identity "$device")" = "$identity" ] || fatal "$device changed while waiting for the confirmation"
    write_image "$image" "$device"
    verify_written_disk "$image" "$device" "$size"
    [ -z "$sums" ] || verify_checksums "$sums"
    echo "Wrote $(basename "$image") to $device and verified it."
}

main "$@"
