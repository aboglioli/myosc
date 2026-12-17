#!/usr/bin/env bash
# Removes the packages named in the given list files from a root directory, skipping those that are not
# installed: the lists describe the final state, and which packages a build pulls in varies with the
# selected features. A failure of the package database itself still fails the build. Used for packages
# that an installed package pulls in but an image booted from a signed UKI never runs. The dependency
# solver is not involved: it refuses to remove packages a protected one merely suggests, so
# dependencies that become unused are listed explicitly too.
#
# Usage: remove-packages.sh <root> <package-list>...

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/../lib

# shellcheck source=../lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"

readonly REMOVED_STATE=(/var/cache /var/lib/dnf /var/log)

installed_packages() {
    local root=$1 package answer
    shift
    for package in "$@"; do
        if answer=$(rpm --root "$root" --query "$package" 2>&1); then
            echo "$package"
        elif [ "$answer" != "package $package is not installed" ]; then
            echo "$answer" >&2
            return 1
        fi
    done
}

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
    local requested installed_list
    local -a installed
    mapfile -t requested < <(list_entries "$@")
    installed_list=$(installed_packages "$root" "${requested[@]}")
    mapfile -t installed <<< "$installed_list"
    [ -n "$installed_list" ] || return 0

    echo "Removing ${#installed[@]} of ${#requested[@]} listed packages from $root"
    remove_packages "$root" "${installed[@]}"
    remove_package_manager_state "$root"
}

main "$@"
