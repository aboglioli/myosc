[group('users')]
user-create name role="admin" storage="classic": _root
    @/usr/libexec/myosc/user-create "$@"

[group('users')]
user-forget name: _root
    @/usr/libexec/myosc/user-forget "$@"

[group('users')]
root-lock: _root
    @/usr/libexec/myosc/root-lock

[group('users')]
provision: _root
    @/usr/libexec/myosc/provision
