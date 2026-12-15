# myosc

A read-only, dm-verity protected Fedora-based OS, built entirely from a `Containerfile`. Nothing here uses
mkosi, bootc or ostree.

A build installs a fresh root with `dnf5`, lays this repository's configuration over it, seals it, and
writes a signed, bootable disk image.

## Quick start

```bash
EXTRA_CMDLINE="console=ttyS0" ./build.sh image   # build the default variant into out/
VARIANT=legacy-nvidia ./build.sh image                  # build another variant (see Variants)
./vm.sh fresh                                    # boot it in qemu; log in as root, password "myosc"
./install-to-disk.sh /dev/sdX                    # write it to a USB stick or disk (erases it)
./plan-partitions.sh 128G                        # preview how first boot partitions a 128G disk
```

`just` wraps the same steps (`just build`, `just vm fresh`, `just install /dev/sdX`, `just stage rootfs`, `just plan 128G`). `just check`
needs no build: it lints every script, validates the feature directories and runs the tests in `tests/`.

## Build modes and faster iteration

`BUILD_MODE=release` (the default) compresses the root, the initrd and the release files with zstd level 3. A
higher level shrinks the artifacts by a few percent and multiplies the build time (level 19 on the root alone took
over half an hour on a CI runner), so the default favors time. `BUILD_MODE=dev ./build.sh image` uses level 1 for the
root. Set `EROFS_ZSTD_LEVEL`, `INITRD_ZSTD_LEVEL` (for `build.sh`) or `RELEASE_ZSTD_LEVEL` (for `stage-release.sh`) to
a level from 1 to 22 to change one artifact; the release workflow reads them from repository variables of the same names. Only the `sealed-root`, `initrd` and `image` stages depend on these, so
changing them does not reinstall packages.

Other ways to shorten a test cycle:

- `FEATURES="" ./build.sh image` builds only `base` and skips containers, VMs and the NVIDIA module build.
- dnf downloads are cached between builds, so a changed package list only fetches the new packages.
- `./build.sh rootfs`, `kernel-modules`, `initrd` or `sealed-root` build up to one stage and stop. Inspect
  it with `podman run --rm -it myosc-rootfs ls /rootfs` (the initrd is at `/initrd-root`).

## Layout

```
Containerfile           the build, one stage per step; it only wires scripts and config together
build.sh                host: creates the keys, runs podman           (./build.sh image)
vm.sh                   host: boots the newest image in qemu          (./vm.sh fresh)
plan-partitions.sh      host: previews the partition layout for a disk size
scripts/                the build steps; each does one thing and documents its inputs at the top
scripts/lib/            shell libraries the steps source: features, identity, signing keys, build profile, overlays
config/
  image.conf            the image identity: name, architecture, Fedora release, release URL, default features
  features/<name>/      everything one capability adds: packages.txt, packages.verify, rootfs/, kernel-module.sh, cmdline.txt
  initrd/               the initrd: packages.txt, modules.txt and the rootfs/ laid over it
  partitions/           partition definitions: sizes, weights, encryption
  boot/                 boot loader settings
```

## Build pipeline

| Stage | Script | Result |
|---|---|---|
| `rootfs` | `install-packages.sh`, `configure-rootfs.sh`, `snapshot-factory-etc.sh` | Installed root, configured, `/etc` moved to `/usr/share/factory/etc` |
| `initrd` | `install-packages.sh`, `assemble-initrd.sh`, `copy-initrd-modules.sh`, `pack-initrd.sh` | `initrd.cpio.zst` |
| `sealed-root` | `seal-root.sh` | `root.erofs`, `root.verity`, `root.hash` |
| `kernel-modules` | `build-kernel-modules.sh`, `sign-kernel-modules.sh` (signing runs in `rootfs`) | Signed module RPMs |
| `image` | `build-boot-chain.sh`, `build-uki.sh`, `build-disk-image.sh` | Signed boot files, `myosc_<version>_x86-64.raw` |

