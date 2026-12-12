/* tests/space: the M2 test of spaces (docs/m2.md 4, 5). The heap through the
 * runtime: a record that spans three blocks, grown on the first boot and
 * found on the next. The five ops and their refusals through the raw ring,
 * below the runtime's calls: the heap's windows, a space created under the
 * default store and opened through it by its id, and through no other,
 * windows back to back, a grow, a window in the extent range, what the
 * fault slot carries of SPACE_OPEN and CAP_DROP, a READ-only capability
 * refused for GROW and COMMIT, a COMMIT with nothing dirty, a COMMIT of a
 * new space whose owner is new refused, and CAP_DROP freeing windows. Then another space through
 * the runtime: mapped at a slot in the high half, written across two blocks, committed without
 * SYNC, closed, opened by id and read back; the COMMITTED event comes at
 * once when the cell waits, and within SYS_FLUSH_NS when it stays busy.
 * Every boot adds two spaces to the store. */
#include "cell/cell.h"
#include "cell/task.h"

#define SAY(s)    cell_write(s, sizeof s - 1)
#define IPA(p)    ((uint64_t)(uintptr_t)(p))
#define SLOT(i)   ((int64_t)(SYS_SPACE_VA + (i) * SYS_BLOCK_SIZE))
#define EXTENT(i) ((int64_t)(SYS_EXTENT_VA + (i) * SYS_BLOCK_SIZE))
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

/* The heap's record: 4 MiB and a word, so that it ends in block 2. */
#define RECORD_WORDS (2 * SYS_BLOCK_SIZE / 8 + 2)
#define BLOCK_WORDS  (SYS_BLOCK_SIZE / 8)

