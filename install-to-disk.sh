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
#        install-to-disk.sh --check [--unverified] [image]
#   --check      run every check of the image and stop: no device is named, read or written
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
# shellcheck source=scripts/lib/version.sh
source "$SCRIPT_DIR/scripts/lib/version.sh"

readonly PARTITION_TABLE_BYTES=$((2 * 1024 * 1024))
readonly MANIFEST_KEYRING=$SCRIPT_DIR/config/trust/manifest-keyring.pgp
readonly USAGE='usage: install-to-disk.sh [--unverified] <device> [image]
       install-to-disk.sh --check [--unverified] [image]'

# The files that hold the image, in order. The selection fills it once; every later step (measuring,
# writing, comparing) reads these files and no other path. For a signed image they are the private copies.
IMAGE_FILES=()
# All modes write from a private, inspected disk image. Only downloads have a signed manifest.
SNAPSHOT=
SNAPSHOT_MANIFEST=

remove_snapshot() {
    [ -z "$SNAPSHOT" ] || rm -rf -- "$SNAPSHOT"
}

# --- 1. choosing the image -------------------------------------------------------------------------------

# Your own build: nothing signs it, and nothing needs to.
select_local_build() {
    local image
    image=$(local_build_image "$SCRIPT_DIR/$OUTPUT_DIR/builds")
    echo 'Local build selected; no signed release manifest is checked.' >&2
    select_image_files "$image" ""
}

select_unverified_image() {
    local image
    image=$(existing_image "$1")
    cat >&2 << 'WARNING'
WARNING: --unverified. This image is not checked against a signed manifest: nothing
proves that it is a myosc release or that it arrived intact.
WARNING
    select_image_files "$image" ""
}

# A download. The manifest and the image files are copied to a private directory first and authenticated
# there, so a file replaced while the installer waits for the confirmation is never written.
select_signed_image() {
    local image manifest index file
    image=$(existing_image "$1")
    manifest=${image%/*}/SHA256SUMS
    [ -f "$manifest" ] || fatal "No SHA256SUMS next to $image; download it with the image or pass --unverified"

    umask 077
    create_snapshot "$image"
    [ -f "$manifest.gpg" ] || fatal "No SHA256SUMS.gpg next to the manifest; download it too or pass --unverified"
    cp -- "$manifest" "$manifest.gpg" "$SNAPSHOT/"
    SNAPSHOT_MANIFEST=$SNAPSHOT/SHA256SUMS
    verify_manifest_signature "$SNAPSHOT_MANIFEST"

    select_image_files "$image" "$SNAPSHOT_MANIFEST"
    for index in "${!IMAGE_FILES[@]}"; do
        file=${IMAGE_FILES[index]}
        cp --reflink=auto -- "$file" "$SNAPSHOT/"
        IMAGE_FILES[index]=$SNAPSHOT/${file##*/}
    done
    verify_checksums "$SNAPSHOT_MANIFEST"
}

existing_image() {
    local image
    image=$(realpath -- "$1")
    [ -f "$image" ] || fatal "$image does not exist"
    echo "$image"
}

# create_snapshot <image>: sets SNAPSHOT to a new private directory, beside the image unless
# MYOSC_INSTALL_TMPDIR names another place.
create_snapshot() {
    local parent
    parent=$(realpath -e -- "${MYOSC_INSTALL_TMPDIR:-$(dirname -- "$1")}") || fatal 'Cannot resolve snapshot directory'
    is_trusted_directory "$parent" || fatal "Unsafe snapshot path: $parent; set MYOSC_INSTALL_TMPDIR to a trusted directory"
    SNAPSHOT=$(mktemp -d -p "$parent" .install.XXXXXX) \
        || fatal "Cannot create a copy in $parent; set MYOSC_INSTALL_TMPDIR to a writable directory"
    [ "$(stat -c '%u:%a' -- "$SNAPSHOT")" = "$EUID:700" ] || fatal 'Cannot guarantee a private snapshot directory'
}

