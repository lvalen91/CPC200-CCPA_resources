/*
 * Freestanding /init for the qemu-system-riscv32 virt smoke test of the c2air kernel (no libc: the
 * rescue BusyBox is built for the Andes core and does not run on QEMU). Built by build.sh (qemu profile):
 *   riscv64-linux-gnu-gcc -march=rv32imafdc -mabi=ilp32d -nostdlib -static -ffreestanding -O2 -DC2AIR_KVER='"<KVER>"'
 * Prints one SMOKE-* marker per check; qemu-smoke/run.py drives it and answers the RX prompt.
 * C2AIR_KVER: build.sh's KVER (iter21), so SMOKE-PROC checks the kernel version the tree was built from.
 */
#ifndef C2AIR_KVER
#error "build with -DC2AIR_KVER='\"<kernel version>\"' (build.sh passes its KVER)"
#endif
typedef unsigned int u32;
typedef int i32;
typedef unsigned long size_t;

#define NR_getdents64 61
#define NR_read 63
#define NR_write 64
#define NR_openat 56
#define NR_close 57
#define NR_mount 40
#define NR_mkdirat 34
#define NR_reboot 142
#define NR_exit 93
#define NR_nanosleep 101
#define NR_clock_gettime64 403
#define CLOCK_MONOTONIC 1
#define AT_FDCWD (-100)
#define O_RDONLY 0
#define O_WRONLY 1
#define O_CREAT 0100
#define O_TRUNC 01000
#define MS_RDONLY 1

static long sc(long n, long a, long b, long c, long d, long e)
{
	register long a0 asm("a0") = a, a1 asm("a1") = b, a2 asm("a2") = c, a3 asm("a3") = d, a4 asm("a4") = e, a7 asm("a7") = n;
	asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a3), "r"(a4), "r"(a7) : "memory");
	return a0;
}

