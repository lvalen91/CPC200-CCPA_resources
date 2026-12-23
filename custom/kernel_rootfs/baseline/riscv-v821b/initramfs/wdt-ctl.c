/*
 * wdt-ctl: /dev/watchdog through the WDIOC ioctls, no libc (raw rv32 syscalls, like qemu-smoke/init.c).
 * Built by build.sh into the initramfs (/sbin/wdt-ctl), ~2 KB static.
 *
 *   wdt-ctl info          open (this arms the watchdog), print identity/options/timeout/bootstatus/timeleft,
 *                         then the magic close ('V' + close) which stops it. A wrong register map shows as a
 *                         reboot about <timeout> s later.
 *   wdt-ctl feed N [T]    arm with timeout T (default 16), keep-alive every second for N seconds, magic close.
 *                         Staying up for N > T seconds proves the feed; no reboot afterwards proves the stop.
 *                         SIGHUP/SIGINT/SIGTERM (a dropped telnet session, Ctrl-C, kill) also end in the magic
 *                         close, so a lost link while feeding does not reboot the board; SIGKILL cannot be
 *                         caught: then the watchdog fires about T seconds later.
 *   wdt-ctl reset [T]     arm with timeout T, then exit WITHOUT the magic close: the core logs "watchdog did
 *                         not stop!" and the hardware must reset the board after T seconds. The reset test.
 *   wdt-ctl guard [T]     the field mode (/etc/watchdog.conf WDT_MODE=on, started by init): arm with T,
 *                         feed every second forever; HUP/INT/TERM -> magic close (the stop path). The
 *                         rootfs takes over by terminating this process first (one opener at a time).
 *   wdt-ctl disable       open and magic-close at once: stops a hardware timer nobody holds (EBUSY while
 *                         a guard/feed holds it: stop that process instead, wdt-test off does both).
 *
 * The timeout is bounded by the driver (sunxi_wdt: 16 s max, WDIOC_SETTIMEOUT rounds). CONFIG_WATCHDOG_NOWAYOUT
 * is off, so the magic close works. Exit code: 0 ok, 1 usage, 2 open failed, 3 ioctl failed.
 */
typedef unsigned int u32;
typedef unsigned long size_t;

#define NR_ioctl 29
#define NR_openat 56
#define NR_close 57
#define NR_write 64
#define NR_exit 93
#define NR_clock_nanosleep_time64 407	/* riscv32 is time64-only: no nanosleep(101) */
#define NR_rt_sigaction 134
#define SIGHUP 1
#define SIGINT 2
#define SIGTERM 15
#define AT_FDCWD (-100)
#define O_WRONLY 1
#define CLOCK_MONOTONIC 1

/* include/uapi/linux/watchdog.h */
struct watchdog_info { u32 options; u32 firmware_version; unsigned char identity[32]; };
#define WDIOC_GETSUPPORT	0x80285700u	/* _IOR('W', 0, struct watchdog_info) */
#define WDIOC_GETSTATUS		0x80045701u	/* _IOR('W', 1, int) */
#define WDIOC_GETBOOTSTATUS	0x80045702u	/* _IOR('W', 2, int) */
#define WDIOC_SETOPTIONS	0x80045704u	/* _IOR('W', 4, int) */
#define WDIOC_KEEPALIVE		0x80045705u	/* _IOR('W', 5, int) */
#define WDIOC_SETTIMEOUT	0xc0045706u	/* _IOWR('W', 6, int) */
#define WDIOC_GETTIMEOUT	0x80045707u	/* _IOR('W', 7, int) */
#define WDIOC_GETTIMELEFT	0x8004570au	/* _IOR('W', 10, int) */
#define WDIOS_DISABLECARD 1
#define WDIOS_ENABLECARD 2

struct ktimespec { long long tv_sec; long long tv_nsec; };