`./build.sh image` produces in `out/`: the disk image, the signed UKI (`.efi`), `boot.der` (the signing
certificate), the sealed root files and `root.verity-sig`. `./build.sh rootfs` and `./build.sh initrd`
build one stage into a local image to inspect it.

The build needs `--security-opt label=disable`, which `build.sh` sets: with SELinux active inside the build
container, package scriptlets cannot create users once the policy is installed in the new root.

## How it boots

```
firmware -> systemd-boot (our key) -> UKI (our key, with CPU microcode and a signed TPM policy)
  initrd: veritysetup, root hash from the kernel command line, its signature checked by the kernel
          against the firmware key database -> /sysroot (erofs, read-only)
          systemd-repart        creates slot B and the data partition on first boot
          myosc-unlock-data      unlocks the LUKS2 data partition as /dev/mapper/data
          sysroot-.etc.mount    mounts the btrfs subvolume /etc at /sysroot/.etc
          myosc-etc-prepare      creates the overlay layers and labels them and the state subvolumes
          sysroot-etc.mount     overlay: lower /usr/share/factory/etc, upper /.etc/etc
  root:   var.mount, home.mount, srv.mount, efi.mount, multi-user.target
```

State lives in four btrfs subvolumes of the data partition: `/var`, `/home`, `/srv` and `/etc` (the overlay
layers). A file nobody touched keeps following the image; a file this host changed lives in the upper layer.

## Variants

A variant is a named role: the list of features it contains, in `config/variants/<name>.conf`. Releases carry
one set of artifacts per variant and a host only updates from the files of its own variant.

| Variant | Features beside `base` | For |
|---|---|---|
| `workstation` | `firmware power devel containers virt nvidia desktop` | every host: laptop, desktop PC or server |
| `legacy-nvidia` | `firmware power devel containers virt nvidia-legacy desktop` | the same, with the legacy driver for Maxwell, Pascal and Volta GPUs (GeForce GTX 10 series and older) |

The two differ only in the NVIDIA driver, because the current driver (Turing and newer, open kernel module) dropped
the older GPUs and the two driver branches cannot be installed together. Pick `legacy-nvidia` when the host has a GTX
900, GTX 10 or Titan V class GPU. A host without an NVIDIA GPU can use either: nothing loads and nothing fails.

One image serves every kind of host, so what only some hosts need is conditional and does nothing elsewhere. The battery
policy (`myosc-power-tune`) is skipped without a battery, `thermald` is skipped on a non-Intel CPU, the gaming
kernel settings and the Flathub remote are started by `graphical.target` only, and a host that has no use for the desktop
switches to a text boot with `sudo myosc headless` (`sudo myosc graphical` undoes it); the choice lives in `/etc` and
survives updates.

`VARIANT=<name> ./build.sh image` builds one; the default is `DEFAULT_VARIANT` in `config/image.conf`. Artifacts are
named `myosc-<variant>_<version>_x86-64.*`, the booted variant is `VARIANT_ID` in `/etc/os-release`, and
`myosc rollback` and the sysupdate transfers only consider entries of that variant. `FEATURES="a b" ./build.sh image`
builds the variant `custom` instead: it is for local experiments, no release carries it, so it never finds an update.
Only the x86-64 workstation and legacy-nvidia roles are release targets; none has been qualified on every
hardware model, so treat a new machine as untested until the checks in "Qualifying a host" pass.

## Features

The image is `base` plus the features in `FEATURES`: `firmware`, `power` (battery policy and power profiles), `devel`, `containers` (podman, Incus,
distrobox), `virt` (QEMU/KVM, libvirt, swtpm), `nvidia` or `nvidia-legacy`, and `desktop`. A feature is a directory in
`config/features/`; see the README there for what it may hold.

The desktop is niri on greetd with tuigreet, PipeWire audio, Bluetooth, and Flatpak (Flathub is added on
first network connection) for applications; foot is the terminal and browsers come as Flatpaks. `packages.verify` checks
that RPM Fusion's full ffmpeg really replaced Fedora's, since the browser's H.264 support depends on it.
With a display manager installed the default boot target is `graphical.target`.

