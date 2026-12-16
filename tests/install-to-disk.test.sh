#!/usr/bin/env bash
# Tests that the installer refuses what it must before touching any device. It never writes to a device.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

unset MYOSC_INSTALL_TMPDIR
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/images" "$WORK/home" "$WORK/repo/config/trust" "$WORK/repo/scripts"
chmod 700 "$WORK/home"
cp install-to-disk.sh "$WORK/repo/"
cp config/image.conf "$WORK/repo/config/"
cp --recursive config/partitions "$WORK/repo/config/"
cp --recursive scripts/lib "$WORK/repo/scripts/"
INSTALLER=$WORK/repo/install-to-disk.sh
gpg --homedir "$WORK/home" --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key "test manifest" ed25519 sign never
gpg --homedir "$WORK/home" --export > "$WORK/repo/config/trust/manifest-keyring.pgp"

sign_manifest() {
    rm -f "$WORK/images/SHA256SUMS.gpg"
    gpg --homedir "$WORK/home" --batch --quiet --pinentry-mode loopback --passphrase '' --detach-sign -o "$WORK/images/SHA256SUMS.gpg" "$WORK/images/SHA256SUMS"
}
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

assert_refused "No SHA256SUMS" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
assert_refused "No SHA256SUMS.gpg" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"

sign_manifest
echo tampered >> "$WORK/images/SHA256SUMS"
assert_refused "signature of" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
[ -z "$(find "$WORK/images" -name '.install.*')" ]

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
sign_manifest
assert_refused "is not a block device" "$INSTALLER" "$WORK/images/demo.raw" "$WORK/images/demo.raw.zst"

(cd "$WORK/images" && echo "$(printf '0%.0s' {1..64})  demo.raw.zst" > SHA256SUMS)
sign_manifest
assert_refused "Checksum mismatch" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
[ -z "$(find "$WORK/images" -name '.install.*')" ]

# Even a private directory can be moved if its parent permits renames.
mkdir -p "$WORK/shared/private" "$WORK/trusted copy"
chmod 0777 "$WORK/shared" "$WORK/images"
assert_refused 'Unsafe snapshot path' "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
MYOSC_INSTALL_TMPDIR=$WORK/shared/private assert_refused 'Unsafe snapshot path' "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
MYOSC_INSTALL_TMPDIR="$WORK/trusted copy" assert_refused 'Checksum mismatch' "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
[ -z "$(find "$WORK/trusted copy" -name '.install.*')" ]
chmod 0700 "$WORK/images"

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
sign_manifest
head -c 100000 /dev/urandom > "$WORK/images/demo.raw"
assert_refused "demo.raw is not listed" "$INSTALLER" /dev/null "$WORK/images/demo.raw"
(cd "$WORK/images" && sha256sum demo.raw.zst demo.raw.zst > SHA256SUMS)
sign_manifest
assert_refused "listed more than once" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
(cd "$WORK/images" && { sha256sum demo.raw.zst; echo "not a checksum"; } > SHA256SUMS)
sign_manifest
assert_refused "not a checksum line" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"

head -c 300000 /dev/urandom > "$WORK/images/split.raw"
zstd --quiet "$WORK/images/split.raw" -o "$WORK/images/split.raw.zst"
split --bytes=100000 --suffix-length=2 --numeric-suffixes "$WORK/images/split.raw.zst" "$WORK/images/split.raw.zst.part"
rm "$WORK/images/split.raw.zst"
(cd "$WORK/images" && sha256sum split.raw.zst.part* > SHA256SUMS)
sign_manifest
assert_refused "is not a block device" "$INSTALLER" /dev/null "$WORK/images/split.raw.zst.part00"
mv "$WORK/images/split.raw.zst.part03" "$WORK/held-back"
assert_refused "split.raw.zst.part03 is missing" "$INSTALLER" /dev/null "$WORK/images/split.raw.zst.part00"
mv "$WORK/held-back" "$WORK/images/split.raw.zst.part03"
rm "$WORK/images/split.raw.zst.part01"
assert_refused "split.raw.zst.part01 is missing" "$INSTALLER" --unverified /dev/null "$WORK/images/split.raw.zst.part00"

# A replacement at confirmation must never become the write source. Stub every disk operation.
(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
sign_manifest
cp "$WORK/images/demo.raw.zst" "$WORK/original.zst"
head -n -1 "$INSTALLER" > "$WORK/repo/simulate"
cat >> "$WORK/repo/simulate" <<'SIM'
require_idle_whole_disk() { :; }
require_capacity() { :; }
device_identity() { echo fixture; }
confirm_erase() { echo replaced > "$ORIGINAL"; }
write_image() { image_stream "$1"; }
verify_written_disk() { :; }
main "$@" > "$RESULT"
SIM
# Capture only the bytes written, not the installer's status line.
ORIGINAL=$WORK/images/demo.raw.zst RESULT=$WORK/result bash "$WORK/repo/simulate" fixture "$WORK/images/demo.raw.zst"
zstd -dc "$WORK/original.zst" | cmp --bytes=100000 - "$WORK/result"
[ -z "$(find "$WORK/images" -name '.install.*')" ]
rm "$WORK/repo/config/trust/manifest-keyring.pgp"
assert_refused "no manifest can be trusted" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
assert_refused "usage:" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst" extra

head -c 10 /dev/urandom > "$WORK/images/demo.bin"
assert_refused "Unsupported image" "$INSTALLER" --unverified /dev/null "$WORK/images/demo.bin"

assert_refused "is not a block device" bash -c "cd '$WORK/images' && '$INSTALLER' --unverified /dev/null demo.raw.zst"
assert_refused "does not exist" "$INSTALLER" --unverified /dev/null "$WORK/images/missing.raw"
echo "install-to-disk: ok"
