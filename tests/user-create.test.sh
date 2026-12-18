#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp config/features/base/rootfs/usr/libexec/myosc/{user-create,user-guard,data-mount.sh,account-lock.sh} "$work/"
cat > "$work/getent" <<'STUB'
#!/usr/bin/env bash
if [ "$1 $2" = 'group wheel' ]; then echo wheel:x:10:; exit 0; fi
[ "$1" = passwd ] || exit 2
exit "${LOOKUP:-0}"
STUB
cat > "$work/homectl" <<'STUB'
#!/bin/sh
case $1 in
    list) echo "${HOMES:-[]}" ;;
    create) echo "$*" >> "$LOG" ;;
    *) exit 1 ;;
esac
STUB
# shellcheck disable=SC2016
printf '#!/bin/sh\necho "${FAKE_UID:-1000}"\n' > "$work/id"
printf '#!/bin/sh\nexit 0\n' > "$work/authselect"
cat > "$work/findmnt" <<'STUB'
#!/bin/sh
echo "/dev/mapper/data[$3] btrfs"
STUB
export SUBUID_FILE=$work/subuid SUBGID_FILE=$work/subgid
touch "$SUBUID_FILE" "$SUBGID_FILE"
printf '#!/bin/sh\necho 6000000000\n' > "$work/df"
cat > "$work/grep" <<'STUB'
#!/bin/bash
if [ "${*: -1}" = /etc/pam.d/system-auth ]; then exit 0; fi
exec /usr/bin/grep "$@"
STUB
for command in passwd useradd; do
    cat > "$work/$command" <<'STUB'
#!/bin/sh
echo "${0##*/} $*" >> "$LOG"
STUB
done
chmod +x "$work"/*
export PATH=$work:$PATH USERS_DIR=$work/users GRAPHROOT_DIR=$work/graphs ACCOUNT_LOCK=$work/lock LOG=$work/log
for lookup in 0 1 3; do
    if LOOKUP=$lookup "$work/user-create" alice >/dev/null 2>&1; then exit 1; fi
    [ ! -e "$LOG" ]
done
mkdir -p "$USERS_DIR/1000"
if LOOKUP=2 "$work/user-create" alice >/dev/null 2>&1; then exit 1; fi
! grep -q '^passwd ' "$LOG" || exit 1
rmdir "$USERS_DIR/1000"
LOOKUP=2 "$work/user-create" alice user >/dev/null
grep -qx 'useradd --create-home alice' "$LOG"
grep -qx 'passwd alice' "$LOG"
mkdir -p "$GRAPHROOT_DIR/60001"
LOOKUP=2 FAKE_UID=60002 "$work/user-create" alice admin homed >/dev/null
grep -q 'create alice --uid=60002 .*--member-of=wheel .*--storage=luks --disk-size=2000000000 .*--auto-resize-mode=grow' "$LOG"
[ "$(grep -c '^passwd ' "$LOG")" = 1 ]
if LOOKUP=2 HOMES='[{"name":"alice"}]' "$work/user-create" alice user >/dev/null 2>&1; then exit 1; fi
[ "$(grep -c '^useradd --create-home alice' "$LOG")" = 1 ]
echo 'alice:3000000:1000000' >> "$SUBUID_FILE"
if LOOKUP=2 "$work/user-create" alice user >/dev/null 2>&1; then exit 1; fi
[ "$(grep -c '^useradd --create-home alice' "$LOG")" = 1 ]
echo 'user-create: ok'
