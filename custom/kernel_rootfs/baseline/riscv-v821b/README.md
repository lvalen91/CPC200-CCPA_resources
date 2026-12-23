# C2Air (Allwinner V821B, riscv32) baseline board

Board directory of the shared baseline for the C2Air: `baseline/build.sh BOARD=riscv-v821b` builds the boot image
(kernel + DTB + the recovery initramfs) and the squashfs rootfs with the OCBM overlay region, on the CCPA's MTD names
and numbers. Board reference, flash map, iteration history and decisions: `docs/boards/05_C2AIR_BASELINE.md`.
Licences: `NOTICE.md` (C2Air section).

Status: the C2Air runs this baseline with the complete OCBM set (Linux 7.2.15, kernel build id `f8d638fe91ce`, rootfs
`c2air-baseline nousb`; wireless CarPlay and wireless Android Auto tested). Shared parts live in `../common/`
(recovery `initramfs/`: init, flash-rootfs, flash-lib.sh, reboot, usb-update; rootfs helpers: radio-lib.sh,
udhcpc.sh, wifi-connect, wifi-scan, bt-scan).

| Path | Contents |
|---|---|
| `board.env` | board values read by `build.sh` and the shared scripts: toolchain prefixes, flash offsets and sizes, overlay region, SID address for the unit serial, USB identity `1f3a:ace2`, MFi bus/address, `RECOVERY_DIR`, `BOARD_C_TOOLS` |
| `kernel/` | the board kernel builder `build.sh` (profiles `c2air`, `qemu`; called by `../build.sh`), config fragments, LIVI patches (`patches-fio*/`, `overlay-fio/`), own patches (`patches-ours*/`), `mkbootimg.py`, `pincheck.py`, `qemu-smoke/`, kernel.org signature record in `tarball/` |
| `dts/` | `c2air-v821b.dts` (6-MTD CCPA map) and its variants, LIVI's `sun300i-v821b-livi-link.dts` |
| `recovery/` | `flash-kernel` (writes the ANDROID! boot image to mtd2) |
| `rootfs/` | `usr/sbin/radio` (+ radio-up, radio-down links), `radio-id`, `etc/baseline/radio.conf` |
| `src/` | `bt-attach.c` (freestanding, built by `BOARD_C_TOOLS`) |
| `initramfs/`, `userspace/` | research material (research-era rescue initramfs, rv32 build scripts, `PROVENANCE.md`); not used by the build |

Kernel builds need a Linux host with riscv64-linux-gnu-gcc (`KERNEL_CROSS_COMPILE`); userspace uses a riscv32 musl
GCC (`CROSS_COMPILE`, the vendor GCC 10.4.0).
