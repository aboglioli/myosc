#!/usr/bin/env bash
# Signs a dm-verity root hash in the format of a Discoverable Partitions "verity signature" partition:
# a JSON document with the hash, the fingerprint of the signing certificate and a PKCS#7 signature.
# The kernel verifies the signature against the keys the firmware trusts before it activates the root.
#
# The raw PKCS#7 signature is written next to it as <name>.p7s, for the initrd.
#
# Usage: sign-root-hash.sh <root-hash-file> <output>.verity-sig
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt)

set -euo pipefail
shopt -s inherit_errexit

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/../lib

# shellcheck source=../lib/signing-keys.sh
source "$LIB_DIR/signing-keys.sh"
# shellcheck source=../lib/fingerprint.sh
source "$LIB_DIR/fingerprint.sh"
readonly PARTITION_BYTES=16384

main() {
    local root_hash_file=$1 output=$2 root_hash signature fingerprint
    local der=${output%.verity-sig}.p7s
    require_signing_files "$BOOT_KEY" "$BOOT_CERT"
    fingerprint=$(certificate_sha256 pem "$BOOT_CERT") || fatal "Cannot read the fingerprint of $BOOT_CERT"
    root_hash=$(tr -d '\n' < "$root_hash_file")
    printf '%s' "$root_hash" \
        | openssl smime -sign -nocerts -noattr -binary -inkey "$BOOT_KEY" -signer "$BOOT_CERT" -outform der \
        > "$der"
    signature=$(base64 --wrap=0 < "$der")
    printf '{"rootHash":"%s","certificateFingerprint":"%s","signature":"%s"}' \
        "$root_hash" "$fingerprint" "$signature" > "$output"
    truncate --size="$PARTITION_BYTES" "$output"
}

main "$@"
