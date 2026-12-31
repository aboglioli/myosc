#!/usr/bin/env bash
# The image, its initrd and the build are separate trees that cannot share a file, yet they must agree on
# where the bootstrap key is, what the opened data volume is called, how the images partition is recognised,
# where it is mounted and where the booted disk is recorded. Each side states it; this compares them.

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

readonly PARTITIONS=config/partitions
readonly BASE_UNITS=config/features/base/rootfs/usr/lib
readonly INITRD_UNITS=config/initrd/rootfs/usr/lib/systemd/system

images_type=$(sed -n 's/^Type=//p' "$PARTITIONS/10-images.conf")
[[ $images_type =~ ^[0-9a-f-]{36}$ ]] || fail "the images partition states no type"
[ "$(sed -n 's/^readonly IMAGES_PARTITION_TYPE=//p' "$INITRD/attach-root-image")" = "$images_type" ] \
    || fail "attach-root-image looks for another partition type than $images_type"
[ "$(sed -n 's/^readonly IMAGES_PARTITION_TYPE=//p' scripts/release/stage-release.sh)" = "$images_type" ] \
    || fail "stage-release.sh looks for another partition type than $images_type"
grep --quiet --fixed-strings "\"${images_type^^}\"" install-to-disk.sh || fail "the installer expects another partition type than $images_type"

images_mount=$(default_of "$INITRD/attach-root-image" IMAGES_MOUNT)
[ -n "$images_mount" ] || fail "attach-root-image states no mount point for the images partition"
[ "$(default_of "$BASE/esp-check" IMAGES_MOUNT)" = "$images_mount" ] || fail "esp-check looks for the images partition elsewhere than $images_mount"
[ "$(sed -n 's/^Path=//p' "$BASE_UNITS/sysupdate.d/10-root.transfer" | tail -n 1)" = "$images_mount" ] \
    || fail "sysupdate writes root images elsewhere than $images_mount"
grep --quiet "systemd-growfs $images_mount\$" "$INITRD_UNITS/systemd-repart.service.d/10-myosc.conf" \
    || fail "the initrd grows another file system than $images_mount"

boot_disk=$(default_of "$INITRD/attach-root-image" BOOT_DISK_LINK)
[ -n "$boot_disk" ] || fail "attach-root-image states no link to the booted disk"
[ "$(default_of "$INITRD/find-data-partition" BOOT_DISK_LINK)" = "$boot_disk" ] || fail "find-data-partition reads another link than $boot_disk"
for drop_in in "$INITRD_UNITS/systemd-repart.service.d/10-myosc.conf" "$BASE_UNITS/systemd/system/systemd-repart.service.d/10-myosc.conf"; do
    grep --quiet "^ExecStart=systemd-repart --dry-run=no $boot_disk\$" "$drop_in" || fail "$drop_in does not run repart on $boot_disk"
done

# The root image a build writes, a release offers and a host keeps carry one name.
suffix=$(sed -n 's/^MatchPattern=.*_@v_%a//p' "$BASE_UNITS/sysupdate.d/10-root.transfer" | tail -n 1)
[ "$suffix" = .root.raw ] || fail "sysupdate keeps root images under another suffix than .root.raw"
# shellcheck disable=SC2016
grep --quiet --fixed-strings 'artifact_name "$VERSION" .root.raw)' scripts/build/build-root-image.sh || fail "the build names the root image otherwise"
# shellcheck disable=SC2016
grep --quiet --fixed-strings '"$IMAGES_MOUNT"/*.root.raw' "$INITRD/attach-root-image" || fail "attach-root-image reads other files than *.root.raw"

echo "tree-agreement: ok"
