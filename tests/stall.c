/* tests/stall: what a cell's doorbell waits for while another cell's
 * transactions are made durable (docs/m2.md 3). Two seconds of NOP round
 * trips, timed one by one with CNTVCT_EL0: how many, their mean, the
 * longest, and how many took 1 ms or more and 5 ms or more: a commit's
 * own work under Bedrock's lock is about the first, a wait for the drive would
 * be the second. Three times: beside a cell that commits one page with
 * SYNC in a loop; beside one that commits without SYNC and waits for each
 * COMMITTED event; and alone. The two committers are entries 1 and 2 of
 * this binary, spawned, and ended by the drop of their Cell handles. Each
 * makes a space of one block that the run leaves in the store: run it
 * with incognito=1. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define WINDOW 2 /* seconds of round trips per line */

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what) {
    SAY("stall: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Entries 1 and 2: a space of one block, one word of it changed and
 * committed, for as long as the cell lives. */
static void committer(uint32_t flags) {
    const struct sys_event* e = cell_event_wait(); /* the first message, empty */
    if (e->kind != SYS_EVENT_MESSAGE) {
        fail("the first message");
    }
    cell_event_done();
    uint64_t  id[2];
    int64_t   space = cell_space_create(cell_store_handle(), 1, 0, id);
    uint64_t* p = space > 0 ? cell_space_map(space, 0, 1) : NULL;
    if (p == NULL) {
        fail("a space of one block");
    }
    for (;;) { /* Bound: the parent's drop of the Cell handle */
        p[0]++;
        int64_t tx = cell_commit(&space, 1, flags);
        if (tx <= 0) {
            fail("COMMIT");
        }
        if (flags == 0) {
            e = cell_event_wait();
            if (e->kind != SYS_EVENT_COMMITTED || *(const uint64_t*)e->payload < (uint64_t)tx) {
                fail("the COMMITTED event");
            }
            cell_event_done();
        }
    }
}

/* WINDOW seconds of round trips, each timed. */
static void probe(const char* what, uint64_t what_size) {
    uint64_t freq = cell_ticks_per_second();
    uint64_t end = cell_ticks() + WINDOW * freq;
    uint64_t count = 0;
    uint64_t sum = 0;
    uint64_t longest = 0;
    uint64_t slow = 0;   /* a millisecond or more */
    uint64_t slower = 0; /* five or more */
    uint64_t t0 = cell_ticks();
    while (t0 < end) { /* Bound: the counter runs */
        if (hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) != 0) {
            fail("NOP returned an error");
        }
        uint64_t t1 = cell_ticks();
        uint64_t d = t1 - t0;
        count++;
        sum += d;
        longest = d > longest ? d : longest;
        slow += d >= freq / 1000;
        slower += d >= freq / 200;
        t0 = t1;
    }
    SAY("stall: ");
    cell_write(what, what_size);
    put_u64(count);
    SAY(" round trips, mean ");
    put_u64(sum * 1000000000u / freq / count);
    SAY(" ns, the longest ");
    put_u64(longest * 1000000u / freq);
    SAY(" us, ");
    put_u64(slow);
    SAY(" of 1 ms or more, ");
    put_u64(slower);
    SAY(" of 5 ms or more\n");
}

#define PROBE(s) probe(s, sizeof s - 1)

/* About 100 ms of the counter: a spawned cell is in its loop by then. */
static void settle(void) {
    uint64_t end = cell_ticks() + cell_ticks_per_second() / 10;
    while (cell_ticks() < end) { /* Bound: the counter runs */
    }
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        committer(SYS_COMMIT_SYNC);
    }
    if (boot->entry == 2) {
        committer(0);
    }
    int64_t cell = cell_fork(1, NULL, 0, NULL, 0);
    if (cell <= 0) {
        fail("CELL_FORK of entry 1");
    }
    settle();
    PROBE("beside commits with SYNC: ");
    if (cell_cap_drop(cell) != 0) {
        fail("the drop of entry 1");
    }
    cell = cell_fork(2, NULL, 0, NULL, 0);
    if (cell <= 0) {
        fail("CELL_FORK of entry 2");
    }
    settle();
    PROBE("beside commits without SYNC: ");
    if (cell_cap_drop(cell) != 0) {
        fail("the drop of entry 2");
    }
    settle(); /* the last flush done */
    PROBE("alone: ");
    cell_exit(0);
}
