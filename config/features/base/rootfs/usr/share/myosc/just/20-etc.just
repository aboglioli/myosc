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
    relative="{{path}}"
    relative="${relative#/etc/}"
    if [ -n "$relative" ]; then
        diff -u "{{factory}}/$relative" "/etc/$relative"
    else
        diff -rq --no-dereference "{{factory}}" /etc
    fi
    [ $? -le 1 ]

[group('etc')]
etc-reset path: _root
    #!/usr/bin/env bash
    set -euo pipefail
    relative="{{path}}"
    relative="${relative#/etc/}"
    case "/$relative/" in
        *//*|*/../*|*/./*) echo "refusing '{{path}}': give a path below /etc" >&2; exit 1 ;;
    esac
    [ -e "{{upper}}/$relative" ] || [ -L "{{upper}}/$relative" ] || { echo "$relative is not changed on this host."; exit 0; }
    if [ -d "{{upper}}/$relative" ] && [ ! -L "{{upper}}/$relative" ]; then
        echo "$relative is a directory: reset its files one by one, removing the directory empties its listing until reboot." >&2
        exit 1
    fi
    rm -f "{{upper}}/$relative"
    echo "Reboot so the image's version of /etc/$relative shows again."
