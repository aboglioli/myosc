#!/usr/bin/env bash
# Writes the signing and bootstrap keys from base64 environment variables into keys/, so a release is signed
# with the same keys every time. Hosts trust the boot certificate and unlock the disk with the data key; a
# release signed with other keys would neither boot nor unlock.
#
# Usage: restore-keys.sh <keys-dir>
# Environment: BOOT_KEY, BOOT_CRT, PCR_KEY, DATA_KEY (each base64 of the file)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/console.sh
source "$LIB_DIR/console.sh"

restore() {
    local variable=$1 file=$2
    [ -n "${!variable:-}" ] || die "$variable is not set"
    printf '%s' "${!variable}" | base64 --decode > "$file"
}

main() {
    local keys=${1:?usage: restore-keys.sh <keys-dir>}
    mkdir -p "$keys"
    chmod 700 "$keys"
    restore BOOT_KEY "$keys/boot.key"
    restore BOOT_CRT "$keys/boot.crt"
    restore PCR_KEY "$keys/pcr.key"
    restore DATA_KEY "$keys/data.key"
    chmod 600 "$keys"/*.key
}

main "$@"
