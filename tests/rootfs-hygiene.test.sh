#!/usr/bin/env bash
# Tests that the factory snapshot removes install leftovers and that verify-rootfs.sh rejects what must not ship.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SNAPSHOT=$PWD/scripts/build/snapshot-factory-etc.sh
CHECK=$PWD/scripts/build/verify-rootfs.sh
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

make_installed_root() {
    local root=$WORK/root
    rm -rf "$root"
    mkdir -p "$root"/{var/lib/dnf,tmp,run,dev,proc,sys,boot,home,srv,efi,etc/ssh,usr/lib/sysimage/libdnf5}
    echo uninitialized > "$root/etc/machine-id"
    echo root > "$root/etc/passwd"
    echo root > "$root/etc/passwd-"
    echo root > "$root/etc/shadow-"
    : > "$root/etc/.pwd.lock"
    echo secret > "$root/etc/brlapi.key"
    echo state > "$root/var/lib/dnf/state"
    echo cache > "$root/tmp/leftover"
    echo state > "$root/usr/lib/sysimage/libdnf5/nevras.toml"
}

make_installed_root
"$CHECK" "$WORK/root" 2> /dev/null && fail "an installed root passed the check"

"$SNAPSHOT" "$WORK/root"
"$CHECK" "$WORK/root" || fail "a snapshotted root did not pass the check"
[ -f "$WORK/root/usr/share/factory/etc/passwd" ] || fail "the factory copy of /etc/passwd is gone"
for leftover in passwd- shadow- .pwd.lock brlapi.key; do
    [ ! -e "$WORK/root/usr/share/factory/etc/$leftover" ] || fail "$leftover was not removed from the factory tree"
done
[ ! -e "$WORK/root/usr/lib/sysimage/libdnf5" ] || fail "the dnf5 state was not removed"

expect_rejected() {
    local description=$1 message
    message=$("$CHECK" "$WORK/root" 2>&1) && fail "$description was accepted"
    [[ $message == *"$2"* ]] || fail "$description: expected '$2' in: $message"
}

make_installed_root
"$SNAPSHOT" "$WORK/root"
echo state > "$WORK/root/var/leftover"
expect_rejected "a file in /var" "/var is not empty"

make_installed_root
"$SNAPSHOT" "$WORK/root"
printf -- '-----BEGIN PRIVATE KEY-----\n' > "$WORK/root/usr/share/factory/etc/service.pem"
expect_rejected "a private key" "private key"

make_installed_root
"$SNAPSHOT" "$WORK/root"
: > "$WORK/root/usr/share/factory/etc/ssh/ssh_host_ed25519_key"
expect_rejected "an ssh host key" "host key"

make_installed_root
"$SNAPSHOT" "$WORK/root"
echo 0123456789abcdef > "$WORK/root/usr/share/factory/etc/machine-id"
expect_rejected "a machine-id" "machine-id"

make_installed_root
"$SNAPSHOT" "$WORK/root"
echo secret > "$WORK/root/usr/share/factory/etc/brlapi.key"
expect_rejected "a shared key" "brlapi.key"

echo "rootfs-hygiene: ok"
