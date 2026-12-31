# Scenario update: from one local build to a newer one, both signed with the same keys. This machine serves the newer
# one, signed with a throwaway key that only the VM trusts. A forged or damaged feed changes nothing, an interrupted
# update leaves the old image bootable and can be repeated, a good update is blessed and can be rolled back, and an
# unhealthy one is given up after its three attempts.
# Sourced by check-boot.sh, which drives the VM.

# The single-quoted commands below are run by the shell of the VM, not by this one.
# shellcheck disable=SC2016

readonly FEED_PORT=${MYOSC_FEED_PORT:-8099}
# The address qemu's user network gives this machine's loopback.
readonly FEED_URL=http://10.0.2.2:$FEED_PORT/

# The staged release being served and the directory of the feed, set by check_update and start_feed.
release=
feed=

check_update() {
    local old new=$1
    old=$(read_installed_version)
    require_newer_version "$new" "$old"
    release=$PWD/out/releases/$VARIANT/$new
    [ -d "$release" ] || scripts/release/stage-release.sh "out/builds/$VARIANT/$new" "$release" "$new"
    start_feed
    check_good_update "$old" "$new"
    check_unhealthy_update "$old" "$new"
}

check_good_update() {
    local old=$1 new=$2
    echo "check-boot: an update that works"
    boot fresh
    runs "the old image runs" "$old"
    trust_feed
    seal_to_tpm
    guest "state was written before the update" "echo kept > /var/check-update && echo kept > /etc/check-update"
    check_refused_feeds "$new"
    check_interrupted_update "$old" "$new"
    check_installed_update "$new"
    check_rollback "$old" "$new"
    power_off
}

check_unhealthy_update() {
    local old=$1 new=$2 attempt
    echo "check-boot: an update that is not healthy"
    boot fresh
    trust_feed
    guest "the new image will fail its health check" "mkdir -p /etc/myosc/health.d && printf '#!/bin/sh\n! grep -q $new /usr/lib/os-release\n' > /etc/myosc/health.d/check-update && chmod +x /etc/myosc/health.d/check-update"
    guest "the old image passes it" "myosc health"
    guest "the update installs" "myosc update" 600
    for attempt in 1 2 3; do
        reboot_guest
        runs "attempt $attempt boots the new image" "$new"
        guest "attempt $attempt is not blessed" "timeout 120 bash -c 'until systemctl is-failed --quiet myosc-health.service; do sleep 1; done' && ls /efi/EFI/Linux | grep --quiet --extended-regexp '_${new}_.*[+]$((3 - attempt))-$attempt'"
    done
    reboot_guest
    runs "the old image returns after three attempts" "$old"
    check_healthy_boot
    power_off
}

### Steps of a good update

check_refused_feeds() {
    local new=$1
    sign_feed forged
    refuse_update "a feed signed by another key is refused" "$new"
    sign_feed trusted
    damage_root
    refuse_update "a damaged root is refused" "$new"
    restore_root
}

check_interrupted_update() {
    local old=$1 new=$2
    : > "$feed/requests"
    guest "an update was started" "systemd-run --quiet myosc update"
    timeout 60 bash -c 'until grep --quiet "root.raw.zst" "$1"; do sleep 0.2; done' bash "$feed/requests" || fail "the update never asked for the root"
    sleep 1
    cut_power
    boot
    runs "the old image boots after a power cut during the update" "$old"
    guest "no boot entry was left by the interrupted update" "! ls /efi/EFI/Linux | grep --quiet --fixed-strings '_${new}_'"
    check_healthy_boot
}

check_installed_update() {
    local new=$1
    guest "the update installs" "myosc update" 600
    guest "the new root image is kept next to the running one" "[ \"\$(ls /run/myosc/images | grep --count '[.]root[.]raw\$')\" -eq 2 ] && ls /run/myosc/images | grep --quiet --fixed-strings '_${new}_'"
    guest "the new image is on trial with three attempts" "ls /efi/EFI/Linux | grep --quiet --extended-regexp '_${new}_.*[+]3([.]|-0)'"
    reboot_guest
    runs "the new image boots" "$new"
    guest "the boot was counted" "[ -e $EFI_BOOT_COUNT_PATH ]"
    guest "the boot was blessed" "timeout 120 bash -c 'until systemctl is-active --quiet systemd-bless-boot.service; do sleep 1; done' && ls /efi/EFI/Linux | grep --fixed-strings '_${new}_' | grep --quiet --invert-match '[+]'"
    check_healthy_boot
    check_opened_through_tpm
    guest "the state survived the update" "grep --quiet kept /var/check-update && grep --quiet kept /etc/check-update"
}

