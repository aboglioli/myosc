# An update adds the new root image next to the running one on the images partition, then writes the
# signed UKI that names it by its root hash last. systemd-boot counts boot attempts on the new UKI and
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
    @echo "images    $(cd /run/myosc/images 2>/dev/null && echo *.root.raw)"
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
