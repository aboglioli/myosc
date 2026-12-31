# AGENTS.md — working on myosc

`README.md` is for people who build, install and operate myosc. This file is for whoever edits the repository:
how it works, why it is shaped this way, what must not be broken, and how to keep it current. Your own global
directives still apply; where this file is more specific, it wins inside this tree.

## What this is

An experimental, atomic, read-only Fedora OS built from one `Containerfile` with `dnf5 --installroot`. No
mkosi, bootc or ostree. It is the sibling of `myosi` (same ideas, mkosi based, more mature) and keeps what proved
itself there, with the weak spots fixed. Properties the whole design serves:

- A signed UKI (kernel, initrd, cmdline, microcode, signed TPM policy) booted by systemd-boot with our own
  Secure Boot key; no shim.
- A read-only erofs root protected by dm-verity. The kernel only accepts a root hash signed by a key in the firmware
  database (`dm_verity.require_signatures=1`). The root hash is pinned in the signed UKI command line.
- Roots kept as image files on one `images` partition, two at a time, written by `systemd-sysupdate`, with
  systemd-boot boot counting and automatic fallback.
- LUKS2 data partition with btrfs subvolumes for `/var`, `/home`, `/srv` and `/etc`'s writable layer; bootstrap key
  replaced through `myosc data-seal` by TPM2 (PCR 11 signed policy) or, where the operator chooses it, a passphrase
  asked at every boot, plus a recovery key in both cases.
- `/etc` is an overlay: factory defaults (in the verity root) below, what a host changed above.
- SELinux enforcing, kernel modules signed with the boot key (`module.sig_enforce=1`).
- `sudo myosc <recipe>` is the operator interface (just recipes shipped in the image).

The repository is public. Never put signing keys, the LUKS bootstrap key, host names, addresses, hardware models,
serial numbers or per-host incidents into code, comments, docs, commit messages or PR text. Describe the
mechanism in general terms.

## Workflow

- Base branch `main`. Work in a worktree under `.worktrees/` (gitignored), flat, named after the branch with `/`
  replaced by `-`: branch `fix/foo-bar` lives in `.worktrees/fix-foo-bar`. Branches are `<type>/<slug>` with the type
  of the primary commit (`feat`, `fix`, `refactor`, `perf`, `docs`, `test`, `chore`).
- Conventional commits, one line, scope = area (`boot`, `update`, `release`, `initrd`, `operator`, `build`, a
  feature name). Mark breaking changes with `!` (artifact names, partition layout, anything that makes an installed
  host unable to update). Every commit is signed: check the GPG cache first and never start a commit with it cold;
  ask the owner to warm it. Never add `Co-Authored-By`, "Generated with" or any AI attribution to commits or PR text.
- Never push, tag, release or open a PR unless asked in the session. Do not tag: releases are cut by the owner.
- PR descriptions are short prose: what changed, why, what you checked and what you did not. Pass bodies from a file
  or a quoted heredoc so backticks survive.
- A repository using SHA-256 object format: CI checks out with a manual `git init --object-format=sha256` step, not
  `actions/checkout`. Keep that in every workflow job.
- Run `just check` before committing. It runs shellcheck at style level over every script, from the image pinned in the
  `justfile` so that every machine and CI report the same findings (it needs podman), validates
  the feature and variant directories (`scripts/check/check-features.sh`) and runs every `tests/*.test.sh`. It needs no build
  and no root.
- Workflows are validated with actionlint:
  `podman run --rm --security-opt label=disable --userns=keep-id -v "$PWD:/repo:ro" -w /repo docker.io/rhysd/actionlint:1.7.7`.
  Pin third-party actions to a commit SHA with the version in a comment.
- Say in the PR what you did not build or boot. A change to boot, verity, the data partition, `/etc`, SELinux or the
  update path needs a qemu boot (`just vm fresh`) to be called done; without one, state that it is untested at runtime.
  A full build takes close to an hour on a CI runner, so CI does not build on pull requests: `check` runs lint and
  tests, `release` builds on a tag. `boot` builds a small image and runs `check-boot` in qemu when started by hand or
  when a pull request gets the label `boot-test`; use it for the changes named above.
- Do not write `docs/` content unless asked; durable explanations go here or in `README.md`.

## Repository map

```
Containerfile        the build, one stage per step; only wires scripts and config together
build.sh             host entry point: keys, podman build, variants, build args
vm.sh                boots the selected image in qemu
install-to-disk.sh   writes an image to a disk after verifying it
plan-partitions.sh   previews first-boot partitioning for a disk size
justfile             developer recipes (build, stage, vm, install, check)
scripts/build/       steps of the image build, run by the Containerfile; export-artifacts.sh runs after it
scripts/release/     staging, signing and publishing a release, and its keys
scripts/check/       static checks of the configuration, run by `just check`
scripts/lib/         sourced libraries, one subject each (see "Writing scripts" for who owns which rule)
config/image.conf    image identity: name, architecture, Fedora release, release URL, DEFAULT_VARIANT
config/variants/     named roles: the feature list of each (workstation, legacy-nvidia)
config/features/     one directory per capability; `base` is always included
config/initrd/       initrd packages, module list and the rootfs laid over it
config/partitions/   systemd-repart definitions, used by the build and shipped for first boot
config/boot/         loader.conf
config/repos/        third-party dnf repositories used at build time
config/trust/        the public manifest keyring (manifest-keyring.pgp) baked into every image
tests/               one `*.test.sh` per behaviour; real behaviour, stubs only at the system edge
tests/vm/            checks on a booted image: check-boot.sh drives the VM, scenarios/ holds one file per scenario
.github/workflows/   check.yml (lint and tests on PRs), release.yml (build, sign and publish on a tag),
                     boot.yml (build and boot in qemu; by hand or with the label `boot-test`)
keys/, out/          gitignored: signing keys, build output
```

### Features and variants

