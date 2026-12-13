# AGENTS.md — working on myosc

`README.md` is for people building and operating myosc; this file is for whoever edits it.

- Base branch `main`. Work in a worktree under `.worktrees/`, named after the branch with `/` replaced by `-`.
- Conventional commits, one line, signed. Never push, tag or release unless asked.
- Placeholders in shipped files are `{{NAME}}`, filled at build time; `@x@` and `%x` forms are not used.
- Run `just check` (shellcheck at style level, feature validation, tests) before committing.
- Root partitions are labelled `root-<version>` in the shipped image: systemd-sysupdate reads the installed version from the label (`root-@v`). Do not give a shipped slot a fixed name such as `root-a`.
- The initrd unlock tries the bootstrap key first and falls back to the TPM, so a host keeps booting after `myosc data-seal` kills the bootstrap key.
- A change to boot, verity, the data partition or `/etc` needs a qemu boot (`just vm fresh`) before it is done; say in the commit or PR what was not booted.
- Kernel and storage tuning lives in `usr/lib/sysctl.d/50-myosc-*.conf` and the udev rules, split by concern. Do not repeat a value systemd already sets (`50-default.conf`: `rp_filter`, `protected_hardlinks`, `protected_symlinks`, `sysrq`) and do not pin a size the kernel already scales with RAM (`fs.file-max`, `user.max_user_namespaces`). Check that a key exists with `sysctl -N` before adding it.
- `etc/tmpfiles.d/root.conf` is empty on purpose: it masks Fedora's `z / 555`, which fails on the read-only root at every boot.
