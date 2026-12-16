#!/usr/bin/env bash
# Boots a selected local image in a throwaway VM and checks the first-boot lifecycle on a running system:
# a healthy enforcing boot (an image written to a disk is not on trial, so marking a boot as good is only
# checked when the entry carries a boot counter), the /etc overlay, an administrator account, sealing the data volume to the TPM
# with a recovery key, and a second boot that unlocks without the bootstrap key and without a prompt. A second
# VM without a TPM is sealed with a passphrase, and its second boot asks for it.
#
# It takes several minutes, needs KVM, OVMF and swtpm, and never touches a real disk: the VM has its own
# disk, firmware variables and TPM under out/, removed at the start of every run. Build the image with
# EXTRA_CMDLINE="console=ttyS0", or the console stays silent and every step times out.
#
# Usage: check-boot.sh [tpm | passphrase]    (default: both, one after the other)
# Environment: MYOSC_VM_IMAGE (default: VARIANT and MYOSC_VERSION), MYOSC_SSH_PORT

# The single-quoted commands below are run by the shell of the VM, not by this one.
# shellcheck disable=SC2016

set -euo pipefail
umask 077

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.."

source config/features/base/rootfs/usr/libexec/myosc/efi-constants.sh

readonly VM_NAME=check-boot
# Keep AF_UNIX paths below the kernel limit even in deeply nested worktrees.
readonly SOCKET=out/$VM_NAME.serial
readonly TEST_USER=checkadmin
readonly TEST_PASSWORD=check-boot-only
readonly TEST_PASSPHRASE=check-boot-passphrase
export MYOSC_VM_NAME=$VM_NAME MYOSC_SERIAL_SOCKET=$SOCKET
passed=0

fail() {
    echo "check-boot: FAIL $*" >&2
    echo "check-boot: the console log is $SOCKET.log" >&2
    exit 1
}

require_tools() {
    local tool
    local -a tools=(qemu-system-x86_64 python3)
    [ "$1" = passphrase ] || tools+=(swtpm)
    for tool in "${tools[@]}"; do
        command -v "$tool" > /dev/null || fail "$tool is not installed"
    done
    [ -w /dev/kvm ] || fail "/dev/kvm is not usable"
    [ -r /usr/share/edk2/ovmf/OVMF_CODE_4M.secboot.qcow2 ] || fail "the OVMF firmware is not installed"
}

stop_vm() {
    [ ! -f "out/$VM_NAME.pid" ] || kill "$(cat "out/$VM_NAME.pid")" 2> /dev/null || true
    rm -f "out/$VM_NAME.pid" "$SOCKET"
}

# guest <description> <command> [timeout]: the command must succeed in the VM.
guest() {
    local description=$1 command=$2 timeout=${3:-120} output
    output=$(scripts/vm-console.py "$SOCKET" run "$command" "$timeout") || fail "$description"$'\n'"$output"
    passed=$((passed + 1))
    echo "ok    $description"
}

boot() {
    ./vm.sh "$@"
    scripts/vm-console.py "$SOCKET" wait-login 900 || fail "the VM did not reach a login prompt"
}

reboot_guest() {
    scripts/vm-console.py "$SOCKET" run "systemctl reboot" 30 > /dev/null || true
    sleep 5
    scripts/vm-console.py "$SOCKET" wait-login 900 || fail "the VM did not come back after the restart"
}

check_healthy_boot() {
    guest "the health check passes" "/usr/libexec/myosc/health-check"
    guest "any counted boot finished blessing" "[ ! -e $EFI_BOOT_COUNT_PATH ] || systemctl is-active --quiet systemd-bless-boot.service"
    guest "no unit failed" 'failed=$(systemctl --failed --no-legend --plain); echo "$failed"; [ -z "$failed" ]'
    guest "SELinux enforces and denied nothing" '[ "$(getenforce)" = Enforcing ] && ! journalctl --boot --grep "avc: +denied" --quiet --lines=20'
    guest "/efi is the boot partition" "/usr/libexec/myosc/esp-check"
    guest "the root cannot be written" "! touch /usr/check-boot 2> /dev/null"
}

check_fresh_volume() {
    guest "the checklist names the open steps" '! myosc provision > /tmp/steps; grep --quiet data-seal /tmp/steps && grep --quiet user-create /tmp/steps'
    guest "the login message names the open steps" "grep --quiet 'not ready for use' /run/motd.d/10-myosc-provision"
    guest "the bootstrap key still opens a fresh volume" '[[ $(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)") == slot* ]]'
}

check_sealed_host() {
    check_healthy_boot
    guest "the bootstrap key stays retired" '[ "$(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)")" = retired ]'
    guest "the checklist no longer asks to seal" '! myosc provision > /tmp/steps; ! grep --quiet "\[todo\].*data-seal" /tmp/steps && grep --quiet root-lock /tmp/steps'
    guest "the security check finds only the open root account" '! myosc security-check > /tmp/security 2>&1; [ "$(grep --count ^FAIL /tmp/security)" -eq 1 ] && grep --quiet "^FAIL  root" /tmp/security'
}

