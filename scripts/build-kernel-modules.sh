#!/usr/bin/env bash
# Builds the out-of-tree kernel modules of the selected features, for the kernel the root will install.
# Each feature that ships a kernel-module.sh recipe is built; see config/features/README.md.
#
# The kernel is resolved here, once, and written to <output-dir>/kernel-version: the root installs that exact
# kernel, so the modules and the kernel can never come from different repository states.
#
# Usage: build-kernel-modules.sh <output-dir> <recipe>...
# Output: <output-dir>/kernel-version, <output-dir>/rpms/*.rpm and <output-dir>/sign-file (the kernel's module signing tool)

set -euo pipefail

readonly WORKDIR=/var/tmp/kernel-modules

feature_of() {
    basename "$(dirname "$1")"
}

newest_kernel_version() {
    dnf5 --assumeyes repoquery --latest-limit=1 --queryformat '%{version}-%{release}.%{arch}\n' kernel-core | head -1
}

install_toolchain() {
    local kernel_version=$1
    dnf5 --assumeyes --setopt=install_weak_deps=False install \
        "kernel-devel-$kernel_version" gcc gcc-c++ make "${@:2}"
}

build_recipe() {
    local recipe=$1 kernel_version=$2 rpm_output=$3 before after
    before=$(find "$rpm_output" -name '*.rpm' | wc -l)
    (
        BUILD_PACKAGES=()
        # shellcheck source=/dev/null
        source "$recipe"
        install_toolchain "$kernel_version" "${BUILD_PACKAGES[@]}"
        build_module "$kernel_version" "$WORKDIR/$(feature_of "$recipe")" "$rpm_output"
    )
    after=$(find "$rpm_output" -name '*.rpm' | wc -l)
    [ "$after" -gt "$before" ] || { echo "The recipe of $(feature_of "$recipe") built no RPM" >&2; return 1; }
}

main() {
    local output=$1 kernel_version recipe
    shift
    mkdir -p "$output/rpms"
    kernel_version=$(newest_kernel_version)
    [ -n "$kernel_version" ] || { echo "No kernel found in the repositories" >&2; return 1; }
    echo "$kernel_version" > "$output/kernel-version"
    if [ "$#" -eq 0 ]; then
        echo "No kernel module recipe selected; the kernel is $kernel_version"
        return
    fi

    for recipe in "$@"; do
        echo "Building $(feature_of "$recipe") for kernel $kernel_version"
        build_recipe "$recipe" "$kernel_version" "$output/rpms"
    done
    cp "/usr/src/kernels/$kernel_version/scripts/sign-file" "$output/sign-file"
    [ -n "$(ls "$output/rpms")" ]
}

main "$@"
