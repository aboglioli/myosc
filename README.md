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
needs no build: it lints every script, validates the feature directories and the recipes, and runs the tests in
`tests/`. `just check-boot` needs a built image: it boots it in a throwaway VM and checks first boot, the
administrator account, sealing the data volume and a second boot that unlocks through the TPM, then does the same
in a VM without a TPM, sealed with a passphrase that the second boot asks for. The first VM also gets an encrypted
home and a second disk in the data pool. `just check-boot update <newer-version>` tests updates between two local
builds made with the same keys: a forged and a damaged feed, a power cut, a good update with its rollback, and an
unhealthy one that falls back. `MYOSC_VERSION` is then the installed version. Build with `EXTRA_CMDLINE=console=ttyS0`.

Local builds go into `out/builds/<variant>/<version>/`. Choose a new `MYOSC_VERSION` to rebuild without
replacing an existing image. VM, installer and partition planner default to the configured variant and require `MYOSC_VERSION`
if it has more than one build. Set `VARIANT=custom` to select a `FEATURES=` build. Only use implicit local
selection for your own builds; downloaded images require a signed manifest and space for a private copy.
All installation modes also need room for a private sparse copy of the decompressed disk, inspected with
`sfdisk` and `jq` before confirmation. Copies are created beside the input. For read-only media, shared downloads or limited space,
set `MYOSC_INSTALL_TMPDIR` to a trusted writable directory. The installer refuses paths that let another
user replace the copy or rename a parent directory during confirmation.
Release tests need `sbsigntools`, `mtools`, `dosfstools` and binutils with PE support.

`vm.sh` needs the 4 MB OVMF firmware (`edk2-ovmf`), `swtpm` and KVM. The VM's SSH is reachable on the loopback of the build machine only (`ssh -p 2222 root@127.0.0.1` needs a key in
the VM; password logins are off). `MYOSC_VM_NAME` gives a second VM its own disk, firmware variables and TPM.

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
vm.sh                   host: boots the selected image in qemu          (./vm.sh fresh)
plan-partitions.sh      host: previews the partition layout for a disk size
scripts/                each does one thing and documents its inputs at the top
  build/                the steps of the image build, run by the Containerfile and build.sh
  release/              staging, signing and publishing a release, and its keys
  check/                static checks of the features and the recipes, run by `just check`
  lib/                  shell libraries the others source: features, identity, signing keys, build profile, overlays
tests/                  one test per behaviour, run by `just check`
  vm/                   the checks on a booted image, run by `just check-boot`
config/
  image.conf            the image identity: name, architecture, Fedora release, release URL, default features
  features/<name>/      everything one capability adds: packages.txt, packages.verify, rootfs/, kernel-module.sh, cmdline.txt
  variants/             the named roles: one file per variant, listing its features
  dependency-allowlist/ per variant, the unresolved package requirements a build accepts
  trust/                the public key that update manifests are verified against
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
| `image` | `build-boot-chain.sh`, `build-uki.sh`, `write-build-manifest.sh` | Signed boot files, the build manifest |
| after the build | `export-artifacts.sh`, `build-root-image.sh`, `build-disk-image.sh` | The files in `out/`, with the root image `myosc-<variant>_<version>_x86-64.root.raw` and the disk image `myosc-<variant>_<version>_x86-64.raw` written there directly |

`./build.sh image` produces in `out/builds/<variant>/<version>/`: the disk image, the root image, the signed UKI (`.efi`), `boot.der` (the signing
certificate), the sealed root files and `root.verity-sig`. `./build.sh rootfs` and `./build.sh initrd`
build one stage into a local image to inspect it.

The build records the digest of the Fedora image it started from in the build manifest, and fails when a feature
name is not a plain name, when two selected features conflict (`conflicts.txt`, as the two NVIDIA drivers do) or
when a package list cannot be read. Keys are mounted as secrets, which the build cache cannot see, so `build.sh`
passes a fingerprint of their public halves: changing a key rebuilds every step that signs or embeds one.

The build needs `--security-opt label=disable`, which `build.sh` sets: with SELinux active inside the build
container, package scriptlets cannot create users once the policy is installed in the new root.

