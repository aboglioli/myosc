# Features: a directory under config/features holds everything one capability adds to the image.
#
#   packages.txt       packages to install
#   packages.remove    packages removed after the install, with their now-unused dependencies
#   packages.verify    packages that must (or, with a leading !, must not) be installed afterwards
#   rootfs/            files copied onto the root
#   kernel-module.sh   recipe for an out-of-tree kernel module
#   cmdline.txt        kernel arguments
#   conflicts.txt      features that cannot be in the same image as this one
#
# Every file is optional. `base` is always part of the image. Source it; do not execute it.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

FEATURES_DIR=${FEATURES_DIR:-/config/features}

# selected_features <feature>...: base first, then the given features, each once. Each must be the name of a
# feature directory, never a path, and no two of them may conflict.
selected_features() {
    local feature other conflicts
    for feature in "$@"; do
        if ! [[ $feature =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
            error "Invalid feature '$feature': lowercase words joined by hyphens"
            return 1
        fi
        if [ ! -d "$FEATURES_DIR/$feature" ] || [ -L "$FEATURES_DIR/$feature" ]; then
            error "Unknown feature '$feature' (see $FEATURES_DIR)"
            return 1
        fi
    done
    for feature in "$@"; do
        [ -f "$FEATURES_DIR/$feature/conflicts.txt" ] || continue
        conflicts=$(sed -e 's/#.*//' "$FEATURES_DIR/$feature/conflicts.txt") || return 1
        for other in $conflicts; do
            if [[ " $* " == *" $other "* ]]; then
                error "Features '$feature' and '$other' cannot be combined"
                return 1
            fi
        done
    done
    printf '%s\n' base "$@" | awk '!seen[$0]++'
}

# feature_files <name> <feature>...: the paths of <name> that the selected features provide.
feature_files() {
    local name=$1 feature path selected
    shift
    selected=$(selected_features "$@") || return 1
    while read -r feature; do
        path=$FEATURES_DIR/$feature/$name
        [ -e "$path" ] && echo "$path"
    done <<< "$selected"
    return 0
}
