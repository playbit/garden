/* K4 direct admission. A cooperating app signals after each mutation.
 * The raw replicator runs the real puller against an in-memory peer.
 * ./run.sh incognito=1 replicator=0 _build/tests/kvrprogress.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof(s) - 1)
#define CHECK(x)                                \
    do {                                        \
        if (!(x)) {                             \
            SAY("kvrprogress FAILED " #x "\n"); \
            cell_exit(1);                       \
        }                                       \
    } while (0)

static const struct sys_event* next(void) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_READY && e->kind != SYS_EVENT_COMMITTED)
            return e;
        cell_event_done();
    }
}

static void expect(uint32_t kind, int64_t handle) {
    if (kind == SYS_EVENT_MESSAGE)
        cell_msg_recv(handle, 1);
    const struct sys_event* e = next();
    CHECK(e->kind == kind && e->endpoint == (uint64_t)handle);
    if (kind == SYS_EVENT_ENDED) {
        struct sys_ended end;
        CHECK(e->size == sizeof end);
        memcpy(&end, e->payload, sizeof end);
        CHECK(end.code == 0);
    }
    cell_event_done();
}

static void signal_peer(int64_t port) {
    CHECK(cell_msg_send(port, NULL, 0, NULL, 0, 0) == 0);
}

static void drop(int64_t h) {
    CHECK(cell_cap_drop(h) == 0);
}

static int64_t channel(int64_t* far) {
    uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
    int64_t  h = cell_channel_create(1, rights, rights, far);
    CHECK(h > 0);
    return h;
}

struct ids {
    uint64_t tree[2], hidden[2];
};

/* The sender exits after enqueue. A credit would deliver into the app's
 * table immediately, defeating the queued-grant case. */
static void enqueue(int64_t port, int64_t root, const uint64_t id[2], bool deliver) {
    int64_t caps[2];
    int64_t reader = channel(&caps[0]);
    CHECK(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, reader, 0, 0, 0, 0, 0) == 0);
    caps[1] = cell_space_open(root, id);
    CHECK(caps[1] > 0);
    int64_t sender = cell_fork(2, NULL, 0, caps, 2);
    CHECK(sender > 0);
    expect(SYS_EVENT_ENDED, sender);
    drop(sender);
    signal_peer(port);
    expect(SYS_EVENT_MESSAGE, port);
    if (deliver) {
        cell_msg_recv(reader, 1);
        const struct sys_event* e = next();
        CHECK(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)reader && e->ncaps == 1);
        int64_t grant = e->caps[0];
        cell_event_done();
        signal_peer(port);
        expect(SYS_EVENT_MESSAGE, port);
        drop(grant);
    }
    drop(reader);
    signal_peer(port);
}

static struct kv  db;
static struct kvt tree;

static void application(int64_t port, int64_t root) {
    struct ids ids;
    int64_t    commits[2];
    commits[0] = cell_space_create(root, 1, 0, ids.tree);
    commits[1] = cell_space_create(root, 1, SYS_SPACE_PRIVATE, ids.hidden);
    CHECK(commits[0] > 0 && commits[1] > 0);
    CHECK(cell_kv_open(commits[0], &db) == 0);
    uint8_t  key[SHA256_SIZE];
    uint64_t replica;
    cell_space_tree_key(ids.tree, key, &replica);
    kvt_attach(&tree, &db);
    CHECK(kvt_init(&tree, 0, key, replica, KVT_BRANCH_FACTOR) == 0);
    CHECK(cell_msg_send(port, &ids, sizeof ids, NULL, 0, 0) == 0);
    expect(SYS_EVENT_MESSAGE, port);
    CHECK(cell_commit(commits, 2, 0) > 0);
    signal_peer(port);
    expect(SYS_EVENT_MESSAGE, port);
    CHECK(cell_kv_close(&db) == 0);
    signal_peer(port);
    expect(SYS_EVENT_MESSAGE, port);
    enqueue(port, root, ids.tree, false);
    expect(SYS_EVENT_MESSAGE, port);
    enqueue(port, root, ids.tree, true);
    expect(SYS_EVENT_MESSAGE, port);
}

/* Read the committed meta page through a short-lived snapshot. */
static void check_root(const uint64_t id[2], const uint8_t* expected) {
    static uint8_t meta[KV_PAGE_SIZE];
    int64_t        h = cell_space_open(0, id);
    CHECK(h > 0 && cell_space_read(h, 0, meta, sizeof meta) > 0);
    CHECK(cell_space_close(h) == 0);
    uint8_t  hash[SHA256_SIZE];
    uint32_t flags;
    CHECK(kv_root_hash(meta, 0, &flags, hash) == 0 && (flags & KV_ROOT_TREE));
    CHECK(!memcmp(hash, expected, sizeof hash));
}

