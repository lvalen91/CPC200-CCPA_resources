/*
 * bt-attach: the AIC8800D80 BT core on a UART (H4), no libc (raw rv32 syscalls, like wdt-ctl.c).
 * Built by build.sh into the initramfs (/sbin/bt-attach), a few KB static. radio-up uses it; bt-test too.
 *
 *   bt-attach [-d DEV] [-b BAUD] [-f 0|1] [-r N] [-i MS] [-a XX:XX:XX:XX:XX:XX] [-D [-p PIDFILE]] [-t SECS]
 *       1. raw termios at BAUD (default /dev/ttyS1, 500000, flow control on: the bsp patch-table values the
 *          firmware was configured with, hardware.md 4) and a raw HCI_Reset (01 03 0c 00) on the port, up to
 *          N tries (default 20) with MS (default 500) of listening each: the core is ready when it answers
 *          04 0e 04 xx 03 0c 00. Right after the bsp loaded the BT firmware over SDIO the first tries can go
 *          unanswered; without firmware (bsp not loaded, chip unpowered) every try does.
 *       2. with -a: the AIC vendor command HCI_VSC_WRITE_BD_ADDR (0xfc70, 6 bytes, little-endian; the
 *          vendor libbt hw_config_set_bdaddr(), hardware.md 4) BEFORE the stack attaches, so the kernel's
 *          Read_BD_ADDR at HCIDEVUP already sees it; then a raw Read_BD_ADDR confirms it.
 *       3. TIOCSETD N_HCI, HCIUARTSETPROTO H4, HCIUARTGETDEVICE, HCIDEVUP on a raw HCI socket (the kernel's
 *          own init sequence runs: HCI_Reset, versions, features, BD address).
 *       4. holds the fd (the attach lives exactly as long as it): in the foreground, or with -D as a
 *          detached holder (pid in PIDFILE, default /tmp/bt-attach.pid); -t SECS holds that long (a test).
 *          Every way out (SIGTERM/SIGINT/SIGHUP to the holder, the end of -t) first does HCIDEVDOWN through
 *          the raw socket and only then closes the port (iteration 14): with the line discipline live the
 *          kernel's HCI_Reset of HCI_QUIRK_RESET_ON_CLOSE goes out and is answered, and hci_unregister_dev
 *          then finds the device down. Closing the port with hci0 still up (iter13's `-t 0`, or a plain
 *          kill of the holder) makes hci_dev_close_sync send that reset after hci_uart_tty_close cleared
 *          PROTO_READY and hci_unregister_dev disabled cmd_work: it can never leave, "Bluetooth: hci0:
 *          Opcode 0x0c03 failed: -110" after the 2 s command timeout (or -4 with a signal pending, iter12).
 *   bt-attach down|up [N]     HCIDEVDOWN / HCIDEVUP on hciN (default 0) through the raw socket: the clean
 *                             "hci down" before the holder is terminated (radio-down), no BlueZ needed.
 *   bt-attach --selftest      the reply parser and the address formatting on canned bytes (tools-smoke).
 * Exit: 0 ok, 1 usage, 2 open/termios, 3 no HCI_Reset reply, 4 BD address command refused or not taken,
 * 5 line discipline / HCIDEVUP failed (the port is closed again: the caller may retry from step 1).
 */
typedef unsigned int u32;
typedef unsigned short u16;
typedef unsigned char u8;
typedef unsigned long size_t;

#define NR_ioctl 29
#define NR_openat 56
#define NR_close 57
#define NR_read 63
#define NR_write 64
#define NR_signalfd4 74
#define NR_exit 93
#define NR_rt_sigprocmask 135
#define NR_setsid 157
#define NR_getpid 172
#define NR_socket 198
#define NR_clone 220
#define NR_clock_nanosleep_time64 407
#define NR_ppoll_time64 414
#define AT_FDCWD (-100)
#define O_RDWR 2
#define O_CREAT 0100
#define O_TRUNC 01000
#define O_NOCTTY 0400
#define O_NONBLOCK 04000
#define CLOCK_MONOTONIC 1
#define SIGHUP 1
#define SIGINT 2
#define SIGTERM 15
#define SIGCHLD 17
#define SIG_BLOCK 0
#define SIG_UNBLOCK 1
#define EINTR 4
#define EALREADY 114

