#!/usr/bin/env bash
# Boots a selected local image in a throwaway VM and checks the first-boot lifecycle on a running system:
# a healthy enforcing boot (an image written to a disk is not on trial, so marking a boot as good is only
# checked when the entry carries a boot counter), the /etc overlay, an administrator account, sealing the data volume to the TPM
# with a recovery key, and a second boot that unlocks without the bootstrap key and without a prompt. A second
# VM without a TPM is sealed with a passphrase, and its second boot asks for it. The machine with a TPM also
# gets an account with an encrypted home and a second disk in the data pool.
#
# The update scenario needs two local builds signed with the same keys. It serves the newer one from this
# machine, signed with a throwaway key that only the VM trusts, and checks that a forged or damaged feed
# changes nothing, that an interrupted update leaves the old image bootable, that a good update is blessed and
# can be rolled back, and that an unhealthy one is given up after its three attempts.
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

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")/.."

source config/features/base/rootfs/usr/libexec/myosc/efi-constants.sh

IMAGE_CONFIG=$PWD/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh
# shellcheck source=scripts/lib/version.sh
source scripts/lib/version.sh

readonly USAGE='usage: check-boot.sh [tpm | passphrase | update <newer-version>]'
readonly VM_NAME=check-boot
# Keep AF_UNIX paths below the kernel limit even in deeply nested worktrees.
readonly SOCKET=out/$VM_NAME.serial
readonly TEST_USER=checkadmin
readonly TEST_PASSWORD=check-boot-only
readonly TEST_PASSPHRASE=check-boot-passphrase
readonly HOMED_USER=checkhome
readonly HOMED_PASSWORD=Check-boot-home-4821
readonly POOL_DISK=out/$VM_NAME-pool.raw
readonly POOL_PASSPHRASE=check-boot-pool
readonly FEED_PORT=${MYOSC_FEED_PORT:-8099}
# The address qemu's user network gives this machine's loopback.
readonly FEED_URL=http://10.0.2.2:$FEED_PORT/
feed=
feed_server=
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
    [ "$1" != update ] || tools+=(gpg curl)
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

cut_power() {
    kill -KILL "$(cat "out/$VM_NAME.pid")"
    rm -f "out/$VM_NAME.pid" "$SOCKET"
    sleep 2
}

cleanup() {
    stop_vm
    [ -z "$feed_server" ] || kill "$feed_server" 2> /dev/null || true
    [ -z "$feed" ] || rm -rf -- "$feed"
    rm -f "$POOL_DISK"
}

# guest <description> <command> [timeout]: the command must succeed in the VM.
guest() {
    local description=$1 command=$2 timeout=${3:-120} output
    output=$(scripts/vm-console.py "$SOCKET" run "$command" "$timeout") || fail "$description"$'\n'"$output"
    passed=$((passed + 1))
    echo "ok    $description"
}

