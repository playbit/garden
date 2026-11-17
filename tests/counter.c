/* tests/counter: the smallest persistent program (docs/m2.md 6; acceptance
 * 2 and 7). The heap holds one record, the count of the boots that ran on
 * it: 1 on the first boot, 2 on the next, each committed with SYNC so that
 * it is on disk before the line is printed. Two counters in one boot share
 * the binary's heap, run at once and print consecutive values, in either
 * order; with fork=1 the second runs on a copy and both print the same. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

struct counter {
    uint64_t value;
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

void cell_main(const struct sys_boot_info* boot) {
    struct counter* c = cell_root(); /* NULL on the heap's first run */
    if (c == NULL) {
        c = cell_set_root(cell_palloc(sizeof *c)); /* the other counter's, when it was first */
    }
    /* Atomic: the other counter may be counting on the same record now. */
    uint64_t value = __atomic_add_fetch(&c->value, 1, __ATOMIC_SEQ_CST);
    int64_t  heap = (int64_t)boot->heap;
    int64_t  gen = cell_commit(&heap, 1, SYS_COMMIT_SYNC); /* on disk before this returns */
    cell_assert(gen > 0);
    SAY("counter: ");
    put_u64(value);
    SAY(" at generation ");
    put_u64((uint64_t)gen);
    SAY("\n");
}
