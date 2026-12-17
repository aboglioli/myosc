#!/usr/bin/env bash
# Prints the variants a workflow run builds, as a JSON list: every variant for a release, or the one that was
# asked for (the default variant when none was).
#
# Usage: release-variants.sh all | release-variants.sh [<variant>]

set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
readonly VARIANTS_DIR=${VARIANTS_DIR:-$SCRIPT_DIR/../../config/variants}
IMAGE_CONFIG=${IMAGE_CONFIG:-$SCRIPT_DIR/../../config/image.conf}

# shellcheck source=../lib/console.sh
source "$SCRIPT_DIR/../lib/console.sh"
# shellcheck source=/dev/null
source "$IMAGE_CONFIG"

main() {
    local requested=${1:-$DEFAULT_VARIANT} file list=
    local -a variants=()
    if [ "$requested" = all ]; then
        for file in "$VARIANTS_DIR"/*.conf; do
            [ -f "$file" ] || fatal "No variants in $VARIANTS_DIR"
            variants+=("$(basename "$file" .conf)")
        done
    else
        variants=("$requested")
    fi
    for requested in "${variants[@]}"; do
        [[ $requested =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || fatal "Invalid variant '$requested': lowercase words joined by hyphens"
        [ -f "$VARIANTS_DIR/$requested.conf" ] || fatal "Unknown variant '$requested' (see $VARIANTS_DIR)"
        list+=${list:+,}\"$requested\"
    done
    echo "[$list]"
}

main "$@"
