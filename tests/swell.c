/* tests/swell: what Bedrock refuses of the RAM cells take (cell/sys.h,
 * SYS_CELL_RAM_SIZE; docs/m6.md 5, "How many cells"). A cell's .bss is
 * promised to the machine's room and charged to its slot's share at its
 * start, and every block of its data stacks' pool past that at its first
 * touch; a start the share or the room cannot hold is a CELL_FORK's
 * SYS_E_FULL, and a block they cannot hold is handed back to the cell,
 * which ends with its stack's line and its fault record, the run going on.
 *
 * The root first makes 32 MiB of Memory objects and touches none: Bedrock
 * promises them. Then it spawns cells of entry 1, each heard before the
 * next, whose .bss of 10 MiB is promised at their CELL_FORK and of which they
 * touch 6, until a CELL_FORK is refused. Then it grows data stack 0 by 48 MiB,
 * saying each megabyte, and exits when it has them all. Alone, a root's
 * share is spent on its objects and its cells, and its stack has what is
 * left. Each MiB mapped needs about 130 KiB of the share for its mapping
 * plus any additional blocks its backing pool needs. The root, its objects
 * and its cells are one share, a half of what the machine held at
 * startup, run.sh's cellshare=2 (Bedrock's "cells" line). One of this binary on a line is one
 * share, so its CELL_FORK refused and its stack ended are refused for its share:
 *   ./run.sh incognito=1 _build/tests/swell.bin
 * Three of them are more shares than the room holds, so each CELL_FORK
 * refused is refused for the room, and each root's stack is refused for
 * the room or has what another root's end gave back:
 *   ./run.sh incognito=1 _build/tests/swell.bin _build/tests/swell.bin \
 *       _build/tests/swell.bin
 * Two shares are about what the room holds; their refusals have been
 * their shares'. */
#include "cell/cell.h"

#define STEP  (2 * 1024 * 1024)
#define SWELL (48 * 1024 * 1024)
#define SAID  (1024 * 1024) /* the root says how far its stack is, each megabyte */
/* What a leaf takes, and where in the buffer below: past RAM's first 4 MiB
 * wherever the buffer lies, so past the first 2 MiB, which a start is
 * counted as without asking. */
#define LEAF      (3 * STEP)
#define LEAF_FROM (2 * STEP)
/* The root's Memory objects, untouched. */
#define PIECE  (4 * 1024 * 1024)
#define PIECES 8

#define SAY(s) cell_write(s, sizeof s - 1)

const uint32_t cell_stack_count = 1;

/* .bss, which nothing touches at the start (cell/start.S): promised to the
 * room at the start of every cell of this binary, touched only by a leaf. */
static volatile uint8_t more[LEAF_FROM + LEAF];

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

/* Entry 1: LEAF of its .bss touched, a byte in each of three blocks past
 * the first 4 MiB; then a byte to the root on the SEND end its first
 * message carries, and it waits until the root's exit ends it. */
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
    for (;;) { /* Bound: Bedrock ends the cell */
        (void)cell_event_wait();
        cell_event_done();
    }
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        leaf();
    }
    for (uint64_t i = 0; i < PIECES; i++) {
        if (cell_mem_create(PIECE) <= 0) {
            fail("the root's Memory objects");
        }
    }
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    if (r <= 0) {
        fail("the root's Channel");
    }
    uint64_t cells = 0;
    int64_t  refusal = 0;
    while (refusal == 0) { /* Bound: the share, the room or the object table */
        int64_t clone = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        if (clone <= 0) {
            fail("a SEND clone for a leaf");
        }
        cell_msg_recv(r, 1);
        int64_t cell = cell_fork(1, NULL, 0, &clone, 1);
        if (cell < 0) {
            refusal = cell;
            break;
        }
        const struct sys_event* e = cell_event_wait();
        /* A leaf's READY and ENDED, on its Cell handle, let go. */
        while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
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
    SAY(" cells beside the root, the next CELL_FORK ");
    if (refusal == SYS_E_FULL) {
        SAY("SYS_E_FULL\n");
    } else {
        SAY("another error\n");
    }
    volatile uint8_t* stack = cell_stack_base(0);
    for (uint64_t done = 0; done < SWELL; done += SAID) {
        for (uint64_t i = 0; i < SAID; i += SYS_PAGE_SIZE) {
            stack[done + i] = 1;
        }
        SAY("swell: ");
        put_u64((done + SAID) >> 20);
        SAY(" MiB of the root's data stack touched\n");
    }
    SAY("swell: all of it: ok\n");
    cell_exit(0);
}
