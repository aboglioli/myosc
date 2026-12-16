#!/usr/bin/env bash
# Tests that etc-reset queues safe paths and that the initrd applies them without leaving the upper layer.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

QUEUER=$PWD/config/features/base/rootfs/usr/libexec/myosc/etc-reset
APPLIER=$PWD/config/initrd/rootfs/usr/libexec/myosc/apply-etc-reset
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$WORK/etc/ssh" "$WORK/etc/real" "$WORK/outside"
echo changed > "$WORK/etc/hosts"
echo changed > "$WORK/etc/ssh/sshd_config"
echo precious > "$WORK/outside/file"
ln -s "$WORK/outside" "$WORK/etc/escape"
export LAYERS=$WORK

"$QUEUER" /etc/hosts ssh/sshd_config /etc/unchanged > /dev/null
"$QUEUER" /etc/hosts > /dev/null
[ "$(wc -l < "$WORK/reset.queue")" -eq 2 ] || fail "expected 2 queued paths, got: $(cat "$WORK/reset.queue")"

for bad in /etc/../outside /etc/ssh/../../outside / ''; do
    ! "$QUEUER" "$bad" 2> /dev/null || fail "'$bad' was queued"
done

[ -f "$WORK/etc/hosts" ] || fail "queueing must not touch the upper layer"
"$APPLIER" > /dev/null
[ ! -e "$WORK/etc/hosts" ] || fail "hosts was not reset"
[ ! -e "$WORK/etc/ssh/sshd_config" ] || fail "sshd_config was not reset"
[ ! -e "$WORK/reset.queue" ] || fail "the queue was not consumed"

printf 'escape/file\n../outside/file\n/abs\n' > "$WORK/reset.queue"
"$APPLIER" > /dev/null
[ -f "$WORK/outside/file" ] || fail "a path through a symlink removed a file outside the upper layer"

printf 'escape\n' > "$WORK/reset.queue"
"$APPLIER" > /dev/null
[ -f "$WORK/outside/file" ] || fail "removing a symlink followed it"
[ ! -L "$WORK/etc/escape" ] || fail "the symlink itself was not reset"

mkdir -p "$WORK/etc/locked"
echo changed > "$WORK/etc/locked/file"
echo changed > "$WORK/etc/hosts"
chmod 500 "$WORK/etc/locked"
printf 'locked/file\nhosts\n' > "$WORK/reset.queue"
"$APPLIER" > /dev/null 2>&1 || fail "a failed removal must not fail the boot"
chmod 700 "$WORK/etc/locked"
[ ! -e "$WORK/etc/hosts" ] || fail "a failed removal stopped the other resets"
[ "$(cat "$WORK/reset.queue")" = locked/file ] || fail "a path that could not be removed must stay queued"
"$APPLIER" > /dev/null
{ [ ! -e "$WORK/etc/locked/file" ] && [ ! -e "$WORK/reset.queue" ]; } || fail "the kept path was not reset at the next attempt"

LISTER=$PWD/config/features/base/rootfs/usr/libexec/myosc/etc-list
rm -rf "${WORK:?}/etc" "${WORK:?}/factory"
mkdir -p "$WORK/etc/ssh" "$WORK/factory/ssh"
echo default > "$WORK/factory/hosts"
echo default > "$WORK/factory/ssh/sshd_config"
ln -s target "$WORK/factory/link"
echo mine > "$WORK/etc/hosts"
echo default > "$WORK/etc/ssh/sshd_config"
echo mine > "$WORK/etc/machine-id"
ln -s elsewhere "$WORK/etc/link"
listing=$(FACTORY=$WORK/factory "$LISTER")
expected=$(printf '%-8s %s\n' changed hosts changed link local machine-id same ssh/sshd_config)
[ "$listing" = "$expected" ] || fail "etc-list reported: $listing"
echo "etc-reset: ok"
