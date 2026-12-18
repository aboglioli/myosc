#!/usr/bin/env bash
# Tests that package removal skips packages that are not installed and fails when the package database fails.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/root"

cat > "$WORK/bin/rpm" <<'STUB'
#!/usr/bin/env bash
case " $* " in
    *" --query "*)
        package=${*: -1}
        [ -e "$STUB_DATABASE_BROKEN" ] && { echo "error: cannot open Packages database in /x"; exit 1; }
        grep -qx "$package" "$STUB_INSTALLED" && { echo "$package-1.0-1.fc45.x86_64"; exit 0; }
        echo "package $package is not installed"
        exit 1 ;;
    *" --erase "*)
        echo "${@:6}" >> "$STUB_ERASED" ;;
esac
STUB
chmod +x "$WORK/bin/rpm"
export PATH="$WORK/bin:$PATH" STUB_INSTALLED="$WORK/installed" STUB_ERASED="$WORK/erased" STUB_DATABASE_BROKEN="$WORK/broken"
printf 'one\ntwo\n' > "$WORK/list"

assert_erased() {
    [ "$(cat "$STUB_ERASED" 2> /dev/null || true)" = "$1" ] || { echo "FAIL $2: erased '$(cat "$STUB_ERASED" 2> /dev/null || true)'" >&2; exit 1; }
    rm -f "$STUB_ERASED"
}

printf 'one\ntwo\n' > "$STUB_INSTALLED"
scripts/build/remove-packages.sh "$WORK/root" "$WORK/list" > /dev/null
assert_erased "one two" "all installed"

printf 'two\n' > "$STUB_INSTALLED"
scripts/build/remove-packages.sh "$WORK/root" "$WORK/list" > /dev/null
assert_erased "two" "some installed"

: > "$STUB_INSTALLED"
scripts/build/remove-packages.sh "$WORK/root" "$WORK/list" > /dev/null
assert_erased "" "none installed"

touch "$STUB_DATABASE_BROKEN"
if scripts/build/remove-packages.sh "$WORK/root" "$WORK/list" > /dev/null 2>&1; then
    echo "FAIL broken database: expected a failure" >&2
    exit 1
fi
echo "remove-packages: ok"
