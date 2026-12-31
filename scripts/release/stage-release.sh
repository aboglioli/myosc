#!/usr/bin/env bash
# Turns the build artifacts into the files `myosc update` downloads: the root image (root, verity tree and
# verity signature in one file) compressed, the signed UKI, the compressed full disk image to install from
# (split in parts when it exceeds the size GitHub accepts for one release file), and the SHA256SUMS manifest
# of all of them.
#
# It works in three steps, in this order:
#   1. verify the build   a directory name proves nothing, so the artifacts must prove they belong together:
#                         the UKI is this version and variant, is signed with the shipped certificate and
#                         pins the sealed root hash; the hash is signed by that certificate and matches the
#                         root and its hash tree; the root image holds exactly those; and the disk image
#                         holds that root image and that UKI.
#   2. stage              write the release files into a private directory.
#   3. verify the release checksums, compressed streams, parts and sizes of what was written.
# The release directory is only filled when all three passed. It must not exist or must be empty, so files
# of another build can never be mixed in.
#
# Usage: stage-release.sh <artifacts-dir> <release-dir> <version>
# Environment: ASSET_LIMIT_BYTES (largest release file, default 2000 MiB), PART_BYTES (size of each part of a
#              disk image above that limit, default 1900 MiB), RELEASE_ZSTD_LEVEL (see lib/build-profile.sh),
#              GITHUB_SHA (when set, the revision the build manifest must name)

set -euo pipefail
shopt -s inherit_errexit

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
LIB_DIR=$SCRIPT_DIR/../lib
IMAGE_CONFIG=${IMAGE_CONFIG:-$SCRIPT_DIR/../../config/image.conf}

# shellcheck source=../lib/build-profile.sh
source "$LIB_DIR/build-profile.sh"
# shellcheck source=../lib/fingerprint.sh
source "$LIB_DIR/fingerprint.sh"
# shellcheck source=../lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=../lib/partition-uuid.sh
source "$LIB_DIR/partition-uuid.sh"
# shellcheck source=../lib/version.sh
source "$LIB_DIR/version.sh"

readonly ASSET_LIMIT_BYTES=${ASSET_LIMIT_BYTES:-$((2000 * 1024 * 1024))}
readonly PART_BYTES=${PART_BYTES:-$((1900 * 1024 * 1024))}
readonly ESP_PARTITION_TYPE=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
readonly IMAGES_PARTITION_TYPE=f02bb8ed-29f2-4949-8056-590c1a7dd765
readonly USAGE='usage: stage-release.sh <artifacts-dir> <release-dir> <version>'

workdir=
staging=

remove_private_directories() {
    rm -rf -- "$workdir" "$staging"
}

# --- 1. verify the build ---------------------------------------------------------------------------------

require_empty_directory() {
    local directory=$1
    [ -z "$(ls -A "$directory" 2> /dev/null)" ] || fatal "$directory is not empty: stage into a new directory"
}

require_artifacts() {
    local artifacts=$1 version=$2 file
    for file in root.hash root.erofs root.verity root.verity-sig boot.der build-manifest.json \
        "$(artifact_name "$version" .efi)" "$(artifact_name "$version" .root.raw)" "$(artifact_name "$version" .raw)"; do
        [ -s "$artifacts/$file" ] || fatal "Missing artifact: $artifacts/$file"
    done
}

# read_root_hash <file>: the SHA-256 root hash the file holds.
read_root_hash() {
    local root_hash
    root_hash=$(tr -d '\n' < "$1")
    [[ $root_hash =~ ^[0-9a-f]{64}$ ]] || fatal "root.hash does not hold a SHA-256 root hash"
    echo "$root_hash"
}

verify_build() {
    local artifacts=$1 version=$2 root_hash=$3 workdir=$4
    local uki root_image disk_image certificate=$workdir/boot.crt fingerprint
    uki=$artifacts/$(artifact_name "$version" .efi)
    root_image=$artifacts/$(artifact_name "$version" .root.raw)
    disk_image=$artifacts/$(artifact_name "$version" .raw)

    openssl x509 -inform der -in "$artifacts/boot.der" -out "$certificate" 2> /dev/null || fatal "boot.der is not a certificate"
    fingerprint=$(certificate_sha256 pem "$certificate") || fatal "Cannot read the fingerprint of boot.der"

    verify_uki_pins_root_hash "$uki" "$root_hash"
    verify_uki_identity "$uki" "$version"
    verify_uki_signature "$uki" "$certificate"
    verify_build_manifest "$artifacts/build-manifest.json" "$uki" "$version" "$root_hash" "$fingerprint"
    verify_root_hash_signature "$artifacts/root.verity-sig" "$root_hash" "$certificate" "$fingerprint" "$workdir"
    verify_verity_tree "$artifacts" "$root_hash"
    verify_root_image "$root_image" "$artifacts" "$version" "$root_hash" "$workdir"
    verify_disk_image "$disk_image" "$root_image" "$uki" "$workdir"
}

