Partitions of a root image, the file a host keeps one of per installed root. It is a disk image of its own:
the erofs root, its dm-verity hash tree and the signature of the root hash, each exactly as large as its
content. They never become partitions of a host's disk. {{ROOT_UUID}} and {{VERITY_UUID}} come from the
dm-verity root hash, as the Discoverable Partitions Specification expects, so a root image attached as a loop
device is found from the root hash on the kernel command line alone. The labels carry {{VERSION}} for
whoever inspects an image; nothing reads the version from them.
