# The image version: a calendar version YYYY.MM.DD.NN, optionally with a prerelease suffix beta.N or rc.N.
# The version is part of file names and of the GPT partition labels inside a root image, which hold at most
# 36 characters; the longest label is the verity signature partition. The date must exist in the calendar,
# so versions sort in the order they were cut. Source it; do not execute it.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

readonly GPT_LABEL_LIMIT=36
readonly LONGEST_LABEL_OVERHEAD=16
readonly VERSION_PATTERN='^[0-9]{4}\.[0-9]{2}\.[0-9]{2}\.[0-9]{2}(-(beta|rc)\.[0-9]+)?$'

validate_version() {
    local version=$1
    if ! [[ $version =~ $VERSION_PATTERN ]]; then
        error "Invalid version '$version': expected YYYY.MM.DD.NN or YYYY.MM.DD.NN-beta.N or -rc.N"
        return 1
    fi
    if ! date --utc --date="${version:0:4}-${version:5:2}-${version:8:2}" > /dev/null 2>&1; then
        error "Invalid version '$version': ${version:0:10} is not a calendar date"
        return 1
    fi
    if [ "${#version}" -gt "$((GPT_LABEL_LIMIT - LONGEST_LABEL_OVERHEAD))" ]; then
        error "Version '$version' is too long for a partition label"
        return 1
    fi
}

is_prerelease_version() {
    [[ $1 == *-* ]]
}
