/* apps/header: what the runtime does with a heap's header at start
 * (cell/heap.c, cell_heap_init; docs/store.md, "The heap header"). A table
 * of headers, each written by this cell into its own heap, then a child
 * of this image is spawned onto it: it shares the heap, and the runtime
 * checks and completes the header before the child's cell_main. The
 * parent then reads the header back. One that is a heap's, whole or still
 * being written, must be completed and the child run; one that is not must
 * be as it was written, the child ended by the runtime's assertion with a
 * fault record on the console, 19 of them in a run. Nothing is committed,
 * so the store never sees these headers. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define MAGIC  SYS_U64(0x504145484E445247)
#define BLOCK  SYS_BLOCK_SIZE

static volatile uint64_t* const hdr = (volatile uint64_t*)SYS_HEAP_VA;

struct test {
    const char* name;
    uint64_t    w[8];
    uint64_t    entry; /* 1: the child exits at once; 2: allocates 16 bytes and records them */
    uint64_t
        after[4]; /* for an accepted header: magic, version, used, root when the child is done */
    int accept;
};

static const struct test tests[] = {
    /* headers a starting cell must complete */
    { "all zeros", { 0 }, 1, { MAGIC, 1, 64, 0 }, 1 },
    { "all zeros, the child allocates and records a root", { 0 }, 2, { MAGIC, 1, 80, 64 }, 1 },
    { "magic only", { MAGIC }, 1, { MAGIC, 1, 64, 0 }, 1 },
    { "magic, version", { MAGIC, 1 }, 1, { MAGIC, 1, 64, 0 }, 1 },
    { "magic, version, used 64", { MAGIC, 1, 64 }, 1, { MAGIC, 1, 64, 0 }, 1 },
    { "whole, root 64 used 96", { MAGIC, 1, 96, 64 }, 1, { MAGIC, 1, 96, 64 }, 1 },
    { "whole, used at the block's end", { MAGIC, 1, BLOCK, 64 }, 1, { MAGIC, 1, BLOCK, 64 }, 1 },
    { "whole, root the last below used", { MAGIC, 1, 96, 80 }, 1, { MAGIC, 1, 96, 80 }, 1 },
    /* headers that are no heap of this version */
    { "no magic, version set", { 0, 1 }, 1, { 0 }, 0 },
    { "no magic, used set", { 0, 0, 64 }, 1, { 0 }, 0 },
    { "no magic, root set", { 0, 0, 0, 64 }, 1, { 0 }, 0 },
    { "magic, no version, used set", { MAGIC, 0, 64 }, 1, { 0 }, 0 },
    { "magic, no version, root set", { MAGIC, 0, 0, 64 }, 1, { 0 }, 0 },
    { "magic, version, no used, root set", { MAGIC, 1, 0, 64 }, 1, { 0 }, 0 },
    { "magic, version 2, nothing else", { MAGIC, 2 }, 1, { 0 }, 0 },
    { "magic, version 2, used 64", { MAGIC, 2, 64 }, 1, { 0 }, 0 },
    { "another magic", { MAGIC + 1 }, 1, { 0 }, 0 },
    { "another magic, whole", { MAGIC + 1, 1, 64 }, 1, { 0 }, 0 },
    { "used 72", { MAGIC, 1, 72 }, 1, { 0 }, 0 },
    { "used 48", { MAGIC, 1, 48 }, 1, { 0 }, 0 },
    { "used past the block", { MAGIC, 1, BLOCK + 16 }, 1, { 0 }, 0 },
    { "root at used", { MAGIC, 1, 96, 96 }, 1, { 0 }, 0 },
    { "root below 64", { MAGIC, 1, 96, 32 }, 1, { 0 }, 0 },
    { "zeros and reserved[0]", { 0, 0, 0, 0, 1 }, 1, { 0 }, 0 },
    { "magic and reserved[1]", { MAGIC, 0, 0, 0, 0, 1 }, 1, { 0 }, 0 },
    { "whole and reserved[2]", { MAGIC, 1, 96, 64, 0, 0, 1 }, 1, { 0 }, 0 },
    { "whole and reserved[3]", { MAGIC, 1, 96, 64, 0, 0, 0, 1 }, 1, { 0 }, 0 },
};

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_hex(uint64_t v) {
    static const char digits[] = "0123456789abcdef";
    char              buf[18];
    buf[0] = '0';
    buf[1] = 'x';
    for (uint32_t i = 0; i < 16; i++) {
        buf[2 + i] = digits[(v >> (60 - 4 * i)) & 15];
    }
    cell_write(buf, sizeof buf);
}

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

/* Long enough for a child to start and end. */
static void settle(uint64_t ms) {
    uint64_t t0 = cell_ticks();
    uint64_t ticks = cell_ticks_per_second() / 1000 * ms;
    while (cell_ticks() - t0 < ticks) {}
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        cell_exit(0); /* the runtime's init ran before this and accepted the header */
    }
    if (boot->entry == 2) {
        void* p = cell_palloc(8);
        cell_assert(cell_set_root(p) == p && cell_root() == p);
        cell_exit(0);
    }
    uint32_t wrong = 0;
    for (uint32_t t = 0; t < sizeof tests / sizeof tests[0]; t++) {
        const struct test* c = &tests[t];
        for (uint32_t i = 0; i < 8; i++) {
            hdr[i] = c->w[i];
        }
        SAY("header: case ");
        put_u64(t);
        SAY(" (");
        put_str(c->name);
        put_str(c->accept ? "): a child must run\n" : "): a child must be refused\n");
        int64_t child = cell_spawn(c->entry, NULL, 0, NULL, 0);
        cell_assert(child > 0);
        settle(80);
        uint64_t got[8];
        int      same = 1;
        for (uint32_t i = 0; i < 8; i++) {
            got[i] = hdr[i];
            same &= got[i] == c->w[i];
        }
        int ok;
        if (c->accept) {
            ok = got[0] == c->after[0] && got[1] == c->after[1] && got[2] == c->after[2]
              && got[3] == c->after[3] && (got[4] | got[5] | got[6] | got[7]) == 0;
        } else {
            ok = same;
        }
        SAY("header: case ");
        put_u64(t);
        put_str(ok ? ": ok, header " : ": WRONG, header ");
        put_str(same ? "as installed:" : "changed to:");
        for (uint32_t i = 0; i < 8; i++) {
            SAY(" ");
            put_hex(got[i]);
        }
        SAY("\n");
        wrong += !ok;
        (void)cell_cap_drop(child);
    }
    /* Leave a heap behind, whatever the last case was. */
    hdr[0] = MAGIC;
    hdr[1] = 1;
    hdr[2] = 64;
    for (uint32_t i = 3; i < 8; i++) {
        hdr[i] = 0;
    }
    SAY("header: ");
    put_u64(wrong);
    SAY(" cases wrong\n");
    cell_exit(wrong != 0);
}