# read_uki_section <uki> <section>: the content of a PE section. It reads; only sbverify authenticates.
read_uki_section() {
    python3 -I "$SCRIPT_DIR/uki-section.py" "$1" "$2"
}

# The command line must name the root hash exactly once, as a whole argument: a second roothash= or a hash
# that only contains the expected one would boot something else than what is staged.
verify_uki_pins_root_hash() {
    local uki=$1 root_hash=$2 command_line argument
    local -a pinned=()
    command_line=$(read_uki_section "$uki" .cmdline) || fatal "Cannot read the command line of $uki"
    for argument in $command_line; do
        [[ $argument != roothash=* ]] || pinned+=("${argument#roothash=}")
    done
    if [ "${#pinned[@]}" -ne 1 ] || [ "${pinned[0]}" != "$root_hash" ]; then
        fatal "$uki does not pin root hash $root_hash: the artifacts come from different builds"
    fi
}

verify_uki_identity() {
    local uki=$1 version=$2 os_release field
    os_release=$(read_uki_section "$uki" .osrel) || fatal "Cannot read the os-release of $uki"
    for field in "IMAGE_ID=$IMAGE_NAME" "IMAGE_VERSION=$version" "VARIANT_ID=$VARIANT"; do
        grep --quiet --line-regexp --fixed-strings "$field" <<< "$os_release" \
            || fatal "$uki is not $field: it was built as another image"
    done
}

verify_uki_signature() {
    local uki=$1 certificate=$2
    sbverify --cert "$certificate" "$uki" > /dev/null || fatal "$uki is not signed with boot.der or has been modified"
}

# The manifest travels with the release as the record of the build, so it must describe these artifacts:
# the same image, root hash, kernel and certificate, and the revision the workflow built when it names one.
verify_build_manifest() {
    local manifest=$1 uki=$2 version=$3 root_hash=$4 fingerprint=$5 kernel
    kernel=$(read_uki_section "$uki" .uname) || fatal "Cannot read the kernel version of $uki"
    jq --exit-status --slurp \
        --arg image "$IMAGE_NAME" --arg variant "$VARIANT" --arg arch "$IMAGE_ARCH" --arg version "$version" \
        --arg hash "$root_hash" --arg cert "$fingerprint" --arg kernel "$kernel" --arg revision "${GITHUB_SHA:-}" '
        length == 1 and (.[0]
            | .image == $image and .variant == $variant and .architecture == $arch and .version == $version
            and .root_hash == $hash
            and .kernel == $kernel and $kernel != ""
            and (.boot_certificate_sha256 | gsub(":"; "") | ascii_downcase) == $cert
            and (.git_revision | test("^([a-f0-9]{64}|unknown)$"))
            and ($revision == "" or .git_revision == $revision))' "$manifest" > /dev/null \
        || fatal "$manifest does not match the build"
}