static long sc(long n, long a, long b, long c, long d, long e)
{
	register long a0 asm("a0") = a, a1 asm("a1") = b, a2 asm("a2") = c, a3 asm("a3") = d, a4 asm("a4") = e, a7 asm("a7") = n;
	asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a3), "r"(a4), "r"(a7) : "memory");
	return a0;
}
static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sc(NR_write, 1, (long)s, slen(s), 0, 0); }
static void outdec(long v)
{
	char b[16]; int i = 15; b[i] = 0; int neg = v < 0; if (neg) v = -v;
	if (v == 0) b[--i] = '0';
	while (v > 0) { b[--i] = '0' + v % 10; v /= 10; }
	if (neg) b[--i] = '-';
	out(b + i);
}
static void outhex(u32 v)
{
	char b[11] = "0x"; int i;
	for (i = 0; i < 8; i++) b[2 + i] = "0123456789abcdef"[(v >> (28 - 4 * i)) & 15];
	b[10] = 0; out(b);
}
static void sleep1(void)
{
	struct ktimespec t = { 1, 0 };
	sc(NR_clock_nanosleep_time64, CLOCK_MONOTONIC, 0, (long)&t, 0, 0);
}
static long atol_(const char *s) { long v = 0; while (*s >= '0' && *s <= '9') v = v * 10 + (*s++ - '0'); return v; }
static int streq(const char *a, const char *b) { while (*a && *a == *b) { a++; b++; } return *a == *b; }

static int fd;
static volatile int stop_feeding;

/* kernel sigaction (riscv: no sa_restorer; the vdso provides sigreturn) */
struct ksigaction { void (*handler)(int); unsigned long flags; void (*restorer)(void); unsigned long mask[2]; };
static void on_signal(int sig) { (void)sig; stop_feeding = 1; }
static void catch_signals(void)
{
	struct ksigaction sa = { on_signal, 0, 0, { 0, 0 } };
	sc(NR_rt_sigaction, SIGHUP, (long)&sa, 0, 8, 0);
	sc(NR_rt_sigaction, SIGINT, (long)&sa, 0, 8, 0);
	sc(NR_rt_sigaction, SIGTERM, (long)&sa, 0, 8, 0);
}
static int ioc(u32 req, void *arg, const char *name)
{
	long r = sc(NR_ioctl, fd, req, (long)arg, 0, 0);
	if (r < 0) { out("  "); out(name); out(": error "); outdec(-r); out("\n"); }
	return r;
}
static void magic_close(void)
{
	sc(NR_write, fd, (long)"V", 1, 0, 0);
	sc(NR_close, fd, 0, 0, 0, 0);
	out("wdt-ctl: magic close done (watchdog stopped if the driver honours it)\n");
}
static int getint(u32 req, const char *name)
{
	int v = -1;
	if (ioc(req, &v, name) < 0) return -1;
	out("  "); out(name); out(": "); outdec(v); out("\n");
	return v;
}