/* asm-generic/termbits.h */
#define NCCS 19
struct ktermios { u32 c_iflag, c_oflag, c_cflag, c_lflag; u8 c_line; u8 c_cc[NCCS]; };
#define TCGETS 0x5401
#define TCSETSF 0x5404
#define TIOCSETD 0x5423
#define CS8 0x30
#define CREAD 0x80
#define CLOCAL 0x800
#define CRTSCTS 0x80000000u
#define VTIME 5
#define VMIN 6
/* drivers/bluetooth/hci_uart.h, include/net/bluetooth/hci_sock.h */
#define N_HCI 15
#define HCI_UART_H4 0
#define HCIUARTSETPROTO 0x400455c8u	/* _IOW('U', 200, int) */
#define HCIUARTGETDEVICE 0x800455cau	/* _IOR('U', 202, int) */
#define HCIDEVUP 0x400448c9u		/* _IOW('H', 201, int) */
#define HCIDEVDOWN 0x400448cau		/* _IOW('H', 202, int) */
#define AF_BLUETOOTH 31
#define SOCK_RAW 3
#define BTPROTO_HCI 1

struct ktimespec { long long tv_sec; long long tv_nsec; };
struct pollfd { int fd; short events; short revents; };
#define POLLIN 1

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
static void outhex2(u8 v) { char b[3]; b[0] = "0123456789abcdef"[v >> 4]; b[1] = "0123456789abcdef"[v & 15]; b[2] = 0; out(b); }
static void outbytes(const u8 *p, int n) { int i; for (i = 0; i < n; i++) { outhex2(p[i]); out(i + 1 < n ? " " : ""); } }
static void outmac(const u8 *m) { int i; for (i = 0; i < 6; i++) { outhex2(m[i]); if (i < 5) out(":"); } }
static long atol_(const char *s) { long v = 0; while (*s >= '0' && *s <= '9') v = v * 10 + (*s++ - '0'); return v; }
static int streq(const char *a, const char *b) { while (*a && *a == *b) { a++; b++; } return *a == *b; }
static void msleep_(long ms)
{
	struct ktimespec t = { ms / 1000, (ms % 1000) * 1000000LL };
	sc(NR_clock_nanosleep_time64, CLOCK_MONOTONIC, 0, (long)&t, 0, 0);
}
static int hexval(char c)
{
	if (c >= '0' && c <= '9') return c - '0';
	if (c >= 'a' && c <= 'f') return c - 'a' + 10;
	if (c >= 'A' && c <= 'F') return c - 'A' + 10;
	return -1;
}
/* "xx:xx:xx:xx:xx:xx" -> 6 bytes, display order; 0 on a malformed string */
static int parse_mac(const char *s, u8 *m)
{
	int i;
	for (i = 0; i < 6; i++) {
		int h = hexval(s[3 * i]), l = hexval(s[3 * i + 1]);
		if (h < 0 || l < 0) return 0;
		if (i < 5 && s[3 * i + 2] != ':') return 0;
		m[i] = (u8)(h << 4 | l);
	}
	return s[17] == 0;
}

/* the H4 bytes of a Command Complete for opcode (ogf << 10 | ocf): 04 0e LEN ncmd OCF OGF status ... */
static int find_cc(const u8 *buf, int len, u16 opcode, int *status, const u8 **params, int *plen)
{
	int i;
	for (i = 0; i + 7 <= len; i++) {
		if (buf[i] == 0x04 && buf[i + 1] == 0x0e && buf[i + 2] >= 4 &&
		    buf[i + 4] == (opcode & 0xff) && buf[i + 5] == (opcode >> 8) && i + 3 + buf[i + 2] <= len) {
			*status = buf[i + 6];
			if (params) { *params = buf + i + 7; *plen = buf[i + 2] - 4; }
			return 1;
		}
	}
	return 0;
}

