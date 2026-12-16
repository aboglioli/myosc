factory := "/usr/share/factory/etc"

[group('etc')]
etc-list: _root
    @/usr/libexec/myosc/etc-list

[group('etc')]
etc-diff path="":
    #!/usr/bin/env bash
    set -uo pipefail
    relative="$1"
    relative="${relative#/etc/}"
    if [ -n "$relative" ]; then
        diff -u "{{factory}}/$relative" "/etc/$relative"
    else
        diff -rq --no-dereference "{{factory}}" /etc
    fi
    [ $? -le 1 ]

[group('etc')]
etc-reset +paths: _root
    /usr/libexec/myosc/etc-reset "$@"

[group('etc')]
etc-reset-queue *action: _root
    /usr/libexec/myosc/etc-reset {{ if action == "cancel" { "--cancel" } else { "--list" } }}
