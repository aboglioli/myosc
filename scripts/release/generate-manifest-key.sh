#!/usr/bin/env bash
# Creates the key that signs the update manifest (SHA256SUMS). The public half is written to the keyring
# that every image carries; commit it. The private half is written, base64 encoded, to a file to be stored
# as the repository secret MYOSC_MANIFEST_KEY and then deleted from this machine.
#
# An image only trusts manifests signed by the key in its keyring, so create this key before the first
# release and keep using it: replacing it needs an update signed by the old key.
#
# Usage: generate-manifest-key.sh <private-key-output-file>

set -euo pipefail

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
readonly KEYRING=$SCRIPT_DIR/../../config/trust/manifest-keyring.pgp

home=

main() {
    local output=${1:?usage: generate-manifest-key.sh <private-key-output-file>}
    [ ! -e "$KEYRING" ] || { echo "$KEYRING exists: refusing to replace the key every image trusts" >&2; exit 1; }
    [ ! -e "$output" ] || { echo "$output exists" >&2; exit 1; }
    home=$(mktemp -d)
    trap 'rm -rf "$home"' EXIT
    gpg --homedir "$home" --batch --quiet --pinentry-mode loopback --passphrase '' \
        --quick-generate-key "myosc update manifest" ed25519 sign never
    gpg --homedir "$home" --export > "$KEYRING"
    (umask 077 && gpg --homedir "$home" --batch --pinentry-mode loopback --passphrase '' --export-secret-keys --armor | base64 --wrap=0 > "$output")
    gpg --homedir "$home" --batch --with-colons --fingerprint | sed -n 's/^fpr:::::::::\([0-9A-F]*\):$/fingerprint: \1/p' | head -n1
    echo "Commit $KEYRING, store $output as the secret MYOSC_MANIFEST_KEY, then delete $output."
}

main "$@"
