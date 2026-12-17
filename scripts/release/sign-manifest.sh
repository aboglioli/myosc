#!/usr/bin/env bash
# Signs the update manifest with the manifest key and checks the signature against the keyring that the
# images carry, so a key that does not belong to the shipped keyring is caught before anything is published.
#
# Usage: sign-manifest.sh <SHA256SUMS>      writes <SHA256SUMS>.gpg next to it
# Environment: MANIFEST_KEY (base64 of the armored private key), KEYRING (default: config/trust/manifest-keyring.pgp)

set -euo pipefail

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
readonly KEYRING=${KEYRING:-$SCRIPT_DIR/../../config/trust/manifest-keyring.pgp}

home=

main() {
    local manifest=${1:?usage: sign-manifest.sh <SHA256SUMS>}
    [ -n "${MANIFEST_KEY:-}" ] || { echo "MANIFEST_KEY is not set" >&2; exit 1; }
    [ -s "$KEYRING" ] || { echo "$KEYRING is missing: create the key with scripts/release/generate-manifest-key.sh and commit the keyring" >&2; exit 1; }
    home=$(mktemp -d)
    trap 'rm -rf "$home"' EXIT
    printf '%s' "$MANIFEST_KEY" | base64 --decode | gpg --homedir "$home" --batch --quiet --import
    rm -f "$manifest.gpg"
    gpg --homedir "$home" --batch --quiet --pinentry-mode loopback --passphrase '' --detach-sign --output "$manifest.gpg" "$manifest"
    gpgv --keyring "$KEYRING" "$manifest.gpg" "$manifest" 2> /dev/null \
        || { rm -f "$manifest.gpg"; echo "The signature does not verify against $KEYRING: the key is not the one the images trust" >&2; exit 1; }
}

main "$@"
