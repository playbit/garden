/* apps/space: the M2 test of spaces (docs/m2.md 4, 5). The heap through the
 * runtime: a record that spans three blocks, grown on the first boot and
 * found on the next. The five ops and their refusals through the raw ring,
 * below the runtime's calls: the heap's windows, a space created and
 * opened by its id, windows back to back, a grow, a READ-only capability
 * refused for GROW and COMMIT, a COMMIT with nothing dirty, and CAP_DROP
 * freeing windows. Then another space through the runtime: mapped at a
 * slot in the high half, written across two blocks, committed, closed,
 * opened by id and read back. Every boot adds two spaces to the store. */
#include "cell/cell.h"

#define SAY(s)    cell_write(s, sizeof s - 1)
#define IPA(p)    ((uint64_t)(uintptr_t)(p))
#define WINDOW(i) ((int64_t)(SYS_SPACE_WINDOW_IPA + (i) * SYS_BLOCK_SIZE))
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

static int64_t map(int64_t h, uint64_t first, uint64_t count, struct sys_space_info* info) {
    return hcall(SYS_OP_SPACE_MAP, (uint64_t)h, first, count, IPA(info), 0, 0);
}

static int64_t commit(uint32_t flags, const int64_t* handles, uint64_t count) {
    return hcall_flags(SYS_OP_COMMIT, flags, IPA(handles), count, 0, 0, 0, 0);
}

/* The heap: one block at first, three once the record is in it. On the
 * first boot the record is allocated and the heap grows under it, blocks
 * 1 and 2 at the windows after block 0's; on the next, the runtime mapped
 * all three at init, in the same order. */