static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sc(NR_write, 1, (long)s, slen(s), 0, 0); }
static void outn(const char *s, long n) { sc(NR_write, 1, (long)s, n, 0, 0); }
static int openr(const char *p) { return sc(NR_openat, AT_FDCWD, (long)p, O_RDONLY, 0, 0); }
static int mount(const char *src, const char *dst, const char *fs, long flags)
{
	return sc(NR_mount, (long)src, (long)dst, (long)fs, flags, 0);
}
static void outdec(long v)
{
	char b[16]; int i = 15; b[i] = 0;
	if (v == 0) b[--i] = '0';
	while (v > 0) { b[--i] = '0' + v % 10; v /= 10; }
	out(b + i);
}
/* first `lines` lines of a file, prefixed */
static long cat(const char *path, int lines, const char *prefix)
{
	static char buf[4096];
	int fd = openr(path); long n, total = 0; int nl = 0;
	if (fd < 0) return fd;
	while ((n = sc(NR_read, fd, (long)buf, sizeof buf, 0, 0)) > 0) {
		long i, start = 0;
		total += n;
		for (i = 0; i < n && nl < lines; i++)
			if (buf[i] == '\n') { out(prefix); outn(buf + start, i - start + 1); start = i + 1; nl++; }
		if (nl >= lines) break;
	}
	sc(NR_close, fd, 0, 0, 0, 0);
	return total;
}
static int has(const char *path, const char *needle)
{
	static char buf[8192];
	int fd = openr(path); long n; size_t k = slen(needle);
	if (fd < 0) return 0;
	n = sc(NR_read, fd, (long)buf, sizeof buf - 1, 0, 0);
	sc(NR_close, fd, 0, 0, 0, 0);
	if (n <= 0) return 0;
	buf[n] = 0;
	for (long i = 0; i + (long)k <= n; i++) {
		size_t j = 0;
		while (j < k && buf[i + j] == needle[j]) j++;
		if (j == k) return 1;
	}
	return 0;
}
/* has() over a whole file, 4 KiB chunks with the needle's length kept as overlap */
static int hasfull(const char *path, const char *needle)
{
	static char buf[8192];
	int fd = openr(path); long n, keep = 0; size_t k = slen(needle);
	if (fd < 0) return 0;
	while ((n = sc(NR_read, fd, (long)buf + keep, 4096, 0, 0)) > 0) {
		long tot = keep + n;
		for (long i = 0; i + (long)k <= tot; i++) {
			size_t j = 0;
			while (j < k && buf[i + j] == needle[j]) j++;
			if (j == k) { sc(NR_close, fd, 0, 0, 0, 0); return 1; }
		}
		keep = tot < (long)k ? tot : (long)k - 1;
		for (long i = 0; i < keep; i++) buf[i] = buf[tot - keep + i];
	}
	sc(NR_close, fd, 0, 0, 0, 0);
	return 0;
}
/* write a string to a file (tracefs knobs, sysrq); returns bytes written or -errno */
static long wr(const char *path, const char *s)
{
	int fd = sc(NR_openat, AT_FDCWD, (long)path, O_WRONLY, 0, 0); long n;
	if (fd < 0) return fd;
	n = sc(NR_write, fd, (long)s, slen(s), 0, 0);
	sc(NR_close, fd, 0, 0, 0, 0);
	return n;
}
static void mark(const char *name, int ok) { out("SMOKE-"); out(name); out(ok ? ": PASS\n" : ": FAIL\n"); }
/* CLOCK_MONOTONIC in microseconds (rv32: the 64-bit time syscalls only) */
static long long now_us(void)
{
	long long ts[2] = { 0, 0 };
	sc(NR_clock_gettime64, CLOCK_MONOTONIC, (long)ts, 0, 0, 0);
	return ts[0] * 1000000LL + (long)ts[1] / 1000;	/* tv_nsec < 1e9: a 32-bit divide (no libgcc here) */
}
/* a /proc/meminfo value in kB ("Slab:" -> number), -1 if absent */
static long meminfo(const char *key)
{
	static char buf[4096];
	int fd = openr("/proc/meminfo"); long n, v = -1; size_t k = slen(key);
	if (fd < 0) return -1;
	n = sc(NR_read, fd, (long)buf, sizeof buf - 1, 0, 0);
	sc(NR_close, fd, 0, 0, 0, 0);
	if (n <= 0) return -1;
	buf[n] = 0;
	for (long i = 0; i + (long)k <= n; i++) {
		size_t j = 0;
		if (i && buf[i - 1] != '\n') continue;
		while (j < k && buf[i + j] == key[j]) j++;
		if (j < k) continue;
		i += k; while (buf[i] == ' ') i++;
		v = 0; while (buf[i] >= '0' && buf[i] <= '9') v = v * 10 + (buf[i++] - '0');
		break;
	}
	return v;
}
/* the index N of /proc/mtd's "mtdN: ... \"<name>\"" line (single digit), -1 if absent */
static int mtd_index(const char *name)
{
	static char buf[1024];
	int fd = openr("/proc/mtd"); long n; size_t k = slen(name);
	if (fd < 0) return -1;
	n = sc(NR_read, fd, (long)buf, sizeof buf - 1, 0, 0);
	sc(NR_close, fd, 0, 0, 0, 0);
	if (n <= 0) return -1;
	buf[n] = 0;
	for (long i = 0; i + 4 < n; i++) {
		if ((i && buf[i - 1] != '\n') || buf[i] != 'm' || buf[i + 1] != 't' || buf[i + 2] != 'd') continue;
		int idx = buf[i + 3] - '0';
		long j = i;
		while (j < n && buf[j] != '\n' && buf[j] != '"') j++;
		if (j < n && buf[j] == '"') {
			size_t q = 0;
			while (q < k && buf[j + 1 + q] == name[q]) q++;
			if (q == k && buf[j + 1 + k] == '"' && idx >= 0 && idx <= 9) return idx;
		}
	}
	return -1;
}
static void outsdec(long v) { if (v < 0) { out("-"); v = -v; } else out("+"); outdec(v); }

