#!/usr/bin/env bash
# Tests that the data partition is the one on the disk attach-root-image recorded, never one found by label
# or on another disk.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"
FIND=config/initrd/rootfs/usr/libexec/myosc/find-data-partition
VAR_TYPE=4d21b016-b534-45c2-a9fb-5c16e091fd2d
IMAGES_TYPE=f02bb8ed-29f2-4949-8056-590c1a7dd765

cat > "$WORK/bin/lsblk" <<'STUB'
#!/usr/bin/env bash
# Fixture lines: path disk parttype
case " $* " in
    *" PATH,PARTTYPE "*) awk -v disk="${*: -1}" '$2 == disk { print $1, $3 }' "$FIXTURE" ;;
    *) cat "$FIXTURE" ;;
esac
STUB
chmod +x "$WORK/bin/lsblk"
export PATH="$WORK/bin:$PATH" FIXTURE="$WORK/fixture" WAIT_SECONDS=1 BOOT_DISK_LINK="$WORK/boot-disk"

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
/dev/vda1 /dev/vda c12a7328-f81f-11d2-ba4b-00a0c93ec93b
/dev/vda2 /dev/vda $IMAGES_TYPE
/dev/vda3 /dev/vda ${VAR_TYPE^^}
/dev/vdb2 /dev/vdb $IMAGES_TYPE
/dev/vdb3 /dev/vdb $VAR_TYPE
FIXTURE_LINES
assert_fails "a boot disk that was not recorded"
ln -s /dev/vda "$WORK/boot-disk"
assert_found /dev/vda3 "the data partition of the booted disk, not of the other disk"
ln -sfn /dev/vdb "$WORK/boot-disk"
assert_found /dev/vdb3 "the recorded disk decides"

ln -sfn /dev/vdc "$WORK/boot-disk"
assert_fails "a booted disk without a data partition must not fall back to another disk"

printf '/dev/vda4 /dev/vda %s\n' "$VAR_TYPE" >> "$WORK/fixture"
ln -sfn /dev/vda "$WORK/boot-disk"
assert_fails "two data partitions on the booted disk are ambiguous"
echo "find-data-partition: ok"
