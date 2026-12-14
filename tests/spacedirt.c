/* tests/spacedirt: one space written by cells of several slots past what
 * one COMMIT writes (bedrock/space.c, SPACE_DIRTY_MAX; cell/sys.h,
 * SYS_DIRTY_SHARE and SYS_OP_COMMIT). Four of it on one line are four
 * slots, each with its own share of 256 huge units dirty, and they share
 * the binary's default store. They take numbers from a word of the
 * store's block 0; the first grows the store to 1,025 blocks; then in
 * turn the first three store a byte into 256 blocks each, block 0 and
 * 768 dirty, and the fourth into 256 of its own, which Bedrock ends at its
 * 256th: the store holds 1,024 dirty blocks, every slot's together, and
 * one more would make a COMMIT of it more than the store takes. The third
 * then checks COMMIT: a COMMIT of the store and a space of its own with
 * one dirty block, 1,025, is SYS_E_FULL and leaves both dirty; the space
 * alone commits; the store alone, 1,024 blocks of four slots' writes,
 * commits. The third checks each tag before and after publication.
 * Run at 2,048 MiB to spill with 512 huge units, or at 8,192 MiB for
 * the resident case. Use a fresh store for the ticket counters.
 *   ./run.sh incognito=1 mem=2048 _build/tests/spacedirt.bin
 *     _build/tests/spacedirt.bin _build/tests/spacedirt.bin
 *     _build/tests/spacedirt.bin */
#include "cell/cell.h"

#define CELLS  4
#define RANGE  256                 /* blocks a cell stores into, a slot's share */
#define BLOCKS (1 + CELLS * RANGE) /* the store's blocks: block 0, then the ranges */
#define WAIT_S 30                  /* the longest a cell waits for another */
#define SAY(s) cell_write(s, sizeof s - 1)

/* The words the cells share, at the start of the store's block 0. */
struct shared {
    uint64_t tickets; /* numbers taken */
    uint64_t ready;   /* 1 after growth, 2 once the publication observer is ready */
    uint64_t turn;    /* next writer, then CELLS just before publication */
    uint64_t attempt; /* the last one's stores begun, the first 1: 256 once 255 landed */
};

