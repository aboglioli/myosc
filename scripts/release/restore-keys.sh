#!/usr/bin/env bash
# Writes the signing and bootstrap keys from base64 environment variables into keys/, so a release is signed
# with the same keys every time, and checks that they are what the build expects: a valid certificate that
# belongs to its key, a valid TPM policy key and a 32 byte bootstrap key. Hosts trust the boot certificate and
# unlock the disk with the data key; a release signed with other keys would neither boot nor unlock.
#
# The keys are written to a private directory first and only moved into place when every check passed, so a
# failed restore leaves nothing behind that a build could pick up.
#
# Usage: restore-keys.sh <keys-dir>
# Environment: BOOT_KEY, BOOT_CRT, PCR_KEY, DATA_KEY (each base64 of the file)
#              BOOT_FINGERPRINT (optional): the SHA-256 fingerprint the boot certificate must have

set -euo pipefail
shopt -s inherit_errexit

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/../lib

# shellcheck source=../lib/console.sh
source "$LIB_DIR/console.sh"
# shellcheck source=../lib/fingerprint.sh
source "$LIB_DIR/fingerprint.sh"

readonly DATA_KEY_BYTES=32
staging=

restore() {
    local variable=$1 file=$2
    [ -n "${!variable:-}" ] || fatal "$variable is not set"
    printf '%s' "${!variable}" | base64 --decode > "$file" 2> /dev/null || fatal "$variable is not valid base64"
    [ -s "$file" ] || fatal "$variable is empty"
}

validate_keys() {
    local keys=$1 certificate_key private_key fingerprint pcr_fingerprint
    certificate_key=$(openssl x509 -in "$keys/boot.crt" -noout -pubkey 2> /dev/null) || fatal "boot.crt is not a certificate"
    private_key=$(openssl pkey -in "$keys/boot.key" -pubout 2> /dev/null) || fatal "boot.key is not a private key"
    [ -n "$certificate_key" ] || fatal "boot.crt carries no public key"
    [ "$certificate_key" = "$private_key" ] || fatal "boot.crt does not belong to boot.key"
    openssl x509 -in "$keys/boot.crt" -noout -checkend 0 > /dev/null || fatal "boot.crt has expired"
    openssl pkey -in "$keys/pcr.key" -noout 2> /dev/null || fatal "pcr.key is not a private key"
    [ "$(stat -c %s "$keys/data.key")" -eq "$DATA_KEY_BYTES" ] || fatal "data.key must be $DATA_KEY_BYTES bytes"
    fingerprint=$(certificate_sha256 pem "$keys/boot.crt") || fatal "Cannot read the fingerprint of boot.crt"
    if [ -n "${BOOT_FINGERPRINT:-}" ] && ! sha256_matches_pin "$fingerprint" "$BOOT_FINGERPRINT"; then
        fatal "boot.crt is not the expected certificate: its fingerprint is $fingerprint"
    fi
    pcr_fingerprint=$(public_key_sha256 "$keys/pcr.key") || fatal "Cannot read the public key of pcr.key"
    if [ -n "${PCR_FINGERPRINT:-}" ] && ! sha256_matches_pin "$pcr_fingerprint" "$PCR_FINGERPRINT"; then
        fatal 'unexpected TPM policy public key'
    fi
    if [ -n "${MYOSC_REQUIRE_KEYS:-}" ] && { [ -z "${BOOT_FINGERPRINT:-}" ] || [ -z "${PCR_FINGERPRINT:-}" ]; }; then
        fatal 'release builds require both boot and TPM policy fingerprints'
    fi
    echo "boot certificate: $fingerprint"
    echo "TPM policy public key: $pcr_fingerprint"
}

restore_all() {
    restore BOOT_KEY "$staging/boot.key"
    restore BOOT_CRT "$staging/boot.crt"
    restore PCR_KEY "$staging/pcr.key"
    restore DATA_KEY "$staging/data.key"
    validate_keys "$staging"
}

main() {
    local keys=${1:?usage: restore-keys.sh <keys-dir>} file
    umask 077
    mkdir -p "$keys"
    chmod 700 "$keys"
    staging=$(mktemp -d "$keys/.restore.XXXXXX")
    trap 'rm -rf "$staging"' EXIT
    restore_all
    chmod 600 "$staging"/*
    for file in boot.key boot.crt pcr.key data.key; do
        mv --force "$staging/$file" "$keys/$file"
    done
}

main "$@"
