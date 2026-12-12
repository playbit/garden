/* tests/revflood: a cell cannot fill Bedrock's table of pending REVISION events
 * (docs/kvr.md 2). A space of its own, committed once; then five rounds
 * of a hundred handles to it, each with a snapshot of block 0, a byte
 * stored and committed, the hundred handles closed, and the completion
 * queue never drained between: every commit raises a REVISION per
 * handle, and a handle's goes with it when it closes, so the table holds
 * at most the live handles' and Bedrock lives. At the end the queue is drained
 * and the events counted. */
#include "cell/cell.h"

#define ROUNDS  5
#define HANDLES 100
#define SAY(s)  cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static void fail(const char* what) {
    SAY("revflood: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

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
    (void)boot;
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), 1, 0, id);
    EXPECT(h > 0, "a space of its own");
    uint8_t* p = cell_space_map(h, 0, 1);
    EXPECT(p != NULL, "the space maps");
    p[0] = 1;
    EXPECT(cell_commit(&h, 1, 0) > 0, "the first commit");
    for (uint64_t round = 0; round < ROUNDS; round++) {
        int64_t handles[HANDLES];
        for (uint64_t i = 0; i < HANDLES; i++) {
            handles[i] = cell_space_open(cell_store_handle(), id);
            EXPECT(handles[i] > 0, "a handle to the space");
            uint64_t va = cell_space_reserve(handles[i], 1);
            EXPECT(
                va != 0 && cell_space_snapshot_at(handles[i], 0, 1, va, NULL) == 0,
                "a snapshot through it");
        }
        p[0] = (uint8_t)(round + 2);
        EXPECT(cell_commit(&h, 1, 0) > 0, "the round's commit"); /* a REVISION per handle */
        for (uint64_t i = 0; i < HANDLES; i++) {
            EXPECT(cell_space_close(handles[i]) == 0, "a handle closes"); /* its event with it */
        }
    }
    uint64_t events = 0;
    for (const struct sys_event* e = cell_event_next(); e != NULL; e = cell_event_next()) {
        events += e->kind == SYS_EVENT_REVISION;
        cell_event_done();
    }
    SAY("revflood: ");
    put_u64(ROUNDS);
    SAY(" rounds of ");
    put_u64(HANDLES);
    SAY(" snapshot handles and a commit, the queue never drained between: Bedrock lives, ");
    put_u64(events);
    SAY(" REVISION events in the queue at the end\n");
    SAY("revflood: ok\n");
}
