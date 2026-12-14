[group('network')]
network:
    @nmcli general status
    @nmcli device status

[group('network')]
wifi *args:
    nmcli device wifi "$@"

[group('network')]
firewall:
    @firewall-cmd --get-active-zones
    @firewall-cmd --list-all

[group('network')]
bridge-create *args: _root
    /usr/libexec/myosc/bridge-setup create "$@"

[group('network')]
bridge-status *args:
    /usr/libexec/myosc/bridge-setup status "$@"

[group('network')]
bridge-delete *args: _root
    /usr/libexec/myosc/bridge-setup delete "$@"
