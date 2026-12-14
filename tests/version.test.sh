#!/usr/bin/env bash
# Tests which image versions are accepted.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

# shellcheck source=scripts/lib/version.sh
source scripts/lib/version.sh

assert_accepted() {
    validate_version "$1" 2> /dev/null || { echo "FAIL: '$1' should be accepted" >&2; exit 1; }
}

assert_rejected() {
    if validate_version "$1" 2> /dev/null; then
        echo "FAIL: '$1' should be rejected" >&2
        exit 1
    fi
}

assert_accepted 2026.12.13.01
assert_accepted 2026.12.13.01-rc.1
assert_accepted 2026.12.13.01-beta.1
assert_rejected dev
assert_rejected v2026.12.13.01
assert_rejected 2026.12.13
assert_rejected 2026.12.13.01-alpha.1
assert_rejected 2026.12.13.01-rc.12345
assert_rejected '2026.12.13.01/../x'
assert_rejected '2026.12.13.01;x'
is_prerelease_version 2026.12.13.01-rc.1 || { echo "FAIL: rc is a prerelease" >&2; exit 1; }
! is_prerelease_version 2026.12.13.01 || { echo "FAIL: a plain version is not a prerelease" >&2; exit 1; }
echo "version: ok"
