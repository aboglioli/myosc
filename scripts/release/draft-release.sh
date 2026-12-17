#!/usr/bin/env bash
# Creates the draft GitHub Release that the build jobs upload into. Running it again for a release that is
# still a draft is fine, so a failed run can be retried. A published release that holds files is refused: it
# may already feed updates. One without files, as GitHub makes when a release is created by hand to push its
# tag, has nothing to protect and becomes the draft.
#
# Usage: draft-release.sh <tag>

set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
LIB_DIR=$SCRIPT_DIR/../lib

# shellcheck source=../lib/version.sh
source "$LIB_DIR/version.sh"
# shellcheck source=github-release.sh
source "$SCRIPT_DIR/github-release.sh"

require_no_files() {
    local tag=$1 files
    files=$(release_assets "$tag")
    [ -z "$files" ] || fatal "Release $tag is already published: cut a new version instead"
}

main() {
    local tag=${1:?usage: draft-release.sh <tag>} state prerelease=false
    validate_version "$tag"
    if is_prerelease_version "$tag"; then prerelease=true; fi
    state=$(release_state "$tag")
    case $state in
        draft) echo "Release $tag is already a draft" ;;
        published)
            require_no_files "$tag"
            gh release edit "$tag" --draft=true --prerelease="$prerelease"
            echo "Release $tag was published without files: it is a draft again"
            ;;
        missing) gh release create "$tag" --title "$tag" --notes "" --draft --prerelease="$prerelease" ;;
    esac
}

main "$@"
