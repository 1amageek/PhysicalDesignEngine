// Exercises the data memory with every access width and the instruction cache with code larger
// than it. The host build of the same program gives the expected results. Written for this package.
typedef unsigned int word;
#ifdef HOST
#include <stdio.h>
static word store[64];
#define SCRATCH ((volatile unsigned char *)store)
static void report(int index, word value) { printf("%d %08x\n", index, value); }
#else
#define SCRATCH ((volatile unsigned char *)0x80000000)
static void report(int index, word value) { ((volatile word *)0x60000000)[index] = value; }
#endif
#define WORDS ((volatile word *)SCRATCH)
#define HALVES ((volatile unsigned short *)SCRATCH)
#define STEP(k) value ^= value << 13; value ^= value >> 17; value ^= value << 5; WORDS[(value >> 7) & 63] += value ^ (k * 0x9e3779b9u); value += WORDS[(value >> 11) & 63];
#define STEPS(k) STEP(k) STEP(k + 1) STEP(k + 2) STEP(k + 3)
#define BLOCK(name, k) __attribute__((noinline)) static word name(word value) { STEPS(k) STEPS(k + 4) return value; }
BLOCK(first, 1) BLOCK(second, 9) BLOCK(third, 17) BLOCK(fourth, 25)

__attribute__((noinline)) static word digest(void) {
    word value = 0x811c9dc5u;
    for (int i = 0; i < 256; i++) value = (value ^ SCRATCH[i]) * 16777619u;
    for (int i = 0; i < 128; i++) value = (value ^ (word)(int)((volatile short *)HALVES)[i]) * 16777619u;
    for (int i = 63; i >= 0; i--) value = (value ^ WORDS[i]) * 16777619u;
    return value;
}

void run(void) {
    word value = 0x12345678u;
    for (int i = 0; i < 64; i++) WORDS[i] = i * 0x01010101u;
    report(0, digest());
    for (int round = 1; round < 4; round++) {
        for (int i = 0; i < 256; i += 3) { value = value * 1664525u + 1013904223u; SCRATCH[i] = value >> 24; }
        for (int i = 1; i < 128; i += 5) { value = value * 1664525u + 1013904223u; HALVES[i] = value >> 16; }
        value = fourth(third(second(first(value))));
        value ^= first(value ^ second(value));
        report(4 * round, value);
        report(4 * round + 1, digest());
    }
    report(255, 1);
}
#ifdef HOST
int main(void) { run(); }
#else
__asm__(".section .start,\"ax\"\nli sp, 0x60010000\ncall run\n1: j 1b\n");
#endif
