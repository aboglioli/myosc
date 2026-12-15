#!/usr/bin/env bash
# Tests that the installer refuses what it must before touching any device. It never writes to a device.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/images" "$WORK/home" "$WORK/repo/config/trust" "$WORK/repo/scripts"
chmod 700 "$WORK/home"
cp install-to-disk.sh "$WORK/repo/"
cp config/image.conf "$WORK/repo/config/"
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

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
sign_manifest
assert_refused "is not a block device" "$INSTALLER" "$WORK/images/demo.raw" "$WORK/images/demo.raw.zst"

(cd "$WORK/images" && echo "$(printf '0%.0s' {1..64})  demo.raw.zst" > SHA256SUMS)
sign_manifest
assert_refused "Checksum mismatch" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"

head -c 10 /dev/urandom > "$WORK/images/demo.bin"
assert_refused "Unsupported image" "$INSTALLER" --unverified /dev/null "$WORK/images/demo.bin"

assert_refused "is not a block device" bash -c "cd '$WORK/images' && '$INSTALLER' --unverified /dev/null demo.raw.zst"
assert_refused "does not exist" "$INSTALLER" --unverified /dev/null "$WORK/images/missing.raw"
echo "install-to-disk: ok"
