# Updates are A/B: the new root, its verity tree and signature are written to the idle slot, then the
# signed UKI that points at them is written last. systemd-boot counts boot attempts on the new UKI and
# falls back to the previous one if the new system never reports a healthy boot.

sysupdate := "/usr/lib/systemd/systemd-sysupdate"

[group('update')]
update *args: _root
    #!/usr/bin/env bash
    set -euo pipefail
    /usr/libexec/myosc/esp-check
    newer=false
    {{sysupdate}} --verify=no check-new > /dev/null && newer=true
    {{sysupdate}} --verify=no {{args}} update
    if [ "$newer" = true ]; then
        bootctl set-default "" || true
        echo "Reboot to run the new version. Check it with 'myosc status'."
    fi

[group('update')]
check-update:
    {{sysupdate}} --verify=no check-new

[group('update')]
versions:
    {{sysupdate}} --verify=no list

[group('update')]
status:
    @echo "running   $(. /usr/lib/os-release && echo "$IMAGE_VERSION")"
    @echo "slot      $(findmnt --noheadings --output SOURCE /usr 2>/dev/null || findmnt --noheadings --output SOURCE /)"
    @bootctl status --no-pager 2>/dev/null | sed -n '/Boot Loader Entries/,$p' | head -30

[group('update')]
rollback mode="once": _root
    @/usr/libexec/myosc/rollback {{mode}}

[group('update')]
boot-sync: _root
    @/usr/libexec/myosc/boot-sync

[group('update')]
vacuum: _root
    {{sysupdate}} --verify=no vacuum

[private]
_root:
    @/usr/libexec/myosc/require-root
