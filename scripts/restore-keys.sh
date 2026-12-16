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

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/console.sh
source "$LIB_DIR/console.sh"

readonly DATA_KEY_BYTES=32
staging=

restore() {
    local variable=$1 file=$2
    [ -n "${!variable:-}" ] || die "$variable is not set" || return 1
    printf '%s' "${!variable}" | base64 --decode > "$file" 2> /dev/null || die "$variable is not valid base64" || return 1
    [ -s "$file" ] || die "$variable is empty" || return 1
}

normalized_fingerprint() {
    tr -d ':[:space:]' <<< "${1#*=}" | tr 'A-F' 'a-f'
}

validate_keys() {
    local keys=$1 certificate_key private_key fingerprint pcr_fingerprint
    certificate_key=$(openssl x509 -in "$keys/boot.crt" -noout -pubkey 2> /dev/null) || die "boot.crt is not a certificate" || return 1
    private_key=$(openssl pkey -in "$keys/boot.key" -pubout 2> /dev/null) || die "boot.key is not a private key" || return 1
    [ -n "$certificate_key" ] || die "boot.crt carries no public key" || return 1
    [ "$certificate_key" = "$private_key" ] || die "boot.crt does not belong to boot.key" || return 1
    openssl x509 -in "$keys/boot.crt" -noout -checkend 0 > /dev/null || die "boot.crt has expired" || return 1
    openssl pkey -in "$keys/pcr.key" -noout 2> /dev/null || die "pcr.key is not a private key" || return 1
    [ "$(stat -c %s "$keys/data.key")" -eq "$DATA_KEY_BYTES" ] || die "data.key must be $DATA_KEY_BYTES bytes" || return 1
    fingerprint=$(openssl x509 -in "$keys/boot.crt" -noout -fingerprint -sha256) || die "Cannot read the fingerprint of boot.crt" || return 1
    fingerprint=$(normalized_fingerprint "$fingerprint")
    if [ -n "${BOOT_FINGERPRINT:-}" ] && [ "$fingerprint" != "$(normalized_fingerprint "$BOOT_FINGERPRINT")" ]; then
        die "boot.crt is not the expected certificate: its fingerprint is $fingerprint" || return 1
    fi
    pcr_fingerprint=$(openssl pkey -in "$keys/pcr.key" -pubout -outform DER | sha256sum | cut -d' ' -f1) || return 1
    if [ -n "${PCR_FINGERPRINT:-}" ] && [ "$pcr_fingerprint" != "$(normalized_fingerprint "$PCR_FINGERPRINT")" ]; then
        die 'unexpected TPM policy public key' || return 1
    fi
    if [ -n "${MYOSC_REQUIRE_KEYS:-}" ] && { [ -z "${BOOT_FINGERPRINT:-}" ] || [ -z "${PCR_FINGERPRINT:-}" ]; }; then
        die 'release builds require both boot and TPM policy fingerprints' || return 1
    fi
    echo "boot certificate: $fingerprint"
    echo "TPM policy public key: $pcr_fingerprint"
}

restore_all() {
    restore BOOT_KEY "$staging/boot.key" || return 1
    restore BOOT_CRT "$staging/boot.crt" || return 1
    restore PCR_KEY "$staging/pcr.key" || return 1
    restore DATA_KEY "$staging/data.key" || return 1
    validate_keys "$staging"
}

main() {
    local keys=${1:?usage: restore-keys.sh <keys-dir>} file
    umask 077
    mkdir -p "$keys"
    chmod 700 "$keys"
    staging=$(mktemp -d "$keys/.restore.XXXXXX")
    trap 'rm -rf "$staging"' EXIT
    restore_all || exit 1
    chmod 600 "$staging"/*
    for file in boot.key boot.crt pcr.key data.key; do
        mv --force "$staging/$file" "$keys/$file"
    done
}

main "$@"
