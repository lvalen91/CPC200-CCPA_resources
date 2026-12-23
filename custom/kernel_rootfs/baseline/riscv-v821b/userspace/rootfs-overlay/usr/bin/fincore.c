/*
 * fincore FILE...: how many 4 KiB pages of each file are in the page cache right now (a read-only mapping
 * polled with mincore(2); the mapping itself faults nothing in), one line per file:
 *     <resident> <total> <path>          total = ceil(size / 4096)
 * For meminfo-diff: the page-cache pages of the test rootfs (busybox, modules, firmware, tools; jffs2 since
 * iteration 19, squashfs before) that are decompressed in RAM. No libc (the initramfs tool recipe of build.sh: rv32imafdc, raw ecalls, gp set in
 * _start as in wdt-ctl.c). Exit 0; 1 when a file could not be opened or mapped (its line says so).
 */
typedef unsigned long size_t;
#define NR_openat 56
#define NR_close 57
#define NR_write 64
#define NR_munmap 215
#define NR_mmap2 222
#define NR_mincore 232
#define NR_statx 291
#define AT_FDCWD (-100L)
#define AT_EMPTY_PATH 0x1000
#define STATX_SIZE 0x200
#define PROT_READ 1
#define MAP_PRIVATE 2
#define PAGE 4096UL
#define MAXPAGES 65536UL		/* 256 MiB per file is plenty here */

static unsigned char vec[MAXPAGES];

static long sc(long n, long a, long b, long c, long d, long e, long f)
{
	register long a0 asm("a0") = a, a1 asm("a1") = b, a2 asm("a2") = c, a3 asm("a3") = d, a4 asm("a4") = e,
		      a5 asm("a5") = f, a7 asm("a7") = n;
	asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a3), "r"(a4), "r"(a5), "r"(a7) : "memory");
	return a0;
}
static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sc(NR_write, 1, (long)s, slen(s), 0, 0, 0); }
static void outdec(unsigned long v)
{
	char b[16]; int i = 15; b[i] = 0;
	if (v == 0) b[--i] = '0';
	while (v > 0) { b[--i] = '0' + v % 10; v /= 10; }
	out(b + i);
}

static int one(const char *path)
{
	unsigned char stx[256] __attribute__((aligned(8)));
	unsigned long long size;
	unsigned long pages, len, i, res = 0;
	long fd, map;

	fd = sc(NR_openat, AT_FDCWD, (long)path, 0, 0, 0, 0);
	if (fd < 0) { out("? ? "); out(path); out(" (open failed)\n"); return 1; }
	if (sc(NR_statx, fd, (long)"", AT_EMPTY_PATH, STATX_SIZE, (long)stx, 0) < 0) {
		sc(NR_close, fd, 0, 0, 0, 0, 0); out("? ? "); out(path); out(" (statx failed)\n"); return 1;
	}
	size = *(unsigned long long *)(stx + 40);		/* stx_size */
	pages = (unsigned long)((size + PAGE - 1) / PAGE);
	if (pages == 0) { sc(NR_close, fd, 0, 0, 0, 0, 0); out("0 0 "); out(path); out("\n"); return 0; }
	if (pages > MAXPAGES) pages = MAXPAGES;
	len = pages * PAGE;
	map = sc(NR_mmap2, 0, (long)len, PROT_READ, MAP_PRIVATE, fd, 0);
	if ((unsigned long)map >= (unsigned long)-4096L) {
		sc(NR_close, fd, 0, 0, 0, 0, 0); out("? "); outdec(pages); out(" "); out(path); out(" (mmap failed)\n"); return 1;
	}
	if (sc(NR_mincore, map, (long)len, (long)vec, 0, 0, 0) == 0)
		for (i = 0; i < pages; i++) res += vec[i] & 1;
	sc(NR_munmap, map, (long)len, 0, 0, 0, 0);
	sc(NR_close, fd, 0, 0, 0, 0, 0);
	outdec(res); out(" "); outdec(pages); out(" "); out(path); out("\n");
	return 0;
}

int main(int argc, char **argv)
{
	int i, rc = 0;
	if (argc < 2) { out("usage: fincore FILE...  (pages of each file in the page cache: resident total path)\n"); return 1; }
	for (i = 1; i < argc; i++)
		rc |= one(argv[i]);
	return rc;
}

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
