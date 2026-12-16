#!/usr/bin/env bash
# Tests the two ways a script reports a failure: error returns to its caller, fatal ends the script, and
# neither lets the steps after it run.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
LIBRARY=$PWD/scripts/lib/console.sh

# run <script-body>: runs the body in a new shell from another directory; prints its stdout, stderr and status.
run() {
    local status=0
    (cd "$WORK" && bash -c "set -euo pipefail; source '$LIBRARY'; $1") > "$WORK/stdout" 2> "$WORK/stderr" || status=$?
    echo "stdout=$(< "$WORK/stdout") stderr=$(< "$WORK/stderr") status=$status"
}

expect() {
    local expected=$1 actual
    actual=$(run "$2")
    [ "$actual" = "$expected" ] || { echo "FAIL: $2"$'\n'"  expected: $expected"$'\n'"  actual:   $actual" >&2; exit 1; }
}

expect 'stdout= stderr=broken status=1' 'fatal broken; echo later'
expect 'stdout= stderr=broken status=1' 'error broken; echo later'
expect 'stdout= stderr=two words status=1' 'fatal two words'

# error leaves the decision to the caller, also where errexit does not apply.
expect 'stdout=handled stderr=broken status=0' 'check() { error broken; return 1; }; if ! check; then echo handled; fi'
expect 'stdout=handled stderr=broken status=0' 'check() { error broken; return 1; echo unreachable; }; check || echo handled'

# fatal ends the script even where the caller ignores failures.
expect 'stdout= stderr=broken status=1' 'check() { fatal broken; }; if ! check; then echo handled; fi'
expect 'stdout= stderr=broken status=1' 'check() { fatal broken; }; check || echo handled'

# Inside a substitution fatal only ends the substitution; the assignment still fails and stops the script.
# The bodies are expanded by the shell that run starts, not by this one.
# shellcheck disable=SC2016
{
    expect 'stdout= stderr=broken status=1' 'value=$(fatal broken); echo "later $value"'
    expect 'stdout=empty stderr=broken status=0' 'value=$(fatal broken) || echo empty'
}

echo "console: ok"
