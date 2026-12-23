#!/usr/bin/env python3
"""The real initramfs /init under qemu-system-riscv32 -M virt: boot order and the contracts of the iteration-16
reorder (docs/kernel.md 9 item 31). Everything here is QEMU-only: the timings mean nothing, the ORDER of the console
lines does (one serial stream, written by /init in sequence, the gadget's HOST MAC printk inside net-up's UDC write).

  init-order.py IMAGE BIOS INITRAMFS_DIR TOOLS_DIR RESCUE_BUSYBOX ROOTFS_BUSYBOX ROOTFS_TREE WORKDIR [SCENARIO ...]

IMAGE: a qemu-profile Image built with EXTRA_CFG=qemu-smoke/init-order.cfg (dummy_hcd UDC, phram). TOOLS_DIR: the
c2air build's freestanding tools (wdt-ctl ffs-desc cpubench bt-attach). The f-io and vendor BusyBoxes carry Andes-only
instructions and SIGILL under QEMU (C65), so plain-rv32gc builds stand in, one per role (prebuilt-rv32/qemu-only):
RESCUE_BUSYBOX = /bin/busybox of the initramfs, i.e. /init's shell and every applet /init runs before the tools step
(the rootfs mount and remount included): busybox-1.36.1-rescue-zig, the same version and the same config as f-io's
rescue binary (allnoconfig + RESCUE_APPLETS: same 70 applets, mount knows only ro/rw/remount). Iteration 20 (C67):
up to iter19 the zig 1.38 defconfig BusyBox had this role too; its mount turns `relatime` into a flag, the rescue
one hands it to jffs2 as data, so the harness passed the remount that fails on the unit. ROOTFS_BUSYBOX = the test
rootfs's /bin/busybox (the vendor 1.37.0 on the unit, FEATURE_MOUNT_FLAGS like it): busybox-1.38.0-zig, reached
after the tools step through /usr/local/bin. ROOTFS_TREE: the
c2air build's test-rootfs tree ($TOP/testfs, what rootfs-test.img is made of; iteration 19: the image is jffs2 and
there is no unsquashfs for it); its /bin/busybox is swapped for ROOTFS_BUSYBOX, it is packed with build.sh's mkfs.jffs2
options to the mtd2 size (0xb30000) and QEMU's loader device puts it into guest RAM above the kernel's 52 MiB
(mem=52M: 0x80400000-0x83800000; 96 MiB guest), where phram makes it an MTD named "rootfs" with 64 KiB erase blocks,
as the board's NOR partition: a wrapper /init writes the phram parameter (noudc: also unbinds dummy_udc.0) and execs
the real /init, unchanged, as PID 1; /init mounts mtd:rootfs as jffs2.
A /sbin/devmem stub answers the two registers /init reads as the board does with the radios off (PD = 0) and
the watchdog disarmed (MODE 0x40). Scenarios (default all):
  ncm    default /etc/usb.conf: the UDC is there, net-up (detached) binds before the tools step, then watchdog, kick
  ocbm   MODE=ocbm: net-up, then the detached usb-mode ocbm switch (ffs-desc reports endpoints), tools before it ends
  ocbmncm  MODE=ocbm plus NCM_QMULT/NCM_MSS/TXQLEN, then `usb-mode ncm` from the console (docs/kernel.md 9 item 43):
         /etc/udhcpd.conf generated with the pool, usb0 = 10.0.0.1, one udhcpd on that config, the ncm knobs applied
  hang   /sbin/net-up replaced by one that never returns: the boot goes on to the tools, the kick and the console
  noudc  dummy_hcd.num=0 (no UDC): the 30 s wait runs detached, the tools are not held up, telnetd still starts
  ours   the rootfs carries /init + /etc/c2air-release: switch_root with no gadget, telnetd or udhcpd left behind,
         the product root is jffs2 rw
Rescue (iteration 19): the rootfs is not usable, /init stays in the initramfs with NCM up, the flash is not written
(md5 of the MTD after the boot = the image):
  empty    mtd2 all 0xFF (erased): jffs2 mounts it read-only (an empty file system), not ours
  foreign  mtd2 holds an xz squashfs (iter18's rootfs left behind a lone iter19 boot.img): the mount fails
  notours  mtd2 holds a jffs2 without /init + /etc/c2air-release or /c2air-test/version: mounted read-only, left so
In ncm (the test image) the root is remounted rw and a write from the console reaches the MTD; in ocbm, ocbmncm, hang
and noudc the root's md5 at the console equals the image (the boot itself writes nothing to it: the wear rule).
Every scenario: the console loglevel is back after the mount (/init lowers it to 4 for the scan, foreign: the scan
notices stay in dmesg, not on the console), and no mount option reached a file system that rejects it (no "Unknown
parameter" on the console or in dmesg: iter19's `jffs2: Unknown parameter 'relatime'`, C67).
"""
import hashlib, os, pty, re, select, shutil, subprocess, sys, time