static void heap_record(void) {
    uint64_t* r = cell_root();
    if (r == NULL) {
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
}

/* A space through the runtime: a run of slots from SYS_SPACE_VA. */
static void runtime_space(int64_t gen) {
    uint64_t  id[2];
    int64_t   sp = cell_space_create(2, 0, id);
    uint64_t* w = cell_space_map(sp, 0, 2);
    EXPECT(sp > 0 && w == (uint64_t*)SYS_SPACE_VA, "two blocks at the first slots");
    EXPECT(cell_space_map(sp, 0, 1) == NULL, "a block mapped twice through one handle");
    w[0] = 11;
    w[BLOCK_WORDS] = 22;
    w[2 * BLOCK_WORDS - 1] = 33;
    EXPECT(cell_commit(&sp, 1, SYS_COMMIT_SYNC) > gen, "a commit of two blocks");
    EXPECT(cell_space_close(sp) == 0, "closing the mapping");
    EXPECT(cell_space_map(sp, 0, 1) == NULL, "a closed handle");
    sp = cell_space_open(id);
    w = cell_space_map(sp, 0, 2);
    EXPECT(sp > 0 && w == (uint64_t*)SYS_SPACE_VA, "the slots free again, the blocks read back");
    EXPECT(w[0] == 11 && w[BLOCK_WORDS] == 22 && w[2 * BLOCK_WORDS - 1] == 33, "as committed");
    EXPECT(cell_space_close(sp) == 0, "closing it again");
    SAY("space: a space mapped, written, committed, closed and read back\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t               heap = (int64_t)boot->heap;
    struct sys_space_info info;
    EXPECT(heap > 0, "the boot info has no heap");
    heap_record();
    EXPECT(
        map(heap, 0, 1, &info) == SYS_E_INVALID,
        "the heap's block, mapped by the runtime at init, mapped twice through one handle");
    EXPECT(map(heap, 3, 1, &info) == SYS_E_INVALID, "a block past the end");
    EXPECT(map(heap, 0, 0, &info) == SYS_E_INVALID, "no blocks");

    /* The heap holds windows 0 to 2. */
    uint64_t id[2] = { 0, 0 };
    int64_t  h = hcall(SYS_OP_SPACE_CREATE, 4, 0, IPA(id), 0, 0, 0);
    EXPECT(h > 0 && (id[0] | id[1]) != 0, "SPACE_CREATE");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 0, 0, IPA(id), 0, 0, 0) == SYS_E_INVALID,
        "a space of no blocks");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, SYS_SPACE_BLOCKS_MAX + 1, 0, IPA(id), 0, 0, 0) == SYS_E_INVALID,
        "a space too large");
    EXPECT(hcall(SYS_OP_SPACE_CREATE, 1, 2, IPA(id), 0, 0, 0) == SYS_E_INVALID, "an unknown flag");
    EXPECT(
        hcall(SYS_OP_SPACE_CREATE, 1, 0, 0, 0, 0, 0) == SYS_E_BOUNDS, "an id pointer outside RAM");
    int64_t h2 = hcall(SYS_OP_SPACE_OPEN, id[0], id[1], 0, 0, 0, 0);
    EXPECT(h2 > 0 && h2 != h, "SPACE_OPEN by id");
    EXPECT(
        hcall(SYS_OP_SPACE_OPEN, id[0] ^ 1, id[1], 0, 0, 0, 0) == SYS_E_INVALID,
        "an id no space has");
    EXPECT(map(h, 0, 4, &info) == WINDOW(3), "four blocks right after the heap's windows");
    EXPECT(
        info.blocks == 4 && info.generation == 0 && info.id[0] == id[0] && info.id[1] == id[1],
        "the new space's info");
    EXPECT(map(h2, 1, 2, &info) == WINDOW(7), "the same blocks through another handle");
    EXPECT(hcall(SYS_OP_SPACE_GROW, (uint64_t)h, 2, 0, 0, 0, 0) == 6, "SPACE_GROW");
    EXPECT(map(h, 4, 2, &info) == WINDOW(9) && info.blocks == 6, "the grown blocks");
    EXPECT(
        hcall(SYS_OP_SPACE_GROW, (uint64_t)h, 0, 0, 0, 0, 0) == SYS_E_INVALID,
        "growing by nothing");
    SAY("space: created, opened, mapped and grown\n");

    /* A READ-only capability, as another cell would get it. */
    int64_t b;
    int64_t a = cell_channel_create(&b);
    EXPECT(
        a > 0 && cell_msg_send(a, NULL, 0, h, SYS_RIGHT_READ) == 0,
        "sending a READ-only capability");
    const struct sys_event* e = cell_event_wait();
    int64_t                 ro = (int64_t)e->cap;
    cell_event_done();
    EXPECT(ro > 0, "the capability arrived");
    EXPECT(
        hcall(SYS_OP_SPACE_GROW, (uint64_t)ro, 1, 0, 0, 0, 0) == SYS_E_RIGHTS, "GROW through READ");
    int64_t list[2] = { ro, heap };
    EXPECT(commit(SYS_COMMIT_SYNC, list, 2) == SYS_E_RIGHTS, "COMMIT through READ");
    EXPECT(
        map(ro, 0, 1, &info) == WINDOW(11) && info.rights == SYS_RIGHT_READ, "a READ-only mapping");
    SAY("space: rights are enforced\n");

    /* The heap's three blocks, written on its first boot, are the only
     * dirty blocks there can be; after that commit nothing is dirty: no
     * transaction, the generation stays. */
    int64_t both[2] = { heap, h };
    int64_t gen = commit(SYS_COMMIT_SYNC, both, 2);
    EXPECT(gen >= 1 && commit(0, both, 2) == gen, "COMMIT with nothing dirty");
    EXPECT(commit(0, both, 0) == SYS_E_INVALID, "COMMIT of no spaces");
    EXPECT(commit(0, both, SYS_TX_SPACES_MAX + 1) == SYS_E_INVALID, "COMMIT of too many spaces");
    EXPECT(commit(2, both, 2) == SYS_E_INVALID, "an unknown COMMIT flag");
    list[0] = a;
    EXPECT(commit(0, list, 1) == SYS_E_INVALID, "COMMIT of a Channel");
    SAY("space: COMMIT with nothing dirty keeps the generation\n");

    EXPECT(cell_cap_drop(h) == 0, "CAP_DROP");
    EXPECT(map(h, 0, 1, &info) == SYS_E_INVALID, "a dropped handle");
    EXPECT(map(h2, 0, 1, &info) == WINDOW(3), "the dropped handle's windows are free again");

    runtime_space(gen);
    SAY("space: ok\n");
}
