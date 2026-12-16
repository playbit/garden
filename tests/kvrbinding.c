/* A first cell drives sys.replicator over a local peer Channel. Run with
 * first=2, the replicator and this binary twice (starter and live owner).
 * Only the starter chooses the default store. See docs/kvr.md 5. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

#define CHECK(x)                    \
    do {                            \
        if (!(x))                   \
            fail("raw owner: " #x); \
    } while (0)

static int64_t    link;
static uint64_t   home_id[2], other_id[2];
static struct kv  other_db, remote_db;
static struct kvt other, remote;
static uint8_t    packet[KVTS_FRAME_MAX];

static void put(struct kvt* t, uint8_t key) {
    int64_t w = kvt_begin_write(t, 0, kvt_now_ms(cell_time()));
    CHECK(w == KV_WRITER && !kvt_put(t, w, &key, 1, &key, 1));
    CHECK(kvt_commit(t, w) > 0 && cell_commit(&t->s->host, 1, 0) > 0);
}

static void init_tree(struct kvt* t, struct kv* db, const uint64_t id[2], uint8_t key) {
    uint8_t  hash[32];
    uint64_t replica;
    cell_space_tree_key(id, hash, &replica);
    kvt_attach(t, db);
    CHECK(!kvt_init(t, 0, hash, replica, KVT_BRANCH_FACTOR));
    put(t, key);
}

static void digest(struct kvt* t, uint8_t out[32]) {
    int64_t r = kv_begin_read(t->s, 0);
    CHECK(r >= 0 && !kvt_root_hash(t, r, out) && !kv_end_read(t->s, r));
}

static const struct sys_event* next_on(int64_t h, uint32_t kind) {
    uint64_t until = build_now() + UINT64_C(5000000000);
    cell_msg_recv(h, 1);
    for (;;) {
        const struct sys_event* e = cell_event_next();
        if (!e) {
            CHECK(cell_wait_until(until) > 0);
            continue;
        }
        if (e->kind == SYS_EVENT_TAKEN || e->kind == SYS_EVENT_REVISION
            || e->kind == SYS_EVENT_COMMITTED || e->kind == SYS_EVENT_READY)
        {
            cell_event_done();
            continue;
        }
        CHECK(e->endpoint == (uint64_t)h && e->kind == kind);
        return e;
    }
}

static void closed(int64_t h) {
    next_on(h, SYS_EVENT_CLOSED);
    cell_event_done();
    drop(h);
}

static int64_t offer(int64_t store) {
    int64_t local, port;
    pair_or_fail(&local, &port);
    int64_t                 proof = cell_cap_clone(store, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_TRANSFER);
    struct sys_boot_message m = {
        .kind = SYS_BOOT_OWNER, .cell = 1, .recv.tag = 1, .gpu_send.tag = 1
    };
    struct sys_attachment caps[] = {
        { (uint64_t)proof, SYS_RIGHT_SNAPSHOT, SYS_CAP_MOVE },
        { (uint64_t)port, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_CAP_MOVE }
    };
    CHECK(proof > 0);
    uint64_t deadline = cell_ticks() + cell_ticks_per_second();
    int64_t  r;
    do {
        r = cell_msg_send_attached(to_replicator, &m, sizeof m, caps, 2, 0);
    } while (r == SYS_E_FULL && cell_ticks() < deadline);
    CHECK(r >= 0);
    return local;
}

/* The test retains only RECV on an idle endpoint. The other side has
 * to observe EOF and drop its end before this reader can return. */
static int64_t fill(void) {
    int64_t first = 0, second = 0;
    for (int i = 1; i <= 64; i++) {
        uint64_t id[2];
        int64_t  h = cell_space_create(cell_store_handle(), 1, 0, id);
        CHECK(h > 0 && cell_commit(&h, 1, 0) > 0);
        int64_t granted = offer(h);
        if (i == 1)
            first = granted;
        if (i == 2)
            second = granted;
        if (i == 64) {
            closed(granted); /* the default store occupies slot zero */
            CHECK(!hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, first, 1, 0, 0, 0, 0));
            int64_t rx = cell_cap_clone(first, SYS_RIGHT_RECV);
            CHECK(rx > 0);
            drop(first);
            closed(rx);
            int64_t refill = offer(h);
            closed(offer(h)); /* barrier after refilling the idle slot */
            CHECK(!hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, refill, 1, 0, 0, 0, 0));
        }
        drop(h);
    }
    SAY("raw owner: full table and idle closure\n");
    return second;
}

