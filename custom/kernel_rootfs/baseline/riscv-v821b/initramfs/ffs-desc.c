/*
 * ffs-desc MOUNTDIR: minimal FunctionFS user for the USB endpoint test (usb-test). No libc (raw rv32
 * syscalls, as wdt-ctl.c). Writes one vendor interface (class 0xFF, subclass 0xF0: the OCBM shape from
 * docs/userspace-spec.md) with two bulk endpoints (FS 64 B / HS 512 B) and one string to MOUNTDIR/ep0,
 * which makes the ffs.* function bindable, then reports every ep0 event. After ENABLE it asks the kernel
 * which hardware endpoints it got (FUNCTIONFS_ENDPOINT_DESC on ep1/ep2) and prints their addresses.
 * Every SETUP is stalled (no vendor requests are expected from a host that only enumerates).
 * Stays alive until killed; usb-test kills it when it reverts the gadget.
 *
 * iter3 version faulted on the board inside its path concatenation (store page fault in pathcat with a
 * bad destination); this version has no string building at all: the mount dir is opened once and ep0/
 * ep1/ep2 are opened relative to that directory fd (openat). Exercised under qemu-riscv32 user mode with
 * a FIFO feeding BIND/ENABLE/SETUP events (build.sh tools-smoke).
 */
typedef unsigned char u8;
typedef unsigned short u16;
typedef unsigned int u32;
typedef unsigned long size_t;

#define NR_ioctl 29
#define NR_openat 56
#define NR_close 57
#define NR_read 63
#define NR_write 64
#define AT_FDCWD (-100)
#define O_RDONLY 0
#define O_RDWR 2
#define O_DIRECTORY 0200000

/* include/uapi/linux/usb/functionfs.h */
#define FUNCTIONFS_STRINGS_MAGIC 2
#define FUNCTIONFS_DESCRIPTORS_MAGIC_V2 3
#define FUNCTIONFS_HAS_FS_DESC 1
#define FUNCTIONFS_HAS_HS_DESC 2
#define FUNCTIONFS_ENDPOINT_DESC 0x80096782u	/* _IOR('g', 130, struct usb_endpoint_descriptor[9]) */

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
	char b[16]; int i = 15; int neg = v < 0;
	b[i] = 0;
	if (neg) v = -v;
	if (v == 0) b[--i] = '0';
	while (v > 0) { b[--i] = '0' + v % 10; v /= 10; }
	if (neg) b[--i] = '-';
	out(b + i);
}
static void outhex2(u32 v)
{
	static const char hx[] = "0123456789abcdef";
	char b[5];
	b[0] = '0'; b[1] = 'x'; b[2] = hx[(v >> 4) & 15]; b[3] = hx[v & 15]; b[4] = 0;
	out(b);
}

struct __attribute__((packed)) descs {
	u32 magic, length, flags, fs_count, hs_count;
	u8 fs_intf[9], fs_in[7], fs_out[7];
	u8 hs_intf[9], hs_in[7], hs_out[7];
};
struct __attribute__((packed)) strs {
	u32 magic, length, str_count, lang_count;
	u16 lang;
	char s[16];
};

static const struct descs D = {
	FUNCTIONFS_DESCRIPTORS_MAGIC_V2, sizeof(struct descs), FUNCTIONFS_HAS_FS_DESC | FUNCTIONFS_HAS_HS_DESC, 3, 3,
	/* bLength 9, INTERFACE, number 0, alt 0, 2 eps, class 0xFF, subclass 0xF0, protocol 0, iInterface 1 */
	{ 9, 4, 0, 0, 2, 0xFF, 0xF0, 0x00, 1 },
	{ 7, 5, 0x81, 0x02, 64, 0, 0 },		/* bulk IN, FS 64 B */
	{ 7, 5, 0x01, 0x02, 64, 0, 0 },		/* bulk OUT */
	{ 9, 4, 0, 0, 2, 0xFF, 0xF0, 0x00, 1 },
	{ 7, 5, 0x81, 0x02, 0x00, 0x02, 0 },	/* bulk IN, HS 512 B */
	{ 7, 5, 0x01, 0x02, 0x00, 0x02, 0 },
};
static const struct strs S = { FUNCTIONFS_STRINGS_MAGIC, sizeof(struct strs), 1, 1, 0x0409, "C2Air OCBM test" };

