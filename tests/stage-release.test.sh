#!/usr/bin/env bash
# Tests that a release is staged only from artifacts of one build, into an empty directory, and that a disk
# image split in parts is complete.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
VERSION=2026.12.13.01
ARTIFACTS=$WORK/artifacts
NAME=myosc-workstation_${VERSION}_x86-64

# shellcheck source=scripts/lib/partition-uuid.sh
source scripts/lib/partition-uuid.sh

openssl req -newkey rsa:2048 -keyout "$WORK/boot.key" -out "$WORK/boot.crt" -x509 -days 2 -nodes -subj "/CN=test" 2> /dev/null
openssl req -newkey rsa:2048 -keyout "$WORK/other.key" -out "$WORK/other.crt" -x509 -days 2 -nodes -subj "/CN=other" 2> /dev/null

# sign_image <pe> <key> <certificate>: appends a certificate table holding a PKCS#7 signature, as sbsign does.
sign_image() {
    openssl smime -sign -binary -noattr -inkey "$2" -signer "$3" -outform der -in "$1" -out "$WORK/image.p7s"
    python3 -I - "$1" "$WORK/image.p7s" << 'PYTHON'
import struct, sys
image = bytearray(open(sys.argv[1], "rb").read())
signature = open(sys.argv[2], "rb").read()
image += b"\0" * (-len(image) % 8)
pe = struct.unpack_from("<I", image, 0x3C)[0]
struct.pack_into("<II", image, pe + 24 + 112 + 8 * 4, len(image), 8 + len(signature))
image += struct.pack("<IHH", 8 + len(signature), 0x0200, 0x0002) + signature
open(sys.argv[1], "wb").write(image)
PYTHON
}

make_uki() {
    local hash=$1 version=$2 key=$3
    printf 'quiet roothash=%s' "$hash" > "$WORK/cmdline"
    printf 'IMAGE_ID=myosc\nIMAGE_VERSION=%s\nVARIANT_ID=workstation\n' "$version" > "$WORK/osrel"
    cp /bin/true "$WORK/elf"
    objcopy -O pei-x86-64 "$WORK/elf" "$WORK/pe"
    objcopy --add-section ".cmdline=$WORK/cmdline" --add-section ".osrel=$WORK/osrel" "$WORK/pe" "$ARTIFACTS/$NAME.efi"
    sign_image "$ARTIFACTS/$NAME.efi" "$WORK/$key.key" "$WORK/$key.crt"
}

sign_root_hash() {
    local hash=$1 key=$2 fingerprint
    fingerprint=$(openssl x509 -in "$WORK/$key.crt" -noout -fingerprint -sha256 | cut -d= -f2 | tr -d ':' | tr 'A-F' 'a-f')
    printf '%s' "$hash" | openssl smime -sign -nocerts -noattr -binary -inkey "$WORK/$key.key" -signer "$WORK/$key.crt" -outform der > "$WORK/root.p7s"
    printf '{"rootHash":"%s","certificateFingerprint":"%s","signature":"%s"}' "$hash" "$fingerprint" "$(base64 --wrap=0 < "$WORK/root.p7s")" \
        > "$ARTIFACTS/root.verity-sig"
    truncate --size=16384 "$ARTIFACTS/root.verity-sig"
}

make_disk() {
    local hash=$1
    truncate --size=8M "$ARTIFACTS/$NAME.raw"
    printf 'label: gpt\nstart=2048, size=4096, uuid=%s\nstart=8192, size=4096, uuid=%s\n' \
        "$(root_partition_uuid "$hash")" "$(verity_partition_uuid "$hash")" | sfdisk --quiet "$ARTIFACTS/$NAME.raw" > /dev/null 2>&1
    dd if="$ARTIFACTS/root.erofs" of="$ARTIFACTS/$NAME.raw" bs=512 seek=2048 conv=notrunc status=none
    dd if="$ARTIFACTS/root.verity" of="$ARTIFACTS/$NAME.raw" bs=512 seek=8192 conv=notrunc status=none
}

make_artifacts() {
    rm -rf "$ARTIFACTS"
    mkdir -p "$ARTIFACTS"
    head -c 300000 /dev/urandom > "$ARTIFACTS/root.erofs"
    truncate --size=303104 "$ARTIFACTS/root.erofs"
    veritysetup format "$ARTIFACTS/root.erofs" "$ARTIFACTS/root.verity" | awk '/^Root hash:/ { print $3 }' > "$ARTIFACTS/root.hash"
    ROOT_HASH=$(cat "$ARTIFACTS/root.hash")
    openssl x509 -in "$WORK/boot.crt" -outform der -out "$ARTIFACTS/boot.der"
    echo "{}" > "$ARTIFACTS/build-manifest.json"
    make_uki "$ROOT_HASH" "$VERSION" boot
    sign_root_hash "$ROOT_HASH" boot
    make_disk "$ROOT_HASH"
}

