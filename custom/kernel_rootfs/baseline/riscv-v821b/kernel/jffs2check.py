#!/usr/bin/env python3
"""jffs2check.py IMAGE: the erase-block layout of a mkfs.jffs2 image for mtd2 (build.sh mkjffs2, iteration 19).

Every 64 KiB block must start with a little-endian cleanmarker (magic 0x1985, type 0x2003, totlen 12): mkfs.jffs2
writes one per block unless -n, and --pad fills the tail with cleanmarker-only blocks. A block without one is
erased by jffs2 after the first rw mount. Prints "blocks data clean bare end": blocks with nodes, blocks that are a
cleanmarker + 0xFF, blocks without a cleanmarker, and the offset where the last node ends.
"""
import sys

E = 0x10000
CM = bytes.fromhex("85190320") + (12).to_bytes(4, "little")


def main(path):
    d = open(path, "rb").read()
    n, data, clean, bare, last = len(d) // E, 0, 0, 0, -1
    for i in range(n):
        b = d[i * E:(i + 1) * E]
        if b[:8] != CM:
            bare += 1
        elif b[12:].count(0xFF) == E - 12:
            clean += 1
        else:
            data += 1
            last = i
    end = len(d[:(last + 1) * E].rstrip(b"\xff")) if last >= 0 else 0
    print(n, data, clean, bare, end)
    return 0 if len(d) % E == 0 else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))
