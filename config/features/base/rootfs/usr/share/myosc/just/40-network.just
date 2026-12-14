[group('network')]
network:
    @nmcli general status
    @nmcli device status

[group('network')]
wifi *args:
    nmcli device wifi {{args}}

[group('network')]
firewall:
    @firewall-cmd --get-active-zones
    @firewall-cmd --list-all

[group('network')]
bridge-create *args: _root
    /usr/libexec/myosc/bridge-setup create {{args}}

[group('network')]
bridge-status *args:
    /usr/libexec/myosc/bridge-setup status {{args}}

[group('network')]
bridge-delete *args: _root
    /usr/libexec/myosc/bridge-setup delete {{args}}
