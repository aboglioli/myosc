#!/usr/bin/env bash
# Removes exactly the packages named in the given list files from a root directory. Used for packages
# that an installed package pulls in but an image booted from a signed UKI never runs. The dependency
# solver is not involved: it refuses to remove packages a protected one merely suggests, so
# dependencies that become unused are listed explicitly too.
#
# Usage: remove-packages.sh <root> <package-list>...

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"

readonly REMOVED_STATE=(/var/cache /var/lib/dnf /var/log)

remove_packages() {
    local root=$1
    shift
    rpm --root "$root" --erase --nodeps --noscripts "$@"
}

remove_package_manager_state() {
    local root=$1 path
    for path in "${REMOVED_STATE[@]}"; do
        find "$root$path" -mindepth 1 -delete 2> /dev/null || true
    done
}

main() {
    local root=$1
    shift
    local packages
    mapfile -t packages < <(list_entries "$@")
    [ "${#packages[@]}" -gt 0 ] || return 0

    echo "Removing ${#packages[@]} packages from $root"
    remove_packages "$root" "${packages[@]}"
    remove_package_manager_state "$root"
}

main "$@"
