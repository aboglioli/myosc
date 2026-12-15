#!/usr/bin/env bash
# Tests homebrew-setup against stubs of getent, runuser, chown, stat, git and brew in a throwaway tree: what it runs, in
# which order, that a second run does nothing, that a failed bundle is retried, and that a foreign prefix is refused.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SETUP=$PWD/config/features/homebrew/rootfs/usr/libexec/myosc/homebrew-setup
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$WORK/bin"
cat > "$WORK/bin/getent" <<STUB
#!/usr/bin/env bash
case "\$2" in
    alice) echo "alice:x:1000:1000::$WORK/home/alice:/bin/bash" ;;
    carol) echo "carol:x:1002:1002::$WORK/home/carol:/bin/bash" ;;
    daemon) echo "daemon:x:2:2::/:/sbin/nologin" ;;
    *) exit 2 ;;
esac
STUB
cat > "$WORK/bin/runuser" <<'STUB'
#!/usr/bin/env bash
shift 3
exec "$@"
STUB
cat > "$WORK/bin/chown" <<'STUB'
#!/usr/bin/env bash
echo "chown $*" >> "$LOG"
STUB
cat > "$WORK/bin/stat" <<'STUB'
#!/usr/bin/env bash
echo "$PREFIX_OWNER"
STUB
cat > "$WORK/bin/git" <<'STUB'
#!/usr/bin/env bash
echo "git $*" >> "$LOG"
destination=${!#}
mkdir -p "$destination/bin"
cat > "$destination/bin/brew" <<'BREW'
#!/usr/bin/env bash
echo "brew $*" >> "$LOG"
case "$1" in
    --version) echo "Homebrew 9.9.9" ;;
    bundle) [ -z "${FAIL_BUNDLE:-}" ] || exit 1 ;;
esac
BREW
chmod +x "$destination/bin/brew"
STUB
chmod +x "$WORK"/bin/*

export PATH=$WORK/bin:$PATH
export LOG=$WORK/log
export PREFIX_OWNER=alice
export HOMEBREW_PARENT=$WORK/linuxbrew
export BREWFILE=$WORK/Brewfile
export BUNDLE_MARKER=$WORK/state/homebrew-bundle.done
: > "$BREWFILE"

run() { : > "$LOG"; "$SETUP" "$@" > "$WORK/out" 2>&1; }

run alice || fail "first run failed: $(cat "$WORK/out")"
[ -x "$HOMEBREW_PARENT/.linuxbrew/bin/brew" ] || fail "bin/brew was not linked"
[ -e "$BUNDLE_MARKER" ] || fail "the bundle marker was not written"
grep -q "^chown 1000:1000 $HOMEBREW_PARENT $HOMEBREW_PARENT/.linuxbrew$" "$LOG" || fail "the prefix was not given to the user: $(cat "$LOG")"
grep -q "^git clone --quiet https://github.com/Homebrew/brew " "$LOG" || fail "brew was not cloned from its repository"
grep -q "^brew bundle install --file $BREWFILE$" "$LOG" || fail "the bundle did not run on the Brewfile"

position() { grep -n -m1 "$1" "$LOG" | cut -d: -f1; }
[ "$(position '^git clone')" -lt "$(position 'brew update --force')" ] || fail "update ran before the clone"
[ "$(position 'brew update --force')" -lt "$(position 'brew bundle')" ] || fail "the bundle ran before the update"
[ "$(position 'brew bundle')" -lt "$(grep -n 'cleanup --prune=all --scrub' "$LOG" | tail -1 | cut -d: -f1)" ] || fail "downloads were not dropped after the bundle"
[ "$(grep -c 'cleanup --prune=all --scrub' "$LOG")" -eq 2 ] || fail "expected a cleanup after the install and after the bundle"
grep -q "^brew autoremove" "$LOG" || fail "orphaned dependencies were not removed"

run alice || fail "second run failed: $(cat "$WORK/out")"
[ ! -s "$LOG" ] || fail "a second run did something: $(cat "$LOG")"

rm "$BUNDLE_MARKER"
run alice || fail "re-running the bundle failed: $(cat "$WORK/out")"
grep -q '^brew bundle' "$LOG" || fail "the bundle did not run again without its marker"
grep -q '^git clone' "$LOG" && fail "an installed Homebrew was cloned again"

rm -rf "$HOMEBREW_PARENT" "$BUNDLE_MARKER"
FAIL_BUNDLE=1 run alice && fail "a failing bundle was reported as success"
[ ! -e "$BUNDLE_MARKER" ] || fail "a failed bundle left its marker"
run alice || fail "the retry after a failed bundle failed: $(cat "$WORK/out")"
grep -q '^git clone' "$LOG" && fail "the retry cloned Homebrew again"
[ -e "$BUNDLE_MARKER" ] || fail "the retry did not write the marker"

mkdir -p "$HOMEBREW_PARENT/.linuxbrew/Homebrew"
rm -f "$HOMEBREW_PARENT/.linuxbrew/bin/brew"
mkdir -p "$WORK/home/carol"
if "$SETUP" carol > "$WORK/out" 2>&1; then
    fail "a prefix owned by another user was accepted"
fi
grep -q "has one owner" "$WORK/out" || fail "the refusal did not explain itself: $(cat "$WORK/out")"

"$SETUP" daemon > "$WORK/out" 2>&1 && fail "a system account was accepted"
"$SETUP" nobody-here > "$WORK/out" 2>&1 && fail "an unknown account was accepted"
"$SETUP" > "$WORK/out" 2>&1 && fail "a missing user was accepted"

echo "homebrew-setup: ok"
