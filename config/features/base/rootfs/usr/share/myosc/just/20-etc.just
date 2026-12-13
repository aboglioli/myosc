[group('etc')]
etc-list: _root
    @find /.etc/etc -mindepth 1 -not -type d | sed 's|^/.etc/etc||' | sort

[group('etc')]
etc-reset path: _root
    #!/usr/bin/env bash
    set -euo pipefail
    relative="{{trim_start_match(path, '/')}}"
    case "/$relative/" in
        *//*|*/../*|*/./*) echo "refusing '{{path}}': give a path below /etc" >&2; exit 1 ;;
    esac
    [ -n "$relative" ] || { echo "refusing to reset all of /etc" >&2; exit 1; }
    rm -rf "/.etc/etc/$relative"
    echo "Reboot so the image's version of {{path}} shows again."
