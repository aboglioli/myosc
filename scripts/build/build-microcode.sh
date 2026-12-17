#!/usr/bin/env bash
# Packs the CPU microcode into the early-initrd archive the kernel applies before anything else runs,
# so a host boots with the vendor's current fixes whichever CPU it has.
#
# Usage: build-microcode.sh <root> <output-cpio>
# Environment: SOURCE_DATE_EPOCH

set -euo pipefail

readonly SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:?set SOURCE_DATE_EPOCH}
readonly EARLY_DIR=kernel/x86/microcode

# require_vendor_payload <root> <archive> <firmware-directory> <archive-file>: when the root ships a vendor's
# microcode files, the archive must contain that vendor's blob, whatever else it holds.
require_vendor_payload() {
    local root=$1 archive=$2 directory=$3 file=$4 listing
    [ -n "$(find "$root/usr/lib/firmware/$directory" -type f -print -quit 2> /dev/null)" ] || return 0
    listing=$(cpio --extract --list --quiet < "$archive" 2> /dev/null)
    [[ $listing == *"$EARLY_DIR/$file"* ]] || { echo "The root ships $directory but the early archive has no $file" >&2; return 1; }
}

main() {
    local root=$1 output=$2 workdir
    workdir=$(mktemp -d)
    mkdir -p "$workdir/$EARLY_DIR"

    cat "$root"/usr/lib/firmware/intel-ucode/* > "$workdir/$EARLY_DIR/GenuineIntel.bin" 2> /dev/null || true
    cat "$root"/usr/lib/firmware/amd-ucode/microcode_amd*.bin > "$workdir/$EARLY_DIR/AuthenticAMD.bin" 2> /dev/null || true
    find "$workdir" -type f -empty -delete

    mkdir -p "$(dirname "$output")"
    (
        cd "$workdir"
        find . -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
        find kernel -print0 | sort -z | cpio --null --create --format=newc --reproducible --quiet > "$output"
    )
    rm -rf "$workdir"
    test -s "$output"
    require_vendor_payload "$root" "$output" intel-ucode GenuineIntel.bin
    require_vendor_payload "$root" "$output" amd-ucode AuthenticAMD.bin
}

main "$@"
