#!/usr/bin/env bash
# Tests that a release is staged from consistent artifacts only, into an empty directory.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ROOT_HASH=6710b5a92e95d8717bb3d0d8b82bbdb617559b23b5357e9c5c69f168344ab9a9
VERSION=2026.12.13.01
ARTIFACTS=$WORK/artifacts

make_artifacts() {
    local hash=$1
    rm -rf "$ARTIFACTS"
    mkdir -p "$ARTIFACTS"
    echo "$ROOT_HASH" > "$ARTIFACTS/root.hash"
    head -c 300000 /dev/urandom > "$ARTIFACTS/root.erofs"
    head -c 100000 /dev/urandom > "$ARTIFACTS/root.verity"
    head -c 4096 /dev/urandom > "$ARTIFACTS/root.verity-sig"
    head -c 300000 /dev/urandom > "$ARTIFACTS/myosc-laptop-nvidia_${VERSION}_x86-64.raw"
    echo der > "$ARTIFACTS/boot.der"
    echo "{}" > "$ARTIFACTS/build-manifest.json"
    printf 'quiet roothash=%s' "$hash" > "$WORK/cmdline"
    cp /bin/true "$WORK/elf"
    objcopy -O pei-x86-64 "$WORK/elf" "$WORK/pe"
    objcopy --add-section ".cmdline=$WORK/cmdline" "$WORK/pe" "$ARTIFACTS/myosc-laptop-nvidia_${VERSION}_x86-64.efi"
    head -c 6000 /dev/urandom >> "$ARTIFACTS/myosc-laptop-nvidia_${VERSION}_x86-64.efi"
}

assert_fails() {
    if "$@" > /dev/null 2>&1; then
        echo "FAIL: expected a failure: $*" >&2
        exit 1
    fi
}

make_artifacts "$ROOT_HASH"
scripts/stage-release.sh "$ARTIFACTS" "$WORK/release" "$VERSION" > /dev/null
[ -s "$WORK/release/SHA256SUMS" ] || { echo "FAIL: no SHA256SUMS" >&2; exit 1; }
[ "$(find "$WORK/release" -name '*.root.raw.zst' | wc -l)" -eq 1 ] || { echo "FAIL: no root image" >&2; exit 1; }

assert_fails scripts/stage-release.sh "$ARTIFACTS" "$WORK/release" "$VERSION"
make_artifacts 0000000000000000000000000000000000000000000000000000000000000000
assert_fails scripts/stage-release.sh "$ARTIFACTS" "$WORK/other" "$VERSION"
make_artifacts "$ROOT_HASH"
rm "$ARTIFACTS/root.verity"
assert_fails scripts/stage-release.sh "$ARTIFACTS" "$WORK/missing" "$VERSION"
make_artifacts "$ROOT_HASH"
assert_fails scripts/stage-release.sh "$ARTIFACTS" "$WORK/bad-version" dev
echo "stage-release: ok"
