#!/usr/bin/env python3
"""Boot the qemu-profile Image on qemu-system-riscv32 -M virt and check the SMOKE-* markers printed by
qemu-smoke/init.c. Answers the RX prompt over the serial console (proves 8250 RX in QEMU only). Since iter11
the init ends in a deliberate sysrq-c panic: this runner then checks the console text for a symbolized frame
(sysrq_handle_crash+0x../0x.., i.e. KALLSYMS resolving on the target) and the panic line (SMOKE-PANICSYM).

  run.py <Image> <outdir>     needs <outdir>/smoke-rootfs.img (build.sh step smoke: the shared build's squashfs
                              rootfs.img with SMOKE_ROOTFS, else a small xz squashfs; padded to 0xb30000 B, the
                              board's mtd3 "rootfs")
No virtio-blk: the image reaches the kernel as an MTD, as on the board. QEMU's loader device puts it at 0x83800000 of a
96 MiB guest (the kernel keeps 52 MiB, mem=52M in config/qemu-smoke.cfg; QEMU 6.2 puts the DTB at the last 16 MiB
boundary below the end of RAM, 0x85000000 here: with 80 MiB it lands at 0x84000000, inside the image, and OpenSBI
prints nothing); init.c makes it an MTD named "rootfs"
through phram, mounts its mtdblock as squashfs read-only (SMOKE-ROOTFS, SMOKE-ROOTFS-RO) and reads the squashfs magic
through the MTD char device (SMOKE-MTDCHAR).
"""
import os, pty, re, select, subprocess, sys, time

# KALLSYMS, TRACEFS (the event names the scripts use) and TRACE (a real capture) are required since iter11
MARKERS = ["SMOKE-INIT", "SMOKE-PROC: PASS", "SMOKE-RX: PASS", "SMOKE-ROOTFS: PASS", "SMOKE-ROOTFS-RO: PASS", "SMOKE-MTDCHAR: PASS",
           "SMOKE-CONFIGFS: PASS", "SMOKE-KALLSYMS: PASS", "SMOKE-TRACEFS: PASS", "SMOKE-EVCLASS: PASS", "SMOKE-TRACE: PASS",
           "SMOKE-DEBUGFS: PASS", "SMOKE-CRNG: PASS", "SMOKE-DONE"]
OPTIONAL = []
# the frame of __handle_sysrq (which called the crash handler) must carry symbol+offset/size; sysrq_handle_crash
# itself tail-calls the noreturn panic(), so without frame pointers its frame shows as the next symbol +0x0
PANIC_SYM = re.compile(r"\[<[0-9a-f]+>\] __handle_sysrq\+0x[0-9a-f]+/0x[0-9a-f]+")
PANIC_LINE = "Kernel panic - not syncing: sysrq triggered crash"
PANIC_END = "---[ end Kernel panic - not syncing: sysrq triggered crash ]---"


def main(image, outdir):
    img = os.path.join(outdir, "smoke-rootfs.img")
    assert os.path.getsize(img) == 0xB30000, "smoke-rootfs.img must be the mtd3 size (0xb30000 B)"
    # Ubuntu's qemu-system-misc ships no 32-bit OpenSBI; build.sh builds fw_dynamic.bin (OpenSBI v1.6, generic, XLEN 32)
    bios = os.path.join(outdir, "fw_dynamic.bin")
    cmd = ["qemu-system-riscv32", "-M", "virt", "-cpu", "rv32", "-m", "96M", "-nographic", "-no-reboot",
           "-bios", bios if os.path.exists(bios) else "default",
           "-kernel", image, "-device", f"loader,file={img},addr=0x83800000,force-raw=on"]
    master, slave = pty.openpty()
    p = subprocess.Popen(cmd, stdin=slave, stdout=slave, stderr=slave, close_fds=True)
    os.close(slave)
    buf, log, answered, t0 = b"", open(os.path.join(outdir, "smoke-console.log"), "wb"), False, time.time()
    seen = []
    t_done = None
    while time.time() - t0 < 120 and p.poll() is None:
        r, _, _ = select.select([master], [], [], 1.0)
        if not r:
            continue
        try:
            d = os.read(master, 4096)
        except OSError:
            break
        if not d:
            break
        log.write(d); log.flush()
        buf += d
        if not answered and b"SMOKE-RX?" in buf:
            time.sleep(0.3); os.write(master, b"ok\n"); answered = True
        for m in MARKERS + OPTIONAL:
            if m not in seen and m.encode() in buf:
                seen.append(m)
        if b"SMOKE-DONE" in buf and t_done is None:
            t_done = time.time()
        # after SMOKE-DONE the init triggers the panic: give it 8 s, stop once the whole panic text is there
        if t_done is not None and (PANIC_END.encode() in buf or time.time() - t_done > 8):
            time.sleep(0.5); break
    if p.poll() is None:
        p.kill()
    text = buf.decode("utf-8", "replace")
    for m in MARKERS:
        print(("PASS " if m in seen else "MISS ") + m)
    for m in OPTIONAL:
        print(("PASS " if m in seen else "n/a  ") + m + " (optional)")
    sym = PANIC_SYM.search(text)
    panic_ok = bool(sym) and PANIC_LINE in text and PANIC_END in text
    print(("PASS " if panic_ok else "MISS ") + "SMOKE-PANICSYM" + (f" ({sym.group(0)} in the Call Trace, '{PANIC_LINE}' ... end)" if panic_ok else " (no symbolized __handle_sysrq frame / no panic line / no end line)"))
    for l in text.splitlines():
        if l.startswith("  ") or "Kernel command line" in l or "squashfs" in l.lower() or "mtd" in l.lower() or "Memory:" in l or "uart" in l.lower() and "ttyS" in l \
           or "sysrq_handle_crash" in l or PANIC_LINE in l or "Call Trace" in l or "SMOKE-PANIC" in l:
            print("   | " + l.strip())
    ok = all(m in seen for m in MARKERS) and panic_ok
    print("SMOKE RESULT:", "PASS" if ok else "FAIL", f"({time.time() - t0:.0f} s, console log {log.name})")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], sys.argv[2]))
