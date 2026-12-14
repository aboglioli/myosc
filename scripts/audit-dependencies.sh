#!/usr/bin/env bash
# Lists the requirements of the installed packages that nothing in the root provides: what is left
# unresolved after packages were removed without their dependents (rpm --nodeps). Boot-only tools are
# removed on purpose, so some requirements are expected to dangle; each must be listed in the allowlist,
# and anything new fails the build, so a removal never silently breaks a package that is still installed.
# Without an allowlist the list is only recorded.
#
# Usage: audit-dependencies.sh <root> <allowlist> <output-list>

set -euo pipefail

requirements() {
    local root=$1
    rpm --root "$root" --query --all --queryformat '[%{REQUIRENAME}\n]' | sort -u | grep --invert-match --extended-regexp '^(rpmlib\(|\()'
}

provided() {
    local root=$1
    {
        rpm --root "$root" --query --all --queryformat '[%{PROVIDENAME}\n]'
        rpm --root "$root" --query --all --queryformat '[%{FILENAMES}\n]'
    } | sort -u
}

main() {
    local root=$1 allowlist=$2 output=$3 unexpected
    comm -23 <(requirements "$root") <(provided "$root") > "$output"
    echo "$(wc -l < "$output") requirements are not provided in $root (listed in $output)"
    [ -e "$allowlist" ] || return 0
    unexpected=$(comm -23 "$output" <(sort -u "$allowlist"))
    [ -z "$unexpected" ] || { echo "Unexpected unresolved requirements:" >&2; echo "$unexpected" >&2; return 1; }
}

main "$@"
