#!/usr/bin/env bash
# Creates the draft GitHub Release that the build jobs upload into. Running it again for a release that is
# still a draft is fine, so a failed run can be retried; a published release is refused.
#
# Usage: draft-release.sh <tag>

set -euo pipefail
shopt -s inherit_errexit

LIB_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")/lib

# shellcheck source=lib/version.sh
source "$LIB_DIR/version.sh"
# shellcheck source=lib/github-release.sh
source "$LIB_DIR/github-release.sh"

main() {
    local tag=${1:?usage: draft-release.sh <tag>} state prerelease=false
    validate_version "$tag"
    state=$(release_state "$tag")
    case $state in
        draft) echo "Release $tag is already a draft" ;;
        published) fatal "Release $tag is already published: cut a new version instead" ;;
        missing)
            if is_prerelease_version "$tag"; then prerelease=true; fi
            gh release create "$tag" --title "$tag" --notes "" --draft --prerelease="$prerelease"
            ;;
    esac
}

main "$@"