# A private leaf alone does not prevent another user renaming it or an ancestor
# during confirmation. Check from the root down; sticky directories protect owned entries.
is_trusted_directory() {
    local path=$1 parent=${1%/*} owner mode
    if [ "$path" != / ]; then
        is_trusted_directory "${parent:-/}" || return 1
    fi
    { [ -d "$path" ] && [ ! -L "$path" ]; } || return 1
    read -r owner mode < <(stat -c '%u %a' -- "$path") || return 1
    (( owner == 0 || owner == EUID )) || return 1
    (( (8#$mode & 0022) == 0 || (8#$mode & 01000) != 0 ))
}

# verify_manifest_signature <SHA256SUMS>: the manifest must be signed by the key in config/trust, which is
# also the key the installed images use to verify their updates.
verify_manifest_signature() {
    local manifest=$1
    [ -s "$MANIFEST_KEYRING" ] || fatal "$MANIFEST_KEYRING is missing, so no manifest can be trusted; pass --unverified to install anyway"
    gpgv --keyring "$MANIFEST_KEYRING" "$manifest.gpg" "$manifest" 2> /dev/null \
        || fatal "The signature of $manifest is not valid for the manifest key"
}

# select_image_files <image> <SHA256SUMS or empty>: fills IMAGE_FILES with the files that make up the image.
# With a manifest the parts are the ones it lists; a part that was not downloaded is then noticed.
select_image_files() {
    local image=$1 manifest=$2 directory=${1%/*} prefix names name
    IMAGE_FILES=()
    case $image in
        *.raw.zst.part00)
            prefix=${image##*/}
            prefix=${prefix%00}
            if [ -n "$manifest" ]; then
                names=$(manifest_parts "$manifest" "$prefix" | sort)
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

# manifest_parts <SHA256SUMS> <name-without-index>: the parts the manifest lists for a split image.
manifest_parts() {
    local manifest=$1 prefix=$2 line
    while IFS= read -r line; do
        [[ $line =~ ^[0-9a-f]{64}\ [\ *](.+)$ ]] || continue
        [[ ${BASH_REMATCH[1]} != "$prefix"[0-9][0-9] ]] || echo "${BASH_REMATCH[1]}"
    done < "$manifest"
}

# require_contiguous_parts <name-without-index> <part>...: part00, part01, ... without a gap.
require_contiguous_parts() {
    local prefix=$1 index=0 part expected
    shift
    [ "$#" -gt 0 ] || fatal "No parts of $prefix"
    for part in "$@"; do
        expected=$prefix$(printf '%02d' "$index")
        [ "${part##*/}" = "$expected" ] || fatal "$expected is missing: the image is incomplete"
        index=$((index + 1))
    done
}

# verify_checksums <SHA256SUMS>: every file of the image has the checksum the manifest lists for it.
verify_checksums() {
    local manifest=$1 file expected actual
    for file in "${IMAGE_FILES[@]}"; do
        expected=$(manifest_digest "$manifest" "${file##*/}")
        actual=$(sha256sum -- "$file") || fatal "Cannot read $file"
        [ "${actual%% *}" = "$expected" ] || fatal "Checksum mismatch: $file"
    done
}

# manifest_digest <SHA256SUMS> <name>: the checksum of the one line that lists exactly this file.
manifest_digest() {
    local manifest=$1 name=$2 line digest=
    while IFS= read -r line; do
        [[ $line =~ ^([0-9a-f]{64})\ [\ *](.+)$ ]] || fatal "$manifest: not a checksum line: $line"
        [ "${BASH_REMATCH[2]}" = "$name" ] || continue
        [ -z "$digest" ] || fatal "$name is listed more than once in $manifest"
        digest=${BASH_REMATCH[1]}
    done < "$manifest"
    [ -n "$digest" ] || fatal "$name is not listed in $manifest"
    echo "$digest"
}

# --- 2. checking the image and the device ----------------------------------------------------------------

# image_stream: the raw disk image on stdout.
image_stream() {
    case ${IMAGE_FILES[0]} in
        *.raw) cat -- "${IMAGE_FILES[0]}" ;;
        *) cat -- "${IMAGE_FILES[@]}" | zstd --decompress --stdout --quiet ;;
    esac
}

# Inspect and write the same bytes even for local builds. Keep the empty parts of the slots sparse.
create_disk_copy() {
    image_stream | dd of="$SNAPSHOT/disk.raw" bs=4M conv=sparse,excl status=none \
        || fatal "${IMAGE_FILES[0]} is empty or does not decompress, or the private copy failed"
    [ -s "$SNAPSHOT/disk.raw" ] || fatal "${IMAGE_FILES[0]} is empty or does not decompress"
}

