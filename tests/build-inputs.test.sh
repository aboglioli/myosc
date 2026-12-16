#!/usr/bin/env bash
# The host validates the same feature list that Podman receives, even with newline separators.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/scripts" "$work/repo/keys" "$work/bin"
cp build.sh "$work/repo/"
cp -R config "$work/repo/"
cp -R scripts/lib "$work/repo/scripts/"

cat > "$work/bin/podman" << 'STUB'
#!/usr/bin/env bash
if [ "$1" = image ]; then
    printf 'sha256:%064d\n' 0
elif [ "$1" = build ]; then
    printf '%s\n' "$@" > "$PODMAN_LOG"
fi
STUB
chmod +x "$work/bin/podman"

# The files only need to exist for local builds; their public identities must still be valid.
openssl req -newkey rsa:2048 -keyout "$work/repo/keys/boot.key" -out "$work/repo/keys/boot.crt" \
    -x509 -days 2 -nodes -subj /CN=test 2> /dev/null
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$work/repo/keys/pcr.key" 2> /dev/null
head -c 32 /dev/urandom > "$work/repo/keys/data.key"

cd "$work/repo"
export PATH="$work/bin:$PATH"
PODMAN_LOG=$work/build.log FEATURES=$'containers\nvirt' ./build.sh rootfs
grep -Fqx -- 'FEATURES=containers virt' "$work/build.log"
grep -Fqx -- 'VARIANT=custom' "$work/build.log"

if output=$(PODMAN_LOG=$work/refused.log FEATURES=$'containers\nnot-a-feature' ./build.sh rootfs 2>&1); then
    echo 'FAIL: a feature on the second line was not validated' >&2
    exit 1
fi
[[ $output == *"Unknown feature 'not-a-feature'"* ]]
[ ! -e "$work/refused.log" ] || { echo 'FAIL: an invalid feature reached Podman' >&2; exit 1; }

env -u FEATURES PODMAN_LOG="$work/default.log" ./build.sh rootfs
grep -Fqx -- 'VARIANT=workstation' "$work/default.log"
grep -Fqx -- "FEATURES=$(sed -n 's/^FEATURES="\(.*\)"$/\1/p' config/variants/workstation.conf)" "$work/default.log"

echo 'build-inputs: ok'
