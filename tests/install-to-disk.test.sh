#!/usr/bin/env bash
# Tests that the installer refuses what it must before touching any device, and that what it writes is the
# verified image. It never writes to a real device: the complete runs write to a file.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

unset MYOSC_INSTALL_TMPDIR MYOSC_VERSION VARIANT
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/images" "$WORK/home" "$WORK/repo/config/trust" "$WORK/repo/scripts"
chmod 700 "$WORK/home"
cp install-to-disk.sh "$WORK/repo/"
cp config/image.conf "$WORK/repo/config/"
cp --recursive config/partitions "$WORK/repo/config/"
# Scale only the two partitions the image ships to the GPT fixture; the data partition still tests capacity.
sed -i 's/^SizeMinBytes=.*/SizeMinBytes=1M/' "$WORK/repo/config/partitions"/{00,10}-*.conf
cp --recursive scripts/lib "$WORK/repo/scripts/"
INSTALLER=$WORK/repo/install-to-disk.sh
gpg --homedir "$WORK/home" --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key "test manifest" ed25519 sign never
gpg --homedir "$WORK/home" --export > "$WORK/repo/config/trust/manifest-keyring.pgp"

sign_manifest() {
    rm -f "$WORK/images/SHA256SUMS.gpg"
    gpg --homedir "$WORK/home" --batch --quiet --pinentry-mode loopback --passphrase '' --detach-sign -o "$WORK/images/SHA256SUMS.gpg" "$WORK/images/SHA256SUMS"
}
truncate -s 8M "$WORK/images/demo.raw"
sfdisk --quiet "$WORK/images/demo.raw" <<'GPT'
label: gpt
size=1MiB, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name=esp
type=F02BB8ED-29F2-4949-8056-590C1A7DD765, name=images
GPT
head -c 100000 /dev/urandom | dd of="$WORK/images/demo.raw" bs=1M seek=1 conv=notrunc status=none
zstd --quiet "$WORK/images/demo.raw" -o "$WORK/images/demo.raw.zst"

assert_refused() {
    local expected=$1 output
    shift
    if output=$("$@" 2>&1); then
        echo "FAIL: expected a refusal containing '$expected'" >&2
        exit 1
    fi
    [[ $output == *"$expected"* ]] || { echo "FAIL: expected '$expected', got: $output" >&2; exit 1; }
}

assert_refused "No SHA256SUMS" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
assert_refused "No SHA256SUMS.gpg" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"

sign_manifest
echo tampered >> "$WORK/images/SHA256SUMS"
assert_refused "signature of" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
[ -z "$(find "$WORK/images" -name '.install.*')" ]

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
sign_manifest
assert_refused "is not a block device" "$INSTALLER" "$WORK/images/demo.raw" "$WORK/images/demo.raw.zst"

(cd "$WORK/images" && echo "$(printf '0%.0s' {1..64})  demo.raw.zst" > SHA256SUMS)
sign_manifest
assert_refused "Checksum mismatch" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
[ -z "$(find "$WORK/images" -name '.install.*')" ]

# Even a private directory can be moved if its parent permits renames.
mkdir -p "$WORK/shared/private" "$WORK/trusted copy"
chmod 0777 "$WORK/shared" "$WORK/images"
assert_refused 'Unsafe snapshot path' "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
MYOSC_INSTALL_TMPDIR=$WORK/shared/private assert_refused 'Unsafe snapshot path' "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
MYOSC_INSTALL_TMPDIR="$WORK/trusted copy" assert_refused 'Checksum mismatch' "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
[ -z "$(find "$WORK/trusted copy" -name '.install.*')" ]
chmod 0700 "$WORK/images"

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
sign_manifest
head -c 100000 /dev/urandom > "$WORK/images/demo.raw"
assert_refused "demo.raw is not listed" "$INSTALLER" /dev/null "$WORK/images/demo.raw"
(cd "$WORK/images" && sha256sum demo.raw.zst demo.raw.zst > SHA256SUMS)
sign_manifest
assert_refused "listed more than once" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
(cd "$WORK/images" && { sha256sum demo.raw.zst; echo "not a checksum"; } > SHA256SUMS)
sign_manifest
assert_refused "not a checksum line" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"

head -c 300000 /dev/urandom > "$WORK/images/split.raw"
zstd --quiet "$WORK/images/split.raw" -o "$WORK/images/split.raw.zst"
split --bytes=100000 --suffix-length=2 --numeric-suffixes "$WORK/images/split.raw.zst" "$WORK/images/split.raw.zst.part"
rm "$WORK/images/split.raw.zst"
(cd "$WORK/images" && sha256sum split.raw.zst.part* > SHA256SUMS)
sign_manifest
assert_refused "is not a block device" "$INSTALLER" /dev/null "$WORK/images/split.raw.zst.part00"
mv "$WORK/images/split.raw.zst.part03" "$WORK/held-back"
assert_refused "split.raw.zst.part03 is missing" "$INSTALLER" /dev/null "$WORK/images/split.raw.zst.part00"
mv "$WORK/held-back" "$WORK/images/split.raw.zst.part03"
rm "$WORK/images/split.raw.zst.part01"
assert_refused "split.raw.zst.part01 is missing" "$INSTALLER" --unverified /dev/null "$WORK/images/split.raw.zst.part00"

