#!/usr/bin/env bash
# Records what a build contains, as JSON next to the artifacts: the source revision, the variant and
# features, the kernel, every installed package, the repository definitions, the base image and the
# public keys the image trusts. The private keys never appear.
#
# Usage: write-build-manifest.sh <root> <esp-dir> <output.json>
# Environment: VERSION, VARIANT, FEATURES, GIT_REVISION, BASE_IMAGE_DIGEST, SOURCE_DATE_EPOCH

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/kernel-version.sh
source "$LIB_DIR/kernel-version.sh"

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
    local separator='' file
    printf '{'
    for file in "$@"; do
        printf '%s"%s": "%s"' "$separator" "$(basename "$file")" "$(sha256_of "$file")"
        separator=', '
    done
    printf '}'
}

sha256_of() {
    local file=$1
    [ -f "$file" ] && sha256sum "$file" | cut -d' ' -f1 || echo none
}

main() {
    local root=$1 esp=$2 output=$3
    local root_hash
    root_hash=$(< /sealed-root/root.hash)
    local -a features
    read -ra features <<< "$FEATURES"
    {
        printf '{\n'
        printf '  "image": "%s", "variant": "%s", "version": "%s", "architecture": "%s",\n' "$IMAGE_NAME" "$VARIANT" "$VERSION" "$IMAGE_ARCH"
        printf '  "git_revision": "%s", "source_date_epoch": %s,\n' "$GIT_REVISION" "${SOURCE_DATE_EPOCH:-0}"
        printf '  "fedora_release": "%s", "base_image_digest": "%s",\n' "$FEDORA_RELEASE" "$BASE_IMAGE_DIGEST"
        printf '  "root_hash": "%s",\n' "$root_hash"
        printf '  "features": %s,\n' "$(printf '%s\n' base "${features[@]}" | json_array)"
        printf '  "kernel": "%s",\n' "$(installed_kernel_version "$root")"
        printf '  "boot_certificate_sha256": "%s",\n' "$(openssl x509 -inform der -in "$esp/keys/boot.der" -noout -fingerprint -sha256 | cut -d= -f2)"
        printf '  "manifest_keyring_sha256": "%s",\n' "$(sha256_of "$root/usr/lib/systemd/import-pubring.pgp")"
        printf '  "repositories": %s,\n' "$(json_object_of_files /etc/yum.repos.d/*.repo)"
        printf '  "packages": %s\n' "$(rpm --root "$root" --query --all --queryformat '%{NEVRA}\n' | sort | json_array)"
        printf '}\n'
    } > "$output"
    python3 -I -m json.tool "$output" > /dev/null || fatal "$output is not valid JSON"
}

main "$@"
