#!/usr/bin/env bash
# Tests that the installer refuses what it must before touching any device. It never writes to a device.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
REPOSITORY=$PWD

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/images"
head -c 100000 /dev/urandom > "$WORK/images/demo.raw"
zstd --quiet "$WORK/images/demo.raw" -o "$WORK/images/demo.raw.zst"

assert_refused() {
    local expected=$1 output
    shift
    if output=$("$@" 2>&1); then
        echo "FAIL: expected a refusal containing '$expected'" >&2
        exit 1
    fi
    [[ $output == *"$expected"* ]] || { echo "FAIL: expected '$expected', got: $output" >&2; exit 1; }
}

assert_refused "No SHA256SUMS" "$REPOSITORY/install-to-disk.sh" /dev/null "$WORK/images/demo.raw.zst"

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
assert_refused "is not a block device" "$REPOSITORY/install-to-disk.sh" "$WORK/images/demo.raw" "$WORK/images/demo.raw.zst"

(cd "$WORK/images" && echo "$(printf '0%.0s' {1..64})  demo.raw.zst" > SHA256SUMS)
assert_refused "Checksum mismatch" "$REPOSITORY/install-to-disk.sh" /dev/null "$WORK/images/demo.raw.zst"

head -c 10 /dev/urandom > "$WORK/images/demo.bin"
assert_refused "Unsupported image" "$REPOSITORY/install-to-disk.sh" --unverified /dev/null "$WORK/images/demo.bin"

assert_refused "is not a block device" bash -c "cd '$WORK/images' && '$REPOSITORY/install-to-disk.sh' --unverified /dev/null demo.raw.zst"
assert_refused "does not exist" "$REPOSITORY/install-to-disk.sh" --unverified /dev/null "$WORK/images/missing.raw"
echo "install-to-disk: ok"
