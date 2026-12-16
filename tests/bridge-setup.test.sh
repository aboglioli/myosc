#!/usr/bin/env bash
# Tests the LAN bridge against stand-ins for nmcli, ip and busctl: the addressing of the replaced profile is
# carried over in one change, a bridge that does not come up is rolled back through the NetworkManager
# checkpoint, and deleting the bridge brings back the profile recorded when it was created.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/libexec" "$WORK/state"
cp config/features/base/rootfs/usr/libexec/myosc/bridge-setup "$WORK/libexec/"
cat > "$WORK/libexec/require-root" << 'STUB'
#!/usr/bin/env bash
exit 0
STUB
cat > "$WORK/bin/nmcli" << 'STUB'
#!/usr/bin/env bash
echo "nmcli $*" >> "$STUB_LOG"
case "$*" in
    "-t -f NAME,DEVICE con show --active") echo "Wired:lo" ;;
    "-t -f NAME con show") [ ! -e "$STUB_BRIDGE_UP" ] || echo br0 ;;
    "--get-values connection.uuid connection show Wired") echo 1111-uuid ;;
    "--get-values ipv4.method connection show Wired") echo manual ;;
    "--get-values ipv4.addresses connection show Wired") echo 192.0.2.10/24 ;;
    "--get-values ipv4.gateway connection show Wired") echo 192.0.2.1 ;;
    "--get-values ipv4.dns connection show Wired") printf '192.0.2.53\n192.0.2.54\n' ;;
    "--get-values ipv6.method connection show Wired") echo auto ;;
    --get-values*) echo "" ;;
    "con up br0") [ -n "${STUB_BRIDGE_FAILS:-}" ] || touch "$STUB_BRIDGE_UP" ;;
    "con delete br0") rm -f "$STUB_BRIDGE_UP" ;;
esac
exit 0
STUB
cat > "$WORK/bin/ip" << 'STUB'
#!/usr/bin/env bash
case "$*" in
    "link show br0") [ -e "$STUB_BRIDGE_UP" ] ;;
    "link show lo") exit 0 ;;
    "route show default dev lo") echo "default via 192.0.2.1 dev lo" ;;
    "route show default dev br0") [ ! -e "$STUB_BRIDGE_UP" ] || echo "default via 192.0.2.1 dev br0" ;;
    "-brief addr show dev br0 up scope global") [ ! -e "$STUB_BRIDGE_UP" ] || echo "br0 UP 192.0.2.10/24" ;;
esac
STUB
cat > "$WORK/bin/busctl" << 'STUB'
#!/usr/bin/env bash
echo "busctl ${*: -4}" >> "$STUB_LOG"
[[ " $* " != *" CheckpointCreate "* ]] || echo 'o "/org/freedesktop/NetworkManager/Checkpoint/7"'
STUB
cat > "$WORK/bin/find" << 'STUB'
#!/usr/bin/env bash
[ ! -e "$STUB_BRIDGE_UP" ] || echo lo
STUB
chmod +x "$WORK"/bin/* "$WORK"/libexec/*
export PATH=$WORK/bin:$PATH STATE_DIR=$WORK/state STUB_LOG=$WORK/log STUB_BRIDGE_UP=$WORK/bridge-up UPLINK_TIMEOUT=2
BRIDGE=$WORK/libexec/bridge-setup

fail() { echo "FAIL: $*" >&2; exit 1; }
logged() { grep --quiet --fixed-strings -- "$1" "$WORK/log"; }

: > "$WORK/log"
! STUB_BRIDGE_FAILS=1 "$BRIDGE" create --iface=lo > /dev/null 2>&1 || fail "a bridge without an uplink was accepted"
logged "CheckpointRollback o /org/freedesktop/NetworkManager/Checkpoint/7" || fail "a failed bridge was not rolled back through the checkpoint"
[ ! -e "$WORK/state/bridge-br0.uplink" ] || fail "a failed bridge left its state behind"

: > "$WORK/log"
"$BRIDGE" create --iface=lo > /dev/null 2>&1 || fail "the bridge was not created: $(cat "$WORK/log")"
logged "nmcli connection modify br0 ipv4.method manual ipv4.addresses 192.0.2.10/24 ipv4.gateway 192.0.2.1 ipv4.dns 192.0.2.53,192.0.2.54 ipv6.method auto" \
    || fail "the static addressing was not carried over in one change: $(grep modify "$WORK/log")"
[ "$(grep --count "connection modify" "$WORK/log")" -eq 1 ] || fail "the addressing was applied in several steps"
logged "CheckpointDestroy o /org/freedesktop/NetworkManager/Checkpoint/7" || fail "the checkpoint of a working bridge was not released"
! logged CheckpointRollback || fail "a working bridge was rolled back"
[ "$(cat "$WORK/state/bridge-br0.uplink")" = 1111-uuid ] || fail "the replaced profile was not recorded"

: > "$WORK/log"
"$BRIDGE" delete > /dev/null 2>&1 || fail "the bridge was not deleted"
logged "nmcli con up uuid 1111-uuid" || fail "the profile of the interface was not brought back by its UUID"
! logged "con add type ethernet ifname lo con-name lo" || fail "a DHCP profile replaced the recorded one"
[ ! -e "$WORK/state/bridge-br0.uplink" ] || fail "the state of a deleted bridge was kept"

! "$BRIDGE" create '--name=br0;reboot' > /dev/null 2>&1 || fail "an unsafe bridge name was accepted"
echo "bridge-setup: ok"
