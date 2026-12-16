# shellcheck shell=bash
# Constants are consumed by the scripts sourcing this file.
# shellcheck disable=SC2034
# efivarfs names end in a fixed vendor GUID. The ESP's PARTUUID is the value
# of LoaderDevicePartUUID, not the GUID in its filename.
readonly EFIVARS=/sys/firmware/efi/efivars

# systemd Boot Loader Interface: https://systemd.io/BOOT_LOADER_INTERFACE/
readonly SYSTEMD_LOADER_GUID=4a67b082-0a4c-41cf-b6c7-440b29bb8c4f
readonly EFI_LOADER_PARTITION=$EFIVARS/LoaderDevicePartUUID-$SYSTEMD_LOADER_GUID
readonly EFI_BOOT_COUNT_PATH=$EFIVARS/LoaderBootCountPath-$SYSTEMD_LOADER_GUID
readonly EFI_PARTUUID_PATTERN='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'

# SecureBoot belongs to the UEFI global variable namespace, not the boot loader.
readonly EFI_GLOBAL_VARIABLE_GUID=8be4df61-93ca-11d2-aa0d-00e098032b8c
readonly EFI_SECURE_BOOT=$EFIVARS/SecureBoot-$EFI_GLOBAL_VARIABLE_GUID
