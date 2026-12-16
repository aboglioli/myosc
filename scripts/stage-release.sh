#!/usr/bin/env bash
# Turns the build artifacts into the files `myosc update` downloads: the root, verity tree and verity
# signature as compressed partition images named with the partition UUID that sysupdate writes into the
# partition table, the signed UKI, the compressed full disk image to install from (split in parts when it
# exceeds the size GitHub accepts for one release file), and the SHA256SUMS manifest of all of them.
#
# The release directory must not exist or must be empty, so files of another build can never be mixed in.
# Never trust a directory name to establish provenance. The UKI must be this version and variant, be signed with the
# shipped certificate and pin the sealed root hash; the hash must be signed by that certificate and match
# the root and its hash tree; and the disk image must hold that same root. The files are verified again
# after they are written.
#
# Usage: stage-release.sh <artifacts-dir> <release-dir> <version>
# Environment: ASSET_LIMIT_BYTES (largest release file, default 2000 MiB), PART_BYTES (size of each part of a
#              disk image above that limit, default 1900 MiB)

set -euo pipefail

SCRIPT_DIR=$(dirname "$(realpath "${BASH_SOURCE[0]}")")
LIB_DIR=$SCRIPT_DIR/lib
IMAGE_CONFIG=${IMAGE_CONFIG:-$SCRIPT_DIR/../config/image.conf}

# shellcheck source=lib/build-profile.sh
source "$LIB_DIR/build-profile.sh"
# shellcheck source=lib/image-identity.sh
source "$LIB_DIR/image-identity.sh"
# shellcheck source=lib/partition-uuid.sh
source "$LIB_DIR/partition-uuid.sh"
# shellcheck source=lib/version.sh
source "$LIB_DIR/version.sh"

readonly ESP_PARTITION_TYPE=c12a7328-f81f-11d2-ba4b-00a0c93ec93b
readonly ASSET_LIMIT_BYTES=${ASSET_LIMIT_BYTES:-$((2000 * 1024 * 1024))}
readonly PART_BYTES=${PART_BYTES:-$((1900 * 1024 * 1024))}
workdir=

compress() {
    zstd --quiet --force "-$(release_zstd_level)" --threads=0 -o "$2" "$1"
}

require_empty_directory() {
    local directory=$1
    [ -z "$(ls -A "$directory" 2> /dev/null)" ] || die "$directory is not empty: stage into a new directory" || return 1
}

require_artifacts() {
    local artifacts=$1 version=$2 file
    for file in root.hash root.erofs root.verity root.verity-sig boot.der build-manifest.json "$(artifact_name "$version" .efi)" "$(artifact_name "$version" .raw)"; do
        [ -s "$artifacts/$file" ] || die "Missing artifact: $artifacts/$file" || return 1
    done
}

require_root_hash() {
    [[ $1 =~ ^[0-9a-f]{64}$ ]] || die "root.hash does not hold a SHA-256 root hash" || return 1
}

# The command line must name the root hash exactly once, as a whole argument: a second roothash= or a hash
# that only contains the expected one would boot something else than what is staged.
require_uki_pins_root_hash() {
    local uki=$1 root_hash=$2 command_line argument
    local -a pinned=()
    command_line=$(python3 -I "$SCRIPT_DIR/uki-section.py" "$uki" .cmdline) || die "Cannot read the command line of $uki" || return 1
    for argument in $command_line; do
        [[ $argument != roothash=* ]] || pinned+=("${argument#roothash=}")
    done
    [ "${#pinned[@]}" -eq 1 ] && [ "${pinned[0]}" = "$root_hash" ] \
        || die "$uki does not pin root hash $root_hash: the artifacts come from different builds" || return 1
}

require_uki_identity() {
    local uki=$1 version=$2 os_release field
    os_release=$(python3 -I "$SCRIPT_DIR/uki-section.py" "$uki" .osrel) || die "Cannot read the os-release of $uki" || return 1
    for field in "IMAGE_ID=$IMAGE_NAME" "IMAGE_VERSION=$version" "VARIANT_ID=$VARIANT"; do
        grep --quiet --line-regexp --fixed-strings "$field" <<< "$os_release" \
            || die "$uki is not $field: it was built as another image" || return 1
    done
}

certificate_fingerprint() {
    local fingerprint
    fingerprint=$(openssl x509 "$@" -noout -fingerprint -sha256 2> /dev/null) || return 1
    tr -d ':' <<< "${fingerprint#*=}" | tr 'A-F' 'a-f'
}