static void fail(const char* what) {
    SAY("spacedirt: FAILED: ");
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

/* Until *word is at least want, or WAIT_S seconds have gone. */
static void wait_for(const uint64_t* word, uint64_t want, const char* what) {
    uint64_t end = cell_ticks() + WAIT_S * cell_ticks_per_second();
    while (__atomic_load_n(word, __ATOMIC_SEQ_CST) < want) {
        if (cell_ticks() > end) {
            fail(what);
        }
    }
}

/* Watch the committed block through publication. The gap between two
 * completed calls includes scheduling as well as time waiting for the lock. */
static void observe(int64_t store, struct shared* s) {
    wait_for(&s->turn, CELLS, "publication");
    int64_t h = cell_cap_clone(store, SYS_RIGHT_READ);
    cell_assert(h > 0);
    uint64_t va = cell_space_reserve(h, 1);
    cell_assert(va && !cell_space_snapshot_at(h, 0, 1, va, NULL));
    const volatile struct shared* old = (const volatile struct shared*)(uintptr_t)va;
    cell_assert(!old->tickets);
    uint64_t start = cell_ticks(), last = start, longest = 0, count = 0;
    __atomic_store_n(&s->ready, 2, __ATOMIC_SEQ_CST);
    for (;;) {
        cell_assert(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0);
        uint64_t now = cell_ticks();
        if (now - start > WAIT_S * cell_ticks_per_second())
            fail("publication progress");
        if (now - last > longest)
            longest = now - last;
        last = now;
        count++;
        const struct sys_event* e = cell_event_next();
        if (!e)
            continue;
        bool revision = e->kind == SYS_EVENT_REVISION;
        cell_event_done();
        if (revision)
            break;
    }
    cell_assert(!old->tickets && s->tickets == CELLS);
    cell_assert(!cell_space_close(h));
    SAY("spacedirt: calls until revision ");
    put_u64(count);
    SAY(", longest gap us ");
    put_u64(longest * 1000000 / cell_ticks_per_second());
    SAY("\n");
}

/* The third cell, after its own stores: COMMIT at the store's 1,024. */
static void check(int64_t store, struct shared* s) {
    wait_for(&s->attempt, RANGE, "the last cell's 256th store");
    uint64_t id[2];
    int64_t  mine = cell_space_create(store, 1, 0, id); /* under the store, born at its commit */
    uint8_t* p = mine > 0 ? cell_space_map(mine, 0, 1) : NULL;
    if (p == NULL) {
        fail("a space of its own maps");
    }
    p[0] = 1;
    int64_t both[2] = { store, mine };
    if (cell_commit(both, 2, 0) != SYS_E_FULL) {
        fail("a COMMIT of the store and a space of its own, 1,025 blocks, is SYS_E_FULL");
    }
    SAY("spacedirt: a COMMIT of the store, 1024 dirty blocks, and a space of its own, 1: "
        "SYS_E_FULL\n");
    if (cell_commit(&mine, 1, 0) <= 0) {
        fail("the space of its own commits alone");
    }
    SAY("spacedirt: the space of its own alone: committed\n");
    /* The last cell's 256th store, refused, before the store is committed:
     * a margin and not a handshake, since a cell sees no other slot's end
     * without a capability to it. Its attempt was written right before the
     * store, so the store has only to reach Bedrock's lock within two seconds;
     * one that came after the commit would find the store clean, go
     * through, and the last cell would say so and exit 1. */
    uint64_t end = cell_ticks() + 2 * cell_ticks_per_second();
    while (cell_ticks() < end) {}
    cell_space_unmap(store); /* replace the third writer's range with the full view */
    s = cell_space_map(store, 0, BLOCKS);
    if (!s)
        fail("the shared range maps");
    const volatile uint8_t* tags = (const volatile uint8_t*)s + SYS_BLOCK_SIZE;
    for (unsigned pass = 0; pass < 2; pass++) {
        if (pass) {
            __atomic_store_n(&s->turn, CELLS, __ATOMIC_SEQ_CST);
            wait_for(&s->ready, 2, "the publication observer");
            if (cell_commit(&store, 1, SYS_COMMIT_SYNC) <= 0)
                fail("the store commits alone");
        }
        for (uint64_t b = 0; b < BLOCKS - 1; b++) {
            if (tags[b * SYS_BLOCK_SIZE] != (b < BLOCKS - 2))
                fail(pass ? "committed tag" : "live tag");
        }
    }
    SAY("spacedirt: the store alone, 1024 dirty blocks of four slots: committed\n");
    SAY("spacedirt: ok\n");
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t        store = (int64_t)boot->store;
    struct shared* s = cell_space_map(store, 0, 1);
    if (s == NULL) {
        fail("the store's block 0 maps");
    }
    uint64_t t = __atomic_fetch_add(&s->tickets, 1, __ATOMIC_SEQ_CST);
    if (t >= CELLS) {
        fail("the store holds an earlier run's numbers: run with incognito=1");
    }
    if (t == 0) {
        if (cell_space_grow(store, BLOCKS - 1) != BLOCKS) {
            fail("the store grows to 1,025 blocks");
        }
        __atomic_store_n(&s->ready, 1, __ATOMIC_SEQ_CST);
    }
    wait_for(&s->ready, 1, "the store grown");
    uint8_t* p = cell_space_map(store, 1 + t * RANGE, RANGE);
    if (p == NULL) {
        fail("its 256 blocks map");
    }
    wait_for(&s->turn, t, "its turn");
    if (t == CELLS - 1) {
        SAY("spacedirt: the last cell, the store at 769 dirty blocks: a byte into each of its "
            "256, which Bedrock ends at the 256th\n");
        for (uint64_t b = 0; b < RANGE; b++) {
            __atomic_store_n(&s->attempt, b + 1, __ATOMIC_SEQ_CST);
            p[b * SYS_BLOCK_SIZE] = 1;
        }
        fail("every store of the last cell went through");
    }
    for (uint64_t b = 0; b < RANGE; b++) {
        p[b * SYS_BLOCK_SIZE] = 1;
    }
    SAY("spacedirt: cell ");
    put_u64(t);
    SAY(": 256 blocks of the store dirty\n");
    __atomic_store_n(&s->turn, t + 1, __ATOMIC_SEQ_CST);
    if (t == 0) {
        /* The third writer starts with the 512-frame pool dirty.
         * Time a peer doorbell while each new store needs a spill. */
        wait_for(&s->turn, 2, "the third writer");
        uint64_t start = cell_ticks(), longest = 0, count = 0;
        while (__atomic_load_n(&s->turn, __ATOMIC_SEQ_CST) == 2) {
            uint64_t before = cell_ticks();
            if (before - start > WAIT_S * cell_ticks_per_second())
                fail("peer progress");
            cell_assert(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0);
            uint64_t elapsed = cell_ticks() - before;
            if (elapsed > longest)
                longest = elapsed;
            count++;
        }
        SAY("spacedirt: peer calls ");
        put_u64(count);
        SAY(", longest us ");
        put_u64(longest * 1000000 / cell_ticks_per_second());
        SAY("\n");
    }
    if (t == 1)
        observe(store, s);
    if (t == CELLS - 2) {
        check(store, s);
    }
    cell_exit(0);
}
