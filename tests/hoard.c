/* tests/hoard: a program that stores into the block pool and does not
 * commit, and beside it tests/tidy, which must still load, store and
 * commit (cell/sys.h, SYS_DIRTY_SHARE). First a cell the hoard spawns, so
 * charged to the hoard's share, creates a space, stores a byte into
 * SYS_DIRTY_SHARE of its huge blocks, the whole share, and exits without a
 * commit: its writes go with its space, whose only capability went with
 * it, and the share is the hoard's again. Then the hoard stores into as
 * many blocks of a space of its own, knocks on the boot Channel and waits,
 * its share held dirty, while tidy works beside it. Last it stores into
 * the blocks after them, as many as the pool has but two: the first is
 * past its share, and Bedrock ends the hoard there with a line that names it.
 * Its writes go with its space, and tidy's cells after that have the
 * pool. Run with incognito=1:
 *
 *   ./run.sh incognito=1 _build/tests/hoard.bin _build/tests/tidy.bin
 *
 * Under a Bedrock that let it, the hoard would hold all of those blocks dirty
 * and say so, and knock again: tidy's next cell would find no unit. */
#include "cell/cell.h"

#define UNITS  (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE) /* the huge units of 2,048 MiB, 512 */
#define SHARE  SYS_DIRTY_SHARE                         /* 256 */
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
    SAY("hoard: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* A space of blocks blocks, mapped, a byte stored into blocks 1 to last,
 * none committed: block 0 is a small unit, every later one a huge unit. */
static uint8_t* dirty(uint64_t blocks, uint64_t last) {
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), blocks, 0, id);
    uint8_t* p = h > 0 ? cell_space_map(h, 0, blocks) : NULL;
    if (p == NULL) {
        fail("a space created and mapped");
    }
    for (uint64_t b = 1; b <= last; b++) {
        p[b * SYS_BLOCK_SIZE] = 1;
    }
    return p;
}

/* Entry 1: SHARE huge blocks dirty, then an exit without a commit. */
static void litter(void) {
    (void)dirty(SHARE + 1, SHARE);
    SAY("hoard: a cell it spawned stored into ");
    put_u64(SHARE);
    SAY(" huge blocks, the whole share, and exits without a commit\n");
    cell_exit(0);
}

/* The next event that is not the READY or ENDED of the cell it
 * spawned, which come on its Cell handle and are let go. */
static const struct sys_event* event_wait(void) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        cell_event_done();
        e = cell_event_wait();
    }
    return e;
}

/* The cell of entry 1, to its end: a Channel's SEND end is its first
 * message, and the CLOSED on the RECV end says it has gone, by when Bedrock
 * has released all it held. */
static void litter_ended(void) {
    int64_t send;
    int64_t recv = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &send);
    if (recv <= 0 || hcall(SYS_OP_MSG_RECV, (uint64_t)recv, 1, 0, 0, 0, 0) != 1) {
        fail("a Channel to the spawned cell");
    }
    if (cell_fork(1, NULL, 0, &send, 1) <= 0) {
        fail("the spawn");
    }
    const struct sys_event* e = event_wait();
    int                     closed = e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)recv;
    cell_event_done();
    if (!closed) {
        fail("the spawned cell's end");
    }
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        litter();
    }
    if (boot->boot_cap == 0) {
        fail("no tidy beside it");
    }
    litter_ended();
    uint8_t* p = dirty(UNITS, SHARE);
    SAY("hoard: a byte stored into ");
    put_u64(SHARE);
    SAY(" huge blocks of its own, none committed: the share its spawned cell left is the hoard's"
        " again\n");
    int64_t boot_cap = (int64_t)boot->boot_cap;
    if (cell_msg_send(boot_cap, "go", 2, NULL, 0, 0) != 0) {
        fail("a knock on the boot Channel");
    }
    const struct sys_event* e = event_wait();
    int served = e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'y';
    cell_event_done();
    if (!served) {
        fail("tidy loaded, stored and committed beside it");
    }
    SAY("hoard: tidy loaded, stored and committed beside it; now a store past its share\n");
    for (uint64_t b = SHARE + 1; b <= UNITS - 2; b++) {
        p[b * SYS_BLOCK_SIZE] = 1;
    }
    SAY("hoard: FAILED: Bedrock let it hold ");
    put_u64(UNITS - 2);
    SAY(" huge blocks dirty\n");
    (void)cell_msg_send(boot_cap, "full", 4, NULL, 0, 0);
    /* Until tidy has gone: a pull with a credit hears the close. */
    (void)hcall(SYS_OP_MSG_RECV, (uint64_t)boot_cap, 1, 0, 0, 0, 0);
    (void)event_wait();
    cell_exit(1);
}
