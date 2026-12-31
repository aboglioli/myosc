#!/usr/bin/env bash
# Writes the files worth keeping of a finished build into a directory of the build host, and builds the root
# image and the disk image straight into it. It runs in a container of the `image` stage, after the build and never as a build
# step: a build step is skipped when it is cached and saves what it writes as a layer, which for files this
# size costs more time than building them.
#
# Usage: export-artifacts.sh <output-dir>
# Environment: VERSION

set -euo pipefail
shopt -s inherit_errexit

SCRIPTS_DIR=$(dirname "${BASH_SOURCE[0]}")
readonly SCRIPTS_DIR

# shellcheck source=../lib/image-identity.sh
source "$SCRIPTS_DIR/../lib/image-identity.sh"

readonly VERSION=${VERSION:?set VERSION}
readonly ESP=/esp
readonly SEALED_ROOT=/sealed-root
readonly INITRD=/initrd.cpio.zst
readonly BUILD_RECORDS=/out
readonly PARTITIONS=/config/partitions

main() {
    local output=$1
    [ -d "$output" ] || { echo "$output is not a directory" >&2; exit 1; }
    cp -R --preserve=mode,timestamps "$SEALED_ROOT/." "$BUILD_RECORDS/." "$ESP/EFI/Linux/." "$output/"
    cp --preserve=mode,timestamps "$ESP/keys/boot.der" "$INITRD" "$output/"
    "$SCRIPTS_DIR/build-root-image.sh" "$SEALED_ROOT" "$PARTITIONS/root-image" "$output"
    "$SCRIPTS_DIR/build-disk-image.sh" "$ESP" "$output/$(artifact_name "$VERSION" .root.raw)" "$PARTITIONS" "$output"
}

main "$@"
