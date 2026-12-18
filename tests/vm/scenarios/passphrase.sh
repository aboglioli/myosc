# Scenario passphrase: a machine without a TPM. Sealing to a TPM that is not there is refused and names the passphrase
# mode, the data volume is sealed with a passphrase, and the second boot asks for it, again after a wrong one.
# Sourced by check-boot.sh, which drives the VM.

# The single-quoted commands below are run by the shell of the VM, not by this one.
# shellcheck disable=SC2016

readonly TEST_PASSPHRASE=check-boot-passphrase

check_passphrase() {
    echo "check-boot: a machine without a TPM"
    MYOSC_TPM=no boot fresh
    check_healthy_boot
    check_fresh_volume
    check_sealing_needs_a_tpm
    answer "the data volume was sealed with a passphrase" "myosc data-seal --passphrase" 300 \
        "asked at every boot: " "$TEST_PASSPHRASE" "Repeat it: " "$TEST_PASSPHRASE" "$RECOVERY_KEY_PROMPT" stored
    check_bootstrap_key_retired
    guest "sealing again changes nothing" "myosc data-seal --passphrase | grep --quiet 'without a TPM2 slot; nothing to do'"

    reboot_with_passphrase
    guest "the volume opened with the passphrase only" "! journalctl --boot --grep 'opened (through the TPM2 slot|with the bootstrap key)' --quiet"
    check_sealed_host
    power_off
}

# data-seal needs the terminal, so its answer is read from the console instead of a file in the VM.
check_sealing_needs_a_tpm() {
    local refusal
    refusal=$(console run "myosc data-seal" 120) && fail "a machine without a TPM was sealed to one"
    [[ $refusal == *"data-seal --passphrase"* ]] || fail "sealing to a TPM that is not there does not name the passphrase mode"$'\n'"$refusal"
    pass "sealing to a TPM that is not there names the passphrase mode"
    guest "a failed sealing leaves the bootstrap key" '[[ $(/usr/libexec/myosc/bootstrap-key-state "$(/usr/libexec/myosc/data-device)") == slot* ]]'
}

reboot_with_passphrase() {
    request_reboot
    console type 900 \
        "enter its passphrase or the recovery key(?s:.*?)Please enter passphrase[^\n]*: " "not-$TEST_PASSPHRASE" \
        "Please enter passphrase[^\n]*: " "$TEST_PASSPHRASE" || fail "the boot did not ask for the passphrase, or not again after a wrong one"
    pass "the boot asked for the passphrase, and again after a wrong one"
    console wait-login 900 || fail "the VM did not come up after the passphrase"
}
