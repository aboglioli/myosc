#!/usr/bin/env bash
# Tests that the boot health check fails when a base check or a check of a health directory fails.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/health" "$WORK/libexec"
cp config/features/base/rootfs/usr/libexec/myosc/health-check "$WORK/libexec/"

# The mounts are lines of "<target> <fstype> <source> <options>" in $STUB_MOUNTS.
cat > "$WORK/bin/findmnt" << 'STUB'
#!/usr/bin/env bash
while [ "$#" -gt 0 ]; do
    case $1 in
        --mountpoint) target=$2; shift ;;
        --output) column=$2; shift ;;
    esac
    shift
done
while read -r mounted fstype source options; do
    [ "$mounted" = "$target" ] || continue
    case $column in
        FSTYPE) echo "$fstype" ;;
        SOURCE) echo "$source" ;;
        FSROOT) root=${source#*\[}; echo "${root%\]}" ;;
        OPTIONS) echo "$options" ;;
    esac
    exit 0
done < "$STUB_MOUNTS"
exit 1
STUB
cat > "$WORK/bin/veritysetup" << 'STUB'
#!/usr/bin/env bash
[ -n "${STUB_VERITY:-}" ] || exit 1
printf '/dev/mapper/root is active and is in use.\n  type:        VERITY\n  status:      %s\n' "$STUB_VERITY"
STUB
cat > "$WORK/bin/getenforce" << 'STUB'
#!/usr/bin/env bash
echo "$STUB_SELINUX"
STUB
cat > "$WORK/libexec/esp-check" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_WRONG_ESP:-}" ]
STUB
chmod +x "$WORK"/bin/* "$WORK"/libexec/*
export PATH="$WORK/bin:$PATH" HEALTH_DIRS="$WORK/health" STUB_MOUNTS=$WORK/mounts STUB_VERITY="verified (with signature)" STUB_SELINUX=Enforcing
CHECK=$WORK/libexec/health-check

mounts() {
    cat > "$WORK/mounts" << 'MOUNTS'
/ erofs /dev/mapper/root ro,relatime
/var btrfs /dev/mapper/data[/var] rw,noatime
/home btrfs /dev/mapper/data[/home] rw,noatime
/srv btrfs /dev/mapper/data[/srv] rw,noatime
/.etc btrfs /dev/mapper/data[/etc] rw,noatime
/etc overlay overlay rw,relatime,lowerdir=/sysroot/usr/share/factory/etc,upperdir=/sysroot/.etc/etc,workdir=/sysroot/.etc/.work
MOUNTS
}

assert_healthy() { "$CHECK" > /dev/null 2>&1 || { echo "FAIL $1: expected a healthy boot" >&2; exit 1; }; }
assert_unhealthy() { ! "$CHECK" > /dev/null 2>&1 || { echo "FAIL $1: expected an unhealthy boot" >&2; exit 1; }; }

mounts
assert_healthy "base checks only"

printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/health/10-pass"
chmod +x "$WORK/health/10-pass"
assert_healthy "a passing role check"
printf '#!/usr/bin/env bash\nexit 3\n' > "$WORK/health/20-fail"
chmod +x "$WORK/health/20-fail"
assert_unhealthy "a failing role check"
rm "$WORK/health/20-fail"

sed -i 's|^/ erofs /dev/mapper/root ro|/ erofs /dev/mapper/root rw|' "$WORK/mounts"
assert_unhealthy "a writable root"
mounts
sed -i 's|^/ erofs /dev/mapper/root|/ erofs /dev/sda3|' "$WORK/mounts"
assert_unhealthy "a root that is not on the verified device"
mounts
sed -i 's|^/ erofs|/ ext4|' "$WORK/mounts"
assert_unhealthy "a root that is not the sealed image"
mounts
sed -i '/^\/srv /d' "$WORK/mounts"
assert_unhealthy "a missing mount"
mounts
sed -i 's|^/var btrfs /dev/mapper/data\[/var\]|/var btrfs /dev/sdb1|' "$WORK/mounts"
assert_unhealthy "state that is not on the data volume"
mounts
sed -i 's|^/etc overlay overlay|/etc btrfs /dev/mapper/data[/etc]|' "$WORK/mounts"
assert_unhealthy "an /etc that is not the overlay"
mounts
sed -i 's|data\[/home\]|data[/srv]|' "$WORK/mounts"
assert_unhealthy 'right device but wrong subvolume'
mounts
sed -i 's|upperdir=/sysroot/.etc/etc|upperdir=/tmp/other|' "$WORK/mounts"
assert_unhealthy 'wrong upper layer'
mounts
STUB_VERITY="" assert_unhealthy "no verity device"
STUB_VERITY=corrupted assert_unhealthy "a corrupted verity device"
STUB_SELINUX=Permissive assert_unhealthy "SELinux not enforcing"
STUB_WRONG_ESP=1 assert_unhealthy "another boot partition"
assert_healthy "the checks recover"
echo "health-check: ok"
