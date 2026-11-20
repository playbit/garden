/* tests/header: what the runtime does with a heap's header at start
 * (cell/heap.c, cell_heap_init; docs/store.md, "The heap header"). A table
 * of headers, each written by this cell into its own heap, then a child
 * of this binary is spawned onto it: it shares the heap, and the runtime
 * checks and completes the header before the child's cell_main. The parent
 * learns what became of the child on the child's Cell handle: STARTED when
 * its start accepted the header and its cell_main is next, and ENDED, with
 * its exit code and whether it had rung STARTED, when it is gone, however
 * it went (cell/sys.h, SYS_EVENT_STARTED). The parent then reads the
 * header back. A header that is a heap's, whole or still being written,
 * must be completed and the child run and exit 0; one that is not must be
 * as it was written and the child not run, ended by the runtime's
 * assertion with a fault record on the console, 20 of them in a run, and
 * its code SYS_EXIT_FAULTED. Nothing is committed, so the store never
 * sees these headers. It runs as the one cell of its binary and without
 * fork=: a child is spawned onto the binary's heap, which then has to be
 * the parent's own and no other parent's. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define MAGIC  SYS_U64(0x504145484E445247)
#define BLOCK  SYS_BLOCK_SIZE

static volatile uint64_t* const hdr = (volatile uint64_t*)SYS_HEAP_VA;

struct test {
    const char* name;
    uint64_t    w[8];
    uint64_t    entry; /* 1: the child exits 0; 2: it first allocates 16 bytes and records them */
    uint64_t
        after[4]; /* for an accepted header: magic, version, used, root when the child is done */
    int accept;
};

static const struct test tests[] = {
    /* headers a starting cell must complete */
    { "all zeros", { 0 }, 1, { MAGIC, 2, 64, 0 }, 1 },
    { "all zeros, the child allocates and records a root", { 0 }, 2, { MAGIC, 2, 80, 64 }, 1 },
    { "magic only", { MAGIC }, 1, { MAGIC, 2, 64, 0 }, 1 },
    { "magic, version", { MAGIC, 2 }, 1, { MAGIC, 2, 64, 0 }, 1 },
    { "magic, version, used 64", { MAGIC, 2, 64 }, 1, { MAGIC, 2, 64, 0 }, 1 },
    { "whole, root 64 used 96", { MAGIC, 2, 96, 64 }, 1, { MAGIC, 2, 96, 64 }, 1 },
    { "whole, used at the block's end", { MAGIC, 2, BLOCK, 64 }, 1, { MAGIC, 2, BLOCK, 64 }, 1 },
    { "whole, root the last below used", { MAGIC, 2, 96, 80 }, 1, { MAGIC, 2, 96, 80 }, 1 },
    { "whole, root not at a multiple of 16", { MAGIC, 2, 96, 72 }, 1, { MAGIC, 2, 96, 72 }, 1 },
    /* headers that are no heap of this version */
    { "no magic, version set", { 0, 2 }, 1, { 0 }, 0 },
    { "no magic, used set", { 0, 0, 64 }, 1, { 0 }, 0 },
    { "no magic, root set", { 0, 0, 0, 64 }, 1, { 0 }, 0 },
    { "magic, no version, used set", { MAGIC, 0, 64 }, 1, { 0 }, 0 },
    { "magic, no version, root set", { MAGIC, 0, 0, 64 }, 1, { 0 }, 0 },
    { "magic, version, no used, root set", { MAGIC, 2, 0, 64 }, 1, { 0 }, 0 },
    { "magic, unknown version, nothing else", { MAGIC, 3 }, 1, { 0 }, 0 },
    { "magic, unknown version, used 64", { MAGIC, 3, 64 }, 1, { 0 }, 0 },
    { "another magic", { MAGIC + 1 }, 1, { 0 }, 0 },
    { "another magic, whole", { MAGIC + 1, 2, 64 }, 1, { 0 }, 0 },
    { "used 72", { MAGIC, 2, 72 }, 1, { 0 }, 0 },
    { "used 48", { MAGIC, 2, 48 }, 1, { 0 }, 0 },
    { "used past the block", { MAGIC, 2, BLOCK + 16 }, 1, { 0 }, 0 },
    { "root at used", { MAGIC, 2, 96, 96 }, 1, { 0 }, 0 },
    { "root below 64", { MAGIC, 2, 96, 32 }, 1, { 0 }, 0 },
    { "root in the reserved words", { MAGIC, 2, 96, 56 }, 1, { 0 }, 0 },
    { "zeros and reserved[0]", { 0, 0, 0, 0, 1 }, 1, { 0 }, 0 },
    { "magic and reserved[1]", { MAGIC, 0, 0, 0, 0, 1 }, 1, { 0 }, 0 },
    { "whole and reserved[2]", { MAGIC, 2, 96, 64, 0, 0, 1 }, 1, { 0 }, 0 },
    { "whole and reserved[3]", { MAGIC, 2, 96, 64, 0, 0, 0, 1 }, 1, { 0 }, 0 },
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

/* Entries 1 and 2, the children: the runtime's init accepted the header
 * before this ran. Entry 2 allocates and records a root. */
static void child(uint64_t entry) {
    if (entry == 2) {
        void* p = cell_palloc(8);
        cell_assert(cell_set_root(p) == p && cell_root() == p);
    }
    cell_exit(0);
}

/* Spawns a child of that entry onto the heap as it is and reads its
 * events until it is gone: STARTED if it ran, then ENDED, or one ENDED
 * that says it had rung STARTED. Returns 1 when its cell_main ran, with
 * its exit code at *code. */
static int spawn(uint64_t entry, int64_t* code) {
    int64_t cell = cell_spawn(entry, NULL, 0, NULL, 0);
    cell_assert(cell > 0);
    int ran = 0;
    for (;;) { /* STARTED if the child ran, then its ENDED */
        const struct sys_event* e = cell_event_wait();
        cell_assert(e->endpoint == (uint64_t)cell);
        if (e->kind == SYS_EVENT_STARTED) {
            ran = 1;
            cell_event_done();
            continue;
        }
        cell_assert(e->kind == SYS_EVENT_ENDED && e->size == sizeof(struct sys_ended));
        struct sys_ended end;
        memcpy(&end, e->payload, sizeof end);
        cell_event_done();
        ran |= (end.flags & SYS_ENDED_STARTED) != 0;
        *code = end.code;
        break;
    }
    cell_assert(cell_cap_drop(cell) == 0); /* inert since its ENDED: the Cell object goes */
    return ran;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry != 0) {
        child(boot->entry);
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
        int64_t  code;
        int      ran = spawn(c->entry, &code);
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
        ok &= ran == c->accept && code == (c->accept ? 0 : SYS_EXIT_FAULTED);
        SAY("header: case ");
        put_u64(t);
        put_str(ok ? ": ok, the child " : ": WRONG, the child ");
        put_str(ran ? "ran, header " : "did not run, header ");
        put_str(same ? "as installed:" : "changed to:");
        for (uint32_t i = 0; i < 8; i++) {
            SAY(" ");
            put_hex(got[i]);
        }
        SAY("\n");
        wrong += !ok;
    }
    /* Leave a heap behind, whatever the last case was. */
    hdr[0] = MAGIC;
    hdr[1] = 2;
    hdr[2] = 64;
    for (uint32_t i = 3; i < 8; i++) {
        hdr[i] = 0;
    }
    SAY("header: ");
    put_u64(wrong);
    SAY(" cases wrong\n");
    cell_exit(wrong != 0);
}