# answer <description> <command> <timeout> [<pattern> <reply>]...: like guest, for a command that asks questions.
answer() {
    local description=$1
    shift
    scripts/vm-console.py "$SOCKET" answer "$@" > /dev/null || fail "$description"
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

# A login through PAM from an unprivileged account: root would skip the password that unlocks the home.
check_homed_login() {
    answer "$1" "runuser -u $TEST_USER -- su - $HOMED_USER -c '$2'" 120 "(?i)password[^\n]*: " "$HOMED_PASSWORD"
}

check_tpm_host() {
    echo "check-boot: a machine with a TPM"
    rm -f "$POOL_DISK"
    truncate --size=8G "$POOL_DISK"
    export MYOSC_EXTRA_DISK=$POOL_DISK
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

    answer "an administrator with an encrypted home was created" "myosc user-create $HOMED_USER admin homed" 300 \
        "new password[^\n]*: " "$HOMED_PASSWORD" "\(repeat\)[^\n]*: " "$HOMED_PASSWORD"
    guest "both administrators can log in" "[ \"\$(/usr/libexec/myosc/user-guard administrators | paste -sd' ')\" = '$TEST_USER $HOMED_USER' ]"
    check_homed_login "the encrypted home opens at login" "findmnt --noheadings --output SOURCE ~ | grep --quiet home-$HOMED_USER && echo kept > ~/check-boot"
    guest "a disk is refused before the data volume is sealed" "! myosc pool-add /dev/vdb"

    scripts/vm-console.py "$SOCKET" answer "myosc data-seal" 300 \
        "(?s)Recovery key, shown once:\s+(\S+).*Type 'stored'[^:]*: " stored > /dev/null || fail "the data volume was not sealed"
    passed=$((passed + 1))
    echo "ok    the data volume was sealed"
    guest "the bootstrap key no longer opens the volume" '[ "$(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)")" = retired ]'
    guest "sealing again changes nothing" "myosc data-seal | grep --quiet 'nothing to do'"
    answer "a second disk joined the data pool" "myosc pool-add /dev/vdb" 300 \
        "to confirm: " /dev/vdb "New passphrase[^\n]*: " "$POOL_PASSPHRASE" "Repeat it: " "$POOL_PASSPHRASE"
    guest "accounts, sealing and the pool caused no denial" '! journalctl --boot --grep "avc: +denied" --quiet --lines=20'

    reboot_guest
    guest "both disks of the pool are there" '[ "$(btrfs filesystem show /var | grep --count devid)" -eq 2 ]'
    check_homed_login "the encrypted home kept its files" "grep --quiet kept ~/check-boot"
    guest "the sealed volume opened through the TPM, without a question" "journalctl --boot --grep 'opened through the TPM2 slot' --quiet"
    check_sealed_host
    guest "the change in /etc survived the restart" "grep --quiet check-boot /etc/check-boot"
    power_off
    unset MYOSC_EXTRA_DISK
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

# sign_feed <key-name>: signs the manifest of the feed with one of the two throwaway keys.
sign_feed() {
    rm -f "$feed/www/SHA256SUMS.gpg"
    gpg --homedir "$feed/gpg" --batch --quiet --pinentry-mode loopback --passphrase '' --local-user "$1" \
        --detach-sign --output "$feed/www/SHA256SUMS.gpg" "$feed/www/SHA256SUMS"
}

start_feed() {
    local release=$1 key
    feed=$(mktemp -d "$PWD/out/.feed.XXXXXX")
    mkdir "$feed/www" "$feed/gpg"
    ln -s "$release"/* "$feed/www/"
    for key in trusted forged; do
        gpg --homedir "$feed/gpg" --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key "$key" ed25519 sign never
    done
    python3 -m http.server --bind 127.0.0.1 --directory "$feed/www" "$FEED_PORT" > "$feed/requests" 2>&1 &
    feed_server=$!
    curl --silent --fail --retry 10 --retry-connrefused --retry-delay 1 --output /dev/null "http://127.0.0.1:$FEED_PORT/SHA256SUMS" \
        || fail "the update feed did not start"
    kill -0 "$feed_server" 2> /dev/null || fail "port $FEED_PORT is taken: set MYOSC_FEED_PORT"
}

# The VM keeps the shipped definitions and verification; only the address and the trusted key are the test's.
trust_feed() {
    local keyring
    keyring=$(gpg --homedir "$feed/gpg" --batch --export trusted | base64 --wrap=0)
    guest "the VM uses the test feed" "mkdir -p /etc/sysupdate.d /etc/systemd && echo $keyring | base64 --decode > /etc/systemd/import-pubring.pgp \
&& for file in /usr/lib/sysupdate.d/*.transfer; do sed 's|^Path=http.*|Path=$FEED_URL|' \$file > /etc/sysupdate.d/\${file##*/}; done"
}

runs() {
    guest "$1" "grep --quiet --fixed-strings --line-regexp --regexp='IMAGE_VERSION=$2' --regexp='IMAGE_VERSION=\"$2\"' /usr/lib/os-release"
}

seal_to_tpm() {
    answer "the data volume was sealed" "myosc data-seal" 300 \
        "(?s)Recovery key, shown once:\s+(\S+).*Type 'stored'[^:]*: " stored
}

# A feed that must not be accepted: the update fails and leaves no boot entry for the new version.
refuse_update() {
    guest "$1" "! myosc update && ! ls /efi/EFI/Linux | grep --quiet --fixed-strings '_$2_'" 600
}

check_good_update() {
    local old=$1 new=$2 root
    echo "check-boot: an update that works"
    boot fresh
    runs "the old image runs" "$old"
    trust_feed
    seal_to_tpm
    guest "state was written before the update" "echo kept > /var/check-update && echo kept > /etc/check-update"

    sign_feed forged
    refuse_update "a feed signed by another key is refused" "$new"
    sign_feed trusted
    root=$(basename "$feed"/www/*.root.raw.zst)
    rm "$feed/www/$root"
    cp "$RELEASE_DIR/$root" "$feed/www/$root"
    printf 'damaged' | dd of="$feed/www/$root" bs=1 seek=1000000 conv=notrunc status=none
    refuse_update "a damaged root is refused" "$new"
    rm "$feed/www/$root"
    ln -s "$RELEASE_DIR/$root" "$feed/www/$root"

    : > "$feed/requests"
    guest "an update was started" "systemd-run --quiet myosc update"
    timeout 60 bash -c 'until grep --quiet "root.raw.zst" "$1"; do sleep 0.2; done' bash "$feed/requests" || fail "the update never asked for the root"
    sleep 1
    cut_power
    boot
    runs "the old image boots after a power cut during the update" "$old"
    guest "no boot entry was left by the interrupted update" "! ls /efi/EFI/Linux | grep --quiet --fixed-strings '_${new}_'"
    check_healthy_boot

    guest "the update installs" "myosc update" 600
    guest "the new image is on trial with three attempts" "ls /efi/EFI/Linux | grep --quiet --extended-regexp '_${new}_.*[+]3([.]|-0)'"
    reboot_guest
    runs "the new image boots" "$new"
    guest "the boot was counted" "[ -e $EFI_BOOT_COUNT_PATH ]"
    guest "the boot was blessed" "timeout 120 bash -c 'until systemctl is-active --quiet systemd-bless-boot.service; do sleep 1; done' && ls /efi/EFI/Linux | grep --fixed-strings '_${new}_' | grep --quiet --invert-match '[+]'"
    check_healthy_boot
    guest "the new image unlocks through the TPM" "journalctl --boot --grep 'opened through the TPM2 slot' --quiet"
    guest "the state survived the update" "grep --quiet kept /var/check-update && grep --quiet kept /etc/check-update"

    guest "a rollback is requested" "myosc rollback"
    reboot_guest
    runs "the old image runs after the rollback" "$old"
    check_healthy_boot
    guest "the old image still unlocks through the TPM" "journalctl --boot --grep 'opened through the TPM2 slot' --quiet"
    reboot_guest
    runs "the next boot returns to the new image" "$new"
    power_off
}

check_bad_update() {
    local old=$1 new=$2 attempt
    echo "check-boot: an update that is not healthy"
    boot fresh
    trust_feed
    guest "the new image will fail its health check" "mkdir -p /etc/myosc/health.d && printf '#!/bin/sh\n! grep -q $new /usr/lib/os-release\n' > /etc/myosc/health.d/check-update && chmod +x /etc/myosc/health.d/check-update"
    guest "the old image passes it" "/usr/libexec/myosc/health-check"
    guest "the update installs" "myosc update" 600
    for attempt in 1 2 3; do
        reboot_guest
        runs "attempt $attempt boots the new image" "$new"
        guest "attempt $attempt is not blessed" "timeout 120 bash -c 'until systemctl is-failed --quiet myosc-health.service; do sleep 1; done' && ls /efi/EFI/Linux | grep --quiet --extended-regexp '_${new}_.*[+]$((3 - attempt))-$attempt'"
    done
    reboot_guest
    runs "the old image returns after three attempts" "$old"
    check_healthy_boot
    power_off
}

check_update() {
    local old new=$1 image
    image=$(MYOSC_VM_IMAGE='' local_build_image out/builds)
    old=$(basename "$(dirname "$image")")
    validate_version "$new"
    { [ "$new" != "$old" ] && [ "$(printf '%s\n%s\n' "$old" "$new" | sort --version-sort | tail -n 1)" = "$new" ]; } \
        || fail "$new is not newer than the installed $old"
    readonly RELEASE_DIR=$PWD/out/releases/$VARIANT/$new
    [ -d "$RELEASE_DIR" ] || scripts/stage-release.sh "out/builds/$VARIANT/$new" "$RELEASE_DIR" "$new"
    start_feed "$RELEASE_DIR"
    check_good_update "$old" "$new"
    sign_feed trusted
    check_bad_update "$old" "$new"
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

    case $scenario in
        tpm) check_tpm_host ;;
        passphrase) check_passphrase_host ;;
        update) check_update "$2" ;;
        all)
            check_tpm_host
            check_passphrase_host
            ;;
    esac
    echo "check-boot: $passed checks passed"
}

main "$@"
