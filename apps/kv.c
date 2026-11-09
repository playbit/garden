/* apps/kv: the key-value store in a cell (docs/kv.md 6, acceptance 3).
 * The store's id lives in the heap's root record; the first boot creates
 * the space, fills the store with 1,000 entries of three value sizes and
 * works through the store's features: a reader pinned across a write, an
 * abort, a savepoint and its rollback, a fork that diverges and lands on
 * root 0, a READ-only mapping, every refusal, kv_verify and kv_compact,
 * then commits store and heap in one transaction with SYNC. The next boot
 * opens the store by id, reads every entry back, adds one and commits
 * again; sv's line says how many blocks that took. */
#include "cell/cell.h"

#define ENTRIES 1000
#define SAY(s)  cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

/* The heap's root record: the store's space, by id, and the boots so far. */
struct record {
    uint64_t id[2];
    uint64_t boots;
};

static struct kv store;    /* the store, with WRITE */
static struct kv ro_store; /* the same space through a READ-only capability */
static uint8_t   vbuf[KV_VALUE_MAX];

static void fail(const char* what) {
    SAY("kv: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    if (store.reason != NULL) {
        SAY("kv: kv_verify: ");
        n = 0;
        while (store.reason[n] != 0) {
            n++;
        }
        cell_write(store.reason, n);
        SAY("\n");
    }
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

/* Entry i: the key "k" and four digits, a value whose size class is i's
 * and whose bytes are a function of i, so that any boot can check it. */
static uint32_t key_of(uint32_t i, uint8_t key[8]) {
    key[0] = 'k';
    key[1] = (uint8_t)('0' + i / 1000 % 10);
    key[2] = (uint8_t)('0' + i / 100 % 10);
    key[3] = (uint8_t)('0' + i / 10 % 10);
    key[4] = (uint8_t)('0' + i % 10);
    return 5;
}

static uint32_t value_len_of(uint32_t i) {
    if (i % 100 == 99) {
        return KV_VALUE_MAX; /* ten of a megabyte: a run of 257 pages each */
    }
    if (i % 3 == 1) {
        return 6000; /* a run of two pages */
    }
    return 32; /* inline */
}

static void value_of(uint32_t i, uint8_t* dst, uint32_t len) {
    for (uint32_t j = 0; j < len; j++) {
        dst[j] = (uint8_t)(i * 7 + j * 13 + 1);
    }
}

static int64_t cstr_put(int64_t w, const char* key, const char* value) {
    uint32_t kl = 0;
    uint32_t vl = 0;
    while (key[kl] != 0) {
        kl++;
    }
    while (value[vl] != 0) {
        vl++;
    }
    return kv_put(&store, w, (const uint8_t*)key, kl, (const uint8_t*)value, vl);
}

static int64_t cstr_get(struct kv* s, int64_t txn, const char* key, const uint8_t** value) {
    uint32_t kl = 0;
    while (key[kl] != 0) {
        kl++;
    }
    return kv_get(s, txn, (const uint8_t*)key, kl, value);
}

static void fill(void) {
    int64_t w = kv_begin_write(&store, 0);
    EXPECT(w == KV_WRITER, "the writer for the fill");
    for (uint32_t i = 0; i < ENTRIES; i++) {
        uint8_t  key[8];
        uint32_t kl = key_of(i, key);
        uint32_t vl = value_len_of(i);
        value_of(i, vbuf, vl);
        EXPECT(kv_put(&store, w, key, kl, vbuf, vl) == 0, "a put of the fill");
    }
    EXPECT(kv_commit(&store, w) == 2, "the fill's commit");
}

/* Every entry of the fill through a reader of s, and the count of a scan. */
static uint32_t check_all(struct kv* s) {
    int64_t r = kv_begin_read(s, 0);
    EXPECT(r >= 0, "a reader for the check");
    for (uint32_t i = 0; i < ENTRIES; i++) {
        uint8_t        key[8];
        uint32_t       kl = key_of(i, key);
        uint32_t       vl = value_len_of(i);
        const uint8_t* v;
        EXPECT(kv_get(s, r, key, kl, &v) == (int64_t)vl, "an entry's length");
        value_of(i, vbuf, vl);
        EXPECT(memcmp(v, vbuf, vl) == 0, "an entry's bytes");
    }
    struct kv_cursor c;
    uint32_t         n = 0;
    for (int64_t ok = kv_seek(s, r, &c, NULL, 0); ok == 0; ok = kv_next(s, &c)) {
        n++;
    }
    EXPECT(kv_end_read(s, r) == 0, "the check's reader ends");
    return n;
}

static void reader_across_write(void) {
    int64_t        r = kv_begin_read(&store, 0);
    int64_t        w = kv_begin_write(&store, 0);
    const uint8_t* v;
    EXPECT(r >= 0 && w == KV_WRITER, "a reader and the writer");
    EXPECT(cstr_put(w, "extra", "seen after the commit") == 0, "the put beside the reader");
    EXPECT(cstr_get(&store, r, "extra", &v) == KV_E_NOTFOUND, "the pinned reader does not see it");
    EXPECT(cstr_get(&store, w, "extra", &v) == 21, "the writer sees its own write");
    EXPECT(kv_commit(&store, w) == 3, "the commit beside the reader");
    EXPECT(cstr_get(&store, r, "extra", &v) == KV_E_NOTFOUND, "the pinned reader still does not");
    int64_t r2 = kv_begin_read(&store, 0);
    EXPECT(cstr_get(&store, r2, "extra", &v) == 21, "a new reader does");
    EXPECT(kv_end_read(&store, r) == 0 && kv_end_read(&store, r2) == 0, "the readers end");
}

static void abort_and_savepoint(void) {
    const uint8_t* v;
    int64_t        w = kv_begin_write(&store, 0);
    EXPECT(cstr_put(w, "gone", "never committed") == 0, "the put before the abort");
    EXPECT(kv_abort(&store, w) == 0, "the abort");
    w = kv_begin_write(&store, 0);
    EXPECT(cstr_get(&store, w, "gone", &v) == KV_E_NOTFOUND, "the aborted put is gone");
    EXPECT(cstr_put(w, "sp-a", "before the savepoint") == 0, "the put before the savepoint");
    int64_t sp = kv_savepoint(&store, w);
    EXPECT(sp == 0, "the savepoint");
    EXPECT(cstr_put(w, "sp-b", "after the savepoint") == 0, "the put after the savepoint");
    EXPECT(kv_rollback(&store, w, sp) == 0, "the rollback");
    EXPECT(cstr_get(&store, w, "sp-a", &v) == 20, "the put before the savepoint stays");
    EXPECT(cstr_get(&store, w, "sp-b", &v) == KV_E_NOTFOUND, "the put after it is gone");
    EXPECT(kv_commit(&store, w) == 4, "the savepoint's commit");
}

static void fork_and_land(void) {
    struct kv_stat before;
    struct kv_stat after;
    const uint8_t* v;
    kv_stat(&store, &before);
    int64_t f = kv_fork(&store, 0);
    EXPECT(f == 1, "a fork of root 0");
    kv_stat(&store, &after);
    EXPECT(after.frontier == before.frontier && after.roots == 2, "a fork costs no page");
    int64_t w = kv_begin_write(&store, (uint32_t)f);
    EXPECT(w == KV_WRITER, "the fork's writer");
    EXPECT(cstr_put(w, "forkonly", "written on the fork") == 0, "the fork's put");
    EXPECT(kv_commit(&store, w) == 6, "the fork's commit");
    int64_t r0 = kv_begin_read(&store, 0);
    int64_t rf = kv_begin_read(&store, (uint32_t)f);
    EXPECT(cstr_get(&store, r0, "forkonly", &v) == KV_E_NOTFOUND, "root 0 lacks the fork's entry");
    EXPECT(cstr_get(&store, rf, "forkonly", &v) == 19, "the fork has it");
    EXPECT(kv_end_read(&store, r0) == 0 && kv_end_read(&store, rf) == 0, "the roots' readers end");
    EXPECT(kv_root_set(&store, 0, (uint32_t)f) == 0, "the fork lands on root 0");
    r0 = kv_begin_read(&store, 0);
    EXPECT(cstr_get(&store, r0, "forkonly", &v) == 19, "root 0 has it now");
    EXPECT(kv_end_read(&store, r0) == 0, "root 0's reader ends");
    EXPECT(kv_root_drop(&store, (uint32_t)f) == 0, "the fork goes");
    EXPECT(kv_begin_read(&store, (uint32_t)f) == KV_E_INVALID, "no reader on the dropped fork");
}

static void refusals(void) {
    uint8_t          key[KV_KEY_MAX + 1];
    const uint8_t*   v;
    struct kv_cursor c;
    memset(key, 'k', sizeof key);
    int64_t w = kv_begin_write(&store, 0);
    EXPECT(w == KV_WRITER, "the refusals' writer");
    EXPECT(kv_begin_write(&store, 0) == KV_E_BUSY, "a second writer");
    EXPECT(kv_put(&store, w, key, 0, vbuf, 1) == KV_E_INVALID, "a key of 0 bytes");
    EXPECT(kv_put(&store, w, key, KV_KEY_MAX + 1, vbuf, 1) == KV_E_INVALID, "a key of 512 bytes");
    EXPECT(kv_put(&store, w, key, 1, vbuf, KV_VALUE_MAX + 1) == KV_E_INVALID, "a value too long");
    EXPECT(kv_del(&store, w, key, 1) == KV_E_NOTFOUND, "a del of an absent key");
    EXPECT(kv_rollback(&store, w, 0) == KV_E_INVALID, "a rollback with no savepoint");
    EXPECT(kv_begin_read(&store, 7) == KV_E_INVALID, "a reader on a root not in use");
    EXPECT(kv_root_drop(&store, 0) == KV_E_INVALID, "dropping root 0");
    EXPECT(kv_root_set(&store, 0, 0) == KV_E_INVALID, "a root set onto itself");
    EXPECT(kv_compact(&store) == KV_E_BUSY, "a compaction with the writer open");
    EXPECT(kv_seek(&store, w, &c, NULL, 0) == 0, "a seek on the writer");
    EXPECT(kv_put(&store, w, key, 2, vbuf, 2) == 0, "a put after the seek");
    EXPECT(kv_next(&store, &c) == KV_E_INVALID, "a stale cursor");
    EXPECT(kv_abort(&store, w) == 0, "the refusals' writer aborts");
    EXPECT(kv_get(&store, w, key, 2, &v) == KV_E_INVALID, "a get through a closed writer");
    int64_t r = kv_begin_read(&store, 0);
    EXPECT(kv_compact(&store) == KV_E_BUSY, "a compaction with a reader open");
    EXPECT(kv_end_read(&store, r) == 0, "the reader ends");
    EXPECT(kv_get(&store, r, key, 2, &v) == KV_E_INVALID, "a get through a closed reader");
    /* A space larger than a store may be. */
    uint64_t id[2];
    int64_t  big = cell_space_create(KV_BLOCKS_MAX + 1, 0, id);
    EXPECT(big > 0, "a space of 257 blocks");
    EXPECT(cell_kv_open(big, &ro_store) == SYS_E_INVALID, "a store of more than KV_BLOCKS_MAX");
    EXPECT(cell_cap_drop(big) == 0, "the big space's handle drops");
}

/* The same space through a capability without WRITE, sent to this cell
 * over a Channel of its own: reads work, a writer is refused. */
static void readonly(int64_t handle) {
    int64_t b1;
    int64_t b0 = cell_channel_create(&b1);
    EXPECT(b0 > 0 && cell_msg_send(b0, NULL, 0, handle, SYS_RIGHT_READ) == 0, "the READ-only copy");
    const struct sys_event* e = cell_event_wait();
    int64_t                 ro = (int64_t)e->cap;
    EXPECT(e->kind == SYS_EVENT_MESSAGE && ro > 0, "the capability arrives");
    cell_event_done();
    EXPECT(cell_kv_open(ro, &ro_store) == 0, "the store opens through READ");
    EXPECT(kv_begin_write(&ro_store, 0) == KV_E_READONLY, "no writer without WRITE");
    EXPECT(kv_verify(&ro_store) == 0, "the READ-only mapping verifies");
    EXPECT(check_all(&ro_store) == ENTRIES + 3, "every entry through READ");
    EXPECT(cell_kv_close(&ro_store) == 0, "the READ-only store closes");
    EXPECT(cell_cap_drop(b0) == 0 && cell_cap_drop(b1) == 0, "the Channel goes");
}

static void stat_line(const char* when) {
    struct kv_stat st;
    kv_stat(&store, &st);
    SAY("kv: ");
    uint64_t n = 0;
    while (when[n] != 0) {
        n++;
    }
    cell_write(when, n);
    SAY(": ");
    put_u64(st.blocks);
    SAY(" blocks, ");
    put_u64(st.free_blocks);
    SAY(" free, frontier ");
    put_u64(st.frontier);
    SAY(", transaction ");
    put_u64(st.txn);
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    struct record* rec = cell_root();
    int            first = rec == NULL;
    int64_t        handle;
    if (first) { /* the id crosses to sv, so it lands in RAM first, then in the heap */
        uint64_t id[2];
        rec = cell_palloc(sizeof *rec);
        handle = cell_space_create(1, 0, id);
        memcpy(rec->id, id, sizeof id);
        cell_set_root(rec);
    } else {
        handle = cell_space_open(rec->id);
    }
    EXPECT(handle > 0, "the store's space");
    rec->boots++;
    EXPECT(cell_kv_open(handle, &store) == 0, "the store opens");
    EXPECT(kv_verify(&store) == 0, "the store verifies at open");
    SAY("kv: the host's time: ");
    put_u64(cell_time() / 1000000); /* against the Mac's date +%s, in the run */
    SAY(" ms since 1970\n");
    int64_t both[2] = { (int64_t)boot->heap, handle };
    if (first) {
        fill();
        EXPECT(check_all(&store) == ENTRIES, "the fill reads back");
        reader_across_write();
        abort_and_savepoint();
        fork_and_land();
        refusals();
        EXPECT(kv_verify(&store) == 0, "the store verifies after the features");
        readonly(handle);
        stat_line("before the compaction");
        EXPECT(kv_compact(&store) > 0, "the compaction");
        EXPECT(kv_verify(&store) == 0, "the store verifies after the compaction");
        EXPECT(check_all(&store) == ENTRIES + 3, "every entry after the compaction");
        stat_line("after the compaction");
        EXPECT(cell_commit(both, 2, SYS_COMMIT_SYNC) > 0, "the commit of store and heap");
        SAY("kv: first boot: 1000 entries and three more, on the drive\n");
        return;
    }
    /* The fill, the three of the first boot, and the one each boot since
     * the second adds. */
    EXPECT(check_all(&store) == ENTRIES + 3 + (rec->boots - 2), "every entry on the next boot");
    const uint8_t* v;
    int64_t        r = kv_begin_read(&store, 0);
    EXPECT(cstr_get(&store, r, "extra", &v) == 21, "the entry beside the reader");
    EXPECT(cstr_get(&store, r, "sp-a", &v) == 20, "the entry before the savepoint");
    EXPECT(cstr_get(&store, r, "forkonly", &v) == 19, "the fork's entry, landed");
    EXPECT(cstr_get(&store, r, "gone", &v) == KV_E_NOTFOUND, "the aborted entry");
    EXPECT(cstr_get(&store, r, "sp-b", &v) == KV_E_NOTFOUND, "the rolled-back entry");
    EXPECT(
        (cstr_get(&store, r, "boot", &v) == 14) == (rec->boots > 2),
        "the entry of the boots since the second");
    EXPECT(kv_end_read(&store, r) == 0, "the reader ends");
    int64_t w = kv_begin_write(&store, 0);
    EXPECT(cstr_put(w, "boot", "the second one") == 0, "the second boot's put");
    EXPECT(kv_commit(&store, w) > 0, "the second boot's commit");
    stat_line("the second boot");
    EXPECT(cell_commit(both, 2, SYS_COMMIT_SYNC) > 0, "the second boot's commit of store and heap");
    SAY("kv: second boot: every entry read back, one more committed\n");
}
