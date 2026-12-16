#!/usr/bin/env bash
# Tests that the data partition is found by the booted root's disk and never by label.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
FIND=config/initrd/rootfs/usr/libexec/myosc/find-data-partition
VAR_TYPE=4d21b016-b534-45c2-a9fb-5c16e091fd2d
ROOT_HASH=6710b5a92e95d8717bb3d0d8b82bbdb617559b23b5357e9c5c69f168344ab9a9
ROOT_UUID=6710b5a9-2e95-d871-7bb3-d0d8b82bbdb6

cat > "$WORK/bin/lsblk" <<'STUB'
#!/usr/bin/env bash
# Fixture lines: path disk parttype partuuid
case " $* " in
    *" PATH,PARTUUID "*) awk '{ print $1, $4 }' "$FIXTURE" ;;
    *" PATH,PARTTYPE "*) awk -v disk="${*: -1}" '$2 == disk { print $1, $3 }' "$FIXTURE" ;;
    *" PKNAME "*)
        # Without --nodeps, lsblk lists the device mapped on top of a partition before the partition.
        [[ " $* " == *" --nodeps "* ]] || echo "${*: -1}"
        awk -v path="${*: -1}" '$1 == path { print $2 }' "$FIXTURE" ;;
esac
STUB
chmod +x "$WORK/bin/lsblk"
export PATH="$WORK/bin:$PATH" FIXTURE="$WORK/fixture" WAIT_SECONDS=1 COMMAND_LINE_FILE="$WORK/cmdline"
echo "quiet roothash=$ROOT_HASH ro" > "$COMMAND_LINE_FILE"

assert_found() {
    [ "$("$FIND")" = "$1" ] || { echo "FAIL $2: expected $1" >&2; exit 1; }
}

assert_fails() {
    if "$FIND" > /dev/null 2>&1; then
        echo "FAIL $1: expected a failure" >&2
        exit 1
    fi
}

cat > "$WORK/fixture" <<FIXTURE_LINES
/dev/vda1 /dev/vda c12a7328-f81f-11d2-ba4b-00a0c93ec93b 11111111-1111-1111-1111-111111111111
/dev/vda2 /dev/vda 4f68bce3-e8cd-4db1-96e7-fbcaf984b709 $ROOT_UUID
/dev/vda3 /dev/vda $VAR_TYPE 22222222-2222-2222-2222-222222222222
/dev/vdb2 /dev/vdb 4f68bce3-e8cd-4db1-96e7-fbcaf984b709 33333333-3333-3333-3333-333333333333
/dev/vdb3 /dev/vdb $VAR_TYPE 44444444-4444-4444-4444-444444444444
FIXTURE_LINES
assert_found /dev/vda3 "the data partition of the booted disk, not of the other disk"

grep -v ' /dev/vda ' "$WORK/fixture" > "$WORK/without-booted-disk" || true
printf '/dev/vda2 /dev/vda 4f68bce3-e8cd-4db1-96e7-fbcaf984b709 %s\n' "$ROOT_UUID" >> "$WORK/without-booted-disk"
cp "$WORK/without-booted-disk" "$WORK/fixture"
assert_fails "a booted disk without a data partition must not fall back to another disk"

printf '/dev/vdc2 /dev/vdc 4f68bce3-e8cd-4db1-96e7-fbcaf984b709 %s\n' "$ROOT_UUID" >> "$WORK/fixture"
assert_fails "a cloned root is ambiguous"
echo "find-data-partition: ok"
