#!/usr/bin/env bash
# Checks the recipes without running any: the operator recipes of all features must parse together as the
# one justfile `myosc` builds from them, and no recipe may splice an argument into its shell text, where a
# value with a quote or a semicolon would run as a command. Arguments are passed as "$1" or "$@" instead.
#
# Usage: check-recipes.sh [config-dir]   (default: config)

set -euo pipefail

CONFIG=${1:-config}
readonly CONFIG
failures=0
combined=

fail() {
    echo "check: $*" >&2
    failures=$((failures + 1))
}

# spliced_arguments <justfile>: lines of recipe bodies that interpolate a parameter of their recipe.
spliced_arguments() {
    awk '
        /^[a-zA-Z_@\[]/ || /^$/ { delete parameters }
        /^@?[a-zA-Z_][a-zA-Z0-9_-]*( [^:]*)?:/ {
            header = $0; sub(/:.*/, "", header)
            count = split(header, words, " ")
            for (i = 2; i <= count; i++) { name = words[i]; gsub(/^[*+$]+/, "", name); sub(/=.*/, "", name); parameters[name] = 1 }
            next
        }
        /^[ \t]/ { for (name in parameters) if (index($0, "{{" name "}}") || index($0, "{{ " name " }}")) print FILENAME ": " $0 }
    ' "$1"
}

main() {
    local module spliced
    combined=$(mktemp --suffix=.just)
    trap 'rm -f "$combined"' EXIT
    printf 'set positional-arguments\n\ndefault:\n    @true\n\n' > "$combined"
    for module in "$CONFIG"/features/*/rootfs/usr/share/myosc/just/*.just; do
        printf 'import "%s"\n' "$(realpath "$module")" >> "$combined"
    done
    just --justfile "$combined" --summary > /dev/null || fail "the operator recipes do not parse together"
    for module in "$CONFIG"/features/*/rootfs/usr/share/myosc/just/*.just justfile; do
        spliced=$(spliced_arguments "$module")
        [ -z "$spliced" ] || fail "an argument is spliced into shell text, pass it as \"\$1\": $spliced"
    done
    [ "$failures" -eq 0 ]
}

main "$@"