power_off() {
    scripts/vm-console.py "$SOCKET" run "systemctl poweroff" 30 > /dev/null 2>&1 || true
    sleep 5
    stop_vm
}

check_tpm_host() {
    echo "check-boot: a machine with a TPM"
    boot fresh
    check_healthy_boot
    check_fresh_volume
    guest "a change in /etc is recorded as local" "echo check-boot > /etc/check-boot && myosc etc-list | grep --quiet --extended-regexp '^local +check-boot$'"

    scripts/vm-console.py "$SOCKET" answer "myosc user-create $TEST_USER" 120 \
        "New password: " "$TEST_PASSWORD" "Retype new password: " "$TEST_PASSWORD" > /dev/null || fail "the administrator was not created"
    guest "an account of the system is refused as a user name" "! myosc user-create operator < /dev/null && [ \"\$(passwd --status operator | cut -d' ' -f2)\" != P ]"
    guest "the administrator can use sudo" "id -nG $TEST_USER | grep --quiet --word-regexp wheel"
    guest "the administrator has the IDs and the directory for system containers" \
        "[ ! -x /usr/libexec/myosc/container-user-setup ] || { [ \"\$(awk -F: '\$1 == \"$TEST_USER\" { sum += \$3 } END { print sum }' /etc/subuid)\" -ge 1000000 ] && [ -d /srv/users/\$(id -u $TEST_USER) ]; }"

    scripts/vm-console.py "$SOCKET" answer "myosc data-seal" 300 \
        "(?s)Recovery key, shown once:\s+(\S+).*Type 'stored'[^:]*: " stored > /dev/null || fail "the data volume was not sealed"
    passed=$((passed + 1))
    echo "ok    the data volume was sealed"
    guest "the bootstrap key no longer opens the volume" '[ "$(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)")" = retired ]'
    guest "sealing again changes nothing" "myosc data-seal | grep --quiet 'nothing to do'"

    reboot_guest
    guest "the sealed volume opened through the TPM, without a question" "journalctl --boot --grep 'opened through the TPM2 slot' --quiet"
    check_sealed_host
    guest "the change in /etc survived the restart" "grep --quiet check-boot /etc/check-boot"
    power_off
}

check_passphrase_host() {
    local refusal
    echo "check-boot: a machine without a TPM"
    MYOSC_TPM=no boot fresh
    check_healthy_boot
    check_fresh_volume
    # data-seal needs the terminal, so its answer is read from the console instead of a file in the VM.
    refusal=$(scripts/vm-console.py "$SOCKET" run "myosc data-seal" 120) && fail "a machine without a TPM was sealed to one"
    [[ $refusal == *"data-seal --passphrase"* ]] || fail "sealing to a TPM that is not there does not name the passphrase mode"$'\n'"$refusal"
    passed=$((passed + 1))
    echo "ok    sealing to a TPM that is not there names the passphrase mode"
    guest "a failed sealing leaves the bootstrap key" '[[ $(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)") == slot* ]]'

    scripts/vm-console.py "$SOCKET" answer "myosc data-seal --passphrase" 300 \
        "asked at every boot: " "$TEST_PASSPHRASE" "Repeat it: " "$TEST_PASSPHRASE" \
        "(?s)Recovery key, shown once:\s+(\S+).*Type 'stored'[^:]*: " stored > /dev/null || fail "the data volume was not sealed with a passphrase"
    passed=$((passed + 1))
    echo "ok    the data volume was sealed with a passphrase"
    guest "the bootstrap key no longer opens the volume" '[ "$(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)")" = retired ]'
    guest "sealing again changes nothing" "myosc data-seal --passphrase | grep --quiet 'without a TPM2 slot; nothing to do'"

    scripts/vm-console.py "$SOCKET" run "systemctl reboot" 30 > /dev/null || true
    scripts/vm-console.py "$SOCKET" type 900 \
        "enter its passphrase or the recovery key(?s:.*?)Please enter passphrase[^\n]*: " "not-$TEST_PASSPHRASE" \
        "Please enter passphrase[^\n]*: " "$TEST_PASSPHRASE" || fail "the boot did not ask for the passphrase, or not again after a wrong one"
    passed=$((passed + 1))
    echo "ok    the boot asked for the passphrase, and again after a wrong one"
    scripts/vm-console.py "$SOCKET" wait-login 900 || fail "the VM did not come up after the passphrase"
    guest "the volume opened with the passphrase only" "! journalctl --boot --grep 'opened (through the TPM2 slot|with the bootstrap key)' --quiet"
    check_sealed_host
    power_off
}

main() {
    local scenario=${1:-all}
    case $scenario in
        all | tpm | passphrase) ;;
        *) fail "usage: check-boot.sh [tpm | passphrase]" ;;
    esac
    require_tools "$scenario"
    stop_vm
    rm -f "$SOCKET.log"
    trap stop_vm EXIT

    [ "$scenario" = passphrase ] || check_tpm_host
    [ "$scenario" = tpm ] || check_passphrase_host
    echo "check-boot: $passed checks passed"
}

main "$@"
