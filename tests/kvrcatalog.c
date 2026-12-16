/* K4. Drive the production G follower over a local peer Channel.
 * ./run.sh incognito=1 first=1 _build/apps/replicator.g.bin _build/tests/kvrcatalog.bin */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

#define CHECK(x)                  \
    do {                          \
        if (!(x))                 \
            fail("catalog: " #x); \
    } while (0)
#define SAMPLES 21
static int64_t    link;
static struct kv  db;
static struct kvt catalog_tree;
static uint64_t   serial;
static uint8_t    root[32];

static void receive(uint16_t kind, uint32_t size, const uint64_t* id, const uint8_t* hash) {
    cell_msg_recv(link, 1);
    uint64_t until = build_now() + 2000000000;
    for (;;) {
        const struct sys_event* e = cell_event_next();
        if (!e) {
            CHECK(cell_wait_until(until) > 0);
            continue;
        }
        if (e->kind != SYS_EVENT_COMMITTED && e->kind != SYS_EVENT_READY
            && e->kind != SYS_EVENT_TAKEN)
        {
            CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)link);
            CHECK(e->size == size && e->payload[4] == kind);
            if (id)
                CHECK(!memcmp(e->payload + 8, id, 16));
            if (hash)
                CHECK(!memcmp(e->payload + 24, hash, 32));
            cell_event_done();
            return;
        }
        cell_event_done();
    }
}

/* A known ID, even an empty store, gets OPEN after a hint. An
 * unlinked ID gets no reply. OVER delimits both cases. */
static void offer_turn(const uint64_t id[2]) {
    uint8_t hint[56] = { 56, 0, 0, 0, 105 };
    memcpy(hint + 8, id, 16);
    CHECK(cell_msg_send(link, hint, sizeof hint, NULL, 0, 0) >= 0);
    uint8_t over[8] = { 8, 0, 0, 0, 104 };
    CHECK(cell_msg_send(link, over, sizeof over, NULL, 0, 0) >= 0);
}

static void decline(void) {
    uint8_t none[8] = { 8, 0, 0, 0, 103 };
    CHECK(cell_msg_send(link, none, sizeof none, NULL, 0, 0) >= 0);
}

static void turn(const uint64_t id[2], bool known) {
    offer_turn(id);
    if (known) {
        receive(101, 24, id, NULL);
        decline();
    }
    receive(104, 8, NULL, NULL);
}

static uint64_t idle(void) {
    struct sys_inspect_cell c;
    uint64_t                until = build_now() + 2000000000;
    do {
        CHECK(
            hcall(
                SYS_OP_INSTANCE_INSPECT,
                instance_,
                (uintptr_t)&c,
                sizeof c,
                SYS_INSPECT_CELLS,
                0,
                0)
            == 1);
        CHECK(!c.index && (c.flags & SYS_INSPECT_REPLICATOR));
        if (c.state == SYS_CELL_STATE_WAITING)
            return c.exits;
    } while (build_now() < until);
    fail("replicator did not sleep");
    return 0;
}

/* Deleting a parent can finish before the walk unlinks its child.
 * Wait for the replicator to wake and go back to sleep. */
static void wait_change(uint64_t exits) {
    uint64_t until = build_now() + 2000000000;
    while (idle() == exits)
        CHECK(build_now() < until);
}

/* A failed direct map must survive both object recycling and a grant
 * left in an unread Channel. Neither release publishes a generation. */
