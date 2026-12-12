/* tests/pages: page revisions (docs/revisions.md 6, acceptance 1). Its
 * default store, used raw, grown to 32 blocks on the first boot: one byte
 * written in block 0 and committed, which the commit line shows as one
 * page; a byte in every block, 32 pages; the same page of block 0 written
 * and committed a thousand times, the commits timed; ten pages of block 0
 * one per commit, which once the block's pages lie in eight runs fold its
 * shortest run into the new one; then a snapshot mapping of the store
 * reads every page back. Every later boot checks what the one before
 * left and commits one more. After tools/corrupt.sh node broke a copy of
 * block 0's node the other serves and the boot goes on; after
 * tools/corrupt.sh page broke page 7's page the boot ends at its first
 * access to block 0, which the store names (docs/store.md, "Reading").
 * With fork=0 the boot runs on forks and leaves the originals as they
 * were. */
#include "cell/cell.h"

#define BLOCKS     32
#define ROUNDS     1000
#define FOLD_FIRST 8 /* the ten pages of block 0 committed one at a time */
#define FOLD_PAGES 10
#define MARK       0x5a
#define SAY(s)     cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

struct record {
    uint64_t boots;
    uint64_t last; /* the value committed in page 7 of block 0 */
};

static struct sys_space_info info;

static void fail(const char* what) {
    SAY("pages: FAILED: ");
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

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

/* Page i of block 0, as a word. */
static uint64_t* page(uint8_t* p, uint64_t i) {
    return (uint64_t*)(void*)(p + i * SYS_PAGE_SIZE);
}

static uint64_t* page7(uint8_t* p) {
    return page(p, 7);
}

/* The marks the first boot left: the byte in block 0, one in page 3 of
 * every block, the ten pages' numbers, and page 7's value, the last
 * committed. */
static void check(const uint8_t* p, uint64_t last, const char* where) {
    EXPECT(p[0] == MARK, "the byte in block 0");
    for (uint64_t b = 0; b < BLOCKS; b++) {
        EXPECT(p[b * SYS_BLOCK_SIZE + 3 * SYS_PAGE_SIZE] == (uint8_t)(b + 1), "a block's page 3");
    }
    for (uint64_t i = FOLD_FIRST; i < FOLD_FIRST + FOLD_PAGES; i++) {
        EXPECT(*page((uint8_t*)p, i) == i, "one of the ten pages");
    }
    uint64_t v = *page7((uint8_t*)p);
    SAY("pages: ");
    put_str(where);
    SAY(": page 7 of block 0 holds ");
    put_u64(v);
    if (v != last) {
        fail("page 7 holds another value than the last committed");
    }
    SAY(", the last commit\n");
}

/* The store at its committed revision: block 0 alone first, timed, the
 * block the thousand commits spread over the extents its revision names;
 * then the whole store, read and checked. */
static void snapshot_check(uint64_t last) {
    int64_t h = cell_cap_clone(
        cell_store_handle(), SYS_RIGHT_READ | SYS_RIGHT_DELEGATE); /* no owner: Bedrock's */
    EXPECT(h > 0, "a handle of the store of its own");
    uint64_t va = cell_space_reserve(h, BLOCKS);
    uint64_t t0 = cell_ticks();
    EXPECT(
        va != 0 && cell_space_snapshot_at(h, 0, 1, va, NULL) == 0, "the snapshot of block 0 maps");
    uint64_t us = (cell_ticks() - t0) * 1000000u / cell_ticks_per_second();
    SAY("pages: a snapshot of block 0 after the thousand commits in ");
    put_u64(us);
    SAY(" us\n");
    EXPECT(cell_space_close(h) == 0, "the snapshot of block 0 closes");
    h = cell_cap_clone(cell_store_handle(), SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(h > 0, "a handle of the store of its own again");
    va = cell_space_reserve(h, BLOCKS);
    EXPECT(va != 0 && cell_space_snapshot_at(h, 0, BLOCKS, va, NULL) == 0, "the snapshot maps");
    check((const uint8_t*)(uintptr_t)va, last, "the snapshot");
    EXPECT(cell_space_close(h) == 0, "the snapshot closes");
}

void cell_main(const struct sys_boot_info* boot) {
    struct record* rec = cell_root();
    if (rec == NULL) {
        rec = cell_palloc(sizeof *rec);
        cell_set_root(rec);
    }
    rec->boots++;
    int64_t handle = cell_store_handle();
    if (rec->boots == 1) {
        EXPECT(cell_space_grow(handle, BLOCKS - 1) == BLOCKS, "the store grows to 32 blocks");
    }
    uint64_t va = cell_space_reserve(handle, BLOCKS);
    EXPECT(va != 0 && cell_space_map_at(handle, 0, BLOCKS, va, &info) == 0, "the store maps");
    EXPECT(info.blocks == BLOCKS, "32 blocks");
    uint8_t* p = (uint8_t*)(uintptr_t)va;
    int64_t  both[2] = { (int64_t)boot->heap, handle };
    if (rec->boots > 1) {
        check(p, rec->last, "boot");
        rec->last = *page7(p) + 1;
        *page7(p) = rec->last;
        /* the store first, alone, so that its commit line names block
         * 0's node and page 7's page for tools/corrupt.sh; then the
         * record */
        EXPECT(cell_commit(&handle, 1, 0) > 0, "the boot's commit of the store");
        EXPECT(cell_commit(both, 1, 0) > 0, "the boot's commit of the record");
        SAY("pages: boot ");
        put_u64(rec->boots);
        SAY(": committed ");
        put_u64(rec->last);
        SAY(" into page 7\n");
        return;
    }
    p[0] = MARK;
    EXPECT(cell_commit(&handle, 1, 0) > 0, "one byte commits");
    SAY("pages: one byte in block 0 committed: the commit line says one page\n");
    for (uint64_t b = 0; b < BLOCKS; b++) {
        p[b * SYS_BLOCK_SIZE + 3 * SYS_PAGE_SIZE] = (uint8_t)(b + 1);
    }
    EXPECT(cell_commit(&handle, 1, 0) > 0, "a byte in every block commits");
    SAY("pages: a byte in every block committed: 32 pages\n");
    uint64_t t0 = cell_ticks();
    for (uint64_t i = 1; i <= ROUNDS; i++) {
        *page7(p) = i;
        EXPECT(cell_commit(&handle, 1, 0) > 0, "a round commits");
    }
    uint64_t us = (cell_ticks() - t0) * 1000000u / cell_ticks_per_second();
    SAY("pages: ");
    put_u64(ROUNDS);
    SAY(" commits of one page in ");
    put_u64(us);
    SAY(" us, ");
    put_u64(us / ROUNDS);
    SAY(" us each\n");
    for (uint64_t i = FOLD_FIRST; i < FOLD_FIRST + FOLD_PAGES; i++) {
        *page(p, i) = i;
        EXPECT(cell_commit(&handle, 1, 0) > 0, "one of the ten pages commits");
    }
    SAY("pages: ten pages of block 0 committed one at a time: once the block lies in eight"
        " runs, each commit writes its shortest run again with its page, the fold\n");
    rec->last = ROUNDS;
    EXPECT(cell_commit(both, 2, 0) > 0, "the record commits with the store");
    snapshot_check(ROUNDS);
    SAY("pages: ok\n");
}