# net-up runs detached (as iter14's) from right after the rootfs line, so the LED line may land on either side of
# HOST MAC; everything else is ordered
ORDER_NCM = ["c2air initramfs", "radio: PD11=0 PD17=0", "rootfs mtd", "HOST MAC", "net-up: dummy_udc.0 bound",
             "tools: ", "watchdog: disarmed", "UART0-RX-PROBE"]
RESCUE = ("empty", "foreign", "notours")
SIZE = 0xB30000
# build.sh JFFS2_OPTS (keep in step)
MKJFFS2 = f"-e 0x10000 -s 0x1000 -l -U -X zlib -x lzo -m size --pad={SIZE}"


def sh(cmd, **kw):
    subprocess.run(cmd, shell=True, check=True, **kw)


def mkjffs2(tree, img):
    sh(f"find {tree} -exec touch -h -d @0 {{}} + && mkfs.jffs2 -r {tree} -o {img} {MKJFFS2}")
    assert os.path.getsize(img) == SIZE, f"{img}: {os.path.getsize(img)} B, not the mtd2 size"


def build(a, work):
    """harness rootfs images (h, ours, notours: jffs2; foreign: squashfs; empty: 0xFF), each the mtd2 size"""
    shutil.rmtree(work, ignore_errors=True); os.makedirs(work)
    fs = os.path.join(work, "fs")
    shutil.copytree(a["rootfs"], fs, symlinks=True)
    shutil.copy(a["bb"], os.path.join(fs, "bin/busybox")); os.chmod(os.path.join(fs, "bin/busybox"), 0o755)
    mkjffs2(fs, f"{work}/h.img")
    nf = os.path.join(work, "fs-notours"); os.makedirs(os.path.join(nf, "etc"))
    with open(os.path.join(nf, "etc/motd"), "w") as f:
        f.write("a jffs2 that is neither the product nor the test image\n")
    mkjffs2(nf, f"{work}/notours.img")
    sh(f"mksquashfs {fs} {work}/foreign.img -comp xz -b 64K -no-xattrs -noappend -all-root -quiet -mkfs-time 0 -all-time 0 > /dev/null")
    with open(f"{work}/foreign.img", "ab") as f:
        f.write(b"\xff" * (SIZE - os.path.getsize(f"{work}/foreign.img")))
    with open(f"{work}/empty.img", "wb") as f:
        f.write(b"\xff" * SIZE)
    ours = os.path.join(work, "fs-ours"); shutil.copytree(fs, ours, symlinks=True)
    for x in ("etc", "dev", "proc", "sys", "cfg"):   # a real rootfs has its mount points (the test rootfs needs none)
        os.makedirs(os.path.join(ours, x), exist_ok=True)
    with open(os.path.join(ours, "etc/c2air-release"), "w") as f:
        f.write("harness product rootfs\n")
    with open(os.path.join(ours, "init"), "w") as f:   # the "product": report what the rescue initramfs left behind
        f.write("#!/bin/busybox sh\n/bin/busybox mount -t proc proc /proc; /bin/busybox mount -t sysfs sysfs /sys\n"
                "/bin/busybox mkdir -p /cfg; /bin/busybox mount -t configfs configfs /cfg\n"
                "echo \"PRODUCT-INIT: gadgets [$(/bin/busybox ls /cfg/usb_gadget 2>/dev/null)] telnetd [$(/bin/busybox pidof telnetd)]"
                " udhcpd [$(/bin/busybox pidof udhcpd)] usb0 [$(/bin/busybox ls /sys/class/net | /bin/busybox grep usb0)]"
                " udc [$(/bin/busybox cat /sys/class/udc/*/state 2>/dev/null)]"
                " root [$(/bin/busybox grep ' / jffs2 ' /proc/mounts)] unk [$(/bin/busybox dmesg | /bin/busybox grep -c 'Unknown parameter')]\" > /dev/console\n"
                "echo PRODUCT-DONE > /dev/console\nwhile :; do /bin/busybox sleep 3600; done\n")
    os.chmod(os.path.join(ours, "init"), 0o755)
    mkjffs2(ours, f"{work}/ours.img")
    kid = re.search(rb"#c2air-([0-9a-f]{12}) ", open(a["image"], "rb").read()).group(1).decode()
    return kid


