/* K4 discovery in the raw replicator's place. Boot on a fresh image:
 * ./run.sh incognito=1 replicator=0 _build/tests/kvrdiscovery.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof(s) - 1)
#define CHECK(expr)                              \
    do {                                         \
        if (!(expr)) {                           \
            SAY("discovery failed " #expr "\n"); \
            cell_exit(1);                        \
        }                                        \
    } while (0)
#define TREES   64
#define SAMPLES 21
#define HIDDEN  (SYS_SPACE_PRIVATE | SYS_SPACE_NEW | SYS_SPACE_DELETING)

static uint64_t                 instance;
static struct sys_inspect_space page[512];
static unsigned                 page_size = 256;

/* Only the snapshot's generation can advance the cache. Page indices
 * are cursors. Even a generation-zero replacement has a different ID. */
struct entry {
    uint64_t id[2], generation;
    uint8_t  root[32];
    bool     seen, refresh, tree;
};
static struct entry cache[TREES + 16];
static unsigned     count, rows;
static uint64_t     scanned;

static struct entry* find(const uint64_t id[2]) {
    for (unsigned i = 0; i < count; i++)
        if (cache[i].id[0] == id[0] && cache[i].id[1] == id[1])
            return &cache[i];
    return NULL;
}

static bool read_root(struct entry* e) {
    int64_t h = cell_space_open(0, e->id);
    if (h < 0)
        return false;
    uint64_t              va = cell_space_reserve(h, 1);
    struct sys_space_info info;
    if (!va || cell_space_snapshot_at(h, 0, 1, va, &info) < 0 || (info.flags & HIDDEN)) {
        CHECK(!cell_space_close(h));
        return false;
    }
    uint32_t flags;
    e->tree = !kv_root_hash((void*)(uintptr_t)va, 0, &flags, e->root) && (flags & KV_ROOT_TREE);
    CHECK(!cell_space_close(h));
    e->generation = info.generation;
    e->refresh = false;
    return true;
}

