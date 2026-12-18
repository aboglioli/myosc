#!/usr/bin/env bash
# Tests that a difference is an answer, not a failure, and that a comparison that cannot be made fails.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/factory" "$WORK/etc"
echo default > "$WORK/factory/same"
echo default > "$WORK/etc/same"
echo default > "$WORK/factory/changed"
echo local > "$WORK/etc/changed"
echo local > "$WORK/etc/added"
export FACTORY_ETC=$WORK/factory ETC=$WORK/etc
DIFF=config/features/base/rootfs/usr/libexec/myosc/etc-diff

fail() { echo "FAIL: $*" >&2; exit 1; }

output=$("$DIFF" changed) || fail "a changed file is reported as a failure"
[[ $output == *"-default"*"+local"* ]] || fail "the change is not shown: $output"
output=$("$DIFF" /etc/changed) || fail "the /etc/ prefix is not accepted"
[[ $output == *"+local"* ]] || fail "the /etc/ prefix selects another file"
[ -z "$("$DIFF" same)" ] || fail "an unchanged file shows a difference"

output=$("$DIFF") || fail "differences in the tree are reported as a failure"
[[ $output == *changed* && $output == *added* && $output != *same* ]] || fail "the tree comparison is wrong: $output"

if "$DIFF" missing > /dev/null 2>&1; then fail "a file that is in neither tree compares"; fi
if "$DIFF" one two > /dev/null 2>&1; then fail "two paths were accepted"; fi

echo "etc-diff: ok"
