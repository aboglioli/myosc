#!/usr/bin/env bash
# Tests the first-boot checklist: each open step is listed with its command, the login message appears only
# while a step is open, and a volume whose state cannot be read counts as open.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin" "$WORK/libexec"
cp config/features/base/rootfs/usr/libexec/myosc/{provision,data-seal} "$WORK/libexec/"
cat > "$WORK/bin/systemd-cryptenroll" <<'STUB'
#!/usr/bin/env bash
[ "$#" -eq 1 ] || exit 1
echo '1 tpm2'
if [ -z "${NO_RECOVERY:-}" ]; then echo '2 recovery'; fi
STUB
cat > "$WORK/bin/cryptsetup" <<'STUB'
#!/usr/bin/env bash
[[ $* == *'--token-only --token-type systemd-tpm2'* ]] || exit 1
[ -z "${BROKEN_TPM:-}" ] || exit 1
echo 'Key slot 1 unlocked.'
STUB
cat > "$WORK/libexec/user-guard" << 'STUB'
#!/usr/bin/env bash
[ -z "${STUB_ADMIN:-}" ] || echo "$STUB_ADMIN"
[ -z "${FAIL_ADMIN:-}" ]
STUB
cat > "$WORK/libexec/data-device" << 'STUB'
#!/usr/bin/env bash
echo /dev/fake
STUB
cat > "$WORK/libexec/bootstrap-key-state" << 'STUB'
#!/usr/bin/env bash
[ -n "${STUB_KEY:-}" ] || exit 1
echo "$STUB_KEY"
STUB
cat > "$WORK/bin/passwd" << 'STUB'
#!/usr/bin/env bash
echo "root ${STUB_ROOT:-P} 2026-01-01"
STUB
cat > "$WORK/bin/id" << 'STUB'
#!/usr/bin/env bash
echo 0
STUB
chmod +x "$WORK"/bin/* "$WORK"/libexec/*
export PATH=$WORK/bin:$PATH MOTD_FILE=$WORK/motd/10-myosc-provision
PROVISION=$WORK/libexec/provision

fail() { echo "FAIL: $*" >&2; exit 1; }

output=$(STUB_KEY="slot 0" "$PROVISION") && fail "a fresh system must have open steps"
for expected in "myosc user-create" "myosc data-seal" "myosc root-lock"; do
    [[ $output == *"$expected"* ]] || fail "the checklist does not name '$expected': $output"
done
output=$(STUB_ADMIN=alice STUB_ROOT=L "$PROVISION") && fail "a volume that cannot be checked must stay open"
[[ $output == *"could not be checked"* ]] || fail "an unreadable volume was not reported"
output=$(STUB_ADMIN=alice STUB_ROOT=L STUB_KEY="slot 0" "$PROVISION") && fail "an unsealed volume must stay open"
[[ $output == *"[done] root is locked"* ]] || fail "a locked root was not recognized"
STUB_ADMIN=alice STUB_ROOT=L STUB_KEY=retired "$PROVISION" > /dev/null || fail "a provisioned host still has open steps"

for failure in NO_RECOVERY BROKEN_TPM FAIL_ADMIN; do
    if env "$failure=1" STUB_ADMIN=alice STUB_ROOT=L STUB_KEY=retired "$PROVISION" >/dev/null; then fail "ignored $failure"; fi
done
STUB_KEY="slot 0" "$PROVISION" --motd > /dev/null || fail "writing the login message must not fail the boot"
grep --quiet "myosc data-seal" "$MOTD_FILE" || fail "the login message does not name the open steps"
STUB_ADMIN=alice STUB_ROOT=L STUB_KEY=retired "$PROVISION" --motd > /dev/null
[ ! -e "$MOTD_FILE" ] || fail "the login message stayed after the last step"
echo "provision: ok"
