#!/usr/bin/env bash
# Tests that root is locked only after the guard agreed, and under the lock every account change takes.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
cp config/features/base/rootfs/usr/libexec/myosc/{root-lock,account-lock.sh} "$WORK/"
cat > "$WORK/user-guard" << 'STUB'
#!/usr/bin/env bash
echo "guard $*" >> "$STUB_LOG"
flock --nonblock "$ACCOUNT_LOCK" true 2> /dev/null && echo "guard ran without the lock" >> "$STUB_LOG"
[ "${GUARD_REFUSES:-}" != 1 ]
STUB
cat > "$WORK/passwd" << 'STUB'
#!/usr/bin/env bash
echo "passwd $*" >> "$STUB_LOG"
STUB
chmod +x "$WORK/user-guard" "$WORK/passwd"
export PATH=$WORK:$PATH STUB_LOG=$WORK/log ACCOUNT_LOCK=$WORK/lock

fail() { echo "FAIL: $*" >&2; exit 1; }

if GUARD_REFUSES=1 "$WORK/root-lock" > /dev/null 2>&1; then fail "root was locked although the guard refused"; fi
[ "$(cat "$WORK/log")" = "guard can-lock-root" ] || fail "a refused lock did more than ask the guard: $(cat "$WORK/log")"

: > "$WORK/log"
"$WORK/root-lock" > /dev/null
[ "$(cat "$WORK/log")" = $'guard can-lock-root\npasswd -l root' ] || fail "unexpected steps: $(cat "$WORK/log")"

if "$WORK/root-lock" extra > /dev/null 2>&1; then fail "an argument was accepted"; fi

echo "root-lock: ok"
