#!/usr/bin/env bash
# Tests the names derived from the image identity and the partition UUIDs derived from a root hash.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

IMAGE_CONFIG=$(mktemp)
trap 'rm -f "$IMAGE_CONFIG"' EXIT
printf 'IMAGE_NAME=demo\nIMAGE_ARCH=x86-64\nFEDORA_RELEASE=45\nRELEASE_URL=https://example.invalid/\nDEFAULT_VARIANT=role\n' > "$IMAGE_CONFIG"

# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh
# shellcheck source=scripts/lib/partition-uuid.sh
source scripts/lib/partition-uuid.sh

assert_equal() {
    [ "$1" = "$2" ] || { echo "FAIL $3: expected '$1', got '$2'" >&2; exit 1; }
}

hash=6710b5a92e95d8717bb3d0d8b82bbdb617559b23b5357e9c5c69f168344ab9a9

assert_equal "demo-role_1.2_x86-64.raw" "$(artifact_name 1.2 .raw)" "artifact name carries the variant"
assert_equal "systemd-bootx64.efi" "$(boot_loader_file)" "boot loader file"
assert_equal "linuxx64.efi.stub" "$(uki_stub_file)" "stub file"
assert_equal "BOOTX64.EFI" "$(architecture_field efi_removable)" "removable boot file"
assert_equal "6710b5a9-2e95-d871-7bb3-d0d8b82bbdb6" "$(root_partition_uuid "$hash")" "root partition uuid"
assert_equal "17559b23-b535-7e9c-5c69-f168344ab9a9" "$(verity_partition_uuid "$hash")" "verity partition uuid"
builds=$(mktemp -d)
trap 'rm -rf "$builds"; rm -f "$IMAGE_CONFIG"' EXIT
unset MYOSC_VERSION
mkdir -p "$builds/role/1.2" "$builds/other/1.2"
touch "$builds/role/1.2/demo-role_1.2_x86-64.raw" "$builds/other/1.2/demo-other_1.2_x86-64.raw"
assert_equal "$builds/role/1.2/demo-role_1.2_x86-64.raw" "$(local_build_image "$builds")" 'selected role'
mkdir "$builds/role/1.3"
if local_build_image "$builds" >/dev/null 2>&1; then echo 'guessed between versions'; exit 1; fi
MYOSC_VERSION=1.2 local_build_image "$builds" >/dev/null
echo "image-names: ok"
