# The image identity from config/image.conf and the names derived from it and from the architecture.
# Source it; do not execute it. IMAGE_CONFIG selects another file (default /config/image.conf).

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

IMAGE_CONFIG=${IMAGE_CONFIG:-/config/image.conf}
# shellcheck source=/dev/null
source "$IMAGE_CONFIG"
# The variant is the role the image is built for; it is part of every artifact name, so a host only ever
# finds the updates of its own role. A local build with an arbitrary feature list is the variant "custom",
# which no release carries.
VARIANT=${VARIANT:-$DEFAULT_VARIANT}
if ! [[ $VARIANT =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
    error "Invalid variant '$VARIANT': lowercase words joined by hyphens"
    return 1
fi
# shellcheck disable=SC2034
readonly IMAGE_NAME IMAGE_ARCH FEDORA_RELEASE RELEASE_URL DEFAULT_VARIANT VARIANT

# Fields per architecture: EFI file suffix, boot-menu file name, qemu system, firmware variables file.
architecture_field() {
    local field=$1
    case "$IMAGE_ARCH:$field" in
        x86-64:efi_suffix) echo x64 ;;
        x86-64:efi_removable) echo BOOTX64.EFI ;;
        x86-64:qemu_system) echo qemu-system-x86_64 ;;
        aarch64:efi_suffix) echo aa64 ;;
        aarch64:efi_removable) echo BOOTAA64.EFI ;;
        aarch64:qemu_system) echo qemu-system-aarch64 ;;
        *)
            error "Unsupported architecture or field: $IMAGE_ARCH $field"
            return 1
            ;;
    esac
}

# artifact_name <version> <suffix>: myosc-workstation_2026.12.13.01_x86-64.raw
artifact_name() {
    echo "${IMAGE_NAME}-${VARIANT}_$1_${IMAGE_ARCH}$2"
}

# variant_features <variants-dir> <variant>: the feature list of a variant, read from its FEATURES="..." line.
variant_features() {
    local file=$1/$2.conf
    if [ ! -f "$file" ]; then
        error "Unknown variant '$2' (see $1)"
        return 1
    fi
    sed -n 's/^FEATURES="\(.*\)"$/\1/p' "$file"
}

# Only consider completed builds of the requested variant. Never guess across versions.
local_build_image() {
    local builds=$1 version=${MYOSC_VERSION:-} directory
    local -a choices=()
    if [ -n "$version" ]; then
        if ! [[ $version =~ ^[0-9][0-9a-z.-]*$ ]]; then
            error 'Invalid MYOSC_VERSION'
            return 1
        fi
        choices=("$builds/$VARIANT/$version/$(artifact_name "$version" .raw)")
    else
        for directory in "$builds/$VARIANT"/*; do
            [ -d "$directory" ] || continue
            choices+=("$directory/$(artifact_name "${directory##*/}" .raw)")
        done
    fi
    if [ "${#choices[@]}" -ne 1 ]; then
        error "Expected one $VARIANT build in $builds; set VARIANT and MYOSC_VERSION"
        return 1
    fi
    if [ ! -f "${choices[0]}" ]; then
        error "Missing image: ${choices[0]}"
        return 1
    fi
    echo "${choices[0]}"
}

boot_loader_file() {
    echo "systemd-boot$(architecture_field efi_suffix).efi"
}

uki_stub_file() {
    echo "linux$(architecture_field efi_suffix).efi.stub"
}