The `homebrew` feature does not install Homebrew into the image: the image is read-only and the prefix has to belong
to a user. After creating your user, log in as that user and run `sudo myosc homebrew`. It clones Homebrew into
`/home/linuxbrew/.linuxbrew` (the prefix its bottles are built for), then installs the tools listed in
`/usr/share/myosc/Brewfile` once and drops every download, old version and orphaned dependency afterwards. The command
can be run again: it skips what is done and retries what failed, and a tool you remove later stays removed. The prefix
has one owner per host. Newer Brewfile entries arrive with `brew bundle install --file /usr/share/myosc/Brewfile`.
Compilers and runtimes belong to `mise` or the `devel` feature, not to Homebrew.

The `nvidia` feature uses the open kernel modules (Turing and newer GPUs); `nvidia-legacy` uses the proprietary 580
branch that RPM Fusion keeps as the `-580xx` packages (Maxwell, Pascal and Volta; older Kepler and Fermi GPUs are not
covered). Each `kernel-module.sh` rebuilds the module from RPM Fusion's source for the exact kernel the root installs,
and `scripts/sign-kernel-modules.sh` signs it with the boot key. Any other out-of-tree module (ZFS, ...) is one more
recipe in its own feature directory; see the README there. The kernel only loads signed modules
(`module.sig_enforce=1`), so enrol `boot.der` on the host before the driver can load. On a host without an NVIDIA GPU
nothing loads and nothing fails. The kernel command line blacklists `nouveau` and `nova_core` on every host, so a GPU
that the installed driver does not support gets no accelerated driver at all: that is what `legacy-nvidia` is for.

## Partitions

All partitions are defined in `config/partitions/*.conf`. The same files are used to build the disk image and,
shipped inside the root and the initrd, by `systemd-repart` on first boot.

| File | Partition | Size |
|---|---|---|
| `00-esp.conf` | EFI system partition | 2G fixed |
| `10-root-a-verity-sig.conf`, `20-root-b-verity-sig.conf` | Signed root hash | 16K fixed each |
| `11-root-a-verity.conf`, `21-root-b-verity.conf` | dm-verity hash trees | 400M fixed each |
| `12-root-a.conf`, `22-root-b.conf` | Root slots A and B | 5G to 20G, weight 200 |
| `90-data.conf` | Encrypted `/var`, `/home`, `/srv`, `/etc` | at least 256M, no maximum, weight 1000 |

Fixed partitions have `Weight=0`, so only the slots and data share the free space. Slots A and B have equal
settings so an update can always swap them. To change the split, edit the numbers in these files and run
`./plan-partitions.sh <disk-size>` to see the result before building.

With the shipped values, first boot gives:

| Disk | Slot A | Slot B | Data |
|---|---|---|---|
| 16G | 5G | 5G | 3.2G |
| 32G | 5G | 5G | 19.2G |
| 64G | 8.7G | 8.7G | 43.7G |
| 128G | 17.8G | 17.8G | 89.4G |
| 256G and larger | 20G | 20G | the rest |

The disk image carries only the partitions that have a file in `config/partitions/disk-image/`: the ESP,
slot A and its verity partition. Those files add this build's content (UUIDs, block data). The partitions
without one are created on first boot.

## Changing things

| To | Edit |
|---|---|
| Add or remove a package | `packages.txt` of a feature in `config/features/`, or a new feature directory built with `FEATURES="desktop mylist"` (a `custom` build) |
| Add a file, unit or setting to the OS | a file under `rootfs/` of the feature that needs it (`base` for everything), at its final path |
| Change what the initrd does | `config/initrd/rootfs/`; every `.service` and `.mount` unit there is enabled automatically |
| Build an out-of-tree kernel module | `kernel-module.sh` in a feature directory |
| Add a kernel module to the initrd | `config/initrd/modules.txt` |
| Change kernel arguments | `cmdline.txt` of a feature (`base` for all hosts), or `EXTRA_CMDLINE` for one build |
| Resize the slots or data | `config/partitions/*.conf`, checked with `./plan-partitions.sh` |
| Rename the image, change the release or architecture | `config/image.conf` |
| Leave a feature out | drop it from `FEATURES`, for example `FEATURES="firmware containers"` is a headless host without build tools, NVIDIA, VMs or desktop |
| Add an operator recipe | drop a `*.just` file in `/etc/myosc/just` on a host, or `config/features/base/rootfs/usr/share/myosc/just` in the image |