def initrd(a, work, sc, kid):
    d = os.path.join(work, f"ird-{sc}"); shutil.rmtree(d, ignore_errors=True)
    for x in ("bin", "sbin", "etc", "usr/bin", "usr/sbin"):
        os.makedirs(os.path.join(d, x), exist_ok=True)
    shutil.copy(a["rbb"], os.path.join(d, "bin/busybox"))   # the rescue role (f-io's config), not the rootfs one
    shutil.copy(os.path.join(a["initramfs"], "init"), os.path.join(d, "init.c2air"))
    for n in os.listdir(os.path.join(a["initramfs"], "sbin")):
        shutil.copy(os.path.join(a["initramfs"], "sbin", n), os.path.join(d, "sbin", n))
    for n in ("wdt-ctl", "ffs-desc", "cpubench", "bt-attach"):
        shutil.copy(os.path.join(a["tools"], n), os.path.join(d, "sbin", n))
    for n in os.listdir(os.path.join(a["initramfs"], "etc")):
        shutil.copy(os.path.join(a["initramfs"], "etc", n), os.path.join(d, "etc", n))
    with open(os.path.join(d, "etc/c2air-version"), "w") as f:
        f.write(f"qemu-init-order harness {kid}\n")
    with open(os.path.join(d, "sbin/devmem"), "w") as f:   # the board's answers: radios off, watchdog disarmed
        f.write("#!/bin/busybox sh\ncase $1 in 0x420000a0) echo 0x00000000 ;; 0x4a001018) echo 0x00000040 ;; *) exit 1 ;; esac\n")
    if sc in ("ocbm", "ocbmncm"):
        with open(os.path.join(d, "etc/usb.conf"), "a") as f:
            f.write("MODE=ocbm\n" + ("NCM_QMULT=10\nNCM_MSS=4014\nTXQLEN=500\n" if sc == "ocbmncm" else ""))
    with open(os.path.join(d, "init"), "w") as f:   # PID 1 for a moment: the MTD, then exec the real /init
        f.write("#!/bin/busybox sh\nB=/bin/busybox\n$B mount -t proc proc /proc; $B mount -t sysfs sysfs /sys\n"
                f"echo rootfs,0x83800000,{SIZE},65536 > /sys/module/phram/parameters/phram\n"
                + ("echo dummy_udc.0 > /sys/bus/platform/drivers/dummy_udc/unbind\n" if sc == "noudc" else "")
                + "echo \"HARNESS: $($B tail -n +2 /proc/mtd | $B tr '\\n' ' ') udc [$($B ls /sys/class/udc)]\" > /dev/console\n"
                "$B umount /proc; $B umount /sys\nexec /init.c2air\n")
    if sc == "hang":
        with open(os.path.join(d, "sbin/net-up"), "w") as f:
            f.write("#!/bin/sh\necho 'net-up: (harness) hanging'\nexec sleep 600\n")
    for root, _, files in os.walk(d):
        for n in files:
            os.chmod(os.path.join(root, n), 0o755)
    sh(f"cd {d} && find . -print0 | cpio -o0 -H newc --quiet > {work}/ird-{sc}.cpio")
    return f"{work}/ird-{sc}.cpio"


