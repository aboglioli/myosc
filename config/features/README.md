Features. One directory per capability; `base` is always part of the image, the others are chosen with
`FEATURES` (default: the features of the variant, `config/variants/<name>.conf`).

    packages.txt       packages to install
    packages.remove    packages removed again after the install, with the dependencies only they needed
    packages.verify    packages that must be installed, or with a leading ! must not be
    rootfs/            files copied onto the root at their final path; {{IMAGE_NAME}}, {{VERSION}},
                       {{IMAGE_ARCH}}, {{RELEASE_URL}} and {{FEDORA_RELEASE}} are filled in
    kernel-module.sh   recipe for an out-of-tree kernel module (below)
    cmdline.txt        kernel arguments added to the UKI command line
    conflicts.txt      features that cannot be in the same image as this one

A feature name is lowercase words joined by hyphens. `FEATURES` takes names only, never paths, and a variant file
holds exactly one `FEATURES="a b c"` line. `just check` enforces all three.

Every file is optional, so a new feature is a new directory.

Operator recipes go in `rootfs/usr/share/myosc/just/NN-<name>.just`. A recipe that takes an argument passes it to a
script as `"$1"` or `"$@"` (or declares it `$name` and uses `"$name"`); `{{name}}` in a recipe body is refused by
`just check`, because the value would be parsed as shell text. A unit that must hold a boot back until it is
healthy ships an executable in `rootfs/usr/lib/myosc/health.d/`. Services a feature wants enabled go in its own
`rootfs/usr/lib/systemd/system-preset/60-<name>.preset`; systemd merges the presets of all features.

Out-of-tree kernel modules, one recipe per module set.

A feature's `kernel-module.sh` is built when the feature is selected. `scripts/build/build-kernel-modules.sh` prepares the kernel headers and compiler,
then calls the recipe. Modules must come out as RPMs: their `Requires: kernel-uname-r` makes dnf install
the kernel they were built for, and the signing step signs exactly the module files those RPMs ship.

A recipe defines:

    BUILD_PACKAGES=(...)          packages to install before building (optional)
    build_module <kernel-version> <work-dir> <rpm-output-dir>

and leaves the finished `.rpm` files in `<rpm-output-dir>`. Kernel headers, `gcc` and `make` are already there.
