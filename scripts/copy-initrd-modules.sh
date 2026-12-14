#!/usr/bin/env bash
# Copies the kernel modules listed in a file, and the modules they depend on, into the initrd.
# Modules built into the kernel need no copy. A listed module that the kernel does not have fails the
# build, so a driver that was renamed or dropped is noticed here and not as a machine that cannot find
# its disk; an entry marked with a leading ? is optional and skipped when absent.
#
# Usage: copy-initrd-modules.sh <initrd-root> <kernel-root> <module-list>

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

# shellcheck source=lib/console.sh
source "$LIB_DIR/console.sh"
# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"
# shellcheck source=lib/kernel-version.sh
source "$LIB_DIR/kernel-version.sh"

# module_files <kernel-root> <kernel-version> <entry>...: the files to load the entries, or a failure
# naming the first required entry the kernel does not have.
module_files() {
    local kernel_root=$1 kver=$2 entry module optional dependencies
    shift 2
    for entry in "$@"; do
        module=${entry#\?}
        optional=false
        [ "$module" != "$entry" ] && optional=true
        if ! dependencies=$(modprobe --set-version="$kver" --dirname="$kernel_root" --show-depends "$module" 2> /dev/null); then
            [ "$optional" = true ] && continue
            die "Required initrd module '$module' is not in the kernel $kver" || return 1
        fi
        awk '$1 == "insmod" { print $2 }' <<< "$dependencies"
    done | sort -u
}

verify_closure() {
    local initrd_root=$1 kver=$2 entry module
    shift 2
    for entry in "$@"; do
        module=${entry#\?}
        modprobe --set-version="$kver" --dirname="$initrd_root" --show-depends "$module" > /dev/null 2>&1 \
            || [ "$module" != "$entry" ] \
            || die "The initrd cannot load '$module' with its dependencies" \
            || return 1
    done
}

main() {
    local initrd_root=$1 kernel_root=$2 module_list=$3
    local kver modules_dir file files
    local -a entries
    kver=$(installed_kernel_version "$kernel_root")
    modules_dir="$kernel_root/lib/modules/$kver"
    mapfile -t entries < <(list_entries "$module_list")

    files=$(module_files "$kernel_root" "$kver" "${entries[@]}")
    while read -r file; do
        [ -n "$file" ] || continue
        install -D -m 0644 "$file" "$initrd_root/usr/lib/modules/$kver/${file#"$modules_dir/"}"
    done <<< "$files"

    cp "$modules_dir"/modules.{builtin,builtin.modinfo,order} "$initrd_root/usr/lib/modules/$kver/"
    depmod --basedir="$initrd_root" "$kver"
    verify_closure "$initrd_root" "$kver" "${entries[@]}"
}

main "$@"
