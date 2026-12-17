# shellcheck shell=bash
# Source beside a shipped command. Every command that changes accounts takes this one lock first, so two of
# them never decide on the same state at once.
# Usage: lock_accounts   (waits for the lock and holds it until the caller exits)
# Environment: ACCOUNT_LOCK (default /run/lock/myosc-accounts.lock)

readonly ACCOUNT_LOCK=${ACCOUNT_LOCK:-/run/lock/myosc-accounts.lock}

lock_accounts() {
    exec 8> "$ACCOUNT_LOCK"
    flock 8
}
