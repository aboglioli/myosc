#!/usr/bin/env bash
# Tests that overlays are copied in order with their placeholders filled, and that build modes differ.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# shellcheck source=scripts/lib/overlay.sh
source scripts/lib/overlay.sh

assert_equal() {
    [ "$1" = "$2" ] || { echo "FAIL $3: expected '$1', got '$2'" >&2; exit 1; }
}

mkdir -p "$WORK"/{first,second,root}
printf 'name={{IMAGE_NAME}}\nrun={{recipe}}\n' > "$WORK/first/file"
printf 'name=second {{IMAGE_NAME}}\n' > "$WORK/second/file"
export IMAGE_NAME=demo

apply_overlay "$WORK/first" "$WORK/root" IMAGE_NAME
assert_equal "name=demo run={{recipe}}" "$(tr '\n' ' ' < "$WORK/root/file" | sed 's/ $//')" "placeholder filled, runtime expression left alone"
apply_overlay "$WORK/second" "$WORK/root" IMAGE_NAME
assert_equal "name=second demo" "$(cat "$WORK/root/file")" "later overlay wins"

mkdir -p "$WORK/unresolved"
printf 'name={{NOT_FILLED}}\n' > "$WORK/unresolved/file"
if (apply_overlay "$WORK/unresolved" "$WORK/root" IMAGE_NAME) 2> /dev/null; then
    echo "FAIL unresolved placeholder: expected a failure" >&2
    exit 1
fi

# shellcheck source=scripts/lib/build-profile.sh
source scripts/lib/build-profile.sh
assert_equal "-zzstd,level=1" "$(BUILD_MODE=dev erofs_compression)" "dev compression"
assert_equal "-zzstd,level=3" "$(BUILD_MODE=release erofs_compression)" "release compression"
assert_equal "-zzstd,level=12" "$(BUILD_MODE=release EROFS_ZSTD_LEVEL=12 erofs_compression)" "erofs level override"
assert_equal "7" "$(INITRD_ZSTD_LEVEL=7 initrd_zstd_level)" "initrd level override"
assert_equal "3" "$(release_zstd_level)" "release asset level"
assert_equal "" "$(EROFS_ZSTD_LEVEL=30 erofs_compression 2>/dev/null || true)" "level above 22 fails"
assert_equal "" "$(EROFS_ZSTD_LEVEL=fast erofs_compression 2>/dev/null || true)" "non numeric level fails"
assert_equal "" "$(BUILD_MODE=bogus erofs_compression 2>/dev/null || true)" "unknown mode fails"
echo "overlay: ok"
