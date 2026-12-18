#!/usr/bin/env bash
# Check both deletion backends and changes while the operator is confirming. No host accounts are used.
set -euo pipefail
shopt -s inherit_errexit
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp config/features/base/rootfs/usr/libexec/myosc/{user-guard,user-forget,data-mount.sh,account-lock.sh} "$work/"
export ACCOUNT_LOCK=$work/lock USERS_DIR=$work/srv GRAPHROOT_DIR=$work/graphs
export LOG=$work/result SEEN=$work/seen PATH=$work:$PATH SUDO_USER=operator
export ROOT=$work
mkdir -p "$USERS_DIR/1000" "$GRAPHROOT_DIR/1000" "$ROOT/etc"
printf '%032d\n' 1 > "$ROOT/etc/machine-id"
cat > "$work/getent" <<'STUB'
#!/bin/bash
if [ "$1" = -s ]; then
    shift 2
    if [ "$2" = jane ] && [ -n "${HOMED:-}" ]; then exit 2; fi
fi
if [ "$1" = group ]; then
    if [ -s "$SEEN" ] && [ -n "${CHANGE:-}" ]; then exit 2; fi
    echo checked >> "$SEEN"
    echo wheel:x:10:operator
elif [ -s "$LOG" ]; then exit 2
elif [ "$2" = jane ] && [ -n "${HOMED:-}" ]; then echo 'jane:x:1000:1000::/:/usr/bin/systemd-home-fallback-shell'
else echo "$2:x:1000:1000::/home/$2:/bin/bash"; fi
STUB
cat > "$work/homectl" <<'STUB'
#!/bin/bash
case $1 in
    inspect) printf '{"userName":"jane","binding":{"%032d":{"storage":"luks","imagePath":"%s"}}}\n' 1 "${IMAGE:-/home/jane.home}" ;;
    remove) echo "homectl $*" >> "$LOG" ;;
    *) exit 1 ;;
esac
STUB
cat > "$work/userdel" <<'STUB'
#!/bin/bash
echo "userdel $*" >> "$LOG"
STUB
cat > "$work/id" <<'STUB'
#!/bin/bash
if [ "$1" = -nG ]; then echo wheel; else echo 1000; fi
STUB
cat > "$work/findmnt" <<'STUB'
#!/bin/bash
[ -z "${MISSING_MOUNT:-}" ] || exit 1
echo "/dev/mapper/data[$3] btrfs"
STUB
printf '#!/bin/sh\nexit 0\n' > "$work/userdbctl"
printf '#!/bin/sh\necho operator P\n' > "$work/passwd"
printf '#!/bin/sh\necho "Account expires: never"\n' > "$work/chage"
chmod +x "$work"/*
run() {
    : > "$SEEN"
    : > "$LOG"
    "$work/user-forget" jane <<< "${ANSWER:-jane}"
}
refused() {
    if run 2>/dev/null; then echo 'unsafe deletion accepted' >&2; exit 1; fi
    [ ! -s "$LOG" ]
}
ANSWER=no refused
CHANGE=yes refused
MISSING_MOUNT=yes refused
touch "$GRAPHROOT_DIR/1000/keep"
refused
rm "$GRAPHROOT_DIR/1000/keep"
run
grep -qx 'userdel --remove jane' "$LOG"
[ ! -d "$GRAPHROOT_DIR/1000" ] && [ ! -d "$USERS_DIR/1000" ]
HOMED=yes IMAGE=/home/other.home refused
HOMED=yes run 2>/dev/null
grep -qx 'homectl remove jane' "$LOG"
echo 'user-forget: ok'