static int fd = -1;
static u8 rx[512];

/* send one HCI command, collect the port's bytes for ms, look for its Command Complete; 1 = found */
static int hci_cmd(u16 opcode, const u8 *param, int plen, long ms, int *status, const u8 **rparams, int *rlen, int verbose)
{
	u8 cmd[4 + 16]; int n = 0, i; long t = 0;
	struct pollfd pf = { fd, POLLIN, 0 };
	cmd[0] = 0x01; cmd[1] = opcode & 0xff; cmd[2] = opcode >> 8; cmd[3] = (u8)plen;
	for (i = 0; i < plen; i++) cmd[4 + i] = param[i];
	/* drain what the core sent on its own (e.g. a previous try's late reply) */
	while (sc(NR_read, fd, (long)rx, sizeof(rx), 0, 0) > 0) ;
	if (sc(NR_write, fd, (long)cmd, 4 + plen, 0, 0) != 4 + plen) return 0;
	while (t < ms) {
		struct ktimespec ts = { 0, 50 * 1000000LL };
		long r = sc(NR_ppoll_time64, (long)&pf, 1, (long)&ts, 0, 8);
		t += 50;
		if (r > 0) {
			r = sc(NR_read, fd, (long)(rx + n), sizeof(rx) - n, 0, 0);
			if (r > 0) n += r;
			if (find_cc(rx, n, opcode, status, rparams, rlen)) {
				if (verbose) { out("  reply: "); outbytes(rx, n < 16 ? n : 16); out(n > 16 ? " ...\n" : "\n"); }
				return 1;
			}
			if (n >= (int)sizeof(rx) - 64) n = 0;
		}
	}
	if (verbose && n) { out("  other bytes: "); outbytes(rx, n < 16 ? n : 16); out("\n"); }
	return 0;
}

static int hci_sock_ioctl(u32 req, int dev)
{
	long s = sc(NR_socket, AF_BLUETOOTH, SOCK_RAW, BTPROTO_HCI, 0, 0), r;
	if (s < 0) { out("bt-attach: AF_BLUETOOTH socket: error "); outdec(-s); out("\n"); return -1; }
	r = sc(NR_ioctl, s, req, dev, 0, 0);
	sc(NR_close, s, 0, 0, 0, 0);
	return r;
}

/* the clean detach: hci down first (the kernel's reset-on-close is sent and answered while the line
 * discipline is live), then the port; see the header */
static void detach(int id)
{
	if (id >= 0) hci_sock_ioctl(HCIDEVDOWN, id);
	sc(NR_close, fd, 0, 0, 0, 0);
}

/* block SIGTERM/SIGINT/SIGHUP and read them from a signalfd: the holder sleeps until one arrives and then
 * detaches cleanly instead of dying with hci0 up. Returns the signal number; without signalfd (not this
 * kernel) the signals stay unblocked and their default action ends the process as in iteration 13. */
static int wait_for_signal(void)
{
	unsigned long long mask = (1ULL << (SIGTERM - 1)) | (1ULL << (SIGINT - 1)) | (1ULL << (SIGHUP - 1));
	unsigned char si[128];	/* struct signalfd_siginfo: ssi_signo is the first u32 */
	long sfd, r;
	sc(NR_rt_sigprocmask, SIG_BLOCK, (long)&mask, 0, 8, 0);
	sfd = sc(NR_signalfd4, -1, (long)&mask, 8, 0, 0);
	if (sfd < 0) {
		sc(NR_rt_sigprocmask, SIG_UNBLOCK, (long)&mask, 0, 8, 0);
		for (;;) sc(NR_ppoll_time64, 0, 0, 0, 0, 8);
	}
	for (;;) {
		r = sc(NR_read, sfd, (long)si, sizeof(si), 0, 0);
		if (r >= 4) return si[0] | si[1] << 8 | si[2] << 16 | si[3] << 24;
		if (r < 0 && r != -EINTR) return 0;
	}
}