# The signature partition is a JSON document padded with zeros: it must name this root hash and this
# certificate, and its PKCS#7 signature must be the certificate's signature of the hash.
verify_root_hash_signature() {
    local signature_file=$1 root_hash=$2 certificate=$3 fingerprint=$4 workdir=$5 document
    document=$(tr -d '\0' < "$signature_file")
    if ! [[ $document =~ \"rootHash\":\"([0-9a-f]+)\" ]] || [ "${BASH_REMATCH[1]}" != "$root_hash" ]; then
        fatal "root.verity-sig does not sign root hash $root_hash"
    fi
    if ! [[ $document =~ \"certificateFingerprint\":\"([0-9a-f]+)\" ]] || [ "${BASH_REMATCH[1]}" != "$fingerprint" ]; then
        fatal "root.verity-sig names another certificate than boot.der"
    fi
    [[ $document =~ \"signature\":\"([A-Za-z0-9+/=]+)\" ]] || fatal "root.verity-sig carries no signature"
    base64 --decode <<< "${BASH_REMATCH[1]}" > "$workdir/root.p7s" || fatal "The signature in root.verity-sig is not base64"
    printf '%s' "$root_hash" > "$workdir/root.hash"
    openssl smime -verify -binary -inform der -in "$workdir/root.p7s" -content "$workdir/root.hash" \
        -certfile "$certificate" -nointern -noverify -out /dev/null 2> /dev/null \
        || fatal "The signature in root.verity-sig is not boot.der's signature of the root hash"
}

verify_verity_tree() {
    local artifacts=$1 root_hash=$2
    veritysetup verify "$artifacts/root.erofs" "$artifacts/root.verity" "$root_hash" > /dev/null 2>&1 \
        || fatal "root.erofs and root.verity do not match root hash $root_hash"
}

# The root image must hold the verified root, hash tree and signature, in partitions named after the root
# hash: the initrd finds the image by those identifiers, and a host that downloads it runs what is in it.
verify_root_image() {
    local root_image=$1 artifacts=$2 version=$3 root_hash=$4 workdir=$5
    local partition_table=$workdir/root-image.json root_uuid verity_uuid
    root_uuid=$(root_partition_uuid "$root_hash")
    verity_uuid=$(verity_partition_uuid "$root_hash")
    sfdisk --json "$root_image" > "$partition_table" || fatal "$root_image has no partition table"
    jq --exit-status '.partitiontable.partitions | length == 3' "$partition_table" > /dev/null \
        || fatal "$root_image does not hold exactly a root, a hash tree and a signature"

    verify_partition_holds "$root_image" "$partition_table" uuid "$root_uuid" "$artifacts/root.erofs"
    verify_partition_holds "$root_image" "$partition_table" uuid "$verity_uuid" "$artifacts/root.verity"
    verify_partition_holds "$root_image" "$partition_table" name "root-$version-verity-sig" "$artifacts/root.verity-sig"
}

# The disk image must hold that same root image, as a file only root may replace and as the only one, and
# the same UKI on its ESP, or a host installed from it would run another system than the one its updates
# continue. The file systems are read without mounting them.
verify_disk_image() {
    local disk_image=$1 root_image=$2 uki=$3 workdir=$4
    local partition_table=$workdir/gpt.json esp_start images_start listing name=${root_image##*/} mode owner group
    sfdisk --json "$disk_image" > "$partition_table" || fatal "$disk_image has no partition table"

    images_start=$(partition_start_bytes "$partition_table" type "$IMAGES_PARTITION_TYPE" 1) || fatal "$disk_image has no single images partition"
    listing=$(debugfs -R 'ls -l /' "$disk_image?offset=$images_start" 2> /dev/null) || fatal "Cannot read the images partition of $disk_image"
    [ "$(grep --count '\.root\.raw$' <<< "$listing")" -eq 1 ] || fatal "The images partition of $disk_image does not hold exactly one root image"
    read -r _ mode _ owner group _ <<< "$(grep --fixed-strings " $name" <<< "$listing")"
    [ "$mode $owner $group" = "100444 0 0" ] || fatal "The root image on $disk_image is not a read-only file of root"
    debugfs -R "cat /$name" "$disk_image?offset=$images_start" 2> /dev/null | cmp --silent - "$root_image" \
        || fatal "$disk_image does not hold ${name}"

    esp_start=$(partition_start_bytes "$partition_table" type "$ESP_PARTITION_TYPE" 1) || fatal "$disk_image has no single ESP"
    mcopy -i "$disk_image@@$esp_start" "::/EFI/Linux/${uki##*/}" - | cmp --silent - "$uki" \
        || fatal "The disk ESP does not contain the staged UKI"
}

# partition_start_bytes <sfdisk-json> <field> <value> <minimum-bytes>: where the one partition whose <field>
# is <value> starts. Fails when none or several match, or when it is smaller than <minimum-bytes>.
# sfdisk counts in sectors, whose size the table states; everything here is in bytes.
partition_start_bytes() {
    local partition_table=$1 field=$2 value=$3 minimum_bytes=$4
    jq --exit-status --raw-output --arg field "$field" --arg value "$value" --argjson bytes "$minimum_bytes" '
        .partitiontable | .sectorsize as $sector
        | [.partitions[] | select(((.[$field] // "") | ascii_downcase) == $value)]
        | select(length == 1 and .[0].size * $sector >= $bytes)
        | .[0].start * $sector' "$partition_table"
}

# verify_partition_holds <image> <sfdisk-json> <field> <value> <content>: the one partition of the image whose
# <field> is <value> starts with exactly the bytes of the file.
verify_partition_holds() {
    local disk_image=$1 partition_table=$2 field=$3 value=$4 content=$5 content_bytes start_bytes
    content_bytes=$(stat -c %s "$content")
    start_bytes=$(partition_start_bytes "$partition_table" "$field" "$value" "$content_bytes") \
        || fatal "$disk_image has no matching partition $value: it belongs to another build"
    cmp --silent --bytes="$content_bytes" --ignore-initial="$start_bytes:0" "$disk_image" "$content" \
        || fatal "$disk_image does not hold ${content##*/}"
}

# --- 2. stage --------------------------------------------------------------------------------------------

compress() {
    local source=$1 target=$2 zstd_level=$3
    zstd --quiet --force "-$zstd_level" --threads=0 -o "$target" "$source"
}

# What sysupdate downloads: the root image it puts on the images partition, and the UKI it copies to the ESP.
stage_update_files() {
    local artifacts=$1 directory=$2 version=$3 zstd_level=$4
    compress "$artifacts/$(artifact_name "$version" .root.raw)" "$directory/$(artifact_name "$version" .root.raw.zst)" "$zstd_level"
    cp "$artifacts/$(artifact_name "$version" .efi)" "$directory/"
}

# What the installer downloads: the whole disk, in parts when one file would exceed the release limit.
stage_install_image() {
    local artifacts=$1 directory=$2 version=$3 zstd_level=$4 compressed
    compressed=$directory/$(artifact_name "$version" .raw.zst)
    compress "$artifacts/$(artifact_name "$version" .raw)" "$compressed" "$zstd_level"
    if [ "$(stat -c %s "$compressed")" -le "$ASSET_LIMIT_BYTES" ]; then
        return
    fi
    split --bytes="$PART_BYTES" --suffix-length=2 --numeric-suffixes "$compressed" "$compressed.part"
    cat "$compressed".part[0-9][0-9] | cmp --silent - "$compressed" || fatal "The parts of $compressed do not add up to it"
    rm "$compressed"
}

stage_metadata() {
    local artifacts=$1 directory=$2 version=$3
    cp "$artifacts/boot.der" "$directory/"
    cp "$artifacts/build-manifest.json" "$directory/$(artifact_name "$version" .build-manifest.json)"
}

write_checksums() {
    local directory=$1 checksums
    checksums=$(cd "$directory" && sha256sum -- *)
    printf '%s\n' "$checksums" > "$directory/SHA256SUMS"
}

# --- 3. verify the release -------------------------------------------------------------------------------

verify_release() {
    local directory=$1 file
    (cd "$directory" && sha256sum --check --quiet SHA256SUMS) || fatal "$directory does not match its SHA256SUMS"
    for file in "$directory"/*.zst; do
        [ -e "$file" ] || continue
        zstd --test --quiet "$file" || fatal "$file is damaged"
    done
    for file in "$directory"/*.part*; do
        [ -e "$file" ] || continue
        if [[ $file == *.part00 ]]; then
            verify_parts "$file"
        elif [ ! -e "${file%.part*}.part00" ]; then
            fatal "${file##*/} has no first part"
        fi
    done
    for file in "$directory"/*; do
        [ "$(stat -c %s "$file")" -le "$ASSET_LIMIT_BYTES" ] || fatal "$file exceeds the size of a release file"
    done
}

# verify_parts <first-part>: the parts must be numbered without a gap and decompress as one stream.
verify_parts() {
    local prefix=${1%00} index=0 part expected image=${1%.part00}
    local -a parts=()
    for part in "$prefix"[0-9][0-9]; do
        expected=$prefix$(printf '%02d' "$index")
        [ "$part" = "$expected" ] || fatal "${part##*/} is out of sequence: a part is missing"
        parts+=("$part")
        index=$((index + 1))
    done
    cat "${parts[@]}" | zstd --test --quiet || fatal "The parts of ${image##*/} are not one complete image"
}

# Rename the whole directory on the same filesystem. Moving individual files would
# expose a partial release, and would not notice a file added after the empty check.
publish_staged_files() {
    local staging=$1 release=$2
    mv -T -- "$staging" "$release"
}

main() {
    [ "$#" -eq 3 ] || fatal "$USAGE"
    local artifacts=$1 release=$2 version=$3 root_hash zstd_level

    validate_version "$version"
    require_empty_directory "$release"
    zstd_level=$(release_zstd_level)
    workdir=$(mktemp -d)
    trap remove_private_directories EXIT

    require_artifacts "$artifacts" "$version"
    root_hash=$(read_root_hash "$artifacts/root.hash")
    verify_build "$artifacts" "$version" "$root_hash" "$workdir"

    mkdir -p "$(dirname "$release")"
    staging=$(mktemp -d "$(dirname "$release")/.staging.XXXXXX")
    stage_update_files "$artifacts" "$staging" "$version" "$zstd_level"
    stage_install_image "$artifacts" "$staging" "$version" "$zstd_level"
    stage_metadata "$artifacts" "$staging" "$version"
    write_checksums "$staging"

    verify_release "$staging"
    publish_staged_files "$staging" "$release"
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi
