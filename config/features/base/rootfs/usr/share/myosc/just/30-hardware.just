[group('hardware')]
power:
    @powerprofilesctl get
    @for supply in /sys/class/power_supply/*; do echo "$(basename $supply): $(cat $supply/type) $(cat $supply/status 2>/dev/null || cat $supply/online)"; done
    @cat /etc/myosc/power.conf 2>/dev/null || true

[group('hardware')]
firmware-update:
    fwupdmgr refresh --force
    fwupdmgr get-updates || true

[group('hardware')]
hardware:
    @lspci -nnk | grep -A3 -E "VGA|3D|Network|Audio" || true
    @echo
    @grep -m1 "model name" /proc/cpuinfo
    @grep -m1 "microcode" /proc/cpuinfo

[group('hardware')]
headless: _root
    systemctl set-default multi-user.target
    @echo "This host boots without the desktop from the next boot. Undo it with: sudo myosc graphical"

[group('hardware')]
graphical: _root
    systemctl set-default graphical.target
    @echo "This host boots into the desktop from the next boot. Undo it with: sudo myosc headless"
