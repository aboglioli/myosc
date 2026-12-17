[group('etc')]
etc-list: _root
    @/usr/libexec/myosc/etc-list

[group('etc')]
etc-diff *path:
    @/usr/libexec/myosc/etc-diff "$@"

[group('etc')]
etc-reset +paths: _root
    /usr/libexec/myosc/etc-reset "$@"

[group('etc')]
etc-reset-queue *action: _root
    /usr/libexec/myosc/etc-reset {{ if action == "cancel" { "--cancel" } else { "--list" } }}
