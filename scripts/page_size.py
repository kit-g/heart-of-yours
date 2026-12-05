#!/usr/bin/env python3
"""Fail when a bundle or APK carries a 64-bit library not laid out for 16 KB pages.

    scripts/page_size.py <file.aab|file.apk> [...]

Play refuses such an app ("App must support 16 KB memory page sizes"), and says
so only in the Console, after the release is out. This says it before upload:
every loadable segment of every arm64-v8a and x86_64 library must be aligned to
16384 bytes or more. 32-bit libraries are not held to it.
"""
import struct
import sys
import zipfile

PAGE = 16384
LOAD = 1


def alignments(elf):
    """The alignment of each loadable segment of a 64-bit ELF file."""
    offset = struct.unpack_from("<Q", elf, 0x20)[0]
    size, count = struct.unpack_from("<HH", elf, 0x36)
    headers = (offset + index * size for index in range(count))
    return [
        struct.unpack_from("<Q", elf, header + 0x30)[0]
        for header in headers
        if struct.unpack_from("<I", elf, header)[0] == LOAD
    ]


def misaligned(path):
    """(library, smallest alignment) for each library of [path] that fails."""
    found = []
    with zipfile.ZipFile(path) as archive:
        for name in sorted(archive.namelist()):
            if not name.endswith(".so"):
                continue
            elf = archive.read(name)
            # 64-bit ELF only: byte 4 is the class
            if elf[:4] != b"\x7fELF" or elf[4] != 2:
                continue
            smallest = min(alignments(elf), default=PAGE)
            if smallest < PAGE:
                found.append((name, smallest))
    return found


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    failed = False
    for path in sys.argv[1:]:
        for name, smallest in misaligned(path):
            failed = True
            print(f"{path}: {name} is laid out for {smallest}-byte pages, Play wants {PAGE}")
    if failed:
        sys.exit(1)
    print("every 64-bit library is laid out for 16 KB pages")


if __name__ == "__main__":
    main()