static int64_t grant_relief(int64_t h, const uint64_t id[2], int64_t unrelated) {
    offer_turn(id);
    receive(101, 24, id, NULL);
    uint8_t have[8] = { 8, 0, 0, 0, 102 };
    CHECK(cell_msg_send(link, have, sizeof have, NULL, 0, 0) >= 0);
    receive(7, 10, NULL, NULL);
    receive(104, 8, NULL, NULL);

    uint64_t                exits = idle();
    struct sys_inspect_cell c;
    CHECK(
        hcall(SYS_OP_INSTANCE_INSPECT, instance_, (uintptr_t)&c, sizeof c, SYS_INSPECT_CELLS, 0, 0)
            == 1
        && !c.index);
    CHECK(!hcall(SYS_OP_CELL_PAUSE, instance_, 0, SYS_PAUSE, c.incarnation, 0, 0));
    drop(h);
    h = cell_space_open(cell_store_handle(), id);
    CHECK(h > 0);
    int64_t tx, rx;
    pair_or_fail(&tx, &rx);
    int64_t grant = cell_cap_clone(h, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_TRANSFER);
    CHECK(grant > 0);
    drop(h);
    struct sys_attachment snapshot = { (uint64_t)grant, SYS_RIGHT_SNAPSHOT, SYS_CAP_MOVE };
    CHECK(!cell_msg_send_attached(tx, "q", 1, &snapshot, 1, 0));
    CHECK(!hcall(SYS_OP_CELL_PAUSE, instance_, 0, SYS_RESUME, c.incarnation, 0, 0));
    wait_change(exits);
    exits = idle();
    drop(unrelated);
    CHECK(idle() == exits);
    CHECK(!hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, link, 1, 0, 0, 0, 0));

    drop(rx);
    receive(105, 56, id, root);
    uint8_t over[8] = { 8, 0, 0, 0, 104 };
    CHECK(cell_msg_send(link, over, sizeof over, NULL, 0, 0) >= 0);
    receive(101, 24, id, NULL);
    decline();
    receive(104, 8, NULL, NULL);
    drop(tx);
    SAY("catalog: queued grant relief after reacquisition passed\n");
    return cell_space_open(cell_store_handle(), id);
}

static int spaces_held(void) {
    struct sys_inspect_cap caps[128];
    int64_t                n = hcall(
        SYS_OP_INSTANCE_INSPECT, instance_, (uintptr_t)caps, sizeof caps, SYS_INSPECT_CAPS, 0, 0);
    CHECK(n > 0 && n < 128);
    int held = 0;
    for (int i = 0; i < n; i++)
        held += caps[i].kind == SYS_OBJ_SPACE;
    SAY("catalog: idle Space handles ");
    put_u64(held);
    SAY("\n");
    return held;
}

/* Rebuild one page so each transaction changes the same number of blocks. */
static uint64_t edit(int64_t h, const uint64_t id[2], bool expect) {
    uint8_t* base = cell_space_map(h, 0, 1);
    CHECK(base);
    memset(base, 0, KV_PAGE_SIZE);
    uint8_t  key[32];
    uint64_t replica;
    cell_space_tree_key(id, key, &replica);
    CHECK(!kv_open(&db, base, 1, 1, 1, 0));
    kvt_attach(&catalog_tree, &db);
    CHECK(!kvt_init(&catalog_tree, 0, key, replica, KVT_BRANCH_FACTOR));
    CHECK(kvt_begin_write(&catalog_tree, 0, ++serial) == KV_WRITER);
    CHECK(!kvt_put(&catalog_tree, KV_WRITER, key, 1, (uint8_t*)&serial, sizeof serial));
    CHECK(kvt_commit(&catalog_tree, KV_WRITER) > 0);
    uint32_t flags;
    CHECK(!kv_root_hash(base, 0, &flags, root) && (flags & KV_ROOT_TREE));
    uint64_t start = cell_ticks();
    CHECK(cell_commit(&h, 1, 0) > 0);
    if (expect)
        receive(105, 56, id, root);
    uint64_t elapsed = cell_ticks() - start;
    cell_space_unmap(h);
    return elapsed;
}

static void measure(int64_t h, const uint64_t id[2]) {
    uint64_t ns[SAMPLES];
    for (unsigned i = 0; i < SAMPLES; i++) {
        uint64_t v = edit(h, id, true) * 1000000000 / cell_ticks_per_second();
        unsigned j = i;
        while (j && ns[j - 1] > v) {
            ns[j] = ns[j - 1];
            j--;
        }
        ns[j] = v;
        idle();
    }
    SAY("catalog: commit to CHANGED ns ");
    put_u64(ns[SAMPLES / 2]);
    SAY("\n");
}

