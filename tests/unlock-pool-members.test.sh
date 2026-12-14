#!/usr/bin/env bash
# Tests pool member discovery: unique mapper names per container, foreign pools closed, no double open.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SCRIPT=$PWD/config/initrd/rootfs/usr/libexec/myosc/unlock-pool-members
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$WORK/bin" "$WORK/mapper" "$WORK/sys" "$WORK/openable"
export WORK MAPPER_DIR=$WORK/mapper SYS_BLOCK=$WORK/sys WAIT_SECONDS=0 PASSPHRASE_ATTEMPTS=1
export BOOTSTRAP_KEY=$WORK/key CRYPTSETUP_ATTACH=$WORK/bin/attach ASK_PASSWORD=$WORK/bin/ask
export PATH=$WORK/bin:$PATH
: > "$WORK/key"

printf 'POOL' > "$MAPPER_DIR/data"
printf 'POOL' > "$WORK/openable/sdb1"
printf 'POOL' > "$WORK/openable/sdc1"
printf 'FOREIGN' > "$WORK/openable/sdd1"

cat > "$WORK/bin/lsblk" <<'STUB'
#!/usr/bin/env bash
if [[ ${*: -1} == "$MAPPER_DIR"/* ]]; then
    cat "${*: -1}"
    exit 0
fi
cat "$WORK/lsblk.out"
STUB
cat > "$WORK/bin/attach" <<'STUB'
#!/usr/bin/env bash
name=$2 device=$3
[ ! -e "$MAPPER_DIR/$name" ] || exit 1
[ -e "$WORK/openable/${device##*/}" ] || exit 1
cp "$WORK/openable/${device##*/}" "$MAPPER_DIR/$name"
STUB
cat > "$WORK/bin/cryptsetup" <<'STUB'
#!/usr/bin/env bash
[ "$1" = close ] && rm -f "$MAPPER_DIR/$2"
exit 0
STUB
cat > "$WORK/bin/btrfs" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "device ready" ] || exit 0
[ -e "$MAPPER_DIR/data-1-aaaaaaaa" ] && [ -e "$MAPPER_DIR/data-2-cccccccc" ]
STUB
printf '#!/usr/bin/env bash\nexit 1\n' > "$WORK/bin/ask"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/bin/udevadm"
chmod +x "$WORK"/bin/*

cat > "$WORK/lsblk.out" <<'FIXTURE'
/dev/sdd1 crypto_LUKS data-1 bbbbbbbb-0000-0000-0000-000000000000
/dev/sdb1 crypto_LUKS data-1 aaaaaaaa-0000-0000-0000-000000000000
/dev/sdc1 crypto_LUKS data-2 cccccccc-0000-0000-0000-000000000000
/dev/sde1 crypto_LUKS other-1 eeeeeeee-0000-0000-0000-000000000000
/dev/sdf1 ext4 data-3 ffffffff-0000-0000-0000-000000000000
FIXTURE

"$SCRIPT" > "$WORK/out" || { cat "$WORK/out"; fail "pool with a duplicated label did not assemble"; }

[ -e "$MAPPER_DIR/data-1-aaaaaaaa" ] || fail "real data-1 member was not kept"
[ -e "$MAPPER_DIR/data-2-cccccccc" ] || fail "data-2 member was not opened"
[ ! -e "$MAPPER_DIR/data-1-bbbbbbbb" ] || fail "foreign disk with the same label stayed open"
[ ! -e "$MAPPER_DIR/other-1-eeeeeeee" ] || fail "a container without a data-N label was opened"

mkdir -p "$SYS_BLOCK/sdb1/holders"
touch "$SYS_BLOCK/sdb1/holders/dm-9"
rm -f "$MAPPER_DIR"/data-*
"$SCRIPT" > /dev/null || true
[ ! -e "$MAPPER_DIR/data-1-aaaaaaaa" ] || fail "a container already backing a mapping was opened again"

echo "ok"