static uint64_t now(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* Ignore flush completions from the writer half of this test. */
static const struct sys_event* next(void) {
    const struct sys_event* e;
    while ((e = cell_event_next()) && e->kind == SYS_EVENT_COMMITTED)
        cell_event_done();
    return e;
}

static const struct sys_event* wait_event(void) {
    const struct sys_event* e = next();
    if (e)
        return e;
    uint64_t deadline = now() + 2000000000;
    do {
        CHECK(cell_wait_until(deadline) > 0);
        e = next();
    } while (!e);
    return e;
}

static void change(void) {
    const struct sys_event* e = wait_event();
    CHECK(e->kind == SYS_EVENT_SPACES && !e->endpoint && !e->size && !e->ncaps);
    cell_event_done();
}

static int scan(bool arm, int64_t behind) {
    bool full = false;
    rows = 0;
    uint64_t start = 0;
    for (;;) {
        int64_t n = hcall(
            SYS_OP_INSTANCE_INSPECT,
            instance,
            (uintptr_t)page,
            page_size * sizeof page[0],
            SYS_INSPECT_SPACES,
            start,
            arm && !start ? SYS_INSPECT_ARM_SPACES : 0);
        CHECK(n >= 0);
        if (!n)
            break;
        rows += (unsigned)n;
        for (int64_t i = 0; i < n; i++) {
            struct sys_inspect_space* r = &page[i];
            if (r->flags & HIDDEN)
                continue;
            struct entry* e = find(r->id);
            if (!e) {
                if (count == sizeof cache / sizeof cache[0]) {
                    full = true;
                    continue; /* finish marking, so retirement frees slots */
                }
                e = &cache[count++];
                *e = (struct entry){ .id = { r->id[0], r->id[1] }, .refresh = true };
            }
            e->seen = true;
            e->refresh |= e->generation != r->generation;
        }
        if (!start && behind) {
            CHECK(n == page_size && !cell_msg_send(behind, NULL, 0, NULL, 0, 0));
            CHECK(wait_event()->kind == SYS_EVENT_SPACES);
        }
        start = (uint64_t)page[n - 1].index + 1;
    }
    int reads = 0;
    for (unsigned i = 0; i < count;) {
        if (!cache[i].seen) {
            cache[i] = cache[--count];
            continue;
        }
        cache[i++].seen = false;
    }
    scanned = cell_ticks();
    for (unsigned i = 0; i < count; i++)
        if (cache[i].refresh) {
            if (!read_root(&cache[i]))
                return -1;
            reads++;
        }
    return full ? -1 : reads;
}

static void retire(int64_t h) {
    cell_space_unmap(h);
    CHECK(cell_commit_delete(NULL, 0, &h, 1, SYS_COMMIT_SYNC | SYS_COMMIT_UNHELD) > 0);
}

/* The small catalog fits on page zero. */
static unsigned index_of(const uint64_t id[2]) {
    for (unsigned i = 0; i < rows; i++)
        if (!memcmp(id, page[i].id, sizeof page[i].id))
            return page[i].index;
    cell_exit(1);
}

static void membership(void) {
    CHECK(
        hcall(
            SYS_OP_INSTANCE_INSPECT,
            instance,
            (uintptr_t)page,
            sizeof page,
            SYS_INSPECT_SPACES,
            1,
            SYS_INSPECT_ARM_SPACES)
        == SYS_E_INVALID);
    uint64_t id[2], other[2];
    int64_t  owner = cell_store_handle();
    CHECK(scan(true, 0) >= 0);
    int64_t h = cell_space_create(owner, 1, 0, id);
    CHECK(h > 0 && !scan(true, 0) && !find(id) && !next());
    CHECK(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    change();
    /* With no window slot, retry after relief even though both the
     * enumerated generation and the new entry's zero value are zero. */
    CHECK(cell_space_reserve(h, SYS_SPACE_SLOTS));
    CHECK(scan(true, 0) < 0);
    cell_space_unmap(h);
    CHECK(scan(true, 0) == 1 && find(id) && !find(id)->generation);
    unsigned index = index_of(id);
    retire(h);
    h = cell_space_create(owner, 1, 0, other);
    CHECK(h > 0 && cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    change();
    CHECK(scan(true, 0) == 1 && !find(id) && find(other) && index_of(other) == index);
    retire(h);
    change();
    CHECK(!scan(true, 0) && !find(other));
    h = cell_space_create(owner, 1, 0, id);
    CHECK(h > 0 && !cell_space_close(h) && !next());

    /* A private parent is silent even when it is retired. Its visible
     * child is removed by the store walk, outside the delete list. */
    int64_t parent = cell_space_create(owner, 1, SYS_SPACE_PRIVATE, other);
    CHECK(parent > 0 && cell_commit(&parent, 1, SYS_COMMIT_SYNC) > 0 && !next());
    uint64_t* data = cell_space_map(parent, 0, 1);
    CHECK(data);
    *data = 17;
    int64_t mixed[] = { owner, parent };
    CHECK(cell_commit(mixed, 2, SYS_COMMIT_SYNC) > 0 && !next());
    h = cell_space_create(parent, 1, 0, id);
    CHECK(h > 0 && cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    change();
    CHECK(scan(true, 0) == 1 && find(id) && !find(other));
    CHECK(!cell_space_close(h));
    retire(parent);
    change();
    CHECK(!scan(true, 0) && !find(id));

    /* Fill every CQ entry, then make two changes before returning any room. */
    int64_t rx;
    int64_t tx = cell_channel_create(SYS_CQ_ENTRIES, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &rx);
    CHECK(tx > 0);
    for (unsigned i = 0; i < SYS_CQ_ENTRIES; i++)
        CHECK(!cell_msg_send(tx, NULL, 0, NULL, 0, 0));
    CHECK(cell_event_peek(SYS_CQ_ENTRIES - 1));
    h = cell_space_create(owner, 1, 0, id);
    CHECK(h > 0 && cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    retire(h);
    for (unsigned i = 0; i < SYS_CQ_ENTRIES; i++) {
        const struct sys_event* e = next();
        CHECK(e && e->endpoint == (uint64_t)rx);
        cell_event_done();
    }
    change();
    CHECK(!scan(true, 0) && !next());
    CHECK(!cell_cap_drop(tx) && !cell_cap_drop(rx));
    SAY("discovery membership and full CQ passed\n");
}

static int64_t    handles[TREES];
static uint64_t   ids[TREES][2];
static void*      blocks[TREES];
static uint8_t    roots[TREES][32];
static struct kv  db;
static struct kvt tree;

/* Rebuild a fixed one-row tree, as in the synthetic comparison. */
static void write_tree(void* block, uint64_t value, uint8_t root[32]) {
    uint8_t key[32] = { 1 };
    memset(block, 0, KV_PAGE_SIZE);
    CHECK(!kv_open(&db, block, 1, 1, 1, 0));
    kvt_attach(&tree, &db);
    CHECK(!kvt_init(&tree, 0, key, 1, KVT_BRANCH_FACTOR));
    CHECK(kvt_begin_write(&tree, 0, value) == KV_WRITER);
    CHECK(!kvt_put(&tree, KV_WRITER, key, 1, (const uint8_t*)&value, sizeof value));
    CHECK(kvt_commit(&tree, KV_WRITER) > 0);
    uint32_t flags;
    CHECK(!kv_root_hash(block, 0, &flags, root) && (flags & KV_ROOT_TREE));
}

static void number(uint64_t n) {
    char     s[21];
    unsigned i = sizeof s;
    do {
        s[--i] = '0' + n % 10;
        n /= 10;
    } while (n);
    s[--i] = ' ';
    cell_write(s + i, sizeof s - i);
}

static void median(uint64_t v[SAMPLES]) {
    for (unsigned i = 1; i < SAMPLES; i++) {
        uint64_t x = v[i];
        unsigned j = i;
        while (j && v[j - 1] > x) {
            v[j] = v[j - 1];
            j--;
        }
        v[j] = x;
    }
    number(v[SAMPLES / 2] * 1000000000 / cell_ticks_per_second());
}

static void measure(unsigned trees, int changed, unsigned burst) {
    static uint64_t value = 1;
    uint64_t        commit[SAMPLES], refresh[SAMPLES], listing[SAMPLES], control[SAMPLES];
    for (unsigned k = 0; k < SAMPLES; k++) {
        /* After the first event the arm is spent. Alternate armed and
         * unarmed commits, with the same catalog and writer mappings. */
        uint64_t last = 0;
        for (unsigned j = 0; j < burst; j++) {
            for (int i = 0; i < changed; i++)
                write_tree(blocks[i], ++value, roots[i]);
            uint64_t start = cell_ticks();
            CHECK(cell_commit(handles, changed, 0) > 0);
            last = cell_ticks();
            if (!j)
                commit[k] = last - start;
        }
        change();
        CHECK(scan(false, 0) == changed);
        listing[k] = scanned - last;
        refresh[k] = cell_ticks() - last;
        for (int i = 0; i < changed; i++) {
            struct entry* e = find(ids[i]);
            CHECK(e && e->tree && !memcmp(roots[i], e->root, 32));
            write_tree(blocks[i], ++value, roots[i]);
        }
        uint64_t start = cell_ticks();
        CHECK(cell_commit(handles, changed, 0) > 0);
        control[k] = cell_ticks() - start;
        CHECK(scan(true, 0) == changed && !next());
    }
    SAY("discovery ns trees rows page changed burst armed unarmed scan refresh");
    number(trees);
    number(rows);
    number(page_size);
    number(changed);
    number(burst);
    median(commit);
    median(control);
    median(listing);
    median(refresh);
    SAY("\n");
}

static void catalog(void) {
    unsigned trees = 0;
    for (unsigned n = 1; n <= TREES; n *= 8) {
        while (trees < n) {
            unsigned i = trees++;
            handles[i] = cell_space_create(cell_store_handle(), 1, 0, ids[i]);
            CHECK(handles[i] > 0);
            blocks[i] = cell_space_map(handles[i], 0, 1);
            CHECK(blocks[i]);
            write_tree(blocks[i], 1, roots[i]);
        }
        CHECK(cell_commit(handles, n, 0) > 0);
        change();
        CHECK(scan(true, 0) >= 0);
        measure(n, 1, 1);
    }
    measure(TREES, 1, 8);
    measure(TREES, 8, 1);
    measure(TREES, TREES, 1);
    for (unsigned n = 0; n < 4096;) {
        int64_t private[TREES];
        for (unsigned i = 0; i < TREES; i++) {
            uint64_t id[2];
            private[i] = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
            CHECK(private[i] > 0);
        }
        CHECK(cell_commit(private, TREES, 0) > 0);
        for (unsigned i = 0; i < TREES; i++)
            CHECK(!cell_space_close(private[i]));
        n += TREES;
        if (n == 256 || n == 512 || n == 1024 || n == 4096) {
            CHECK(!next());
            measure(TREES, 1, 1);
        }
    }
    page_size = 512;
    measure(TREES, 1, 1);
}

struct result {
    uint64_t start;
    uint8_t  root[32];
};

static void writer(void) {
    const struct sys_event* e = wait_event();
    CHECK(e->ncaps == 2);
    int64_t port = e->caps[0], h = e->caps[1];
    cell_event_done();
    void* block = cell_space_map(h, 0, 1);
    CHECK(block);
    /* While the reader sleeps, privately publish, edit and retire. */
    uint64_t id[2];
    int64_t  hidden = cell_space_create(h, 1, SYS_SPACE_PRIVATE, id);
    CHECK(hidden > 0 && cell_commit(&hidden, 1, SYS_COMMIT_SYNC) > 0);
    uint64_t* word = cell_space_map(hidden, 0, 1);
    CHECK(word);
    *word = 42;
    CHECK(cell_commit(&hidden, 1, SYS_COMMIT_SYNC) > 0);
    retire(hidden);
    for (unsigned i = 0; i < SAMPLES + 2; i++) {
        e = wait_event();
        CHECK(e->endpoint == (uint64_t)port);
        cell_event_done();
        struct result r;
        write_tree(block, 10000 + i, r.root);
        r.start = cell_ticks();
        CHECK(cell_commit(&h, 1, 0) > 0);
        CHECK(!cell_msg_send(port, &r, sizeof r, NULL, 0, 0));
    }
}

static void concurrent(void) {
    int64_t  sent[2];
    uint32_t both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    int64_t  port = cell_channel_create(1, both, both | SYS_RIGHT_TRANSFER, &sent[0]);
    cell_space_unmap(handles[0]);
    sent[1] = handles[0];
    CHECK(port > 0 && cell_fork(1, NULL, 0, sent, 2) > 0);
    CHECK(wait_event()->kind == SYS_EVENT_READY);
    cell_event_done();
    CHECK(!next());
    uint64_t until = now() + 20000000;
    while (cell_wait_until(until))
        CHECK(!next());
    CHECK(now() >= until);
    uint64_t delivery[SAMPLES + 1];
    for (unsigned i = 0; i <= SAMPLES; i++) {
        if (i == SAMPLES)
            CHECK(!scan(true, port));
        else
            CHECK(!cell_msg_send(port, NULL, 0, NULL, 0, 0));
        change();
        uint64_t                end = cell_ticks();
        const struct sys_event* e = wait_event();
        struct result           r;
        CHECK(e->endpoint == (uint64_t)port && e->size == sizeof r);
        memcpy(&r, e->payload, sizeof r);
        cell_event_done();
        delivery[i] = end - r.start;
        CHECK(scan(true, 0) == 1);
        struct entry* x = find(ids[0]);
        CHECK(x && x->tree && !memcmp(x->root, r.root, 32));
    }
    CHECK(!scan(true, 0));

    /* Publish while a read is pinned. The snapshot still gives the old
     * root. Its REVISION and the collection wake are independent. */
    int64_t h = cell_space_open(0, ids[0]);
    CHECK(h > 0);
    uint64_t              va = cell_space_reserve(h, 1);
    struct sys_space_info info;
    CHECK(va && !cell_space_snapshot_at(h, 0, 1, va, &info));
    CHECK(!cell_msg_send(port, NULL, 0, NULL, 0, 0));
    change();
    const struct sys_event* e = wait_event();
    uint64_t                revision[2];
    CHECK(e->kind == SYS_EVENT_REVISION && e->size == sizeof revision);
    memcpy(revision, e->payload, sizeof revision);
    cell_event_done();
    CHECK(revision[0] == (uint64_t)h && revision[1] > info.generation);
    uint32_t flags;
    uint8_t  root[32];
    CHECK(!kv_root_hash((void*)(uintptr_t)va, 0, &flags, root));
    CHECK(!cell_space_close(h));
    CHECK(!memcmp(root, find(ids[0])->root, 32));
    e = wait_event();
    struct result latest;
    CHECK(e->endpoint == (uint64_t)port && e->size == sizeof latest);
    memcpy(&latest, e->payload, sizeof latest);
    cell_event_done();
    CHECK(scan(true, 0) == 1 && !memcmp(latest.root, find(ids[0])->root, 32));
    CHECK(wait_event()->kind == SYS_EVENT_ENDED);
    cell_event_done();
    /* Exceed the cache. A pass after retiring the original trees
     * frees slots, so retry immediately even without another wake. */
    int64_t  extra[16];
    uint64_t last[2];
    for (unsigned i = 0; i < 16; i++) {
        extra[i] = cell_space_create(cell_store_handle(), 1, 0, last);
        CHECK(extra[i] > 0);
    }
    CHECK(cell_commit(extra, 16, 0) > 0);
    change();
    CHECK(scan(true, 0) < 0 && !find(last));
    handles[0] = cell_space_open(0, ids[0]);
    CHECK(handles[0] > 0);
    for (unsigned i = 1; i < TREES; i++)
        cell_space_unmap(handles[i]);
    for (unsigned i = 0; i < TREES; i += SYS_TX_DELETES_MAX)
        CHECK(cell_commit_delete(NULL, 0, &handles[i], SYS_TX_DELETES_MAX, SYS_COMMIT_UNHELD) > 0);
    change();
    CHECK(scan(true, 0) < 0);
    CHECK(scan(true, 0) > 0 && find(last) && !next());
    SAY("discovery commit to wake ns");
    median(delivery);
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 2)
        return;
    if (boot->entry) {
        writer();
        return;
    }
    while (!instance) {
        const struct sys_event* e = wait_event();
        struct sys_boot_message m;
        CHECK(e->size == sizeof m && e->ncaps == 1);
        memcpy(&m, e->payload, sizeof m);
        if (m.kind == SYS_BOOT_INSTANCE)
            instance = e->caps[0];
        cell_event_done();
    }
    membership();
    catalog();
    /* A fork shares the heap. Give up the raw replicator's writable
     * mapping before the child asks for it. Neither uses the heap. */
    CHECK(!hcall(SYS_OP_SPACE_UNMAP, boot->heap, 0, 0, 0, 0, 0));
    concurrent();
    /* A named fork publishes a store without a writer COMMIT. */
    static const char word[SYS_SPAWN_WORD_MAX] = "named";
    CHECK(cell_fork_attached(2, NULL, 0, NULL, 0, word) > 0);
    change();
    CHECK(scan(true, 0) == 1);
    SAY("discovery passed\n");
}
