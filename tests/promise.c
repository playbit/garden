/* tests/promise: memory Bedrock promised is memory the cells that start after it
 * do not get (bedrock/room.h; docs/m6.md 5, "How many cells"). The root makes
 * 64 MiB of Memory objects, 16 of 4 MiB, and touches none of it: the
 * host has given nothing yet. Then it spawns cells that
 * take 6 MiB of their RAM and wait, entry 1, each heard before the next,
 * until a CELL_FORK is refused. Each cell's 10 MiB of .bss is promised at its
 * CELL_FORK and charged to the tree's share of memory, which holds the 64 MiB
 * of objects too (cell/sys.h, SYS_MEMORY_SIZE_MAX), and with one of
 * this binary on a line, or two, it is the share that refuses first, at
 * 73 to 76 cells a tree, by what the share is at the boot. With three it
 * is the machine's room, on 2,048 MiB: Bedrock's "memory" line then says "no
 * room for a cell's start", where a
 * share's refusal is on its "RAM refused" line. The root hears
 * SYS_E_FULL for either. Then the
 * root maps every object and writes and reads back every page of it,
 * with the machine as full as Bedrock lets it be. Before Bedrock counted what it
 * had promised, that was the kernel's panic; now every byte is there,
 * the root says so and exits, which ends its cells.
 *   ./run.sh incognito=1 _build/tests/promise.bin
 * and the same with three of it for the machine's refusal. */
#include "cell/cell.h"

#define PIECE  (4 * 1024 * 1024)
#define PIECES 16

/* What a leaf takes of its RAM before it waits, a byte in each of three
 * blocks: three pages of the host's, and 6 MiB by Bedrock's count, which
 * promises a block past the first 2 MiB of a cell's RAM whole (bedrock/main.c,
 * start_memory; bedrock/room.h). A
 * cell that only waits is half a megabyte, and a tree of those ends at
 * its share with room left in the machine. */
#define BLOCK     (2 * 1024 * 1024)
#define LEAF      (3 * BLOCK)
#define LEAF_FROM (2 * BLOCK)
static volatile uint8_t ballast[LEAF_FROM + LEAF];

#define SAY(s) cell_write(s, sizeof s - 1)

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
    SAY("promise: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Entry 1: a byte to the root on the SEND end its first message carries,
 * then it waits until the root's exit ends it. */
static void leaf(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
        fail("a leaf's first message");
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    for (uint64_t at = LEAF_FROM; at < LEAF_FROM + LEAF; at += BLOCK) {
        ballast[at] = 1;
    }
    if (cell_msg_send(out, "u", 1, NULL, 0, 0) != 0) {
        fail("a leaf's byte");
    }
    for (;;) { /* Bound: Bedrock ends the cell */
        (void)cell_event_wait();
        cell_event_done();
    }
}

/* Cells that wait until a CELL_FORK is refused: how many, and the refusal. */
static uint64_t fill(int64_t* refusal) {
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
    for (;;) { /* Bound: the root's share of the object table, a Cell object each */
        int64_t clone = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        if (clone <= 0) {
            fail("a SEND clone for a leaf");
        }
        cell_msg_recv(r, 1);
        int64_t cell = cell_fork(1, NULL, 0, &clone, 1);
        if (cell < 0) {
            *refusal = cell;
            return cells;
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
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        leaf();
    }
    static int64_t held[PIECES];
    for (uint64_t i = 0; i < PIECES; i++) {
        held[i] = cell_mem_create(PIECE);
        if (held[i] <= 0) {
            fail("a Memory object of the root's share, with the machine empty");
        }
    }
    SAY("promise: ");
    put_u64(PIECES * (uint64_t)PIECE >> 20);
    SAY(" MiB of Memory objects made, none touched\n");
    int64_t  refusal = 0;
    uint64_t cells = fill(&refusal);
    SAY("promise: ");
    put_u64(cells);
    SAY(" cells beside the root, the next CELL_FORK ");
    if (refusal == SYS_E_FULL) {
        SAY("SYS_E_FULL\n");
    } else {
        SAY("another error\n");
    }
    if (refusal != SYS_E_FULL) {
        fail("the refusal of a CELL_FORK");
    }
    for (uint64_t i = 0; i < PIECES; i++) {
        volatile uint64_t* at = cell_mem_map(held[i], NULL);
        if (at == NULL) {
            fail("the map of a Memory object");
        }
        for (uint64_t w = 0; w < PIECE / sizeof(uint64_t); w += SYS_PAGE_SIZE / sizeof(uint64_t)) {
            at[w] = (i << 32) | w;
        }
        for (uint64_t w = 0; w < PIECE / sizeof(uint64_t); w += SYS_PAGE_SIZE / sizeof(uint64_t)) {
            if (at[w] != ((i << 32) | w)) {
                fail("a page of a Memory object read back");
            }
        }
    }
    SAY("promise: every page of the ");
    put_u64(PIECES * (uint64_t)PIECE >> 20);
    SAY(" MiB written and read back beside the cells: ok\n");
    cell_exit(0);
}
