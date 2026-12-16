# Reporting failures. Source it; do not execute it.
#
#   error <message>   prints to stderr and returns 1. Libraries use it, and so does any function whose
#                     caller decides what a failure means: `error "..."; return 1`.
#   fatal <message>   prints to stderr and exits 1. Executables only: a library that exits ends its caller,
#                     and inside $(...) an exit ends the substitution, not the script.

error() {
    printf '%s\n' "$*" >&2
    return 1
}

fatal() {
    printf '%s\n' "$*" >&2
    exit 1
}
