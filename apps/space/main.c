/* apps/space: the M2 step 4 test: the five space ops and their refusals
 * through the raw ring (docs/m2.md 5), before the runtime maps anything
 * (step 5). The heap from the boot info, a space created and opened by its
 * id, windows back to back, a grow, a READ-only capability refused for GROW
 * and COMMIT, a COMMIT with nothing dirty, and CAP_DROP freeing windows.
 * Every boot adds one space to the store. */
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

void cell_main(const struct sys_boot_info* boot) {
    int64_t               heap = (int64_t)boot->heap;
    struct sys_space_info info;
    EXPECT(heap > 0, "the boot info has no heap");
    EXPECT(map(heap, 0, 1, &info) == WINDOW(0), "the heap's block at the first window");
    EXPECT(
        info.blocks == 1 && info.rights == (SYS_RIGHT_READ | SYS_RIGHT_WRITE) && info.flags == 0,
        "the heap's info");
    EXPECT(map(heap, 0, 1, &info) == SYS_E_INVALID, "a block mapped twice through one handle");
    EXPECT(map(heap, 1, 1, &info) == SYS_E_INVALID, "a block past the end");
    EXPECT(map(heap, 0, 0, &info) == SYS_E_INVALID, "no blocks");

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
    EXPECT(map(h, 0, 4, &info) == WINDOW(1), "four blocks right after the heap's window");
    EXPECT(
        info.blocks == 4 && info.generation == 0 && info.id[0] == id[0] && info.id[1] == id[1],
        "the new space's info");
    EXPECT(map(h2, 1, 2, &info) == WINDOW(5), "the same blocks through another handle");
    EXPECT(hcall(SYS_OP_SPACE_GROW, (uint64_t)h, 2, 0, 0, 0, 0) == 6, "SPACE_GROW");
    EXPECT(map(h, 4, 2, &info) == WINDOW(7) && info.blocks == 6, "the grown blocks");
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
        map(ro, 0, 1, &info) == WINDOW(9) && info.rights == SYS_RIGHT_READ, "a READ-only mapping");
    SAY("space: rights are enforced\n");

    /* Nothing is dirty: no transaction, the generation stays. */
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
    EXPECT(map(h2, 0, 1, &info) == WINDOW(1), "the dropped handle's windows are free again");
    SAY("space: ok\n");
}
