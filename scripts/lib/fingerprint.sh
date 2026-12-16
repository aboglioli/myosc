# SHA-256 identities of the keys an image trusts, in one form: 64 lowercase hexadecimal digits.
# A certificate is identified by the digest of its DER encoding (its X.509 fingerprint); a bare key by the
# digest of its DER public half. They are different values and never interchangeable.
# Every function prints the digest or fails without output: a value that is not a digest is never returned.
# Source it; do not execute it.

# normalize_sha256 <text>: the digest in <text>, which may be upper case and colon separated.
normalize_sha256() {
    local value=${1//:/}
    value=${value,,}
    [[ $value =~ ^[0-9a-f]{64}$ ]] || return 1
    printf '%s\n' "$value"
}

# certificate_sha256 <pem|der> <file>
certificate_sha256() {
    local format=$1 file=$2 answer
    answer=$(openssl x509 -inform "$format" -in "$file" -noout -fingerprint -sha256 2> /dev/null) || return 1
    normalize_sha256 "${answer#*=}"
}

# public_key_sha256 <private-key-file>: digest of its DER-encoded public half.
public_key_sha256() {
    local file=$1 digest
    digest=$(set -o pipefail; openssl pkey -in "$file" -pubout -outform DER 2> /dev/null | sha256sum) || return 1
    normalize_sha256 "${digest%% *}"
}

# sha256_matches_pin <digest> <pin>: the pin is operator input, as a digest or as the line openssl prints
# ("sha256 Fingerprint=AA:BB:..."); one that holds no digest matches nothing.
sha256_matches_pin() {
    local digest=$1 pin=${2#*=}
    pin=$(normalize_sha256 "${pin//[[:space:]]/}") || return 1
    [ "$digest" = "$pin" ]
}

# colon_separated_sha256 <digest>: AA:BB:..., as openssl prints a fingerprint.
colon_separated_sha256() {
    local digest=${1^^} pairs
    pairs=$(fold --width=2 <<< "$digest") || return 1
    printf '%s\n' "${pairs//$'\n'/:}"
}