check_rollback() {
    local old=$1 new=$2
    guest "a rollback is requested" "myosc rollback"
    reboot_guest
    runs "the old image runs after the rollback" "$old"
    check_healthy_boot
    check_opened_through_tpm
    reboot_guest
    runs "the next boot returns to the new image" "$new"
}

runs() {
    guest "$1" "grep --quiet --fixed-strings --line-regexp --regexp='IMAGE_VERSION=$2' --regexp='IMAGE_VERSION=\"$2\"' /usr/lib/os-release"
}

# A feed that must not be accepted: the update fails and leaves no boot entry for the new version.
refuse_update() {
    guest "$1" "! myosc update && ! ls /efi/EFI/Linux | grep --quiet --fixed-strings '_$2_'" 600
}

# Ends the VM the way a power failure does, without letting it write anything more.
cut_power() {
    kill -KILL "$(cat "out/$VM_NAME.pid")"
    rm -f "out/$VM_NAME.pid" "$SOCKET"
    sleep 2
}

### The versions

read_installed_version() {
    local image
    image=$(MYOSC_VM_IMAGE='' local_build_image out/builds)
    basename "$(dirname "$image")"
}

require_newer_version() {
    local new=$1 old=$2 newest
    validate_version "$new"
    newest=$(printf '%s\n%s\n' "$old" "$new" | sort --version-sort | tail -n 1)
    { [ "$new" != "$old" ] && [ "$newest" = "$new" ]; } || fail "$new is not newer than the installed $old"
}

### The feed

start_feed() {
    local key server
    feed=$WORK/feed
    mkdir -p "$feed/www" "$feed/gpg"
    ln -s "$release"/* "$feed/www/"
    for key in trusted forged; do
        gpg --homedir "$feed/gpg" --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key "$key" ed25519 sign never
    done
    python3 -m http.server --bind 127.0.0.1 --directory "$feed/www" "$FEED_PORT" > "$feed/requests" 2>&1 &
    server=$!
    curl --silent --fail --retry 10 --retry-connrefused --retry-delay 1 --output /dev/null "http://127.0.0.1:$FEED_PORT/SHA256SUMS" \
        || fail "the update feed did not start"
    kill -0 "$server" 2> /dev/null || fail "port $FEED_PORT is taken: set MYOSC_FEED_PORT"
}

# The VM keeps the shipped definitions and verification; only the address and the trusted key are the test's.
trust_feed() {
    local keyring
    keyring=$(gpg --homedir "$feed/gpg" --batch --export trusted | base64 --wrap=0)
    guest "the VM uses the test feed" "mkdir -p /etc/sysupdate.d /etc/systemd && echo $keyring | base64 --decode > /etc/systemd/import-pubring.pgp \
&& for file in /usr/lib/sysupdate.d/*.transfer; do sed 's|^Path=http.*|Path=$FEED_URL|' \$file > /etc/sysupdate.d/\${file##*/}; done"
}

# sign_feed <key-name>: signs the manifest of the feed with one of the two throwaway keys.
sign_feed() {
    rm -f "$feed/www/SHA256SUMS.gpg"
    gpg --homedir "$feed/gpg" --batch --quiet --pinentry-mode loopback --passphrase '' --local-user "$1" \
        --detach-sign --output "$feed/www/SHA256SUMS.gpg" "$feed/www/SHA256SUMS"
}

# The feed links to the staged release, so the damage goes into a copy.
damage_root() {
    local root
    root=$(find_root)
    rm "$feed/www/$root"
    cp "$release/$root" "$feed/www/$root"
    printf 'damaged' | dd of="$feed/www/$root" bs=1 seek=1000000 conv=notrunc status=none
}

restore_root() {
    local root
    root=$(find_root)
    ln -sf "$release/$root" "$feed/www/$root"
}

find_root() {
    basename "$release"/*.root.raw.zst
}
