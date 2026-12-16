[group('users')]
user-create name role="admin": _root
    @/usr/libexec/myosc/user-create "$@"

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
    echo "root is locked. Administrators use sudo from their own account."

[group('users')]
provision: _root
    @/usr/libexec/myosc/provision
