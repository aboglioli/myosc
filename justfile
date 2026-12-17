# Developer workflow for myosc. Run `just` to list the recipes.

set positional-arguments

mode := "dev"
shellcheck_image := "docker.io/koalaman/shellcheck:v0.11.0"

default:
    @just --list

# Build the image in a mode: dev (fast) or release (best compression).
build mode=mode:
    BUILD_MODE="$1" ./build.sh image

# Build only up to a stage into a local image: rootfs, kernel-modules, initrd or sealed-root.
stage name:
    BUILD_MODE={{mode}} ./build.sh "$1"

# Create the signing and bootstrap keys if missing.
keys:
    ./build.sh keys

# Boot the selected image in qemu; "fresh" starts from a new copy of the disk.
vm *args:
    ./vm.sh "$@"

# Write an image to a USB stick or disk (erases it); default image: the selected local build.
install device *image:
    ./install-to-disk.sh "$@"

# Show how first boot partitions a disk of the given size.
plan size:
    ./plan-partitions.sh "$1"

# Turn the build output into the files an update downloads.
release version:
    #!/usr/bin/env bash
    set -euo pipefail
    source config/image.conf
    variant=${VARIANT:-$DEFAULT_VARIANT}
    scripts/release/stage-release.sh "out/builds/$variant/$1" "out/releases/$variant/$1" "$1"

# Lint the scripts, validate the features and run the tests; needs no build.
check: lint features test

# shellcheck runs from a pinned image, so every machine and CI report the same findings.
lint:
    scripts/check/check-recipes.sh
    podman run --rm --security-opt label=disable --volume "$PWD:/repo:ro" --workdir /repo {{shellcheck_image}} -S style *.sh scripts/*/*.sh tests/*.sh tests/vm/*.sh tests/vm/scenarios/*.sh config/features/*/rootfs/usr/libexec/*/* config/initrd/rootfs/usr/libexec/*/* config/features/*/rootfs/usr/bin/* config/features/*/rootfs/usr/lib/systemd/system-generators/*

features:
    scripts/check/check-features.sh

test:
    #!/usr/bin/env bash
    set -euo pipefail
    for test in tests/*.test.sh; do "$test"; done

# Boot the selected image in throwaway VMs and check first boot, sealing and a second boot, with a TPM and
# without one; takes minutes. A scenario (tpm, passphrase, or update <newer-version>) runs only that one.
check-boot *scenario:
    tests/vm/check-boot.sh "$@"

# Remove the build output and the local stage images.
clean:
    rm -rf out
    -podman rmi -f $(podman images --filter reference='localhost/myosc-*' -q)
