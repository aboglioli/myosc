# Finding the kernel installed in a root directory. Source it; do not execute it.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

# installed_kernel_version <root>: the one kernel the root ships, with its image; fails when there are none or several.
installed_kernel_version() {
    local root=$1 versions
    versions=$(find "$root/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2> /dev/null)
    [ -n "$versions" ] && [ "$(wc -l <<< "$versions")" -eq 1 ] \
        || die "Expected exactly one kernel in $root/usr/lib/modules, found: ${versions//$'\n'/ }" || return 1
    [ -s "$root/usr/lib/modules/$versions/vmlinuz" ] || die "The kernel $versions has no vmlinuz" || return 1
    echo "$versions"
}
