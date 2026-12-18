#!/usr/bin/env bash
# Records what a build contains, as JSON next to the artifacts: the source revision, the variant and
# features, the kernel, every installed package, the repository definitions, the base image and the
# public keys the image trusts. The private keys never appear.
#
# Usage: write-build-manifest.sh <root> <esp-dir> <output.json>
# Environment: VERSION, VARIANT, FEATURES, GIT_REVISION, BASE_IMAGE_DIGEST, SOURCE_DATE_EPOCH

set -euo pipefail
shopt -s inherit_errexit

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/../lib

# shellcheck source=../lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=../lib/kernel-version.sh
source "$LIB_DIR/kernel-version.sh"
# shellcheck source=../lib/fingerprint.sh
source "$LIB_DIR/fingerprint.sh"

readonly VERSION=${VERSION:?set VERSION}
readonly FEATURES=${FEATURES:-}
readonly GIT_REVISION=${GIT_REVISION:-unknown}
readonly BASE_IMAGE_DIGEST=${BASE_IMAGE_DIGEST:-unknown}

json_array() {
    local first=true item
    printf '['
    while IFS= read -r item; do
        [ "$first" = true ] || printf ','
        first=false
        printf '"%s"' "$item"
    done
    printf ']'
}

json_object_of_files() {
    local separator='' file digest
    printf '{'
    for file in "$@"; do
        digest=$(sha256_of "$file")
        printf '%s"%s": "%s"' "$separator" "${file##*/}" "$digest"
        separator=', '
    done
    printf '}'
}

sha256_of() {
    local file=$1
    local digest
    if [ ! -f "$file" ]; then
        echo none
        return
    fi
    digest=$(sha256sum "$file")
    echo "${digest%% *}"
}

main() {
    local root=$1 esp=$2 output=$3
    local root_hash kernel certificate keyring features_json repositories packages
    mkdir -p "$(dirname "$output")"
    local -a features
    read -ra features <<< "$FEATURES"

    # Every value is computed before the document is written, so a value that cannot be read stops the build.
    root_hash=$(< /sealed-root/root.hash)
    kernel=$(installed_kernel_version "$root")
    certificate=$(certificate_sha256 der "$esp/keys/boot.der") || fatal "Cannot read the fingerprint of $esp/keys/boot.der"
    certificate=$(colon_separated_sha256 "$certificate")
    keyring=$(sha256_of "$root/usr/lib/systemd/import-pubring.pgp")
    features_json=$(printf '%s\n' base "${features[@]}" | json_array)
    repositories=$(json_object_of_files /etc/yum.repos.d/*.repo)
    packages=$(rpm --root "$root" --query --all --queryformat '%{NEVRA}\n' | sort | json_array)

    {
        printf '{\n'
        printf '  "image": "%s", "variant": "%s", "version": "%s", "architecture": "%s",\n' "$IMAGE_NAME" "$VARIANT" "$VERSION" "$IMAGE_ARCH"
        printf '  "git_revision": "%s", "source_date_epoch": %s,\n' "$GIT_REVISION" "${SOURCE_DATE_EPOCH:-0}"
        printf '  "fedora_release": "%s", "base_image_digest": "%s",\n' "$FEDORA_RELEASE" "$BASE_IMAGE_DIGEST"
        printf '  "root_hash": "%s",\n' "$root_hash"
        printf '  "features": %s,\n' "$features_json"
        printf '  "kernel": "%s",\n' "$kernel"
        printf '  "boot_certificate_sha256": "%s",\n' "$certificate"
        printf '  "manifest_keyring_sha256": "%s",\n' "$keyring"
        printf '  "repositories": %s,\n' "$repositories"
        printf '  "packages": %s\n' "$packages"
        printf '}\n'
    } > "$output"
    python3 -I -m json.tool "$output" > /dev/null || fatal "$output is not valid JSON"
}

main "$@"