A feature (`config/features/<name>/`) may hold `packages.txt`, `packages.remove`, `packages.verify`, `rootfs/`
(files laid at their final path), `kernel-module.sh`, `cmdline.txt`; all optional. `config/features/README.md` has
the detail. A variant (`config/variants/<name>.conf`, a `FEATURES="..."` line) is a role: the unit of release,
naming and updates. `VARIANT=<name> ./build.sh image` builds one. `FEATURES="a b"` instead builds the variant
`custom`, which no release carries, so it never finds an update. A new capability is a new feature directory; a new
role is a new variant file. Adding either needs no change to scripts: `scripts/check/check-features.sh` validates names,
that variants only name existing features, and that two features never ship different contents for the same path.

Placeholders in shipped files are `{{NAME}}` with `NAME` in `IMAGE_NAME VARIANT IMAGE_ARCH RELEASE_URL
FEDORA_RELEASE VERSION`, filled by `scripts/build/apply-overlay.sh`; an unresolved `{{UPPERCASE}}` fails the build.
Lowercase `{{x}}` is left alone because it is a just expression. `@x@` and `%x` forms are not used. Adding a
placeholder means adding it to `apply-overlay.sh` and to `KNOWN_PLACEHOLDERS` in `check-features.sh`.

## Build pipeline

`./build.sh image` runs `podman build --target image`, then `scripts/build/export-artifacts.sh` in a container of that
image with the output directory mounted. Stages: `toolbox` (tools and repos), `feature-definitions`,
`kernel-modules`, `rootfs`, `initrd`, `sealed-root`, `image`. `./build.sh rootfs` (or `kernel-modules`, `initrd`,
`sealed-root`) stops at a stage and tags a local image for inspection.

Files leave the build through that export, never through a stage or a build step. A step that writes a large file
saves it as a layer, which costs minutes for gigabytes, and a cached step writes nothing: the disk image is
therefore written by the export, straight into the output directory.

- **Kernel.** `build-kernel-modules.sh` resolves the newest kernel in the repositories once and writes it to
  `kernel-version`; `install-packages.sh` installs exactly that kernel (`KERNEL_VERSION_FILE`). Modules and root can
  never come from different repository states. `installed_kernel_version` fails unless exactly one kernel is present.
- **Modules.** Out-of-tree modules come out as RPMs (their `Requires: kernel-uname-r` pins the kernel). A recipe that
  builds nothing fails. `sign-kernel-modules.sh` signs them with the boot key and then verifies each: built for the
  installed kernel and signed with this build's certificate.
- **Removals.** `packages.remove` is applied with `rpm --erase --nodeps --noscripts`, deliberately skipping dnf's
  solver, only for boot-only tools an image booted from a signed UKI never runs. It skips packages that are not
  installed and fails if the rpm database itself fails. `audit-dependencies.sh` records requirements that dangle
  afterwards (`unresolved-requirements.txt`). `config/dependency-allowlist/workstation.txt` rejects new gaps. Review the
  actual inventory of each new variant before adding its own allowlist; missing policy is report-only.
- **Initrd.** Built from `config/initrd/packages.txt` plus `rootfs/`. `modules.txt` lists required modules; a leading
  `?` marks optional ones (algorithms that may be built in). A required module that does not exist fails the build, and
  the dependency closure is verified. The initrd has only bash, coreutils and util-linux: **no awk, grep, sed**.
  Write initrd scripts in bash builtins.
- **Seal.** `seal-root.sh` makes the erofs and verity tree; `sign-root-hash.sh` signs the root hash; `build-uki.sh`
  pins the hash on the command line of the signed UKI. `stage-release.sh` re-checks that the UKI pins the root hash it
  is about to publish, that the UKI's identity and signer are the expected ones, and that root, verity tree, signature
  and disk image belong together. `scripts/release/uki-section.py` reads PE metadata; only `sbverify` authenticates the payload.
  Test fixtures link an EFI application with `ld -mi386pep` and sign it with `sbsign`. Use mtools for offline ESP inspection.
- **Root hygiene.** `snapshot-factory-etc.sh` moves `/etc` to `/usr/share/factory/etc`, drops what the installation
  leaves there (account-tool backups, `.pwd.lock`, the `brlapi.key` that its package generates at install time, the
  dnf5 state) and empties `/var`, `/tmp`, `/run`, `/dev`, `/proc` and `/sys`. `verify-rootfs.sh` runs right after it
  and fails the build if any of that is back, or if a private key, an ssh host key or a machine id was baked in: a
  secret generated at build time would be the same on every host and is published with the release. When a new
  package generates a secret at install time, remove it in `snapshot-factory-etc.sh` and add it to the check.
- **`/var` starts empty.** The data partition is created empty, so every path a package ships under `/var` is gone on
  the first boot. Most services create their own state (`StateDirectory=`); the ones that cannot (a confined daemon, a
  non-root owner, a label that differs from the parent) need a `d` line in a tmpfiles.d file of their feature, as
  `virt` does for libvirt and swtpm. To find candidates in a built root:
  `rpm --root <root> -qa --dump | awk '$1 ~ /^\/var\// && ($6 != "root" || $7 != "root")'`, then replay
  `systemd-tmpfiles --root <root> --create` and see what is still missing. The SELinux policy store
  (`/var/lib/selinux`) is among the wiped paths on purpose: the policy loads from the compiled copy in
  `/etc/selinux`, so `semodule`, `semanage` and `setsebool -P` do not work at run time, and a policy copied into an
  `/etc` upper layer would otherwise shadow the policy of every later image.
- **Size.** A release file must stay under 2000 MiB, and the root image cannot be split like the install disk image
  (sysupdate downloads it as one file). It holds the root and its hash tree, which is close to one percent of the
  root and does not compress. The `workstation` root is about 1.9 GiB after the release recompression, so
  a package added to a variant is a decision about that headroom: measure with
  `BUILD_MODE=release VARIANT=<name> ./build.sh sealed-root` and read `root.erofs` in the stage image. The NVIDIA
  userspace (about 1.1 GB installed), the firmware set and the compilers are the largest parts. `nvidia-gpu-firmware`
  is left out because it only serves nouveau and nova_core, which the command line blacklists.
