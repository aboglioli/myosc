#!/usr/bin/env python3
"""Prints the .cmdline section of a unified kernel image.

Reads the PE section table directly: objcopy exits non-zero when it writes to /dev/null and rejects some signed
images, so it cannot be trusted to tell a missing section from a quirk of the tool.

Usage: uki-cmdline.py <uki.efi>
"""

import struct
import sys


def section(data: bytes, wanted: bytes) -> bytes | None:
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[pe : pe + 4] != b"PE\0\0":
        return None
    count, optional_size = struct.unpack_from("<H", data, pe + 6)[0], struct.unpack_from("<H", data, pe + 20)[0]
    table = pe + 24 + optional_size
    for index in range(count):
        name, size, _, raw_size, raw_offset = struct.unpack_from("<8sIIII", data, table + 40 * index)
        if name.rstrip(b"\0") == wanted:
            return data[raw_offset : raw_offset + min(size, raw_size)]
    return None


def main() -> int:
    with open(sys.argv[1], "rb") as image:
        content = section(image.read(), b".cmdline")
    if content is None:
        return 1
    sys.stdout.buffer.write(content.rstrip(b"\0"))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, struct.error):
        sys.exit(1)
