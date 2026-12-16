# The image version: a calendar version YYYY.MM.DD.NN, optionally with a prerelease suffix beta.N or rc.N.
# The version is part of file names and of the GPT partition labels of the root slots, which hold at most
# 36 characters; the longest label is the verity signature partition. The date must exist in the calendar,
# so versions sort in the order they were cut. Source it; do not execute it.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

readonly GPT_LABEL_LIMIT=36
readonly LONGEST_LABEL_OVERHEAD=16
readonly VERSION_PATTERN='^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}(-(beta|rc)\.[0-9]+)?$'

validate_version() {
    local version=$1
    [[ $version =~ $VERSION_PATTERN ]] || die "Invalid version '$version': expected YYYY.MM.DD.NN or YYYY.MM.DD.NN-beta.N or -rc.N" || return 1
    date --utc --date="${version:0:4}-${version:5:2}-${version:8:2}" > /dev/null 2>&1 \
        || die "Invalid version '$version': ${version:0:10} is not a calendar date" || return 1
    [ "${#version}" -le "$((GPT_LABEL_LIMIT - LONGEST_LABEL_OVERHEAD))" ] || die "Version '$version' is too long for a partition label" || return 1
}

is_prerelease_version() {
    [[ $1 == *-* ]]
}