def disk(work, sc):
    return f"{work}/{sc if sc in ('ours',) + RESCUE else 'h'}.img"


def boot(a, work, sc, cpio):
    shutil.copy(disk(work, sc), f"{work}/disk-{sc}.img")
    # 96 MiB guest, the kernel keeps 0x80400000-0x83800000 (mem=52M, config/qemu-smoke.cfg); the 0xb30000 image sits
    # at 0x83800000-0x84330000. QEMU 6.2 puts the initrd lower and the DTB at the last 16 MiB boundary below the end of
    # RAM: 0x85000000 here (80 MiB would put it at 0x84000000, inside the image: no OpenSBI output at all)
    cmd = ["qemu-system-riscv32", "-M", "virt", "-cpu", "rv32", "-m", "96M", "-nographic", "-no-reboot", "-bios", a["bios"],
           "-kernel", a["image"], "-initrd", cpio, "-device", f"loader,file={work}/disk-{sc}.img,addr=0x83800000,force-raw=on"]
    master, slave = pty.openpty()
    p = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, close_fds=True); os.close(slave)
    buf, t0, step, sent = b"", time.time(), 0, False
    log = open(f"{work}/console-{sc}.log", "wb")
    limit = {"noudc": 150, "ocbm": 150, "ocbmncm": 200}.get(sc, 120)
    # the query's echo carries "H-E''ND", only its output carries "H-END"
    # (the console shell is the rescue ash: no FEATURE_FANCY_ECHO, so `echo -n` prints "-n"; printf instead)
    done = (lambda b: b"PRODUCT-DONE" in b) if sc == "ours" else (lambda b: b"\nH-END" in b and (sc != "noudc" or b"no UDC after 30 s" in b))
    while time.time() - t0 < limit and p.poll() is None:
        r, _, _ = select.select([master], [], [], 1.0)
        if r:
            try:
                dd = os.read(master, 4096)
            except OSError:
                break
            if not dd:
                break
            log.write(dd); log.flush(); buf += dd
        if step == 0 and b"Type any key within 5 s" in buf:
            time.sleep(0.3); os.write(master, b"k\n"); step = 1
        # the last /init line: the console shell follows (ocbm: query once the detached switch has reported)
        if step == 1 and b"/sys/kernel/tracing @" in buf and (sc not in ("ocbm", "ocbmncm") or b"RESULT:" in buf):
            time.sleep(1.5)
            if sc == "ocbmncm":   # the switch back, then its log, the config and udhcpd's command line (2 s alive)
                N = "/sys/kernel/config/usb_gadget/c2air/functions/ncm.usb0"
                os.write(master, b"rm -f /tmp/usb-mode.log; usb-mode ncm 1; n=0; until grep -q RESULT: /tmp/usb-mode.log 2>/dev/null"
                                 b" || [ $n -ge 40 ]; do sleep 1; n=$((n+1)); done; sleep 2; sed 's/^/ML: /' /tmp/usb-mode.log;"
                                 b" sed 's/^/C: /' /etc/udhcpd.conf; echo \"X: udhcpd [$(for p in $(pidof udhcpd); do tr '\\0' ' ' < /proc/$p/cmdline;"
                                 b" printf '|'; done)] mtu [$(cat /sys/class/net/usb0/mtu)] txqueuelen [$(cat /sys/class/net/usb0/tx_queue_len)]"
                                 + f" qmult [$(cat {N}/qmult)] max_segment_size [$(cat {N}/max_segment_size)]".encode()
                                 + b" tx_timeout_us [$(cat /sys/module/usb_f_ncm/parameters/tx_timeout_us)]\"\n")
            os.write(master, b"echo H-BEGIN; echo \"Q: telnetd [$(pidof telnetd)] udhcpd [$(pidof udhcpd)] udc [$(cat /sys/kernel/config/usb_gadget/c2air/UDC 2>/dev/null)]"
                             b" fn [$(ls /sys/kernel/config/usb_gadget/c2air/configs/c.1 2>/dev/null | grep '[.]' | tr '\\n' ' ')] usb0 [$(ls /sys/class/net | grep usb0)]"
                             b" links [$(ls /usr/local/bin | wc -l)] mods [$(cat /proc/modules | wc -l)]"
                             b" ip [$(ifconfig usb0 2>/dev/null | grep -o 'inet addr:[0-9.]*')] dhcp [$(grep -E '^(start|end) ' /etc/udhcpd.conf 2>/dev/null | tr '\\n' ' ')]\";"
                             + (b" echo rw-$$ > /mnt/root/etc/h-rw; sync;" if sc == "ncm" else b"")
                             + b" M=$(grep '\"rootfs\"' /proc/mtd | cut -d: -f1); echo \"R: mnt [$(grep ' /mnt/root ' /proc/mounts | cut -d' ' -f1-4)]"
                             b" md5 [$(md5sum < /dev/$M | cut -d' ' -f1)] rw [$(cat /mnt/root/etc/h-rw 2>/dev/null)] dm [$(dmesg | grep -c 'Magic bitmask')]"
                             b" gcd [$(for p in $(pidof jffs2_gcd_$M); do cut -d' ' -f14,15 /proc/$p/stat; done)] unk [$(dmesg | grep -c 'Unknown parameter')]"
                             b" printk [$(cat /proc/sys/kernel/printk)]\"; echo H-E''ND\n")
            step = 2
        if done(buf):
            time.sleep(0.5); break
    if p.poll() is None:
        p.kill()
    return buf.decode("utf-8", "replace").replace("\r", "")


