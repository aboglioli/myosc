#!/usr/bin/env bash
# Turns the build artifacts into the files `myosc update` downloads: the root, verity tree and verity
# signature as compressed partition images named with the partition UUID that sysupdate writes into the
# partition table, the signed UKI, the compressed full disk image to install from (split in parts when it
# exceeds the size GitHub accepts for one release file), and the SHA256SUMS manifest of all of them.
#
# Usage: stage-release.sh <artifacts-dir> <release-dir> <version>

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib
IMAGE_CONFIG=$(realpath "$LIB_DIR/../../config/image.conf")

# shellcheck source=lib/build-profile.sh
source "$LIB_DIR/build-profile.sh"
# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/partition-uuid.sh
source "$LIB_DIR/partition-uuid.sh"

readonly PART_SIZE=1900M
readonly PART_LIMIT_BYTES=$((2000 * 1024 * 1024))

compress() {
    zstd --quiet --force "-$(release_zstd_level)" --threads=0 -o "$2" "$1"
}

stage_disk_image() {
    local image=$1 release=$2 compressed
    compressed=$release/$(basename "$image").zst
    compress "$image" "$compressed"
    [ "$(stat -c %s "$compressed")" -le "$PART_LIMIT_BYTES" ] && return
    split --bytes="$PART_SIZE" --suffix-length=2 --numeric-suffixes "$compressed" "$compressed.part"
    rm "$compressed"
}

main() {
    local artifacts=$1 release=$2 version=$3 root_hash root_uuid verity_uuid
    root_hash=$(tr -d '\n' < "$artifacts/root.hash")
    root_uuid=$(root_partition_uuid "$root_hash")
    verity_uuid=$(verity_partition_uuid "$root_hash")

    mkdir -p "$release"
    compress "$artifacts/root.erofs" "$release/$(artifact_name "$version" "_${root_uuid}.root.raw.zst")"
    compress "$artifacts/root.verity" "$release/$(artifact_name "$version" "_${verity_uuid}.verity.raw.zst")"
    compress "$artifacts/root.verity-sig" "$release/$(artifact_name "$version" .verity-sig.raw.zst)"
    cp "$artifacts/$(artifact_name "$version" .efi)" "$release/"
    cp "$artifacts/boot.der" "$release/"
    stage_disk_image "$artifacts/$(artifact_name "$version" .raw)" "$release"

    (cd "$release" && sha256sum -- * | grep -v ' SHA256SUMS$' > SHA256SUMS)
}

main "$@"
