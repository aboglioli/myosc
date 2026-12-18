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

GITHUB_SHA=$(printf '1%.0s' {1..64})
export GITHUB_SHA

unsigned_uki() {
    as -o "$WORK/stub.o" <<ASM
.text
.globl start
start: ret
.section .uname,"a"
.ascii "test-kernel"
.section .cmdline,"a"
.incbin "$WORK/cmdline"
.section .osrel,"a"
.incbin "$WORK/osrel"
ASM
    ld -mi386pep -s --subsystem 10 -e start -o "$WORK/pe" "$WORK/stub.o"
}

make_uki() {
    local hash=$1 version=$2 key=$3
    printf 'quiet roothash=%s' "$hash" > "$WORK/cmdline"
    printf 'IMAGE_ID=myosc\nIMAGE_VERSION=%s\nVARIANT_ID=workstation\n' "$version" > "$WORK/osrel"
    unsigned_uki
    sbsign --key "$WORK/$key.key" --cert "$WORK/$key.crt" --output "$ARTIFACTS/$NAME.efi" "$WORK/pe" 2>/dev/null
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
    truncate --size=16M "$ARTIFACTS/$NAME.raw"
    printf 'label: gpt\nstart=2048, size=4096, uuid=%s\nstart=8192, size=4096, uuid=%s\nstart=14336, size=32, name=root-%s-verity-sig\nstart=16384, size=12288, type=uefi\n'  \
        "$(root_partition_uuid "$hash")" "$(verity_partition_uuid "$hash")" "$VERSION" | sfdisk --quiet "$ARTIFACTS/$NAME.raw" > /dev/null 2>&1
    dd if="$ARTIFACTS/root.verity-sig" of="$ARTIFACTS/$NAME.raw" bs=512 seek=14336 conv=notrunc status=none
    mkfs.fat -C "$WORK/esp" 6144 >/dev/null
    mmd -i "$WORK/esp" ::/EFI ::/EFI/Linux
    mcopy -i "$WORK/esp" "$ARTIFACTS/$NAME.efi" ::/EFI/Linux/
    dd if="$WORK/esp" of="$ARTIFACTS/$NAME.raw" bs=512 seek=16384 conv=notrunc status=none
    rm "$WORK/esp"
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
    jq -n --arg cert "$(sha256sum < "$ARTIFACTS/boot.der" | cut -d' ' -f1)" --arg hash "$ROOT_HASH" --arg version "$VERSION" \
        '{image:"myosc", architecture:"x86-64", variant:"workstation", kernel:"test-kernel", version:$version,
          root_hash:$hash, git_revision:env.GITHUB_SHA, boot_certificate_sha256:$cert}' > "$ARTIFACTS/build-manifest.json"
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
    scripts/release/stage-release.sh "$ARTIFACTS" "$1" "$VERSION"
}

make_artifacts
(cd "$WORK" && "$OLDPWD/scripts/release/stage-release.sh" artifacts release "$VERSION")
(cd "$WORK/release" && sha256sum --check --quiet SHA256SUMS)
[ "$(find "$WORK/release" -name "*_$(root_partition_uuid "$ROOT_HASH").root.raw.zst" | wc -l)" -eq 1 ] || { echo "FAIL: no root image" >&2; exit 1; }
[ "$(wc -l < "$WORK/release/SHA256SUMS")" -eq 7 ] || { echo "FAIL: the manifest does not list the seven release files" >&2; exit 1; }
assert_refused "is not empty" stage "$WORK/release"

OTHER_HASH=$(printf '0%.0s' {1..64})
make_uki "$OTHER_HASH" "$VERSION" boot
assert_refused "does not pin root hash" stage "$WORK/other-hash"
printf 'quiet roothash=%s roothash=%s' "$ROOT_HASH" "$OTHER_HASH" > "$WORK/cmdline"
unsigned_uki
cp "$WORK/pe" "$ARTIFACTS/$NAME.efi"
assert_refused "does not pin root hash" stage "$WORK/two-hashes"
make_uki "$ROOT_HASH" 2026.12.12.01 boot
assert_refused "IMAGE_VERSION=$VERSION" stage "$WORK/other-version"
make_uki "$ROOT_HASH" "$VERSION" other
assert_refused "is not signed with boot.der" stage "$WORK/other-signer"
cp "$WORK/pe" "$ARTIFACTS/$NAME.efi"
assert_refused "is not signed" stage "$WORK/unsigned"