# The signed manifest also contains individual partition images. Only a complete x86-64 installation
# disk has these four GPT types and one coherent set of slot A labels. Check before asking to erase.
verify_disk_layout() {
    local disk=$1 bytes=$2 table definition minimum label
    local -a minima=()
    table=$(sfdisk --json "$disk" 2> "$SNAPSHOT/probe.log") || fatal 'Not an installation disk: no readable GPT'
    [ ! -s "$SNAPSHOT/probe.log" ] || fatal 'Not an installation disk: damaged or inconsistent partition table'
    sfdisk --verify "$disk" >/dev/null || fatal 'Not an installation disk: invalid partition table'
    for definition in 00-esp 10-root-a-verity-sig 11-root-a-verity 12-root-a; do
        minimum=$(read_minimum_bytes "$SCRIPT_DIR/config/partitions/$definition.conf")
        minima+=("$minimum")
    done
    label=$(jq -er '.partitiontable.partitions[3].name' <<< "$table") || fatal 'Not an installation disk: missing root label'
    validate_version "${label#root-}" || fatal 'Not an installation disk: invalid root version'
    jq -e --argjson bytes "$bytes" --arg minima "${minima[*]}" '
        ($minima | split(" ") | map(tonumber)) as $limits |
        .partitiontable | . as $gpt | .partitions as $p |
        .label == "gpt" and .unit == "sectors" and .sectorsize == 512 and
        ($p | length) == 4 and
        ([$p[].type | ascii_upcase] == [
            "C12A7328-F81F-11D2-BA4B-00A0C93EC93B",
            "41092B05-9FC8-4523-994F-2DEF0408B176",
            "2C7357ED-EBD2-46D9-AEC1-23D437EC2BF5",
            "4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709"]) and
        ($p[0].name == "esp") and ($p[3].name | startswith("root-")) and
        ($p[1].name == ($p[3].name + "-verity-sig")) and ($p[2].name == ($p[3].name + "-verity")) and
        ([$p[].uuid] | unique | length) == 4 and
        all(range(0;4); . as $i | $p[$i].size * $gpt.sectorsize >= $limits[$i]) and
        all($p[]; .size > 0 and .start >= $gpt.firstlba and .start + .size <= $gpt.lastlba + 1 and
            (.start + .size) * $gpt.sectorsize <= $bytes) and
        all(range(1;4); . as $i | $p[$i].start >= ($p[$i-1].start + $p[$i-1].size))
    ' <<< "$table" >/dev/null || fatal 'Not an installation disk: expected ESP, matching verity signature, verity and root partitions'
}

require_idle_whole_disk() {
    local device=$1
    is_block_device "$device" || fatal "$device is not a block device"
    [ "$(lsblk --nodeps --noheadings --output TYPE "$device")" = disk ] || fatal "$device is not a whole disk"
    require_no_mounted_filesystem "$device"
    require_no_active_swap "$device"
    require_no_holders "$device"
}

require_no_mounted_filesystem() {
    local device=$1 mountpoints
    mountpoints=$(lsblk --noheadings --output MOUNTPOINTS "$device") || fatal "Cannot list the mounts on $device"
    [ -z "${mountpoints//[[:space:]]/}" ] || fatal "$device has mounted filesystems, or the running system is on it"
}

require_no_active_swap() {
    local device=$1 nodes swap node
    nodes=$(lsblk --noheadings --list --paths --output NAME "$device") || fatal "Cannot list the devices on $device"
    swap=$(swapon --noheadings --raw --show=NAME) || fatal "Cannot list the active swap"
    while IFS= read -r node; do
        [ -n "$node" ] || continue
        node=$(realpath -- "$node")
        if grep --quiet --line-regexp --fixed-strings "$node" <<< "$nodes"; then
            fatal "$device holds active swap"
        fi
    done <<< "$swap"
}

require_no_holders() {
    local device=$1 types
    types=$(lsblk --noheadings --raw --output TYPE "$device") || fatal "Cannot list the devices on $device"
    if grep --quiet --extended-regexp '^(crypt|lvm|raid[0-9]*|dm|mpath|verity)$' <<< "$types"; then
        fatal "$device has active device-mapper or RAID holders; close them first"
    fi
}

require_capacity() {
    local device=$1 image_bytes=$2 device_bytes installed_bytes sector_bytes
    sector_bytes=$(sudo blockdev --getss "$device") || fatal 'Cannot read logical sector size'
    [ "$sector_bytes" = 512 ] || fatal 'The disk image requires 512-byte logical sectors'
    device_bytes=$(sudo blockdev --getsize64 "$device") || fatal "Cannot read the size of $device"
    installed_bytes=$(installed_size_bytes)
    [ "$device_bytes" -ge "$image_bytes" ] || fatal "$device holds $device_bytes bytes, the image needs $image_bytes"
    [ "$device_bytes" -ge "$installed_bytes" ] \
        || fatal "$device holds $device_bytes bytes, the installed system needs $installed_bytes: first boot could not create its partitions"
}

