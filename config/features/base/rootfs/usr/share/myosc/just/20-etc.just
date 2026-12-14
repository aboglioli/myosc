factory := "/usr/share/factory/etc"
upper := "/.etc/etc"

[group('etc')]
etc-list: _root
    #!/usr/bin/env bash
    set -euo pipefail
    cd {{upper}}
    find . -mindepth 1 \( -type f -o -type l \) -printf 'changed  %P\n' | sort
    find . -mindepth 1 -type c -printf 'deleted  %P\n' | sort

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