# From here the installer's own main runs to the end. Only the system boundary is replaced: the "device" is a
# file, sudo runs the command without privileges, and lsblk, swapon and udevadm answer from files in $SIM, so
# a case can change what the device looks like while the installer waits for the confirmation.
SIM=$WORK/sim
DEVICE=$SIM/device
cat > "$WORK/repo/simulate" << 'SIMULATE'
source "$(dirname "${BASH_SOURCE[0]}")/install-to-disk.sh"

is_block_device() { [ -f "$1" ]; }
swapon() { :; }
lsblk() {
    case "$*" in
        '--nodeps --noheadings --output TYPE '*) echo disk ;;
        '--noheadings --output MOUNTPOINTS '*) cat "$SIM/mountpoints" ;;
        '--noheadings --list --paths --output NAME '*) echo "$DEVICE" ;;
        '--noheadings --raw --output TYPE '*) cat "$SIM/types" ;;
        '--nodeps --noheadings --bytes --output DISK-SEQ,MAJ:MIN,SIZE,MODEL,SERIAL,WWN '*) cat "$SIM/identity" ;;
        *) echo 'NAME SIZE' ;;
    esac
}
# The last thing the installer does before it asks: the moment a case changes the world.
udevadm() {
    case ${AT_CONFIRMATION:-} in
        replace-download) echo replaced > "$REPLACED_FILE" ;;
        swap-device) echo '2 8:0 999 fixture disk' > "$SIM/identity" ;;
        open-holder) echo crypt >> "$SIM/types" ;;
        mount) echo /mnt > "$SIM/mountpoints" ;;
    esac
}
sudo() {
    local command=$1
    shift
    case $command in
        blockdev)
            if [ "$1" = --getss ]; then echo "${SECTOR_BYTES:-512}"; else echo "${DEVICE_BYTES:-1099511627776}"; fi
            ;;
        dd) [ -z "${FAIL_WRITE:-}" ] && echo written >> "$SIM/writes" && dd "${@/status=progress/status=none}" ;;
        partprobe) [ -z "${CORRUPT_AFTER_WRITE:-}" ] || printf B | dd of="$DEVICE" conv=notrunc status=none ;;
        sfdisk) [ -z "${INVALID_TABLE:-}" ] ;;
        cmp) cmp "$@" ;;
        *) echo "unexpected privileged command: $command" >&2; return 1 ;;
    esac
}

main "$@"
SIMULATE

simulate() {
    rm -rf "$SIM"
    mkdir -p "$SIM"
    : > "$DEVICE"
    : > "$SIM/mountpoints"
    echo disk > "$SIM/types"
    echo '1 8:0 999 fixture disk' > "$SIM/identity"
    SIM=$SIM DEVICE=$DEVICE bash "$WORK/repo/simulate" "$@" <<< "${ANSWER-$DEVICE}"
}

assert_nothing_written() {
    if [ -e "$SIM/writes" ] || [ -s "$DEVICE" ]; then
        echo "FAIL: the device was written" >&2
        exit 1
    fi
}

(cd "$WORK/images" && sha256sum demo.raw.zst > SHA256SUMS)
sign_manifest
cp "$WORK/images/demo.raw.zst" "$WORK/original.zst"
zstd -dc "$WORK/original.zst" > "$WORK/original.raw"

# A correctly signed root image is still not a disk, although it carries a GPT. Nor is a disk whose second
# partition is not an images partition.
truncate -s 8M "$WORK/images/demo.root.raw"
sfdisk --quiet "$WORK/images/demo.root.raw" <<'GPT'
label: gpt
size=1MiB, type=41092B05-9FC8-4523-994F-2DEF0408B176, name=root-2026.01.01.01-verity-sig
size=1MiB, type=2C7357ED-EBD2-46D9-AEC1-23D437EC2BF5, name=root-2026.01.01.01-verity
type=4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709, name=root-2026.01.01.01
GPT
zstd --quiet "$WORK/images/demo.root.raw" -o "$WORK/images/demo.root.raw.zst"
cp "$WORK/original.raw" "$WORK/images/mismatch.raw"
sfdisk --part-type "$WORK/images/mismatch.raw" 2 4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709 >/dev/null
(cd "$WORK/images" && sha256sum demo.raw.zst demo.root.raw.zst mismatch.raw > SHA256SUMS)
sign_manifest
for input in demo.root.raw.zst mismatch.raw; do
    assert_refused 'Not an installation disk' simulate "$DEVICE" "$WORK/images/$input"
    assert_nothing_written
    assert_refused 'Not an installation disk' simulate --unverified "$DEVICE" "$WORK/images/$input"
    assert_nothing_written
