#!/usr/bin/env bash
# Writes the disk image with systemd-repart. The definitions are the ones the running system uses on first
# boot (config/partitions); the disk-image/ extras add this build's content to the partitions it ships:
# the boot files on the ESP and the root image of this build as the one file of the images partition.
# First boot grows the images partition with the disk and creates the data partition.
#
# Usage: build-disk-image.sh <esp-dir> <root-image> <partitions-dir> <output-dir>
# Environment: VERSION

set -euo pipefail
shopt -s inherit_errexit

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/../lib

# shellcheck source=../lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"

readonly VERSION=${VERSION:?set VERSION}
# Only root writes here, so no blocks are held back for it.
readonly EXT4_OPTIONS='-m 0'

render_definitions() {
    local partitions=$1 output=$2 extras name
    mkdir -p "$output"
    for extras in "$partitions"/disk-image/*.conf; do
        name=$(basename "$extras")
        cat "$partitions/$name" "$extras" > "$output/$name"
    done
}

main() {
    local esp=$1 root_image=$2 partitions=$3 output_dir=$4
    local workdir output seed
    output=$output_dir/$(artifact_name "$VERSION" .raw)
    [ -s "$root_image" ] || fatal "Missing root image: $root_image"
    seed=$(uuidgen --sha1 --namespace @dns --name "$IMAGE_NAME-$VERSION-disk")

    workdir=$(mktemp -d)
    mkdir -p "$workdir/root/images"
    cp -R "$esp" "$workdir/root/esp"
    cp --reflink=auto --sparse=always --preserve=mode "$root_image" "$workdir/root/images/"
    render_definitions "$partitions" "$workdir/definitions"

    mkdir -p "$output_dir"
    SYSTEMD_REPART_MKFS_OPTIONS_EXT4=$EXT4_OPTIONS systemd-repart \
        --definitions="$workdir/definitions" --root="$workdir/root" \
        --empty=create --size=auto --offline=yes --seed="$seed" \
        --dry-run=no --json=off "$output"
    rm -rf "$workdir"
}

main "$@"