static void frame(uint16_t kind, const void* body, uint32_t size) {
    uint8_t  bytes[64] = { 0 };
    uint32_t n = size + 8;
    CHECK(n <= sizeof bytes);
    memcpy(bytes, &n, 4);
    memcpy(bytes + 4, &kind, 2);
    memcpy(bytes + 8, body, size);
    CHECK(cell_msg_send(link, bytes, n, NULL, 0, 0) >= 0);
}

static int      hinted;
static uint32_t receive(void) {
    for (;;) {
        const struct sys_event* e = next_on(link, SYS_EVENT_MESSAGE);
        uint32_t                n = e->size;
        CHECK(!e->ncaps && n >= 8);
        memcpy(packet, e->payload, n);
        cell_event_done();
        if (packet[4] != 105)
            return n;
        if (n == 56 && !memcmp(packet + 8, home_id, 16))
            hinted = 1;
    }
}

static void expect_hint(void) {
    const struct sys_event* e = next_on(link, SYS_EVENT_MESSAGE);
    CHECK(e->size == 56 && e->payload[4] == 105 && !memcmp(e->payload + 8, home_id, 16));
    cell_event_done();
}

static void serve(void) {
    static struct kvts_serve server;
    CHECK(!kvts_serve_begin(&server, &remote, 0));
    while (kvts_serve_status(&server) == KVTS_WORKING) {
        uint32_t n = receive();
        CHECK(!kvts_serve_in(&server, packet, n));
        while ((n = kvts_serve_out(&server, packet, sizeof packet)))
            CHECK(n <= SYS_MSG_MAX && cell_msg_send(link, packet, n, NULL, 0, 0) >= 0);
    }
    CHECK(!kvts_serve_end(&server));
}

static int  refusals;
static void turn(void) {
    for (;;) {
        uint32_t n = receive();
        if (packet[4] == 104)
            return;
        CHECK(n == 24 && packet[4] == 101);
        frame(102, NULL, 0);
        if (!memcmp(packet + 8, other_id, 16)) {
            CHECK(receive() == 10 && packet[4] == 7); /* direct map is BUSY */
            refusals++;
        } else {
            CHECK(!memcmp(packet + 8, home_id, 16));
            serve();
            return;
        }
    }
}

/* The new cell holds a second writable tree besides its default store.
 * It runs the real boot sync handler. Hold the ACK behind a live writer. */
static void live_owner(const struct sys_boot_info* boot) {
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    const struct sys_event* e = cell_event_wait();
    CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == boot->boot_cap && e->ncaps == 1);
    CHECK(cell_kv_open((int64_t)e->caps[0], &other_db) == 0);
    cell_event_done();
    struct kv* s = cell_store();
    int64_t    w = kv_begin_write(s, 0);
    CHECK(w == KV_WRITER);
    CHECK(cell_msg_send(boot->boot_cap, NULL, 0, NULL, 0, 0) >= 0);
    /* Signal only once the real runtime has deferred APPLY. */
    uint64_t until = build_now() + UINT64_C(5000000000);
    for (;;) {
        e = cell_event_peek(0);
        if (!e) {
            CHECK(cell_wait_until(until) > 0);
            continue;
        }
        bool apply = e->endpoint == boot->sync && e->kind == SYS_EVENT_MESSAGE
                  && e->payload[0] == SYNC_APPLY;
        if (e->endpoint == boot->sync)
            CHECK(cell_sync_event(e) == 2);
        cell_event_done();
        if (apply)
            break;
    }
    CHECK(cell_msg_send(boot->boot_cap, NULL, 0, NULL, 0, 0) >= 0);
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    while ((e = cell_event_wait())->kind != SYS_EVENT_MESSAGE || e->endpoint != boot->boot_cap)
        cell_event_done();
    cell_event_done();
    CHECK(!kv_abort(s, w));
    cell_sync_idle();
    SAY("raw owner: replacement released writer\n");
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    while (cell_event_wait()->kind != SYS_EVENT_CLOSED)
        cell_event_done();
}

