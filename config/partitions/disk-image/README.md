Partitions the disk image ships. Each file here is appended to the definition with the same name in the
parent folder when the image is built. The partitions without a file here are created on first boot.
{{ROOT_UUID}} and {{VERITY_UUID}} come from the dm-verity root hash. The root labels carry {{VERSION}}
because systemd-sysupdate finds the installed version in the partition label (`root-@v`).
