#!/usr/bin/env bash
# Publishes a draft release once every variant is uploaded: merges the variants' manifests, signs the result,
# checks that the draft holds exactly the listed files with the listed checksums, and only then makes the
# release public. "Latest", which installed systems update from, moves to the newest stable release, so
# publishing an older version or a prerelease never moves hosts backwards.
#
# Usage: publish-release.sh <tag> <workdir> <variant>...
# Environment: MANIFEST_KEY (see sign-manifest.sh)

set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
LIB_DIR=$SCRIPT_DIR/../lib

# shellcheck source=../lib/version.sh
source "$LIB_DIR/version.sh"
# shellcheck source=github-release.sh
source "$SCRIPT_DIR/github-release.sh"

require_exact_files() {
    local tag=$1 manifest=$2 assets listed uploaded
    assets=$(release_assets "$tag")
    listed=$(cut --delimiter=' ' --fields=3 "$manifest")
    uploaded=$(cut --delimiter=' ' --fields=3 <<< "$assets" | grep --invert-match '^SHA256SUMS' || true)
    [ "$listed" = "$uploaded" ] \
        || fatal "Release $tag does not hold exactly the files of the manifest:"$'\n'"$(diff <(echo "$listed") <(echo "$uploaded") || true)"
    require_uploaded "$tag" "$manifest"
}

remove_variant_manifests() {
    local tag=$1 assets name
    assets=$(release_assets "$tag")
    while IFS= read -r name; do
        name=${name#*  }
        case $name in
            SHA256SUMS | SHA256SUMS.gpg) ;;
            SHA256SUMS.*) gh release delete-asset "$tag" "$name" --yes ;;
        esac
    done <<< "$assets"
}

newest_stable_release() {
    local tags
    tags=$(gh release list --exclude-drafts --exclude-pre-releases --limit 1000 --json tagName --jq '.[].tagName') \
        || fatal "Cannot list the releases"
    sort --version-sort <<< "$tags" | tail -n 1
}

main() {
    local tag=${1:?usage: publish-release.sh <tag> <workdir> <variant>...} workdir=${2:?} variant newest
    local -a manifests=()
    shift 2
    [ "$#" -gt 0 ] || fatal "No variants to publish"
    validate_version "$tag"
    require_draft "$tag"
    mkdir -p "$workdir"
    for variant in "$@"; do
        gh release download "$tag" --pattern "SHA256SUMS.$variant" --dir "$workdir" --clobber
        manifests+=("$workdir/SHA256SUMS.$variant")
    done
    "$SCRIPT_DIR/merge-manifests.sh" "${manifests[@]}" > "$workdir/SHA256SUMS"
    "$SCRIPT_DIR/sign-manifest.sh" "$workdir/SHA256SUMS"
    require_exact_files "$tag" "$workdir/SHA256SUMS"

    gh release upload "$tag" "$workdir/SHA256SUMS" "$workdir/SHA256SUMS.gpg" --clobber
    (cd "$workdir" && sha256sum SHA256SUMS SHA256SUMS.gpg) > "$workdir/signed"
    require_uploaded "$tag" "$workdir/signed"
    # Decide under the workflow's promotion lock and publish in a single API change.
    # Never need to edit a public release to finish a failed promotion.
    local latest=false
    newest=$(newest_stable_release)
    if ! is_prerelease_version "$tag" && [ "$(printf '%s\n%s\n' "$tag" "$newest" | sort -V | tail -n1)" = "$tag" ]; then
        latest=true
    fi
    remove_variant_manifests "$tag"
    require_draft "$tag"
    gh release edit "$tag" --draft=false "--latest=$latest"
}

main "$@"
