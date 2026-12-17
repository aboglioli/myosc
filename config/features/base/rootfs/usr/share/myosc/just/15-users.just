[group('users')]
user-create name role="admin" storage="classic": _root
    @/usr/libexec/myosc/user-create "$@"

[group('users')]
user-forget name: _root
    @/usr/libexec/myosc/user-forget "$@"

[group('users')]
root-lock: _root
    #!/usr/bin/env bash
    set -euo pipefail
    exec 8> /run/lock/myosc-accounts.lock
    flock 8
    /usr/libexec/myosc/user-guard can-lock-root
    passwd -l root
    echo "root is locked. Administrators use sudo from their own account."

[group('users')]
provision: _root
    @/usr/libexec/myosc/provision
