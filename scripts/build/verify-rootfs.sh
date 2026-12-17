#!/usr/bin/env bash
# Fails when a root that is about to be sealed still holds what must not ship: content in the directories that are
# state at run time, install-time leftovers, a secret that every host would share, or an /etc that is not empty
# (it is an overlay of the factory tree at boot).
#
# Usage: verify-rootfs.sh <root>

set -euo pipefail

readonly FACTORY_ETC=usr/share/factory/etc
readonly STATE_DIRECTORIES=(var tmp run dev proc sys boot home srv etc efi)
readonly FORBIDDEN_IN_FACTORY_ETC=(passwd- shadow- group- gshadow- subuid- subgid- .pwd.lock brlapi.key)

problems=0

report() {
    echo "verify-rootfs: $*" >&2
    problems=$((problems + 1))
}

check_state_directories_are_empty() {
    local root=$1 directory entries
    for directory in "${STATE_DIRECTORIES[@]}"; do
        [ -d "$root/$directory" ] || continue
        entries=$(find "$root/$directory" -mindepth 1 -maxdepth 1 -printf '%f ' | cut --characters=1-80)
        [ -z "$entries" ] || report "/$directory is not empty: $entries"
    done
}

check_install_leftovers() {
    local root=$1 name
    for name in "${FORBIDDEN_IN_FACTORY_ETC[@]}"; do
        [ ! -e "$root/$FACTORY_ETC/$name" ] || report "/$FACTORY_ETC/$name was left by the installation"
    done
    [ ! -e "$root/usr/lib/sysimage/libdnf5" ] || report "the dnf5 state is still in /usr/lib/sysimage/libdnf5"
}

check_no_generated_secrets() {
    local root=$1 file
    while IFS= read -r file; do
        report "${file#"$root"} holds a private key generated at build time"
    done < <(grep --recursive --binary-files=without-match --files-with-matches "PRIVATE KEY" "$root/$FACTORY_ETC" 2> /dev/null || true)
    while IFS= read -r file; do
        report "${file#"$root"} is a host key generated at build time"
    done < <(find "$root/$FACTORY_ETC/ssh" -name 'ssh_host_*' 2> /dev/null)
}

check_machine_id_is_unset() {
    local root=$1 id
    id=$(cat "$root/$FACTORY_ETC/machine-id" 2> /dev/null || true)
    [ "$id" = uninitialized ] || report "machine-id is '$id', not 'uninitialized': hosts would share an identity"
}

main() {
    local root=$1
    check_state_directories_are_empty "$root"
    check_install_leftovers "$root"
    check_no_generated_secrets "$root"
    check_machine_id_is_unset "$root"
    [ "$problems" -eq 0 ]
}

main "$@"
