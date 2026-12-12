/* tests/pressure: the pool under shadows (docs/revisions.md 3). A space
 * mapped, CLEAN of its blocks loaded and then a byte stored in each of
 * its first DIRTY: the loaded blocks and the stores' blocks and shadows
 * fill the huge units, which hold every block but a space's block 0,
 * whose units are the small ones, and the last stores find no free unit
 * for a shadow and take an earlier store's. The stores are fewer than a
 * share of the pool may hold uncommitted (cell/sys.h, SYS_DIRTY_SHARE),
 * so clean blocks fill the rest. Then a snapshot of block 0, which maps
 * its small shadow and takes nothing; a snapshot mapping of the last
 * block stored into, which got no shadow: its committed revision is read
 * into a unit that becomes its shadow, taking a shadow no window maps
 * (docs/snapshots.md 2); the first store to a fresh space's block 1,
 * whose load takes a shadow's unit too, since a shadow is given up before
 * a clean block is evicted (docs/project.md 10; Bedrock's pool line says none
 * was); a commit of all of it, whose line says how many blocks were
 * hashed without a shadow; the blocks read back from the drive: block 1,
 * whose shadow a later store took, the last block stored into, block 0
 * diffed by its shadow under the snapshot, and the fresh space's; and
 * last, a snapshot under a read-only window after the writer closed,
 * which maps the shadow the writer's snapshot made, so that a writable
 * map after it finds the unit without snapshot windows of its own. */
#include "cell/cell.h"

#define UNITS (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE) /* the huge units of 2,048 MiB, 512 */
#define DIRTY (UNITS * 2 / 5) /* 204 blocks stored into: block 0 and 203 huge ones */
#define SHORT 8               /* of them the last stores, which find no free unit for a shadow */
/* The blocks loaded first: so many that the stores' blocks and shadows
 * fill the rest of the huge units but for SHORT shadows. 122. */
