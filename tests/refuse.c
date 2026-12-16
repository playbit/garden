/* tests/refuse: a start the host refuses is a result, and the run goes on
 * (docs/m6.md 5). Entry 0 spawns an entry 1 into a slot never used, hears
 * its line and lets it exit, then spawns another into the slot it left: a
 * first start and a start into a reused slot, which between them make
 * every host call a start makes but one. A CELL_FORK that returns SYS_E_FULL
 * is said and made again with the same handle, which the refusal left in
 * this cell's table, and must then succeed. Alone the host refuses nothing
 * and every spawn succeeds at once; with refuse=<n> before the binary Bedrock
 * refuses the n-th of those host calls in place of making it (bedrock/vm.h), so
 * the injecting call fails once. The numbers are a host's that shares the
 * binary (cell/sys.h, SYS_BINARY_SHARED); one that copies it makes no view
 * and one grant fewer. Values 1..12 cover a new slot (thread,
 * RAM, Bedrock's view of the shared binary, the seal's pipe, clone, pidfd,
 * eventfd, the listener and four grants: runtime, shared binary, the rest of
 * the start's blocks and the boot state; cell/sys.h, SYS_BINARY_SHARED).
 * Values 13..22 cover a reused slot, which keeps its Bedrock thread and
 * RAM backing.
 *
 * Then entry 0 fills slots 1..63 with waiting cells and spawns into slot
 * 64. Call 777 creates the next 64-slot chunk of Bedrock table:
 * 22 above, 10 for slot 1 used again, and 12 for each of the slots 2 to 63.
 * A refused spawn retries with the same capability and must succeed. On
 * machines with room for fewer than 65 cells, the test reports the skipped
 * part.
 *   ./run.sh _build/tests/refuse.bin
 *   ./run.sh refuse=4 _build/tests/refuse.bin
 *   ./run.sh refuse=777 _build/tests/refuse.bin
 *   ./run.sh cells=64 _build/tests/refuse.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static const char hello[] = "hello from entry 1";

/* The cells that fill the first chunk of Bedrock's table (bedrock/bedrock.h,
 * BEDROCK_CHUNK_SLOTS, 64) beside entry 0: the slots 1 to 63. */
#define FILLERS 63

static void say(const char* text) {
    uint64_t n = 0;
    while (text[n] != 0) {
        n++;
    }
    cell_write(text, n);
}

static void fail(const char* what) {
    SAY("refuse: FAILED: ");
    say(what);
    SAY("\n");
    cell_exit(1);
}

/* About 50 ms of the counter: a child that has sent its line has exited
 * by then, and its slot is free. */
static void settle(void) {
    uint64_t t0 = cell_ticks();
    uint64_t ticks = cell_ticks_per_second() / 20;
    while (cell_ticks() - t0 < ticks) { /* Bound: the counter runs */
    }
}

/* Entry 1: the first message carries the SEND end; back goes the line. */
static void child(void) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == 0, "the first message");
    EXPECT(e->size == 0 && e->ncaps == 1, "its capability");
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    EXPECT(cell_msg_send(out, hello, sizeof hello, NULL, 0, 0) == 0, "the reply");
    cell_exit(0);
}

/* Entry 2: a cell that fills a slot until its Cell handle is dropped. */
static void filler(void) {
    for (;;) { /* Bound: Bedrock ends the cell */
        (void)cell_event_wait();
        cell_event_done();
    }
}

/* The cells that fill the first chunk, each made again once when the host
 * refuses it: 1 when they are all there, or 0 when one was refused twice
 * running, which is Bedrock's limit of cells or the machine's memory and no
 * host call's refusal. */
static int fill(uint32_t* refused) {
    for (uint32_t i = 0; i < FILLERS; i++) {
        int64_t cell = cell_fork(2, NULL, 0, NULL, 0);
        if (cell == SYS_E_FULL) {
            cell = cell_fork(2, NULL, 0, NULL, 0);
            if (cell == SYS_E_FULL) {
                return 0;
            }
            *refused += 1;
            SAY("refuse: a filling spawn was refused: SYS_E_FULL; made again\n");
        }
        EXPECT(cell > 0, "CELL_FORK of entry 2");
    }
    return 1;
}

/* One spawn of entry 1 with a SEND clone of s, made again once when the
 * host refuses it; its line on r; then its exit. How many were refused.
 * With limited not NULL, a spawn refused twice running is Bedrock with no room
 * for the cell, as in fill: *limited is 1, nothing was spawned and none
 * refused. */
static uint32_t spawn_one(int64_t r, int64_t s, const char* which, int* limited) {
    uint32_t refused = 0;
    int64_t  clone = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    EXPECT(clone > 0, "a SEND clone");
    cell_msg_recv(r, 1);
    int64_t cell = cell_fork(1, NULL, 0, &clone, 1);
    if (cell == SYS_E_FULL) {
        cell = cell_fork(1, NULL, 0, &clone, 1); /* the handle did not move */
        if (cell == SYS_E_FULL && limited != NULL) {
            EXPECT(cell_cap_drop(clone) == 0, "the clone of a spawn the limit refused");
            *limited = 1;
            return 0;
        }
        refused = 1;
        SAY("refuse: the ");
        say(which);
        SAY(" spawn was refused: SYS_E_FULL; made again\n");
    }
    EXPECT(cell > 0, "CELL_FORK of entry 1");
    EXPECT(cell_cap_drop(clone) == SYS_E_INVALID, "the clone moved with the spawn");
    const struct sys_event* e = cell_event_wait();
    /* The READY and ENDED of the cells spawned so far, on their Cell
     * handles, let go. */
    while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        cell_event_done();
        e = cell_event_wait();
    }
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)r, "the child's message");
    EXPECT(e->size == sizeof hello && e->ncaps == 0, "its shape");
    SAY("refuse: the ");
    say(which);
    SAY(" spawn: ");
    cell_write(e->payload, sizeof hello - 1);
    SAY("\n");
    cell_event_done();
    settle();
    EXPECT(cell_cap_drop(cell) == 0, "the Cell handle of a cell that exited");
    return refused;
}

/* Entry 0: the parent. */
static void parent(void) {
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    EXPECT(r > 0 && s > 0, "CHANNEL_CREATE");
    uint32_t refused = spawn_one(r, s, "first", NULL); /* a slot never used */
    refused += spawn_one(r, s, "second", NULL);        /* the slot the first left */
    int limited = 1;
    if (fill(&refused)) { /* the rest of the table's first chunk */
        limited = 0;
        refused += spawn_one(r, s, "third", &limited); /* the first slot of a chunk never made */
    }
    if (limited) {
        SAY("refuse: Bedrock has no room for 65 cells: no start into a second chunk of its "
            "table\n");
    }
    EXPECT(refused <= 1, "Bedrock refuses one host call");
    if (refused == 0) {
        SAY("refuse: ok, no spawn refused\n");
    } else {
        SAY("refuse: ok, one spawn refused\n");
    }
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:  parent(); break;
        case 1:  child(); break;
        case 2:  filler(); break;
        default: fail("an entry the binary does not have");
    }
}
