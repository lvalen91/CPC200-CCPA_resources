#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Derived from f-io/LIVI scripts/livi-link/riscv/v821b/build.sh, common/kernel.sh and
# common/aic8800.sh (https://github.com/f-io/LIVI, GPL-3.0-or-later), read at 9.4.0.
# Based on LIVI by Lasse Heitgres (https://github.com/f-io/LIVI)
# Modified 2026-10-17 to 2026-11-30: one bash script for the c2air and qemu profiles; our patch series, DTS
# and AIC8800 SDK 0509 tree on top of the f-io recipe; since 2026-11-30 the ocbm baseline layout (kernel.org
# tarball fetched into $TOP, recovery initramfs list from the shared baseline build, squashfs rootfs on
# mtdblock3, the 6-MTD CCPA map); the changes are stated below.
# C2Air (Allwinner V821B) kernel build, baseline/riscv-v821b/kernel/ of the ocbm repo, on a Linux build host
# (used: Lima VM y175-kbuild, Ubuntu 22.04 aarch64, gcc-riscv64-linux-gnu 11.4, qemu-system-misc 6.2).
#
#   [INITRAMFS_LIST=<gen_init_cpio list>] build.sh <profile> [step ...]
#
# profiles
#   c2air  our kernel: config/base-fio.cfg + config/c2air.cfg, patches-ours/, ../dts/c2air-v821b.dts, the
#          recovery initramfs named by INITRAMFS_LIST (required: the shared baseline/build.sh writes it).
#   qemu   the c2air kernel with config/qemu-smoke.cfg (cmdline + virtio for qemu-system-riscv32 virt) and the
#          freestanding qemu-smoke/init.c as its whole initramfs (INITRAMFS_LIST is ignored).
#   (The former `fio` profile, f-io's LIVI Link recipe as published, is gone: it needs f-io's release BusyBox and
#   initramfs scripts, which are not in this repository.)
# steps (default: source config build pack check)
#   source    fetch + verify linux-$KVER.tar.xz and wireless-regdb (both pinned in ../../common/versions.env;
#             the kernel sha256 also matched against tarball/sha256sums.asc) into $TOP/src, unpack, apply patches-fio (minus SKIP_FIO), overlay-fio,
#             patches-ours, the DTS of ../dts, the AIC driver (patches-fio-aic8800* minus SKIP_FIO_AIC*, then ours)
#   config    allnoconfig + fragments + olddefconfig + the initramfs list, assert the board symbols
#   build     Image, DTB, modules
#   pack      $OUT/boot.img for the kernel MTD (mkbootimg.py, <= 0x310000), $OUT/modules/lib/modules/$KVER
#             (modules_install, stripped), $OUT/firmware/aic8800d80/*, the DTB. The squashfs rootfs is made by
#             the shared baseline build, not here.
#   check     DTB readback + the 6-MTD map in every DTB, W=1 on the files we touch, pin table, module imports, sizes
#   smoke     (qemu profile) boot under qemu-system-riscv32 virt and run qemu-smoke/run.py; SMOKE_ROOTFS=<squashfs
#             rootfs.img> makes it mount that image (else a small xz squashfs), padded with 0xFF to the rootfs size
# knobs (environment): DMA=1, LEGACY=1, AIC_DEBUGFS=1, TRACE=0, BOOTTRACE=1, USBPATH=0, PSTORE_CACHED=1, USBDMA=1
#   (below), EXTRA_CFG=<fragments>, KCOMP_EXTRA=lz4 (fails since iter11: the lz4 frame of the Image does not fit
#   the slot), JOBS, CROSS_COMPILE, TOP
#
# Everything lands in $TOP (default /tmp/c2air-k/build-<profile><knob suffix>; never inside the repository);
# nothing is written to the repository.
set -euo pipefail

HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)       # baseline/riscv-v821b/kernel
BOARD_DIR=$(cd "$HERE/.." && pwd)                        # baseline/riscv-v821b
DTS_SRC=$BOARD_DIR/dts
BASELINE=$(cd "$BOARD_DIR/.." && pwd)                    # baseline/ (common/versions.env)
REPO_ROOT=$(cd "$BASELINE/.." && pwd)
PROFILE=${1:-c2air}; shift || true
STEPS=("$@"); [[ ${#STEPS[@]} -gt 0 ]] || STEPS=(source config build pack check)

# The kernel pin is the one of every baseline board: KVER, KERNEL_URL, KERNEL_SHA256 in ../../common/versions.env
# (2026-12-22: 7.3.10 for every board; owner 2026-11-30: 7.2.15; iter1-20 built 7.2.10, iter21 7.2.13). Only those lines and the
# wireless-regdb pin (CONFIG_EXTRA_FIRMWARE="regulatory.db", config/c2air.cfg) are read. The pin is hashed into
# the build id. tarball/ keeps the signature record: kernel.org sha256sums.asc (checked 2026-12-22 for 7.3.10: good signature
# from the checksum autosigner B8868C80BA62A1FFFAF5FDA9632D3A06589DA6B1, key by WKD) and linux-$KVER.tar.sign (good
# signature over the uncompressed tar from Greg Kroah-Hartman 647F28654894E3BD457199BE38DBBDC86092693E); the
# pinned sha256 must be the one that file lists. The tarball is fetched from kernel.org into $TOP/src.
eval "$(grep -E '^(KVER|KERNEL_URL|KERNEL_SHA256|REGDB_VER|REGDB_URL|REGDB_SHA256)=' "$BASELINE/common/versions.env")"
KSHA=$KERNEL_SHA256
# AIC8800 driver + firmware source (iteration 13, docs/boards/05_C2AIR_BASELINE.md 2.3): the friendlyarm mirror of
# the AICSemi SDK V5.0_2026_0509_2195ae36 (be08b8a "Refresh driver to V5.0_2026_0509", 17b18a8 = that + a rockchip
# 6.12 build fix; the repo root is the driver: aic8800_bsp/ aic8800_fdrv/ aic8800_btlpm/ Kconfig Makefile, blobs
# under fw/).
AIC_ORG=https://github.com/friendlyarm/aic8800
AIC_REF=17b18a83234641f792113ebe5ccbdfef9799d702
AIC_FWSUB=fw/aic8800D80

# DMA=1: the optional sun6i-dma image (config/dma.cfg + c2air-v821b-dma.dts), off by default since iter2.
# LEGACY=1: the optional legacy USB image (c2air-v821b-legacy.dts: mainline's five single-buffered endpoints
# instead of the default one-function double-buffered table of patches-ours/0007).
# AIC_DEBUGFS=1: build the AIC driver's own debugfs (fw trace, rate/stat dumps) back in for a debug session
# (patches-ours-aic8800/0004 keys it off the kernel's CONFIG_DEBUG_FS; off since iter10).
# TRACE=0: the optional-notrace image (config/notrace.cfg: no tracefs/trace events, KALLSYMS stays; iter11).
# BOOTTRACE=1: the optional-boottrace image (config/boottrace.cfg: cmdline trace_event=initcall:*; iter11).
# USBPATH=0: the optional-usbpath-off image (patches-ours/0014, the musb per-packet register trim, left out;
# the A/B for the iter12 USB interrupt-path change; iter12).
# PSTORE_CACHED=1: the optional-pstore-cached image (c2air-v821b-pstore-cached.dts: ramoops without mem-type,
# i.e. the cached zones of iter1-11; same kernel as the default, DTB only; the A/B for patches-ours/0013; iter12).
# USBDMA=1: the optional-usbdma image (patches-ours-usbdma/0001 + usbdma.cfg: the USB controller's own DMA
# engine behind the musb glue, C2; iter22). Unrelated to DMA=1 (the SoC DMAC for spi1).
# Its own inputs (patches-ours-usbdma/) are hashed into the build id only when set.
DMA=${DMA:-0}; LEGACY=${LEGACY:-0}; AIC_DEBUGFS=${AIC_DEBUGFS:-0}; TRACE=${TRACE:-1}; BOOTTRACE=${BOOTTRACE:-0}
USBPATH=${USBPATH:-1}; PSTORE_CACHED=${PSTORE_CACHED:-0}; USBDMA=${USBDMA:-0}
SFX=; [[ $DMA == 1 ]] && SFX=-dma     # (a failing $(...) in an assignment would trip set -e)
[[ $USBDMA == 1 ]] && SFX=$SFX-usbdma
[[ $LEGACY == 1 ]] && SFX=$SFX-legacy
[[ $TRACE == 0 ]] && SFX=$SFX-notrace
[[ $BOOTTRACE == 1 ]] && SFX=$SFX-boottrace
[[ $USBPATH == 0 ]] && SFX=$SFX-usbpath-off
[[ $PSTORE_CACHED == 1 ]] && SFX=$SFX-pstore-cached
# patches-ours left out by a knob (apply_series skip list, hashed into the build id through the knob values)
SKIP_OURS=; [[ $USBPATH == 0 ]] && SKIP_OURS="0014-usb-musb-fewer-register-reads-per-pio-packet"

# Pieces of the f-io series that serve nothing on this board (docs/boards/05_C2AIR_BASELINE.md 2.3, iteration 10)
# are skipped. The copies stay whole (patches-fio/, patches-fio-aic8800/, patches-fio-aic8800-mainline/); this
# list is the record of what is left out:
#   patches-fio 0008: the `livi,v821b-led` spidev entries (our DTS uses carlinkit,c2air-led, patches-ours/0003)
#   patches-fio 0011: hvc_riscv_sbi.noinput (HVC_RISCV_SBI is off; the SBI console is f-io's, ours is 8250)
#   f-io aic8800 0001/0002/0004: btsdio.c only (CONFIG_SDIO_BT=n here: BT is on UART1)
#   f-io aic8800 0003 (6.12 compat, iter13): its only hunk in a file we compile is a <linux/vmalloc.h> include
#     that the 0509 tree does not need (aic8800d80n_compat.c builds without it); the rest is the
#     sunxi rescan under CONFIG_PLATFORM_ALLWINNER (n) and the btsdio hci_dev_get rename (CONFIG_SDIO_BT=n)
#   f-io aic8800-mainline 0002 (6.18 api, iter13): the 0509 tree already carries the get_tx_power radio_idx/
#     link_id guards; its timer/wakelock/MODULE_IMPORT_NS/rx-frame hunks are in patches-ours-aic8800/0002,
#     rebased on the 0509 sources (the 0123 contexts do not apply there)
#   f-io aic8800-mainline 0001 (monitor-channel netdev arg) and 0003 (kernel-7 api: wdev key/station callbacks,
#     remain_on_channel rx_addr, tdls action layout, in_hardirq, strncpy) apply unchanged and are needed
SKIP_FIO="0008-spidev-v821b-led 0011-hvc-riscv-sbi-allow-the-console-without-input"
SKIP_FIO_AIC="0001-btsdio-fit-acl-mtu 0002-btsdio-no-log-line-per-packet 0003-mainline-6.12-compat 0004-unaligned-header-portable"
SKIP_FIO_AIC_MAINLINE="0002-mainline-6.18-api"
TOP=${TOP:-/tmp/c2air-k/build-$PROFILE$SFX}
SRC=$TOP/src
KDIR=$TOP/linux-$KVER
OUT=$TOP/out
FWDIR=$TOP/firmware              # EXTRA_FIRMWARE_DIR: regulatory.db from the pinned wireless-regdb
JOBS=${JOBS:-$(nproc)}
CROSS_COMPILE=${CROSS_COMPILE:-riscv64-linux-gnu-}
export ARCH=riscv CROSS_COMPILE KBUILD_BUILD_USER=c2air KBUILD_BUILD_HOST=build KBUILD_BUILD_TIMESTAMP='2026-01-01 00:00:00' LOCALVERSION=

# The 6-MTD map of ../dts/c2air-v821b.dts in the CCPA order and numbering (mtd0 uboot ro, mtd1 env ro, mtd2 kernel,
# mtd3 rootfs, mtd4 customer, mtd5 bootstate). The boot image goes to mtd2 "kernel", the squashfs to mtd3 "rootfs".
PART_SIZE=$((0x310000))          # mtd2 "kernel" (0x060000 + 0x310000): ANDROID! boot image, mkbootimg.py pads to it
ROOT_SIZE=$((0xb30000))          # mtd3 "rootfs" (0x370000 + 0xb30000): read-only squashfs + OCBM overlay region
# Size log (B; boot.img = the padded slot, "payload" = header + gz Image + DTB = what the slot must hold):
#   iter21 (jffs2 rw root, no block layer, the research rescue initramfs of 439,401 B cpio):
#     Image 4,762,268; payload 2,775,214 of 3,211,264 (spare 436,050)
#   2026-11-30, linux-7.2.15 (this layout: BLOCK + MTD_BLOCK_RO + SQUASHFS(+XZ) on, JFFS2 off), two initramfs lists:
#     no initramfs (512 B cpio: /dev/console + a 2-line /init): Image 4,413,196; payload 2,570,558 = the kernel + DTB
#       cost; 640,706 B of the slot are left for the gzip'ed recovery initramfs. Image without cpio vs iter21:
#       4,412,684 vs 4,322,867 = +89,817 (7.2.13 -> 7.2.15 and the jffs2 -> block/mtdblock_ro/squashfs/xz swap together)
#     TEMPORARY test list (360,960 B cpio: a 358,432 B static rv32 BusyBox + /init): Image 4,773,644; payload
#       2,795,838 of 3,211,264 (spare 415,426); boot.img 3,211,264 (mkbootimg.py pads to the slot)

# Build id: one sha256 over every input of ours (DTS, config fragments, patch series, overlay, the kernel and regdb
# pins, the AIC pin, the initramfs list with the content of every file it names, this script, the packer, the
# pin checker), 12 hex digits. It goes into uname -v as "#c2air-<id> ..." (KBUILD_BUILD_VERSION replaces the
# auto-incrementing .version counter) and into $OUT/c2air-version, so the two cannot drift apart within one
# build. EXTRA_CFG fragments are hashed by content too: a build with one must not report the default image's id.
# The initramfs list is hashed as entries (type, target path, mode, owner, sha256 of the source file), not as
# text, so the same recovery initramfs gives the same id whatever $TOP its files sit in. An entry for
# /etc/c2air-version is hashed without its content (config writes that file, it carries the id).
list_digest() {
  local kind a b c d e f
  while read -r kind a b c d e f; do
    case $kind in
      ''|'#'*) ;;
      file)
        if [[ $a == /etc/c2air-version ]]; then echo "file $a $c $d $e (version stamp)"
        else [[ -f $b ]] || die "initramfs list: $b ($a) does not exist"; echo "file $a $c $d $e $(sha256sum < "$b" | cut -d' ' -f1)"; fi ;;
      *) echo "$kind $a $b $c $d $e $f" ;;
    esac
  done < "$1"
}
initramfs_input() {
  if [[ $PROFILE == qemu ]]; then echo "initramfs: qemu-smoke/init.c"; cat "$HERE/qemu-smoke/init.c"
  else echo "initramfs:"; list_digest "$INITRAMFS_LIST"; fi
}
compute_build_id() {
  ( cd "$HERE" && { echo "profile=$PROFILE dma=$DMA legacy=$LEGACY aicdebugfs=$AIC_DEBUGFS trace=$TRACE boottrace=$BOOTTRACE usbpath=$USBPATH pstorecached=$PSTORE_CACHED";
    echo "linux-$KVER $KSHA wireless-regdb-$REGDB_VER $REGDB_SHA256 aic8800 $AIC_REF";
    cat "$DTS_SRC"/c2air-v821b.dts "$DTS_SRC"/c2air-v821b-dma.dts "$DTS_SRC"/c2air-v821b-legacy.dts "$DTS_SRC"/c2air-v821b-pstore-cached.dts \
      config/*.cfg patches-fio/*.patch patches-fio-aic8800/*.patch patches-fio-aic8800-mainline/*.patch \
      patches-ours/*.patch patches-ours-aic8800/*.patch build.sh mkbootimg.py pincheck.py;
    ( cd overlay-fio && find . -type f | LC_ALL=C sort | while read -r f; do echo "$f"; cat "$f"; done );
    initramfs_input;
    if [[ -n ${EXTRA_CFG:-} ]]; then echo "extra:"; cat $EXTRA_CFG; fi;
    if [[ $USBDMA == 1 ]]; then echo "usbdma=1"; cat patches-ours-usbdma/*; fi; } | sha256sum | cut -c1-12 )
}

log(){ printf '\033[1;36m[c2air-%s]\033[0m %s\n' "$PROFILE" "$*"; }
die(){ log "ERROR: $*"; exit 1; }

case $PROFILE in c2air|qemu) ;; fio) die "the fio profile is gone (it needs f-io's release BusyBox and initramfs scripts, not in this repository)" ;; *) die "profile must be c2air or qemu" ;; esac
[[ -n ${KVER:-} && -n ${KERNEL_URL:-} && -n $KSHA ]] || die "no KVER/KERNEL_URL/KERNEL_SHA256 pin in $BASELINE/common/versions.env"
[[ -n ${REGDB_SHA256:-} ]] || die "no REGDB_* pin in $BASELINE/common/versions.env"
[[ $(grep " linux-$KVER.tar.xz\$" "$HERE/tarball/sha256sums.asc" | awk '{print $1}') == "$KSHA" ]] \
  || die "KERNEL_SHA256 of linux-$KVER (common/versions.env) is not the one kernel.org's tarball/sha256sums.asc lists: update the signature record"
[[ -f $HERE/tarball/linux-$KVER.tar.sign ]] || die "no tarball/linux-$KVER.tar.sign (signature record of the pinned kernel)"
# build output never inside the repository (it may be cloud-synced; CLAUDE.md), the rule of baseline/build.sh
case $TOP in /*) ;; *) die "TOP=$TOP must be an absolute path" ;; esac
TOP=$(realpath -m "$TOP")       # resolved before anything is created (symlinks too, where they exist)
case $TOP/ in "$(realpath "$REPO_ROOT")"/*) die "TOP=$TOP is inside the repository $REPO_ROOT (build output must live outside)" ;; esac
SRC=$TOP/src; KDIR=$TOP/linux-$KVER; OUT=$TOP/out; FWDIR=$TOP/firmware
mkdir -p "$OUT" "$SRC"

# The build id needs the initramfs list (c2air). config and build take it from INITRAMFS_LIST; a later pack/check
# run without it reads the id config wrote into $OUT/c2air-version.
if [[ $PROFILE == c2air && -z ${INITRAMFS_LIST:-} ]]; then
  for st in "${STEPS[@]}"; do
    [[ $st == config || $st == build ]] && die "INITRAMFS_LIST=<gen_init_cpio list> is required for the c2air $st step (the recovery initramfs; the shared baseline/build.sh writes it)"
  done
  [[ -f $OUT/c2air-version ]] || die "no $OUT/c2air-version: run the config step (with INITRAMFS_LIST) first"
  BUILD_ID=$(awk '{print $3}' "$OUT/c2air-version")
else
  if [[ $PROFILE == c2air ]]; then
    INITRAMFS_LIST=$(cd "$(dirname "$INITRAMFS_LIST")" && pwd)/$(basename "$INITRAMFS_LIST")
    [[ -f $INITRAMFS_LIST ]] || die "INITRAMFS_LIST=$INITRAMFS_LIST does not exist"
  fi
  BUILD_ID=$(compute_build_id)
fi
export KBUILD_BUILD_VERSION="c2air-$BUILD_ID"

# patch -p1 every *.patch of a dir into a tree once (stamp = sha256 of the series + the skip list).
# $3: space-separated basenames (without .patch) to leave out, see SKIP_FIO / SKIP_FIO_AIC.
apply_series() {
  local dir=$1 tree=$2 skip=${3:-} p b sum stamp
  [[ -d $dir ]] || return 0
  sum=$({ cat "$dir"/*.patch 2>/dev/null; echo "skip:$skip"; } | sha256sum | cut -d' ' -f1)
  stamp=$tree/.c2air-applied-$(basename "$dir")
  [[ -f $stamp && $(cat "$stamp") == "$sum" ]] && return 0
  for p in "$dir"/*.patch; do
    [[ -e $p ]] || continue
    b=$(basename "$p" .patch)
    if [[ " $skip " == *" $b "* ]]; then log "  skip  $b (left out: not for this board, or a knob of this build)"; continue; fi
    log "  patch $b"
    ( cd "$tree" && patch -p1 -N -r- -s < "$p" ) || die "patch $b failed in $tree (rm -rf $TOP/linux-$KVER for a clean tree)"
  done
  echo "$sum" > "$stamp"
}

# fetch NAME URL SHA256 FILE: into $SRC once, sha256-checked (a cached copy is re-checked, a bad one fetched again)
fetch() {
  local name=$1 url=$2 sum=$3 f=$SRC/$4
  if [[ -f $f ]] && echo "$sum  $f" | sha256sum -c --status; then return 0; fi
  log "fetch $name ($url)"
  curl -fsSL "$url" -o "$f.part" || { rm -f "$f.part"; die "download of $name failed"; }
  echo "$sum  $f.part" | sha256sum -c --status || { rm -f "$f.part"; die "$name does not match its sha256 $sum"; }
  mv "$f.part" "$f"
}

step_source() {
  fetch "linux-$KVER" "$KERNEL_URL" "$KSHA" "linux-$KVER.tar.xz"
  if [[ ! -d $KDIR ]]; then
    log "unpack linux-$KVER (sha256 $KSHA, kernel.org sha256sums.asc)"
    tar -xJf "$SRC/linux-$KVER.tar.xz" -C "$TOP"
  fi
  fetch "wireless-regdb-$REGDB_VER" "$REGDB_URL" "$REGDB_SHA256" "wireless-regdb-$REGDB_VER.tar.xz"
  rm -rf "$FWDIR"; mkdir -p "$FWDIR"
  tar -xJf "$SRC/wireless-regdb-$REGDB_VER.tar.xz" -C "$FWDIR" --strip-components=1 "wireless-regdb-$REGDB_VER/regulatory.db"
  log "regulatory.db: wireless-regdb $REGDB_VER, $(stat -c%s "$FWDIR/regulatory.db") B, sha256 $(sha256sum "$FWDIR/regulatory.db" | cut -c1-16)"
  log "f-io patch series (11, 2 skipped) + overlay (CCU, pinctrl, spif, dtsi)"
  apply_series "$HERE/patches-fio" "$KDIR" "$SKIP_FIO"
  # The overlay is copied once per tree (stamp = sha256 of its files). Re-copying it on a later `source`
  # step would put the pristine dtsi/CCU files back over the patches-ours hunks while their stamp still
  # says "applied" (seen when a source step died after the overlay in the AIC fetch); if the overlay
  # itself changes, our series is re-applied on top of the fresh copy.
  local osum ostamp=$KDIR/.c2air-overlay-fio
  osum=$(cd "$HERE/overlay-fio" && find . -type f | LC_ALL=C sort | xargs cat | sha256sum | cut -d' ' -f1)
  if [[ ! -f $ostamp || $(cat "$ostamp") != "$osum" ]]; then
    cp -r "$HERE/overlay-fio/." "$KDIR/"
    echo "$osum" > "$ostamp"
    rm -f "$KDIR/.c2air-applied-patches-ours"
  fi
  log "our patch series${SKIP_OURS:+ (USBPATH=0: $SKIP_OURS left out)}"
  apply_series "$HERE/patches-ours" "$KDIR" "$SKIP_OURS"
  if [[ $USBDMA == 1 ]]; then
    log "USB controller DMA series (USBDMA=1, optional image)"
    apply_series "$HERE/patches-ours-usbdma" "$KDIR" ""
  fi
  # the board DTS and its variants from ../dts (LIVI's sun300i-v821b-livi-link.dts there is a reference copy, not built)
  local dts_dir=$KDIR/arch/riscv/boot/dts/allwinner
  cp -f "$DTS_SRC/c2air-v821b.dts" "$DTS_SRC/c2air-v821b-dma.dts" "$DTS_SRC/c2air-v821b-legacy.dts" "$DTS_SRC/c2air-v821b-pstore-cached.dts" "$dts_dir/"
  grep -q 'c2air-v821b-pstore-cached.dtb' "$dts_dir/Makefile" || echo 'dtb-$(CONFIG_ARCH_SUNXI) += c2air-v821b.dtb c2air-v821b-dma.dtb c2air-v821b-legacy.dtb c2air-v821b-pstore-cached.dtb' >> "$dts_dir/Makefile"
  aic_install
}

# The AIC8800 driver, in-tree as f-io does it (common/aic8800.sh), with one difference: Bluetooth stays on UART1
# (CONFIG_SDIO_BT=n, the driver default and the stock wiring) instead of f-io's SDIO BT. Iteration 13: the
# friendlyarm 0509 SDK tree (AIC_ORG/AIC_REF above). Exactly two modules come out of it: aic8800_bsp.ko (SDIO bus,
# firmware and BT patch-table download) and aic8800_fdrv.ko (cfg80211 fullmac); no btlpm, no USB/PCIe, no SDIO-BT.
# (Iteration 14 adds a third module elsewhere in the tree: drivers/mmc/host/sunxi-mmc.ko, config/c2air.cfg.)
AIC_CACHE=$TOP/aic8800-src
aic_install() {
  local cache=$AIC_CACHE drv=$KDIR/drivers/net/wireless/aic8800 mk d
  if [[ ! -e $cache/aic8800_fdrv/aic_btsdio.c || ! -d $cache/$AIC_FWSUB ]]; then
    log "fetch aic8800 driver + firmware ($AIC_ORG @$AIC_REF)"
    rm -rf "$cache"
    # the driver is the repo root (Kconfig/Makefile there; a cone sparse checkout drops them): plain clone
    git clone -q --filter=blob:none "$AIC_ORG" "$cache"
    git -C "$cache" checkout -q "$AIC_REF"
  fi
  [[ $(git -C "$cache" rev-parse HEAD) == "$AIC_REF" ]] || die "aic8800 checkout is not $AIC_REF"
  log "overlay the AIC8800 driver into drivers/net/wireless/aic8800 ($(git -C "$cache" log -1 --format='%h %ad %s' --date=short))"
  rm -rf "$drv"
  mkdir -p "$drv"
  for d in aic8800_bsp aic8800_fdrv aic8800_btlpm Kconfig Makefile; do cp -a "$cache/$d" "$drv/"; done
  find "$drv" \( -name '*.o' -o -name '*.ko' -o -name '.*.cmd' -o -name Module.symvers -o -name modules.order -o -name .gitignore \) -delete
  apply_series "$HERE/patches-fio-aic8800" "$drv" "$SKIP_FIO_AIC"
  apply_series "$HERE/patches-fio-aic8800-mainline" "$drv" "$SKIP_FIO_AIC_MAINLINE"
  apply_series "$HERE/patches-ours-aic8800" "$drv"
  # patches-ours-aic8800/0004 gives the driver's debugfs its own Makefile knob (default n); AIC_DEBUGFS=1 turns it on
  if [[ $AIC_DEBUGFS == 1 ]]; then
    sed -i 's|^CONFIG_AIC_DEBUGFS ?= n|CONFIG_AIC_DEBUGFS ?= y|' "$drv/aic8800_fdrv/Makefile"
    grep -q '^CONFIG_AIC_DEBUGFS ?= y' "$drv/aic8800_fdrv/Makefile" || die "CONFIG_AIC_DEBUGFS knob not found (patches-ours-aic8800/0004)"
  fi
  grep -q 'aic8800/Kconfig' "$KDIR/drivers/net/wireless/Kconfig" || \
    sed -i '/^source "drivers\/net\/wireless\/virtual\/Kconfig"/i source "drivers/net/wireless/aic8800/Kconfig"' "$KDIR/drivers/net/wireless/Kconfig"
  grep -q 'AIC_WLAN_SUPPORT' "$KDIR/drivers/net/wireless/Makefile" || \
    echo 'obj-$(CONFIG_AIC_WLAN_SUPPORT) += aic8800/' >> "$KDIR/drivers/net/wireless/Makefile"
  sed -i '/^CONFIG_AIC8800_BTLPM_SUPPORT := m$/d;/^CONFIG_AIC8800_WLAN_SUPPORT := m$/d;/^CONFIG_AIC_WLAN_SUPPORT := m$/d' "$drv/Makefile"
  for mk in "$drv/aic8800_bsp/Makefile" "$drv/aic8800_fdrv/Makefile"; do
    sed -i "s|^\([[:space:]]*export[[:space:]]*\)\?CONFIG_SDIO_BT[[:space:]]*=.*|CONFIG_SDIO_BT = n|" "$mk"
    grep -q "^CONFIG_SDIO_BT = n" "$mk" || die "CONFIG_SDIO_BT not found in $mk"
  done
  sed -i 's|#define AICBT_DBG_FLAG\([[:space:]]\{1,\}\)1|#define AICBT_DBG_FLAG\10|' "$drv/aic8800_fdrv/aic_btsdio.h"
}

# The gen_init_cpio list INITRAMFS_SOURCE points at, copied to $OUT/initramfs.list (the record of this build).
# c2air: INITRAMFS_LIST, the recovery initramfs of the shared baseline build (recovery BusyBox, dropbear, flash
# tools); it must have /init and the device nodes the kernel opens before /init (/dev/console). qemu: the
# freestanding smoke init (the recovery BusyBox may carry Andes-only instructions; this one runs on QEMU).
initramfs_list() {
  local list=$OUT/initramfs.list kind dst src
  if [[ $PROFILE == qemu ]]; then
    ${CROSS_COMPILE}gcc -march=rv32imafdc -mabi=ilp32d -nostdlib -static -ffreestanding -fno-builtin -O2 \
      -Wall -Wextra -DC2AIR_KVER="\"$KVER\"" -o "$OUT/smoke-init" "$HERE/qemu-smoke/init.c" || die "smoke-init build failed"
    cat > "$list" <<EOF
dir /dev 0755 0 0
dir /proc 0755 0 0
dir /sys 0755 0 0
dir /tmp 1777 0 0
nod /dev/console 0600 0 0 c 5 1
nod /dev/null 0666 0 0 c 1 3
file /init $OUT/smoke-init 0755 0 0
EOF
  else
    cp "$INITRAMFS_LIST" "$list"
    grep -q -E '^file[[:space:]]+/init[[:space:]]' "$list" || die "INITRAMFS_LIST has no /init"
    grep -q -E '^nod[[:space:]]+/dev/console[[:space:]]' "$list" || die "INITRAMFS_LIST has no /dev/console node (the kernel opens it before /init)"
  fi
  # every file exists; a script with a syntax error stops init before any way in is up
  while read -r kind dst src _; do
    [[ $kind == file ]] || continue
    [[ -f $src ]] || die "initramfs list: $src ($dst) does not exist"
    [[ $(head -c 2 "$src") == '#!' ]] && head -n 1 "$src" | grep -q sh || continue
    sh -n "$src" || die "syntax error in $src ($dst)"
  done < "$list"
  echo "$list"
}

step_config() {
  local frags=("$HERE/config/base-fio.cfg" "$HERE/config/c2air.cfg") list s
  [[ $PROFILE == qemu ]] && frags+=("$HERE/config/qemu-smoke.cfg")
  [[ $DMA == 1 ]] && frags+=("$HERE/config/dma.cfg")
  [[ $USBDMA == 1 ]] && frags+=("$HERE/patches-ours-usbdma/usbdma.cfg")
  [[ $TRACE == 0 ]] && frags+=("$HERE/config/notrace.cfg")
  [[ $BOOTTRACE == 1 ]] && frags+=("$HERE/config/boottrace.cfg")
  [[ -n ${EXTRA_CFG:-} ]] && frags+=($EXTRA_CFG)
  [[ -f $FWDIR/regulatory.db ]] || die "no $FWDIR/regulatory.db: run the source step"
  # written before the list check: a recovery initramfs may carry this file as /etc/c2air-version
  printf '%s %s %s\n' "$PROFILE$SFX" "$(date -u +%Y-%m-%dT%H:%MZ)" "$BUILD_ID" > "$OUT/c2air-version"
  list=$(initramfs_list)
  cd "$KDIR"
  log "allnoconfig + ${frags[*]##*/} (build id $BUILD_ID, initramfs $list)"
  make allnoconfig >/dev/null
  scripts/kconfig/merge_config.sh -m -O "$KDIR" .config "${frags[@]}" > "$OUT/merge_config.log" 2>&1 || { cat "$OUT/merge_config.log"; die "merge_config failed"; }
  ./scripts/config --set-str INITRAMFS_SOURCE "$list"
  # CONFIG_EXTRA_FIRMWARE (c2air.cfg) names regulatory.db; the directory is $TOP/firmware (source step)
  ./scripts/config --set-str EXTRA_FIRMWARE_DIR "$FWDIR"
  make olddefconfig >/dev/null
  # a symbol with an unmet dependency is dropped silently: assert what the board needs
  # (rootfs: read-only squashfs, xz, on /dev/mtdblock3 = MTD "rootfs", like the CCPA; MTD char devices for the
  # flash tools are part of the MTD core in 7.2, no symbol)
  local need="ARCH_RV32I ARCH_SUNXI_V821 ERRATA_ANDES ANDES_CACHE RISCV_DMA_NONCOHERENT RISCV_TIMER SUN300I_AWBASE
    SUN300I_V821_CCU SUN300I_V821_AON_CCU PINCTRL_SUN300I_V821B SPI_SUN300I_SPIF MTD_SPI_NOR MTD_OF_PARTS
    BLOCK MTD_BLOCK_RO SQUASHFS SQUASHFS_XZ XZ_DEC
    MMC PWRSEQ_SIMPLE PHY_SUN4I_USB USB_MUSB_SUNXI USB_CONFIGFS USB_CONFIGFS_NCM USB_CONFIGFS_F_FS CONFIGFS_FS
    SPI_SUN6I SPI_SPIDEV I2C_MV64XXX BLK_DEV_INITRD CFG80211 BT AIC_WLAN_SUPPORT PACKET
    SERIAL_8250 SERIAL_8250_CONSOLE SERIAL_8250_DW SERIAL_OF_PLATFORM BT_HCIUART BT_HCIUART_H4
    SUNXI_WATCHDOG WATCHDOG_SYSFS INPUT_EVDEV KEYBOARD_GPIO_POLLED PREEMPT_LAZY HZ_250
    SLUB_TINY PSTORE PSTORE_RAM PSTORE_CONSOLE PSTORE_PMSG
    LD_DEAD_CODE_DATA_ELIMINATION RISCV_EFFICIENT_UNALIGNED_ACCESS
    TRIM_UNUSED_KSYMS KALLSYMS RISCV_ISA_C"
  # iteration 14: the SDIO host driver is a module (config/c2air.cfg: no probe at boot, the chip unpowered until
  # radio-up loads it)
  grep -q '^CONFIG_MMC_SUNXI=m' .config || die "CONFIG_MMC_SUNXI must be =m (iteration 14, config/c2air.cfg)"
  if [[ $DMA == 1 ]]; then need+=" DMA_SUN6I DMA_ENGINE"; fi
  if [[ $USBDMA == 1 ]]; then need+=" USB_SUNXI_DMA"; fi
  # iteration 11: tracefs + trace events in every image but TRACE=0; never a function tracer (rv32 + gcc 11
  # cannot build DYNAMIC_FTRACE with the C extension, and without it the kernel is 414 KB over the slot),
  # never KALLSYMS_ALL (data symbols nobody reads)
  if [[ $TRACE != 0 ]]; then need+=" FTRACE TRACING EVENT_TRACING TRACEPOINTS"; fi
  # iteration 12: the trace event classes nobody profiles here are compiled out (patches-ours/0015, config/c2air.cfg);
  # a measurement build (EXTRA_CFG) may put some back, the shipped images never do
  if [[ $TRACE != 0 && -z ${EXTRA_CFG:-} ]]; then
    ! grep -q -E '^CONFIG_TRACE_EVENT_CLASS_[A-Z0-9_]+=y' .config || { grep -E '^CONFIG_TRACE_EVENT_CLASS_' .config; die "a trace event class is on"; }
  fi
  ! grep -q -E '^CONFIG_(FUNCTION_TRACER|DYNAMIC_FTRACE|KALLSYMS_ALL|TRACER_SNAPSHOT)=y' .config || die "a function tracer / KALLSYMS_ALL / snapshot came in"
  # iteration 9 trims (config/c2air.cfg): a select from a new driver would bring one back silently. With the block
  # layer back (squashfs root) MMC_BLOCK, BLK_DEBUG_FS and the partition parsers stay off by their own lines.
  [[ $PROFILE != c2air ]] || ! grep -q -E '^CONFIG_(EFI|MMC_BLOCK|PWRSEQ_EMMC|BLK_DEBUG_FS|MSDOS_PARTITION|EFI_PARTITION|RISCV_APLIC|RISCV_IMSIC|SUNXI_SRAM|SUN4I_TIMER|REGMAP|MFD_SYSCON|REGULATOR_SUN20I|ZLIB_DEFLATE|MTD_SPI_NOR_VENDOR_TABLES|COREDUMP|RISCV_SBI_V01|RISCV_MISALIGNED|NAMESPACES|AIO|FONT_SUPPORT)=y' .config \
    || { grep -E '^CONFIG_(EFI|MMC_BLOCK|PWRSEQ_EMMC|BLK_DEBUG_FS|MSDOS_PARTITION|EFI_PARTITION|RISCV_APLIC|RISCV_IMSIC|SUNXI_SRAM|SUN4I_TIMER|REGMAP|MFD_SYSCON|REGULATOR_SUN20I|ZLIB_DEFLATE|MTD_SPI_NOR_VENDOR_TABLES|COREDUMP|RISCV_SBI_V01|RISCV_MISALIGNED|NAMESPACES|AIO|FONT_SUPPORT)=y' .config; die "an iteration-9 trim came back"; }
  # 2026-11-30 (ocbm layout): the rootfs is the CCPA-style read-only squashfs on /dev/mtdblock3; the iter19-20 jffs2
  # rw root is gone, and with it every writable flash file system in the kernel (persist goes to the customer MTD
  # as an archive through the MTD char device, like the CCPA). A select would bring one back silently. The
  # read-only mtdblock (MTD_BLOCK_RO), not the caching read-write one: nothing writes flash through a block device.
  ! grep -q -E '^CONFIG_(JFFS2_FS|UBIFS_FS|MTD_UBI|MTD_BLOCK|SQUASHFS_DECOMP_MULTI|SQUASHFS_COMPILE_DECOMP_MULTI)=y' .config \
    || { grep -E '^CONFIG_(JFFS2_FS|UBIFS_FS|MTD_UBI|MTD_BLOCK|SQUASHFS_DECOMP_MULTI|SQUASHFS_COMPILE_DECOMP_MULTI)=y' .config; die "a writable flash fs / rw mtdblock / multi-threaded squashfs decompressor came in (config/c2air.cfg)"; }
  # EXTRA_CFG: extra fragments for size measurements, e.g. EXTRA_CFG=/tmp/no-ftrace.cfg
  for s in $need; do grep -q "^CONFIG_$s=y" .config || die "CONFIG_$s did not end up =y (see $OUT/merge_config.log)"; done
  grep -q '^CONFIG_AIC8800_WLAN_SUPPORT=m' .config || die "AIC8800_WLAN_SUPPORT is not =m"
  grep -q '^CONFIG_EXTRA_FIRMWARE="regulatory.db"' .config || die "EXTRA_FIRMWARE lost regulatory.db"
  # owner decision: NCM + FFS only, no ACM/serial gadget function in the product kernel
  ! grep -q -E '^CONFIG_(USB_CONFIGFS_ACM|USB_U_SERIAL|USB_F_ACM)=y' .config || die "ACM/U_SERIAL must be off"
  # owner design: Linux never arms the watchdog by itself (no boot-enabled handling)
  ! grep -q '^CONFIG_WATCHDOG_HANDLE_BOOT_ENABLED=y' .config || die "WATCHDOG_HANDLE_BOOT_ENABLED must be off"
  # the default image must not carry the DMA engine at all (iter2 irq storm policy)
  [[ $DMA == 1 ]] || ! grep -q '^CONFIG_DMA_SUN6I=y' .config || die "DMA_SUN6I is on without DMA=1"
  [[ $USBDMA == 1 ]] || ! grep -q '^CONFIG_USB_SUNXI_DMA=y' .config || die "USB_SUNXI_DMA is on without USBDMA=1"
  # "redefined by fragment" against the allnoconfig base is expected; only fragment-vs-fragment clashes matter
  grep -B1 -A2 'redefined by fragment' "$OUT/merge_config.log" | grep -A3 'Previous value' | grep -v 'is not set' | grep -B2 -A1 'New value' | sed 's/^/  merge: /' || true
  cp .config "$OUT/config-$PROFILE"
}

step_build() {
  cd "$KDIR"
  log "make Image dtbs modules -j$JOBS"
  make -j"$JOBS" Image dtbs modules > "$OUT/make.log" 2>&1 || { tail -40 "$OUT/make.log"; die "make failed (full log $OUT/make.log)"; }
  grep -E 'warning:|error:' "$OUT/make.log" | sort | uniq -c | sort -rn | head -20 | sed 's/^/  /' || true
  local dtb=$(dtb_path)
  [[ -f arch/riscv/boot/Image && -f $dtb ]] || die "no Image/DTB"
  log "Image $(stat -c%s arch/riscv/boot/Image) B (initramfs cpio $(stat -c%s usr/initramfs_data.cpio 2>/dev/null || echo '?') B inside)  DTB $(stat -c%s "$dtb") B  vmlinux: $(${CROSS_COMPILE}size vmlinux | tail -1)"
}

dtb_path() {
  if [[ $DMA == 1 ]]; then echo "$KDIR/arch/riscv/boot/dts/allwinner/c2air-v821b-dma.dtb"
  elif [[ $LEGACY == 1 ]]; then echo "$KDIR/arch/riscv/boot/dts/allwinner/c2air-v821b-legacy.dtb"
  elif [[ $PSTORE_CACHED == 1 ]]; then echo "$KDIR/arch/riscv/boot/dts/allwinner/c2air-v821b-pstore-cached.dtb"
  else echo "$KDIR/arch/riscv/boot/dts/allwinner/c2air-v821b.dtb"; fi
}

MODS="aic8800_bsp aic8800_fdrv sunxi-mmc"
# the installed (stripped) .ko of module $1 under $OUT/modules
mod_path() { find "$OUT/modules/lib/modules/$KVER" -name "$1.ko" -print -quit; }

step_pack() {
  local dtb=$(dtb_path) m ko fw=$AIC_CACHE/$AIC_FWSUB f fwlist sz
  cd "$KDIR"
  rm -rf "$OUT/modules" "$OUT/firmware"; mkdir -p "$OUT/modules" "$OUT/firmware/aic8800d80"
  # iteration 14: the SDIO host driver sunxi-mmc.ko joins the two AIC modules (the only three .ko of the tree)
  [[ $(find drivers/net/wireless/aic8800 -name '*.ko' | wc -l) -eq 2 ]] || die "expected exactly aic8800_bsp.ko + aic8800_fdrv.ko: $(find drivers/net/wireless/aic8800 -name '*.ko')"
  local nko; nko=$(find . -name '*.ko' -not -path './drivers/net/wireless/aic8800/*' | wc -l)
  [[ $nko -eq 1 && -f drivers/mmc/host/sunxi-mmc.ko ]] || die "expected drivers/mmc/host/sunxi-mmc.ko as the only other module: $(find . -name '*.ko' -not -path './drivers/net/wireless/aic8800/*')"
  # modules_install: the rootfs tree lib/modules/$KVER (modules.dep etc. by the host depmod), --strip-debug
  log "modules_install (stripped) -> $OUT/modules/lib/modules/$KVER"
  make -s INSTALL_MOD_PATH="$OUT/modules" INSTALL_MOD_STRIP=1 DEPMOD="$(command -v depmod || echo true)" modules_install > "$OUT/modules_install.log" 2>&1 \
    || { cat "$OUT/modules_install.log"; die "modules_install failed"; }
  rm -f "$OUT/modules/lib/modules/$KVER/build" "$OUT/modules/lib/modules/$KVER/source"   # links into $TOP: dangling on the unit
  [[ $(find "$OUT/modules/lib/modules/$KVER" -name '*.ko' | wc -l) -eq 3 ]] || die "modules_install: expected 3 .ko: $(find "$OUT/modules" -name '*.ko')"
  [[ -f $OUT/modules/lib/modules/$KVER/modules.dep ]] || die "no modules.dep (no depmod on this host? apt install kmod)"
  for m in $MODS; do
    ko=$(mod_path "$m"); [[ -n $ko ]] || die "$m.ko not installed"
    log "  ${ko#$OUT/modules/} $(stat -c%s "$ko") B (text $(${CROSS_COMPILE}size "$ko" | tail -1 | awk '{print $1}'))"
  done
  # the blobs the stock kernel loads plus the u04 pair, the power-limit text and the SDIO-BT variant of the WLAN
  # firmware (bsp table aic_bsp_main.c) in case the bsp picks it. Iteration 13: the 0509 set adds
  # fw_patch_8800d80_u02_ext1.bin (aicbt_ext_patch_data_load: fw_patch_8800d80_u02_ext<N>.bin for every ext patch the
  # table lists). Versions/hashes: $OUT/firmware/VERSIONS.txt. On the unit: /lib/firmware/aic8800d80 (CONFIG_AIC_FW_PATH).
  fwlist="aic_powerlimit_8800d80.txt aic_userconfig_8800d80.txt fmacfw_8800d80_h_u02.bin fmacfwbt_8800d80_h_u02.bin
          fw_adid_8800d80_u02.bin fw_patch_8800d80_u02.bin fw_patch_8800d80_u02_ext0.bin fw_patch_8800d80_u02_ext1.bin
          fw_patch_8800d80_u04.bin fw_patch_table_8800d80_u02.bin fw_patch_table_8800d80_u04.bin"
  for f in $fwlist; do
    cp "$fw/$f" "$OUT/firmware/aic8800d80/" || die "firmware $f missing in $fw"
  done
  {
    echo "AIC8800D80 firmware set: $AIC_ORG @$AIC_REF ($AIC_FWSUB); no redistribution terms stated in that repository"
    echo "(only the linux-firmware aic8800 set carries LICENSE.aic). Version strings as found in the blobs:"
    for f in $fwlist; do
      printf '  %-36s %8d B  sha256 %s  %s\n' "$f" "$(stat -c%s "$fw/$f")" "$(sha256sum "$fw/$f" | cut -c1-16)" \
        "$(strings -n 8 "$fw/$f" | grep -m1 -E '^la [A-Z][a-z]{2} [0-9]{2} 20[0-9]{2}|git [0-9a-f]{7}' | sed 's/^- //')"
    done
  } > "$OUT/firmware/VERSIONS.txt"
  sed 's/^/  /' "$OUT/firmware/VERSIONS.txt"
  log "pack boot image (ANDROID! v2, gz Image, DTB descriptor) for mtd2 \"kernel\" (0x$(printf %x $PART_SIZE) B)"
  rm -f "$OUT/boot.img"
  python3 -I "$HERE/mkbootimg.py" arch/riscv/boot/Image "$dtb" "$OUT/boot.img" | sed 's/^/  /'
  [[ -f $OUT/boot.img ]] || die "no boot.img: the payload does not fit the 0x$(printf %x $PART_SIZE) B kernel MTD (mkbootimg.py above)"
  sz=$(stat -c%s "$OUT/boot.img")
  [[ $sz -le $PART_SIZE ]] || die "boot.img is $sz B, larger than the kernel MTD ($PART_SIZE B)"
  # KCOMP_EXTRA=lz4: the same kernel packed with an LZ4 frame instead of gzip (boot-lz4.img), for the U-Boot
  # decompressor test (the stock U-Boot names lz4 among its decompressors; unproven on this unit; FEL/UART
  # fallback). Never the default until it has booted.
  if [[ ${KCOMP_EXTRA:-} == lz4 ]]; then
    python3 -I "$HERE/mkbootimg.py" --comp lz4 arch/riscv/boot/Image "$dtb" "$OUT/boot-lz4.img" | sed 's/^/  lz4: /'
  fi
  cp arch/riscv/boot/Image "$OUT/Image"; cp "$dtb" "$OUT/$(basename "$dtb")"; cp System.map "$OUT/System.map"
  ( cd "$OUT" && sha256sum boot.img Image "$(basename "$dtb")" System.map $(cd "$OUT" && find modules -name '*.ko' | sort) firmware/aic8800d80/* \
      $( [[ -f boot-lz4.img ]] && echo boot-lz4.img ) > SHA256SUMS )
}

step_check() {
  local dtb=$(dtb_path)
  cd "$KDIR"
  log "DTB readback"
  dtc -q -I dtb -O dts -o "$OUT/$(basename "${dtb%.dtb}").readback.dts" "$dtb"
  # iteration 12: the ramoops zones go through the uncached alias only with mem-type = <1> in the DTB (patches-ours/0013)
  local memtype; memtype=$(grep -A12 'ramoops@80f90000' "$OUT/$(basename "${dtb%.dtb}").readback.dts" | grep -c 'mem-type = <0x01>' || true)
  if [[ $PSTORE_CACHED == 1 ]]; then [[ $memtype -eq 0 ]] || die "PSTORE_CACHED=1 but the DTB carries mem-type"
  else [[ $memtype -eq 1 ]] || die "ramoops mem-type = <1> missing from the DTB"; fi
  log "ramoops mem-type in the DTB: $memtype ($([[ $PSTORE_CACHED == 1 ]] && echo 'cached zones, the A/B image' || echo 'unbuffered through the uncached alias'))"
  # exactly six MTDs in every c2air DTB (the variants include c2air-v821b.dts), in the CCPA order and numbering:
  # mtd0 uboot ro, mtd1 env ro, mtd2 kernel, mtd3 rootfs, mtd4 customer, mtd5 bootstate. Linux numbers the
  # fixed-partitions in DT order, so the order is part of the check. 0xeb0000 (env-redund) stays unmapped.
  local f pm want='label = "uboot"; reg = <0x00 0x60000>; read-only; label = "env"; reg = <0xea0000 0x10000>; read-only; label = "kernel"; reg = <0x60000 0x310000>; label = "rootfs"; reg = <0x370000 0xb30000>; label = "customer"; reg = <0xec0000 0x10000>; label = "bootstate"; reg = <0xed0000 0x10000>;'
  for f in "$KDIR"/arch/riscv/boot/dts/allwinner/c2air-v821b*.dtb; do
    pm=$(dtc -q -I dtb -O dts "$f" | awk '/partitions \{/ {on = 1} on { d += gsub(/\{/, "{") - gsub(/\}/, "}"); if ($1 == "label" || $1 == "reg" || $1 == "read-only;") print; if (d <= 0) exit }' | tr -s ' \t\n' ' ' | sed 's/^ //; s/ $//')
    [[ $pm == "$want" ]] || die "$(basename "$f"): partition map is '$pm', want '$want'"
  done
  log "partition map: 6 MTDs (uboot ro, env ro, kernel, rootfs, customer, bootstate) in every c2air DTB"
  log "dtc warnings (make W=1 dtbs, our DTS rebuilt)"
  rm -f "$dtb"; make -s W=1 dtbs 2>&1 | grep -v '^$' | sed 's/^/  /' || true
  log "make W=1 on the files our patches touch"
  local objs="drivers/clk/sunxi-ng/ccu-sun300i-v821.o drivers/spi/spidev.o drivers/spi/spi-sun6i.o drivers/watchdog/sunxi_wdt.o drivers/usb/musb/sunxi.o drivers/usb/gadget/function/f_ncm.o fs/pstore/ram_core.o fs/pstore/ram.o drivers/usb/musb/musb_core.o drivers/usb/musb/musb_gadget.o"
  [[ $DMA == 1 ]] && objs+=" drivers/dma/sun6i-dma.o"
  local o
  for o in $objs; do
    rm -f "$o"; make -s W=1 "$o" 2>&1 | grep -v '^$' | sed 's/^/  /' || true
  done
  # patches-ours/0012 trims f-io's pin table to the (pin, function) pairs the board muxes: every pinmux
  # group of the built DTB must still resolve, so a later DTS edit cannot silently lose a mux
  log "pin table vs the DTB's pinmux groups (patches-ours/0012)"
  python3 -I "$HERE/pincheck.py" drivers/pinctrl/sunxi/pinctrl-sun300i-v821b.c "$OUT/$(basename "${dtb%.dtb}").readback.dts" | sed 's/^/  /' \
    || die "a pinmux group of the DT names a pin/function pair the pin table lacks (pincheck.py)"
  # iteration 12 (patches-ours/0015): a tracepoint of a compiled-out class is a one-byte weak placeholder in
  # the unit that exports it. A unit that still carried the real inline (a header that does not set
  # TRACE_SYSTEM on every inclusion, as trace/events/module.h) would link against it and jump into data:
  # no text may reference a weak __tracepoint_/__traceiter_ symbol
  local ph hit
  ph=$(awk '$2 == "V" {print $3}' System.map | grep -E '^(__traceiter_|__tracepoint_)' | sort -u || true)
  if [[ -n $ph ]]; then
    hit=$(${CROSS_COMPILE}objdump -d vmlinux | grep -oE '<(__traceiter_|__tracepoint_)[A-Za-z0-9_]+>' | tr -d '<>' | sort -u | comm -12 - <(printf '%s\n' "$ph") || true)
    [[ -z $hit ]] || die "text references a compiled-out tracepoint placeholder: $hit (a header that sets TRACE_SYSTEM conditionally; keep its system on)"
    log "trace event classes: $(printf '%s\n' "$ph" | wc -l) placeholder symbol(s) survive the link, none referenced from text"
  else
    log "trace event classes: no placeholder symbol survives the link"
  fi
  if [[ $PROFILE == c2air ]]; then
    # TRIM_UNUSED_KSYMS (iter10) keeps only the exports the in-tree modules import: every undefined symbol of
    # each .ko must be a __ksymtab_ entry of this vmlinux or defined by the other module, else insmod fails
    local m u unresolved ko
    awk '{print $3}' System.map | grep '^__ksymtab_' | sed 's/^__ksymtab_//' | sort -u > "$OUT/ksymtab.txt"
    ${CROSS_COMPILE}nm --defined-only "$(mod_path aic8800_bsp)" | awk '{print $3}' | sort -u > "$OUT/bsp-defined.txt"
    for m in sunxi-mmc aic8800_bsp aic8800_fdrv; do
      ko=$(mod_path "$m"); [[ -n $ko ]] || die "$m.ko not in $OUT/modules (run pack)"
      u=$(${CROSS_COMPILE}nm -u "$ko" | awk '{print $2}' | sort -u)
      unresolved=$(comm -23 <(printf '%s\n' "$u") <(sort -u "$OUT/ksymtab.txt" "$OUT/bsp-defined.txt"))
      [[ -z $unresolved ]] || die "$m.ko imports symbols this kernel does not export: $unresolved"
      # iteration 12: a tracepoint of a compiled-out class is a one-byte placeholder in its exporting unit (patches-ours/0015).
      # A module may import a real one (fdrv: __tracepoint_sched_set_state_tp through set_current_state()), never a placeholder
      local s
      for s in $(printf '%s\n' "$u" | grep -E '^(__tracepoint_|__traceiter_|__SCK__tp_func_)' || true); do
        [[ $(${CROSS_COMPILE}nm -S vmlinux | awk -v s="$s" '$4 == s {print $2}') != 00000001 ]] || die "$m.ko imports $s, a placeholder of a compiled-out trace event class"
        log "$m.ko imports tracepoint $s (a kept system: real symbol)"
      done
      log "$m.ko: $(printf '%s\n' "$u" | wc -l) imports, all resolve (exports kept: $(wc -l < "$OUT/ksymtab.txt"))"
    done
    rm -f "$OUT/bsp-defined.txt"
  fi
  local sz=$(stat -c%s "$OUT/boot.img")
  [[ $sz -le $PART_SIZE ]] || die "boot.img $sz B exceeds the kernel MTD ($PART_SIZE B)"
  log "boot.img $sz B of $PART_SIZE (payload $(python3 -I "$HERE/mkbootimg.py" --check "$OUT/boot.img" | grep -o 'used [0-9]* B'))"
  log "build id $BUILD_ID  uname -v: $(strings "$KDIR/arch/riscv/boot/Image" | grep -m1 -o '#c2air-[0-9a-f]* [A-Z_]*')"
  return 0
}

step_smoke() {
  [[ $PROFILE == qemu ]] || die "smoke is for the qemu profile"
  local r=$TOP/smokefs img=$OUT/smoke-rootfs.img sz
  rm -rf "$r"; mkdir -p "$r"
  if [[ ! -f $OUT/fw_dynamic.bin ]]; then
    # qemu-system-misc (Ubuntu 22.04) carries only the riscv64 OpenSBI: build the 32-bit one, pinned
    log "OpenSBI v1.6 generic XLEN=32 for qemu -bios"
    [[ -d $TOP/opensbi ]] || git clone -q --depth 1 --branch v1.6 https://github.com/riscv-software-src/opensbi.git "$TOP/opensbi"
    make -s -C "$TOP/opensbi" PLATFORM=generic PLATFORM_RISCV_XLEN=32 CROSS_COMPILE="$CROSS_COMPILE" -j"$JOBS" > "$OUT/opensbi.log" 2>&1 || die "opensbi build failed ($OUT/opensbi.log)"
    cp "$TOP/opensbi/build/platform/generic/firmware/fw_dynamic.bin" "$OUT/fw_dynamic.bin"
  fi
  # The rootfs image reaches the guest as an MTD (QEMU loader device + phram, config/qemu-smoke.cfg) and the init
  # mounts it as squashfs from its mtdblock, read-only, as the recovery init does on the board (mtdblock3 there).
  # SMOKE_ROOTFS = the shared build's squashfs rootfs.img; else a small xz squashfs. Padded with 0xFF (erased NOR)
  # to the mtd3 size, the region a real flash would hold beyond the image.
  if [[ -n ${SMOKE_ROOTFS:-} ]]; then
    cp "$SMOKE_ROOTFS" "$img"; log "smoke rootfs: $SMOKE_ROOTFS"
  else
    command -v mksquashfs > /dev/null || die "no mksquashfs (sudo apt install squashfs-tools)"
    echo "hello from squashfs" > "$r/hello.txt"
    mksquashfs "$r" "$img" -comp xz -no-progress -all-root -no-xattrs -noappend > /dev/null || die "mksquashfs failed"
  fi
  sz=$(stat -c%s "$img")
  [[ $sz -le $ROOT_SIZE ]] || die "smoke rootfs is $sz B, larger than the mtd3 size $ROOT_SIZE"
  [[ $(head -c 4 "$img") == hsqs ]] || die "smoke rootfs $img is not a squashfs (no hsqs magic)"
  head -c $((ROOT_SIZE - sz)) /dev/zero | tr '\0' '\377' >> "$img"
  log "qemu-system-riscv32 virt smoke test (squashfs $sz B in a $ROOT_SIZE B phram MTD)"
  python3 -I "$HERE/qemu-smoke/run.py" "$KDIR/arch/riscv/boot/Image" "$OUT" | tee "$OUT/smoke.log" | sed 's/^/  /'
  [[ ${PIPESTATUS[0]} -eq 0 ]] || die "qemu smoke failed ($OUT/smoke.log, $OUT/smoke-console.log)"
}

for st in "${STEPS[@]}"; do
  case $st in source|config|build|pack|check|smoke) "step_$st" ;; *) die "unknown step $st" ;; esac
done
log "done: $OUT"
