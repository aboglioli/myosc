#!/usr/bin/env bash
# Tests pool member unlocking: each method (bootstrap key, TPM2, passphrase), unique mapper names per
# container, foreign pools closed, no double open.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

SCRIPT=$PWD/config/initrd/rootfs/usr/libexec/myosc/unlock-pool-members
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir -p "$WORK/bin" "$WORK/mapper" "$WORK/sys" "$WORK/key" "$WORK/tpm" "$WORK/pass"
export WORK MAPPER_DIR=$WORK/mapper SYS_BLOCK=$WORK/sys WAIT_SECONDS=0 PASSPHRASE_ATTEMPTS=3
export BOOTSTRAP_KEY=$WORK/bootstrap.key CRYPTSETUP_ATTACH=$WORK/bin/attach ASK_PASSWORD=$WORK/bin/ask
export PATH=$WORK/bin:$PATH
: > "$BOOTSTRAP_KEY"

cat > "$WORK/bin/lsblk" <<'STUB'
#!/usr/bin/env bash
if [[ ${*: -1} == "$MAPPER_DIR"/* ]]; then
    [ -s "${*: -1}" ] || exit 1
    printf 'btrfs %s\n' "$(cat "${*: -1}")"
    exit 0
fi
cat "$WORK/lsblk.out"
STUB
cat > "$WORK/bin/attach" <<'STUB'
#!/usr/bin/env bash
name=$2 device=${3##*/} keyfile=$4 options=$5
[ ! -e "$MAPPER_DIR/$name" ] || exit 1
[[ $options == *headless=yes* ]] || { echo "attach without headless=yes would prompt" >&2; exit 1; }
if [ "$keyfile" = "$BOOTSTRAP_KEY" ]; then
    [ -e "$WORK/key/$device" ] || exit 1
else
    [[ $options == *tpm2-device=auto* ]] && [ -e "$WORK/tpm/$device" ] || exit 1
fi
cp "$WORK/content/$device" "$MAPPER_DIR/$name"
STUB
cat > "$WORK/bin/cryptsetup" <<'STUB'
#!/usr/bin/env bash
case $1 in
    close) [ -z "${FAIL_CLOSE:-}" ] || exit 1; rm -f "$MAPPER_DIR/$2" ;;
    open)
        [[ $* == *--disable-external-tokens* ]] || exit 1
        entered=$(cat)
        device=${*: -2:1}
        name=${*: -1}
        [ "$entered" = "$(cat "$WORK/pass/${device##*/}" 2> /dev/null)" ] || exit 2
        cp "$WORK/content/${device##*/}" "$MAPPER_DIR/$name"
        ;;
esac
STUB
cat > "$WORK/bin/ask" <<'STUB'
#!/usr/bin/env bash
count=$(cat "$WORK/asked" 2> /dev/null || echo 0)
echo $((count + 1)) > "$WORK/asked"
sed -n "$((count + 1))p" "$WORK/answers"
STUB
cat > "$WORK/bin/btrfs" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "device ready" ] || exit 0
for expected in $(cat "$WORK/expected"); do
    [ -e "$MAPPER_DIR/$expected" ] || exit 1
done
STUB
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/bin/udevadm"
chmod +x "$WORK"/bin/*

reset() {
    rm -rf "$WORK/key" "$WORK/tpm" "$WORK/pass" "$WORK/content" "$WORK/asked" "$WORK/answers" "$MAPPER_DIR" "$SYS_BLOCK"
    mkdir -p "$WORK/key" "$WORK/tpm" "$WORK/pass" "$WORK/content" "$MAPPER_DIR" "$SYS_BLOCK"
    printf 'POOL' > "$MAPPER_DIR/data"
    : > "$WORK/answers"
    : > "$WORK/lsblk.out"
}

member() {
    local device=$1 label=$2 uuid=$3 content=${4:-POOL}
    printf '/dev/%s crypto_LUKS %s %s-0000-0000-0000-000000000000\n' "$device" "$label" "$uuid" >> "$WORK/lsblk.out"
    printf '%s' "$content" > "$WORK/content/$device"
}

asked() { cat "$WORK/asked" 2> /dev/null || echo 0; }

run() {
    "$SCRIPT" > "$WORK/out" 2>&1 || { cat "$WORK/out"; fail "$1"; }
}

run_fails() {
    ! "$SCRIPT" > "$WORK/out" 2>&1 || fail "$1"
}

reset
member sdb1 data-1 aaaaaaaa
touch "$WORK/key/sdb1"
echo data-1-aaaaaaaa > "$WORK/expected"
run "the bootstrap key did not open a member"
[ "$(asked)" -eq 0 ] || fail "the bootstrap key path prompted"

reset
member sdb1 data-1 aaaaaaaa
touch "$WORK/tpm/sdb1"
echo data-1-aaaaaaaa > "$WORK/expected"
run "the TPM2 slot did not open a member"
[ "$(asked)" -eq 0 ] || fail "the TPM2 path prompted"

reset
member sdb1 data-1 aaaaaaaa
member sdc1 data-2 cccccccc
printf 'correct horse' > "$WORK/pass/sdb1"
printf 'correct horse' > "$WORK/pass/sdc1"
printf 'wrong\ncorrect horse\n' > "$WORK/answers"
printf 'data-1-aaaaaaaa\ndata-2-cccccccc\n' > "$WORK/expected"
run "one passphrase did not open two members"
[ "$(asked)" -eq 2 ] || fail "expected a wrong answer then a right one (2 prompts), got $(asked)"

reset
member sdb1 data-1 aaaaaaaa
printf 'secret' > "$WORK/pass/sdb1"
printf 'a\nb\nc\nsecret\n' > "$WORK/answers"
echo data-1-aaaaaaaa > "$WORK/expected"
run_fails "a fourth passphrase attempt was allowed"
[ "$(asked)" -eq 3 ] || fail "expected 3 attempts, got $(asked)"

reset
member sdb1 data-1 aaaaaaaa
member sdc1 data-2 cccccccc
member sdd1 data-3 dddddddd
touch "$WORK/key/sdb1" "$WORK/tpm/sdc1"
printf 'secret' > "$WORK/pass/sdd1"
printf 'secret\n' > "$WORK/answers"
printf 'data-1-aaaaaaaa\ndata-2-cccccccc\ndata-3-dddddddd\n' > "$WORK/expected"
run "a pool mixing key, TPM2 and passphrase members did not assemble"
[ "$(asked)" -eq 1 ] || fail "only the passphrase member should prompt, got $(asked) prompts"

reset
member sdd1 data-1 bbbbbbbb FOREIGN
member sdb1 data-1 aaaaaaaa
member sdc1 data-2 cccccccc
member sde1 other-1 eeeeeeee
printf '/dev/sdf1 ext4 data-3 ffffffff-0000-0000-0000-000000000000\n' >> "$WORK/lsblk.out"
touch "$WORK/key/sdd1" "$WORK/key/sdb1" "$WORK/key/sdc1" "$WORK/key/sde1"
printf 'data-1-aaaaaaaa\ndata-2-cccccccc\n' > "$WORK/expected"
run "a pool with a duplicated label did not assemble"
[ -e "$MAPPER_DIR/data-1-aaaaaaaa" ] || fail "real data-1 member was not kept"
[ ! -e "$MAPPER_DIR/data-1-bbbbbbbb" ] || fail "foreign disk with the same label stayed open"
[ ! -e "$MAPPER_DIR/other-1-eeeeeeee" ] || fail "a container without a data-N label was opened"

reset
member sdb1 data-1 aaaaaaaa
touch "$WORK/key/sdb1"
mkdir -p "$SYS_BLOCK/sdb1/holders"
touch "$SYS_BLOCK/sdb1/holders/dm-9"
echo data-1-aaaaaaaa > "$WORK/expected"
run_fails "a container already backing a mapping was treated as a member"
[ ! -e "$MAPPER_DIR/data-1-aaaaaaaa" ] || fail "a container already backing a mapping was opened again"

reset
member sdb1 data-1 aaaaaaaa
member sdx1 data-7 77777777 FOREIGN
touch "$WORK/key/sdb1"
printf 'secret' > "$WORK/pass/sdx1"
echo data-1-aaaaaaaa > "$WORK/expected"
run "a complete pool did not assemble next to an unrelated locked disk"
[ "$(asked)" -eq 0 ] || fail "a complete pool must not prompt for a disk that is not needed"

reset
member sdb1 data-1 aaaaaaaa
member sdx1 data-7 77777777 FOREIGN
printf 'secret' > "$WORK/pass/sdb1"
printf 'secret' > "$WORK/pass/sdx1"
printf 'secret\n' > "$WORK/answers"
echo data-1-aaaaaaaa > "$WORK/expected"
run "a pool with a passphrase member did not assemble"
[ ! -e "$MAPPER_DIR/data-7-77777777" ] || fail "a foreign disk opened by the passphrase stayed open"

reset
member sdb1 data-1 aaaaaaaa
touch "$WORK/key/sdb1"
: > "$MAPPER_DIR/data"
: > "$WORK/expected"
run_fails 'unknown primary filesystem accepted'
[ ! -e "$MAPPER_DIR/data-1-aaaaaaaa" ]
printf POOL > "$MAPPER_DIR/data"
: > "$WORK/content/sdb1"
run 'unrelated unidentified member blocked a complete pool'
[ ! -e "$MAPPER_DIR/data-1-aaaaaaaa" ]
printf FOREIGN > "$WORK/content/sdb1"
FAIL_CLOSE=yes run_fails 'failure to close a foreign mapping ignored'

reset
member sdb1 data-1 aaaaaaaa
member sdc1 data-2 cccccccc
printf first > "$WORK/pass/sdb1"
printf second > "$WORK/pass/sdc1"
printf 'first\nsecond\n' > "$WORK/answers"
echo 'data-1-aaaaaaaa data-2-cccccccc' > "$WORK/expected"
PASSPHRASE_ATTEMPTS=1 run 'valid distinct credentials exhausted the retry budget'
[ "$(asked)" = 2 ]

echo "unlock-pool-members: ok"
