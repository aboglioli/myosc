#!/usr/bin/env bash
# Builds myosc with podman. Artifacts are written to out/.
#
# Usage: build.sh <command>
#   keys     create the boot signing key, the TPM policy key and the bootstrap data key if missing
#   rootfs        build the root into the local image <name>-rootfs (the root is at /rootfs)
#   kernel-modules, initrd, sealed-root
#                 likewise: build up to that stage into the local image <name>-<stage>
#   image         build everything into the local image <name>-image and write the artifacts to out/
#
# Environment (all optional):
#   MYOSC_VERSION        image version, default: today's date plus .01
#   SOURCE_DATE_EPOCH   timestamp baked into the artifacts, default: time of the last commit
#   VARIANT             the role to build, one of config/variants (default: DEFAULT_VARIANT in config/image.conf); it names the artifacts and picks the features
#   FEATURES            features from config/features to include besides base, instead of those of the variant; the build is then the variant "custom",
#                       which no release carries, so it never finds an update; set it empty for base only
#   MYOSC_REQUIRE_KEYS  set to refuse to create keys: the build fails when one is missing, as a release must be signed with the existing keys
#   BUILD_MODE          release (default): best compression; dev: fast to build, larger artifacts
#   EROFS_ZSTD_LEVEL, INITRD_ZSTD_LEVEL
#                       zstd level (1 to 22) of the root filesystem and of the initrd, instead of the mode's default (3 in release)
#   EXTRA_CMDLINE       kernel arguments appended to the UKI command line, e.g. "console=ttyS0"

set -euo pipefail
shopt -s inherit_errexit

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

# A feature list of your own is the variant "custom", whatever it holds. It is decided here, before the
# image identity is loaded, because the variant is part of that identity.
if [ -n "${FEATURES+set}" ]; then
    if [ -n "${VARIANT:-}" ] && [ "$VARIANT" != custom ]; then
        echo "FEATURES replaces the features of a variant: unset VARIANT, or build the variant as it is" >&2
        exit 1
    fi
    export VARIANT=custom
fi

IMAGE_CONFIG=$PWD/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh
FEATURES_DIR=$PWD/config/features
# shellcheck source=scripts/lib/version.sh
source scripts/lib/version.sh
# shellcheck source=scripts/lib/features.sh
source scripts/lib/features.sh

# Every input of a build, resolved once. The functions below read these and never the environment.
readonly KEYS_DIR=keys
readonly VERSION=${MYOSC_VERSION:-$(date -u +%Y.%m.%d).01}
readonly VARIANT_BUILDS_DIR=out/builds/$VARIANT
readonly OUTPUT_DIR=$VARIANT_BUILDS_DIR/$VERSION
readonly SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct 2>/dev/null || date -u +%s)}
if [ "$VARIANT" != custom ]; then
    FEATURES=$(variant_features "$PWD/config/variants" "$VARIANT")
fi
# The feature list is shell words, including when a caller separates them with
# newlines. Validate and pass the same canonical list across the build boundary.
FEATURES=${FEATURES:-}
read -ra FEATURE_NAMES <<< "${FEATURES//$'\n'/ }"
FEATURES=${FEATURE_NAMES[*]}
readonly FEATURES
readonly -a FEATURE_NAMES
readonly EXTRA_CMDLINE=${EXTRA_CMDLINE:-}
readonly BUILD_MODE=${BUILD_MODE:-release}
readonly EROFS_ZSTD_LEVEL=${EROFS_ZSTD_LEVEL:-}
readonly INITRD_ZSTD_LEVEL=${INITRD_ZSTD_LEVEL:-}

# The directory an image is exported into before it becomes OUTPUT_DIR; removed when the build stops early.
building_dir=

usage() {
    sed -n '2,/^$/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 2
}

# A build never replaces another one: the export goes to a private directory and is renamed when complete,
# so OUTPUT_DIR either does not exist or holds one whole build.
build_image() {
    local image_id_file image_id
    [ ! -e "$OUTPUT_DIR" ] || fatal "$OUTPUT_DIR exists: choose a new MYOSC_VERSION or move the old build"
    create_keys
    mkdir -p "$VARIANT_BUILDS_DIR"
    building_dir=$(mktemp -d "$VARIANT_BUILDS_DIR/.building.XXXXXX")
    trap 'rm -rf -- "$building_dir"' EXIT
    image_id_file=$building_dir/image-id
    podman_build image --tag "$IMAGE_NAME-$VARIANT-image" --iidfile "$image_id_file"
    image_id=$(cat "$image_id_file")
    rm -- "$image_id_file"
    export_artifacts "$image_id" "$building_dir"
    mv -T "$building_dir" "$OUTPUT_DIR"
    echo "Artifacts: $OUTPUT_DIR"
}

# export_artifacts <image-id> <directory>: writes the artifacts of a built image stage into the directory.
# The image is named by the id of this build, not by its tag, which another build may move meanwhile.
export_artifacts() {
    local image_id=$1 directory=$2
    podman run --rm --security-opt label=disable --network none \
        --volume "$PWD/$directory:/artifacts" \
        "$image_id" /scripts/build/export-artifacts.sh /artifacts
}

