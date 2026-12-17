#!/usr/bin/env bash
# Merges the checksum manifests of the variants into one. A file two variants both list must have the same
# checksum in each: taking one of two different lines would sign a manifest that does not describe what
# was uploaded.
#
# Usage: merge-manifests.sh <manifest>...      prints the merged manifest, sorted by file name

set -euo pipefail
shopt -s inherit_errexit

# shellcheck source=../lib/console.sh
source "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../lib/console.sh"

main() {
    local manifest line digest name
    local -A digest_by_name=()
    [ "$#" -gt 0 ] || fatal "usage: merge-manifests.sh <manifest>..."
    for manifest in "$@"; do
        [ -s "$manifest" ] || fatal "$manifest is missing or empty"
        while IFS= read -r line; do
            [[ $line =~ ^([0-9a-f]{64})\ \ ([A-Za-z0-9._-]+)$ ]] || fatal "$manifest: not a checksum line: $line"
            digest=${BASH_REMATCH[1]} name=${BASH_REMATCH[2]}
            [ "${digest_by_name[$name]:-$digest}" = "$digest" ] || fatal "The variants disagree about $name"
            digest_by_name[$name]=$digest
        done < "$manifest"
    done
    for name in "${!digest_by_name[@]}"; do
        echo "${digest_by_name[$name]}  $name"
    done | sort --key=2
}

main "$@"