## The myosc command

`sudo myosc` lists the recipes; `myosc <recipe>` runs one. Every `*.just` file under `/usr/share/myosc/just`
and `/etc/myosc/just` is imported, so a feature adds recipes by shipping a file.

| Group | Recipes |
|---|---|
| update | `update`, `check-update`, `versions`, `status`, `rollback`, `boot-sync`, `vacuum` |
| users | `user-create`, `user-forget`, `root-lock` |
| security | `secure-boot`, `verity`, `security-check`, `data-seal`, `pool-add`, `pool-status`, `enroll-keys` |
| etc | `etc-list`, `etc-diff`, `etc-reset`, `etc-reset-queue` |
| hardware | `power`, `firmware-update`, `hardware` |
| network | `network`, `wifi`, `firewall`, `bridge-create`, `bridge-status`, `bridge-delete` |

`user-create` adds the user to `wheel` and to the hardware and virtualization groups that exist on the host. `root-lock` locks the root password, and refuses to run until a `wheel` user can log in. `firmware-update` updates device firmware only: UEFI capsule (BIOS) updates are disabled in `fwupd`, because no `fwupd` ESP integration is set up.

`myosc update` is an A/B update through `systemd-sysupdate` (`usr/lib/sysupdate.d`): the new root, verity tree and
signature go to the idle slot and the signed UKI is written last, with three boot tries. `myosc boot-sync` copies the image's signed systemd-boot to the ESP after an update that changes it. systemd-boot falls
back to the previous UKI if the new system never boots. `scripts/stage-release.sh` turns the build output
into the files and `SHA256SUMS` the transfers download, and the compressed disk image to install from.

## Releases

Pushing a tag `YYYY.MM.DD.NN` (`-rc.N` or `-beta.N` for a prerelease; `-alpha.N` does not fit in a partition label)
runs `.github/workflows/release.yml`. It builds every variant in parallel with the keys in the repository secrets,
stages each with `scripts/stage-release.sh`, uploads them to a draft release, merges the per-variant manifests into one
`SHA256SUMS`, signs it (`SHA256SUMS.gpg`), checks that the release holds exactly the files the manifest lists, and only
then publishes it. Installed systems update from `releases/latest/download/` (`RELEASE_URL` in `config/image.conf`),
which skips prereleases and drafts, so a release becomes the update target only when it is complete and signed.
Running the workflow by hand builds one variant with throwaway keys and uploads nothing.

Each variant contributes the root, verity tree and verity signature as compressed partition images, the signed UKI,
the compressed disk image to install from (split in `.partNN` files when it exceeds the 2000 MiB asset limit) and
`myosc-<variant>_<version>_x86-64.build-manifest.json`, which records the source revision, the features, the kernel,
every installed package, the repository definitions and the fingerprints of the keys the image trusts. A failed
variant leaves the release a draft; nothing is published half done.

Zstd levels are configurable (default 3, see "Build modes"); `EROFS_ZSTD_LEVEL`, `INITRD_ZSTD_LEVEL` and
`RELEASE_ZSTD_LEVEL` repository variables change them for the workflow.

### Keys and secrets

Four secrets are base64 files from `keys/`: `MYOSC_BOOT_KEY` (`boot.key`), `MYOSC_BOOT_CRT` (`boot.crt`),
`MYOSC_PCR_KEY` (`pcr.key`) and `MYOSC_DATA_KEY` (`data.key`). A release build refuses to create keys: it fails when one
is missing, and `scripts/restore-keys.sh` checks that they belong together. A fifth secret, `MYOSC_MANIFEST_KEY`, is the
private half of the update manifest key.

