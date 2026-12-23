# rootfs-overlay: test-rootfs tools that are not in the initramfs

`build.sh c2air pack` copies these into the test rootfs (rootfs-test.img, mtd2 at 0x370000) under `/usr/sbin` and
`/usr/bin`, which `/init` links into `/usr/local/bin` (first on PATH) once the rootfs (jffs2 since iteration 19,
squashfs before) is mounted. They are
hashed into the build id like every other input of ours (build.sh `BUILD_ID`), so the /c2air-test/version of a
rootfs-test.img names the tool set it carries.

| file | what |
|---|---|
| `usr/sbin/meminfo-diff` | RAM attribution: meminfo keys, dentry/inode counts, the tmpfs root by directory and largest files, the page-cache residency of the test rootfs files (via fincore); `-d` = before/after drop_caches with deltas; `save NAME` / `NAME` = deltas against a saved breakdown (docs/kernel.md 9 item 32) |
| `usr/sbin/boot-bench` | /init's tool-link step repeated on the device: cold, warm, with a competing busy loop (cold with readahead off: iter15-18 only, no block layer since iter19); fork+exec cost; the NOR read rate through the root (jffs2 + zlib since iter19, NOR+xz before; 9 item 31) |
| `usr/bin/fincore.c` | mincore over a file: `resident total path` in 4 KiB pages; freestanding C, built by build.sh's pack step with the initramfs tool recipe |

History: iteration 15 shipped these as a rootfs-only overlay (a separate `pack.sh` on top of the iter14
rootfs-test.img, because build.sh is hashed into the build id and a rootfs-only iteration could not change it),
together with a patched radio-status copy that shadowed `/sbin/radio-status`. Iteration 16 folded them into
build.sh and the radio-status fix into the initramfs itself; the iter15 packer is archived in
images/iter15/rootfs-overlay/pack.sh.
