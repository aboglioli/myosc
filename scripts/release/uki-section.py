#!/usr/bin/env python3
"""Prints a section of a unified kernel image, or the signer certificates of its Secure Boot signature.

Reads the PE headers directly: objcopy exits non-zero when it writes to /dev/null and rejects some signed
images, so it cannot be trusted to tell a missing section from a quirk of the tool.

Usage: uki-section.py <uki.efi> <section>       for example .cmdline or .osrel
       uki-section.py <uki.efi> --signature     the PKCS#7 signature (DER), empty when the image is unsigned
"""

import struct
import sys

PE32_PLUS = 0x20B
SECURITY_DIRECTORY = 4


def pe_offset(data: bytes) -> int | None:
    offset = struct.unpack_from("<I", data, 0x3C)[0]
    return offset if data[offset : offset + 4] == b"PE\0\0" else None


def section(data: bytes, wanted: bytes) -> bytes | None:
    pe = pe_offset(data)
    if pe is None:
        return None
    count, optional_size = struct.unpack_from("<H", data, pe + 6)[0], struct.unpack_from("<H", data, pe + 20)[0]
    table = pe + 24 + optional_size
    for index in range(count):
        name, size, _, raw_size, raw_offset = struct.unpack_from("<8sIIII", data, table + 40 * index)
        if name.rstrip(b"\0") == wanted:
            return data[raw_offset : raw_offset + min(size, raw_size)]
    return None


def signature(data: bytes) -> bytes | None:
    pe = pe_offset(data)
    if pe is None:
        return None
    optional = pe + 24
    directories = optional + (112 if struct.unpack_from("<H", data, optional)[0] == PE32_PLUS else 96)
    offset, size = struct.unpack_from("<II", data, directories + 8 * SECURITY_DIRECTORY)
    if offset == 0 or size == 0:
        return b""
    length = struct.unpack_from("<I", data, offset)[0]
    return data[offset + 8 : offset + length]


def main() -> int:
    with open(sys.argv[1], "rb") as image:
        data = image.read()
    content = signature(data) if sys.argv[2] == "--signature" else section(data, sys.argv[2].encode())
    if content is None:
        return 1
    sys.stdout.buffer.write(content if sys.argv[2] == "--signature" else content.rstrip(b"\0"))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (IndexError, OSError, struct.error):
        sys.exit(1)
