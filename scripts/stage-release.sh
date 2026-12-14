#!/usr/bin/env bash
# Turns the build artifacts into the files `myosc update` downloads: the root, verity tree and verity
# signature as compressed partition images named with the partition UUID that sysupdate writes into the
# partition table, the signed UKI, the compressed full disk image to install from (split in parts when it
# exceeds the size GitHub accepts for one release file), and the SHA256SUMS manifest of all of them.
#
# The release directory must not exist or must be empty, so files of another build can never be mixed in.
# The artifacts are checked against each other first: the UKI must pin the root hash that was sealed, and
# the files are verified again after they are written.
#
# Usage: stage-release.sh <artifacts-dir> <release-dir> <version>

set -euo pipefail

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
LIB_DIR=$SCRIPT_DIR/lib
IMAGE_CONFIG=${IMAGE_CONFIG:-$SCRIPT_DIR/../config/image.conf}

# shellcheck source=lib/build-profile.sh
source "$LIB_DIR/build-profile.sh"
# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/partition-uuid.sh
source "$LIB_DIR/partition-uuid.sh"
# shellcheck source=lib/version.sh
source "$LIB_DIR/version.sh"

readonly PART_SIZE=1900M
readonly PART_LIMIT_BYTES=$((2000 * 1024 * 1024))
readonly ASSET_LIMIT_BYTES=$((2000 * 1024 * 1024))

compress() {
    zstd --quiet --force "-$(release_zstd_level)" --threads=0 -o "$2" "$1"
}

require_empty_directory() {
    local directory=$1
    [ -z "$(ls -A "$directory" 2> /dev/null)" ] || die "$directory is not empty: stage into a new directory" || return 1
}

require_artifacts() {
    local artifacts=$1 version=$2 file
    for file in root.hash root.erofs root.verity root.verity-sig boot.der build-manifest.json "$(artifact_name "$version" .efi)" "$(artifact_name "$version" .raw)"; do
        [ -s "$artifacts/$file" ] || die "Missing artifact: $artifacts/$file" || return 1
    done
}

require_uki_pins_root_hash() {
    local uki=$1 root_hash=$2 command_line
    command_line=$(mktemp)
    objcopy --dump-section ".cmdline=$command_line" "$uki" /dev/null 2> /dev/null || { rm -f "$command_line"; die "Cannot read the command line of $uki" || return 1; }
    grep --quiet --fixed-strings "roothash=$root_hash" "$command_line" \
        || { rm -f "$command_line"; die "$uki does not pin root hash $root_hash: the artifacts come from different builds" || return 1; }
    rm -f "$command_line"
}

stage_disk_image() {
    local image=$1 release=$2 compressed
    compressed=$release/$(basename "$image").zst
    compress "$image" "$compressed"
    [ "$(stat -c %s "$compressed")" -le "$PART_LIMIT_BYTES" ] && return
    split --bytes="$PART_SIZE" --suffix-length=2 --numeric-suffixes "$compressed" "$compressed.part"
    rm "$compressed"
}

verify_release() {
    local release=$1 file
    (cd "$release" && sha256sum --check --quiet SHA256SUMS)
    for file in "$release"/*.zst; do
        [ -e "$file" ] || continue
        zstd --test --quiet "$file"
    done
    while IFS= read -r file; do
        [ "$(stat -c %s "$file")" -le "$ASSET_LIMIT_BYTES" ] || die "$file exceeds the size of a release file" || return 1
    done < <(find "$release" -type f)
}

main() {
    local artifacts=$1 release=$2 version=$3 root_hash root_uuid verity_uuid
    validate_version "$version"
    require_empty_directory "$release"
    require_artifacts "$artifacts" "$version"
    root_hash=$(tr -d '\n' < "$artifacts/root.hash")
    require_uki_pins_root_hash "$artifacts/$(artifact_name "$version" .efi)" "$root_hash"
    root_uuid=$(root_partition_uuid "$root_hash")
    verity_uuid=$(verity_partition_uuid "$root_hash")

    mkdir -p "$release"
    compress "$artifacts/root.erofs" "$release/$(artifact_name "$version" "_${root_uuid}.root.raw.zst")"
    compress "$artifacts/root.verity" "$release/$(artifact_name "$version" "_${verity_uuid}.verity.raw.zst")"
    compress "$artifacts/root.verity-sig" "$release/$(artifact_name "$version" .verity-sig.raw.zst)"
    cp "$artifacts/$(artifact_name "$version" .efi)" "$release/"
    cp "$artifacts/boot.der" "$release/"
    cp "$artifacts/build-manifest.json" "$release/$(artifact_name "$version" .build-manifest.json)"
    stage_disk_image "$artifacts/$(artifact_name "$version" .raw)" "$release"

    (cd "$release" && sha256sum -- * | grep -v ' SHA256SUMS$' > SHA256SUMS)
    verify_release "$release"
}

main "$@"
