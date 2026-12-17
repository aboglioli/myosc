#!/usr/bin/env bash
# Tests that an update only takes a newer version, never passes options through to sysupdate, checks the
# ESP before anything is written and releases a pinned boot entry only when a newer version was installed.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/libexec"
cp config/features/base/rootfs/usr/libexec/myosc/update "$WORK/libexec/update"
cat > "$WORK/libexec/esp-check" << 'STUB'
#!/usr/bin/env bash
echo esp-check >> "$STUB_LOG"
[ -z "${STUB_ESP_FAILS:-}" ]
STUB
cat > "$WORK/libexec/sysupdate" << 'STUB'
#!/usr/bin/env bash
echo "sysupdate $*" >> "$STUB_LOG"
case $1 in
    list)
        [ -z "${STUB_FEED_FAILS:-}" ] || exit 1
        echo "{\"current\":\"$(cat "$STUB_INSTALLED")\",\"all\":[]}"
        ;;
    vacuum)
        [ -z "${STUB_VACUUM_FAILS:-}" ] || exit 1
        [ -z "${STUB_PARTIAL:-}" ] || echo 2026.12.10.01 > "$STUB_INSTALLED"
        ;;
    update)
        [ -z "${STUB_UPDATE_FAILS:-}" ] || exit 1
        [ -z "${STUB_AVAILABLE:-}" ] || echo "$STUB_AVAILABLE" > "$STUB_INSTALLED"
        ;;
esac
STUB
cat > "$WORK/bin/bootctl" << 'STUB'
#!/usr/bin/env bash
echo "bootctl $*" >> "$STUB_LOG"
[ -z "${STUB_BOOTCTL_FAILS:-}" ]
STUB
chmod +x "$WORK"/bin/* "$WORK"/libexec/*
printf 'IMAGE_VERSION=2026.12.10.01\n' > "$WORK/os-release"
export PATH=$WORK/bin:$PATH OS_RELEASE=$WORK/os-release STUB_LOG=$WORK/log STUB_INSTALLED=$WORK/installed

reset() {
    : > "$WORK/log"
    echo 2026.12.10.01 > "$WORK/installed"
}

assert_refused() {
    local expected=$1 output
    shift
    reset
    if output=$(env "$@" 2>&1); then
        echo "FAIL: expected a refusal containing '$expected'" >&2
        exit 1
    fi
    [[ $output == *"$expected"* ]] || { echo "FAIL: expected '$expected', got: $output" >&2; exit 1; }
}

assert_log() {
    grep --quiet --line-regexp --fixed-strings "$1" "$WORK/log" || { echo "FAIL: expected the call '$1', got: $(cat "$WORK/log")" >&2; exit 1; }
}

assert_no_log() {
    ! grep --quiet --fixed-strings "$1" "$WORK/log" || { echo "FAIL: unexpected call '$1'" >&2; exit 1; }
}

UPDATE=$WORK/libexec/update

assert_refused "is not a version" "$UPDATE" --verify=no
assert_no_log sysupdate
assert_refused "usage" "$UPDATE" 2026.12.11.01 --verify=no
assert_refused "is not newer" "$UPDATE" 2026.12.09.01
assert_refused "is not newer" "$UPDATE" 2026.12.10.01
assert_no_log sysupdate
assert_refused "" STUB_ESP_FAILS=1 "$UPDATE"
assert_no_log sysupdate
assert_refused "update feed" STUB_FEED_FAILS=1 "$UPDATE"
assert_no_log "sysupdate update"
assert_refused "" STUB_UPDATE_FAILS=1 STUB_AVAILABLE=2026.12.11.01 "$UPDATE"
assert_no_log bootctl

reset
output=$("$UPDATE" "")
[[ $output == *"No newer version"* ]] || { echo "FAIL: an update without a newer version must say so" >&2; exit 1; }
assert_log "sysupdate update"
assert_no_log bootctl

reset
output=$(STUB_AVAILABLE=2026.12.11.01 "$UPDATE")
[[ $output == *"Reboot to run 2026.12.11.01"* ]] || { echo "FAIL: a newer version was not announced" >&2; exit 1; }
assert_log "bootctl set-default "
[ "$(head -n 1 "$WORK/log")" = esp-check ] || { echo "FAIL: the ESP was not checked first" >&2; exit 1; }

reset
STUB_AVAILABLE=2026.12.12.01 "$UPDATE" 2026.12.12.01 > /dev/null
assert_log "sysupdate update 2026.12.12.01"

# An interrupted update is listed as the newest installed version until its remains are removed.
reset
echo 2026.12.11.01 > "$WORK/installed"
output=$(STUB_PARTIAL=1 STUB_AVAILABLE=2026.12.11.01 "$UPDATE")
[[ $output == *"Reboot to run 2026.12.11.01"* ]] || { echo "FAIL: an interrupted update was not retried" >&2; exit 1; }
assert_refused "interrupted update" STUB_VACUUM_FAILS=1 "$UPDATE"
assert_no_log "sysupdate update"

assert_refused "rollback unpin" STUB_AVAILABLE=2026.12.11.01 STUB_BOOTCTL_FAILS=1 "$UPDATE"
echo "update: ok"
