#!/usr/bin/env bash
# Tests that a key identity is the digest other tools compute, in one form, and that nothing which is not a
# digest is ever returned or accepted as one.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
REPO=$PWD
KEYS="$WORK/keys with spaces"
mkdir "$KEYS"

# shellcheck source=scripts/lib/fingerprint.sh
source scripts/lib/fingerprint.sh

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

openssl req -newkey rsa:2048 -keyout "$KEYS/boot.key" -out "$KEYS/boot.crt" -x509 -days 2 -nodes -subj "/CN=test" 2> /dev/null
openssl req -newkey rsa:2048 -keyout "$KEYS/other.key" -out "$KEYS/other.crt" -x509 -days 2 -nodes -subj "/CN=other" 2> /dev/null
openssl x509 -in "$KEYS/boot.crt" -outform der -out "$KEYS/boot.der"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$KEYS/pcr.key" 2> /dev/null
echo garbage > "$KEYS/garbage"

# The expected values come from other tools than the library: the digest of the DER bytes.
expected=$(sha256sum < "$KEYS/boot.der" | cut -d' ' -f1)
expected_key=$(openssl pkey -in "$KEYS/pcr.key" -pubout -outform DER | sha256sum | cut -d' ' -f1)
openssl_line=$(openssl x509 -in "$KEYS/boot.crt" -noout -fingerprint -sha256)

cd "$WORK"
[ "$(certificate_sha256 pem "$KEYS/boot.crt")" = "$expected" ] || fail "the PEM certificate has another fingerprint than its DER bytes"
[ "$(certificate_sha256 der "$KEYS/boot.der")" = "$expected" ] || fail "PEM and DER of one certificate differ"
[ "$(certificate_sha256 pem "$KEYS/other.crt")" != "$expected" ] || fail "two certificates share a fingerprint"
[ "$(public_key_sha256 "$KEYS/pcr.key")" = "$expected_key" ] || fail "the key digest is not the digest of its DER public half"
[ "$(public_key_sha256 "$KEYS/boot.key")" != "$expected" ] || fail "a key digest equals a certificate fingerprint"
[ "$(colon_separated_sha256 "$expected")" = "${openssl_line#*=}" ] || fail "the colon form is not the one openssl prints"

assert_no_digest() {
    local output
    if output=$("$@" 2> /dev/null); then
        fail "$* succeeded"
    fi
    [ -z "$output" ] || fail "$* printed '$output' although it failed"
}
assert_no_digest certificate_sha256 pem "$KEYS/garbage"
assert_no_digest certificate_sha256 der "$KEYS/boot.crt"
assert_no_digest certificate_sha256 pem "$KEYS/missing"
assert_no_digest public_key_sha256 "$KEYS/garbage"
assert_no_digest public_key_sha256 "$KEYS/missing"
assert_no_digest normalize_sha256 ""
assert_no_digest normalize_sha256 00:11
assert_no_digest normalize_sha256 "${expected}00"
assert_no_digest normalize_sha256 "g${expected:1}"

sha256_matches_pin "$expected" "$expected" || fail "a digest does not match itself"
sha256_matches_pin "$expected" "${openssl_line#*=}" || fail "the colon form is not accepted as a pin"
sha256_matches_pin "$expected" "$openssl_line" || fail "the line openssl prints is not accepted as a pin"
sha256_matches_pin "$expected" " ${expected^^} " || fail "an upper case pin with spaces is not accepted"
for pin in "" 00 "$expected_key" "${expected}00" "x$expected"; do
    ! sha256_matches_pin "$expected" "$pin" || fail "pin '$pin' matched"
done
! sha256_matches_pin "" "" || fail "two empty values matched"

# The signature partition names the certificate in the compact form.
printf '%064d' 0 > "$WORK/root.hash"
BOOT_KEY=$KEYS/boot.key BOOT_CERT=$KEYS/boot.crt "$REPO/scripts/build/sign-root-hash.sh" "$WORK/root.hash" "$WORK/root.verity-sig"
document=$(tr -d '\0' < "$WORK/root.verity-sig")
[[ $document == *"\"certificateFingerprint\":\"$expected\""* ]] || fail "the signed document names another fingerprint: $document"
if BOOT_KEY=$KEYS/boot.key BOOT_CERT=$KEYS/garbage "$REPO/scripts/build/sign-root-hash.sh" "$WORK/root.hash" "$WORK/bad.verity-sig" 2> /dev/null; then
    fail "a root hash was signed without a readable certificate"
fi
[ ! -e "$WORK/bad.verity-sig" ] || fail "a signature document was written without a fingerprint"

echo "fingerprint: ok"