- **Manifest.** The `image` stage writes `build-manifest.json` (revision, variant, features, kernel, every package,
  repository hashes, key fingerprints). It travels with every release.
- **Compression.** erofs, initrd and release files default to zstd level 3: higher levels cost many times the build
  time for a few percent of size (level 19 on the root alone took over half an hour on a runner). Override with
  `EROFS_ZSTD_LEVEL`, `INITRD_ZSTD_LEVEL`, `RELEASE_ZSTD_LEVEL` (1 to 22). `BUILD_MODE=dev` is faster still.
- The build needs `--security-opt label=disable` (set by `build.sh`): with SELinux active inside the build container,
  package scriptlets cannot create users once the policy is in the new root.

## Writing scripts

A script here is read far more often than it is written, usually by someone who has not seen it for months and has
to decide whether a change is safe. Write for that reader. These rules apply to every script you add or touch; do
not reformat a script you are not otherwise changing.

### Shape of a file

1. Header comment: what the script does and why, `Usage:`, every environment variable it reads.
2. `set -euo pipefail` and `shopt -s inherit_errexit`.
3. Libraries, each sourced relative to the script (`$(dirname "${BASH_SOURCE[0]}")`), with a `# shellcheck source=` hint.
4. Constants and inputs, `readonly`, resolved **once**. Functions below read these, never the environment again.
5. The steps, in the order `main` calls them; a small helper before the first step that uses it.
6. `main`, last, reading like a recipe: one line per step, in the order things happen. Someone who reads only
   `main` must see what is checked, what is changed and where the point of no return is.
7. The invocation, after it: `main "$@"`.

A script with distinct phases names them in `main` and in section comments (`stage-release.sh`: verify the build,
stage, verify the release; `install-to-disk.sh`: choose, check, confirm, write and verify). Keep checking and
changing in different functions: a function that verifies must not write, and the function that writes should do
little else.

### Names

The verb says what a function does, so a call can be judged without opening it:

| Prefix | Meaning |
|---|---|
| `read_`, `find_` | returns a value on stdout; changes nothing |
| `is_`, `has_` | a yes/no question; status only, no output, no message |
| `require_` | a precondition on input or on the system; ends the script when it does not hold |
| `verify_` | proves that things belong together or that a result is what was intended; ends the script otherwise |
| `select_`, `create_`, `write_`, `stage_`, `remove_` | changes something, and says what |
| `wait_for_` | waits a bounded time |

Variables carry their unit when they have one (`image_bytes`, `timeout_seconds`). No abbreviations a newcomer has to
guess. Do not wrap a single obvious command in a function only to give it a name.

### Failures

- `scripts/lib/console.sh` has two functions and they are not interchangeable. **`fatal`** prints and exits: use it
  in executables. **`error`** prints and returns 1: use it in libraries and write `error "..."; return 1`, because a
  library that exits takes its caller down, and inside `$(...)` an exit only ends the substitution.
- A failure must stop the step, not just be printed. Never rely on `set -e` inside a function that may be called
  from `if`, `!`, `&&` or `||`: there it is off. Where a function's result decides something, test it explicitly.
- Assign, then use: `value=$(command)` on its own line. `local value=$(command)` and `printf '%s' "$(command)"`
  hide the command's failure, and the script continues with an empty value.
- "Could not find out" is never "no". A check that cannot run fails. When a decision authorizes a change, read the
  state into a variable, and decide with a `case` that names every expected state and refuses the rest.
- Write `if`, not `A && B || C`. Messages go to stderr, values to stdout; never mix a prompt with output a caller
  parses. Keep the wording of a message that a test or an operator relies on.
- One owner for cleanup: the entry point sets the `trap`, and it removes only what the script itself created.

### State

Pass values as arguments. A script-wide variable is acceptable for the one thing the whole script is about (the
files of the image being installed, the private directory being cleaned up); declare it at the top with a comment
that says who sets it and who reads it. No dynamic scoping: a function reads its arguments and the `readonly`
inputs, not the locals of its caller.

### Sharing code