def lines(text):
    return [l.rstrip("\r") for l in text.split("\n")]


def first(ls, s, start=0):
    for i in range(start, len(ls)):
        if s in ls[i]:
            return i
    return -1


IMG_MD5 = {}


def check(sc, text):
    ls, res = lines(text), []
    def ok(name, cond, info=""):
        res.append((bool(cond), name, info))
    stamps = [float(m) for m in re.findall(r" @([0-9]+\.[0-9]+)s$", text, re.M)]
    ok("init stamps monotonic", stamps and stamps == sorted(stamps), f"{len(stamps)} stamps")
    tl = next((l for l in ls if l.startswith("tools: ") and "extra applets" in l), "")
    rl = next((l for l in ls if l.startswith("rootfs ")), "")
    r_line = next((l for l in ls if l.startswith("R: mnt [")), "")
    if sc in ("ncm", "ocbm", "ocbmncm", "hang", "noudc") + RESCUE:
        ok("version line: build id matches", first(ls, "build id matches uname -v") >= 0)
        ok("radios off line", first(ls, "radio: PD11=0 PD17=0") >= 0 and first(ls, "host driver sunxi-mmc not loaded (module)") >= 0)
        ok("watchdog disarmed line", first(ls, "watchdog: disarmed (MODE 0x00000040, EN=0)") >= 0)
        if sc != "foreign":   # no rootfs mounted, no tools step
            ok("tools line with /proc/stat deltas", re.search(r"\[step /proc/stat: user \d+ sys \d+ idle \d+ iowait \d+ irq \d+ softirq \d+ x10ms, intr \d+, ctxt \d+, forks \d+\]", tl), tl[-140:])
            it, ic = first(ls, "tools: "), first(ls, "crng: ready")
            ok("crng kick after the tools step", it >= 0 and (ic < 0 or ic > it), f"tools line {it}, crng line {ic}")
        ok("console shell reached (RX answered)", first(ls, "uart0: RX OK") >= 0 and "H-END" in ls)
    sh_line = next((l for l in ls if l.startswith("Q: telnetd [")), "")
    if sc in ("ncm", "ocbm", "ocbmncm", "hang", "noudc", "notours", "empty"):
        ok("rootfs line: jffs2 on mtd:rootfs, mount time printed", re.search(r"^rootfs mtd\d+ jffs2 r[ow].*, mount \d+\.\d\d s: ", rl), rl[:120])
    if sc in ("ncm", "ocbm", "ocbmncm", "hang", "noudc"):
        ok("test image: remounted rw", re.search(r"^rootfs mtd\d+ jffs2 rw, mount [0-9.]+ s: test image ", rl), rl[:120])
    if sc == "ncm":
        ok("root writable: a console write reaches the MTD (mounted rw, read back, MTD md5 differs from the image)",
           re.search(r"^R: mnt \[mtd:rootfs /mnt/root jffs2 rw,\S*\] md5 \[[0-9a-f]{32}\] rw \[rw-\d+\]", r_line)
           and IMG_MD5["h"] not in r_line, r_line)
    if r_line:
        ok("console loglevel restored after the rootfs mount", re.search(r"printk \[[0-35-9]\s", r_line), r_line[-40:])
    # C67: a mount option the rescue BusyBox does not know is passed to the file system as data; jffs2 rejects it
    pl = next((l for l in ls if l.startswith("PRODUCT-INIT")), "")
    m = re.search(r" unk \[(\d+)\]", r_line or pl); nu = sum(1 for l in ls if "Unknown parameter '" in l)   # the kernel's text; the query's echo has "parameter')"
    ok("no 'Unknown parameter' (console and dmesg): every mount option reached a file system that takes it",
       m and m.group(1) == "0" and nu == 0, f"dmesg {m.group(1) if m else '?'}, console {nu}")
    if sc in ("ocbm", "ocbmncm", "hang", "noudc"):
        ok("wear rule: the boot wrote nothing to the rw root (MTD md5 at the console = the image)", f"md5 [{IMG_MD5['h']}]" in r_line, r_line[:120])
    if sc in ("empty", "notours"):
        ok("read-only mount: no jffs2 GC thread (nothing erases or writes the partition)", " gcd [] " in r_line, r_line[-60:])
    if sc in RESCUE:
        # net-up is detached: in the rescue the tools step is short or absent (no rootfs BusyBox), so HOST MAC and the
        # bound line land anywhere after the rootfs line; the contract is the rootfs line before the way in, and
        # /init's own lines in order
        idx = [first(ls, x) for x in ORDER_NCM if x not in ("HOST MAC", "net-up: dummy_udc.0 bound") and not (sc == "foreign" and x == "tools: ")]
        ir, ihm, inu = first(ls, "rootfs mtd"), first(ls, "HOST MAC"), first(ls, "net-up: dummy_udc.0 bound")
        ok("rescue boot order (/init: version < radio < rootfs < tools < watchdog < probe; HOST MAC and net-up bound after the rootfs line)",
           all(i >= 0 for i in idx) and idx == sorted(idx) and ir < ihm and ir < inu, f"{idx} HOST MAC {ihm} net-up {inu}")
        ok("no switch_root", first(ls, "is ours") < 0 and first(ls, "PRODUCT-INIT") < 0)
        ok("rescue NCM up: telnetd + udhcpd, ncm.usb0 on dummy_udc.0, usb0 = 10.0.0.1",
           re.search(r"telnetd \[\d+\] udhcpd \[\d+\] udc \[dummy_udc\.0\] fn \[ncm\.usb0 \] usb0 \[usb0\].* ip \[inet addr:10\.0\.0\.1\]", sh_line), sh_line)
        ok("flash not written (MTD md5 after the boot = the image)", f"md5 [{IMG_MD5[sc]}]" in r_line, r_line)
    if sc == "empty":
        ok("erased mtd2: mounted read-only (empty jffs2), not ours, staying", re.search(r"^rootfs mtd\d+ jffs2 ro, mount [0-9.]+ s: not ours .*staying in the initramfs", rl), rl)
        ok("left read-only on /mnt/root", re.search(r"^R: mnt \[mtd:rootfs /mnt/root jffs2 ro,", r_line), r_line[:60])
    if sc == "notours":
        ok("jffs2 without markers: read-only, not ours, staying", re.search(r"^rootfs mtd\d+ jffs2 ro, mount [0-9.]+ s: not ours .*staying in the initramfs", rl), rl)
        ok("left read-only on /mnt/root", re.search(r"^R: mnt \[mtd:rootfs /mnt/root jffs2 ro,", r_line), r_line[:60])
    if sc == "foreign":
        ok("squashfs on mtd2: the jffs2 mount fails, staying", re.search(r"^rootfs mtd\d+: no jffs2 \(.*\), staying in the initramfs", rl), rl)
        ok("nothing mounted on /mnt/root, no tools line", re.search(r"^R: mnt \[\]", r_line) and not tl, r_line[:40])
        nc = sum(1 for l in ls if "Magic bitmask 0x1985 not found" in l and not l.startswith("R: "))
        m = re.search(r" dm \[(\d+)\]", r_line)
        ok("scan notices kept off the console (loglevel 4 during the mount), still in dmesg", nc == 0 and m and int(m.group(1)) > 0, f"console {nc}, dmesg {m.group(1) if m else '?'}")
    if sc == "ncm":
        idx = [first(ls, s) for s in ORDER_NCM]
        ok("boot order " + " < ".join(ORDER_NCM), all(i >= 0 for i in idx) and idx == sorted(idx), str(idx))
        ok("LED after the rootfs line, before the tools line", first(ls, "rootfs mtd") < first(ls, "led: ") < first(ls, "tools: "))
        ok("NCM up, telnetd + udhcpd running, ncm.usb0 on dummy_udc.0",
           re.search(r"telnetd \[\d+\] udhcpd \[\d+\] udc \[dummy_udc\.0\] fn \[ncm\.usb0 \] usb0 \[usb0\]", sh_line), sh_line)
        ok("usb0 = NCM_IP, udhcpd pool = NCM_POOL (/etc/usb.conf defaults, iter17: 10.0.0.0/24)",
           re.search(r" ip \[inet addr:10\.0\.0\.1\] dhcp \[start 10\.0\.0\.100 end 10\.0\.0\.199 \]", sh_line), sh_line[-90:])
    if sc in ("ocbm", "ocbmncm"):
        im, it, ir = first(ls, "usb: MODE=ocbm"), first(ls, "tools: "), first(ls, "RESULT:")
        ok("HOST MAC and the MODE=ocbm line before the tools line", 0 <= first(ls, "HOST MAC") < im < it, f"{first(ls, 'HOST MAC')} {im} {it}")
        ok("detached usb-mode ocbm ends after the tools line with PASS", ir > it and "RESULT: PASS, ocbm mode" in ls[ir], ls[ir] if ir >= 0 else "no RESULT")
    if sc == "ocbm":
        ok("ffs.ocbm is the only function afterwards", re.search(r"fn \[ffs\.ocbm \]", sh_line), sh_line)
    if sc == "ocbmncm":
        ml = [l for l in ls if l.startswith("ML: ")]; conf = [l[3:] for l in ls if l.startswith("C: ")]
        xl = next((l for l in ls if l.startswith("X: udhcpd [")), "")
        ok("usb-mode ncm after the ocbm boot: RESULT PASS", any("RESULT: PASS, ncm mode: telnet 10.0.0.1 is back" in l for l in ml),
           next((l for l in ml if "RESULT:" in l), "no RESULT"))
        ok("/etc/udhcpd.conf generated: pool 10.0.0.100-10.0.0.199 on usb0",
           conf == ["start 10.0.0.100", "end 10.0.0.199", "interface usb0", "option subnet 255.255.255.0", "option lease 3600"], str(conf))
        ok("usb0 = 10.0.0.1, ncm.usb0 the only function, telnetd + udhcpd running",
           re.search(r"telnetd \[\d+\] udhcpd \[\d+\] udc \[dummy_udc\.0\] fn \[ncm\.usb0 \] usb0 \[usb0\].* ip \[inet addr:10\.0\.0\.1\]"
                     r" dhcp \[start 10\.0\.0\.100 end 10\.0\.0\.199 \]", sh_line), sh_line)
        ok("exactly one udhcpd, started on /etc/udhcpd.conf, alive 2 s after the switch", re.search(r"^X: udhcpd \[udhcpd /etc/udhcpd\.conf \|\]", xl), xl[:60])
        ok("ncm knobs of usb.conf applied (mtu = NCM_MSS - 14, qmult, txqueuelen, tx_timeout_us)",
           re.search(r"mtu \[4000\] txqueuelen \[500\] qmult \[10\] max_segment_size \[4014\] tx_timeout_us \[2000\]", xl), xl[-110:])
    if sc == "hang":
        ih, it = first(ls, "net-up: (harness) hanging"), first(ls, "tools: ")
        ok("the hung net-up does not hold the boot (tools, watchdog, kick, probe follow)", 0 <= ih < it < first(ls, "watchdog: disarmed") < first(ls, "UART0-RX-PROBE"), f"{ih} {it}")
        g = re.search(r"rootfs mtd.* @([0-9.]+)s", text); h = re.search(r"^tools: .* @([0-9.]+)s", text, re.M)
        ok("no wait for net-up (tools within 2 s of the rootfs line)", g and h and float(h.group(1)) - float(g.group(1)) < 2, f"{g.group(1) if g else '?'} -> {h.group(1) if h else '?'}")
        ok("telnetd started by /init's fallback", re.search(r"telnetd \[\d+\] udhcpd \[\]", sh_line), sh_line)
    if sc == "noudc":
        ok("no gadget bound", first(ls, "HOST MAC") < 0)
        ok("tools not held up by the missing UDC", first(ls, "tools: ") < first(ls, "no UDC after 30 s"), "")
        ok("telnetd started by /init's fallback (lo)", re.search(r"telnetd \[\d+\] udhcpd \[\] udc \[\]", sh_line), sh_line)
        ok("the detached wait gives up after 30 s", first(ls, "usb: no UDC after 30 s") >= 0)
    if sc == "ours":
        isw, ip = first(ls, "is ours (harness product rootfs): switching in 2 s"), first(ls, "PRODUCT-INIT")
        ok("switch_root into the product rootfs", isw >= 0 and ip > isw)
        ok("LED set before the 2 s question", 0 <= first(ls, "led: ") < isw)
        ok("no gadget/NCM before the switch", first(ls, "HOST MAC") < 0 and first(ls, "net-up:") < 0)
        ok("product rootfs inherits no gadget, telnetd, udhcpd, usb0",
           re.search(r"PRODUCT-INIT: gadgets \[\] telnetd \[\] udhcpd \[\] usb0 \[\]", ls[ip] if ip >= 0 else ""), ls[ip] if ip >= 0 else "")
        ok("product root = mtd:rootfs jffs2 rw (remounted before the switch)", re.search(r"root \[mtd:rootfs / jffs2 rw,", ls[ip] if ip >= 0 else ""), ls[ip][-60:] if ip >= 0 else "")
        ok("rootfs line: rw, mount time", re.search(r"^rootfs mtd\d+ jffs2 rw, mount \d+\.\d\d s: is ours", rl), rl[:80])
    return res