```bash
base64 --wrap=0 keys/boot.key | gh secret set MYOSC_BOOT_KEY
base64 --wrap=0 keys/boot.crt | gh secret set MYOSC_BOOT_CRT
base64 --wrap=0 keys/pcr.key | gh secret set MYOSC_PCR_KEY
base64 --wrap=0 keys/data.key | gh secret set MYOSC_DATA_KEY
scripts/generate-manifest-key.sh manifest-key.b64    # once; commits nothing, prints the fingerprint
gh secret set MYOSC_MANIFEST_KEY < manifest-key.b64 && rm manifest-key.b64
```

`generate-manifest-key.sh` writes the public key to `config/trust/manifest-keyring.pgp`; commit it. Every image
carries it as `/usr/lib/systemd/import-pubring.pgp`, and `myosc update` runs `systemd-sysupdate --verify=yes`, so a
manifest not signed by that key is refused. An image built without the keyring cannot update unless
`MYOSC_INSECURE_UPDATE=1` is set. A signature proves who published the files, not that they are the newest: sysupdate
never installs a version older than the one it holds, and a withheld or replayed old manifest only keeps a host where it is.

**Rotation.** The boot key, the manifest key and the data key are each trusted by hosts that already exist, so
replacing one needs a transition: ship an image that trusts both (the new boot certificate enrolled alongside the old one,
or the new manifest key added to the keyring), wait until every host runs it, then retire the old one. Replacing
`manifest-keyring.pgp` in one step strands every installed host on its current version, and `generate-manifest-key.sh`
refuses to overwrite it for that reason. Losing the boot key means re-enrolling a new certificate on every host by hand.

To install from a release, download the `.raw.zst` of your variant, its `SHA256SUMS` and `SHA256SUMS.gpg`, and run
`./install-to-disk.sh /dev/sdX myosc-<variant>_<version>_x86-64.raw.zst`. The installer verifies the signature
against `config/trust/manifest-keyring.pgp` and the checksum, joins `.partNN` files itself, and refuses a disk that is
mounted, used as swap, held by another device or too small. `--unverified` skips verification and says so.

## Security chain

- Firmware starts systemd-boot directly, with no shim. The boot certificate is the PK, KEK and db key.
  `loader/keys/auto` on the ESP lets systemd-boot enrol it when the firmware is in Setup Mode: automatically in a
  virtual machine, after a confirmation or from the firmware setup on hardware. Nothing forces enrolment; until it is
  done Secure Boot does not constrain the host, which `myosc security-check` reports.
- The kernel only accepts a root whose verity root hash is signed by a key in that database
  (`dm_verity.require_signatures=1`); the signature rides in the initrd inside the signed UKI. Kernel modules must be
  signed with the boot key (`module.sig_enforce=1`), and the build verifies each one is built for the installed kernel.
- `myosc data-seal` binds the disk key to the TPM through the signed policy in the UKI (PCR 11), proves that the TPM
  alone unlocks the disk, creates a recovery key, and only then removes the bootstrap key, authorized by the recovery
  key. Write the recovery key down before continuing: it is shown once. Run `myosc security-check` before trusting a
  host; a check that cannot run counts as a failure.
- Data pool: `myosc pool-add <device>` formats a whole disk as a LUKS2 container labelled `data-<N>`, protects it with
  a passphrase (and a TPM2 slot once `data-seal` has run, proven before the disk is added), then adds it to the btrfs
  pool behind `/var`. At boot the initrd opens every `data-<N>` container it finds, trying the bootstrap key, then
  the TPM2 slot, then one passphrase or recovery key typed at the console for all remaining disks, and waits up to
  two minutes for the pool to be complete. A disk carrying a `data-<N>` label but another filesystem is closed again.
  Disks that do not hold `/var` or `/etc` use an ordinary `/etc/crypttab` entry. `myosc pool-status` lists the pool.
  The unlock step lives in the initrd, so a host needs an update that ships a new UKI before it applies.