# installed_size_bytes: the smallest disk first boot can partition. The image only holds the boot partition
# and one root slot; first boot adds the second slot and the data partition, each at least its SizeMinBytes.
installed_size_bytes() {
    local definition minimum_bytes total_bytes=$PARTITION_TABLE_BYTES
    for definition in "$SCRIPT_DIR"/config/partitions/*.conf; do
        minimum_bytes=$(read_minimum_bytes "$definition")
        total_bytes=$((total_bytes + minimum_bytes))
    done
    echo "$total_bytes"
}

read_minimum_bytes() {
    local minimum
    minimum=$(sed -n 's/^SizeMinBytes=//p' "$1")
    [[ $minimum =~ ^[0-9]+[KMG]?$ ]] || fatal "$1 has no valid SizeMinBytes"
    parse_size_bytes "$minimum"
}

# parse_size_bytes <size>: a size as systemd-repart writes it (bytes, or with a K, M or G suffix).
parse_size_bytes() {
    local size=$1
    case $size in
        *K) echo $((${size%K} * 1024)) ;;
        *M) echo $((${size%M} * 1024 * 1024)) ;;
        *G) echo $((${size%G} * 1024 * 1024 * 1024)) ;;
        *) echo "$size" ;;
    esac
}

# --- 3. confirming -----------------------------------------------------------------------------------------

# read_device_identity <device>: what tells this disk from another one, to notice a device that changed.
read_device_identity() {
    local identity
    identity=$(lsblk --nodeps --noheadings --bytes --output DISK-SEQ,MAJ:MIN,SIZE,MODEL,SERIAL,WWN "$1") || fatal 'Cannot identify target disk'
    [[ $identity =~ ^[[:space:]]*[0-9]+[[:space:]] ]] || fatal 'Cannot determine the target disk sequence number'
    echo "$identity"
}

require_same_device() {
    local device=$1 identity=$2 current
    current=$(read_device_identity "$device")
    [ "$current" = "$identity" ] || fatal "$device changed while waiting for the confirmation"
}

confirm_erase() {
    local device=$1 answer
    echo "Image:  ${IMAGE_FILES[0]##*/}" >&2
    lsblk --output NAME,SIZE,MODEL,SERIAL,TRAN,WWN "$device"
    udevadm info --query=property --name="$device" | grep --extended-regexp '^(ID_SERIAL|ID_PATH)=' || true
    read -r -p "Erase $device and write the image? Type the device name to confirm: " answer
    [ "$answer" = "$device" ] || fatal "not confirmed"
}

# --- 4. writing and verifying ------------------------------------------------------------------------------

# The only step that changes the device.
write_image() {
    local device=$1
    # Open the caller-owned private image without privilege; only the target needs sudo.
    # shellcheck disable=SC2024
    sudo dd of="$device" bs=4M conv=fsync status=progress < "$SNAPSHOT/disk.raw"
    sudo partprobe "$device"
}

verify_written_disk() {
    local device=$1 image_bytes=$2
    sudo sfdisk --verify "$device" > /dev/null || fatal "The partition table of $device is invalid after the write"
    # shellcheck disable=SC2024
    sudo cmp --bytes="$image_bytes" - "$device" < "$SNAPSHOT/disk.raw" || fatal "$device does not match the image after the write"
}

is_block_device() {
    [ -b "$1" ]
}

main() {
    local trust_mode=signed check_only=no device='' requested_image image_bytes identity
    while [[ ${1:-} == --* ]]; do
        case $1 in
            --unverified) trust_mode=unverified ;;
            --check) check_only=yes ;;
            *) fatal "$USAGE" ;;
        esac
        shift
    done
    if [ "$check_only" = no ]; then
        [ "$#" -ge 1 ] || fatal "$USAGE"
        device=$1
        shift
    fi
    [ "$#" -le 1 ] || fatal "$USAGE"
    requested_image=${1:-}
    [ -n "$requested_image" ] || trust_mode=local-build
    trap remove_snapshot EXIT

    # 1. Choose the image. Each trust mode is its own branch; none falls back to another.
    case $trust_mode in
        local-build) select_local_build ;;
        unverified) select_unverified_image "$requested_image" ;;
        signed) select_signed_image "$requested_image" ;;
    esac

    # 2. Check the image and the device. Nothing is written yet.
    [ "$check_only" = yes ] || require_idle_whole_disk "$device"
    [ -n "$SNAPSHOT" ] || create_snapshot "${IMAGE_FILES[0]}"
    create_disk_copy
    image_bytes=$(stat -c %s "$SNAPSHOT/disk.raw")
    verify_disk_layout "$SNAPSHOT/disk.raw" "$image_bytes"
    if [ "$check_only" = yes ]; then
        echo "${IMAGE_FILES[0]##*/} passed every check of an installation image. Nothing was written."
        return
    fi
    require_capacity "$device" "$image_bytes"

    # 3. Ask, then check the device again: the answer can take long, and a disk can be swapped meanwhile.
    identity=$(read_device_identity "$device")
    confirm_erase "$device"
    require_idle_whole_disk "$device"
    require_same_device "$device" "$identity"
    require_capacity "$device" "$image_bytes"

    # 4. Write, then prove the device holds the image and the image is still the verified one.
    write_image "$device"
    verify_written_disk "$device" "$image_bytes"
    [ "$trust_mode" != signed ] || verify_checksums "$SNAPSHOT_MANIFEST"
    echo "Wrote ${IMAGE_FILES[0]##*/} to $device and verified it."
}

# Sourcing the file defines the functions without installing, which is how the tests reach them.
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
