[group('users')]
user-create name: _root
    #!/usr/bin/env bash
    set -euo pipefail
    groups=wheel
    for group in video render input kvm libvirt incus-admin; do
        getent group "$group" > /dev/null && groups+=",$group"
    done
    useradd --create-home --groups "$groups" "{{name}}"
    passwd "{{name}}"
    echo "{{name}} can log in on the console and use sudo. Add SSH keys to ~{{name}}/.ssh/authorized_keys."
    [ "$(passwd -S root | cut -d' ' -f2)" = L ] || echo "root still has a password: run 'myosc root-lock' once you have checked that {{name}} can log in."

[group('users')]
user-forget name: _root
    #!/usr/bin/env bash
    set -euo pipefail
    id "{{name}}" > /dev/null
    [ "$(id -u "{{name}}")" -ge 1000 ] || { echo "refusing '{{name}}': not a regular user" >&2; exit 1; }
    read -r -p "Delete {{name}} and their home directory? Type the name to confirm: " answer
    [ "$answer" = "{{name}}" ] || { echo "not confirmed" >&2; exit 1; }
    userdel --remove "{{name}}"

[group('users')]
root-lock: _root
    #!/usr/bin/env bash
    set -euo pipefail
    for user in $(getent group wheel | cut -d: -f4 | tr ',' ' '); do
        [ "$(passwd -S "$user" | cut -d' ' -f2)" = PS ] && { passwd -l root; exit 0; }
    done
    echo "no wheel user has a password: run 'myosc user-create <name>' first, or root would be the only way in" >&2
    exit 1