static unsigned visible(void) {
    static struct sys_inspect_space page[512];
    uint64_t                        cursor = 0;
    unsigned                        count = 0;
    for (;;) {
        int64_t n = hcall(
            SYS_OP_INSTANCE_INSPECT,
            instance_,
            (uintptr_t)page,
            sizeof page,
            SYS_INSPECT_SPACES,
            cursor,
            0);
        CHECK(n >= 0);
        if (!n)
            return count;
        for (int64_t i = 0; i < n; i++)
            count += !(page[i].flags & (SYS_SPACE_PRIVATE | SYS_SPACE_NEW | SYS_SPACE_DELETING));
        cursor = page[n - 1].index + 1;
    }
}

static void retire(int64_t h) {
    CHECK(cell_commit_delete(NULL, 0, &h, 1, SYS_COMMIT_SYNC | SYS_COMMIT_UNHELD) > 0);
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = boot->boot_cap;
    cell_msg_recv(boot_cap, 1);
    read_boot();
    self_look();
    int64_t  store = cell_store_handle(), held[64];
    uint64_t id[2], other[2], pending[2];
    int64_t  h = cell_space_create(store, 1, 0, id);
    CHECK(h > 0);
    edit(h, id, false);
    for (int i = 0; i < 40; i++) {
        held[i] = cell_space_create(store, 1, 0, i == 1 ? pending : other);
        CHECK(held[i] > 0);
    }
    CHECK(cell_commit(held, 40, 0) > 0);
    pair_or_fail(&link, &peer);
    replicator = 0;
    start_replicator();
    receive(100, 26, NULL, NULL);
    uint8_t hello[26] = { 26, 0, 0, 0, 100 };
    hello[24] = 1;
    CHECK(cell_msg_send(link, hello, sizeof hello, NULL, 0, 0) >= 0);
    h = grant_relief(h, id, held[39]);
    CHECK(h > 0);
    idle();
    SAY("catalog: visible Spaces ");
    put_u64(visible());
    SAY("\n");
    int handles = spaces_held();
    measure(h, id);
    uint64_t exits = idle();
    for (unsigned k = 0; k < 64; k++) {
        int64_t hidden[64];
        for (int i = 0; i < 64; i++) {
            hidden[i] = cell_space_create(store, 1, SYS_SPACE_PRIVATE, other);
            CHECK(hidden[i] > 0);
        }
        CHECK(cell_commit(hidden, 64, 0) > 0);
        for (int i = 0; i < 64; i++)
            drop(hidden[i]);
    }
    CHECK(idle() == exits);
    measure(h, id);
    CHECK(spaces_held() == handles);

    /* A private ancestor, a metadata-only birth, then a live writer.
     * Removal of the ancestor has to evict the child's cached tree. */
    int64_t parent = cell_space_create(store, 1, SYS_SPACE_PRIVATE, other);
    CHECK(parent > 0 && cell_commit(&parent, 1, 0) > 0);
    retire(held[0]);
    CHECK(handles == 2);
    uint64_t before = idle();
    int64_t  child = cell_space_create(parent, 1, 0, other);
    CHECK(child > 0 && cell_commit(&child, 1, 0) > 0);
    wait_change(before);
    turn(other, true);
    edit(child, other, true);
    drop(child);
    before = idle();
    retire(parent);
    wait_change(before);
    turn(other, false);
    /* New rows precede removal of stale entries on a full pass. The
     * final tree must become visible as soon as a slot frees up. */
    unsigned n = visible();
    CHECK(n > 40 && n < 64);
    for (unsigned i = 40; i < 40 + 64 - n; i++) {
        held[i] = cell_space_create(store, 1, 0, other);
        CHECK(held[i] > 0);
    }
    CHECK(cell_commit(held + 40, 64 - n, 0) > 0);
    idle();
    child = cell_space_create(store, 1, 0, other);
    CHECK(child > 0);
    edit(child, other, false);
    uint8_t last[32];
    memcpy(last, root, 32);
    edit(h, id, true);
    idle();
    /* Retire the only slot we can release with OPEN still outstanding.
     * The late NONE belongs to the old ID. No other commit follows. */
    offer_turn(pending);
    receive(101, 24, pending, NULL);
    retire(held[1]);
    idle();
    decline();
    receive(105, 56, other, last);
    receive(104, 8, NULL, NULL);
    idle();
    CHECK(spaces_held() == 2);
    retire(child);
    retire(h);
    SAY("catalog passed\n");
}
