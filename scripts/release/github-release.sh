# Reading the state of a GitHub Release with gh. A release that is not a draft is public and feeds updates, so
# every step that changes one first requires it to still be a draft. Source it; do not execute it.
# Environment: GH_TOKEN and GH_REPO, as gh reads them.

# shellcheck source=../lib/console.sh
source "$(dirname "${BASH_SOURCE[0]}")/../lib/console.sh"

# release_state <tag>: prints missing, draft or published; fails when GitHub cannot be asked.
release_state() {
    local tag=$1 answer
    if answer=$(gh release view "$tag" --json isDraft --jq .isDraft 2>&1); then
        case $answer in
            true) echo draft ;;
            false) echo published ;;
            *)
                error "Unexpected answer about release $tag: $answer"
                return 1
                ;;
        esac
        return
    fi
    if [[ $answer != *"release not found"* ]]; then
        error "Cannot read release $tag: $answer"
        return 1
    fi
    echo missing
}

require_draft() {
    local tag=$1 state
    state=$(release_state "$tag") || return 1
    if [ "$state" != draft ]; then
        error "Release $tag is $state, not a draft: a published release is never changed"
        return 1
    fi
}

# release_assets <tag>: one line per uploaded file, as "<sha256>  <name>", like a checksum manifest.
release_assets() {
    local tag=$1 assets
    if ! assets=$(gh release view "$tag" --json assets --jq '.assets[] | "\(.digest // "" | ltrimstr("sha256:"))  \(.name)"'); then
        error "Cannot list the files of release $tag"
        return 1
    fi
    sort --key=2 <<< "$assets"
}

# require_uploaded <tag> <manifest>: every file of the manifest is in the release with the same content.
require_uploaded() {
    local tag=$1 manifest=$2 assets line
    assets=$(release_assets "$tag") || return 1
    while IFS= read -r line; do
        if ! grep --quiet --line-regexp --fixed-strings "$line" <<< "$assets"; then
            error "Release $tag does not hold ${line#*  } with the staged content"
            return 1
        fi
    done < "$manifest"
}
