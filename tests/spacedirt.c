/* Two copies on a fresh store. One fills a single transaction and the
 * other times doorbells through spill and publication, holding a snapshot.
 * ./run.sh incognito=1 _build/tests/spacedirt.bin _build/tests/spacedirt.bin */
#include "cell/cell.h"

#define LIMIT  1024
#define WAIT_S 30
#define SAY(s) cell_write(s, sizeof s - 1)

struct shared {
    uint64_t tickets;
    uint64_t full_pool;
    uint64_t timing;
    uint64_t filled;
    uint64_t ready;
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
    wait_for(&s->full_pool, 1, "pool pressure");
    uint64_t start = cell_ticks(), longest = 0, count = 0;
    do {
        uint64_t before = cell_ticks();
        cell_assert(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0);
        uint64_t elapsed = cell_ticks() - before;
        if (elapsed > longest)
            longest = elapsed;
        if (!count++)
            __atomic_store_n(&s->timing, 1, __ATOMIC_SEQ_CST);
        if (before - start > WAIT_S * cell_ticks_per_second())
            fail("writer progress");
    } while (!__atomic_load_n(&s->filled, __ATOMIC_SEQ_CST));
    SAY("spacedirt: peer calls ");
    put_u64(count);
    SAY(", longest us ");
    put_u64(longest * 1000000 / cell_ticks_per_second());
    SAY("\n");

    wait_for(&s->filled, 2, "pre-publication checks");
    int64_t h = cell_cap_clone(store, SYS_RIGHT_READ);
    cell_assert(h > 0);
    uint64_t va = cell_space_reserve(h, 1);
    cell_assert(va && !cell_space_snapshot_at(h, 0, 1, va, NULL));
    const volatile struct shared* old = (const volatile struct shared*)(uintptr_t)va;
    cell_assert(!old->tickets);
    start = cell_ticks();
    uint64_t last = start;
    longest = count = 0;
    __atomic_store_n(&s->ready, 1, __ATOMIC_SEQ_CST);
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
    cell_assert(!old->tickets && s->tickets == 2);
    cell_assert(!cell_space_close(h));
    SAY("spacedirt: calls until revision ");
    put_u64(count);
    SAY(", longest gap us ");
    put_u64(longest * 1000000 / cell_ticks_per_second());
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t        store = (int64_t)boot->store;
    struct shared* s = cell_space_map(store, 0, 1);
    cell_assert(s != NULL);
    uint64_t ticket = __atomic_fetch_add(&s->tickets, 1, __ATOMIC_SEQ_CST);
    if (ticket == 1) {
        observe(store, s);
        return;
    }
    cell_assert(!ticket && cell_space_grow(store, LIMIT) == LIMIT + 1);
    uint32_t* tags = cell_space_map(store, 1, LIMIT);
    cell_assert(tags != NULL);
    const uint64_t stride = SYS_BLOCK_SIZE / sizeof *tags;
    for (uint32_t i = 0; i < LIMIT - 1; i++) {
        if (i == SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE) {
            __atomic_store_n(&s->full_pool, 1, __ATOMIC_SEQ_CST);
            wait_for(&s->timing, 1, "peer progress");
        }
        tags[i * stride] = i + 1;
    }
    __atomic_store_n(&s->filled, 1, __ATOMIC_SEQ_CST);
    /* Block zero and 1..1023 are pending. Refuse a new position before
     * granting WRITE, but still allow a rewrite in the full set. */
    cell_assert(cell_space_prepare(tags + (LIMIT - 1) * stride) == SYS_E_FULL);
    cell_assert(!cell_space_prepare(tags) && tags[0] == 1);
    tags[0] = LIMIT;
    uint64_t id[2];
    int64_t  mine = cell_space_create(store, 1, 0, id);
    uint8_t* p = cell_space_map(mine, 0, 1);
    cell_assert(p != NULL);
    *p = 57;
    int64_t both[] = { store, mine };
    cell_assert(cell_commit(both, 2, 0) == SYS_E_FULL && *p == 57);
    cell_assert(cell_commit(&mine, 1, SYS_COMMIT_SYNC) > 0);
    cell_assert(!cell_space_close(mine));
    mine = cell_space_open(store, id);
    p = cell_space_map(mine, 0, 1);
    cell_assert(p && *p == 57);
    for (unsigned pass = 0; pass < 2; pass++) {
        if (pass) {
            __atomic_store_n(&s->filled, 2, __ATOMIC_SEQ_CST);
            wait_for(&s->ready, 1, "publication observer");
            cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
        }
        for (uint32_t i = 0; i < LIMIT; i++) {
            uint32_t expected = !i ? LIMIT : i == LIMIT - 1 ? 0 : i + 1;
            cell_assert(((volatile uint32_t*)tags)[i * stride] == expected);
        }
    }
    SAY("spacedirt: ok, refused 1025 and verified 1024 before and after publication\n");
}