assert_refused() {
    local expected=$1 output
    shift
    if output=$("$@" 2>&1); then
        echo "FAIL: expected a refusal containing '$expected'" >&2
        exit 1
    fi
    [[ $output == *"$expected"* ]] || { echo "FAIL: expected '$expected', got: $output" >&2; exit 1; }
}

stage() {
    scripts/stage-release.sh "$ARTIFACTS" "$1" "$VERSION"
}

make_artifacts
(cd "$WORK" && "$OLDPWD/scripts/stage-release.sh" artifacts release "$VERSION")
(cd "$WORK/release" && sha256sum --check --quiet SHA256SUMS)
[ "$(find "$WORK/release" -name "*_$(root_partition_uuid "$ROOT_HASH").root.raw.zst" | wc -l)" -eq 1 ] || { echo "FAIL: no root image" >&2; exit 1; }
[ "$(wc -l < "$WORK/release/SHA256SUMS")" -eq 7 ] || { echo "FAIL: the manifest does not list the seven release files" >&2; exit 1; }
assert_refused "is not empty" stage "$WORK/release"

OTHER_HASH=$(printf '0%.0s' {1..64})
make_uki "$OTHER_HASH" "$VERSION" boot
assert_refused "does not pin root hash" stage "$WORK/other-hash"
printf 'quiet roothash=%s roothash=%s' "$ROOT_HASH" "$OTHER_HASH" > "$WORK/cmdline"
objcopy --add-section ".cmdline=$WORK/cmdline" --add-section ".osrel=$WORK/osrel" "$WORK/pe" "$ARTIFACTS/$NAME.efi"
assert_refused "does not pin root hash" stage "$WORK/two-hashes"
make_uki "$ROOT_HASH" 2026.12.12.01 boot
assert_refused "IMAGE_VERSION=$VERSION" stage "$WORK/other-version"
make_uki "$ROOT_HASH" "$VERSION" other
assert_refused "is not signed with boot.der" stage "$WORK/other-signer"
objcopy --add-section ".cmdline=$WORK/cmdline" --add-section ".osrel=$WORK/osrel" "$WORK/pe" "$ARTIFACTS/$NAME.efi"
printf 'quiet roothash=%s' "$ROOT_HASH" > "$WORK/cmdline"
objcopy --add-section ".cmdline=$WORK/cmdline" --add-section ".osrel=$WORK/osrel" "$WORK/pe" "$ARTIFACTS/$NAME.efi"
assert_refused "is not signed" stage "$WORK/unsigned"

make_artifacts
sign_root_hash "$ROOT_HASH" other
assert_refused "names another certificate" stage "$WORK/other-root-signer"
sign_root_hash "$OTHER_HASH" boot
assert_refused "does not sign root hash" stage "$WORK/other-signed-hash"

make_artifacts
head -c 303104 /dev/urandom > "$ARTIFACTS/root.erofs"
assert_refused "do not match root hash" stage "$WORK/stale-root"

make_artifacts
make_disk "$OTHER_HASH"
assert_refused "it is the disk of another build" stage "$WORK/other-disk"
make_disk "$ROOT_HASH"
printf x | dd of="$ARTIFACTS/$NAME.raw" bs=512 seek=2050 conv=notrunc status=none
assert_refused "does not hold root.erofs" stage "$WORK/stale-disk"

make_artifacts
rm "$ARTIFACTS/root.verity"
assert_refused "Missing artifact" stage "$WORK/missing"
make_artifacts
assert_refused "Invalid version" scripts/stage-release.sh "$ARTIFACTS" "$WORK/bad-version" dev

head -c 600000 /dev/urandom | dd of="$ARTIFACTS/$NAME.raw" bs=512 seek=12288 conv=notrunc status=none
ASSET_LIMIT_BYTES=400000 PART_BYTES=250000 stage "$WORK/parts"
[ "$(find "$WORK/parts" -name "$NAME.raw.zst.part0[0-9]" | wc -l)" -ge 3 ] || { echo "FAIL: the disk image was not split" >&2; exit 1; }
[ ! -e "$WORK/parts/$NAME.raw.zst" ] || { echo "FAIL: the unsplit disk image was kept" >&2; exit 1; }
cat "$WORK/parts/$NAME".raw.zst.part* | zstd --decompress --quiet | cmp --silent - "$ARTIFACTS/$NAME.raw" \
    || { echo "FAIL: the parts do not rebuild the disk image" >&2; exit 1; }
echo "stage-release: ok"
