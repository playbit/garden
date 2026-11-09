/* apps/pressure: the pool under shadows (docs/revisions.md 3). A space of
 * three fifths of the pool's units mapped and a byte stored in every
 * block: with the heap, the mappings and the shadows the stores take fill
 * the pool. Then a snapshot mapping of one block and a fresh space's
 * mapping, which each take a shadow's unit, since a shadow is disposable
 * and a mapping is not; a commit of all of it, whose line says how many
 * blocks were hashed without a shadow; and the blocks read back from the
 * drive: one whose shadow was evicted, one that never had one, one diffed
 * by its shadow, and the fresh space's. */
#include "cell/cell.h"

#define UNITS  (SYS_BLOCK_POOL_SIZE / SYS_BLOCK_SIZE)
#define BLOCKS (UNITS * 3 / 5) /* 307 of 512: the rest the shadows fill */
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
    int64_t h = cell_space_open(id);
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
    int64_t  big = cell_space_create(BLOCKS, 0, id);
    EXPECT(big > 0, "a space of 300 blocks");
    uint8_t* p = cell_space_map(big, 0, BLOCKS);
    EXPECT(p != NULL, "the space maps");
    for (uint64_t b = 0; b < BLOCKS; b++) {
        p[b * SYS_BLOCK_SIZE] = 1;
    }
    SAY("pressure: a byte in each of three fifths of the pool's units: their shadows fill the "
        "pool\n");
    int64_t again = cell_space_open(id); /* a handle of its own for the snapshot */
    EXPECT(again > 0, "the space by id");
    uint64_t va = cell_space_reserve(again, 1);
    EXPECT(va != 0, "room for the snapshot");
    int64_t r = cell_space_snapshot_at(again, 0, 1, va, NULL);
    if (r != 0) {
        SAY("pressure: the snapshot refused with ");
        put_i64(r);
        SAY("\n");
        fail("a snapshot of one block maps under the shadows");
    }
    SAY("pressure: a snapshot of one block mapped, on a shadow's unit\n");
    uint64_t id2[2];
    int64_t  fresh = cell_space_create(1, 0, id2);
    EXPECT(fresh > 0, "a fresh space");
    uint8_t* q = cell_space_map(fresh, 0, 1);
    EXPECT(q != NULL, "the fresh space maps under the shadows");
    q[0] = 1;
    SAY("pressure: a fresh space mapped and written, on a shadow's unit\n");
    int64_t both[2] = { big, fresh };
    EXPECT(cell_commit(both, 2, 0) > 0, "the commit of both spaces");
    EXPECT(cell_space_close(again) == 0, "the snapshot closes");
    /* The committed bytes, from the drive: block 0, whose shadow the snapshot
     * above evicted, the last block, which never had one, a block in between
     * diffed by its shadow, and the fresh space's block. */
    read_back(id, 0, "block 0, its shadow evicted");
    read_back(id, BLOCKS - 1, "the last block, never shadowed");
    read_back(id, BLOCKS / 2, "a block diffed by its shadow");
    read_back(id2, 0, "the fresh space's block");
    SAY("pressure: ok: the commit line says how many blocks were hashed without a shadow\n");
}
