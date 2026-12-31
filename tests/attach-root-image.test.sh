#!/usr/bin/env bash
# attach-root-image picks the root image by the PARTUUID the root hash stands for, never by file name, takes
# the images partition from the disk the boot loader was loaded from, refuses a cloned ESP and refuses to
# guess between two images partitions, and leaves the disk as a link. Real image files are read with the
# real partx; lsblk, e2fsck, mount, losetup and setfattr are replaced because they need root and block
# devices.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ATTACH=$PWD/config/initrd/rootfs/usr/libexec/myosc/attach-root-image
IMAGES_TYPE=f02bb8ed-29f2-4949-8056-590c1a7dd765
ESP_TYPE=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
ROOT_HASH=6710b5a92e95d8717bb3d0d8b82bbdb617559b23b5357e9c5c69f168344ab9a9
ROOT_UUID=6710b5a9-2e95-d871-7bb3-d0d8b82bbdb6
OTHER_UUID=11111111-2222-4333-8444-555555555555
ESP_UUID=5a3f1b2c-0000-4000-8000-abcdef012345
RUNNING=myosc-workstation_2026.12.01.01_x86-64.root.raw
mkdir -p "$WORK/bin" "$WORK/images" "$WORK/run"

cat > "$WORK/bin/lsblk" << 'STUB'
#!/usr/bin/env bash
# Fixture lines: path disk parttype partuuid
[ -z "${STUB_LSBLK_FAILS:-}" ] || exit 1
last=${*: -1}
case " $* " in
    *" PKNAME "*) awk -v path="$last" '$1 == path { print $2 }' "$FIXTURE" ;;
    *" PATH,PARTUUID "*) awk '{ print $1, $4 }' "$FIXTURE" ;;
    *" PATH,PARTTYPE "*)
        if [[ $last == /dev/* ]]; then
            awk -v disk="$last" '$2 == disk { print $1, $3 }' "$FIXTURE"
        else
            awk '{ print $1, $3 }' "$FIXTURE"
        fi ;;
    *) cat "$FIXTURE" ;;
esac
STUB
cat > "$WORK/bin/e2fsck" << 'STUB'
#!/usr/bin/env bash
exit "${STUB_FSCK_STATUS:-0}"
STUB
cat > "$WORK/bin/mountpoint" << 'STUB'
#!/usr/bin/env bash
exit 1
STUB
cat > "$WORK/bin/mount" << 'STUB'
#!/usr/bin/env bash
echo "mount $*" >> "$STUB_CALLS"
STUB
cat > "$WORK/bin/setfattr" << 'STUB'
#!/usr/bin/env bash
echo "setfattr $*" >> "$STUB_CALLS"
exit "${STUB_LABEL_STATUS:-0}"
STUB
cat > "$WORK/bin/losetup" << 'STUB'
#!/usr/bin/env bash
echo "losetup $*" >> "$STUB_CALLS"
if [[ " $* " == *" --associated "* ]]; then echo "${STUB_ATTACHED:-}"; else echo /dev/loop7; fi
STUB
cat > "$WORK/bin/sleep" << 'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$WORK"/bin/*

# image <file name> <partuuid of its root partition>
image() {
    truncate --size=4M "$WORK/images/$1"
    printf 'label: gpt\nstart=2048, size=2048, name="hash"\nstart=4096, size=2048, uuid=%s, name="root"\n' "$2" \
        | sfdisk --quiet "$WORK/images/$1" > /dev/null
}

partitions() {
    printf '%s\n' "$@" > "$WORK/fixture"
}

printf '\x06\x00\x00\x00' > "$WORK/variable"
printf '%s' "${ESP_UUID^^}" | iconv -f UTF-8 -t UTF-16LE >> "$WORK/variable"
echo "quiet roothash=$ROOT_HASH ro" > "$WORK/cmdline"
export PATH=$WORK/bin:$PATH COMMAND_LINE_FILE=$WORK/cmdline LOADER_PARTITION_VARIABLE=$WORK/variable \
    IMAGES_MOUNT=$WORK/images BOOT_DISK_LINK=$WORK/run/boot-disk WAIT_SECONDS=1 \
    FIXTURE=$WORK/fixture STUB_CALLS=$WORK/calls

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

assert_refused() {
    local expected=$1 output
    shift
    if output=$(env "$@" "$ATTACH" 2>&1); then
        fail "expected a refusal containing '$expected'"
    fi
    [[ $output == *"$expected"* ]] || fail "expected '$expected', got: $output"
}

# The names are swapped on purpose: the newer-looking file is not the one this UKI boots.
image myosc-workstation_2026.12.20.01_x86-64.root.raw "$OTHER_UUID"
image "$RUNNING" "${ROOT_UUID^^}"
echo "not an image" > "$WORK/images/myosc-workstation_2026.12.25.01_x86-64.root.raw"
booted_disk=("/dev/sda1 /dev/sda $ESP_TYPE $ESP_UUID" "/dev/sda2 /dev/sda ${IMAGES_TYPE^^} aaaaaaaa-0000-4000-8000-000000000001")
other_disk=("/dev/sdb1 /dev/sdb $ESP_TYPE bbbbbbbb-0000-4000-8000-000000000001" "/dev/sdb2 /dev/sdb $IMAGES_TYPE bbbbbbbb-0000-4000-8000-000000000002")
partitions "${booted_disk[@]}" "${other_disk[@]}"

: > "$WORK/calls"
output=$("$ATTACH")
[[ $output == *"the root is $RUNNING on /dev/sda2, attached as /dev/loop7"* ]] || fail "wrong choice: $output"
[ "$(readlink "$WORK/run/boot-disk")" = /dev/sda ] || fail "the boot disk link is wrong"
grep -q "^mount -t ext4 -o rw,noatime,nodev,nosuid,noexec /dev/sda2 $WORK/images\$" "$WORK/calls" || fail "the images partition was not mounted"
grep -q -- "--read-only --partscan $WORK/images/$RUNNING\$" "$WORK/calls" || fail "the image was not attached read-only with its partitions"
grep -q "^setfattr .* $WORK/images $WORK/images/$RUNNING\$" "$WORK/calls" || fail "the directory and the image were not labelled"

: > "$WORK/calls"
output=$(STUB_ATTACHED=/dev/loop3 "$ATTACH")
[[ $output == *"attached as /dev/loop3"* ]] || fail "an attached image was not reused: $output"
! grep -q -- "--find" "$WORK/calls" || fail "an attached image was attached again"

STUB_LABEL_STATUS=1 "$ATTACH" > /dev/null 2>&1 || fail "a label that cannot be set must not cost the boot"
STUB_FSCK_STATUS=1 "$ATTACH" > /dev/null || fail "a repaired file system must be accepted"
assert_refused "is damaged" STUB_FSCK_STATUS=4
assert_refused "cannot list the partitions" STUB_LSBLK_FAILS=1

# Without the loader's report the images partition must be the only one attached.
assert_refused "several images partitions" LOADER_PARTITION_VARIABLE="$WORK/absent"
partitions "${other_disk[@]}"
output=$(LOADER_PARTITION_VARIABLE="$WORK/absent" "$ATTACH")
[[ $output == *"on /dev/sdb2,"* ]] || fail "the only images partition was not used: $output"
[ "$(readlink "$WORK/run/boot-disk")" = /dev/sdb ] || fail "the boot disk link did not follow"
assert_refused "did not appear"

# A clone carries the PARTUUID of the ESP too.
partitions "${booted_disk[@]}" "/dev/sdc1 /dev/sdc $ESP_TYPE $ESP_UUID" "/dev/sdc2 /dev/sdc $IMAGES_TYPE cccccccc-0000-4000-8000-000000000002"
assert_refused "detach the cloned disk"
partitions "${booted_disk[0]}" "${other_disk[@]}"
assert_refused "no images partition appeared"

partitions "${booted_disk[@]}"
rm "$WORK/images/$RUNNING"
assert_refused "choose another entry in the boot menu"
echo "quiet ro" > "$WORK/cmdline"
assert_refused "no root hash"
echo "attach-root-image: ok"