done

# --check runs the same checks of the image and never reaches a device.
output=$(simulate --check "$WORK/images/demo.raw.zst" 2>&1)
[[ $output == *'demo.raw.zst passed every check of an installation image. Nothing was written.'* ]]
assert_nothing_written
assert_refused 'Not an installation disk' simulate --check "$WORK/images/mismatch.raw"
assert_refused 'usage:' simulate --check "$WORK/images/demo.raw.zst" "$DEVICE"
assert_refused 'usage:' simulate --erase "$DEVICE"
assert_nothing_written
[ -z "$(find "$WORK/images" -name '.install.*')" ]

# A signed image is written from its private copy: replacing the download at the confirmation changes nothing.
output=$(AT_CONFIRMATION=replace-download REPLACED_FILE=$WORK/images/demo.raw.zst simulate "$DEVICE" "$WORK/images/demo.raw.zst" 2>&1)
[[ $output == *"Wrote demo.raw.zst to $DEVICE and verified it."* ]]
cmp "$WORK/original.raw" "$DEVICE"
[ "$(cat "$WORK/images/demo.raw.zst")" = replaced ]
[ -z "$(find "$WORK/images" -name '.install.*')" ]
cp "$WORK/original.zst" "$WORK/images/demo.raw.zst"

# Nothing is written unless every check before and after the confirmation holds.
ANSWER=no assert_refused 'not confirmed' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
ANSWER='' assert_refused 'not confirmed' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
AT_CONFIRMATION=swap-device assert_refused 'changed while waiting' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
AT_CONFIRMATION=open-holder assert_refused 'active device-mapper or RAID holders' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
AT_CONFIRMATION=mount assert_refused 'has mounted filesystems' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
SECTOR_BYTES=4096 assert_refused '512-byte logical sectors' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
DEVICE_BYTES=99999 assert_refused 'the image needs 8388608' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
DEVICE_BYTES=8388608 assert_refused 'first boot could not create its partitions' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
assert_nothing_written
[ -z "$(find "$WORK/images" -name '.install.*')" ]

# A write or a readback that fails is never reported as an installation.
FAIL_WRITE=yes assert_refused '' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
CORRUPT_AFTER_WRITE=yes assert_refused 'does not match the image after the write' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
INVALID_TABLE=yes assert_refused 'partition table of' simulate "$DEVICE" "$WORK/images/demo.raw.zst"
[ -z "$(find "$WORK/images" -name '.install.*')" ]

# Without a manifest the image is written as it is, and a stream that does not decompress is refused first.
output=$(simulate --unverified "$DEVICE" "$WORK/images/demo.raw.zst" 2>&1)
[[ $output == *'WARNING: --unverified'* ]]
cmp "$WORK/original.raw" "$DEVICE"
head -c 5000 "$WORK/original.zst" > "$WORK/images/truncated.raw.zst"
assert_refused 'is empty or does not decompress' simulate --unverified "$DEVICE" "$WORK/images/truncated.raw.zst"
assert_nothing_written
: > "$WORK/images/empty.raw"
assert_refused 'is empty or does not decompress' simulate --unverified "$DEVICE" "$WORK/images/empty.raw"
assert_nothing_written

# Without an image argument the one local build of the variant is installed; several need a version.
BUILDS=$WORK/repo/out/builds/workstation
mkdir -p "$BUILDS/2026.12.13.01" "$BUILDS/2026.12.14.01"
MYOSC_VERSION=2026.12.13.01 assert_refused 'Missing image' simulate "$DEVICE"
cp "$WORK/original.raw" "$BUILDS/2026.12.13.01/myosc-workstation_2026.12.13.01_x86-64.raw"
assert_refused 'Expected one workstation build' simulate "$DEVICE"
assert_nothing_written
output=$(MYOSC_VERSION=2026.12.13.01 simulate "$DEVICE" 2>&1)
[[ $output == *'Local build selected'* ]]
cmp "$WORK/original.raw" "$DEVICE"

rm "$WORK/repo/config/trust/manifest-keyring.pgp"
assert_refused "no manifest can be trusted" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst"
assert_refused "usage:" "$INSTALLER" /dev/null "$WORK/images/demo.raw.zst" extra

head -c 10 /dev/urandom > "$WORK/images/demo.bin"
assert_refused "Unsupported image" "$INSTALLER" --unverified /dev/null "$WORK/images/demo.bin"

assert_refused "is not a block device" bash -c "cd '$WORK/images' && '$INSTALLER' --unverified /dev/null demo.raw.zst"
assert_refused "does not exist" "$INSTALLER" --unverified /dev/null "$WORK/images/missing.raw"
echo "install-to-disk: ok"
