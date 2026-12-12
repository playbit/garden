/* tests/kvbench: the key-value store's numbers (docs/kv.md 8, acceptance
 * 5), each as the cell sees it with CNTVCT_EL0, printed one per line for
 * docs/measurements/; Bedrock's commit lines say the blocks. A store of
 * 10,000 small entries: a put and kv_commit of one more, the cell_commit
 * after one such transaction and after 1,000, with and without SYNC, a
 * get of a present key, a scan, a fork; then 100 MiB of 4,080-byte
 * values, half of them deleted, the compaction and the commit after it,
 * the store closed and opened again, and verified. Every run adds a
 * store of about 150 blocks to the image; deleting _build/store.img wipes
 * it. */
#include "cell/cell.h"

#define SMALL   10000
#define BIG     25600 /* 100 MiB of 4,080-byte values, one run page each */
#define BIG_LEN 4080
#define SAY(s)  cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static struct kv store;
static uint8_t   vbuf[BIG_LEN];

static void fail(const char* what) {
    SAY("kvbench: FAILED: ");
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

/* "kvbench: <what>: <value> <unit>" from ticks: ns, us or ms. */
static void report(const char* what, uint64_t ticks, const char* unit) {
    uint64_t per_s = cell_ticks_per_second();
    uint64_t v =
        unit[0] == 'n' ? ticks * 1000000000 / per_s
        : unit[0] == 'u'
            ? ticks * 1000000 / per_s
            : ticks * 1000 / per_s;
    SAY("kvbench: ");
    put_str(what);
    SAY(": ");
    put_u64(v);
    SAY(" ");
    put_str(unit);
    SAY("\n");
}

static void report_n(const char* what, uint64_t n, const char* unit) {
    SAY("kvbench: ");
    put_str(what);
    SAY(": ");
    put_u64(n);
    SAY(" ");
    put_str(unit);
    SAY("\n");
}

/* A 16-byte key: "small-" and ten digits; a 32-byte value from it. */
static void small_key(uint64_t i, uint8_t key[16]) {
    memcpy(key, "small-", 6);
    for (uint32_t d = 0; d < 10; d++) {
        key[15 - d] = (uint8_t)('0' + i % 10);
        i /= 10;
    }
}

static void big_key(uint64_t i, uint8_t key[16]) {
    small_key(i, key);
    memcpy(key, "big---", 6);
}

static uint64_t rnd_state = 88172645463325252ull;
static uint64_t rnd(void) {
    rnd_state ^= rnd_state << 13;
    rnd_state ^= rnd_state >> 7;
    rnd_state ^= rnd_state << 17;
    return rnd_state;
}

static int64_t commit_store(int64_t handle, uint32_t flags) {
    return cell_commit(&handle, 1, flags);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t id[2];
    int64_t  handle = cell_space_create(cell_store_handle(), 1, 0, id);
    EXPECT(handle > 0 && cell_kv_open(handle, &store) == 0, "the store");
    uint8_t        key[16];
    uint64_t       t0;
    uint64_t       t1;
    struct kv_stat before;
    struct kv_stat after;

    /* 10,000 small entries. */
    for (uint32_t j = 0; j < 32; j++) {
        vbuf[j] = (uint8_t)(j * 3 + 1);
    }
    t0 = cell_ticks();
    int64_t w = kv_begin_write(&store, 0);
    for (uint64_t i = 0; i < SMALL; i++) {
        small_key(i, key);
        EXPECT(kv_put(&store, w, key, 16, vbuf, 32) == 0, "a small put");
    }
    EXPECT(kv_commit(&store, w) > 0, "the small load's kv_commit");
    t1 = cell_ticks();
    report("10,000 small entries put and kv_commit", t1 - t0, "us");
    t0 = cell_ticks();
    EXPECT(commit_store(handle, SYS_COMMIT_SYNC) > 0, "the small load's commit");
    report("the small load's cell_commit with SYNC", cell_ticks() - t0, "ms");

    /* One more small entry: the kv_commit, then the cell_commit, without
     * and with SYNC. */
    small_key(SMALL, key);
    t0 = cell_ticks();
    w = kv_begin_write(&store, 0);
    EXPECT(kv_put(&store, w, key, 16, vbuf, 32) == 0 && kv_commit(&store, w) > 0, "one small put");
    t1 = cell_ticks();
    report("one small put and kv_commit", t1 - t0, "ns");
    kv_stat(&store, &before);
    t0 = cell_ticks();
    EXPECT(commit_store(handle, 0) > 0, "the one put's commit");
    report("cell_commit after one small transaction, without SYNC", cell_ticks() - t0, "us");
    small_key(SMALL + 1, key);
    w = kv_begin_write(&store, 0);
    EXPECT(
        kv_put(&store, w, key, 16, vbuf, 32) == 0 && kv_commit(&store, w) > 0, "another small put");
    t0 = cell_ticks();
    EXPECT(commit_store(handle, SYS_COMMIT_SYNC) > 0, "the other put's commit");
    report("cell_commit after one small transaction, with SYNC", cell_ticks() - t0, "ms");

    /* 1,000 small transactions, then one cell_commit. */
    kv_stat(&store, &before);
    t0 = cell_ticks();
    for (uint64_t i = 0; i < 1000; i++) {
        small_key(SMALL + 2 + i, key);
        w = kv_begin_write(&store, 0);
        EXPECT(
            kv_put(&store, w, key, 16, vbuf, 32) == 0 && kv_commit(&store, w) > 0,
            "a small transaction");
    }
    t1 = cell_ticks();
    report("1,000 small transactions, each one put and kv_commit", t1 - t0, "us");
    kv_stat(&store, &after);
    report_n("the frontier moved by", after.frontier - before.frontier, "pages for the 1,000");
    t0 = cell_ticks();
    EXPECT(commit_store(handle, SYS_COMMIT_SYNC) > 0, "the 1,000's commit");
    report("cell_commit after the 1,000, with SYNC", cell_ticks() - t0, "ms");

    /* Gets of present keys, and a scan. */
    int64_t r = kv_begin_read(&store, 0);
    EXPECT(r >= 0, "a reader");
    const uint8_t* v;
    t0 = cell_ticks();
    for (uint64_t i = 0; i < 100000; i++) {
        small_key(rnd() % SMALL, key);
        EXPECT(kv_get(&store, r, key, 16, &v) == 32, "a get");
    }
    t1 = cell_ticks();
    report("kv_get of a present key, over 100,000", (t1 - t0) / 100000, "ns");
    struct kv_cursor c;
    uint64_t         n = 0;
    t0 = cell_ticks();
    for (int64_t ok = kv_seek(&store, r, &c, NULL, 0); ok == 0; ok = kv_next(&store, &c)) {
        n++;
    }
    t1 = cell_ticks();
    EXPECT(n == SMALL + 1002, "the scan's count");
    report("a scan of 11,002 entries", t1 - t0, "us");
    EXPECT(kv_end_read(&store, r) == 0, "the reader ends");

    /* A fork. */
    kv_stat(&store, &before);
    t0 = cell_ticks();
    int64_t f = kv_fork(&store, 0);
    t1 = cell_ticks();
    kv_stat(&store, &after);
    EXPECT(f > 0 && after.frontier == before.frontier, "a fork");
    report("kv_fork", t1 - t0, "ns");
    report_n("pages a fork took", after.frontier - before.frontier, "pages");
    EXPECT(kv_root_drop(&store, (uint32_t)f) == 0, "the fork goes");

    /* 100 MiB of 4,080-byte values, a run page each. */
    for (uint32_t j = 0; j < BIG_LEN; j++) {
        vbuf[j] = (uint8_t)(j * 5 + 3);
    }
    t0 = cell_ticks();
    w = kv_begin_write(&store, 0);
    for (uint64_t i = 0; i < BIG; i++) {
        big_key(i, key);
        EXPECT(kv_put(&store, w, key, 16, vbuf, BIG_LEN) == 0, "a big put");
    }
    EXPECT(kv_commit(&store, w) > 0, "the big load's kv_commit");
    t1 = cell_ticks();
    report("100 MiB of 4,080-byte values put and kv_commit", t1 - t0, "ms");
    kv_stat(&store, &after);
    report_n("the store after the load", after.blocks, "blocks");
    t0 = cell_ticks();
    EXPECT(commit_store(handle, SYS_COMMIT_SYNC) > 0, "the big load's commit");
    report("the big load's cell_commit with SYNC", cell_ticks() - t0, "ms");
    t0 = cell_ticks();
    w = kv_begin_write(&store, 0);
    for (uint64_t i = 0; i < BIG; i += 2) {
        big_key(i, key);
        EXPECT(kv_del(&store, w, key, 16) == 0, "a big del");
    }
    EXPECT(kv_commit(&store, w) > 0, "the deletion's kv_commit");
    t1 = cell_ticks();
    report("half of them deleted and kv_commit", t1 - t0, "ms");
    EXPECT(commit_store(handle, SYS_COMMIT_SYNC) > 0, "the deletion's commit");
    kv_stat(&store, &before);
    /* Keep 200 huge units charged to this slot throughout compaction.
     * Commit the empty sibling first so it can be reopened by id. */
    uint64_t other_id[2];
    int64_t  other = cell_space_create(cell_store_handle(), 201, 0, other_id);
    EXPECT(other > 0 && commit_store(other, SYS_COMMIT_SYNC) > 0, "empty sibling committed");
    uint8_t* data = cell_space_map(other, 1, 200);
    EXPECT(data != NULL, "sibling mapped");
    for (uint32_t b = 0; b < 200; b++)
        data[(uint64_t)b * SYS_BLOCK_SIZE] = (uint8_t)(b + 1);
    t0 = cell_ticks();
    EXPECT(kv_compact(&store) > 0, "the compaction");
    t1 = cell_ticks();
    kv_stat(&store, &after);
    report("kv_compact", t1 - t0, "ms");
    report_n("blocks before the compaction", before.blocks, "blocks");
    report_n("blocks after it", after.blocks, "blocks");
    report_n("of them free", after.free_blocks, "blocks");
    t0 = cell_ticks();
    EXPECT(commit_store(handle, SYS_COMMIT_SYNC) > 0, "the compaction's commit");
    report("the compaction's cell_commit with SYNC", cell_ticks() - t0, "ms");

    EXPECT(after.free_blocks > SYS_DIRTY_SHARE - 200, "reclaim more than the remaining share");
    for (uint32_t b = 0; b < 200; b++)
        EXPECT(data[(uint64_t)b * SYS_BLOCK_SIZE] == b + 1, "sibling retained its working bytes");
    EXPECT(cell_space_close(other) == 0, "drop uncommitted sibling writes");
    other = cell_space_open(cell_store_handle(), other_id);
    data = cell_space_map(other, 1, 200);
    EXPECT(data != NULL, "sibling reopened");
    for (uint32_t b = 0; b < 200; b++)
        EXPECT(!data[(uint64_t)b * SYS_BLOCK_SIZE], "table-only commit left the sibling empty");
    EXPECT(cell_space_close(other) == 0, "close verified sibling");
    SAY("kvbench: 200 unrelated dirty blocks stayed uncommitted\n");

    /* The store closed and opened again, and verified. */
    EXPECT(cell_kv_close(&store) == 0, "the store closes");
    t0 = cell_ticks();
    handle = cell_space_open(cell_store_handle(), id);
    EXPECT(handle > 0 && cell_kv_open(handle, &store) == 0, "the store opens again");
    t1 = cell_ticks();
    report("cell_space_open and cell_kv_open of the store", t1 - t0, "ms");
    t0 = cell_ticks();
    EXPECT(kv_verify(&store) == 0, "the store verifies");
    t1 = cell_ticks();
    report("kv_verify of it", t1 - t0, "ms");
    kv_stat(&store, &after);
    report_n("the store at the end", after.blocks, "blocks");
}
