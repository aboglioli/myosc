#!/usr/bin/env bash
# Boots a selected local image in a throwaway VM and checks it on a running system. This file drives the VM and
# holds the checks every scenario shares; each scenario is a file in scenarios/, named after its argument, that
# says at the top what it proves.
#
# It takes several minutes, needs KVM, OVMF and swtpm, and never touches a real disk: the VM has its own
# disk, firmware variables and TPM under out/, removed at the start of every run. Build the image with
# EXTRA_CMDLINE="console=ttyS0", or the console stays silent and every step times out.
#
# Usage: check-boot.sh [tpm | passphrase]    (default: both, one after the other)
#        check-boot.sh update <newer-version>
#            the installed version is MYOSC_VERSION; the newer one is staged into out/releases unless it is there
# Environment: MYOSC_VM_IMAGE (default: VARIANT and MYOSC_VERSION), MYOSC_SSH_PORT,
#              MYOSC_FEED_PORT (loopback port of the update feed, default 8099)

# The single-quoted commands below are run by the shell of the VM, not by this one.
# shellcheck disable=SC2016

set -euo pipefail
umask 077

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/../.."

source config/features/base/rootfs/usr/libexec/myosc/efi-constants.sh

IMAGE_CONFIG=$PWD/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh
# shellcheck source=scripts/lib/version.sh
source scripts/lib/version.sh
# shellcheck source=tests/vm/scenarios/tpm.sh
source tests/vm/scenarios/tpm.sh
# shellcheck source=tests/vm/scenarios/passphrase.sh
source tests/vm/scenarios/passphrase.sh
# shellcheck source=tests/vm/scenarios/update.sh
source tests/vm/scenarios/update.sh

readonly USAGE='usage: check-boot.sh [tpm | passphrase | update <newer-version>]'
readonly VM_NAME=check-boot
# Keep AF_UNIX paths below the kernel limit even in deeply nested worktrees.
readonly SOCKET=out/$VM_NAME.serial
# data-seal shows the recovery key once and waits for the word that confirms it was written down.
readonly RECOVERY_KEY_PROMPT="(?s)Recovery key, shown once:\s+(\S+).*Type 'stored'[^:]*: "
export MYOSC_VM_NAME=$VM_NAME MYOSC_SERIAL_SOCKET=$SOCKET

# Private directory of this run, set by main; scenarios keep their files in it and cleanup removes it.
WORK=
# Checks that passed so far, counted by pass.
passed=0

require_tools() {
    local tool
    local -a tools=(qemu-system-x86_64 python3)
    [ "$1" = passphrase ] || tools+=(swtpm)
    [ "$1" != update ] || tools+=(gpg curl)
    for tool in "${tools[@]}"; do
        command -v "$tool" > /dev/null || fail "$tool is not installed"
    done
    [ -w /dev/kvm ] || fail "/dev/kvm is not usable"
    [ -r /usr/share/edk2/ovmf/OVMF_CODE_4M.secboot.qcow2 ] || fail "the OVMF firmware is not installed"
}

# Ends the VM and the background jobs a scenario started.
cleanup() {
    local job
    stop_vm
    for job in $(jobs -p); do kill "$job" 2> /dev/null || true; done
    [ -z "$WORK" ] || rm -rf -- "$WORK"
}

### Reporting

pass() {
    passed=$((passed + 1))
    echo "ok    $1"
}

fail() {
    echo "check-boot: FAIL $*" >&2
    echo "check-boot: the console log is $SOCKET.log" >&2
    exit 1
}

### Driving the VM

console() {
    tests/vm/vm-console.py "$SOCKET" "$@"
}

# guest <description> <command> [timeout]: the command must succeed in the VM.
guest() {
    local description=$1 command=$2 timeout=${3:-120} output
    output=$(console run "$command" "$timeout") || fail "$description"$'\n'"$output"
    pass "$description"
}

# answer <description> <command> <timeout> [<pattern> <reply>]...: like guest, for a command that asks questions.
answer() {
    local description=$1
    shift
    console answer "$@" > /dev/null || fail "$description"
    pass "$description"
}

boot() {
    ./vm.sh "$@"
    console wait-login 900 || fail "the VM did not reach a login prompt"
}

# The restart is delayed: the command still reports its status, and the caller is reading the console again
# before the system goes down, so nothing the next boot prints is lost.
request_reboot() {
    console run "systemd-run --quiet --on-active=3 systemctl reboot" 30 > /dev/null || fail "the restart was not accepted"
}

reboot_guest() {
    request_reboot
    console wait-login 900 || fail "the VM did not come back after the restart"
}

power_off() {
    console run "systemctl poweroff" 30 > /dev/null 2>&1 || true
    sleep 5
    stop_vm
}