static int64_t replace(void) {
    int64_t tx, rx;
    pair_or_fail(&tx, &rx);
    int64_t alias = cell_space_open(cell_store_handle(), other_id);
    CHECK(alias > 0);
    CHECK(cell_msg_send(tx, NULL, 0, &alias, 1, 0) >= 0);
    int64_t heap = hcall(
        SYS_OP_SPACE_OPEN, instance_, (uintptr_t)"test", 4, SYS_SPACE_OPEN_HEAP, 0, 0);
    CHECK(heap > 0);
    struct sys_cell_spawn a = {
        .instance = instance_,
        .binary = binaries[1].mem,
        .size = binaries[1].size,
        .slot = 1,
        .name = "different label",
        .spawn_root = { 1, 2 },
        .heap = heap,
        .store = cell_space_open(cell_store_handle(), home_id),
        .boot = { rx, SYS_RIGHT_SAME, SYS_CAP_MOVE }
    };
    struct started made = { 0 };
    CHECK(spawn_root(&a, 0, 0, REPLACE_OWNER, &made) > 0 && !made.owner_error);
    next_on(tx, SYS_EVENT_MESSAGE);
    cell_event_done();
    return tx;
}

static int64_t batch(int64_t port) {
    const struct sys_event* e = next_on(port, SYS_EVENT_MESSAGE);
    CHECK(e->ncaps == 1 && e->payload[0] == SYNC_HELLO);
    int64_t memory = e->caps[0];
    cell_event_done();
    e = next_on(port, SYS_EVENT_MESSAGE);
    CHECK(!e->ncaps && e->payload[0] == SYNC_APPLY);
    cell_event_done();
    return memory;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->sync) {
        live_owner(boot);
        return;
    }
    boot_cap = boot->boot_cap;
    cell_msg_recv(boot_cap, 1);
    read_boot();
    self_look();
    struct kvt       original;
    static struct kv home;
    int64_t          grant = cell_space_create(cell_store_handle(), 1, 0, home_id);
    CHECK(grant > 0 && !cell_kv_open(grant, &home));
    init_tree(&original, &home, home_id, 9);
    int64_t h = cell_space_create(cell_store_handle(), 1, 0, other_id);
    CHECK(h > 0 && !cell_kv_open(h, &other_db));
    init_tree(&other, &other_db, other_id, 8);
    uint8_t before[32], after[32];
    digest(&other, before);
    uint64_t id[2];
    h = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    CHECK(h > 0 && !cell_kv_open(h, &remote_db));
    init_tree(&remote, &remote_db, home_id, 2);
    pair_or_fail(&link, &peer);
    replicator = 0;
    start_replicator();
    CHECK(receive() == 26 && packet[4] == 100);
    closed(offer(remote_db.host)); /* private grants cannot designate a raw owner */
    int64_t broken = offer(grant);
    closed(offer(grant));
    int64_t idle = fill();
    uint8_t hello[18];
    memset(hello, 0, 16); /* The local replicator follows. */
    hello[16] = 1;
    hello[17] = 0;
    frame(100, hello, 18);
    frame(104, NULL, 0);
    turn();
    drop(batch(broken));
    CHECK(cell_msg_send(broken, "?", 1, NULL, 0, 0) >= 0);
    closed(broken);
    turn();
    CHECK(refusals == 1 && packet[4] == 104);
    broken = offer(grant);
    closed(offer(grant));
    frame(104, NULL, 0);
    turn();
    drop(batch(broken));
    int64_t               gift = cell_mem_create(SYS_PAGE_SIZE);
    struct sys_attachment cap = { (uint64_t)gift, SYS_RIGHT_READ, SYS_CAP_MOVE };
    struct sync_message   ack = { .kind = SYNC_ACK };
    CHECK(gift > 0 && cell_msg_send_attached(broken, &ack, sizeof ack, &cap, 1, 0) >= 0);
    closed(broken);
    turn();
    CHECK(refusals == 2 && packet[4] == 104);
    SAY("raw owner: short and attached replies retired their bindings\n");
    /* A refusal lasts through an idle period and an unrelated owner's
     * Retry. Only the refusing endpoint can request another turn. */
    int64_t full = offer(grant);
    closed(offer(grant));
    frame(104, NULL, 0);
    turn();
    drop(batch(full));
    ack.applied = KV_E_FULL;
    CHECK(cell_msg_send(full, &ack, sizeof ack, NULL, 0, 0) >= 0);
    turn();
    CHECK(refusals == 3 && packet[4] == 104);
    struct sync_message retry = { .kind = SYNC_RETRY };
    CHECK(cell_msg_send(idle, &retry, sizeof retry, NULL, 0, 0) >= 0);
    uint64_t until = build_now() + UINT64_C(2200000000);
    while (build_now() < until) {
        CHECK(cell_wait_until(until) >= 0);
        const struct sys_event* e;
        while ((e = cell_event_next())) {
            CHECK(e->kind != SYS_EVENT_MESSAGE && e->kind != SYS_EVENT_CLOSED);
            cell_event_done();
        }
    }
    CHECK(!hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, link, 1, 0, 0, 0, 0));
    CHECK(cell_msg_send(full, &retry, sizeof retry, NULL, 0, 0) >= 0);
    expect_hint();
    frame(104, NULL, 0);
    turn();
    CHECK(next_on(full, SYS_EVENT_MESSAGE)->payload[0] == SYNC_APPLY);
    cell_event_done();
    /* Close SEND during APPLY. No ACK or cell exit will arrive. */
    int64_t reader_only = cell_cap_clone(full, SYS_RIGHT_RECV);
    CHECK(reader_only > 0);
    hinted = 0;
    drop(full);
    closed(reader_only);
    turn();
    CHECK(hinted);
    CHECK(refusals == 4 && packet[4] == 104);
    SAY("raw owner: binding-specific Retry and close during APPLY\n");
    int64_t old = offer(grant);
    expect_hint();
    closed(offer(grant));
    frame(104, NULL, 0);
    turn();
    int64_t        memory = batch(old);
    uint8_t        saved[256];
    const uint8_t* bytes = cell_mem_map(memory, NULL);
    CHECK(bytes);
    memcpy(saved, bytes, sizeof saved);
    int64_t ro = cell_cap_clone(grant, SYS_RIGHT_SNAPSHOT);
    CHECK(ro > 0 && !cell_kv_close(&home));
    hinted = 0;
    int64_t client = replace();
    CHECK(!cell_kv_close(&other_db)); /* overlap the grants, keeping the direct map busy */
    turn();                           /* finish the interrupted turn */
    CHECK(hinted);
    CHECK(refusals == 5 && packet[4] == 104);
    put(&remote, 1);
    frame(104, NULL, 0);
    turn();
    next_on(client, SYS_EVENT_MESSAGE);
    cell_event_done();
    struct sync_message stale = { .kind = SYNC_ACK, .applied = 1 };
    CHECK(cell_msg_send(old, &retry, sizeof retry, NULL, 0, 0) == SYS_E_CLOSED);
    CHECK(cell_msg_send(old, &stale, sizeof stale, NULL, 0, 0) == SYS_E_CLOSED);
    CHECK(!hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, link, 1, 0, 0, 0, 0));
    CHECK(cell_msg_send(client, NULL, 0, NULL, 0, 0) >= 0);
    turn();
    CHECK(packet[4] == 104 && refusals == 6);
    CHECK(!memcmp(saved, bytes, sizeof saved));
    h = cell_space_open(cell_store_handle(), other_id);
    CHECK(h > 0 && !cell_kv_open_snapshot(h, &other_db, NULL));
    kvt_attach(&other, &other_db);
    digest(&other, after);
    CHECK(!memcmp(before, after, sizeof before));
    CHECK(!cell_kv_open_snapshot(ro, &home, NULL));
    int64_t reader = kv_begin_read(&home, 0);
    kvt_attach(&original, &home);
    for (uint8_t k = 1; k <= 2; k++) {
        struct kvt_entry leaf;
        CHECK(kvt_get(&original, reader, &k, 1, &leaf) == 1 && *leaf.value == k);
    }
    SAY("raw owner: replacement, stale ACK, old Memory and unrelated tree passed\n");
}
