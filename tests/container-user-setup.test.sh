#!/usr/bin/env bash
# Tests that an account gets enough subordinate IDs for nested rootless containers without touching the
# ranges it or anyone else already has, and a private state directory that is never taken from another account.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
SETUP=$WORK/container-user-setup
cp config/features/containers/rootfs/usr/libexec/myosc/container-user-setup "$SETUP"
cp config/features/base/rootfs/usr/libexec/myosc/{user-guard,data-mount.sh} "$WORK/"
mkdir -p "$WORK/bin" "$WORK/users" "$WORK/graphs"
export GRAPHROOT_DIR=$WORK/graphs ROOT=$WORK
mkdir "$ROOT/etc"
printf '%032d\n' 1 > "$ROOT/etc/machine-id"

cat > "$WORK/bin/getent" << 'STUB'
#!/usr/bin/env bash
if [ "$1" = -s ]; then
    shift 2
    [ "$2" != jane ] || exit 2
fi
case $2 in
    jane) echo 'jane:x:60001:60001::/home/jane:/bin/bash' ;;
    alice) echo "alice:x:1000:1000::/home/alice:/bin/bash" ;;
    bob) echo "bob:x:1001:1001::/home/bob:/bin/bash" ;;
    daemon) echo "daemon:x:2:2::/:/usr/sbin/nologin" ;;
    *) exit 2 ;;
esac
STUB
cat > "$WORK/bin/homectl" <<'STUB'
#!/bin/sh
echo '{"userName":"jane","storage":"luks"}'
STUB
cat > "$WORK/bin/usermod" << 'STUB'
#!/usr/bin/env bash
# usermod [--add-subuids A-B] [--add-subgids A-B] <name>: appends the ranges like the real tool.
name=${*: -1}
while [ "$#" -gt 1 ]; do
    range=$2
    case $1 in
        --add-subuids) echo "$name:${range%-*}:$((${range#*-} - ${range%-*} + 1))" >> "$SUBUID_FILE" ;;
        --add-subgids) echo "$name:${range%-*}:$((${range#*-} - ${range%-*} + 1))" >> "$SUBGID_FILE" ;;
    esac
    shift 2
done
STUB
cat > "$WORK/bin/mountpoint" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_NO_SRV:-}" ]
STUB
cat > "$WORK/bin/findmnt" << 'STUB'
#!/usr/bin/env bash
echo "/dev/mapper/data[$3] btrfs"
STUB
cat > "$WORK/bin/install" << 'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
mkdir --mode=0700 "${*: -1}"
STUB
cat > "$WORK/bin/stat" << 'STUB'
#!/usr/bin/env bash
case $1 in
    --format=%a) echo 755; exit ;;
    --format=%g:%a) echo "${STUB_GROUP_MODE:-1000:700}"; exit ;;
esac
case ${*: -1} in
    "$USERS_DIR"|"$GRAPHROOT_DIR") echo "${STUB_PARENT_OWNER:-0}" ;;
    *) cat "${*: -1}.owner" 2> /dev/null || echo 1000 ;;
esac
STUB
cat > "$WORK/bin/loginctl" << 'STUB'
#!/usr/bin/env bash
echo "loginctl $*" >> "$STUB_LOG"
STUB
cat > "$WORK/bin/restorecon" << 'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$WORK"/bin/*
export PATH=$WORK/bin:$PATH SUBUID_FILE=$WORK/subuid SUBGID_FILE=$WORK/subgid USERS_DIR=$WORK/users LOCK_FILE=$WORK/lock STUB_LOG=$WORK/log

fail() { echo "FAIL: $*" >&2; exit 1; }

refused() {
    local expected=$1 output
    shift
    if output=$(env "$@" 2>&1); then fail "expected a refusal containing '$expected'"; fi
    [[ $output == *"$expected"* ]] || fail "expected '$expected', got: $output"
}

total() {
    awk -F: -v name="$2" '$1 == name { sum += $3 } END { print sum + 0 }' "$1"
}

overlaps() {
    sort -t: -k2,2n "$1" | awk -F: '$2 < end { found = 1 } { end = $2 + $3 } END { exit !found }'
}

printf 'alice:524288:65536\nbob:589824:65536\n' > "$WORK/subuid"
printf 'alice:524288:65536\nbob:589824:65536\n' > "$WORK/subgid"
: > "$WORK/log"
"$SETUP" alice > /dev/null
[ "$(total "$WORK/subuid" alice)" -eq 1000000 ] || fail "alice has $(total "$WORK/subuid" alice) subordinate user IDs"
[ "$(total "$WORK/subgid" alice)" -eq 1000000 ] || fail "alice has $(total "$WORK/subgid" alice) subordinate group IDs"
[ "$(head -n 2 "$WORK/subuid")" = "$(printf 'alice:524288:65536\nbob:589824:65536')" ] || fail "an existing range was changed"
! overlaps "$WORK/subuid" || fail "the new user ID range overlaps another"
! overlaps "$WORK/subgid" || fail "the new group ID range overlaps another"
[ -d "$WORK/users/1000" ] || fail "the state directory was not created"
grep --quiet -- "--mode=0700 --owner=1000 --group=1000" "$WORK/log" || fail "the state directory is not private to the account"

before=$(cat "$WORK/subuid" "$WORK/subgid")
"$SETUP" alice > /dev/null
[ "$(cat "$WORK/subuid" "$WORK/subgid")" = "$before" ] || fail "a second run changed the allocation"

"$SETUP" bob --linger > /dev/null
! overlaps "$WORK/subuid" || fail "bob's range overlaps another"
[ "$(total "$WORK/subuid" bob)" -eq 1000000 ] || fail "bob has $(total "$WORK/subuid" bob) subordinate user IDs"
grep --quiet "loginctl enable-linger bob" "$WORK/log" || fail "linger was not enabled when asked"
! grep --quiet "enable-linger alice" "$WORK/log" || fail "linger was enabled without being asked"

refused "is not a regular account" "$SETUP" daemon
refused "no account named" "$SETUP" carol
refused "not a valid user name" "$SETUP" '../x'
refused "unknown option" "$SETUP" alice --force
refused "/srv is not mounted" STUB_NO_SRV=1 "$SETUP" alice
refused "is not owned by root" STUB_PARENT_OWNER=1000 "$SETUP" alice
echo 1001 > "$WORK/users/1000.owner"
refused "belongs to another account" "$SETUP" alice
rm "$WORK/users/1000.owner"
"$SETUP" alice --check > /dev/null
refused 'unexpected group' STUB_GROUP_MODE=1000:755 "$SETUP" alice --check
[ -d "$GRAPHROOT_DIR/1000" ] || fail 'missing optional graphroot'
refused 'linger cannot unlock' "$SETUP" jane --linger
[ ! -e "$GRAPHROOT_DIR/60001" ]
"$SETUP" jane >/dev/null
{ [ -d "$GRAPHROOT_DIR/60001" ] && [ -d "$USERS_DIR/60001" ]; } || fail 'missing homed container state'
[ "$(total "$WORK/subuid" jane)" = 1000000 ]
[ "$(total "$WORK/subgid" jane)" = 1000000 ]
[ ! -e "$USERS_DIR/60001.owner" ]
echo 'someone:524289:30' >> "$WORK/subuid"
refused 'overlapping' "$SETUP" alice --check
sed -i '$d' "$WORK/subuid"
echo "bad line" >> "$WORK/subuid"
refused "expected owner:start:count" "$SETUP" alice
echo "container-user-setup: ok"