static int selftest(void)
{
	static const u8 canned[] = { 0x04, 0xff, 0x01, 0x00, 0x04, 0x0e, 0x04, 0x05, 0x03, 0x0c, 0x00 };
	static const u8 bd[] = { 0x04, 0x0e, 0x0a, 0x01, 0x09, 0x10, 0x00, 0x66, 0x55, 0x44, 0x33, 0x22, 0x02 };
	u8 m[6]; int st = -1, pl = 0; const u8 *p; int i;
	if (!find_cc(canned, sizeof(canned), 0x0c03, &st, 0, 0) || st != 0) { out("selftest: HCI_Reset parse FAIL\n"); return 1; }
	if (find_cc(canned, 6, 0x0c03, &st, 0, 0)) { out("selftest: truncated reply must not match FAIL\n"); return 1; }
	if (!find_cc(bd, sizeof(bd), 0x1009, &st, &p, &pl) || st != 0 || pl != 6) { out("selftest: Read_BD_ADDR parse FAIL\n"); return 1; }
	for (i = 0; i < 6; i++) m[i] = p[5 - i];
	out("selftest: HCI_Reset reply parsed (credits "); outdec(canned[7]); out("), Read_BD_ADDR -> "); outmac(m);
	if (!parse_mac("02:22:33:44:55:66", m) || m[0] != 0x02 || m[5] != 0x66 || parse_mac("02:22:33:44:55", m) || parse_mac("0g:22:33:44:55:66", m)) { out(" parse_mac FAIL\n"); return 1; }
	out(", parse_mac ok: PASS\n");
	return 0;
}

static void usage(void)
{
	out("usage: bt-attach [-d DEV] [-b BAUD] [-f 0|1] [-r N] [-i MS] [-a XX:XX:XX:XX:XX:XX] [-D [-p PIDFILE]] [-t SECS]\n"
	    "       bt-attach down|up [N]   bt-attach --selftest\n"
	    "defaults: /dev/ttyS1 500000 flow=1 20 tries x 500 ms; exit 0 ok, 1 usage, 2 open, 3 no HCI_Reset reply, 4 bdaddr, 5 attach\n"
	    "the holder (-D, or the foreground) detaches on SIGTERM/SIGINT/SIGHUP, -t after SECS: hci down first, then the port\n");
}

