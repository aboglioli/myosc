[group('security')]
secure-boot:
    @bootctl status --no-pager 2>/dev/null | grep -E "Secure Boot|Setup Mode|TPM2|Measured UKI|Boot into FW" || true
    @mokutil --sb-state 2>/dev/null || true

[group('security')]
verity:
    @veritysetup status root 2>/dev/null || veritysetup status usr 2>/dev/null || echo "no verity device active"
    @echo "signature required: $(cat /sys/module/dm_verity/parameters/require_signatures 2>/dev/null || echo unknown)"

[group('security')]
security-check: _root
    @/usr/libexec/myosc/security-check

[group('security')]
data-seal *mode: _root
    @/usr/libexec/myosc/data-seal "$@"

[group('security')]
pool-add device: _root
    @/usr/libexec/myosc/pool-add "$1"

[group('security')]
pool-status:
    @btrfs filesystem show /var
    @lsblk --output NAME,SIZE,LABEL,FSTYPE | grep -E 'NAME|data' || true

[group('security')]
enroll-keys:
    @bootctl status --no-pager | grep -i "secure boot"
    @echo "Boot certificate: /efi/keys/boot.der, also offered for enrollment under /efi/loader/keys/auto."
    @echo "In Setup Mode systemd-boot can enroll it at the next boot. Firmware differs: some machines need the keys"
    @echo "enrolled by hand in the firmware menu, and replacing the vendor's keys can stop option ROMs from loading."
