# Scenario tpm: a machine with a TPM. The first boot is healthy and enforcing, a change in /etc is kept as a local
# one, administrators with a classic and with an encrypted home can be created, the data volume is sealed to the TPM
# with a recovery key, and a second disk joins its pool. The second boot opens everything without the bootstrap key
# and without a question.
# Sourced by check-boot.sh, which drives the VM.

# The single-quoted commands below are run by the shell of the VM, not by this one.
# shellcheck disable=SC2016

readonly TEST_USER=checkadmin
readonly TEST_PASSWORD=check-boot-only
readonly HOMED_USER=checkhome
readonly HOMED_PASSWORD=Check-boot-home-4821
readonly POOL_PASSPHRASE=check-boot-pool

check_tpm() {
    echo "check-boot: a machine with a TPM"
    boot_with_second_disk
    check_healthy_boot
    check_fresh_volume
    guest "a change in /etc is recorded as local" "echo check-boot > /etc/check-boot && myosc etc-list | grep --quiet --extended-regexp '^local +check-boot$'"
    guest "the change shows in the comparison with the image" "myosc etc-diff | grep --quiet check-boot"
    check_classic_administrator
    check_homed_administrator
    guest "a disk is refused before the data volume is sealed" "! myosc pool-add /dev/vdb"
    seal_to_tpm
    guest "sealing again changes nothing" "myosc data-seal | grep --quiet 'nothing to do'"
    answer "a second disk joined the data pool" "myosc pool-add /dev/vdb" 300 \
        "to confirm: " /dev/vdb "New passphrase[^\n]*: " "$POOL_PASSPHRASE" "Repeat it: " "$POOL_PASSPHRASE"
    guest "accounts, sealing and the pool caused no denial" '! journalctl --boot --grep "avc: +denied" --quiet --lines=20'

    reboot_guest
    check_opened_through_tpm
    check_sealed_host
    guest "both disks of the pool are there" '[ "$(btrfs filesystem show /var | grep --count devid)" -eq 2 ]'
    check_homed_login "the encrypted home kept its files" "grep --quiet kept ~/check-boot"
    guest "the change in /etc survived the restart" "grep --quiet check-boot /etc/check-boot"
    power_off
}

boot_with_second_disk() {
    local disk=$WORK/pool.raw
    truncate --size=8G "$disk"
    MYOSC_EXTRA_DISK=$disk boot fresh
}

check_classic_administrator() {
    answer "an administrator was created" "myosc user-create $TEST_USER" 120 \
        "New password: " "$TEST_PASSWORD" "Retype new password: " "$TEST_PASSWORD"
    guest "an account of the system is refused as a user name" "! myosc user-create operator < /dev/null && [ \"\$(passwd --status operator | cut -d' ' -f2)\" != P ]"
    guest "the administrator can use sudo" "id -nG $TEST_USER | grep --quiet --word-regexp wheel"
    guest "the administrator has the IDs and the directory for system containers" \
        "[ ! -x /usr/libexec/myosc/container-user-setup ] || { [ \"\$(awk -F: '\$1 == \"$TEST_USER\" { sum += \$3 } END { print sum }' /etc/subuid)\" -ge 1000000 ] && [ -d /srv/users/\$(id -u $TEST_USER) ]; }"
}

check_homed_administrator() {
    answer "an administrator with an encrypted home was created" "myosc user-create $HOMED_USER admin homed" 300 \
        "new password[^\n]*: " "$HOMED_PASSWORD" "\(repeat\)[^\n]*: " "$HOMED_PASSWORD"
    guest "both administrators can log in" "[ \"\$(/usr/libexec/myosc/user-guard administrators | paste -sd' ')\" = '$TEST_USER $HOMED_USER' ]"
    check_homed_login "the encrypted home opens at login" "findmnt --noheadings --output SOURCE ~ | grep --quiet home-$HOMED_USER && echo kept > ~/check-boot"
}

# A login through PAM from an unprivileged account: root would skip the password that unlocks the home.
check_homed_login() {
    answer "$1" "runuser -u $TEST_USER -- su - $HOMED_USER -c '$2'" 120 "(?i)password[^\n]*: " "$HOMED_PASSWORD"
}