def main(argv):
    keys = ["image", "bios", "initramfs", "tools", "rbb", "bb", "rootfs", "work"]
    a = dict(zip(keys, argv[:8])); scs = argv[8:] or ["ncm", "ocbm", "ocbmncm", "hang", "noudc", "ours"] + list(RESCUE)
    kid = build(a, a["work"]); allok = True
    for n in ("h", "ours") + RESCUE:
        IMG_MD5[n] = hashlib.md5(open(f"{a['work']}/{n}.img", "rb").read()).hexdigest()
    print(f"init-order: kernel build id {kid}; scenarios {' '.join(scs)}")
    for sc in scs:
        t = time.time(); text = boot(a, a["work"], sc, initrd(a, a["work"], sc, kid)); res = check(sc, text)
        for good, name, info in res:
            print(f"{'PASS' if good else 'FAIL'} [{sc}] {name}" + (f"  ({info})" if info else ""))
        allok &= all(r[0] for r in res)
        for l in lines(text):   # the /init lines in console order (the evidence of the order)
            if re.search(r" @[0-9.]+s$|HOST MAC|^net-up:|RESULT:|PRODUCT-INIT|^Q: telnetd \[|^R: mnt \[|^X: udhcpd \[|^C: |^ML: .* usb0 mtu |phram|jffs2", l):
                print(f"   | {l[:200]}")
        print(f"[{sc}] {time.time() - t:.0f} s, console log {a['work']}/console-{sc}.log")
    print("INIT-ORDER RESULT:", "PASS" if allok else "FAIL")
    return 0 if allok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