/* Add one row per successful admission. The step tags match std.kvts. */
static void pull(const uint64_t id[2], int held) {
    enum { DONE, INPUT, OUTPUT };
    int64_t r = cell_kvts_pull((const uint8_t*)id, 16);
    if (held) {
        CHECK(r == SYS_E_BUSY);
        return;
    }
    CHECK(r == 0);
    static uint8_t           pages[KV_BLOCK_SIZE] __attribute__((aligned(KV_PAGE_SIZE)));
    static struct kvts_serve server;
    static uint8_t           frame[KVTS_FRAME_MAX], row;
    uint8_t                  hash[SHA256_SIZE];
    if (!row) {
        uint64_t replica;
        cell_space_tree_key(id, hash, &replica);
        CHECK(kv_open(&db, pages, 1, 1, 1, 0) == 0);
        kvt_attach(&tree, &db);
        CHECK(kvt_init(&tree, 0, hash, replica == 1 ? 2 : 1, KVT_BRANCH_FACTOR) == 0);
    }
    row++;
    int64_t writer = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    CHECK(writer == KV_WRITER);
    CHECK(kvt_put(&tree, writer, &row, 1, &row, 1) == 0);
    CHECK(kvt_commit(&tree, writer) > 0);
    CHECK(kvts_serve_begin(&server, &tree, 0) == 0);
    for (int i = 0; i < 64; i++) {
        int64_t n;
        int64_t tag = cell_kvts_next(frame, sizeof frame, &n);
        if (tag == OUTPUT) {
            CHECK(kvts_serve_in(&server, frame, (uint32_t)n) == 0);
        } else if (tag == INPUT) {
            uint32_t len = kvts_serve_out(&server, frame, sizeof frame);
            CHECK(len && cell_kvts_feed(frame, len) == 0);
        } else {
            CHECK(tag == DONE && n == 1 && kvts_serve_end(&server) == 0);
            check_root(id, frame);
            return;
        }
    }
    CHECK(0);
}

static void step(int64_t port) {
    signal_peer(port);
    expect(SYS_EVENT_MESSAGE, port);
}

static void probe(int64_t port) {
    const struct sys_event* e = next();
    struct ids              ids;
    CHECK(e->endpoint == (uint64_t)port && e->size == sizeof ids);
    memcpy(&ids, e->payload, sizeof ids);
    cell_event_done();
    step(port);
    CHECK(cell_space_open(0, ids.hidden) == SYS_E_INVALID);
    pull(ids.tree, 1);
    SAY("kvrprogress: live publication, private excluded, writer busy\n");

    step(port);
    pull(ids.tree, 0);
    SAY("kvrprogress: live drop, one row pulled\n");
    step(port);
    pull(ids.tree, 1);
    SAY("kvrprogress: sender ended, queue still excludes WRITE\n");
    step(port);
    pull(ids.tree, 0);
    SAY("kvrprogress: queue discard, one more row pulled\n");
    step(port);
    pull(ids.tree, 1);
    step(port);
    pull(ids.tree, 1);
    step(port);
    pull(ids.tree, 0);
    SAY("kvrprogress: delivery still busy, recipient drop pulled third row\n");
    signal_peer(port);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry) {
        const struct sys_event* e = next();
        CHECK(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 2);
        int64_t port = e->caps[0], grant = e->caps[1];
        cell_event_done();
        if (boot->entry == 2)
            CHECK(cell_msg_send(port, NULL, 0, &grant, 1, 0) == 0);
        else
            application(port, grant);
        return;
    }
    cell_msg_recv((int64_t)boot->boot_cap, 2);
    for (int i = 0; i < 2; i++) {
        const struct sys_event* e = next();
        struct sys_boot_message m;
        CHECK(e->endpoint == boot->boot_cap && e->size == sizeof m && e->ncaps == 1);
        memcpy(&m, e->payload, sizeof m);
        CHECK(m.kind == (i ? SYS_BOOT_INSTANCE : SYS_BOOT_PEER));
        drop(e->caps[0]);
        cell_event_done();
    }
    /* An unnamed fork shares our heap. Release the raw writer window
     * before the fork. This fixture uses only RAM from here on. */
    CHECK(hcall(SYS_OP_SPACE_UNMAP, boot->heap, 0, 0, 0, 0, 0) == 0);
    int64_t  grants[2];
    int64_t  port = channel(&grants[0]);
    uint64_t root[2];
    grants[1] = cell_space_create(cell_store_handle(), 1, 0, root);
    CHECK(grants[1] > 0 && cell_commit(&grants[1], 1, 0) > 0);
    cell_msg_recv(port, 1);
    int64_t app = cell_fork(1, NULL, 0, grants, 2);
    CHECK(app > 0);
    probe(port);
    expect(SYS_EVENT_ENDED, app);
    drop(app);
    SAY("kvrprogress: ok\n");
}
