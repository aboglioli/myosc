#!/usr/bin/env bash
# Tests that the boot health check fails when a base check or a check of a health directory fails.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/health"
cat > "$WORK/bin/findmnt" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_BROKEN_MOUNT" ] && [ "${*: -1}" = /efi ] && exit 1
[ "${*: -1}" = / ] && echo erofs
exit 0
STUB
cat > "$WORK/bin/veritysetup" <<'STUB'
#!/usr/bin/env bash
[ -e "$STUB_BROKEN_VERITY" ] && exit 1
exit 0
STUB
chmod +x "$WORK/bin/findmnt" "$WORK/bin/veritysetup"
export PATH="$WORK/bin:$PATH" HEALTH_DIRS="$WORK/health" STUB_BROKEN_MOUNT="$WORK/broken-mount" STUB_BROKEN_VERITY="$WORK/broken-verity"
CHECK=config/features/base/rootfs/usr/libexec/myosc/health-check

assert_healthy() { "$CHECK" > /dev/null 2>&1 || { echo "FAIL $1: expected a healthy boot" >&2; exit 1; }; }
assert_unhealthy() { ! "$CHECK" > /dev/null 2>&1 || { echo "FAIL $1: expected an unhealthy boot" >&2; exit 1; }; }

assert_healthy "base checks only"

printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/health/10-pass"
chmod +x "$WORK/health/10-pass"
assert_healthy "a passing role check"

printf '#!/usr/bin/env bash\nexit 3\n' > "$WORK/health/20-fail"
chmod +x "$WORK/health/20-fail"
assert_unhealthy "a failing role check"
rm "$WORK/health/20-fail"

touch "$WORK/broken-mount"
assert_unhealthy "a missing mount"
rm "$WORK/broken-mount"
touch "$WORK/broken-verity"
assert_unhealthy "no verity device"
echo "health-check: ok"