#define CLEAN  (UNITS - 2 * (DIRTY - 1) + 2 * SHORT)
#define BLOCKS (DIRTY + CLEAN) /* the clean ones after the stored ones */
#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static void put_i64(int64_t v) {
    char     buf[21];
    uint64_t i = sizeof buf;
    uint64_t u = v < 0 ? (uint64_t)-v : (uint64_t)v;
    do {
        buf[--i] = (char)('0' + u % 10);
        u /= 10;
    } while (u != 0);
    if (v < 0) {
        buf[--i] = '-';
    }
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what) {
    SAY("pressure: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Block index of the space with id, through a snapshot of its own: the
 * byte the commit wrote, and a zero beside it. */
static void read_back(const uint64_t id[2], uint64_t index, const char* what) {
    int64_t h = cell_space_open(cell_store_handle(), id);
    EXPECT(h > 0, "the space by id for the read-back");
    uint64_t va = cell_space_reserve(h, 1);
    EXPECT(va != 0 && cell_space_snapshot_at(h, index, 1, va, NULL) == 0, "the read-back maps");
    const uint8_t* b = (const uint8_t*)(uintptr_t)va;
    EXPECT(b[0] == 1 && b[1] == 0, "the read-back's bytes");
    EXPECT(cell_space_close(h) == 0, "the read-back closes");
    SAY("pressure: read back: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t id[2];
    int64_t  big = cell_space_create(cell_store_handle(), BLOCKS, 0, id);
    EXPECT(big > 0, "a space of 326 blocks");
    uint8_t* p = cell_space_map(big, 0, BLOCKS);
    EXPECT(p != NULL, "the space maps");
    for (uint64_t b = DIRTY; b < BLOCKS; b++) {
        EXPECT(((volatile uint8_t*)p)[b * SYS_BLOCK_SIZE] == 0, "a loaded block reads zero");
    }
    for (uint64_t b = 0; b < DIRTY; b++) {
        p[b * SYS_BLOCK_SIZE] = 1;
    }
    SAY("pressure: 122 blocks loaded, then a byte in each of 204: blocks and their shadows fill "
        "the huge units\n");
    int64_t again = cell_space_open(
        cell_store_handle(), id); /* a handle of its own for the snapshots */
    EXPECT(again > 0, "the space by id");
    uint64_t va0 = cell_space_reserve(again, 1);
    EXPECT(
        va0 != 0 && cell_space_snapshot_at(again, 0, 1, va0, NULL) == 0, "a snapshot of block 0");
    EXPECT(((const uint8_t*)(uintptr_t)va0)[0] == 0, "block 0's snapshot is the committed zeros");
    SAY("pressure: a snapshot of block 0 mapped, onto its shadow\n");
    uint64_t va = cell_space_reserve(again, 1);
    EXPECT(va != 0, "room for the snapshot");
    int64_t r = cell_space_snapshot_at(again, DIRTY - 1, 1, va, NULL);
    if (r != 0) {
        SAY("pressure: the snapshot refused with ");
        put_i64(r);
        SAY("\n");
        fail("a snapshot of the last block maps under the shadows");
    }
    SAY("pressure: a snapshot of the last block mapped: its revision read into a unit that is its"
        " shadow now\n");
    uint64_t id2[2];
    int64_t  fresh = cell_space_create(cell_store_handle(), 2, 0, id2);
    EXPECT(fresh > 0, "a fresh space");
    uint8_t* q = cell_space_map(fresh, 1, 1); /* block 1: a huge unit */
    EXPECT(q != NULL, "the fresh space maps under the shadows");
    q[0] = 1;
    SAY("pressure: a fresh space's block 1 mapped and written, on a shadow's unit\n");
    int64_t both[2] = { big, fresh };
    EXPECT(cell_commit(both, 2, 0) > 0, "the commit of both spaces");
    EXPECT(cell_space_close(again) == 0, "the snapshot closes");
    /* The committed bytes, from the drive: block 1, whose shadow a later
     * store's load took, the last block stored into, block 0, diffed by the
     * shadow its snapshot mapped, and the fresh space's block. */
    read_back(id, 1, "block 1, its shadow evicted");
    read_back(id, DIRTY - 1, "the last block, its shadow read from the drive");
    read_back(id, 0, "block 0, diffed by its shadow under a snapshot");
    read_back(id2, 1, "the fresh space's block");
    /* A snapshot under a read-only window after the writer closed: the fresh
     * space, clean now, with its writable window and a READ clone's beside
     * it. The first snapshot copies, under the writer; the writer's handle
     * closes; the second maps that shadow, not the unit, so that the writable
     * map after it has no snapshot windows to split off. */
    int64_t ro = cell_cap_clone(fresh, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(ro > 0 && cell_space_map(ro, 1, 1) != NULL, "a read-only window beside the writer's");
    int64_t  s1 = cell_space_open(cell_store_handle(), id2);
    uint64_t v1 = s1 > 0 ? cell_space_reserve(s1, 1) : 0;
    EXPECT(v1 != 0 && cell_space_snapshot_at(s1, 1, 1, v1, NULL) == 0, "a snapshot, the copy");
    EXPECT(cell_space_close(fresh) == 0, "the writer's handle closes");
    int64_t  s2 = cell_space_open(cell_store_handle(), id2);
    uint64_t v2 = s2 > 0 ? cell_space_reserve(s2, 1) : 0;
    EXPECT(v2 != 0 && cell_space_snapshot_at(s2, 1, 1, v2, NULL) == 0, "a snapshot after");
    int64_t w2 = cell_space_open(cell_store_handle(), id2);
    EXPECT(w2 > 0 && cell_space_map(w2, 1, 1) != NULL, "a writable map after both snapshots");
    EXPECT(
        ((const uint8_t*)(uintptr_t)v1)[0] == 1 && ((const uint8_t*)(uintptr_t)v2)[0] == 1,
        "both snapshots read the committed byte");
    SAY("pressure: a snapshot under a reader after the writer closed maps the shadow; a writable"
        " map after it splits nothing\n");
    SAY("pressure: ok: the commit line says how many blocks were hashed without a shadow\n");
}