int main(int argc, char **argv)
{
	const char *dev = "/dev/watchdog";
	const char *mode;
	/* -d PATH: another device node (the QEMU user-mode smoke runs the code paths against a plain file) */
	if (argc > 2 && streq(argv[1], "-d")) { dev = argv[2]; argv += 2; argc -= 2; }
	mode = argc > 1 ? argv[1] : "";
	int timeout = argc > 3 ? atol_(argv[3]) : (streq(mode, "reset") && argc > 2 ? atol_(argv[2]) : 16);
	if (streq(mode, "guard") && argc > 2) timeout = atol_(argv[2]);
	if (!(streq(mode, "info") || streq(mode, "feed") || streq(mode, "reset") || streq(mode, "guard") || streq(mode, "disable"))) {
		out("usage: wdt-ctl [-d DEV] info | feed SECONDS [TIMEOUT] | reset [TIMEOUT] | guard [TIMEOUT] | disable\n");
		return 1;
	}
	fd = sc(NR_openat, AT_FDCWD, (long)dev, O_WRONLY, 0, 0);
	if (fd < 0) { out("wdt-ctl: open "); out(dev); out(" failed: "); outdec(-fd); out(-fd == 16 ? " (EBUSY: a guard or feed holds it)\n" : "\n"); return 2; }
	if (streq(mode, "disable")) { magic_close(); out("wdt-ctl: watchdog disabled (hardware stop path)\n"); return 0; }
	out("wdt-ctl: /dev/watchdog opened (the core starts the watchdog on open)\n");
	{
		struct watchdog_info wi = { 0 };
		if (ioc(WDIOC_GETSUPPORT, &wi, "WDIOC_GETSUPPORT") == 0) {
			wi.identity[31] = 0;
			out("  identity: "); out((const char *)wi.identity);
			out("  options: "); outhex(wi.options); out("  firmware: "); outdec(wi.firmware_version); out("\n");
		}
	}
	getint(WDIOC_GETBOOTSTATUS, "WDIOC_GETBOOTSTATUS (nonzero = last reset came from the watchdog, if the driver reports it)");
	getint(WDIOC_GETSTATUS, "WDIOC_GETSTATUS");
	if (!streq(mode, "info")) {
		int t = timeout;
		if (streq(mode, "guard") && t < 1) t = timeout = 16;
		ioc(WDIOC_SETTIMEOUT, &t, "WDIOC_SETTIMEOUT");
		out("  WDIOC_SETTIMEOUT asked "); outdec(timeout); out(" -> granted "); outdec(t); out("\n");
	}
	getint(WDIOC_GETTIMEOUT, "WDIOC_GETTIMEOUT");
	getint(WDIOC_GETTIMELEFT, "WDIOC_GETTIMELEFT (error 25 = ENOTTY: sunxi_wdt has no timeleft readback)");

	if (streq(mode, "info")) {
		magic_close();
		return 0;
	}
	if (streq(mode, "reset")) {
		sc(NR_close, fd, 0, 0, 0, 0);
		out("wdt-ctl: closed WITHOUT the magic character; dmesg should say \"watchdog did not stop!\" and the board must reset in ~");
		outdec(timeout); out(" s. No reset = the register map is wrong.\n");
		return 0;
	}
	{
		long n = streq(mode, "guard") ? -1 : (argc > 2 ? atol_(argv[2]) : 30), i;
		catch_signals();
		if (n < 0) {
			out("wdt-ctl: guard mode, feeding every 1 s until HUP/INT/TERM (timeout "); outdec(timeout); out(" s)\n");
			for (i = 0; !stop_feeding; i++) { sleep1(); if (ioc(WDIOC_KEEPALIVE, 0, "WDIOC_KEEPALIVE") < 0) break; }
			out("wdt-ctl: guard stopping, magic close\n"); magic_close(); return 0;
		}
		out("wdt-ctl: feeding every 1 s for "); outdec(n); out(" s (timeout "); outdec(timeout); out(" s); HUP/INT/TERM end with the magic close ...\n");
		for (i = 0; i < n; i++) {
			sleep1();
			if (stop_feeding) { out("wdt-ctl: signal received, stopping the watchdog\n"); break; }
			if (ioc(WDIOC_KEEPALIVE, 0, "WDIOC_KEEPALIVE") < 0) break;
			if ((i + 1) % 5 == 0) { out("  fed "); outdec(i + 1); out(" s\n"); }
		}
		out("wdt-ctl: still alive after "); outdec(i); out(" s");
		out(i > timeout ? " (> timeout: the feed works)\n" : " (not longer than the timeout: inconclusive)\n");
		magic_close();
		return 0;
	}
}

/* entry: argc/argv from the initial stack, no libc */
/*
 * Entry without a C runtime. Two things crt0 would do that matter here: set the global pointer (Linux on
 * RISC-V does not zero the registers at execve, so gp arrives holding the PARENT's gp, BusyBox's ~0x9dxxx,
 * and every gp-relative access to a static then faults in the parent's address space: the iter5 wdt-ctl and
 * the iter3 ffs-desc segfaults at 0x9d1bf/0x9d238), and align the stack. norelax keeps the assembler from
 * turning the la into a gp-relative add before gp exists.
 */
void _start(void) __attribute__((naked, noreturn));
void _start(void)
{
	asm volatile(
		".option push\n"
		".option norelax\n"
		"la gp, __global_pointer$\n"
		".option pop\n"
		"lw a0, 0(sp)\n"
		"addi a1, sp, 4\n"
		"andi sp, sp, -16\n"
		"call main\n"
		"li a7, 93\n"
		"ecall\n");
}
