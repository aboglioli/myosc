#!/usr/bin/env bash
# Lists the requirements of the installed packages that nothing in the root provides: what is left
# unresolved after packages were removed without their dependents (rpm --nodeps). Boot-only tools are
# removed on purpose, so some requirements are expected to dangle; each must be listed in the allowlist,
# and anything new fails the build, so a removal never silently breaks a package that is still installed.
# A variant without an allowlist file gets the list recorded only, which is how a new allowlist is started:
# build, review <output-list>, and commit what is justified as config/dependency-allowlist/<variant>.txt.
#
# Usage: audit-dependencies.sh <root> <allowlist> <output-list>

set -euo pipefail

# The lists are compared sorted, and the order must be the same wherever this runs.
export LC_ALL=C

requirements() {
    local root=$1 names
    names=$(rpm --root "$root" --query --all --queryformat '[%{REQUIRENAME}\n]') || return 1
    sort -u <<< "$names" | grep --invert-match --extended-regexp '^(rpmlib\(|\()' || true
}

provided() {
    local root=$1 names files
    names=$(rpm --root "$root" --query --all --queryformat '[%{PROVIDENAME}\n]') || return 1
    files=$(rpm --root "$root" --query --all --queryformat '[%{FILENAMES}\n]') || return 1
    printf '%s\n%s\n' "$names" "$files" | sort -u
}

main() {
    local root=$1 allowlist=$2 output=$3 unexpected workdir
    workdir=$(mktemp -d)
    requirements "$root" > "$workdir/required" || { echo "Cannot query the requirements of the packages in $root" >&2; return 1; }
    provided "$root" > "$workdir/provided" || { echo "Cannot query what the packages in $root provide" >&2; return 1; }
    [ -s "$workdir/provided" ] || { echo "No packages found in $root" >&2; return 1; }
    comm -23 "$workdir/required" "$workdir/provided" > "$output"
    rm -rf "$workdir"
    echo "$(wc -l < "$output") requirements are not provided in $root (listed in $output)"
    if [ ! -e "$allowlist" ]; then
        echo "No allowlist at $allowlist: the list is recorded, not enforced"
        return 0
    fi
    unexpected=$(comm -23 "$output" <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' -e '/^$/d' "$allowlist" | sort -u))
    [ -z "$unexpected" ] || { echo "Unexpected unresolved requirements:" >&2; echo "$unexpected" >&2; return 1; }
}

main "$@"