## How it boots

```
firmware -> systemd-boot (our key) -> UKI (our key, with CPU microcode and a signed TPM policy)
  initrd: myosc-attach-root-image mounts the images partition of the booted disk at /run/myosc/images and
                                attaches the root image the UKI names as a loop device
          veritysetup, root hash from the kernel command line, its signature checked by the kernel
          against the firmware key database -> /sysroot (erofs, read-only)
          systemd-repart        grows the images partition and creates the data partition on first boot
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

The image is `base` plus the features in `FEATURES`: `firmware`, `power` (battery policy and power profiles), `devel`, `containers` (podman,
distrobox), `virt` (QEMU/KVM, libvirt, swtpm), `nvidia` or `nvidia-legacy`, and `desktop`. A feature is a directory in
`config/features/`; see the README there for what it may hold.

The desktop is niri on greetd with tuigreet, PipeWire audio, Bluetooth, and Flatpak (Flathub is added on
first network connection) for applications; foot is the terminal and browsers come as Flatpaks. `packages.verify` checks
that RPM Fusion's full ffmpeg really replaced Fedora's, since the browser's H.264 support depends on it.
With a display manager installed the default boot target is `graphical.target`.

Text consoles are kmscon, as in Fedora: `Ctrl+Alt+F2` to `F6` open one, with scrollback on `Shift+PageUp`. With the
desktop, the first terminal is the greeter and the consoles start at the second; after `sudo myosc headless` the first
terminal is a console too. Where kmscon cannot draw, the terminal falls back to the kernel console with the same
login.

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
and `scripts/build/sign-kernel-modules.sh` signs it with the boot key. Any other out-of-tree module (ZFS, ...) is one more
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
| `10-images.conf` | The root images, ext4, not encrypted | 5G to 20G, weight 200 |
| `90-data.conf` | Encrypted `/var`, `/home`, `/srv`, `/etc` | at least 256M, no maximum, weight 1000 |

The ESP has `Weight=0`, so only the images partition and data share the free space. To change the split, edit
the numbers in these files and run `./plan-partitions.sh <disk-size>` to see the result before building.

With the shipped values, first boot gives:

| Disk | Images | Data |
|---|---|---|
| 16G | 5G | 8.9G |
| 32G | 5G | 24.9G |
| 64G | 10.3G | 51.6G |
| 128G and larger | 20G | the rest |

### Root images

A root is not a partition. It is one file on the images partition, `myosc-<variant>_<version>_x86-64.root.raw`:
a disk image of its own (`config/partitions/root-image/`) with the erofs root, its dm-verity hash tree and the
signature of the root hash, each as large as its content. The initrd attaches the file whose partitions carry
the identifiers derived from the root hash of the booted UKI, so the name of a file decides nothing, and
dm-verity proves every block read from it. The partition is not encrypted: it must be readable before the data
partition is unlocked, and what it holds is public and signed.

A host keeps two root images, the running one and one more, and as many UKIs on the ESP. The number is
`InstancesMax` in `usr/lib/sysupdate.d/10-root.transfer` and `90-uki.transfer`; raise both together, as far as
the images partition and the ESP hold that many.

The disk image carries the partitions that have a file in `config/partitions/disk-image/`: the ESP with the
boot files and the images partition with the root image of the build. The data partition is created on first
boot.

## Changing things

| To | Edit |
|---|---|
| Add or remove a package | `packages.txt` of a feature in `config/features/`, or a new feature directory built with `FEATURES="desktop mylist"` (a `custom` build) |
| Add a file, unit or setting to the OS | a file under `rootfs/` of the feature that needs it (`base` for everything), at its final path |
| Change what the initrd does | `config/initrd/rootfs/`; every `.service` and `.mount` unit there is enabled automatically |
| Build an out-of-tree kernel module | `kernel-module.sh` in a feature directory |
| Add a kernel module to the initrd | `config/initrd/modules.txt` |
| Change kernel arguments | `cmdline.txt` of a feature (`base` for all hosts), or `EXTRA_CMDLINE` for one build |
| Resize the images partition or data | `config/partitions/*.conf`, checked with `./plan-partitions.sh` |
| Rename the image, change the release or architecture | `config/image.conf` |
| Leave a feature out | drop it from `FEATURES`, for example `FEATURES="firmware containers"` is a headless host without build tools, NVIDIA, VMs or desktop |
| Add an operator recipe | drop a `*.just` file in `/etc/myosc/just` on a host, or `config/features/base/rootfs/usr/share/myosc/just` in the image |

## The myosc command

`sudo myosc` lists the recipes; `myosc <recipe>` runs one. Every `*.just` file under `/usr/share/myosc/just`
and `/etc/myosc/just` is imported, so a feature adds recipes by shipping a file.

| Group | Recipes |
|---|---|
| update | `update`, `check-update`, `versions`, `status`, `health`, `rollback`, `boot-sync`, `vacuum` |
| users | `user-create`, `user-forget`, `root-lock`, `provision` |
| containers | `container-user-setup` (with the `containers` feature) |
| security | `secure-boot`, `verity`, `security-check`, `data-seal`, `pool-add`, `pool-status`, `enroll-keys` |
| etc | `etc-list`, `etc-diff`, `etc-reset`, `etc-reset-queue` |
| hardware | `power`, `firmware-update`, `hardware` |
| network | `network`, `wifi`, `firewall`, `bridge-create`, `bridge-status`, `bridge-delete` |

### Accounts and home encryption

`user-create <name> [admin|user] [classic|homed]` defaults to a classic administrator (`wheel` and available
hardware and virtualization groups). `user` creates an ordinary account without those privileges.

```bash
sudo myosc user-create operatorname admin homed   # interactive, separately encrypted LUKS/Btrfs home
sudo myosc user-create worker user classic        # ordinary account on the encrypted data volume
sudo myosc container-user-setup worker --linger   # start the user manager before first login
```

Choose `classic` for services. A classic home becomes available when the data volume is unlocked. A homed
home is unlocked separately by authentication at login. Enabling linger does not supply that credential,
and a TPM-sealed data volume does not unlock the home. Use a local password login before relying on keys
inside the home. The home image starts at one third of available space, capped at 50 GiB. Inspect with
`homectl inspect <name>`, change your own password with `passwd` (it asks for the old one last) and resize with `homectl resize`.
Keep an independent backup: the data-volume recovery key is **not** a home recovery key.

Existing accounts are refused, even if locked. Inspect partial creation before setting a password or rerunning
container setup. `user-forget` destroys the account **and its home**; first archive and remove external container
state. Homed reservations in `/etc/subuid` and `/etc/subgid` survive `homectl remove`: review them before
reusing a name. `root-lock` locks the root
password; it must be run with `sudo` from the account of an administrator who can log in, so the account that
keeps access is the one proven to work. `provision` lists what a new host still needs (an administrator, a sealed
data volume, a locked root) with the command for each; the same list is shown at login until nothing is left.

### Rootless containers

`user-create` runs `container-user-setup <name>` when the containers feature is present. It appends missing
subordinate UID/GID ranges up to one million of each and prepares two private directories on the encrypted
data volume. `--check` verifies them without provisioning. `--linger` is for classic accounts only. Setup does
not install mybox, add Quadlets, enable specific services or move any existing storage. After adding ranges to
an existing account, stop its workloads and run `podman system migrate` as that user before restarting them.

- `/srv/users/<uid>` holds explicit state binds such as mybox. Preserve numeric owners and subordinate ID
  mappings when migrating existing state.
- `/var/lib/containers/users/<uid>` is an optional Podman graphroot for images, writable layers and local
  volumes. Prefer it for homed so layers do not consume the private home or depend on its ID mapping.
  Home storage can also work with suitable mappings; test image extraction and subordinate owners first.
  Both paths are protected by **host** encryption, not the additional per-user home password.

Before the user's first Podman command, to select external storage put this in the user's
`~/.config/containers/storage.conf` (merge into an existing `[storage]` section, leave `$UID` literal):

```toml
[storage]
graphroot = "/var/lib/containers/users/$UID"
```

Verify with `podman info --format '{{.Store.GraphRoot}}'`. Do not set a system-wide graphroot or switch
a live store: pointing at an empty directory does not migrate existing containers or volumes. Back up and
restore persistent data separately. Login is still needed for a homed user's configuration and Quadlets.

`firmware-update` updates device firmware only: UEFI capsule (BIOS) updates are disabled in `fwupd`, because no `fwupd` ESP integration is set up.

`myosc update` is an A/B update through `systemd-sysupdate` (`usr/lib/sysupdate.d`): the new root image is
written next to the running one on the images partition and the signed UKI is written last, with three boot
tries. The oldest root image that is not running is removed first when two are already kept. `myosc update <version>`
installs that version instead of the newest, and only a version newer than the running one: going back is
`myosc rollback`. The command takes nothing else, so no argument can turn verification off. `myosc boot-sync` copies the image's signed systemd-boot to the ESP after an update that changes it. systemd-boot falls
back to the previous UKI if the new system never boots. `scripts/release/stage-release.sh` turns the build output
into the files and `SHA256SUMS` the transfers download, and the compressed disk image to install from.

## Releases

Pushing a tag `YYYY.MM.DD.NN` (`-rc.N` or `-beta.N` for a prerelease; `-alpha.N` does not fit in a partition label)
runs `.github/workflows/release.yml`. The tag must name a real date and a commit of `main`. It builds every variant
in parallel with the keys in the repository secrets, stages each with `scripts/release/stage-release.sh`, uploads them to a
draft release, merges the per-variant manifests into one `SHA256SUMS`, signs it (`SHA256SUMS.gpg`), checks that the
release holds exactly the files the manifest lists with the checksums it lists, and only then publishes it. A run
never changes a release that is already published: fix a bad release with a new version.

A prerelease is ordered **after** the stable version with the same number (`2026.01.02.01-rc.1` is newer than
`2026.01.02.01`), by systemd and by this repository alike. Give a candidate a lower number than the release it
prepares: `2026.01.02.01-rc.1`, then `2026.01.02.02` as the release.

Before a file is staged, `stage-release.sh` proves that the pieces belong together: the UKI names exactly one root
hash and is signed by the boot certificate, its embedded identity is this image, variant and version, the root
hash signature verifies against that certificate, the verity tree verifies the root, the root image holds
that root, tree and signature at the partition UUIDs derived from the hash, and the images partition of the disk
image holds that root image and nothing else. It compares the UKI on the ESP to the standalone file and checks the build manifest against the signed image. Installed systems update from `releases/latest/download/` (`RELEASE_URL` in `config/image.conf`),
which skips prereleases and drafts, so a release becomes the update target only when it is complete and signed.
Running the workflow by hand builds one variant with throwaway keys and uploads nothing.
Creating the release in GitHub instead of pushing the tag works too: the workflow takes over a published release that
holds no files and makes it the draft; one that holds files is never changed.

Each variant contributes the compressed root image (`.root.raw.zst`), the signed UKI,
the compressed disk image to install from (split in `.partNN` files when it exceeds the 2000 MiB asset limit) and
`myosc-<variant>_<version>_x86-64.build-manifest.json`, which records the source revision, the features, the kernel,
every installed package, the repository definitions and the fingerprints of the keys the image trusts. A failed
variant leaves the release a draft; nothing is published half done.

Zstd levels are configurable (default 3, see "Build modes"); `EROFS_ZSTD_LEVEL`, `INITRD_ZSTD_LEVEL` and
`RELEASE_ZSTD_LEVEL` repository variables change them for the workflow.

### Keys and secrets

Four secrets are base64 files from `keys/`: `MYOSC_BOOT_KEY` (`boot.key`), `MYOSC_BOOT_CRT` (`boot.crt`),
`MYOSC_PCR_KEY` (`pcr.key`) and `MYOSC_DATA_KEY` (`data.key`). A release build refuses to create keys: it fails when one
is missing, and `scripts/release/restore-keys.sh` checks that they belong together and that the certificate is not about to
expire. Set the repository variable `MYOSC_BOOT_FINGERPRINT` to the SHA-256 fingerprint of `boot.crt`
(`openssl x509 -in keys/boot.crt -noout -fingerprint -sha256`) and `MYOSC_PCR_FINGERPRINT` to the first field of
`openssl pkey -in keys/pcr.key -pubout -outform DER | sha256sum`. Tag builds require both pins and reject mismatches. A fifth secret, `MYOSC_MANIFEST_KEY`, is the
private half of the update manifest key.

```bash
base64 --wrap=0 keys/boot.key | gh secret set MYOSC_BOOT_KEY
base64 --wrap=0 keys/boot.crt | gh secret set MYOSC_BOOT_CRT
base64 --wrap=0 keys/pcr.key | gh secret set MYOSC_PCR_KEY
base64 --wrap=0 keys/data.key | gh secret set MYOSC_DATA_KEY
scripts/release/generate-manifest-key.sh manifest-key.b64    # once; commits nothing, prints the fingerprint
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

`./install-to-disk.sh --check <image>` runs the same checks of an image and stops before any device: use it to
validate a download.

To install from a release, download the `.raw.zst` of your variant, its `SHA256SUMS` and `SHA256SUMS.gpg`, and run
`./install-to-disk.sh /dev/sdX myosc-<variant>_<version>_x86-64.raw.zst`. The installer verifies the signature
against `config/trust/manifest-keyring.pgp` and the checksum, joins the `.partNN` files the manifest lists, and
refuses a disk that is mounted, used as swap, held by another device or smaller than the images partition and a data
partition need. It reads the disk back after writing. Without a keyring or a signature it stops; `--unverified`
skips signature and checksum verification only. Even in this mode the installer requires an installation GPT
with an ESP and an images partition. A root image is not an install disk.

Protect the repository before the first release, in its settings: require pull requests and the `check` workflow on
`main`, and add a tag ruleset that lets only the owner create version tags and forbids moving or deleting them.
The workflow refuses a tag that is not on `main`, but only those rules stop someone from pushing one.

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
- A machine without a TPM2, with one too old for systemd (TPM 1.2) or with one you do not want to rely on is sealed
  with `myosc data-seal --passphrase`: the same steps, with a passphrase of yours in place of the TPM. `data-seal`
  never picks this by itself: when the TPM cannot be used it stops, keeps the bootstrap key and names the choice.
  - Every boot then stops and asks for the passphrase at a console, the machine's own or a remote one. There is
    no unattended boot in this mode.
  - The passphrase is all that protects the disk: choose a long one used nowhere else. Anything that is not empty
    is accepted, exactly as typed, spaces included.
  - A sealed volume stays in the mode it was sealed in. `data-seal` on it only reports that mode, whichever option
    it is given; it neither converts between TPM and passphrase nor changes the passphrase. Changing either is
    done with `systemd-cryptenroll` by hand for now.
  - A run that stopped before the bootstrap key was removed is finished by running it again with the same
    passphrase. Typing another one enrols it next to the first, and both then open the disk.
  - `myosc security-check` can tell that a passphrase and a recovery key are enrolled, not that you still know them.
- Data pool: seal the primary volume first. `myosc pool-add <device>` formats a blank, writable whole disk as a LUKS2 container labelled `data-<N>`, protects it with
  a passphrase (and a TPM2 slot when the data volume is sealed to the TPM, proven before the disk is added; next to
  a volume sealed with a passphrase the disk has its passphrase only), then adds it to the btrfs
  pool behind `/var`. At boot the initrd opens every `data-<N>` container it finds with the bootstrap key or the
  TPM2 slot, without asking anything. Only while incomplete does it request credentials for remaining members.
  Each answer is tried across them; three consecutive misses exhaust the prompt budget. Its two-minute discovery
  timeout does not interrupt a console prompt. A mapping with a foreign or unconfirmed filesystem is closed.
  Each added disk has its own passphrase: the primary recovery key is not automatically enrolled on other disks.
  Adding capacity does not convert the Btrfs `single` data profile to a mirror. Loss of one member can take
  the whole system offline. Keep independent backups.
  Disks that do not hold `/var` or `/etc` use an ordinary `/etc/crypttab` entry. `myosc pool-status` lists the pool.
  The unlock step lives in the initrd, so a host needs an update that ships a new UKI before it applies.
- The ESP is mounted by a generator from the PARTUUID the firmware booted from (`LoaderDevicePartUUID`), so a second
  myosc disk with the same labels cannot receive an update meant for the running one. `myosc boot-sync`,
  `myosc update` and `myosc vacuum` run `esp-check` first. It refuses when `/efi` is not the partition the firmware
  booted from, when that partition is not on the disk that holds the running root image, or when two attached disks carry the same
  partition UUID, as a disk and its clone do.

## Updates, health and rollback

A new version boots with three tries. `myosc-health.service` runs the base checks (and any executable in
`/usr/lib/myosc/health.d` or `/etc/myosc/health.d`) before `boot-complete.target`; only when they pass does
`systemd-bless-boot` mark the entry good. The base checks are: the root is the verified, read-only verity device,
`/var`, `/home`, `/srv` and the `/etc` layers are on the encrypted data volume, `/etc` is the overlay, `/efi` is the
boot partition and SELinux enforces. The check also requires writable state, overlay and ESP mounts and
verifies that the data mapping is LUKS2. `sudo myosc health` runs the same checks at any time and only reports.

An unhealthy boot is not marked good, and systemd-boot returns to the previous entry once the tries are used up,
but a try is only used by a restart. A host nobody watches opts in to restarting by itself with
`sudo touch /etc/myosc/reboot-when-unhealthy`: five minutes after a failed check it restarts, only while the booted
image is still on trial, so it stops by itself on the previous image. `systemctl stop myosc-health-failed.service`
cancels a pending restart. `myosc rollback` has
three modes: `once` boots the previous version one time, `pin` makes it the default until `unpin`, and `unpin` returns to
the newest. `myosc update` unpins automatically when a newer version exists.

A/B rolls back the root only. `/etc` (the overlay's upper layer) and `/var` are not versioned: a configuration or data
migration done by a newer version stays after a rollback, so keep migrations backward compatible and back up data before an
update that changes it.

`myosc etc-list` shows every path of `/etc` this host holds: `local` (not in the image), `changed`, `deleted`, and
`same`, a copy equal to the image's file that no longer follows the image and can be reset.

`myosc etc-reset <path>...` queues paths of `/etc` to return to the image's version. The initrd removes them before
mounting the overlay on the next boot (the layer is never edited while mounted), after refusing paths that escape
`/etc`; `myosc etc-reset-queue` shows the queue and `etc-reset-queue cancel` drops it.

`myosc user-forget` refuses the account running the command and the last administrator who can log in. Recipe
arguments reach scripts as arguments, never spliced into shell text; `just check` enforces it.

`myosc bridge-create` carries over the static address, routes and DNS of the profile it replaces. It changes the
network under a NetworkManager checkpoint. Creation and deletion require the original IPv4 and static IPv6
addresses, a usable dynamic IPv6 address on each original dynamic prefix, and any previous default routes.
If these checks time out or the command is interrupted before commit, NetworkManager rolls back the change.
A new dynamic IPv6 address can still disconnect an SSH session. Use a console or another management path
if you rely on that address. `bridge-delete` puts back the profile the bridge replaced.

## Qualifying a host

Run on any new hardware model before relying on it, and keep the output with the host's notes:

- `myosc provision` has nothing left, `myosc security-check` passes and `myosc secure-boot` shows enforcement.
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
  `myosc data-seal`, or `myosc data-seal --passphrase` on a machine without a usable TPM2. Until then anyone
  holding the disk can read it.
- Enrol the boot certificate from the firmware setup (or put the firmware in Setup Mode), then check with `myosc secure-boot`.
  Modules are signed with the same key, so NVIDIA loads once it is enrolled.
- SELinux is enforcing. Add `audit=1` to the command line to see denials.
- Detach installer media before updating: see the ESP note above; the check refuses a mismatch rather than writing to
  the wrong disk.
- First boot takes the root password from the `passwd.hashed-password.root` credential, or prompts for it.
- The disk needs a little over 7 GiB for the images partition and a data partition; the installer computes the exact figure
  from `config/partitions` and refuses a smaller disk.
- After the first login as root, `myosc provision` lists the steps that make the host safe to use, in order.