- The ESP is mounted by a generator from the PARTUUID the firmware booted from (`LoaderDevicePartUUID`), so a second
  myosc disk with the same labels cannot receive an update meant for the running one. `myosc boot-sync` and
  `myosc update` run `esp-check` first and refuse when the ESP is not the boot one.

## Updates, health and rollback

A new version boots with three tries. `myosc-health.service` runs the base checks (and any executable in
`/usr/lib/myosc/health.d` or `/etc/myosc/health.d`) before `boot-complete.target`; only when they pass does
`systemd-bless-boot` mark the entry good. Otherwise systemd-boot falls back to the previous entry. `myosc rollback` has
three modes: `once` boots the previous version one time, `pin` makes it the default until `unpin`, and `unpin` returns to
the newest. `myosc update` unpins automatically when a newer version exists.

A/B rolls back the root only. `/etc` (the overlay's upper layer) and `/var` are not versioned: a configuration or data
migration done by a newer version stays after a rollback, so keep migrations backward compatible and back up data before an
update that changes it.

`myosc etc-reset <path>...` queues paths of `/etc` to return to the image's version. The initrd removes them before
mounting the overlay on the next boot (the layer is never edited while mounted), after refusing paths that escape
`/etc`; `myosc etc-reset-queue` shows the queue and `etc-reset-queue cancel` drops it.

`myosc user-forget` refuses the account running the command and the last administrator who can log in, and `root-lock`
checks that a wheel user has a usable password, a real shell and an unexpired account. Recipe arguments reach scripts as
arguments, never spliced into shell text. `myosc bridge-create` carries over the static address, routes and DNS of the
profile it replaces and, if the bridge does not bring the uplink back within 40 seconds, restores the previous profile.

## Qualifying a host

Run on any new hardware model before relying on it, and keep the output with the host's notes:

- `myosc security-check` passes, `myosc secure-boot` shows enforcement, and `myosc data-seal` completed.
- The microcode archive in the UKI matches the CPU vendor (`dmesg | grep microcode`), and `myosc hardware` shows the
  expected GPU, network and audio devices.
- `myosc update` from the previous release reaches `boot-complete.target` and `myosc rollback` returns to it.
- Laptops: suspend and resume work. `myosc power` shows the `power-saver` profile on battery and `balanced` on AC, and
  it flips within a second of plugging or unplugging the charger; the CPU frequency ceiling follows
  (`cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq`).
- Hybrid graphics: once idle, the discrete GPU must report `Runtime D3 status: Enabled (fine-grained)` and `Video Memory: Off`
  in `/proc/driver/nvidia/gpus/*/power`, and `/sys/bus/pci/devices/<address>/power/runtime_status` must read `suspended`.
  GPUs older than Turing, which use `legacy-nvidia`, may not offer fine-grained mode: verify that on the hardware
  before treating it as a regression. A browser or monitoring widget that polls `nvidia-smi` keeps it awake too: check `runtime_status` with the desktop running before
  blaming the driver.
- Servers: the bridge comes up (`myosc bridge-create`), and virtualization and containers start a workload.

x86-64 is the only tested architecture. The kernel, firmware and the early microcode archive are the Fedora packages
of the build; the build fails if the root ships a vendor's microcode and the archive lacks it.

## Before real hardware

- The bootstrap LUKS key `keys/data.key` sits in the initrd on the unencrypted ESP, so a host is only protected after
  `myosc data-seal`. Until then anyone holding the disk can read it.
- Enrol the boot certificate from the firmware setup (or put the firmware in Setup Mode), then check with `myosc secure-boot`.
  Modules are signed with the same key, so NVIDIA loads once it is enrolled.
- SELinux is enforcing. Add `audit=1` to the command line to see denials.
- Detach installer media before updating: see the ESP note above; the check refuses a mismatch rather than writing to
  the wrong disk.
- First boot takes the root password from the `passwd.hashed-password.root` credential, or prompts for it.
- The disk needs at least 13G for both slots and a data partition.
