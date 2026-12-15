[group('users')]
user-create $name: _root
    #!/usr/bin/env bash
    set -euo pipefail
    /usr/libexec/myosc/user-guard name-valid "$name"
    groups=wheel
    for group in video render input kvm libvirt incus-admin; do
        getent group "$group" > /dev/null && groups+=",$group"
    done
    useradd --create-home --groups "$groups" "$name"
    passwd "$name"
    echo "$name can log in on the console and use sudo. Add SSH keys to ~$name/.ssh/authorized_keys."
    [ ! -x /usr/libexec/myosc/homebrew-setup ] || echo "To install Homebrew and its tools, log in as $name and run: sudo myosc homebrew"
    [ "$(passwd -S root | cut -d' ' -f2)" = L ] || echo "root still has a password: run 'myosc root-lock' once you have checked that $name can log in."

[group('users')]
user-forget $name: _root
    #!/usr/bin/env bash
    set -euo pipefail
    /usr/libexec/myosc/user-guard name-valid "$name"
    id "$name" > /dev/null
    [ "$(id -u "$name")" -ge 1000 ] || { echo "refusing '$name': not a regular user" >&2; exit 1; }
    /usr/libexec/myosc/user-guard can-forget "$name"
    read -r -p "Delete $name and their home directory? Type the name to confirm: " answer
    [ "$answer" = "$name" ] || { echo "not confirmed" >&2; exit 1; }
    userdel --remove "$name"

[group('users')]
root-lock: _root
    #!/usr/bin/env bash
    set -euo pipefail
    /usr/libexec/myosc/user-guard can-lock-root
    passwd -l root
