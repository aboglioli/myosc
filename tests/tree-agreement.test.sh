#!/usr/bin/env bash
# The image and its initrd are separate trees that cannot share a file, yet they must agree on where the
# bootstrap key is and what the opened data volume is called. Each side states it; this compares them.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

readonly BASE=config/features/base/rootfs/usr/libexec/myosc
readonly INITRD=config/initrd/rootfs/usr/libexec/myosc

fail() { echo "FAIL: $*" >&2; exit 1; }

# default_of <file> <variable>: the default in `readonly NAME=${NAME:-default}`.
default_of() {
    sed -n "s|^readonly $2=\${$2:-\(.*\)}\$|\1|p" "$1"
}

key=$(default_of "$BASE/data-seal" BOOTSTRAP_KEY)
[ -n "$key" ] || fail "data-seal states no bootstrap key"
for script in "$BASE/bootstrap-key-state" "$INITRD/unlock-data" "$INITRD/unlock-pool-members"; do
    [ "$(default_of "$script" BOOTSTRAP_KEY)" = "$key" ] || fail "$script looks for the bootstrap key elsewhere than data-seal"
done
[ "$(grep --count --fixed-strings "/rootfs$key" Containerfile)" -eq 1 ] || fail "the build does not put the bootstrap key at $key in the root"
[ "$(grep --count --fixed-strings "/initrd-root$key" Containerfile)" -eq 1 ] || fail "the build does not put the bootstrap key at $key in the initrd"

# shellcheck source=config/features/base/rootfs/usr/libexec/myosc/data-mount.sh
source "$BASE/data-mount.sh"
mapping=${DATA_VOLUME#/dev/mapper/}
[ "$(default_of "$BASE/data-device" DATA_MAPPING)" = "$mapping" ] || fail "data-device reads another mapping than $mapping"
grep --quiet "attach $mapping \"\$device\"" "$INITRD/unlock-data" || fail "the initrd does not open the data volume as $mapping"
# shellcheck disable=SC2016
[ "$(sed -n 's|^readonly PRIMARY=\$MAPPER_DIR/||p' "$INITRD/unlock-pool-members")" = "$mapping" ] \
    || fail "unlock-pool-members waits for another primary than $mapping"

echo "tree-agreement: ok"