stop_vm() {
    [ ! -f "out/$VM_NAME.pid" ] || kill "$(cat "out/$VM_NAME.pid")" 2> /dev/null || true
    rm -f "out/$VM_NAME.pid" "$SOCKET"
}

### Checks shared by the scenarios

check_healthy_boot() {
    guest "the health check passes" "myosc health"
    guest "any counted boot finished blessing" "[ ! -e $EFI_BOOT_COUNT_PATH ] || systemctl is-active --quiet systemd-bless-boot.service"
    guest "no unit failed" 'failed=$(systemctl --failed --no-legend --plain); echo "$failed"; [ -z "$failed" ]'
    guest "new consoles are kmscon" '[ "$(readlink /etc/systemd/system/autovt@.service)" = /usr/lib/systemd/system/kmsconvt@.service ] && [ "$(systemctl is-enabled getty@.service)" = disabled ]'
    guest "the first terminal has a login" "systemctl is-active --quiet kmsconvt@tty1.service || systemctl is-active --quiet greetd.service"
    guest "SELinux enforces and denied nothing" '[ "$(getenforce)" = Enforcing ] && ! journalctl --boot --grep "avc: +denied" --quiet --lines=20'
    guest "/efi is the boot partition" "/usr/libexec/myosc/esp-check"
    guest "the root cannot be written" "! touch /usr/check-boot 2> /dev/null"
    guest "the root is served from a root image" "losetup --list --noheadings --output BACK-FILE | grep --quiet '[.]root[.]raw\$'"
    guest "every root image is a read-only file of root that the policy knows" "! stat --format '%u:%g %a %C' /run/myosc/images/*.root.raw | grep --quiet --invert-match --line-regexp '0:0 444 system_u:object_r:var_lib_t:s0'"
    guest "the data partition is on the booted disk" '[ "$(lsblk --nodeps --noheadings --paths --output PKNAME "$(/usr/libexec/myosc/data-device)")" = "$(readlink /run/myosc/boot-disk)" ]'
    guest "the images partition is on the booted disk" '[ "$(lsblk --nodeps --noheadings --paths --output PKNAME "$(findmnt --noheadings --output SOURCE /run/myosc/images)")" = "$(readlink /run/myosc/boot-disk)" ]'
    guest "the disk needs no further partitioning" "systemd-repart --dry-run=yes /run/myosc/boot-disk 2>&1 | grep --quiet 'No changes'"
}

check_fresh_volume() {
    guest "the checklist names the open steps" '! myosc provision > /tmp/steps; grep --quiet data-seal /tmp/steps && grep --quiet user-create /tmp/steps'
    guest "the login message names the open steps" "grep --quiet 'not ready for use' /run/motd.d/10-myosc-provision"
    guest "the bootstrap key still opens a fresh volume" '[[ $(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)") == slot* ]]'
}

seal_to_tpm() {
    answer "the data volume was sealed to the TPM" "myosc data-seal" 300 "$RECOVERY_KEY_PROMPT" stored
    check_bootstrap_key_retired
}

check_bootstrap_key_retired() {
    guest "the bootstrap key no longer opens the volume" '[ "$(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)")" = retired ]'
}

check_opened_through_tpm() {
    guest "the sealed volume opened through the TPM, without a question" "journalctl --boot --grep 'opened through the TPM2 slot' --quiet"
}

check_sealed_host() {
    check_healthy_boot
    check_bootstrap_key_retired
    guest "the checklist no longer asks to seal" '! myosc provision > /tmp/steps; ! grep --quiet "\[todo\].*data-seal" /tmp/steps && grep --quiet root-lock /tmp/steps'
    guest "the security check finds only the open root account" '! myosc security-check > /tmp/security 2>&1; [ "$(grep --count ^FAIL /tmp/security)" -eq 1 ] && grep --quiet "^FAIL  root" /tmp/security'
}

main() {
    local scenario=${1:-all}
    case $scenario in
        all | tpm | passphrase) [ "$#" -le 1 ] || fail "$USAGE" ;;
        update) [ "$#" -eq 2 ] || fail "$USAGE" ;;
        *) fail "$USAGE" ;;
    esac
    require_tools "$scenario"
    stop_vm
    rm -f "$SOCKET.log"
    trap cleanup EXIT
    mkdir -p out
    WORK=$(mktemp -d "$PWD/out/.$VM_NAME.XXXXXX")

    case $scenario in
        tpm) check_tpm ;;
        passphrase) check_passphrase ;;
        update) check_update "$2" ;;
        all)
            check_tpm
            check_passphrase
            ;;
    esac
    echo "check-boot: $passed checks passed"
}

main "$@"
