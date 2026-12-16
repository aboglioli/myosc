#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp config/features/base/rootfs/usr/libexec/myosc/{user-create,user-guard} "$work/"
cat > "$work/getent" <<'STUB'
#!/usr/bin/env bash
[ "$1" = passwd ] || exit 2
exit "${LOOKUP:-0}"
STUB
printf '#!/bin/sh\necho 1000\n' > "$work/id"
for command in passwd useradd; do
    cat > "$work/$command" <<'STUB'
#!/bin/sh
echo "${0##*/} $*" >> "$LOG"
STUB
done
chmod +x "$work"/*
export PATH=$work:$PATH USERS_DIR=$work/users LOG=$work/log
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
echo 'user-create: ok'
