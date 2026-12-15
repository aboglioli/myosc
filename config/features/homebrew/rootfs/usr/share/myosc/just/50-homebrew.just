[group('software')]
homebrew: _root
    #!/usr/bin/env bash
    set -euo pipefail
    /usr/libexec/myosc/homebrew-setup "${SUDO_USER:?run this with sudo from your own account, not from a root shell}"
