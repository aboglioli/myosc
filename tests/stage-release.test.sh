#!/usr/bin/env bash
# Tests that a release is staged only from artifacts of one build, into an empty directory, that the root
# image and the disk image hold what was verified, and that a disk image split in parts is complete.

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

IMAGES_TYPE=f02bb8ed-29f2-4949-8056-590c1a7dd765

# make_root_image <root-hash>: root, hash tree and signature behind a partition table of their own.
make_root_image() {
    local hash=$1 image=$ARTIFACTS/$NAME.root.raw
    rm -f "$image"
    truncate --size=8M "$image"
    printf 'label: gpt\nstart=2048, size=4096, uuid=%s\nstart=8192, size=4096, uuid=%s\nstart=14336, size=32, name=root-%s-verity-sig\n' \
        "$(root_partition_uuid "$hash")" "$(verity_partition_uuid "$hash")" "$VERSION" | sfdisk --quiet "$image" > /dev/null 2>&1
    dd if="$ARTIFACTS/root.erofs" of="$image" bs=512 seek=2048 conv=notrunc status=none
    dd if="$ARTIFACTS/root.verity" of="$image" bs=512 seek=8192 conv=notrunc status=none
    dd if="$ARTIFACTS/root.verity-sig" of="$image" bs=512 seek=14336 conv=notrunc status=none
    chmod 0444 "$image"
}

# make_disk [<file>...]: an ESP with the UKI and an images partition holding the files, the root image by
# default, as files of root. mkfs records whoever runs it, so the owner is set afterwards.
make_disk() {
    local file name
    [ "$#" -gt 0 ] || set -- "$ARTIFACTS/$NAME.root.raw"
    rm -rf "$WORK/content" "$WORK/images.raw"
    mkdir "$WORK/content"
    cp --preserve=mode "$@" "$WORK/content/"
    mkfs.ext4 -q -F -d "$WORK/content" "$WORK/images.raw" 24M
    for file in "$@"; do
        name=${file##*/}
        debugfs -w -R "set_inode_field /$name uid ${STUB_OWNER:-0}" "$WORK/images.raw" 2> /dev/null
        debugfs -w -R "set_inode_field /$name gid 0" "$WORK/images.raw" 2> /dev/null
    done
    rm -f "$ARTIFACTS/$NAME.raw"
    truncate --size=34M "$ARTIFACTS/$NAME.raw"
    printf 'label: gpt\nstart=2048, size=12288, type=uefi\nstart=16384, size=49152, type=%s\n' "$IMAGES_TYPE" \
        | sfdisk --quiet "$ARTIFACTS/$NAME.raw" > /dev/null 2>&1
    mkfs.fat -C "$WORK/esp" 6144 >/dev/null
    mmd -i "$WORK/esp" ::/EFI ::/EFI/Linux
    mcopy -i "$WORK/esp" "$ARTIFACTS/$NAME.efi" ::/EFI/Linux/
    dd if="$WORK/esp" of="$ARTIFACTS/$NAME.raw" bs=512 seek=2048 conv=notrunc status=none
    rm "$WORK/esp"
    dd if="$WORK/images.raw" of="$ARTIFACTS/$NAME.raw" bs=512 seek=16384 conv=notrunc status=none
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
    make_root_image "$ROOT_HASH"
    make_disk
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
[ -f "$WORK/release/$NAME.root.raw.zst" ] || { echo "FAIL: no root image" >&2; exit 1; }
[ "$(wc -l < "$WORK/release/SHA256SUMS")" -eq 5 ] || { echo "FAIL: the manifest does not list the five release files" >&2; exit 1; }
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
chmod u+w "$ARTIFACTS/$NAME.root.raw"
printf x | dd of="$ARTIFACTS/$NAME.root.raw" bs=512 seek=14336 conv=notrunc status=none
assert_refused 'does not hold root.verity-sig' stage "$WORK/stale-signature"
make_artifacts
mcopy -o -i "$ARTIFACTS/$NAME.raw@@1048576" "$WORK/pe" "::/EFI/Linux/$NAME.efi"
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
make_root_image "$OTHER_HASH"
assert_refused "it belongs to another build" stage "$WORK/other-root-image"
make_root_image "$ROOT_HASH"
chmod u+w "$ARTIFACTS/$NAME.root.raw"
printf x | dd of="$ARTIFACTS/$NAME.root.raw" bs=512 seek=2050 conv=notrunc status=none
assert_refused "does not hold root.erofs" stage "$WORK/stale-root-image"

# The disk must hold the verified root image itself: the same bytes, as the only image, as root's file.
make_artifacts
mkdir "$WORK/altered"
cp "$ARTIFACTS/$NAME.root.raw" "$WORK/altered/"
chmod u+w "$WORK/altered/$NAME.root.raw"
printf x | dd of="$WORK/altered/$NAME.root.raw" bs=512 seek=5000 conv=notrunc status=none
chmod 0444 "$WORK/altered/$NAME.root.raw"
make_disk "$WORK/altered/$NAME.root.raw"
assert_refused "does not hold $NAME.root.raw" stage "$WORK/stale-disk"
cp "$ARTIFACTS/$NAME.root.raw" "$WORK/altered/myosc-workstation_2026.12.12.01_x86-64.root.raw"
make_disk "$ARTIFACTS/$NAME.root.raw" "$WORK/altered/myosc-workstation_2026.12.12.01_x86-64.root.raw"
assert_refused "does not hold exactly one root image" stage "$WORK/two-images"
STUB_OWNER=1000 make_disk
assert_refused "is not a read-only file of root" stage "$WORK/other-owner"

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
if [ "$(wc -l < "$WORK/existing-empty/SHA256SUMS")" -ne 5 ] || [ "$(find "$WORK/existing-empty" -type f | wc -l)" -ne 6 ]; then
    echo "FAIL: an existing empty directory does not hold the five release files and their manifest" >&2
    exit 1
fi
staged_is() {
    zstd --decompress --stdout --quiet "$1" | cmp --silent - "$2" || { echo "FAIL: ${1##*/} is not $2" >&2; exit 1; }
}
staged_is "$WORK/existing-empty/$NAME.root.raw.zst" "$ARTIFACTS/$NAME.root.raw"
staged_is "$WORK/existing-empty/$NAME.raw.zst" "$ARTIFACTS/$NAME.raw"
cmp --silent "$WORK/existing-empty/$NAME.efi" "$ARTIFACTS/$NAME.efi" || { echo "FAIL: the staged UKI is not the artifact" >&2; exit 1; }

head -c 600000 /dev/urandom | dd of="$ARTIFACTS/$NAME.raw" bs=512 seek=14336 conv=notrunc status=none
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
