/* apps/refuse: a start the host refuses is a result, and the run goes on
 * (docs/m6.md 5). Entry 0 spawns an entry 1 into a slot never used, hears
 * its line and lets it exit, then spawns another into the slot it left: a
 * first start and a start into a reused slot, which between them make
 * every host call a start makes. A SPAWN that returns SYS_E_FULL is said
 * and made again with the same handle, which the refusal left in this
 * cell's table, and must then succeed. Alone the host refuses nothing and
 * both spawns succeed at once; with refuse=<n> before the image sv refuses
 * the n-th of those host calls in place of making it (sv/vm.h), so that a
 * run for each n from 1 to 21 has every call refused once, and what sv
 * had made before it given back: the first spawn's are 1 to 11, the
 * thread, the RAM and the nine of a VM, and the second's 12 to 21, the
 * madvise of the slot's RAM and the nine. sv's line at the end says what
 * it refused, and "all cells exited" that its counts held.
 *   ./run.sh _build/apps/refuse.bin
 *   ./run.sh refuse=4 _build/apps/refuse.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static const char hello[] = "hello from entry 1";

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

/* One spawn of entry 1 with a SEND clone of s, made again once when the
 * host refuses it; its line on r; then its exit. How many were refused. */
static uint32_t spawn_one(int64_t r, int64_t s, const char* which) {
    uint32_t refused = 0;
    int64_t  clone = cell_cap_clone(s, SYS_RIGHT_SEND);
    EXPECT(clone > 0, "a SEND clone");
    int64_t cell = cell_spawn(1, NULL, 0, &clone, 1);
    if (cell == SYS_E_FULL) {
        refused = 1;
        SAY("refuse: the ");
        say(which);
        SAY(" spawn was refused: SYS_E_FULL; again\n");
        cell = cell_spawn(1, NULL, 0, &clone, 1); /* the handle did not move */
    }
    EXPECT(cell > 0, "SPAWN of entry 1");
    EXPECT(cell_cap_drop(clone) == SYS_E_INVALID, "the clone moved with the spawn");
    const struct sys_event* e = cell_event_wait();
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
    int64_t r = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_RECV, SYS_RIGHT_SEND, &s);
    EXPECT(r > 0 && s > 0, "CHANNEL_CREATE");
    uint32_t refused = spawn_one(r, s, "first"); /* a slot never used */
    refused += spawn_one(r, s, "second");        /* the slot the first left */
    EXPECT(refused <= 1, "sv refuses one host call");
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
        default: fail("an entry the image does not have");
    }
}
