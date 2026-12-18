#!/usr/bin/env bash
# Tests that a manifest signed with the shipped key verifies and one signed with another key is refused.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home"

make_key() {
    local home=$WORK/home-$1
    mkdir -p "$home"
    chmod 700 "$home"
    gpg --homedir "$home" --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key "test $1" ed25519 sign never
    gpg --homedir "$home" --export > "$WORK/$1.pgp"
    gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase '' --export-secret-keys --armor | base64 --wrap=0 > "$WORK/$1.key"
}

make_key shipped
make_key other
echo "abc  file" > "$WORK/SHA256SUMS"

KEYRING="$WORK/shipped.pgp" MANIFEST_KEY=$(cat "$WORK/shipped.key") scripts/release/sign-manifest.sh "$WORK/SHA256SUMS"
gpgv --keyring "$WORK/shipped.pgp" "$WORK/SHA256SUMS.gpg" "$WORK/SHA256SUMS" 2> /dev/null || { echo "FAIL: the signature does not verify" >&2; exit 1; }

echo tampered >> "$WORK/SHA256SUMS"
! gpgv --keyring "$WORK/shipped.pgp" "$WORK/SHA256SUMS.gpg" "$WORK/SHA256SUMS" 2> /dev/null || { echo "FAIL: a modified manifest verifies" >&2; exit 1; }

rm "$WORK/SHA256SUMS.gpg"
if KEYRING="$WORK/shipped.pgp" MANIFEST_KEY=$(cat "$WORK/other.key") scripts/release/sign-manifest.sh "$WORK/SHA256SUMS" 2> /dev/null; then
    echo "FAIL: a key that is not in the keyring was accepted" >&2
    exit 1
fi
[ ! -e "$WORK/SHA256SUMS.gpg" ] || { echo "FAIL: a signature from the wrong key was left behind" >&2; exit 1; }
echo "sign-manifest: ok"
