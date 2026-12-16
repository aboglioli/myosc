#!/usr/bin/env bash
# Check the actual efivarfs filenames independently of the path overrides in the boot tests.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
source config/features/base/rootfs/usr/libexec/myosc/efi-constants.sh

[ "$EFI_LOADER_PARTITION" = /sys/firmware/efi/efivars/LoaderDevicePartUUID-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f ]
[ "$EFI_BOOT_COUNT_PATH" = /sys/firmware/efi/efivars/LoaderBootCountPath-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f ]
[ "$EFI_SECURE_BOOT" = /sys/firmware/efi/efivars/SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c ]

echo 'efi-constants: ok'