make_artifacts
LC_ALL=C sed -i 's/test-kernel/next-kernel/g' "$ARTIFACTS/$NAME.efi"
assert_refused 'has been modified' stage "$WORK/tampered"
make_artifacts
printf x | dd of="$ARTIFACTS/$NAME.raw" bs=512 seek=14336 conv=notrunc status=none
assert_refused 'does not hold root.verity-sig' stage "$WORK/stale-signature"
make_artifacts
mcopy -o -i "$ARTIFACTS/$NAME.raw@@8388608" "$WORK/pe" "::/EFI/Linux/$NAME.efi"
assert_refused 'ESP does not contain' stage "$WORK/stale-esp"
echo '{}' > "$ARTIFACTS/build-manifest.json"
assert_refused 'does not match the build' stage "$WORK/stale-manifest"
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
assert_refused "Invalid version" scripts/release/stage-release.sh "$ARTIFACTS" "$WORK/bad-version" dev

# A release directory is filled only when everything passed: a refusal leaves nothing a later step could upload.
assert_refused "Invalid zstd level" env RELEASE_ZSTD_LEVEL=99 scripts/release/stage-release.sh "$ARTIFACTS" "$WORK/bad-level" "$VERSION"
assert_refused "exceeds the size of a release file" env ASSET_LIMIT_BYTES=100000 PART_BYTES=100000 scripts/release/stage-release.sh "$ARTIFACTS" "$WORK/too-large" "$VERSION"
mkdir "$WORK/empty"
assert_refused "Missing artifact" scripts/release/stage-release.sh "$WORK/empty" "$WORK/no-artifacts" "$VERSION"
leftovers=$(find "$WORK" -maxdepth 1 \( -name '.staging.*' -o -name bad-level -o -name too-large -o -name no-artifacts -o -name missing -o -name tampered \))
[ -z "$leftovers" ] || { echo "FAIL: a refused release left files behind: $leftovers" >&2; exit 1; }
mkdir "$WORK/existing-empty"
stage "$WORK/existing-empty"
if [ "$(wc -l < "$WORK/existing-empty/SHA256SUMS")" -ne 7 ] || [ "$(find "$WORK/existing-empty" -type f | wc -l)" -ne 8 ]; then
    echo "FAIL: an existing empty directory does not hold the seven release files and their manifest" >&2
    exit 1
fi
staged_is() {
    zstd --decompress --stdout --quiet "$1" | cmp --silent - "$2" || { echo "FAIL: ${1##*/} is not $2" >&2; exit 1; }
}
staged_is "$WORK/existing-empty/${NAME}_$(root_partition_uuid "$ROOT_HASH").root.raw.zst" "$ARTIFACTS/root.erofs"
staged_is "$WORK/existing-empty/${NAME}_$(verity_partition_uuid "$ROOT_HASH").verity.raw.zst" "$ARTIFACTS/root.verity"
staged_is "$WORK/existing-empty/$NAME.verity-sig.raw.zst" "$ARTIFACTS/root.verity-sig"
staged_is "$WORK/existing-empty/$NAME.raw.zst" "$ARTIFACTS/$NAME.raw"
cmp --silent "$WORK/existing-empty/$NAME.efi" "$ARTIFACTS/$NAME.efi" || { echo "FAIL: the staged UKI is not the artifact" >&2; exit 1; }

head -c 600000 /dev/urandom | dd of="$ARTIFACTS/$NAME.raw" bs=512 seek=12288 conv=notrunc status=none
ASSET_LIMIT_BYTES=400000 PART_BYTES=250000 stage "$WORK/parts"
[ "$(find "$WORK/parts" -name "$NAME.raw.zst.part0[0-9]" | wc -l)" -ge 3 ] || { echo "FAIL: the disk image was not split" >&2; exit 1; }
[ ! -e "$WORK/parts/$NAME.raw.zst" ] || { echo "FAIL: the unsplit disk image was kept" >&2; exit 1; }
cat "$WORK/parts/$NAME".raw.zst.part* | zstd --decompress --quiet | cmp --silent - "$ARTIFACTS/$NAME.raw" \
    || { echo "FAIL: the parts do not rebuild the disk image" >&2; exit 1; }
# Publication renames one verified directory; it never merges files into a destination
# that became nonempty while the potentially slow compression was running.
(
    source scripts/release/stage-release.sh
    mkdir -p "$WORK/publication/staging" "$WORK/publication/release"
    echo verified > "$WORK/publication/staging/asset"
    echo unrelated > "$WORK/publication/release/extra"
    if publish_staged_files "$WORK/publication/staging" "$WORK/publication/release" 2> /dev/null; then
        echo 'FAIL: a nonempty release directory was replaced' >&2
        exit 1
    fi
    [ -f "$WORK/publication/staging/asset" ]
    [ ! -e "$WORK/publication/release/asset" ]
    [ "$(cat "$WORK/publication/release/extra")" = unrelated ]
)

echo "stage-release: ok"
