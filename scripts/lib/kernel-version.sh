# Finding the kernel installed in a root directory. Source it; do not execute it.

# shellcheck source=console.sh
source "$(dirname "${BASH_SOURCE[0]}")/console.sh"

# installed_kernel_version <root>: the one kernel the root ships, with its image; fails when there are none or several.
installed_kernel_version() {
    local root=$1 versions
    versions=$(find "$root/usr/lib/modules" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' 2> /dev/null)
    if [ -z "$versions" ] || [ "$(wc -l <<< "$versions")" -ne 1 ]; then
        error "Expected exactly one kernel in $root/usr/lib/modules, found: ${versions//$'\n'/ }"
        return 1
    fi
    if [ ! -s "$root/usr/lib/modules/$versions/vmlinuz" ]; then
        error "The kernel $versions has no vmlinuz"
        return 1
    fi
    echo "$versions"
}
