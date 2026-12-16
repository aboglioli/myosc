#!/usr/bin/env bash
# Compression levels are small integers, but validation must not use overflowing arithmetic.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source scripts/lib/build-profile.sh

for level in {1..22}; do
    [ "$(zstd_level "$level" 3 1)" = "$level" ] || { echo "FAIL: valid level $level"; exit 1; }
done
[ "$(zstd_level 03 3 1)" = 3 ] || { echo 'FAIL: a padded level was not canonicalized'; exit 1; }
[ "$(zstd_level '' 3 1)" = 3 ] || { echo 'FAIL: release default'; exit 1; }
BUILD_MODE=dev
[ "$(zstd_level '' 3 1)" = 1 ] || { echo 'FAIL: dev default'; exit 1; }

for level in 0 23 -1 1.5 nope 9999999999999999999999999 00000000000000000000000023; do
    if output=$(zstd_level "$level" 3 1 2>&1); then
        echo "FAIL: accepted invalid level $level" >&2
        exit 1
    fi
    [[ $output == *"Invalid zstd level"* ]] || { echo "FAIL: wrong error for $level: $output" >&2; exit 1; }
done

echo 'build-profile: ok'
