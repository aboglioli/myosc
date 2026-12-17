#!/usr/bin/env bash
# Exercise the real EXIT handler and the passphrase reader without opening any device.
set -euo pipefail
cd "$(dirname "$0")/.."
script=config/features/base/rootfs/usr/libexec/myosc/pool-add
for step in formatting formatted adding; do
    result=0
    output=$(bash -c '
        source "$1"
        cryptsetup() { echo "cryptsetup $*"; }
        btrfs() { echo "btrfs $*"; }
        phase=$2
        opened_mapping=fixture
        trap explain_partial_add EXIT
        exit 17
    ' bash "$script" "$step" 2>&1) || result=$?
    [ "$result" = 17 ]
    [[ $output != *wipefs* ]]
    case $step in
        formatting) [[ $output == *'formatting interrupted'* ]] ;;
        formatted) [[ $output == *'cryptsetup close fixture'* ]] ;;
        adding) [[ $output == *'membership uncertain'* && $output == *'btrfs filesystem show'* && $output != *'cryptsetup close'* ]] ;;
    esac
done

# The passphrase is enrolled as typed, spaces around it included, and one of spaces only is refused.
# shellcheck disable=SC2016
reader='source "$1"; read_passphrase /dev/fixture'
typed=$(printf '  two words  \n  two words  \n' | bash -c "$reader" bash "$script" 2> /dev/null)
[ "$typed" = '  two words  ' ]
if printf '  two words  \ntwo words\n' | bash -c "$reader" bash "$script" > /dev/null 2>&1; then exit 1; fi
if printf '   \n   \n' | bash -c "$reader" bash "$script" > /dev/null 2>&1; then exit 1; fi
# The same device checks run before and after the question. Never call a real disk tool here.
check_disk() {
    bash -s "$script" "$@" <<'CHECK'
source "$1"
disk_kind=$2 signature=$3
is_block_device() { return 0; }
swapon() { :; }
lsblk() {
    case $* in
        *TYPE,RO*) echo "$disk_kind" ;;
        *MOUNTPOINTS*) : ;;
        *PATH*) echo /dev/fixture ;;
        *) exit 1 ;;
    esac
}
wipefs() { echo "$signature"; }
refuse_if_in_use /dev/fixture
CHECK
}
check_disk 'disk 0' ''
for kind in 'part 0' 'disk 1' 'loop 0' ''; do
    if check_disk "$kind" '' 2>/dev/null; then exit 1; fi
done
if check_disk 'disk 0' gpt 2>/dev/null; then exit 1; fi

echo 'pool-add: ok'