create_boot_key() {
    [ ! -f "$KEYS_DIR/boot.key" ] || return 0
    openssl req -newkey rsa:4096 -keyout "$KEYS_DIR/boot.key" -out "$KEYS_DIR/boot.crt" \
        -x509 -sha384 -days 1825 -nodes -subj "/CN=$IMAGE_NAME Boot/O=$IMAGE_NAME/OU=Secure Boot signing" \
        -addext "extendedKeyUsage=1.3.6.1.5.5.7.3.3,1.3.6.1.4.1.311.10.3.6"
}

create_data_key() {
    [ ! -f "$KEYS_DIR/data.key" ] || return 0
    head -c 32 /dev/urandom > "$KEYS_DIR/data.key"
}

create_pcr_key() {
    [ ! -f "$KEYS_DIR/pcr.key" ] || return 0
    openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$KEYS_DIR/pcr.key"
}

require_existing_keys() {
    local key
    [ -s config/trust/manifest-keyring.pgp ] || fatal "config/trust/manifest-keyring.pgp is missing: images could not verify updates (see scripts/release/generate-manifest-key.sh)"
    for key in boot.key boot.crt pcr.key data.key; do
        [ -f "$KEYS_DIR/$key" ] || fatal "$KEYS_DIR/$key is missing and MYOSC_REQUIRE_KEYS forbids creating keys"
    done
}

# create_keys: makes the keys that are missing. A release (MYOSC_REQUIRE_KEYS) must find them all instead:
# an image signed with new keys would neither boot nor unlock on any installed host.
create_keys() {
    [ -z "${MYOSC_REQUIRE_KEYS:-}" ] || require_existing_keys
    mkdir -p "$KEYS_DIR"
    chmod 700 "$KEYS_DIR"
    create_boot_key
    create_pcr_key
    create_data_key
    chmod 600 "$KEYS_DIR"/*.key
}

# keys_identity: one value that changes when any key the build mounts as a secret changes. A secret is not
# part of what the build cache compares, so without it a build after a key change would reuse steps signed
# with the old keys. It is made of public values only: the certificate, the public half of the TPM policy
# key and the checksum of the bootstrap key, which every image publishes anyway.
keys_identity() {
    {
        openssl x509 -in "$KEYS_DIR/boot.crt" -noout -fingerprint -sha256
        openssl pkey -in "$KEYS_DIR/pcr.key" -pubout
        sha256sum < "$KEYS_DIR/data.key"
    } | sha256sum | cut -d' ' -f1
}

# base_image_digest: the digest of the Fedora image the build starts from, recorded in the build manifest.
base_image_digest() {
    local image=registry.fedoraproject.org/fedora:$FEDORA_RELEASE
    podman pull --quiet "$image" > /dev/null || fatal "Cannot pull $image"
    podman image inspect --format '{{.Digest}}' "$image"
}

# podman_build <stage> <podman-argument>...: builds the Containerfile up to a stage.
podman_build() {
    local target=$1 keys base_digest revision
    shift
    selected_features "${FEATURE_NAMES[@]}" > /dev/null
    keys=$(keys_identity)
    base_digest=$(base_image_digest)
    revision=${GITHUB_SHA:-$(git rev-parse HEAD 2> /dev/null || echo unknown)}

    local -a image_identity=(
        --build-arg "FEDORA_RELEASE=$FEDORA_RELEASE"
        --build-arg "VERSION=$VERSION"
        --build-arg "VARIANT=$VARIANT"
        --build-arg "FEATURES=$FEATURES"
        --build-arg "EXTRA_CMDLINE=$EXTRA_CMDLINE"
    )
    local -a provenance=(
        --build-arg "GIT_REVISION=$revision"
        --build-arg "SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH"
        --build-arg "BASE_IMAGE_DIGEST=$base_digest"
    )
    local -a compression=(
        --build-arg "BUILD_MODE=$BUILD_MODE"
        --build-arg "EROFS_ZSTD_LEVEL=$EROFS_ZSTD_LEVEL"
        --build-arg "INITRD_ZSTD_LEVEL=$INITRD_ZSTD_LEVEL"
    )
    # Secrets are mounted, never copied into a layer. KEYS_IDENTITY stands in for them in the build cache.
    local -a keys_and_cache=(
        --build-arg "KEYS_IDENTITY=$keys"
        --secret "id=data.key,src=$KEYS_DIR/data.key"
        --secret "id=boot.key,src=$KEYS_DIR/boot.key"
        --secret "id=boot.crt,src=$KEYS_DIR/boot.crt"
        --secret "id=pcr.key,src=$KEYS_DIR/pcr.key"
    )
    # Package scriptlets cannot create users with SELinux confining the build container.
    podman build --security-opt label=disable \
        "${image_identity[@]}" "${provenance[@]}" "${compression[@]}" "${keys_and_cache[@]}" \
        --target "$target" "$@" .
}

main() {
    local command=${1:-}
    validate_version "$VERSION"
    case $command in
        keys) create_keys ;;
        rootfs | kernel-modules | initrd | sealed-root)
            create_keys
            podman_build "$command" --tag "$IMAGE_NAME-$VARIANT-$command"
            ;;
        image) build_image ;;
        *) usage ;;
    esac
}

main "$@"