- Share a **rule**, not a line. Something belongs in a library when two scripts must agree on it or the system
  breaks (how an artifact is named, how a version is validated, what a certificate's fingerprint is). Two similar
  pipelines with different contracts stay separate.
- A library has one subject, named by its file (`fingerprint.sh`, `version.sh`). No `common`, `utils` or `helpers`.
  Sourcing it defines functions and constants; it does not change options, directory, traps or umask, and it does
  not exit. A library that needs configuration says so at the top (`image-identity.sh` reads `IMAGE_CONFIG`).
- A producer and the check of its product stay independent. `stage-release.sh` and the installer each have their
  own code for the sequence of image parts, and tests compute expected values with other tools than the code under
  test. Sharing would let one mistake approve itself.
- A script lives where it is used: `build/`, `release/` or `check/`. A library used by one of them stays beside its
  users (`release/github-release.sh`); `lib/` is for rules that several of them, or the entry points, share. `lib/` is
  copied into the first build stage, so a change there rebuilds everything: nothing the build does not need goes in it.
- Trees do not share files: `scripts/lib` exists only on the build host and in the build container, the initrd has
  only bash builtins, and the shipped commands in `libexec` see neither. Commands of one tree may share a sourced
  file that ships beside them, found relative to the script, never through `PATH`, `/etc` or the working directory.
  The shipped commands still define their own `die`, which exits; do not copy that name into `scripts/`.
- Prefer what the platform provides over code: a tmpfiles.d line, a unit option, `--json` output of a tool read
  with `jq` where `jq` exists. Do not add a dependency to save a few lines.

| Rule | Owner | Used by |
|---|---|---|
| Reporting a failure | `lib/console.sh` | every script and library under `scripts/`, `build.sh`, `vm.sh`, the installer |
| Fingerprint of a certificate, digest of a public key, comparing a pin | `lib/fingerprint.sh` | `sign-root-hash.sh`, `stage-release.sh`, `restore-keys.sh`, `write-build-manifest.sh` |
| Image name, variant, artifact names, selecting a local build | `lib/image-identity.sh` | `build.sh`, `vm.sh`, the installer, `plan-partitions.sh`, `stage-release.sh`, the build steps |
| Version format | `lib/version.sh` | `build.sh`, the release scripts |
| Compression levels | `lib/build-profile.sh` | the build steps, `stage-release.sh` |
| State of a GitHub release | `release/github-release.sh` | `draft-release.sh`, `upload-release.sh`, `publish-release.sh` |
| The lock every account change takes | `libexec/myosc/account-lock.sh` (shipped by `base`) | `user-create`, `user-forget`, `root-lock` |
| The node of the opened data volume | `libexec/myosc/data-mount.sh` (shipped by `base`) | `health-check`, `pool-add`, the account commands |
| Paths the image and the initrd must agree on (bootstrap key, mapping name) | each tree states its own; `tests/tree-agreement.test.sh` compares them | `data-seal`, `bootstrap-key-state`, `unlock-data`, `unlock-pool-members`, the `Containerfile` |
| EFI variable paths and the PARTUUID pattern | `libexec/myosc/efi-constants.sh` (shipped by `base`) | the ESP mount generator, `esp-check`, `health-failed`, `security-check`, and `check-boot.sh` on the build host |

`KEYS_IDENTITY` in `build.sh` is deliberately not a fingerprint from the library: it is a cache key over all public
key material, compared with nothing.

### Commands that destroy or publish

One visible path leads to the irreversible step: choose and authenticate the input, check the target, show what
will happen, ask, **check the target again**, act, then prove the result. No option skips the question, and no
branch falls back to a weaker check. What was verified is what is used: verify a private copy and work from that
copy, or the file can change between the check and the use. A release directory is filled only after everything
in it was verified.

### Testing a script

When a test needs to source a script with effects, end it with `if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main "$@"; fi`.
The test can then replace only the system boundary (`sudo`, `lsblk`, the block-device test) with functions, so
every check and message under test is the real one. Run the sourced script in its own `bash` process, not in a
function called from `if`, or `set -e` is off and the test proves nothing. A simple executable does not need to be
sourceable. Never test by cutting lines out of a script, and never add a switch that turns a production check off.

## Runtime layout and invariants

Read this before changing boot, `/etc`, mounts, units or update behaviour. Mount experiments run under `unshare -m`
against a loopback filesystem and a fake root, never on the live `/etc`, `/usr` or `/var`: a stray `umount /etc` takes
a host down.

### Boot path

```
firmware -> systemd-boot -> signed UKI
  initrd: myosc-attach-root-image  /usr/libexec/myosc/attach-root-image: mount the images partition of the booted
                               disk at /run/myosc/images, attach the root image the UKI names as a loop
                               device, record the disk at /run/myosc/boot-disk
          veritysetup (root hash from cmdline, signature checked by the kernel) -> /sysroot (erofs)
          systemd-repart       on /run/myosc/boot-disk: grows the images partition and creates the data
                               partition on first boot, then systemd-growfs on /run/myosc/images
          myosc-unlock-data    /usr/libexec/myosc/unlock-data: find-data-partition, then bootstrap key, then TPM2, then a prompt
          sysroot-.etc.mount   btrfs subvolume /etc -> /sysroot/.etc
          myosc-etc-prepare    mkdir the layers, apply queued etc resets, stamp SELinux labels
          sysroot-etc.mount    overlay: lower /usr/share/factory/etc, upper /.etc/etc, work /.etc/.work
  root:   var, home, srv mounts (explicit units); efi.mount from the generator; multi-user.target
```

- **Why `/etc` is assembled in the initrd.** PID 1 reads `/etc/selinux/config` and `system.conf` synchronously at
  startup, so nothing in the running system can mount over `/etc` in time. The overlay mounts are inherited across
  the pivot and are not owned by a unit in the real system.
- **Overlay rules (verified, load-bearing).** `workdir` and `upperdir` must be on the same mount and, on btrfs, the
  same subvolume, or every copy-up fails with `EXDEV`. Neither may contain the other, so the subvolume mounts at
  `/.etc` and holds `etc/` and `.work/` as siblings. The upper is stamped `etc_t` before the overlay mounts, or `/etc`
  comes up `unlabeled_t`. `IgnoreOnIsolate=yes` on the mounts keeps `initrd-cleanup` from stopping them before the pivot.
  Copy-up is per file and permanent until reset; deleting a factory file leaves a whiteout.
- **Never edit the upper of a mounted overlay.** `myosc etc-reset` therefore only queues paths in `/.etc/reset.queue`;
  `apply-etc-reset` in the initrd removes them before the overlay mounts, skipping any path that is unsafe or reached
  through a symlink.
- **Do not point generator inputs into `/home`.** Generators run before any mount.
- **No gpt-auto.** `systemd-gpt-auto-generator` is unreliable on verity installs, so `/var`, `/home`, `/srv` are explicit
  units with their own options.

### Partitions and root images

`config/partitions/*.conf`: ESP, `images`, data. They ship in the root and the initrd for first boot; the build
appends the `disk-image/` fragments to the first two, which add the boot files and the root image of the build.
`config/partitions/root-image/` is a separate set and never reaches a host's disk: it is the partition table
inside a root image.

- **A root is a file, `<image>-<variant>_<version>_<arch>.root.raw`, on the `images` partition.** The file is a
  disk image with the erofs root, the dm-verity hash tree and the verity signature, written by
  `build-root-image.sh` with repart and `CopyBlocks=`. Its root and hash partitions take their UUIDs from the
  root hash, as the Discoverable Partitions Specification expects. Attached with `losetup --partscan`, they are
  what the stock `systemd-veritysetup-generator` looks for from `roothash=`, so the UKI, the command line and
  the verity units are the same as with real partitions. The fixed partitions this replaced wasted their free
  space, bounded the size of a root, and tied the number of kept roots to the partition table.
- **The image is chosen by content, never by name.** `attach-root-image` reads the partition table of every
  `*.root.raw` with `partx` and attaches the one that holds the PARTUUID the root hash stands for. A renamed,
  stale or foreign file cannot be booted by mistake, and dm-verity proves what the loop device serves. The file
  name carries the version for sysupdate only. The labels inside the image (`root-<version>`) are for whoever
  inspects one; GPT labels hold 36 characters, which still bounds the version string (`validate_version`
  enforces it: `-rc.N` and `-beta.N` fit, `-alpha.N` does not).
- **The images partition is found by a GPT type of its own, on the disk the boot loader was loaded from**
  (`LoaderDevicePartUUID`). Without that report it must be the only one attached; `attach-root-image` refuses to
  guess between two and refuses a second partition with the PARTUUID of the booted ESP. The type is private so
  that no generator and no desktop mounts the partition. It is stated in `10-images.conf`, `attach-root-image`,
  `stage-release.sh` and `install-to-disk.sh`; `tests/tree-agreement.test.sh` compares them.
- **ext4, not encrypted, mounted at `/run/myosc/images`** with `rw,noatime,nodev,nosuid,noexec` after an
  `e2fsck -p` (status 0 or 1 is accepted). It must be readable before the data volume is unlocked, and its
  content is public and self-proving. The mount is made in the initrd, inherited across the pivot and owned by
  no unit of the real root, like the `/etc` mounts, so nothing stops it at shutdown while the root still reads
  from it. `attach-root-image` labels the directory and the running image `var_lib_t` with `setfattr`: the
  policy is not loaded yet, and files sysupdate creates later inherit the label of the directory.
- **Nothing derives the disk from the root device any more.** `/dev/mapper/root` sits on a loop device, so
  `attach-root-image` leaves `/run/myosc/boot-disk`. `systemd-repart` is run on that link in the initrd and in
  the real root (left to itself it works on the device under the root file system), and `find-data-partition`
  reads the data partition from it. With the disk named, a settled disk makes repart print "No changes." and
  exit 0, so `SuccessExitStatus=1` is gone from both drop-ins: a repart failure is a failure again.
- **The images partition is mounted while repart grows it** on first boot, so the initrd drop-in follows repart
  with `systemd-growfs` as `ExecStartPost=-`: a failure there costs space, not the boot.
- **`InstancesMax=2`** in `10-root.transfer` and `90-uki.transfer` is the number of kept roots. Raise both
  together; the images partition (5G to 20G) and the 2G ESP bound it.

### Data disk and secrets

- `config/features/base/rootfs/usr/libexec/myosc/data-seal` enrols TPM2 against the signed PCR 11 policy, **proves the
  TPM unlocks the disk** with a token-only credential test without mounting it again, creates or asks for
  the recovery key, and only then kills the bootstrap slot, authorized by the recovery key. It is idempotent. Killing a
  slot must be authorized by a different slot. `data-seal --passphrase` runs the same steps with a passphrase of the
  owner in place of the TPM2 slot, for a machine without a usable TPM2; the mode is always the operator's explicit
  choice, never a fallback, because a TPM that is only disabled in the firmware looks the same as none. A key file
  shows as `password` in `systemd-cryptenroll`, so a passphrase slot can only be recognized by its type once the
  bootstrap key is retired; before that the passphrase is asked and tested.
- The initrd unlock tries the bootstrap key first, falls back to the TPM, and asks at the console last, so a host
  keeps booting after `data-seal` in either mode. That prompt serves the passphrase mode, the recovery key and a TPM
  that refuses alike; no other unlock path exists for the passphrase mode.
- A retired bootstrap key ends `data-seal`: it reports the mode and changes nothing, whatever option it was given.
  Converting between the modes and rotating a passphrase are not implemented. A resumed run recognizes a passphrase
  by testing it, so a different one typed on resume is enrolled as a second slot, not as a replacement.
- Secrets are read with `IFS= read -r -s`: without `IFS=` the shell drops the spaces around what was typed and
  another secret is enrolled than the one the operator confirmed.
- Pool members (`data-<N>` LUKS labels) are opened by `unlock-pool-members` under `data-<N>-<LUKS UUID prefix>`, so duplicated labels never share a mapper name. Every attach passes `headless=yes`, so only the one shared passphrase prompt can ask. It is a service because generators run before udev sees any disk and the crypttab lives on the pool itself. `myosc pool-add` is the supported way to create a member; disks that gate neither `/var` nor `/etc` use a normal `/etc/crypttab`.
- `find-data-partition` takes the one partition of type `var` on the disk `attach-root-image` recorded
  (`/run/myosc/boot-disk`) and refuses ambiguity. Do not select by label alone: every myosc disk shares labels.
- The bootstrap key is public in every release artifact (initrd on the ESP). A host is protected only after `data-seal`;
  `myosc security-check` calls `data-seal --check` to verify retirement, recovery enrollment and either TPM unlock
  or, without a TPM2 slot, an enrolled passphrase. A TPM2 slot that exists and does not open the volume fails the
  check even next to a passphrase.
  Enrollment alone does not prove the operator has retained the recovery credential.

### The ESP

`/efi` is generated by `myosc-esp-mount` from the `LoaderDevicePartUUID` EFI variable (the PARTUUID systemd-boot was
loaded from) and mounted by PARTUUID. A static `efi.mount` bound to `by-partlabel/esp` would mount the wrong ESP when
two myosc disks are attached (installer media, a cloned disk) and `sysupdate` would write the UKI to the wrong disk
and report success. Without the variable nothing mounts and the update tools refuse to write. `esp-check` compares
`LoaderDevicePartUUID` to the PARTUUID of the `/efi` mount; `update` and `boot-sync` call it first. It ties `/efi`
to the running root through the root image: the loop device under `/dev/mapper/root` must serve a file whose
device number is that of the mount at `/run/myosc/images`, and `/efi` must be on the disk of that partition.

### Update, health, rollback

- `myosc update` runs `systemd-sysupdate` through `/usr/libexec/myosc/sysupdate`, which passes `--verify=yes` when a
  manifest keyring is present and refuses otherwise (override: `MYOSC_INSECURE_UPDATE=1`, a conscious choice).
  Transfers fetch with `url-file` from `{{RELEASE_URL}}` and match `{{IMAGE_NAME}}-{{VARIANT}}_@v_...`; a host only sees
  its own variant. The root transfer is a `regular-file` target at `/run/myosc/images`, fed by the compressed
  `.root.raw.zst` of the release; the signed UKI is written last.
- A new version boots with three tries. `myosc-health.service` runs the base checks plus executables in
  `/usr/lib/myosc/health.d` and `/etc/myosc/health.d`, ordered before `boot-complete.target`;
  `systemd-bless-boot` only marks the entry good when they pass. Blessing renames the entry on the ESP, so `init_t`
  needs rights on `dosfs_t`: `usr/share/myosc/selinux/myosc.cil`, installed by `configure-rootfs.sh` with
  `semodule --noreload --install` in the chroot.
- `rollback` modes: `once` (previous version one boot, `bootctl set-oneshot`), `pin` (`set-default`), `unpin`
  (`set-default ""` unsets it). `update` unpins when a newer version exists. It skips exhausted `+0-N` entries and
  entries of other variants.
- A/B rolls back the root only. `/etc` and `/var` are not versioned, so a migration done by a newer version stays after
  a rollback. Keep migrations backward compatible.
- A signed manifest proves who published, not freshness. sysupdate never installs an older version than it holds; a
  withheld manifest only keeps a host where it is.

### Operator interface

Recipes are `*.just` files under `usr/share/myosc/just` (and `/etc/myosc/just` on a host), imported by `/usr/bin/myosc`
with `set positional-arguments`. Rules:

- Never interpolate user input into shell with `{{name}}`. Use exported parameters (`user-create $name`) or `"$@"`.
- Anything that can lock people out goes through `user-guard` (`name-valid`, `can-forget`, `can-lock-root`): not the
  operator's own account, not the last administrator who can log in, and root is locked only if a wheel user has a
  password, a real shell and an unexpired account.
- `bridge-setup create` copies static addressing from the profile it replaces and restores the old profile when the
  uplink does not return within `UPLINK_TIMEOUT` (default 40 s).
- `security-check` and `health-check` are written as checks: **a check that cannot run is a failure**, never a skip.

## Keys, signing and releases

- Keys in `keys/` (gitignored): `boot.key`/`boot.crt` (Secure Boot, UKI, modules), `pcr.key` (signed TPM policy),
  `data.key` (bootstrap LUKS key). `build.sh keys` creates missing ones for local builds. Release builds set
  `MYOSC_REQUIRE_KEYS=1` and fail instead of creating any, because a release signed by new keys would orphan every host.
  `scripts/release/restore-keys.sh` rebuilds `keys/` from CI secrets and validates that they belong together.
- The update manifest has its own key (`scripts/release/generate-manifest-key.sh`; public half committed as
  `config/trust/manifest-keyring.pgp`, private half in the secret `MYOSC_MANIFEST_KEY`). The generator refuses to
  overwrite the keyring: replacing it in one step strands every installed host. Rotation needs an image that trusts
  both keys first.
- Release workflow (`release.yml`): a tag `YYYY.MM.DD.NN` or `-rc.N` / `-beta.N` starts it. `plan` runs checks and
  validates the tag with a read-only token; `draft` is the only job before the builds that may write, and creates the
  **draft** release after checking the tag is a commit of `main`; `build` is a matrix over `config/variants` and
  uploads each variant with `scripts/release/upload-release.sh`, which compares the digests GitHub reports; `publish` runs
  `scripts/release/publish-release.sh`, serialized across runs: it merges the manifests, signs `SHA256SUMS`, checks that the
  release holds exactly the listed files with the listed digests, publishes, and sets `latest` on the highest stable
  tag. The token is passed to the steps that need it, never job-wide. Only a push event on a tag publishes; a manual
  run builds one variant with throwaway keys and uploads nothing.
- Every script that changes a release goes through `scripts/release/github-release.sh` and refuses a release that is not
  a draft. A published release is never edited: installed hosts may already have read its manifest.
- `systemd` and `sort -V` order `X.NN-rc.1` **after** `X.NN`. A candidate takes a lower `NN` than its release.
- Actions are pinned to commit SHAs and `actionlint` runs in `check.yml`. Branch protection and the tag ruleset are
  repository settings only the owner can set; the workflow's own check that a tag is on `main` is the fallback.
- GitHub release assets are limited to 2000 MiB each: `stage-release.sh` splits the disk image into `.partNN` files
  of `PART_SIZE`. The installer joins them. If a root approaches the limit, raise compression before splitting more.
- `stage-release.sh` requires an empty or new release directory, verifies the build, stages into a private
  directory next to the release directory, and runs `verify_release` (checksums, `zstd --test`, parts, size limit)
  there. The release directory receives the files only afterwards, so a refused release leaves nothing to upload.
  Keep it that strict.

## Tests

`tests/*.test.sh` each end with `<name>: ok`. They run real scripts against temporary directories, loopback files,
and stubs only for tools that need privileges or hardware (`rpm`, `getent`, `passwd`, `nmcli`). Examples worth copying:
`data-seal --passphrase` against a LUKS file through a pty, `semodule` against a throwaway chroot, mount logic under
`unshare -m`, the installer run to the end against a file with only `sudo` and `lsblk` replaced. Add or extend a
test with every behaviour change. Test names read like sentences. Shared helpers do not
live in helper files; keep them in the test that uses them.

The scenarios in `tests/vm/scenarios/` are parts of `check-boot.sh`, not tests of their own. Each holds one function
named after its argument, then the steps only it needs. What drives the VM or is checked by several lives in the runner.

What no `tests/*.test.sh` covers: anything that needs a boot. `tests/vm/check-boot.sh` covers part of that (see the rules for boot below).
Nothing covers the recovery key typed at the boot prompt, real firmware, TPMs and GPUs, or the release workflow on a
runner. Do not claim these work; say they were not exercised.

## Keeping the repository current

- **Fedora release.** `config/image.conf` `FEDORA_RELEASE`; repos in `config/repos` and `toolbox` follow it. After a
  bump, rerun the full build and check `packages.verify`, the module build and the initrd module list.
- **Versions.** Use the latest stable of everything, and check what is current; pin container images and actions to
  specific versions (actions by commit SHA). Never `:latest`.
- **Initrd modules.** Module names change between kernels. `copy-initrd-modules.sh` fails on a missing required module;
  when it does, check the module against the new kernel and either rename it or mark it `?` if it is built in.
- **Kernel tuning.** Lives in `usr/lib/sysctl.d/50-myosc-*.conf` and udev rules, split by concern. Do not repeat a value
  systemd already sets (`rp_filter`, `protected_hardlinks`, `protected_symlinks`, `sysrq`) and do not pin a size the
  kernel scales with RAM. Check a key exists with `sysctl -N`. `etc/tmpfiles.d/root.conf` is empty on purpose: it masks
  Fedora's `z / 555`, which fails on the read-only root at every boot.
- **Documentation.** Behaviour users rely on goes in `README.md`; rationale, invariants and gotchas go here. When you
  move a section, fix every reference, including comments in units and scripts. Comments in code state the rule or
  the reason in general terms and must outlive the ticket, PR or conversation that caused them.
- **Lessons.** When a bug teaches something, add the rule to the section it belongs to, in general terms. Remove
  entries that are no longer true.

## Decisions and exceptions

These are deliberate; do not "fix" them.

| Item | State | Why |
|---|---|---|
| No shim, own key as PK/KEK/db | accepted | Full control of the chain; enrolment is never forced, a host is unprotected until enrolled and `security-check` says so |
| `rpm --erase --nodeps --noscripts` for `packages.remove` | accepted | The solver refuses to remove packages a protected one merely suggests; the audit records what dangles |
| Public bootstrap LUKS key | accepted | Needed to boot a fresh install unattended; `data-seal` retires it |
| Static ESP mount | declined | Wrong-ESP hazard, see "The ESP" |
| Root images on an unencrypted ext4 partition, not on the data volume | accepted | The root must be readable before the data volume is unlocked, and reading every block of a public, verity-protected root through dm-crypt costs time for no secrecy. btrfs would add nothing a few large read-only files use |
| The verity signature partition stays in a root image | accepted | The kernel gets the signature from the initrd (`root-hash-signature=`), so nothing reads it at boot; it keeps an image self-describing and lets `stage-release.sh` check it |
| `UnifiedKernelImages` built by `ukify` in our pipeline | rule | Distribution kernel-install hooks need a live systemd and `/proc` |
| `-alpha.N` prereleases | rejected | Partition label limit |
| zstd level 3 by default | accepted | Time over a few percent of size; configurable |
| Pool unlock at runtime | partially exercised | Two virtual disks, real dm-crypt and a software TPM have been exercised. Hardware, missing members and additional members next to a passphrase-sealed primary still need qualification |
| `FEATURES=` builds named `custom` | rule | Never matches a release, so a local experiment can never update itself |
| Power policy tools such as TLP or `powertop --auto-tune` | declined (carried over from myosi) | `power-profiles-daemon` owns it in the `power` feature; a second tool would fight it |
| Homebrew installed by a command, not by a boot unit | accepted | The prefix needs an owner, and a boot unit would have to guess which user and run with a SELinux context nobody has booted; `sudo myosc homebrew` runs as the invoking user's own login and is idempotent. Not verified under enforcing SELinux |
| Homebrew leaves no downloads behind | rule | `homebrew-setup` runs `brew autoremove` and `brew cleanup --prune=all --scrub` after the clone and after the bundle; the git clone stays full because the first update fetches every tag anyway. Never set `HOMEBREW_NO_INSTALL_FROM_API`: it clones homebrew-core, which is over a gigabyte |
| Text consoles are kmscon, never started on the greeter's terminal | rule | Fedora's default, and its preset is repeated in ours so a change there is noticed. `greetd.service` conflicts with `kmsconvt@tty1.service`, so under `graphical.target` the console on the first terminal is never started; do not launch the compositor from a kmscon login, whose terminal switching shortcuts stay active under it |

## Relation to myosi

myosi (`../myosi`) is the mkosi-based sibling and the source of most features and lessons. Compare before inventing:
the sysext layer, `myosi-data-attach` (multi-disk LUKS and btrfs pool), `bridge-create`, desktop and NVIDIA details live
there first. Differences to keep straight: myosc has no sysexts (features are built into one image per variant), builds
from a `Containerfile`, mounts `/efi` by boot PARTUUID, verifies a signed manifest, and gates blessing on a health check.
When a lesson from one applies to the other, port it and say so in the commit.

## Rules for boot, unlock, releases and operator commands

- **Initrd units chain with `Requires=`, not only `After=`.** Ordering alone lets a later unit start after an earlier
  one failed, and the system would switch root onto a half-assembled `/etc`. `sysroot-etc.mount` is also
  `RequiredBy=initrd-switch-root.target`. `systemd-repart.service` is the one link that stays `Wants=`: it
  conflicts with `initrd-switch-root.target`, and a required unit that conflicts with the target makes
  `initrd-cleanup.service` fail and the boot stop in the emergency shell. `apply-etc-reset` is the exception inside the chain: it always exits 0 and
  keeps a path it could not remove in the queue, because a reset that fails must not stop the boot.
- **Ask `lsblk` about one device with `--nodeps`.** Without it the device mapped on top of a partition (the verity
  root, an opened LUKS volume) is listed too, and in list output it comes first, so `head -n1` returns the wrong line.
- **The initrd asks nothing until it has to.** `unlock-data` and `unlock-pool-members` try the bootstrap key and the
  TPM with `headless=yes,tries=1` first, and prompt only for what is still locked. A prompt on a host without a
  console is a hang.
- **`bootstrap-key-state <device>` is the one place that decides whether the published key still opens a volume.**
  `data-seal`, `security-check` and `provision` all call it. It reads cryptsetup's exit status (2 is a wrong key),
  never its messages, and anything it cannot decide is an error, not "retired".
- **Every key-file or passphrase test of a LUKS volume passes `--disable-external-tokens`.** Otherwise `cryptsetup
  open` unlocks through the TPM2 token before it looks at the key, and reports the TPM2 slot as the one the key
  opened. A loop that removes "the slot the bootstrap key opens" then removes the TPM2 slot. `data-seal` also
  refuses to remove the slot of the TPM2 token or of the recovery key, whatever the test says.
- **The TPM2 slot of a volume in use is proven with `cryptsetup open --test-passphrase --token-only --token-type
  systemd-tpm2`.** A second `systemd-cryptsetup attach` of a mapped volume fails with "device in use", so a proof
  built on it can never pass on a running host.
- **`user-create` refuses all existing accounts.** A locked password does not identify interrupted creation.
  Check homed independently of NSS. Never grant access to UIDs with retained `/srv/users` or external graphroot state.
  Homed creates an immediately usable account, so choose an unused home UID *before* creation. Generate both PAM
  stacks with `authselect` in the rootfs, not just an authselect declaration. Keep the homed wizard disabled.
  Use grow-only LUKS homes as in myosi: shrinking Btrfs during logout risks interruption on shutdown.
- **Account protection needs both local and homed membership.** Check NSS and userdb, password eligibility,
  shell and expiration. A failed enumeration is not an empty group. Serialize account operations and repeat
  the guard and identity checks after confirmation. Inspect privileged homed JSON only in a pipe, never log it.
  An inactive homed account can resolve to `/` with a fallback shell in NSS. Check the record's real shell and
  the current machine's binding for storage and image path. Never pass a homed account to `userdel`.
- **A signed root image is not a disk, although it has a partition table.** Inspect the actual private raw copy before asking to erase, including
  on unverified installs. Recheck disk sequence, identity, capacity and use after confirmation. Never infer
  artifact purpose from a compression suffix.
- **`vm.sh` uses the 4 MB OVMF build.** The 2 MB build has no TPM support: the firmware measures nothing, every PCR
  stays zero, and sealing cannot be tested.
- **`esp-check` proves three things:** `/efi` is the partition the firmware booted, that partition is on the disk
  that holds the running root image, and its PARTUUID is unique among attached disks. Every command that writes to the ESP runs it.
- **A recipe with logic is a script in `libexec` with a test**; the recipe only calls it.
- **Operator commands that take arguments are scripts in `libexec`, called with `"$@"`.** `scripts/check/check-recipes.sh`
  fails `just check` when a recipe interpolates one of its parameters, and when the shipped recipe files do not parse
  together.
- **`myosc update` accepts a version and nothing else.** Passing arbitrary options through to `systemd-sysupdate`
  would let a caller disable verification or change the source.
- **Network changes run under a NetworkManager checkpoint** (`CheckpointCreate` with a rollback timeout), so a change
  that cuts the session off undoes itself. Both creation and deletion require a checkpoint. Restore the saved
  uplink by UUID and refuse to delete profiles by display name.
- **Subordinate ID ranges are appended, never rewritten.** Files of existing containers are owned by IDs of the
  first range. `usermod` needs a classic account, so homed uses an append under the same allocation lock.
  Keep per-user storage selection opt-in. Never silently change an existing graphroot or create Quadlets.
  Linger cannot authenticate a homed user. An external graphroot avoids home image capacity and ID-mapping
  constraints, but does not unlock the user's configuration or protect the store with the home password.
- **Only a positive Btrfs identity match keeps a newly opened pool mapping.** Retry transient discovery,
  close unknown and foreign mappings, and stop if closure fails. A successful unlock is not proof of membership.
  Preserve `single` data allocation; adding a member is not a redundancy or backup operation.
- **Mount sources can be aliases.** Btrfs may report the kernel dm node rather than its mapper symlink after
  a multi-device reboot. Use `libexec/myosc/data-mount.sh` to compare the underlying node, and still require
  the correct subvolume. A matching Btrfs UUID alone cannot distinguish a clone.
- **Scripts that compute a value in `$(...)` set `shopt -s inherit_errexit`,** and the Containerfile assigns the result
  of `feature-files.sh` to a variable before using it. A failing command substitution inside another command's
  arguments is otherwise ignored, and the build continues with an empty list.
- **`KEYS_IDENTITY`** is a build argument made of the public halves of the keys. Secrets are not part of the build
  cache key; without it a build after a key change reuses layers signed with the old key.
- **A test that needs a UKI, a verity tree or a signed hash builds a real one** in its own file. There are no shared
  test helpers, and a stub that only looks like the artifact proves nothing about the checks.
- **`update` runs `vacuum` first.** sysupdate downloads a root image under a temporary name and renames it when
  it is complete, so an interrupted update leaves no file `attach-root-image` would consider; the vacuum keeps
  the images partition from filling with what such runs leave behind.
- **Interactive console exchanges are never logged**, even on failures. They include recovery material.
- **`tests/vm/check-boot.sh` is the runtime proof** for boot, unlock, `/etc`, health and provisioning changes. State in
  the pull request whether it ran. It boots one VM with a software TPM and one without a TPM, sealed with a
  passphrase typed at the second boot after a wrong one. The first VM has a homed administrator and a two-disk pool.
  `check-boot.sh update <newer-version>` is the proof for the update path and needs two builds with the same keys. Only
  the feed address and the trusted manifest key are the test's, set in the VM's `/etc`; the definitions and the
  verification are the shipped ones. It does not cover the recovery key at the boot prompt, the GitHub feed, real
  firmware or real TPMs.

Open decisions that belong to the owner, deliberately not taken here: separate offline PK/KEK keys instead of one
boot certificate, a TPM-plus-PIN unlock mode, a minimum strength for the sealing passphrase, the group set of an administrator, a variant without
`devel` or `desktop` for servers, gaming defaults, and tracking the hash of each factory file so `etc-list` can tell a
file the host changed from one that an older image shipped differently.