require_uki_signed_by() {
    sbverify --cert "$2" "$1" > /dev/null || die "$1 is not signed with boot.der or has been modified"
}

require_manifest() {
    local manifest=$1 kernel
    kernel=$(python3 -I "$SCRIPT_DIR/uki-section.py" "$2" .uname)
    jq -es --arg image "$IMAGE_NAME" --arg variant "$VARIANT" --arg arch "$IMAGE_ARCH" \
        --arg version "$3" --arg hash "$4" --arg cert "$5" --arg kernel "$kernel" --arg revision "${GITHUB_SHA:-}" '
        length == 1 and (.[0] | .image == $image and .variant == $variant and .architecture == $arch
        and .version == $version and .root_hash == $hash and .kernel == $kernel and $kernel != ""
        and (.boot_certificate_sha256 | gsub(":"; "") | ascii_downcase) == $cert
        and (.git_revision | test("^([a-f0-9]{64}|unknown)$"))
        and ($revision == "" or .git_revision == $revision))' "$manifest" > /dev/null \
        || die "$manifest does not match the build"
}

# The signature partition is a JSON document padded with zeros: it must name this root hash and this
# certificate, and its PKCS#7 signature must be the certificate's signature of the hash.
require_root_hash_signature() {
    local signature_file=$1 root_hash=$2 certificate=$3 expected=$4 workdir=$5 document
    document=$(tr -d '\0' < "$signature_file")
    [[ $document =~ \"rootHash\":\"([0-9a-f]+)\" ]] && [ "${BASH_REMATCH[1]}" = "$root_hash" ] \
        || die "root.verity-sig does not sign root hash $root_hash" || return 1
    [[ $document =~ \"certificateFingerprint\":\"([0-9a-f]+)\" ]] && [ "${BASH_REMATCH[1]}" = "$expected" ] \
        || die "root.verity-sig names another certificate than boot.der" || return 1
    [[ $document =~ \"signature\":\"([A-Za-z0-9+/=]+)\" ]] || die "root.verity-sig carries no signature" || return 1
    base64 --decode <<< "${BASH_REMATCH[1]}" > "$workdir/root.p7s" || die "The signature in root.verity-sig is not base64" || return 1
    printf '%s' "$root_hash" > "$workdir/root.hash"
    openssl smime -verify -binary -inform der -in "$workdir/root.p7s" -content "$workdir/root.hash" \
        -certfile "$certificate" -nointern -noverify -out /dev/null 2> /dev/null \
        || die "The signature in root.verity-sig is not boot.der's signature of the root hash" || return 1
}

require_verity_tree() {
    local artifacts=$1 root_hash=$2
    veritysetup verify "$artifacts/root.erofs" "$artifacts/root.verity" "$root_hash" > /dev/null 2>&1 \
        || die "root.erofs and root.verity do not match root hash $root_hash" || return 1
}

# Work in bytes even on disks with non-512-byte sectors. Refuse ambiguous partitions.
partition_start_bytes() {
    jq -er --arg field "$1" --arg value "$2" --argjson bytes "$3" '
        .partitiontable | .sectorsize as $sector |
        [.partitions[] | select(((.[$field] // "") | ascii_downcase) == $value)] |
        select(length == 1 and .[0].size * $sector >= $bytes) | .[0].start * $sector' "$workdir/gpt.json"
}

# The disk image must hold the same root and hash tree, in partitions named after the root hash, or a host
# installed from it would run another system than the one its updates continue.
require_disk_holds() {
    local image=$1 uuid=$2 content=$3 start
    start=$(partition_start_bytes "${4:-uuid}" "$uuid" "$(stat -c %s "$content")") || die "$image has no matching partition $uuid: it is the disk of another build" || return 1
    cmp --silent --bytes="$(stat -c %s "$content")" --ignore-initial="$start:0" "$image" "$content" \
        || die "$image does not hold $(basename "$content")" || return 1
}

stage_disk_image() {
    local image=$1 release=$2 compressed
    compressed=$release/$(basename "$image").zst
    compress "$image" "$compressed"
    [ "$(stat -c %s "$compressed")" -le "$ASSET_LIMIT_BYTES" ] && return
    split --bytes="$PART_BYTES" --suffix-length=2 --numeric-suffixes "$compressed" "$compressed.part"
    cat "$compressed".part[0-9][0-9] | cmp --silent - "$compressed" || die "The parts of $compressed do not add up to it" || return 1
    rm "$compressed"
}

# verify_parts <first-part>: the parts must be numbered without a gap and decompress as one stream.
verify_parts() {
    local prefix=${1%00} index=0 part
    local -a parts=()
    for part in "$prefix"[0-9][0-9]; do
        [ "$part" = "$prefix$(printf '%02d' "$index")" ] || die "$(basename "$part") is out of sequence: a part is missing" || return 1
        parts+=("$part")
        index=$((index + 1))
    done
    cat "${parts[@]}" | zstd --test --quiet || die "The parts of $(basename "${prefix%.part}") are not one complete image" || return 1
}

verify_release() {
    local release=$1 file
    (cd "$release" && sha256sum --check --quiet SHA256SUMS)
    for file in "$release"/*.zst; do
        [ -e "$file" ] || continue
        zstd --test --quiet "$file" || die "$file is damaged" || return 1
    done
    for file in "$release"/*.part*; do
        [ -e "$file" ] || continue
        [[ $file == *.part00 ]] || [ -e "${file%.part*}.part00" ] || die "$(basename "$file") has no first part" || return 1
        [[ $file != *.part00 ]] || verify_parts "$file" || return 1
    done
    while IFS= read -r file; do
        [ "$(stat -c %s "$file")" -le "$ASSET_LIMIT_BYTES" ] || die "$file exceeds the size of a release file" || return 1
    done < <(find "$release" -type f)
}

main() {
    local artifacts=${1:?usage: stage-release.sh <artifacts-dir> <release-dir> <version>} release=${2:?} version=${3:?}
    local root_hash root_uuid verity_uuid uki image fingerprint
    validate_version "$version"
    require_empty_directory "$release"
    require_artifacts "$artifacts" "$version"
    uki=$artifacts/$(artifact_name "$version" .efi)
    image=$artifacts/$(artifact_name "$version" .raw)
    root_hash=$(tr -d '\n' < "$artifacts/root.hash")
    require_root_hash "$root_hash"
    root_uuid=$(root_partition_uuid "$root_hash")
    verity_uuid=$(verity_partition_uuid "$root_hash")

    workdir=$(mktemp -d)
    trap 'rm -rf "$workdir"' EXIT
    openssl x509 -inform der -in "$artifacts/boot.der" -out "$workdir/boot.crt" 2> /dev/null || die "boot.der is not a certificate"
    fingerprint=$(certificate_fingerprint -in "$workdir/boot.crt")
    require_uki_pins_root_hash "$uki" "$root_hash"
    require_uki_identity "$uki" "$version"
    require_uki_signed_by "$uki" "$workdir/boot.crt"
    require_manifest "$artifacts/build-manifest.json" "$uki" "$version" "$root_hash" "$fingerprint"
    require_root_hash_signature "$artifacts/root.verity-sig" "$root_hash" "$workdir/boot.crt" "$fingerprint" "$workdir"
    require_verity_tree "$artifacts" "$root_hash"
    sfdisk --json "$image" > "$workdir/gpt.json"
    require_disk_holds "$image" "$root_uuid" "$artifacts/root.erofs"
    require_disk_holds "$image" "$verity_uuid" "$artifacts/root.verity"
    require_disk_holds "$image" "root-$version-verity-sig" "$artifacts/root.verity-sig" name
    local esp
    esp=$(partition_start_bytes type "$ESP_PARTITION_TYPE" 1)
    mcopy -i "$image@@$esp" "::/EFI/Linux/$(basename "$uki")" - | cmp --silent - "$uki" \
        || die "The disk ESP does not contain the staged UKI"

    mkdir -p "$release"
    compress "$artifacts/root.erofs" "$release/$(artifact_name "$version" "_${root_uuid}.root.raw.zst")"
    compress "$artifacts/root.verity" "$release/$(artifact_name "$version" "_${verity_uuid}.verity.raw.zst")"
    compress "$artifacts/root.verity-sig" "$release/$(artifact_name "$version" .verity-sig.raw.zst)"
    cp "$uki" "$release/"
    cp "$artifacts/boot.der" "$release/"
    cp "$artifacts/build-manifest.json" "$release/$(artifact_name "$version" .build-manifest.json)"
    stage_disk_image "$image" "$release"

    (cd "$release" && sha256sum -- * | grep -v ' SHA256SUMS$' > SHA256SUMS)
    verify_release "$release"
}

main "$@"