int main(void)
{
	static char line[128];
	long n;

	out("\nSMOKE-INIT: freestanding init running\n");
	mount("proc", "/proc", "proc", 0);
	mount("sysfs", "/sys", "sysfs", 0);
	mount("devtmpfs", "/dev", "devtmpfs", 0);
	cat("/proc/version", 1, "  ");
	cat("/proc/cpuinfo", 6, "  ");
	mark("PROC", has("/proc/version", "Linux version " C2AIR_KVER " "));

	/* 8250 RX: the driver answers the prompt on the serial console */
	out("SMOKE-RX? type ok and Enter\n");
	n = sc(NR_read, 0, (long)line, sizeof line - 1, 0, 0);
	if (n > 0) { line[n] = 0; out("  got: "); out(line); }
	mark("RX", n >= 2 && line[0] == 'o' && line[1] == 'k');

	/* the rootfs image (0xb30000 B, the board's mtd3 "rootfs") that QEMU's loader device put at 0x83800000, above the
	 * kernel's 52 MiB, becomes the MTD "rootfs" through phram; its mtdblock (mtdblock_ro) is mounted as squashfs,
	 * read-only, as the recovery /init does with /dev/mtdblock3 on the board. Mount time (CLOCK_MONOTONIC) and the
	 * RAM it costs (MemFree, Slab) are QEMU numbers: an indication only (phram reads RAM, the board reads NOR). */
	sc(NR_mkdirat, AT_FDCWD, (long)"/mnt", 0755, 0, 0);
	{
		long r = wr("/sys/module/phram/parameters/phram", "rootfs,0x83800000,0xb30000,65536");
		if (r < 0) { out("  phram: -"); outdec(-r); out("\n"); }
		cat("/proc/mtd", 4, "  ");
		int idx = mtd_index("rootfs");
		static char blk[24] = "/dev/mtdblock", chr[24] = "/dev/mtd";
		if (idx >= 0) { blk[13] = '0' + idx; blk[14] = 0; chr[8] = '0' + idx; chr[9] = 0; }
		out("  rootfs MTD: "); out(idx >= 0 ? blk : "(not found)"); out("\n");
		long f0 = meminfo("MemFree:"), s0 = meminfo("Slab:"), u0 = meminfo("SUnreclaim:");
		long long t0 = now_us();
		n = idx >= 0 ? mount(blk, "/mnt", "squashfs", MS_RDONLY) : -19;
		long long t1 = now_us();
		long f1 = meminfo("MemFree:"), s1 = meminfo("Slab:"), u1 = meminfo("SUnreclaim:");
		if (n) { out("  mount squashfs: -"); outdec(-n); out("\n"); }
		out("  rootfs squashfs mount (ro): "); outdec((long)(t1 - t0)); out(" us; MemFree "); outsdec(f1 - f0);
		out(" kB, Slab "); outsdec(s1 - s0); out(" kB (SUnreclaim "); outsdec(u1 - u0); out(" kB)\n");
		if (n == 0) cat("/mnt/hello.txt", 1, "  hello: ");
		/* the smoke image carries hello.txt; a real rootfs (SMOKE_ROOTFS) its BusyBox */
		mark("ROOTFS", n == 0 && (has("/mnt/hello.txt", "hello from squashfs") || openr("/mnt/bin/busybox") >= 0));
		/* read-only: creating a file must fail with EROFS (30) */
		int fd = n == 0 ? sc(NR_openat, AT_FDCWD, (long)"/mnt/smoke-rw.txt", O_WRONLY | O_CREAT | O_TRUNC, 0644, 0) : 0;
		if (fd >= 0) sc(NR_close, fd, 0, 0, 0, 0);
		out("  create on the rootfs: "); outsdec(fd); out(" (want -30, EROFS)\n");
		mark("ROOTFS-RO", n == 0 && fd == -30);
		/* the MTD char device (flash tools, persist): the squashfs magic at offset 0 of the same MTD */
		static char mg[8];
		fd = idx >= 0 ? openr(chr) : -19;
		long m = fd >= 0 ? sc(NR_read, fd, (long)mg, 4, 0, 0) : fd;
		if (fd >= 0) sc(NR_close, fd, 0, 0, 0, 0);
		mark("MTDCHAR", m == 4 && mg[0] == 'h' && mg[1] == 's' && mg[2] == 'q' && mg[3] == 's');
	}

	/* configfs + libcomposite (gadget dirs exist even without a UDC), tracefs with events */
	mount("configfs", "/sys/kernel/config", "configfs", 0);
	mark("CONFIGFS", sc(NR_mkdirat, AT_FDCWD, (long)"/sys/kernel/config/usb_gadget/g1", 0755, 0, 0) == 0 &&
		      openr("/sys/kernel/config/usb_gadget/g1/idVendor") >= 0);
	/* iter11: kallsyms, tracefs with the events the board scripts use, and one real capture: a 64 KB buffer,
	 * irq + sched_switch events on for a 50 ms sleep (timer/UART interrupts, the idle switch), then the trace
	 * must contain entries; everything off and the buffer released afterwards (free_buffer) */
	mark("KALLSYMS", has("/proc/kallsyms", " T ") || has("/proc/kallsyms", " t "));
	mount("tracefs", "/sys/kernel/tracing", "tracefs", 0);
	mark("TRACEFS", hasfull("/sys/kernel/tracing/available_events", "sched:sched_switch") &&
			hasfull("/sys/kernel/tracing/available_events", "irq:irq_handler_entry") &&
			hasfull("/sys/kernel/tracing/available_events", "gadget:usb_ep_queue") &&
			hasfull("/sys/kernel/tracing/available_events", "musb:musb_isr") &&
			hasfull("/sys/kernel/tracing/available_events", "initcall:initcall_finish"));
	/* iter12: the event classes nobody profiles are compiled out (patches-ours/0015): one event of each dropped class
	 * must be absent while the kept systems above are present; net/napi/skb stay for trace-usb list, module stays
	 * (its header sets TRACE_SYSTEM only under CREATE_TRACE_POINTS: docs/kernel.md 6d) */
	mark("EVCLASS", !hasfull("/sys/kernel/tracing/available_events", "kmem:kmalloc") &&
			!hasfull("/sys/kernel/tracing/available_events", "cfg80211:rdev_scan") &&
			!hasfull("/sys/kernel/tracing/available_events", "tcp:tcp_retransmit_skb") &&
			!hasfull("/sys/kernel/tracing/available_events", "clk:clk_enable") &&
			!hasfull("/sys/kernel/tracing/available_events", "writeback:writeback_dirty_inode") &&
			!hasfull("/sys/kernel/tracing/available_events", "dma:dma_map_phys") &&
			!hasfull("/sys/kernel/tracing/available_events", "task:task_newtask") &&
			hasfull("/sys/kernel/tracing/available_events", "net:net_dev_xmit") &&
			hasfull("/sys/kernel/tracing/available_events", "skb:kfree_skb") &&
			hasfull("/sys/kernel/tracing/available_events", "timer:timer_start") &&
			hasfull("/sys/kernel/tracing/available_events", "workqueue:workqueue_execute_start"));
	{
		static const struct { int sec; long nsec; } ts = { 0, 50000000 };
		int ok;
		cat("/sys/kernel/tracing/buffer_size_kb", 1, "  buffer_size_kb at boot: ");
		wr("/sys/kernel/tracing/buffer_size_kb", "64");
		wr("/sys/kernel/tracing/events/irq/enable", "1");
		wr("/sys/kernel/tracing/events/sched/sched_switch/enable", "1");
		wr("/sys/kernel/tracing/tracing_on", "1");
		sc(NR_nanosleep, (long)&ts, 0, 0, 0, 0);
		out("  trace capture: timer/uart irqs + the idle switch during a 50 ms sleep\n");
		wr("/sys/kernel/tracing/tracing_on", "0");
		ok = has("/sys/kernel/tracing/trace", "irq_handler_entry") || has("/sys/kernel/tracing/trace", "sched_switch");
		cat("/sys/kernel/tracing/trace", 16, "  ");
		wr("/sys/kernel/tracing/events/enable", "0");
		wr("/sys/kernel/tracing/free_buffer", "\n");
		cat("/sys/kernel/tracing/buffer_size_kb", 1, "  buffer_size_kb after free_buffer: ");
		mark("TRACE", ok);
	}
	mount("debugfs", "/sys/kernel/debug", "debugfs", 0);
	mark("DEBUGFS", openr("/sys/kernel/debug/gpio") >= 0);

	/* crng: a blocking /dev/random read runs the jitter loop; report how long it took */
	{
		static char up[64]; int fd = openr("/proc/uptime"); long m = sc(NR_read, fd, (long)up, 63, 0, 0); sc(NR_close, fd, 0, 0, 0, 0);
		if (m > 0) { up[m] = 0; out("  uptime before /dev/random: "); out(up); }
		fd = openr("/dev/random");
		n = fd >= 0 ? sc(NR_read, fd, (long)line, 1, 0, 0) : -1;
		sc(NR_close, fd, 0, 0, 0, 0);
		fd = openr("/proc/uptime"); m = sc(NR_read, fd, (long)up, 63, 0, 0); sc(NR_close, fd, 0, 0, 0, 0);
		if (m > 0) { up[m] = 0; out("  uptime after: "); out(up); }
		mark("CRNG", n == 1);
	}
	cat("/proc/meminfo", 2, "  ");
	cat("/proc/interrupts", 12, "  ");
	out("SMOKE-DONE\n");
	/* iter11: a deliberate panic through sysrq-c, last. The console must show the frames with symbols
	 * (sysrq_handle_crash+0x../0x.., KALLSYMS); run.py checks the text. On the board the same panic lands in
	 * the pstore dmesg record (flash-notes). Nothing runs after this: the kernel loops in panic. */
	out("SMOKE-PANIC: echo c > /proc/sysrq-trigger (expect a symbolized Call Trace, then the panic)\n");
	wr("/proc/sysrq-trigger", "c");
	out("SMOKE-PANIC: FAIL (still running after sysrq-c)\n");
	sc(NR_reboot, 0xfee1dead, 672274793, 0x4321fedc /* POWER_OFF */, 0, 0);
	for (;;) sc(NR_exit, 0, 0, 0, 0, 0);
}

__attribute__((naked, section(".text.start"))) void _start(void)
{
	asm volatile(".option push\n.option norelax\nla gp, __global_pointer$\n.option pop\n"
		     "call main\nli a7, 93\necall\n");
}
