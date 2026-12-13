[group('users')]
user-create name: _root
    #!/usr/bin/env bash
    set -euo pipefail
    useradd --create-home --groups wheel "{{name}}"
    passwd "{{name}}"
    echo "{{name}} can log in on the console and use sudo. Add SSH keys to ~{{name}}/.ssh/authorized_keys."

[group('users')]
user-forget name: _root
    userdel --remove "{{name}}"
