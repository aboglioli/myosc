#!/usr/bin/env bash
# Tests the release steps against a stand-in for gh that keeps releases in a directory: a draft is created
# once, each variant uploads its own files, differing variants and incomplete uploads are refused, a published
# release that holds files is never changed, and "latest" only ever names the newest stable release.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
export GH_STATE=$WORK/github
mkdir -p "$WORK/bin" "$GH_STATE" "$WORK/home"
chmod 700 "$WORK/home"

cat > "$WORK/bin/gh" << 'GH'
#!/usr/bin/env bash
set -euo pipefail
[ -z "${GH_FAILS:-}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
[ "$1" = release ] || exit 2
command=$2
shift 2
if [ "$command" = list ]; then
    for meta in "$GH_STATE"/*/meta; do
        [ -e "$meta" ] || continue
        grep --quiet --line-regexp -e draft=true -e prerelease=true "$meta" || basename "$(dirname "$meta")"
    done
    exit 0
fi
tag=$1
shift
release=$GH_STATE/$tag
if [ "$command" = create ]; then
    mkdir -p "$release/assets"
    printf 'draft=true\nprerelease=%s\n' "$([[ " $* " == *" --prerelease=true "* ]] && echo true || echo false)" > "$release/meta"
    echo "create $tag" >> "$GH_STATE/log"
    exit 0
fi
[ -d "$release" ] || { echo "release not found" >&2; exit 1; }
case $command in
    view)
        if [[ " $* " == *" isDraft "* ]]; then
            sed -n 's/^draft=//p' "$release/meta"
        else
            for asset in "$release"/assets/*; do
                [ -e "$asset" ] || continue
                echo "$(sha256sum < "$asset" | cut -d' ' -f1)  $(basename "$asset")"
            done
        fi
        ;;
    upload)
        for file in "$@"; do
            [ "$file" != --clobber ] || continue
            cp "$file" "$release/assets/"
            [ "$(basename "$file")" != "${GH_TRUNCATES:-}" ] || truncate --size=1 "$release/assets/$(basename "$file")"
            echo "upload $tag $(basename "$file")" >> "$GH_STATE/log"
        done
        ;;
    delete-asset)
        rm "$release/assets/$1"
        echo "delete $tag $1" >> "$GH_STATE/log"
        ;;
    download) cp "$release/assets/$2" "$4/" ;;
    edit)
        if [ "$1" = --draft=true ]; then
            printf 'draft=true\nprerelease=%s\n' "${2#--prerelease=}" > "$release/meta"
            echo "edit $tag $*" >> "$GH_STATE/log"
            exit 0
        fi
        [ "$1" = --draft=false ]
        sed -i 's/^draft=true$/draft=false/' "$release/meta"
        if [ "$2" = --latest=true ]; then echo "$tag" > "$GH_STATE/latest"; fi
        echo "edit $tag $*" >> "$GH_STATE/log"
        ;;
    *) exit 2 ;;
esac
GH
chmod +x "$WORK/bin/gh"
export PATH=$WORK/bin:$PATH

gpg --homedir "$WORK/home" --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key "test manifest" ed25519 sign never
gpg --homedir "$WORK/home" --export > "$WORK/keyring.pgp"
MANIFEST_KEY=$(gpg --homedir "$WORK/home" --batch --pinentry-mode loopback --passphrase '' --export-secret-keys --armor | base64 --wrap=0)
export MANIFEST_KEY KEYRING=$WORK/keyring.pgp

assert_refused() {
    local expected=$1 output
    shift
    if output=$("$@" 2>&1); then
        echo "FAIL: expected a refusal containing '$expected'" >&2
        exit 1
    fi
    [[ $output == *"$expected"* ]] || { echo "FAIL: expected '$expected', got: $output" >&2; exit 1; }
}

assert_log() {
    grep --quiet --line-regexp --fixed-strings "$1" "$GH_STATE/log" || { echo "FAIL: expected the call '$1'" >&2; exit 1; }
}

assert_no_log() {
    ! grep --quiet --fixed-strings "$1" "$GH_STATE/log" || { echo "FAIL: unexpected call '$1'" >&2; exit 1; }
}

# stage <variant> <version> <certificate-content> <dir>
stage() {
    local variant=$1 version=$2 dir=$4
    rm -rf "$dir"
    mkdir -p "$dir"
    echo "$variant root $RANDOM" > "$dir/myosc-${variant}_${version}_x86-64.root.raw.zst"
    echo "$variant uki" > "$dir/myosc-${variant}_${version}_x86-64.efi"
    echo "$3" > "$dir/boot.der"
    (cd "$dir" && sha256sum -- * > SHA256SUMS)
}

assert_refused "Invalid variant" scripts/release/release-variants.sh '../x'
assert_refused "Unknown variant" scripts/release/release-variants.sh server
[ "$(scripts/release/release-variants.sh)" = '["workstation"]' ] || { echo "FAIL: no variant means the default one" >&2; exit 1; }
[ "$(scripts/release/release-variants.sh all)" = '["legacy-nvidia","workstation"]' ] || { echo "FAIL: all variants" >&2; exit 1; }

TAG=2026.12.13.01
assert_refused "Cannot read release" env GH_FAILS=1 scripts/release/draft-release.sh "$TAG"
[ ! -e "$GH_STATE/$TAG" ] || { echo "FAIL: a draft was created although GitHub could not be asked" >&2; exit 1; }
assert_refused "Invalid version" scripts/release/draft-release.sh v1
scripts/release/draft-release.sh "$TAG" > /dev/null
scripts/release/draft-release.sh "$TAG" > /dev/null
[ "$(grep --count "^create $TAG$" "$GH_STATE/log")" -eq 1 ] || { echo "FAIL: the draft was created twice" >&2; exit 1; }

stage workstation "$TAG" certificate "$WORK/workstation"
stage legacy-nvidia "$TAG" certificate "$WORK/legacy-nvidia"
assert_refused "does not hold" env GH_TRUNCATES="myosc-workstation_${TAG}_x86-64.efi" \
    scripts/release/upload-release.sh "$TAG" "$WORK/workstation" workstation legacy-nvidia
# An earlier upload of this variant left a file the staged release no longer holds, as a disk image that
# was split in more parts does.
stale=myosc-workstation_${TAG}_x86-64.raw.zst.part09
echo part > "$WORK/workstation/$stale"
(cd "$WORK/workstation" && sha256sum -- myosc-* boot.der > SHA256SUMS)
scripts/release/upload-release.sh "$TAG" "$WORK/workstation" workstation legacy-nvidia
stage workstation "$TAG" certificate "$WORK/workstation"
scripts/release/upload-release.sh "$TAG" "$WORK/workstation" workstation legacy-nvidia
assert_log "delete $TAG $stale"
assert_no_log "upload $TAG boot.der"
assert_refused "does not hold exactly" scripts/release/publish-release.sh "$TAG" "$WORK/publish" workstation
scripts/release/upload-release.sh "$TAG" "$WORK/legacy-nvidia" legacy-nvidia legacy-nvidia
assert_log "upload $TAG boot.der"

echo extra > "$GH_STATE/$TAG/assets/stray.raw"
assert_refused "does not hold exactly" scripts/release/publish-release.sh "$TAG" "$WORK/publish" workstation legacy-nvidia
rm "$GH_STATE/$TAG/assets/stray.raw"
echo tampered > "$GH_STATE/$TAG/assets/myosc-workstation_${TAG}_x86-64.efi"
assert_refused "with the staged content" scripts/release/publish-release.sh "$TAG" "$WORK/publish" workstation legacy-nvidia
cp "$WORK/workstation/myosc-workstation_${TAG}_x86-64.efi" "$GH_STATE/$TAG/assets/"
assert_no_log "edit $TAG"

mkdir -p "$GH_STATE/2026.12.20.01/assets" && printf 'draft=false\nprerelease=false\n' > "$GH_STATE/2026.12.20.01/meta"
mkdir -p "$GH_STATE/2026.12.21.01-rc.1/assets" && printf 'draft=false\nprerelease=true\n' > "$GH_STATE/2026.12.21.01-rc.1/meta"
echo 2026.12.20.01 > "$GH_STATE/latest"
scripts/release/publish-release.sh "$TAG" "$WORK/publish" workstation legacy-nvidia
assert_log "edit $TAG --draft=false --latest=false"
[ "$(cat "$GH_STATE/latest")" = 2026.12.20.01 ] || { echo "FAIL: an older release took over 'latest'" >&2; exit 1; }
grep --quiet --line-regexp draft=false "$GH_STATE/$TAG/meta" || { echo "FAIL: the release was not published" >&2; exit 1; }
[ -z "$(find "$GH_STATE/$TAG/assets" -name 'SHA256SUMS.*' ! -name SHA256SUMS.gpg)" ] || { echo "FAIL: variant manifests were published" >&2; exit 1; }
gpgv --keyring "$KEYRING" "$GH_STATE/$TAG/assets/SHA256SUMS.gpg" "$GH_STATE/$TAG/assets/SHA256SUMS" 2> /dev/null \
    || { echo "FAIL: the published manifest is not signed" >&2; exit 1; }
(cd "$GH_STATE/$TAG/assets" && sha256sum --check --quiet SHA256SUMS)
[ "$(wc -l < "$GH_STATE/$TAG/assets/SHA256SUMS")" -eq 5 ] || { echo "FAIL: the manifest lists the shared certificate once" >&2; exit 1; }

: > "$GH_STATE/log"
assert_refused "is published, not a draft" scripts/release/upload-release.sh "$TAG" "$WORK/workstation" workstation legacy-nvidia
assert_refused "is published, not a draft" scripts/release/publish-release.sh "$TAG" "$WORK/publish" workstation legacy-nvidia
assert_refused "already published" scripts/release/draft-release.sh "$TAG"
[ ! -s "$GH_STATE/log" ] || { echo "FAIL: a published release was changed" >&2; exit 1; }

# A release created by hand is published before anything was built: empty, it becomes the draft.
BY_HAND=2026.12.20.01-rc.1
mkdir -p "$GH_STATE/$BY_HAND/assets"
printf 'draft=false\nprerelease=false\n' > "$GH_STATE/$BY_HAND/meta"
scripts/release/draft-release.sh "$BY_HAND" > /dev/null
assert_log "edit $BY_HAND --draft=true --prerelease=true"
[ "$(cat "$GH_STATE/$BY_HAND/meta")" = $'draft=true\nprerelease=true' ] || { echo "FAIL: the empty release is not a draft prerelease" >&2; exit 1; }
rm -r "${GH_STATE:?}/$BY_HAND"

NEXT=2026.12.22.01
scripts/release/draft-release.sh "$NEXT" > /dev/null
stage workstation "$NEXT" certificate "$WORK/workstation"
stage legacy-nvidia "$NEXT" other-certificate "$WORK/legacy-nvidia"
scripts/release/upload-release.sh "$NEXT" "$WORK/workstation" workstation legacy-nvidia
scripts/release/upload-release.sh "$NEXT" "$WORK/legacy-nvidia" legacy-nvidia legacy-nvidia
assert_refused "disagree about boot.der" scripts/release/publish-release.sh "$NEXT" "$WORK/publish-next" workstation legacy-nvidia
grep --quiet --line-regexp draft=true "$GH_STATE/$NEXT/meta" || { echo "FAIL: a release with differing variants was published" >&2; exit 1; }
stage legacy-nvidia "$NEXT" certificate "$WORK/legacy-nvidia"
scripts/release/upload-release.sh "$NEXT" "$WORK/legacy-nvidia" legacy-nvidia legacy-nvidia
scripts/release/publish-release.sh "$NEXT" "$WORK/publish-next" workstation legacy-nvidia
assert_log "edit $NEXT --draft=false --latest=true"
[ "$(cat "$GH_STATE/latest")" = "$NEXT" ]
echo "publish-release: ok"
