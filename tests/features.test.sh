#!/usr/bin/env bash
# Tests scripts/lib/features.sh and scripts/lib/entry-list.sh against a throwaway features directory.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

FEATURES_DIR=$(mktemp -d)
trap 'rm -rf "$FEATURES_DIR"' EXIT
mkdir -p "$FEATURES_DIR"/{base,alpha,beta}
printf 'one two # three\nfour\n' > "$FEATURES_DIR/base/packages.txt"
printf 'five\n' > "$FEATURES_DIR/alpha/packages.txt"

# shellcheck source=scripts/lib/features.sh
source scripts/lib/features.sh
# shellcheck source=scripts/lib/entry-list.sh
source scripts/lib/entry-list.sh

assert_equal() {
    [ "$1" = "$2" ] || { echo "FAIL $3: expected '$1', got '$2'" >&2; exit 1; }
}

assert_equal "base alpha" "$(selected_features alpha | tr '\n' ' ' | sed 's/ $//')" "base comes first"
assert_equal "base alpha" "$(selected_features alpha base alpha | tr '\n' ' ' | sed 's/ $//')" "duplicates and base are ignored"
assert_equal "$FEATURES_DIR/base/packages.txt $FEATURES_DIR/alpha/packages.txt" "$(feature_files packages.txt alpha beta | tr '\n' ' ' | sed 's/ $//')" "only existing files are listed"
assert_equal "one two four five" "$(list_entries "$FEATURES_DIR/base/packages.txt" "$FEATURES_DIR/alpha/packages.txt" | tr '\n' ' ' | sed 's/ $//')" "comments are dropped"
assert_equal "" "$(selected_features missing 2>/dev/null || true)" "an unknown feature fails"
if (feature_files packages.txt missing) > /dev/null 2>&1; then
    echo "FAIL unknown feature: feature_files must fail" >&2
    exit 1
fi
for unsafe in ../alpha alpha/ 'alpha beta' Alpha .; do
    if (selected_features "$unsafe") > /dev/null 2>&1; then
        echo "FAIL: '$unsafe' was accepted as a feature name" >&2
        exit 1
    fi
done
mkdir -p "$FEATURES_DIR/gamma"
echo alpha > "$FEATURES_DIR/gamma/conflicts.txt"
if (selected_features gamma alpha) > /dev/null 2>&1; then
    echo "FAIL: conflicting features were combined" >&2
    exit 1
fi
assert_equal "base gamma" "$(selected_features gamma | tr '\n' ' ' | sed 's/ $//')" "a feature with a conflict stands alone"
echo "features: ok"
