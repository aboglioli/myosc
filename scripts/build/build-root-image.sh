#!/usr/bin/env bash
# Writes the root image with systemd-repart: one file holding the sealed root, its dm-verity hash tree and
# the signature of the root hash behind a partition table of its own (config/partitions/root-image). A host
# keeps one such file per installed root on its images partition and attaches it as a loop device; the two
# verity partitions take their UUIDs from the root hash, so the booted system matches them to the hash on
# the kernel command line exactly as it would match partitions of a disk.
#
# The partitions hold the sealed files byte for byte: the signed UKI pins the root hash of these bytes.
#
# Usage: build-root-image.sh <sealed-root-dir> <definitions-dir> <output-dir>
# Environment: VERSION

set -euo pipefail
shopt -s inherit_errexit

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/../lib

# shellcheck source=../lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=../lib/partition-uuid.sh
source "$LIB_DIR/partition-uuid.sh"

readonly VERSION=${VERSION:?set VERSION}

render_definitions() {
    local definitions=$1 root_uuid=$2 verity_uuid=$3 output=$4 definition
    mkdir -p "$output"
    for definition in "$definitions"/*.conf; do
        sed -e "s/{{ROOT_UUID}}/$root_uuid/" -e "s/{{VERITY_UUID}}/$verity_uuid/" -e "s/{{VERSION}}/$VERSION/" \
            "$definition" > "$output/$(basename "$definition")"
    done
}

main() {
    local sealed_root=$1 definitions=$2 output_dir=$3
    local root_hash root_uuid verity_uuid workdir output
    output=$output_dir/$(artifact_name "$VERSION" .root.raw)
    root_hash=$(cat "$sealed_root/root.hash")
    root_uuid=$(root_partition_uuid "$root_hash")
    verity_uuid=$(verity_partition_uuid "$root_hash")

    workdir=$(mktemp -d)
    mkdir -p "$workdir/root/blocks"
    cp "$sealed_root/root.erofs" "$sealed_root/root.verity" "$sealed_root/root.verity-sig" "$workdir/root/blocks/"
    render_definitions "$definitions" "$root_uuid" "$verity_uuid" "$workdir/definitions"

    mkdir -p "$output_dir"
    rm -f "$output"
    systemd-repart --definitions="$workdir/definitions" --root="$workdir/root" \
        --empty=create --size=auto --offline=yes --seed="$root_uuid" \
        --dry-run=no --json=off "$output"
    chmod 0444 "$output"
    rm -rf "$workdir"
}

main "$@"