int main(int argc, char **argv)
{
	const char *dev = "/dev/ttyS1", *pidfile = "/tmp/bt-attach.pid";
	long baud = 500000, tries = 20, ms = 500, hold = -1;
	int flow = 1, daemon = 0, have_bd = 0, i, st = 0, id = -1;
	u8 bd[6]; u32 bcode;
	struct ktermios t;

	for (i = 1; i < argc; i++) {
		const char *a = argv[i];
		if (streq(a, "--selftest")) return selftest();
		if (streq(a, "-h") || streq(a, "--help")) { usage(); return 0; }
		if (streq(a, "down") || streq(a, "up")) {
			int d = (i + 1 < argc) ? (int)atol_(argv[i + 1]) : 0;
			long r = hci_sock_ioctl(streq(a, "down") ? HCIDEVDOWN : HCIDEVUP, d);
			if (r < 0 && -r != EALREADY) { out("bt-attach: hci"); outdec(d); out(" "); out(a); out(": error "); outdec(-r); out("\n"); return 5; }
			out("bt-attach: hci"); outdec(d); out(" "); out(a); out(r == -EALREADY ? " (already)\n" : "\n");
			return 0;
		}
		if (streq(a, "-D")) { daemon = 1; continue; }
		if (i + 1 >= argc) { usage(); return 1; }
		if (streq(a, "-d")) dev = argv[++i];
		else if (streq(a, "-b")) baud = atol_(argv[++i]);
		else if (streq(a, "-f")) flow = (int)atol_(argv[++i]);
		else if (streq(a, "-r")) tries = atol_(argv[++i]);
		else if (streq(a, "-i")) ms = atol_(argv[++i]);
		else if (streq(a, "-p")) pidfile = argv[++i];
		else if (streq(a, "-t")) hold = atol_(argv[++i]);
		else if (streq(a, "-a")) { if (!parse_mac(argv[++i], bd) || (bd[0] & 1)) { out("bt-attach: -a wants a unicast xx:xx:xx:xx:xx:xx\n"); return 1; } have_bd = 1; }
		else { usage(); return 1; }
	}
	switch (baud) {	/* asm-generic/termbits.h Bxxx codes */
	case 115200: bcode = 0x1002; break; case 230400: bcode = 0x1003; break; case 460800: bcode = 0x1004; break;
	case 500000: bcode = 0x1005; break; case 921600: bcode = 0x1007; break; case 1000000: bcode = 0x1008; break;
	case 1500000: bcode = 0x100a; break; case 2000000: bcode = 0x100b; break; case 3000000: bcode = 0x100d; break;
	default: out("bt-attach: unsupported baud\n"); return 1;
	}
	if (tries < 1) tries = 1;

	fd = sc(NR_openat, AT_FDCWD, (long)dev, O_RDWR | O_NOCTTY | O_NONBLOCK, 0, 0);
	if (fd < 0) { out("bt-attach: open "); out(dev); out(": error "); outdec(-fd); out("\n"); return 2; }
	if (sc(NR_ioctl, fd, TCGETS, (long)&t, 0, 0) < 0) { out("bt-attach: TCGETS failed (not a tty?)\n"); return 2; }
	t.c_iflag = 0; t.c_oflag = 0; t.c_lflag = 0;
	t.c_cflag = bcode | CS8 | CREAD | CLOCAL | (flow ? CRTSCTS : 0);
	for (i = 0; i < NCCS; i++) t.c_cc[i] = 0;
	t.c_cc[VMIN] = 0; t.c_cc[VTIME] = 0;
	if (sc(NR_ioctl, fd, TCSETSF, (long)&t, 0, 0) < 0) { out("bt-attach: TCSETSF failed\n"); return 2; }
	out("bt-attach: "); out(dev); out(" "); outdec(baud); out(" 8N1 flow="); outdec(flow); out("\n");

	/* 1. the core answers HCI_Reset */
	for (i = 1; i <= tries; i++) {
		if (hci_cmd(0x0c03, 0, 0, ms, &st, 0, 0, i == tries) && st == 0) break;
	}
	if (i > tries) {
		out("bt-attach: no HCI_Reset reply in "); outdec(tries); out(" x "); outdec(ms);
		out(" ms (no firmware on the BT core: radio-up loads it through the bsp; or baud/flow)\n");
		sc(NR_close, fd, 0, 0, 0, 0); return 3;
	}
	out("bt-attach: HCI_Reset answered on try "); outdec(i); out(" ("); outdec(i * ms); out(" ms budget)\n");

	/* 2. the BD address, vendor command before the stack reads it */
	if (have_bd) {
		u8 p[6]; const u8 *rp; int rl;
		for (i = 0; i < 6; i++) p[i] = bd[5 - i];	/* little-endian on the wire, as the vendor libbt */
		if (!hci_cmd(0xfc70, p, 6, ms, &st, 0, 0, 1) || st != 0) {
			out("bt-attach: HCI_VSC_WRITE_BD_ADDR (0xfc70) "); out(st ? "status " : "no reply"); if (st) outdec(st); out("\n");
			sc(NR_close, fd, 0, 0, 0, 0); return 4;
		}
		if (hci_cmd(0x1009, 0, 0, ms, &st, &rp, &rl, 0) && st == 0 && rl >= 6) {
			u8 got[6]; int same = 1;
			for (i = 0; i < 6; i++) { got[i] = rp[5 - i]; if (got[i] != bd[i]) same = 0; }
			out("bt-attach: BD address "); outmac(bd); out(same ? " set and read back\n" : " set, but Read_BD_ADDR says ");
			if (!same) { outmac(got); out("\n"); sc(NR_close, fd, 0, 0, 0, 0); return 4; }
		} else {
			out("bt-attach: BD address "); outmac(bd); out(" accepted (Read_BD_ADDR not answered)\n");
		}
	}

	/* 3. line discipline, protocol, device up */
	i = N_HCI;
	if (sc(NR_ioctl, fd, TIOCSETD, (long)&i, 0, 0) < 0) { out("bt-attach: TIOCSETD N_HCI failed (CONFIG_BT_HCIUART?)\n"); sc(NR_close, fd, 0, 0, 0, 0); return 5; }
	if ((st = sc(NR_ioctl, fd, HCIUARTSETPROTO, HCI_UART_H4, 0, 0)) < 0) { out("bt-attach: HCIUARTSETPROTO H4: error "); outdec(-st); out("\n"); sc(NR_close, fd, 0, 0, 0, 0); return 5; }
	id = sc(NR_ioctl, fd, HCIUARTGETDEVICE, 0, 0, 0);	/* hci_ldisc returns the index as the ioctl's return value */
	if (id < 0) { out("bt-attach: HCIUARTGETDEVICE: error "); outdec(-id); out(" (assuming hci0)\n"); id = 0; }
	st = hci_sock_ioctl(HCIDEVUP, id);
	if (st < 0 && -st != EALREADY) {
		out("bt-attach: HCIDEVUP hci"); outdec(id); out(": error "); outdec(-st); out(" (110 = the core did not answer the kernel's init)\n");
		sc(NR_close, fd, 0, 0, 0, 0); return 5;
	}
	out("bt-attach: attached as hci"); outdec(id); out(", up\n");

	/* 4. hold, then the clean detach (hci down before the port closes, see the header) */
	if (hold >= 0) { msleep_(hold * 1000); out("bt-attach: -t over: hci"); outdec(id); out(" down, port closed\n"); detach(id); return 0; }
	if (daemon) {
		long pid = sc(NR_clone, SIGCHLD, 0, 0, 0, 0);
		if (pid < 0) { out("bt-attach: clone failed, holding in the foreground\n"); }
		else if (pid > 0) {
			out("bt-attach: holder pid "); outdec(pid); out(" ("); out(pidfile); out("); SIGTERM detaches it (hci down, then the port)\n");
			return 0;
		} else {
			long pf;
			sc(NR_setsid, 0, 0, 0, 0, 0);
			pf = sc(NR_openat, AT_FDCWD, (long)pidfile, O_RDWR | O_CREAT | O_TRUNC, 0644, 0);
			if (pf >= 0) { char b[16]; int k = 15; long p = sc(NR_getpid, 0, 0, 0, 0, 0); b[k] = 0; b[--k] = '\n'; do { b[--k] = '0' + p % 10; p /= 10; } while (p); sc(NR_write, pf, (long)(b + k), 15 - k, 0, 0); sc(NR_close, pf, 0, 0, 0, 0); }
			for (i = 0; i < 3; i++) sc(NR_close, i, 0, 0, 0, 0);
			wait_for_signal();
			detach(id);
			return 0;
		}
	}
	st = wait_for_signal();
	out("bt-attach: signal "); outdec(st); out(": hci"); outdec(id); out(" down, port closed\n");
	detach(id);
	return 0;
}

/*
 * Linux on RISC-V does not zero the general registers at execve: gp arrives holding the parent's global
 * pointer and every gp-relative access to a static then faults (the iter3 ffs-desc / iter5 wdt-ctl bug).
 * crt0's first job, done here by hand: .option norelax so the la is not relaxed against gp itself.
 */
void _start(void) __attribute__((naked, noreturn));
void _start(void)
{
	asm volatile(
		".option push\n.option norelax\nla gp, __global_pointer$\n.option pop\n"
		"lw a0, 0(sp)\naddi a1, sp, 4\nandi sp, sp, -16\ncall main\nli a7, 93\necall\n");
}
