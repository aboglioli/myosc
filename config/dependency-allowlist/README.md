# Dependency allowlists

`<variant>.txt` lists the package requirements that nothing in the image of that variant provides, one per
line, with a `#` comment saying why each is accepted. They exist because boot-only tools are removed without
their dependents (`packages.remove`).

A build writes what it found to `out/unresolved-requirements.txt`. With an allowlist for its variant, a
requirement that is not listed fails the build. Without one the list is only recorded: review it, then commit
what is justified as `<variant>.txt`.
