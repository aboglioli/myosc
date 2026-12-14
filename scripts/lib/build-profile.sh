# What each build mode trades, and how hard each artifact is compressed. Source it; do not execute it.
# Reads BUILD_MODE (release or dev, default release) and optional per-artifact zstd levels (1 to 22):
#   EROFS_ZSTD_LEVEL    the root filesystem            (release 3, dev 1)
#   INITRD_ZSTD_LEVEL   the initrd                     (release 3, dev 3)
#   RELEASE_ZSTD_LEVEL  the files uploaded to a release (release 3, dev 3)
# A higher level shrinks the files by a few percent and multiplies the build time, so the defaults favor time.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

BUILD_MODE=${BUILD_MODE:-release}

build_profile_value() {
    local release_value=$1 dev_value=$2
    case $BUILD_MODE in
        release) echo "$release_value" ;;
        dev) echo "$dev_value" ;;
        *) die "Unknown BUILD_MODE '$BUILD_MODE' (release or dev)" ;;
    esac
}

# zstd_level <override> <release-default> <dev-default>: the override when set, else the mode's default.
zstd_level() {
    local override=$1 level
    level=${override:-$(build_profile_value "$2" "$3")} || return 1
    [[ $level =~ ^[0-9]+$ ]] && [ "$level" -ge 1 ] && [ "$level" -le 22 ] || die "Invalid zstd level '$level' (1 to 22)" || return 1
    echo "$level"
}

erofs_compression() {
    local level
    level=$(zstd_level "${EROFS_ZSTD_LEVEL:-}" 3 1) || return 1
    echo "-zzstd,level=$level"
}

initrd_zstd_level() {
    zstd_level "${INITRD_ZSTD_LEVEL:-}" 3 3
}

release_zstd_level() {
    zstd_level "${RELEASE_ZSTD_LEVEL:-}" 3 3
}
