#!/usr/bin/env bash
# Installs the packages named in the given list files into a root directory with dnf5.
#
# Usage: install-packages.sh <root> <package-list>...
# Environment: LOCAL_RPMS (optional directory of extra .rpm files to install too),
#              KERNEL_VERSION_FILE (optional file with the kernel version-release.arch to install exactly)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/../lib

# shellcheck source=../lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=../lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"

readonly LOCAL_RPMS=${LOCAL_RPMS:-}
readonly KERNEL_VERSION_FILE=${KERNEL_VERSION_FILE:-}
readonly KERNEL_PACKAGES=(kernel kernel-core kernel-modules kernel-modules-core kernel-modules-extra)
readonly DNF_CACHE=/var/cache/libdnf5
readonly UNUSED_KERNEL_INSTALL_HOOKS=(20-grub.install 50-dracut.install 51-dracut-rescue.install)

mask_unused_kernel_install_hooks() {
    local root=$1 hook
    mkdir -p "$root/etc/kernel/install.d"
    for hook in "${UNUSED_KERNEL_INSTALL_HOOKS[@]}"; do
        ln -sf /dev/null "$root/etc/kernel/install.d/$hook"
    done
}

install_packages() {
    local root=$1
    shift
    dnf5 --assumeyes --installroot="$root" --releasever="$FEDORA_RELEASE" --use-host-config \
        --setopt=install_weak_deps=False --setopt=tsflags=nodocs \
        --setopt=cachedir="$DNF_CACHE" --setopt=keepcache=1 \
        install --allowerasing "$@"
}

remove_package_manager_state() {
    local root=$1
    rm -rf "$root"/var/cache/* "$root"/var/lib/dnf "$root"/var/log/*
}

pinned_kernel_packages() {
    local version package
    [ -n "$KERNEL_VERSION_FILE" ] || return 0
    version=$(cat "$KERNEL_VERSION_FILE")
    for package in "${KERNEL_PACKAGES[@]}"; do
        echo "$package-$version"
    done
}

local_rpm_files() {
    [ -n "$LOCAL_RPMS" ] && find "$LOCAL_RPMS" -name '*.rpm' | sort
    return 0
}

main() {
    local root=$1
    shift
    local listed local_rpms kernel
    local -a packages=()
    listed=$(list_entries "$@") || fatal "Cannot read the package lists: $*"
    local_rpms=$(local_rpm_files) || fatal "Cannot list the packages in $LOCAL_RPMS"
    kernel=$(pinned_kernel_packages) || fatal "Cannot read the kernel version from $KERNEL_VERSION_FILE"
    read -r -d '' -a packages <<< "$listed $local_rpms $kernel" || true
    [ "${#packages[@]}" -gt 0 ] || fatal "No packages to install from: $*"

    echo "Installing ${#packages[@]} packages into $root"
    mask_unused_kernel_install_hooks "$root"
    install_packages "$root" "${packages[@]}"
    remove_package_manager_state "$root"
}

main "$@"
