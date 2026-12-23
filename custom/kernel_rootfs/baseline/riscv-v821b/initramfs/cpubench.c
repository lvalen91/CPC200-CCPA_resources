/*
 * cpubench [MILLIONS]: estimate the core clock without a PMU, with the cycles per iteration known by
 * construction. Timing: the RISC-V `time` CSR (rdtime, the 40 MHz timebase; `cycle` is not readable from
 * user space here). Three loops, MILLIONS x 1,000,000 iterations each (default 20, max 60):
 *   A  64 dependent `add` (each needs the previous result: 1 cycle each on any in-order or out-of-order
 *      core with forwarding) + addi + bnez: 64 cycles of ALU work per iteration, the branch amortised to
 *      ~2-5 %. MHz = 64 x iterations/us, the number to believe (uncertainty: the branch, +2-5 %; a core
 *      that cannot sustain one dependent add per cycle would read LOW, never high).
 *   B  the iter7 loop (addi + bnez only): shows the taken-branch cost in cycles once A gave the clock.
 *   C  64 dependent loads `lw a0, 0(a0)` from a self-pointing word in L1: load-use latency in cycles
 *      (typically 2-3 on Andes A25/N25 class cores, UNVERIFIED for this one).
 * iter7 live: loop B ran 190 iterations/us, which is 380 MHz at 2 cycles or 950 MHz at 5 cycles; A settles
 * it. No libc; gp set in _start as in wdt-ctl.c; 32-bit arithmetic only (no libgcc).
 */
typedef unsigned long size_t;
#define NR_write 64

static long sc(long n, long a, long b, long c)
{
	register long a0 asm("a0") = a, a1 asm("a1") = b, a2 asm("a2") = c, a7 asm("a7") = n;
	asm volatile("ecall" : "+r"(a0) : "r"(a1), "r"(a2), "r"(a7) : "memory");
	return a0;
}
static size_t slen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sc(NR_write, 1, (long)s, slen(s)); }
static void outdec(unsigned long v)
{
	char b[16]; int i = 15; b[i] = 0;
	if (v == 0) b[--i] = '0';
	while (v > 0) { b[--i] = '0' + v % 10; v /= 10; }
	out(b + i);
}
static void outfix1(unsigned long tenths)	/* 1234 -> "123.4" */
{
	outdec(tenths / 10); out("."); outdec(tenths % 10);
}
static unsigned long long rdtime(void)
{
	unsigned long lo, hi, hi2;
	do {
		asm volatile("rdtimeh %0" : "=r"(hi));
		asm volatile("rdtime %0" : "=r"(lo));
		asm volatile("rdtimeh %0" : "=r"(hi2));
	} while (hi != hi2);
	return ((unsigned long long)hi << 32) | lo;
}
static unsigned long atol_(const char *s) { unsigned long v = 0; while (*s >= '0' && *s <= '9') v = v * 10 + (*s++ - '0'); return v; }
/* (num / den) in tenths, rounded, without 32-bit overflow: shift both down until num*10 fits */
static unsigned long ratio10(unsigned long num, unsigned long den)
{
	while (num > 400000000UL) { num >>= 1; den >>= 1; }
	if (!den) den = 1;
	return (num * 10 + den / 2) / den;
}

#define ADD8 "add %0, %0, %1\n add %0, %0, %1\n add %0, %0, %1\n add %0, %0, %1\n add %0, %0, %1\n add %0, %0, %1\n add %0, %0, %1\n add %0, %0, %1\n"
#define LD8 "lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n lw %0, 0(%0)\n"

static unsigned long loop_a(unsigned long iters)	/* 64 dependent adds per iteration */
{
	unsigned long acc = 1, n = iters, k = 1;
	asm volatile("1:\n" ADD8 ADD8 ADD8 ADD8 ADD8 ADD8 ADD8 ADD8 "addi %2, %2, -1\n bnez %2, 1b\n"
		     : "+r"(acc), "+r"(k), "+r"(n));
	return acc;
}
static void loop_b(unsigned long iters)	/* addi + bnez */
{
	unsigned long n = iters;
	asm volatile("1:\n addi %0, %0, -1\n bnez %0, 1b\n" : "+r"(n));
}
static unsigned long loop_c(unsigned long iters)	/* 64 dependent loads, self-pointing word */
{
	static unsigned long cell __attribute__((aligned(64)));
	unsigned long p = (unsigned long)&cell, n = iters;
	cell = p;
	asm volatile("1:\n" LD8 LD8 LD8 LD8 LD8 LD8 LD8 LD8 "addi %1, %1, -1\n bnez %1, 1b\n"
		     : "+r"(p), "+r"(n) : : "memory");
	return p;
}
/* ticks: 40 MHz timebase. ops: operations per iteration whose cycle count is known (0: unknown) */
static void report(const char *name, unsigned long iters, unsigned long ticks, unsigned long ops)
{
	unsigned long us = ticks / 40;
	out(name); out(": "); outdec(iters); out(" iterations in "); outdec(us); out(" us = ");
	outfix1(ratio10(iters, us)); out(" iterations/us");
	if (ops) { out(" -> "); outfix1(ratio10(iters * ops, us)); out(" MHz at "); outdec(ops); out(" cycles/iteration"); }
	out("\n");
}

int main(int argc, char **argv)
{
	unsigned long m = argc > 1 ? atol_(argv[1]) : 20, iters, tA, tB, tC, sink;
	unsigned long long t0, t1;
	if (!m) { out("usage: cpubench [MILLIONS of loop iterations per test, default 20, max 60]\n"); return 1; }
	if (m > 60) m = 60;		/* iters * 64 must fit in 32 bits */
	iters = m * 1000000UL;
	out("cpubench: 40 MHz timebase; A = 64 dependent adds per iteration (1 cycle each): believe A\n");
	t0 = rdtime(); sink = loop_a(iters); t1 = rdtime(); tA = (unsigned long)(t1 - t0);
	report("A add x64 ", iters, tA, 64);
	t0 = rdtime(); loop_b(iters); t1 = rdtime(); tB = (unsigned long)(t1 - t0);
	report("B addi+bnez", iters, tB, 0);
	out("   loop B costs "); outfix1(ratio10(tB, tA / 64)); out(" cycles per iteration (taken-branch cost, from A's clock)\n");
	t0 = rdtime(); sink += loop_c(iters); t1 = rdtime(); tC = (unsigned long)(t1 - t0);
	report("C lw x64   ", iters, tC, 0);
	out("   load-use latency "); outfix1(ratio10(tC, tA)); out(" cycles (C/A, L1-resident)\n");
	asm volatile("" : : "r"(sink));
	out("A is the core clock to +2-5 %; boot0 programs PLL_CPU to 960 MHz, stock OPP max 600 MHz (docs/kernel.md 4f)\n");
	return 0;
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
