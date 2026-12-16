#!/usr/bin/env bash
# Tests the order in which the data partition is opened: bootstrap key, then TPM2, both without a prompt,
# and a prompt only when both failed.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
UNLOCK=config/initrd/rootfs/usr/libexec/myosc/unlock-data

cat > "$WORK/attach" << 'STUB'
#!/usr/bin/env bash
# attach <name> <device> <key> <options>: succeeds for the way named in STUB_OPENS.
key=$4 options=$5
echo "$options" >> "$STUB_LOG"
case $options in
    *headless=yes*) ;;
    *) [ "$STUB_OPENS" = prompt ]; exit ;;
esac
case $options in
    *tpm2-device=auto*) [ "$STUB_OPENS" = tpm ] ;;
    *) [ "$key" != - ] && [ "$STUB_OPENS" = bootstrap ] ;;
esac
STUB
cat > "$WORK/find" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_NO_PARTITION:-}" ] || exit 1
echo /dev/fake2
STUB
chmod +x "$WORK/attach" "$WORK/find"
echo key > "$WORK/data.key"
export CRYPTSETUP_ATTACH=$WORK/attach FIND_DATA_PARTITION=$WORK/find BOOTSTRAP_KEY=$WORK/data.key STUB_LOG=$WORK/log

attempts() {
    : > "$WORK/log"
    STUB_OPENS=$1 "$UNLOCK" > /dev/null 2>&1 || true
    wc -l < "$WORK/log"
}

assert_equal() {
    [ "$1" = "$2" ] || { echo "FAIL $3: expected '$1', got '$2'" >&2; exit 1; }
}

assert_equal 1 "$(attempts bootstrap)" "the bootstrap key is tried first"
assert_equal 2 "$(attempts tpm)" "the TPM2 slot is tried second"
assert_equal 3 "$(attempts prompt)" "the prompt comes last"
[ "$(grep --count 'headless=yes' "$WORK/log")" -eq 2 ] || { echo "FAIL: an unattended attempt could prompt" >&2; exit 1; }
[[ $(tail -n 1 "$WORK/log") != *headless* ]] || { echo "FAIL: the last attempt must be able to prompt" >&2; exit 1; }
STUB_OPENS=tpm "$UNLOCK" > /dev/null
if STUB_OPENS=nothing "$UNLOCK" > /dev/null 2>&1; then echo "FAIL: nothing opened, yet the unlock succeeded" >&2; exit 1; fi

: > "$WORK/log"
if STUB_NO_PARTITION=1 STUB_OPENS=bootstrap "$UNLOCK" > /dev/null 2>&1; then echo "FAIL: unlocked without a data partition" >&2; exit 1; fi
[ ! -s "$WORK/log" ] || { echo "FAIL: an unlock was attempted without a data partition" >&2; exit 1; }
rm "$WORK/data.key"
assert_equal 1 "$(attempts tpm)" "a missing bootstrap key is skipped"
echo "unlock-data: ok"