static const char *evname(unsigned int t)
{
	switch (t) {
	case 0: return "BIND";
	case 1: return "UNBIND";
	case 2: return "ENABLE";
	case 3: return "DISABLE";
	case 4: return "SETUP";
	case 5: return "SUSPEND";
	case 6: return "RESUME";
	default: return "?";
	}
}

/* after ENABLE: which hardware endpoint did ep1 (IN) and ep2 (OUT) get */
static void report_eps(long dirfd)
{
	static const char *const leaf[2] = { "ep1", "ep2" };
	int i;
	for (i = 0; i < 2; i++) {
		u8 d[12];
		long fd, r, k;
		for (k = 0; k < 12; k++) d[k] = 0;
		fd = sc(NR_openat, dirfd, (long)leaf[i], O_RDWR, 0, 0);
		if (fd < 0) { out("  "); out(leaf[i]); out(": open error "); outdec(-fd); out("\n"); continue; }
		r = sc(NR_ioctl, fd, FUNCTIONFS_ENDPOINT_DESC, (long)d, 0, 0);
		out("  "); out(leaf[i]);
		if (r < 0) { out(": FUNCTIONFS_ENDPOINT_DESC error "); outdec(-r); out("\n"); }
		else {
			out(": hardware endpoint address "); outhex2(d[2]);
			out((d[2] & 0x80) ? " (IN ep" : " (OUT ep"); outdec(d[2] & 0x0f);
			out("), wMaxPacketSize "); outdec(d[4] | (d[5] << 8)); out("\n");
		}
		sc(NR_close, fd, 0, 0, 0, 0);
	}
}

int main(int argc, char **argv)
{
	long dirfd, fd, r;
	if (argc < 2) { out("usage: ffs-desc MOUNTDIR (a mounted functionfs)\n"); return 1; }
	dirfd = sc(NR_openat, AT_FDCWD, (long)argv[1], O_RDONLY | O_DIRECTORY, 0, 0);
	if (dirfd < 0) { out("ffs-desc: open dir "); out(argv[1]); out(" failed: "); outdec(-dirfd); out("\n"); return 2; }
	fd = sc(NR_openat, dirfd, (long)"ep0", O_RDWR, 0, 0);
	if (fd < 0) { out("ffs-desc: open ep0 failed: "); outdec(-fd); out("\n"); return 2; }
	r = sc(NR_write, fd, (long)&D, sizeof D, 0, 0);
	if (r != (long)sizeof D) { out("ffs-desc: descriptors write failed: "); outdec(r); out("\n"); return 3; }
	r = sc(NR_write, fd, (long)&S, sizeof S, 0, 0);
	if (r != (long)sizeof S) { out("ffs-desc: strings write failed: "); outdec(r); out("\n"); return 3; }
	out("ffs-desc: descriptors accepted (1 interface FF/F0, bulk IN + bulk OUT), function is bindable\n");
	for (;;) {
		u8 ev[12];
		r = sc(NR_read, fd, (long)ev, sizeof ev, 0, 0);
		if (r < (long)sizeof ev) { out("ffs-desc: ep0 read "); outdec(r); out(", exiting\n"); return 0; }
		out("ffs-desc: event "); out(evname(ev[8])); out("\n");
		if (ev[8] == 2)		/* ENABLE: the host configured us, endpoints are assigned */
			report_eps(dirfd);
		if (ev[8] == 4) {	/* SETUP: stall it (read a device-to-host request, write a host-to-device one) */
			u8 junk[8];
			if (ev[0] & 0x80) sc(NR_read, fd, (long)junk, 0, 0, 0);
			else sc(NR_write, fd, (long)junk, 0, 0, 0);
			out("  setup bRequest "); outhex2(ev[1]); out(" stalled\n");
		}
	}
}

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