static void fail(const char* what) {
    SAY("space: FAILED: ");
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

/* ticks as microseconds */
static void put_us(uint64_t ticks) {
    put_u64(ticks * 1000000 / cell_ticks_per_second());
    SAY(" us");
}

static int64_t map(
    int64_t h, uint64_t first, uint64_t count, uint64_t va, struct sys_space_info* info) {
    return hcall(SYS_OP_SPACE_MAP, (uint64_t)h, first, count, IPA(info), 0, va);
}

static int64_t commit(uint32_t flags, const int64_t* handles, uint64_t count) {
    return hcall_flags(SYS_OP_COMMIT, flags, IPA(handles), count, 0, 0, 0, 0);
}

/* The heap: one block at first, three once the record is in it. On the
 * first boot the record is allocated and the heap grows under it, blocks
 * 1 and 2 at the windows after block 0's; on the next, the runtime mapped
 * all three at init, in the same order. */
static int heap_record(void) {
    int       first_boot = 0;
    uint64_t* r = cell_root();
    if (r == NULL) {
        first_boot = 1;
        r = cell_palloc(RECORD_WORDS * 8);
        EXPECT(r == (uint64_t*)(SYS_HEAP_VA + 64), "the first record right after the header");
        cell_set_root(r);
        r[0] = 0x1234;
        r[BLOCK_WORDS] = 0x2345;      /* block 1 */
        r[RECORD_WORDS - 1] = 0x3456; /* block 2 */
        uint64_t* next = cell_palloc(1);
        EXPECT(next == r + RECORD_WORDS, "the next allocation follows the record, 16-byte aligned");
        SAY("space: the heap grew to three blocks under a record\n");
    }
    EXPECT(r == cell_root() && r == (uint64_t*)(SYS_HEAP_VA + 64), "the root record");
    EXPECT(
        r[0] == 0x1234 && r[BLOCK_WORDS] == 0x2345 && r[RECORD_WORDS - 1] == 0x3456,
        "the record across three blocks");
    return first_boot;
}

/* The COMMITTED event for a transaction, after tx; the oldest unread event
 * must be it. The flushed generation. */
static uint64_t committed_event(int64_t tx) {
    const struct sys_event* e = cell_event_next();
    EXPECT(e != NULL, "an event");
    EXPECT(
        e->kind == SYS_EVENT_COMMITTED && e->size == 8 && e->endpoint == 0 && e->ncaps == 0
            && e->seq == 0,
        "the COMMITTED event's shape");
    uint64_t flushed = *(const uint64_t*)e->payload;
    EXPECT(flushed >= (uint64_t)tx, "the flushed generation covers the transaction");
    cell_event_done();
    return flushed;
}

/* A space through the runtime: a run of slots from SYS_SPACE_VA. Its
 * commits come without SYNC: the first is flushed as soon as the cell
 * waits, since nothing else can run, the second at the tick while the
 * cell stays busy. */
static void runtime_space(int64_t gen) {
    uint64_t  id[2];
    int64_t   sp = cell_space_create(cell_store_handle(), 2, 0, id);
    uint64_t* w = cell_space_map(sp, 0, 2);
    EXPECT(sp > 0 && w == (uint64_t*)SYS_SPACE_VA, "two blocks at the first slots");
    EXPECT(cell_space_map(sp, 0, 1) == NULL, "a block mapped twice through one handle");
    w[0] = 11;
    w[BLOCK_WORDS] = 22;
    w[2 * BLOCK_WORDS - 1] = 33;
    uint64_t t0 = cell_ticks();
    int64_t  tx = cell_commit(&sp, 1, 0);
    uint64_t t1 = cell_ticks();
    EXPECT(tx > gen, "a commit of two blocks");
    EXPECT(cell_event_next() == NULL, "no event before the flush");
    (void)cell_wait(); /* nothing else can run: Bedrock flushes now */
    uint64_t t2 = cell_ticks();
    uint64_t flushed = committed_event(tx);
    SAY("space: COMMIT of 2 blocks without SYNC took ");
    put_us(t1 - t0);
    SAY("; its event came ");
    put_us(t2 - t1);
    SAY(" later, at the wait\n");
    EXPECT(cell_space_close(sp) == 0, "closing the mapping");
    EXPECT(cell_space_map(sp, 0, 1) == NULL, "a closed handle");
    sp = cell_space_open(cell_store_handle(), id);
    w = cell_space_map(sp, 0, 2);
    EXPECT(sp > 0 && w == (uint64_t*)SYS_SPACE_VA, "the slots free again, the blocks read back");
    EXPECT(w[0] == 11 && w[BLOCK_WORDS] == 22 && w[2 * BLOCK_WORDS - 1] == 33, "as committed");

    /* Written again and committed without SYNC while the cell keeps busy:
     * the flush comes at the tick, SYS_FLUSH_NS away; three are the bound
     * for the host's jitter. */
    w[0] = 44;
    tx = cell_commit(&sp, 1, 0);
    EXPECT(tx > (int64_t)flushed, "a second commit");
    t1 = cell_ticks();
    uint64_t slice = cell_ticks_per_second() / (1000000000 / SYS_FLUSH_NS);
    while (cell_event_next() == NULL && cell_ticks() - t1 < 3 * slice) {}
    t2 = cell_ticks();
    EXPECT(cell_event_next() != NULL, "the flush came at the tick");
    (void)committed_event(tx);
    SAY("space: COMMIT of 1 block without SYNC, the cell busy: its event came ");
    put_us(t2 - t1);
    SAY(" later, at the tick\n");

    /* Committed without SYNC again and again, with no wait between: each
     * flush tells the cell of what it made durable while the cell commits
     * into the next one (docs/m3.md 3). A fifth of a second, in which
     * several flushes end; one event is the bound. Then the last one's. */
    uint64_t commits = 0;
    uint64_t events = 0;
    t1 = cell_ticks();
    while (cell_ticks() - t1 < cell_ticks_per_second() / 5) { /* Bound: the counter runs */
        w[0]++;
        tx = cell_commit(&sp, 1, 0);
        EXPECT(tx > 0, "a commit in the loop");
        commits++;
        const struct sys_event* e = cell_event_next();
        if (e != NULL) {
            EXPECT(e->kind == SYS_EVENT_COMMITTED, "a COMMITTED in the loop");
            flushed = *(const uint64_t*)e->payload; /* it may be the last commit's already */
            cell_event_done();
            events++;
        }
    }
    EXPECT(events != 0, "a COMMITTED while the cell keeps committing");
    for (uint32_t i = 0; i < 4 && flushed < (uint64_t)tx; i++) { /* Bound: two flushes */
        const struct sys_event* e = cell_event_wait();
        EXPECT(e->kind == SYS_EVENT_COMMITTED, "the last COMMITTED");
        flushed = *(const uint64_t*)e->payload;
        cell_event_done();
    }
    EXPECT(flushed >= (uint64_t)tx, "the last commit of the loop on the drive");
    SAY("space: ");
    put_u64(commits);
    SAY(" commits without SYNC back to back, ");
    put_u64(events);
    SAY(" COMMITTED meanwhile\n");
    EXPECT(cell_space_close(sp) == 0, "closing it again");
    SAY("space: a space mapped, written, committed, closed and read back\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t               heap = (int64_t)boot->heap;
    struct sys_space_info info;
    EXPECT(heap > 0, "the boot info has no heap");
    int first_boot = heap_record();
    EXPECT(
        map(heap, 0, 1, SYS_HEAP_VA, &info) == SYS_E_INVALID,
        "the heap's block, mapped by the runtime at init, mapped twice through one handle");
    EXPECT(
        map(heap, 3, 1, SYS_HEAP_VA + 3 * SYS_BLOCK_SIZE, &info) == SYS_E_INVALID,
        "a block past the end");
    EXPECT(map(heap, 0, 0, SYS_HEAP_VA, &info) == SYS_E_INVALID, "no blocks");

    /* The heap holds windows 0 to 2. A space is made under an owner, the
     * default store, and opened through it (docs/store_plan.md 13). */
    uint64_t store = (uint64_t)cell_store_handle();
    uint64_t id[2] = { 0, 0 };
    int64_t  h = hcall(SYS_OP_SPACE_CREATE, 4, 0, IPA(id), store, 0, 0);
    EXPECT(h > 0 && (id[0] | id[1]) != 0, "SPACE_CREATE");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 0, 0, IPA(id), store, 0, 0) == SYS_E_INVALID,
        "a space of no blocks");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, SYS_SPACE_BLOCKS_MAX + 1, 0, IPA(id), store, 0, 0)
            == SYS_E_INVALID,
        "a space too large");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 1, 2, IPA(id), store, 0, 0) == SYS_E_INVALID, "an unknown flag");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 1, SYS_SPACE_SYNCED | SYS_SPACE_PRIVATE, IPA(id), store, 0, 0)
            == SYS_E_INVALID,
        "private and synced are exclusive");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 1, 0, 0, store, 0, 0) == SYS_E_BOUNDS,
        "an id pointer outside RAM");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 1, 0, IPA(id), 0, 0, 0) == SYS_E_INVALID, "a space of no owner");
    int64_t store_ro = cell_cap_clone((int64_t)store, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(store_ro > 0, "a READ-only clone of the default store");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 1, 0, IPA(id), (uint64_t)store_ro, 0, 0) == SYS_E_RIGHTS,
        "a space under an owner without WRITE");
    int64_t h2 = hcall(SYS_OP_SPACE_OPEN, store, id[0], id[1], 0, 0, 0);
    EXPECT(h2 > 0 && h2 != h, "SPACE_OPEN by id through its owner");
    EXPECT(
        hcall(SYS_OP_SPACE_OPEN, store, id[0] ^ 1, id[1], 0, 0, 0) == SYS_E_INVALID,
        "an id no space has");
    EXPECT(
        hcall(SYS_OP_SPACE_OPEN, (uint64_t)heap, id[0], id[1], 0, 0, 0) == SYS_E_INVALID,
        "an id through another owner, the same answer");
    EXPECT(
        hcall(SYS_OP_SPACE_OPEN, 0, id[0], id[1], 0, 0, 0) == SYS_E_INVALID,
        "an id alone, the replicator's");
    int64_t h3 = hcall(SYS_OP_SPACE_OPEN, (uint64_t)store_ro, id[0], id[1], 0, 0, 0);
    EXPECT(
        h3 > 0 && map(h3, 0, 1, SLOT(3), &info) == SLOT(3) && info.rights == SYS_RIGHT_READ,
        "through a READ-only owner, READ alone");
    EXPECT(cell_cap_drop(h3) == 0 && cell_cap_drop(store_ro) == 0, "the READ-only handles drop");
    EXPECT(map(h, 0, 1, 0, &info) == SYS_E_INVALID, "missing persistent VA");
    EXPECT(map(h, 0, 1, SYS_WINDOW_IPA, &info) == SYS_E_INVALID, "volatile VA");
    EXPECT(map(h, 0, 1, SYS_HEAP_VA, &info) == SYS_E_INVALID, "another handle in the heap");
    EXPECT(map(h, 0, 1, SLOT(3) + 1, &info) == SYS_E_INVALID, "misaligned VA");
    EXPECT(map(h, 0, 2, SLOT(SYS_SPACE_SLOTS - 1), &info) == SYS_E_INVALID, "range past slots");
    EXPECT(map(h, 0, 1, UINT64_MAX & ~(SYS_BLOCK_SIZE - 1), &info) == SYS_E_INVALID, "wrapped end");
    EXPECT(map(h, 0, 4, SLOT(3), &info) == SLOT(3), "four blocks at the requested VA");
    EXPECT(
        info.blocks == 4 && info.generation == 0 && info.id[0] == id[0] && info.id[1] == id[1],
        "the new space's info");
    EXPECT(map(h2, 1, 2, SLOT(2), &info) == SYS_E_INVALID, "overlap with a live grant");
    EXPECT(*(volatile uint64_t*)(uintptr_t)SLOT(3) == 0, "first read through a raw upper VA");
    EXPECT(map(h2, 1, 2, SLOT(7), &info) == SLOT(7), "the same blocks through another handle");
    EXPECT(hcall(SYS_OP_SPACE_GROW, (uint64_t)h, 2, 0, 0, 0, 0) == 6, "SPACE_GROW");
    EXPECT(map(h, 4, 2, SLOT(9), &info) == SLOT(9) && info.blocks == 6, "the grown blocks");
    EXPECT(
        hcall(SYS_OP_SPACE_GROW, (uint64_t)h, 0, 0, 0, 0, 0) == SYS_E_INVALID,
        "growing by nothing");
    SAY("space: created, opened, mapped and grown\n");

    /* The extent range (cell/sys.h, SYS_EXTENT_VA): its last block maps,
     * and nothing past either end. */
    int64_t h4 = hcall(SYS_OP_SPACE_OPEN, store, id[0], id[1], 0, 0, 0);
    EXPECT(h4 > 0, "another handle for the extent range");
    EXPECT(
        map(h4, 0, 1, EXTENT(SYS_EXTENT_BLOCKS), &info) == SYS_E_INVALID, "past the extent range");
    EXPECT(
        map(h4, 0, 2, EXTENT(SYS_EXTENT_BLOCKS - 1), &info) == SYS_E_INVALID,
        "a range past the extent range's end");
    EXPECT(map(h4, 0, 1, EXTENT(0) - SYS_BLOCK_SIZE, &info) == SYS_E_INVALID, "below it");
    EXPECT(map(h4, 0, 1, EXTENT(7) + SYS_PAGE_SIZE, &info) == SYS_E_INVALID, "misaligned in it");
    EXPECT(
        map(h4, 5, 1, EXTENT(SYS_EXTENT_BLOCKS - 1), &info) == EXTENT(SYS_EXTENT_BLOCKS - 1),
        "the extent range's last block");
    EXPECT(
        ((volatile uint64_t*)(uintptr_t)EXTENT(SYS_EXTENT_BLOCKS - 1))[BLOCK_WORDS - 1]
            == ((volatile uint64_t*)(uintptr_t)SLOT(9))[2 * BLOCK_WORDS - 1],
        "a read there is served, zeros as the slots show");

    /* The fault slot (cell/sys.h, "Protocol") carries a SPACE_OPEN by id
     * under an owner and a CAP_DROP of a Space capability. A Memory's
     * drop is refused there and served by the ring. SPACE_OPEN's other
     * forms are refused there as the ring refuses them to this cell:
     * only init or the replicator could tell Bedrock's two refusals apart. */
    int64_t page = cell_mem_create(SYS_PAGE_SIZE);
    EXPECT(page > 0, "a Memory object");
    EXPECT(
        hcall_fault(SYS_OP_CAP_DROP, (uint64_t)page, 0, 0, 0, 0, 0) == SYS_E_INVALID,
        "a Memory capability dropped through the fault slot");
    EXPECT(cell_cap_drop(page) == 0, "and through the ring");
    EXPECT(
        hcall_fault(SYS_OP_SPACE_OPEN, 0, id[0], id[1], 0, 0, 0) == SYS_E_INVALID,
        "an id alone through the fault slot");
    EXPECT(
        hcall_fault(SYS_OP_SPACE_OPEN, store, id[0], id[1], 1, 0, 0) == SYS_E_INVALID,
        "a SPACE_OPEN with d set through the fault slot");
    int64_t h5 = hcall_fault(SYS_OP_SPACE_OPEN, store, id[0], id[1], 0, 0, 0);
    EXPECT(h5 > 0 && h5 != h4, "SPACE_OPEN by id under its owner through the fault slot");
    EXPECT(
        hcall_fault(SYS_OP_SPACE_MAP, (uint64_t)h5, 4, 1, IPA(&info), 0, (uint64_t)EXTENT(8))
            == EXTENT(8),
        "SPACE_MAP in the extent range through the fault slot");
    EXPECT(
        hcall_fault(SYS_OP_CAP_DROP, (uint64_t)h5, 0, 0, 0, 0, 0) == 0
            && hcall_fault(SYS_OP_CAP_DROP, (uint64_t)h4, 0, 0, 0, 0, 0) == 0,
        "Space capabilities dropped through the fault slot");
    SAY("space: the extent range and the fault slot's two ops\n");

    /* A READ-only capability, as another cell would get it: a clone. */
    int64_t ro = cell_cap_clone(h, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(ro > 0, "the READ-only clone");
    EXPECT(cell_cap_clone(h, SYS_RIGHT_WRITE) == SYS_E_RIGHTS, "a clone with WRITE");
    EXPECT(
        hcall(SYS_OP_SPACE_GROW, (uint64_t)ro, 1, 0, 0, 0, 0) == SYS_E_RIGHTS, "GROW through READ");
    int64_t list[2] = { ro, heap };
    EXPECT(commit(SYS_COMMIT_SYNC, list, 2) == SYS_E_RIGHTS, "COMMIT through READ");
    EXPECT(
        map(ro, 0, 1, SLOT(11), &info) == SLOT(11) && info.rights == SYS_RIGHT_READ,
        "a READ-only mapping");
    SAY("space: rights are enforced\n");

    /* The heap's three blocks, written on its first boot, are the only
     * dirty blocks there can be; after that commit nothing is dirty: no
     * transaction, the generation stays. */
    int64_t  both[2] = { heap, h };
    uint64_t t0 = cell_ticks();
    int64_t  gen = commit(SYS_COMMIT_SYNC, both, 2);
    uint64_t t1 = cell_ticks();
    SAY("space: COMMIT with SYNC took ");
    put_us(t1 - t0);
    if (first_boot) {
        SAY(", 3 blocks and the flush\n");
    } else {
        SAY(", the flush of the table alone\n");
    }
    EXPECT(gen >= 1 && commit(0, both, 2) == gen, "COMMIT with nothing dirty");
    EXPECT(commit(0, both, 0) == SYS_E_INVALID, "COMMIT of no spaces");
    EXPECT(commit(0, both, SYS_TX_SPACES_MAX + 1) == SYS_E_INVALID, "COMMIT of too many spaces");
    EXPECT(commit(2, both, 2) == SYS_E_INVALID, "an unknown COMMIT flag");
    int64_t b;
    int64_t a = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &b);
    EXPECT(a > 0, "a Channel");
    list[0] = a;
    EXPECT(commit(0, list, 1) == SYS_E_INVALID, "COMMIT of a Channel");
    uint64_t pid[2];
    int64_t  p = hcall(SYS_OP_SPACE_CREATE, 1, 0, IPA(pid), store, 0, 0);
    int64_t  q = hcall(SYS_OP_SPACE_CREATE, 1, 0, IPA(pid), (uint64_t)p, 0, 0);
    EXPECT(p > 0 && q > 0, "a space under a new space");
    list[0] = q;
    EXPECT(commit(0, list, 1) == SYS_E_INVALID, "COMMIT of a new space whose owner is new");
    EXPECT(cell_cap_drop(q) == 0 && cell_cap_drop(p) == 0, "the two new spaces dropped");
    SAY("space: COMMIT with nothing dirty keeps the generation\n");

    EXPECT(cell_cap_drop(h) == 0, "CAP_DROP");
    EXPECT(map(h, 0, 1, SLOT(3), &info) == SYS_E_INVALID, "a dropped handle");
    EXPECT(map(h2, 0, 1, SLOT(3), &info) == SLOT(3), "the dropped handle's windows are free again");

    runtime_space(gen);

    /* The first write in block 1 has to grow and map a Space while an
     * application request waits. Only the application's flush serves it. */
    int64_t run = cell_space_create((int64_t)store, 1, 0, id);
    EXPECT(run > 0, "a Space for a growable run");
    uint64_t base;
    EXPECT(cell_space_run(run, 2, 1, "run", 3, &base, &info) == 0, "a growable run");
    const volatile struct sys_ring* ring = (const volatile struct sys_ring*)SYS_RING_IPA;
    uint32_t                        pos = ring->head;
    hcall_push(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    *(volatile uint8_t*)(uintptr_t)(base + SYS_BLOCK_SIZE) = 1;
    EXPECT(ring->tail == pos && ring->slots[pos].result == 0, "Space growth served a pending call");
    hcall_flush();
    EXPECT(ring->head == ring->tail && ring->slots[pos].result > 0, "the queued CLOCK result");
    SAY("space: ok\n");
}
