#!/usr/bin/env bash
# Checks the configuration without building: every feature holds only files the build understands,
# its package lists and kernel-module recipe are well formed, every variant names features that exist, and every
# {{PLACEHOLDER}} in an overlay is one the build fills in, and no two features ship different contents for
# the same path.
#
# Usage: check-features.sh [config-dir]   (default: config)

set -euo pipefail

LIB_DIR=$(dirname "${BASH_SOURCE[0]}")/lib

CONFIG=${1:-config}
IMAGE_CONFIG=$CONFIG/image.conf
FEATURES_DIR=$CONFIG/features

# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/features.sh
source "$LIB_DIR/features.sh"
# shellcheck source=lib/entry-list.sh
source "$LIB_DIR/entry-list.sh"

readonly KNOWN_FILES=(packages.txt packages.verify packages.remove rootfs kernel-module.sh cmdline.txt)
readonly KNOWN_PLACEHOLDERS=(IMAGE_NAME VARIANT IMAGE_ARCH RELEASE_URL FEDORA_RELEASE VERSION)

failures=0

fail() {
    echo "check: $*" >&2
    failures=$((failures + 1))
}

check_known_files() {
    local feature=$1 path name
    for path in "$FEATURES_DIR/$feature"/*; do
        name=$(basename "$path")
        [[ " ${KNOWN_FILES[*]} " == *" $name "* ]] || fail "$feature: unknown file '$name'"
    done
}

check_packages() {
    local feature=$1
    [ -e "$FEATURES_DIR/$feature/packages.txt" ] || return 0
    [ -n "$(list_entries "$FEATURES_DIR/$feature/packages.txt")" ] || fail "$feature: packages.txt is empty"
}

check_kernel_module() {
    local feature=$1 recipe
    recipe=$FEATURES_DIR/$feature/kernel-module.sh
    [ -e "$recipe" ] || return 0
    grep -q '^build_module()' "$recipe" || fail "$feature: kernel-module.sh does not define build_module"
    [ -e "$FEATURES_DIR/$feature/packages.txt" ] || fail "$feature: a kernel module needs packages.txt to install the built RPMs"
}

check_placeholders() {
    local feature=$1 placeholder
    [ -d "$FEATURES_DIR/$feature/rootfs" ] || return 0
    while IFS= read -r placeholder; do
        [[ " ${KNOWN_PLACEHOLDERS[*]} " == *" $placeholder "* ]] || fail "$feature: unknown placeholder {{$placeholder}}"
    done < <(grep -rhoI '{{[A-Z_]*}}' "$FEATURES_DIR/$feature/rootfs" | tr -d '{}' | sort -u)
}

check_overlay_collisions() {
    local feature other path relative
    for feature in $(find "$FEATURES_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort); do
        [ -d "$FEATURES_DIR/$feature/rootfs" ] || continue
        while IFS= read -r path; do
            relative=${path#"$FEATURES_DIR/$feature/rootfs/"}
            for other in $(find "$FEATURES_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort); do
                [[ $other > $feature ]] || continue
                [ -f "$FEATURES_DIR/$other/rootfs/$relative" ] || continue
                cmp --quiet "$path" "$FEATURES_DIR/$other/rootfs/$relative" \
                    || fail "$feature and $other ship different versions of /$relative"
            done
        done < <(find "$FEATURES_DIR/$feature/rootfs" -type f)
    done
}

check_variants() {
    local variant name features feature
    [ -f "$CONFIG/variants/$DEFAULT_VARIANT.conf" ] || fail "DEFAULT_VARIANT '$DEFAULT_VARIANT' has no file in $CONFIG/variants"
    for variant in "$CONFIG"/variants/*.conf; do
        name=$(basename "$variant" .conf)
        [[ $name =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] || fail "variant '$name' is not lowercase words joined by hyphens"
        [ "$name" != custom ] || fail "variant 'custom' is reserved for local builds"
        features=$(variant_features "$CONFIG/variants" "$name") || { fail "variant '$name' cannot be read"; continue; }
        for feature in $features; do
            [ -d "$FEATURES_DIR/$feature" ] || fail "variant '$name' names '$feature', which does not exist"
        done
    done
}

main() {
    local feature variant
    local -a defaults
    for feature in $(find "$FEATURES_DIR" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort); do
        check_known_files "$feature"
        check_packages "$feature"
        check_kernel_module "$feature"
        check_placeholders "$feature"
    done
    check_overlay_collisions
    check_variants
    [ "$failures" -eq 0 ] || return 1
    for variant in "$CONFIG"/variants/*.conf; do
        read -ra defaults <<< "$(variant_features "$CONFIG/variants" "$(basename "$variant" .conf)")"
        printf '%s: ' "$(basename "$variant" .conf)"
        selected_features "${defaults[@]}" | tr '\n' ' '
        echo
    done
    echo "ok"
}

main
