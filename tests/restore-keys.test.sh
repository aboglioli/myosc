#!/usr/bin/env bash
# Tests that release keys are restored only when each of them is what the build expects, and that a refused
# restore leaves no key behind.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

openssl req -newkey rsa:2048 -keyout "$WORK/boot.key" -out "$WORK/boot.crt" -x509 -days 2 -nodes -subj "/CN=test" 2> /dev/null
openssl req -newkey rsa:2048 -keyout "$WORK/other.key" -out "$WORK/other.crt" -x509 -days 2 -nodes -subj "/CN=other" 2> /dev/null
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$WORK/pcr.key" 2> /dev/null
head -c 32 /dev/urandom > "$WORK/data.key"
head -c 31 /dev/urandom > "$WORK/short.key"
printf x > "$WORK/garbage"

encoded() {
    base64 --wrap=0 < "$WORK/$1"
}

restore_with() {
    BOOT_KEY=$1 BOOT_CRT=$2 PCR_KEY=$3 DATA_KEY=$4 scripts/release/restore-keys.sh "$WORK/keys"
}

assert_refused() {
    local expected=$1 output
    shift
    rm -rf "$WORK/keys"
    if output=$("$@" 2>&1); then
        echo "FAIL: expected a refusal containing '$expected'" >&2
        exit 1
    fi
    [[ $output == *"$expected"* ]] || { echo "FAIL: expected '$expected', got: $output" >&2; exit 1; }
    [ -z "$(find "$WORK/keys" -mindepth 1 2> /dev/null)" ] || { echo "FAIL: a refused restore left files in keys/" >&2; exit 1; }
}

assert_refused "boot.crt is not a certificate" restore_with "$(encoded garbage)" "$(encoded garbage)" "$(encoded pcr.key)" "$(encoded data.key)"
assert_refused "boot.crt is not a certificate" restore_with "$(encoded boot.key)" "$(encoded garbage)" "$(encoded pcr.key)" "$(encoded data.key)"
assert_refused "boot.key is not a private key" restore_with "$(encoded garbage)" "$(encoded boot.crt)" "$(encoded pcr.key)" "$(encoded data.key)"
assert_refused "does not belong" restore_with "$(encoded other.key)" "$(encoded boot.crt)" "$(encoded pcr.key)" "$(encoded data.key)"
assert_refused "pcr.key is not a private key" restore_with "$(encoded boot.key)" "$(encoded boot.crt)" "$(encoded garbage)" "$(encoded data.key)"
assert_refused "data.key must be 32 bytes" restore_with "$(encoded boot.key)" "$(encoded boot.crt)" "$(encoded pcr.key)" "$(encoded short.key)"
assert_refused "BOOT_CRT is not valid base64" restore_with "$(encoded boot.key)" '!!!' "$(encoded pcr.key)" "$(encoded data.key)"
assert_refused "PCR_KEY is not set" restore_with "$(encoded boot.key)" "$(encoded boot.crt)" "" "$(encoded data.key)"
assert_refused "not the expected certificate" env BOOT_FINGERPRINT=00:11 BOOT_KEY="$(encoded boot.key)" BOOT_CRT="$(encoded boot.crt)" \
    PCR_KEY="$(encoded pcr.key)" DATA_KEY="$(encoded data.key)" scripts/release/restore-keys.sh "$WORK/keys"

rm -rf "$WORK/keys"
fingerprint=$(openssl x509 -in "$WORK/boot.crt" -noout -fingerprint -sha256)
export BOOT_FINGERPRINT=$fingerprint MYOSC_REQUIRE_KEYS=1
PCR_FINGERPRINT='' assert_refused 'require both' restore_with "$(encoded boot.key)" "$(encoded boot.crt)" "$(encoded pcr.key)" "$(encoded data.key)"
PCR_FINGERPRINT=00 assert_refused 'unexpected TPM' restore_with "$(encoded boot.key)" "$(encoded boot.crt)" "$(encoded pcr.key)" "$(encoded data.key)"
PCR_FINGERPRINT=$(openssl pkey -in "$WORK/pcr.key" -pubout -outform DER | sha256sum | cut -d' ' -f1)
export PCR_FINGERPRINT
restore_with "$(encoded boot.key)" "$(encoded boot.crt)" "$(encoded pcr.key)" "$(encoded data.key)" > /dev/null
for file in boot.key boot.crt pcr.key data.key; do
    cmp --silent "$WORK/$file" "$WORK/keys/$file" || { echo "FAIL: $file was not restored" >&2; exit 1; }
    [ "$(stat -c %a "$WORK/keys/$file")" = 600 ] || { echo "FAIL: $file is not private" >&2; exit 1; }
done
[ "$(stat -c %a "$WORK/keys")" = 700 ] || { echo "FAIL: keys/ is not private" >&2; exit 1; }
[ "$(find "$WORK/keys" -mindepth 1 | wc -l)" -eq 4 ] || { echo "FAIL: unexpected files in keys/" >&2; exit 1; }
echo "restore-keys: ok"
