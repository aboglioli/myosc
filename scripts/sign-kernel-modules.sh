#!/usr/bin/env bash
# Signs the kernel modules shipped by locally built RPMs with the boot key. Fedora's own modules already
# carry Fedora's signature. The kernel command line sets module.sig_enforce=1, so an unsigned module
# is refused at load time. Does nothing when no module was built.
#
# Every signed module is then checked: it must be built for the installed kernel and carry this build's
# signature, or the build fails.
#
# Usage: sign-kernel-modules.sh <root> <module-build-output>
# Environment: BOOT_KEY, BOOT_CERT (default: /run/secrets/boot.key, /run/secrets/boot.crt)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/signing-keys.sh
source "$LIB_DIR/signing-keys.sh"
# shellcheck source=lib/kernel-version.sh
source "$LIB_DIR/kernel-version.sh"

sign() {
    local sign_file=$1 module=$2
    "$sign_file" sha256 "$BOOT_KEY" "$BOOT_CERT" "$module"
}

# The in-kernel decompressor reads one xz block with a CRC32 check; xz's defaults would
# produce a stream that userspace unpacks but the kernel rejects with "Invalid argument".
sign_compressed_xz() {
    local sign_file=$1 module=$2
    xz --decompress --keep --force --quiet "$module"
    sign "$sign_file" "${module%.xz}"
    xz --force --quiet --lzma2=dict=1MiB --check=crc32 --threads=1 "${module%.xz}"
}

sign_compressed_zstd() {
    local sign_file=$1 module=$2
    zstd --decompress --force --quiet "$module" -o "${module%.zst}"
    sign "$sign_file" "${module%.zst}"
    zstd --force --quiet --rm "${module%.zst}" -o "$module"
}

sign_module() {
    local sign_file=$1 module=$2
    case $module in
        *.ko.xz) sign_compressed_xz "$sign_file" "$module" ;;
        *.ko.zst) sign_compressed_zstd "$sign_file" "$module" ;;
        *.ko) sign "$sign_file" "$module" ;;
    esac
}

verify_module() {
    local module=$1 kernel_version=$2 signer_name=$3 vermagic signer
    vermagic=$(modinfo --field=vermagic "$module")
    [[ $vermagic == "$kernel_version "* ]] || die "$module is built for '${vermagic%% *}', not for $kernel_version" || return 1
    signer=$(modinfo --field=signer "$module")
    [ "$signer" = "$signer_name" ] || die "$module is signed by '$signer', not by '$signer_name'" || return 1
}

signer_common_name() {
    openssl x509 -in "$BOOT_CERT" -noout -subject -nameopt multiline | sed -n 's/^ *commonName *= *//p'
}

modules_shipped_by() {
    local rpm_dir=$1 package
    for package in "$rpm_dir"/*.rpm; do
        rpm --query --package --list "$package" | grep -E '\.ko(\.xz|\.zst)?$' || true
    done
}

main() {
    local root=$1 build_output=$2 path count=0 kernel_version signer_name
    require_signing_files "$BOOT_KEY" "$BOOT_CERT"
    [ -x "$build_output/sign-file" ] || { echo "No out-of-tree modules to sign"; return; }

    kernel_version=$(installed_kernel_version "$root")
    signer_name=$(signer_common_name)
    while IFS= read -r path; do
        sign_module "$build_output/sign-file" "$root$path"
        verify_module "$root$path" "$kernel_version" "$signer_name"
        count=$((count + 1))
    done < <(modules_shipped_by "$build_output/rpms")

    echo "Signed $count modules"
    [ "$count" -gt 0 ]
}

main "$@"
