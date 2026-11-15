/* tests/swell: what sv does not refuse yet (sv/room.h; docs/m6.md 5, "How
 * many cells"): cells that touch more of their RAM after their start
 * than the start was counted as. A start asks the machine for a megabyte,
 * 7 in the first eight slots, and a cell has 1 GiB of RAM, which the host
 * backs in the kernel when a page is touched, with no question to sv. The
 * root spawns cells that take 6 MiB of their RAM and wait, entry 1, each
 * heard before the next, until a SPAWN is refused, which is the machine's
 * memory when four of this image are on a line.
 * Then it writes a byte to each page of 48 MiB of its own RAM that it has
 * not touched, 2 MiB at a time, saying how far it is after each,
 * and exits when it has them all. One root has room for that in what sv
 * keeps free; four of them together want 192 MiB, which no machine has
 * left when its starts were refused, and the run ends in the kernel's
 * panic ("Out of memory and no killable processes") at the page that
 * finds none: the last lines before it say how much the roots had
 * touched. vzrun gives up on the guest two minutes later.
 *   ./run.sh incognito=1 _build/tests/swell.bin _build/tests/swell.bin \
 *       _build/tests/swell.bin _build/tests/swell.bin */
#include "cell/cell.h"

#define STEP  (2 * 1024 * 1024)
#define SWELL (48 * 1024 * 1024)
/* What a leaf takes, and where in the buffer below: past RAM's first 4 MiB
 * wherever the buffer lies. */
#define LEAF      (3 * STEP)
#define LEAF_FROM (2 * STEP)

#define SAY(s) cell_write(s, sizeof s - 1)

/* .bss, which nothing touches at the start (cell/start.S): no page of it
 * is the host's before the loop below. */
static volatile uint8_t more[SWELL];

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
    SAY("swell: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Entry 1: LEAF of its RAM touched, a byte in each of three blocks past
 * the first 4 MiB, where a huge page backs a block in every slot
 * (sv/cell.c, "What backs a slot's RAM"); then a byte to the root on the
 * SEND end its first message carries, and it waits until the root's exit
 * ends it. A cell that only waits is half a megabyte, and a line's trees
 * of those end at their shares of the object table with the machine far
 * from full. */
static void leaf(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
        fail("a leaf's first message");
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    for (uint64_t at = LEAF_FROM; at < LEAF_FROM + LEAF; at += STEP) {
        more[at] = 1;
    }
    if (cell_msg_send(out, "u", 1, NULL, 0, 0) != 0) {
        fail("a leaf's byte");
    }
    for (;;) { /* Bound: sv ends the cell */
        (void)cell_event_wait();
        cell_event_done();
    }
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        leaf();
    }
    int64_t s;
    int64_t r = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_RECV, SYS_RIGHT_SEND, &s);
    if (r <= 0) {
        fail("the root's Channel");
    }
    uint64_t cells = 0;
    int64_t  refusal = 0;
    while (refusal == 0) { /* Bound: the root's share of the object table, a Cell object each */
        int64_t clone = cell_cap_clone(s, SYS_RIGHT_SEND);
        if (clone <= 0) {
            fail("a SEND clone for a leaf");
        }
        int64_t cell = cell_spawn(1, NULL, 0, &clone, 1);
        if (cell < 0) {
            refusal = cell;
            break;
        }
        const struct sys_event* e = cell_event_wait();
        /* A leaf's STARTED and ENDED, on its Cell handle, let go. */
        while (e->kind == SYS_EVENT_STARTED || e->kind == SYS_EVENT_ENDED) {
            cell_event_done();
            e = cell_event_wait();
        }
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)r || e->size != 1) {
            fail("a leaf's byte at the root");
        }
        cell_event_done();
        cells++;
    }
    SAY("swell: ");
    put_u64(cells);
    SAY(" cells beside the root, the next SPAWN ");
    if (refusal == SYS_E_FULL) {
        SAY("SYS_E_FULL\n");
    } else {
        SAY("another error\n");
    }
    for (uint64_t done = 0; done < SWELL; done += STEP) {
        for (uint64_t i = 0; i < STEP; i += SYS_PAGE_SIZE) {
            more[done + i] = 1;
        }
        SAY("swell: ");
        put_u64((done + STEP) >> 20);
        SAY(" MiB of the root's RAM touched since its start\n");
    }
    SAY("swell: all of it: ok\n");
    cell_exit(0);
}
