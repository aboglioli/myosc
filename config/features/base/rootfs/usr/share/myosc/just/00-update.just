# Updates are A/B: the new root, its verity tree and signature are written to the idle slot, then the
# signed UKI that points at them is written last. systemd-boot counts boot attempts on the new UKI and
# falls back to the previous one if the new system never reports a healthy boot.

sysupdate := "/usr/libexec/myosc/sysupdate"

[group('update')]
update version="": _root
    @/usr/libexec/myosc/update "$@"

[group('update')]
check-update:
    {{sysupdate}} check-new

[group('update')]
versions:
    {{sysupdate}} list

[group('update')]
status:
    @echo "running   $(. /usr/lib/os-release && echo "$IMAGE_VERSION")"
    @echo "slot      $(findmnt --noheadings --output SOURCE /usr 2>/dev/null || findmnt --noheadings --output SOURCE /)"
    @bootctl status --no-pager 2>/dev/null | sed -n '/Boot Loader Entries/,$p' | head -30

# Run the checks that decide whether a new image is kept; changes nothing.
[group('update')]
health: _root
    @/usr/libexec/myosc/health-check

[group('update')]
rollback mode="once": _root
    @/usr/libexec/myosc/rollback "$1"

[group('update')]
boot-sync: _root
    @/usr/libexec/myosc/boot-sync

[group('update')]
vacuum: _root
    /usr/libexec/myosc/esp-check
    {{sysupdate}} vacuum

[private]
_root:
    @/usr/libexec/myosc/require-root
