#!/usr/bin/env bash
# Uploads the staged files of one variant to the draft release and checks that GitHub holds exactly those
# bytes. The variant's manifest is uploaded as SHA256SUMS.<variant>; publish-release.sh merges them.
#
# Every variant stages boot.der, the same certificate. Only the first variant uploads it, so two jobs never
# write one file; the others still list it, and the merge refuses variants that disagree about it. Files of
# this variant left in the draft by an earlier attempt, whose names differ because the root hash is part of
# them, are removed first.
#
# Usage: upload-release.sh <tag> <release-dir> <variant> <first-variant>

set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
LIB_DIR=$SCRIPT_DIR/../lib
IMAGE_CONFIG=${IMAGE_CONFIG:-$SCRIPT_DIR/../../config/image.conf}
readonly SHARED_FILE=boot.der

# shellcheck source=github-release.sh
source "$SCRIPT_DIR/github-release.sh"

remove_stale_files() {
    local tag=$1 release=$2 prefix=$3 assets name
    assets=$(release_assets "$tag")
    while IFS= read -r name; do
        name=${name#*  }
        [[ $name == "$prefix"* ]] || continue
        [ -e "$release/$name" ] || gh release delete-asset "$tag" "$name" --yes
    done <<< "$assets"
}

main() {
    local tag=${1:?usage: upload-release.sh <tag> <release-dir> <variant> <first-variant>} release=${2:?} file
    export VARIANT=${3:?}
    local first_variant=${4:?}
    local -a files=()
    # shellcheck source=../lib/image-identity.sh
    source "$LIB_DIR/image-identity.sh"
    require_draft "$tag"
    [ -s "$release/SHA256SUMS" ] || fatal "$release holds no SHA256SUMS: stage the release first"
    (cd "$release" && sha256sum --check --quiet SHA256SUMS) || fatal "$release does not match its manifest"
    cp "$release/SHA256SUMS" "$release/SHA256SUMS.$VARIANT"

    for file in "$release"/*; do
        case $(basename "$file") in
            SHA256SUMS) ;;
            "$SHARED_FILE") [ "$VARIANT" != "$first_variant" ] || files+=("$file") ;;
            *) files+=("$file") ;;
        esac
    done
    remove_stale_files "$tag" "$release" "${IMAGE_NAME}-${VARIANT}_"
    gh release upload "$tag" "${files[@]}" --clobber
    (cd "$release" && sha256sum -- "${files[@]##*/}") > "$release/.uploaded"
    require_uploaded "$tag" "$release/.uploaded"
    rm "$release/.uploaded" "$release/SHA256SUMS.$VARIANT"
}

main "$@"
