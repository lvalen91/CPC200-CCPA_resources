#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Derived from f-io/LIVI native/livi-link/bin/mkbootimg-v821b/src/main.rs
# (https://github.com/f-io/LIVI, GPL-3.0-or-later), read at 9.4.0.
# Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI)
# Modified 2026-10-17 to 2026-11-30: Python port of the Rust packer; adds --check and --comp lz4.
"""Boot image for the V821B stock U-Boot: ANDROID! header v2 (page 2048) + gzip'ed Image + DTB, with the
vendor DTB descriptor at header offsets 1644/1648/1652 (tag 0x67c, DTB size, DTB load 0x80900000).

Port of reference/fio-livi-link/mkbootimg-v821b/src/main.rs (Rust); same layout and constants, verified
against the flashed release boot.img with --check. The gzip stream differs byte-wise from flate2's (same
format, deterministic: mtime 0, no name).

  mkbootimg.py [--comp gzip|lz4] <Image> <DTB> <out.img>   pack (fails if the payload exceeds the 0x310000 slot of mtd2 "kernel")
  mkbootimg.py --check <boot.img>                            print the header fields and payload layout

--comp lz4 wraps the Image in an LZ4 frame (the `lz4` tool, -12, independent blocks: what U-Boot's ulz4fn()
accepts) instead of gzip; U-Boot picks the decompressor from the magic. The stock U-Boot lists lz4 among
its decompressors (strings) but it is UNPROVEN on this unit: optional image only (docs/kernel.md 9).
"""
import gzip, struct, subprocess, sys, zlib

LZ4_MAGIC = b"\x04\x22\x4d\x18"

PART_SIZE = 0x310000
PAGE = 0x800
KERNEL_ADDR, RAMDISK_ADDR, SECOND_ADDR, TAGS_ADDR = 0x80000000, 0x81000000, 0x80f00000, 0x80000100
AW_DTB_TAG, AW_DTB_LOAD = 0x067c, 0x80900000
BOARD = b"sun300i_riscv32\0"


def check(path):
    b = open(path, "rb").read()
    assert b[:8] == b"ANDROID!", "no ANDROID! magic"
    ks, ka, rs, ra, ss, sa, ta, ps, hv, osv = struct.unpack("<10I", b[8:48])
    tag, dsz, dld = struct.unpack("<3I", b[1644:1656])
    dtb_off = (ps + ks + ps - 1) // ps * ps
    used = dtb_off + dsz
    kern = b[ps:ps + ks]
    if kern[:4] == LZ4_MAGIC:
        comp, raw = "lz4", subprocess.run(["lz4", "-dc"], input=kern, capture_output=True, check=True).stdout
    else:
        comp, raw = "gz", gzip.decompress(kern)
    name, cmdline = b[48:64], b[64:576].rstrip(b"\0")
    print(f"kernel {comp} {ks} B at 0x{ps:x} addr 0x{ka:x}  ramdisk {rs} B addr 0x{ra:x}  second {ss} B addr 0x{sa:x}  tags 0x{ta:x}")
    print(f"page {ps} hdr v{hv} osver 0x{osv:x} name {name!r} cmdline {cmdline!r}")
    print(f"aw dtb: tag 0x{tag:x} size {dsz} B load 0x{dld:x} at 0x{dtb_off:x} magic {b[dtb_off:dtb_off+4].hex()}")
    print(f"Image raw {len(raw)} B magic {raw[48:56]!r}; used {used} B of {len(b)} B (free {PART_SIZE - used} B in the 0x{PART_SIZE:x} slot)")
    return 0


def pack(image, dtb_path, out, comp="gzip"):
    img = open(image, "rb").read()
    if len(img) < 56 or img[48:56] != b"RISCV\0\0\0":
        sys.exit("mkbootimg: Image is not a RISC-V kernel (magic at 48)")
    dtb = open(dtb_path, "rb").read()
    if dtb[:4] != bytes.fromhex("d00dfeed"):
        sys.exit("mkbootimg: DTB has no FDT magic")
    if comp == "lz4":
        # LZ4 frame, independent blocks (the lz4 tool default; U-Boot's ulz4fn rejects dependent ones),
        # level 12; the trailing content checksum is left in (U-Boot stops at the end mark, 4 B)
        kernel = subprocess.run(["lz4", "-12", "-q", "-c", image], capture_output=True, check=True).stdout
        if kernel[:4] != LZ4_MAGIC:
            sys.exit("mkbootimg: lz4 did not produce a frame")
    else:
        c = zlib.compressobj(9, zlib.DEFLATED, 31)  # gzip wrapper, level 9
        kernel = bytearray(b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\x03")  # fixed header: mtime 0, XFL max, OS unix
        body = c.compress(img) + c.flush()
        kernel += body[10:]  # replace zlib's gzip header by the fixed one above
    hdr = bytearray(PAGE)
    hdr[0:8] = b"ANDROID!"
    struct.pack_into("<10I", hdr, 8, len(kernel), KERNEL_ADDR, 0, RAMDISK_ADDR, 0, SECOND_ADDR, TAGS_ADDR, PAGE, 2, 0)
    hdr[48:64] = BOARD
    struct.pack_into("<3I", hdr, 1644, AW_DTB_TAG, len(dtb), AW_DTB_LOAD)
    buf = bytearray(hdr) + kernel
    buf += b"\0" * (-len(buf) % PAGE)
    buf += dtb
    print(f"kernel {comp}: {len(kernel)} B  DTB: {len(dtb)} B  total: {len(buf)} B (0x{len(buf):x})")
    if len(buf) > PART_SIZE:
        sys.exit(f"mkbootimg: bootimg is {len(buf) - PART_SIZE} B larger than the mtd2 'kernel' slot (0x{PART_SIZE:x})")
    buf += b"\0" * (PART_SIZE - len(buf))
    open(out, "wb").write(buf)
    print(f"wrote {out}: {len(buf)} B")
    return 0


if __name__ == "__main__":
    a = sys.argv[1:]
    if len(a) == 2 and a[0] == "--check":
        sys.exit(check(a[1]))
    comp = "gzip"
    if len(a) == 5 and a[0] == "--comp" and a[1] in ("gzip", "lz4"):
        comp, a = a[1], a[2:]
    if len(a) != 3:
        sys.exit(__doc__)
    sys.exit(pack(*a, comp=comp))
