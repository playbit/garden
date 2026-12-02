/* KVR owner binding (docs/kvr.md). Alone, exercise deferred APPLY and
 * close/rebind. With peer=, pull one leaf each way between private children
 * over the test link. The fixture sends real owner messages on a local Channel.
 */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof(s) - 1)
#define CHECK(expr)                              \
    do {                                         \
        if (!(expr)) {                           \
            SAY("kvrowner: failed " #expr "\n"); \
            cell_exit(1);                        \
        }                                        \
    } while (0)

static struct kv      child, committed;
static struct kvt     selected, original;
static const uint64_t logical_id[2] = { 1, 2 };
static int64_t        sender, memory;
static uint8_t*       batch;
static uint8_t        large[KVT_VALUE_MAX];

static void write_row(struct kvt* tree, uint64_t key) {
    int64_t w = kvt_begin_write(tree, 0, kvt_now_ms(cell_time()));
    CHECK(w == KV_WRITER);
    CHECK(
        kvt_put(tree, w, (const uint8_t*)&key, sizeof key, (const uint8_t*)&key, sizeof key) == 0);
    CHECK(kvt_commit(tree, w) > 0);
}

static void check_row(struct kvt* tree, uint64_t key, int present) {
    int64_t          r = kv_begin_read(tree->s, 0);
    struct kvt_entry e;
    CHECK(r >= 0);
    int64_t n = kvt_get(tree, r, (const uint8_t*)&key, sizeof key, &e);
    if (present) {
        CHECK(n == sizeof key && memcmp(e.value, &key, sizeof key) == 0);
    } else {
        CHECK(n == KV_E_NOTFOUND && !e.tombstone);
    }
    CHECK(kv_end_read(tree->s, r) == 0);
}

static void root_hash(struct kvt* tree, uint8_t out[SHA256_SIZE]) {
    int64_t r = kv_begin_read(tree->s, 0);
    CHECK(r >= 0 && kvt_root_hash(tree, r, out) == 0);
    CHECK(kv_end_read(tree->s, r) == 0);
}

static void connect_child(void) {
    sender = cell_sync_bind(&child);
    CHECK(sender > 0);
    memory = cell_mem_create(SYNC_BATCH_SIZE);
    CHECK(memory > 0);
    batch = cell_mem_map(memory, NULL);
    CHECK(batch != NULL);
    int64_t             ro = cell_cap_clone(memory, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    struct sync_message hello = { .kind = SYNC_HELLO };
    CHECK(ro > 0 && cell_msg_send(sender, &hello, sizeof hello, &ro, 1, 0) == 0);
}

static uint64_t bind_child(void) {
    uint64_t id[2], replica;
    uint8_t  hash_key[SHA256_SIZE];
    int64_t  space = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    CHECK(space > 0 && cell_kv_open(space, &child) == 0);
    cell_space_tree_key(logical_id, hash_key, &replica);
    kvt_attach(&selected, &child);
    CHECK(kvt_init(&selected, 0, hash_key, id[0], KVT_BRANCH_FACTOR) == 0);
    CHECK(cell_commit(&space, 1, 0) > 0);
    int64_t ro = cell_cap_clone(space, SYS_RIGHT_READ);
    CHECK(ro > 0 && cell_kv_open_snapshot(ro, &committed, NULL) == 0);
    cell_space_unmap(ro);
    CHECK(cell_kv_open_snapshot(ro, &committed, NULL) == 0);
    CHECK(cell_kv_close(&committed) == 0);
    int64_t alias = cell_space_open(cell_store_handle(), id);
    CHECK(alias > 0 && cell_kv_open(alias, &committed) == 0);
    CHECK(cell_sync_bind(&child) == SYS_E_BUSY);
    CHECK(cell_kv_close(&committed) == 0);
    connect_child();
    alias = cell_space_open(cell_store_handle(), id);
    CHECK(alias > 0 && cell_kv_open(alias, &committed) == SYS_E_BUSY);
    CHECK(cell_space_close(alias) == 0);
    return id[0];
}

/* A caller may open the boot handle directly before using cell_store.
 * Its close leaves the handle available. Binding another Space leaves
 * the default KV lazy, including when an old view has to be reopened. */
static void lazy_default(void) {
    int64_t h = cell_store_handle();
    CHECK(cell_kv_open(h, &child) == 0);
    CHECK(cell_sync_bind(&child) == SYS_E_BUSY);
    CHECK(cell_kv_close(&child) == 0);
    uint64_t id[2];
    h = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    CHECK(h > 0 && cell_kv_open(h, &child) == 0);
    int64_t alias = cell_space_open(cell_store_handle(), id);
    CHECK(alias > 0 && cell_kv_open(alias, &committed) == 0);
    uint64_t key = 0;
    while (committed.blocks == 1 && key < 4) {
        int64_t w = kv_begin_write(&committed, 0);
        CHECK(
            w >= 0 && kv_put(&committed, w, (uint8_t*)&key, sizeof key, large, sizeof large) == 0);
        CHECK(kv_commit(&committed, w) >= 0);
        key++;
    }
    CHECK(committed.blocks > child.blocks && cell_kv_close(&committed) == 0);
    CHECK(cell_sync_bind(&child) == SYS_E_BUSY);
    CHECK(cell_commit(&h, 1, 0) > 0 && cell_kv_close(&child) == 0);
    h = cell_space_open(cell_store_handle(), id);
    CHECK(h > 0 && cell_kv_open(h, &child) == 0);
    /* GROW has already succeeded; the KV still needs the new block's map. */
    int64_t extent = cell_space_grow(h, 1);
    CHECK(extent == child.blocks + 1);
    for (uint64_t next = 20; child.blocks < (uint64_t)extent && next < 24; next++) {
        int64_t w = kv_begin_write(&child, 0);
        CHECK(
            w >= 0
            && kv_put(&child, w, (const uint8_t*)&next, sizeof next, large, sizeof large) == 0);
        CHECK(kv_commit(&child, w) >= 0);
    }
    CHECK(child.blocks == (uint64_t)extent);
    struct sys_space_info info;
    int64_t               ro = cell_cap_clone(h, SYS_RIGHT_READ);
    uint64_t              va = cell_space_reserve(ro, 1);
    CHECK(va && cell_space_map_at(ro, 0, 1, va, &info) == 0);
    CHECK(info.blocks == (uint64_t)extent && cell_space_close(ro) == 0);
    int64_t peer = cell_sync_bind(&child);
    CHECK(peer > 0 && cell_kv_close(&child) == 0 && cell_cap_drop(peer) == 0);
}

static void send_leaf(const uint8_t* key, uint32_t klen, const uint8_t* entry, uint32_t elen) {
    struct sync_entry h = { klen, elen };
    uint64_t          bytes = (sizeof h + klen + elen + 7) & ~(uint64_t)7;
    CHECK(bytes <= SYNC_BATCH_SIZE);
    memcpy(batch, &h, sizeof h);
    memcpy(batch + sizeof h, key, klen);
    memcpy(batch + sizeof h + klen, entry, elen);
    struct sync_message apply = { .kind = SYNC_APPLY, .bytes = bytes, .count = 1 };
    CHECK(cell_msg_send(sender, &apply, sizeof apply, NULL, 0, 0) == 0);
}

/* Read the committed Space independently of the live KV and the ACK. */
static uint64_t snapshot(int64_t space, struct kv* db) {
    struct sys_space_info info;
    int64_t               ro = cell_cap_clone(space, SYS_RIGHT_READ);
    CHECK(ro > 0 && cell_kv_open_snapshot(ro, db, &info) == 0);
    return info.generation;
}

static struct sync_message receive_ack(int deferred) {
    int                 notices = 0;
    struct sync_message ack;
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE) {
            CHECK(e->size == sizeof ack);
            memcpy(&ack, e->payload, sizeof ack);
            if ((int64_t)e->endpoint == sender) {
                cell_event_done();
                break;
            }
            CHECK((int64_t)e->endpoint == cell_sync_endpoint() && ack.kind == SYNC_APPLY);
            notices++;
        }
        cell_event_done();
    }
    CHECK(notices == !deferred && ack.kind == SYNC_ACK);
    return ack;
}

static void check_ack(uint64_t key, int deferred) {
    struct sync_message ack = receive_ack(deferred);
    struct kvt          tree;
    CHECK(ack.applied == 1);
    CHECK(ack.generation > 0 && snapshot(child.host, &committed) == ack.generation);
    kvt_attach(&tree, &committed);
    check_row(&tree, key, 1);
    CHECK(cell_kv_close(&committed) == 0);
}

static void no_message(void) {
    for (const struct sys_event* e; (e = cell_event_next()) != NULL; cell_event_done())
        CHECK(e->kind != SYS_EVENT_MESSAGE);
}

/* Make a valid wire leaf in the uncommitted writer. Aborting it leaves
 * APPLY as the only way the leaf can reach the committed child. */
static int64_t defer_leaf(uint64_t key, const uint8_t* value, uint32_t size) {
    int64_t w = kvt_begin_write(&selected, 0, kvt_now_ms(cell_time()));
    CHECK(w == KV_WRITER);
    CHECK(kvt_put(&selected, w, (const uint8_t*)&key, sizeof key, value, size) == 0);
    struct kvt_entry e;
    CHECK(kvt_get(&selected, w, (const uint8_t*)&key, sizeof key, &e) == size);
    send_leaf((const uint8_t*)&key, sizeof key, e.hash, KVT_HEADER + e.value_len);
    no_message(); /* HELLO and APPLY consumed, no ACK or notice */
    return w;
}

static int64_t send_while_busy(uint64_t key) {
    return defer_leaf(key, (const uint8_t*)&key, sizeof key);
}

/* A one-block KV fits either large leaf alone. The local writer takes
 * the space the incoming leaf needs before the deferred APPLY retries. */
static void full_child(void) {
    CHECK(child.blocks == 1);
    child.capacity = 1;
    int64_t w = defer_leaf(4, large, sizeof large);
    CHECK(kvt_abort(&selected, w) == 0);
    w = kvt_begin_write(&selected, 0, kvt_now_ms(cell_time()));
    uint64_t local = 5;
    large[0] = (uint8_t)local;
    CHECK(w == KV_WRITER);
    CHECK(kvt_put(&selected, w, (const uint8_t*)&local, sizeof local, large, sizeof large) == 0);
    CHECK(kvt_commit(&selected, w) > 0);
    struct sync_message ack = receive_ack(1);
    CHECK(ack.applied == KV_E_FULL && ack.generation == 0 && !child.writer.open);
    check_row(&selected, 4, 0);
    SAY("kvrowner: full child refused the batch\n");
}

/* Fill the owner's pending-send table and withhold receive credit for the
 * ACK. The peer must be able to take it without another owner event poll. */
static void deferred_ack(void) {
    int64_t w = send_while_busy(1);
    memset(batch, 0, sizeof(struct sync_entry)); /* retry owns the accepted bytes */
    CHECK(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, sender, 0, 0, 0, 0, 0) == 0);
    int64_t receivers[SYS_SENDS_PENDING_MAX / SYS_CHANNEL_DEPTH];
    for (size_t i = 0; i < sizeof receivers / sizeof receivers[0]; i++) {
        int64_t tx = cell_channel_create(0, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &receivers[i]);
        CHECK(tx > 0);
        CHECK(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, receivers[i], 0, 0, 0, 0, 0) == 0);
        for (uint32_t j = 0; j < SYS_CHANNEL_DEPTH; j++)
            CHECK(cell_msg_send(tx, NULL, 0, NULL, 0, 0) > 0);
        CHECK(cell_cap_drop(tx) == 0);
    }

    CHECK(kvt_abort(&selected, w) == 0);
    no_message();
    /* A synchronous receive returns zero credits left: it delivered the
     * buffered ACK while every unrelated send is still pending. */
    CHECK(hcall(SYS_OP_MSG_RECV, sender, 1, 0, 0, 0, 0) == 0);
    check_ack(1, 1);
    for (size_t i = 0; i < sizeof receivers / sizeof receivers[0]; i++) {
        CHECK(cell_cap_drop(receivers[i]) == 0);
        for (uint32_t closed = 0; closed < SYS_CHANNEL_DEPTH;) {
            const struct sys_event* e = cell_event_wait();
            CHECK(e->kind != SYS_EVENT_MESSAGE);
            closed += e->kind == SYS_EVENT_CLOSED;
            cell_event_done();
        }
    }
    SAY("kvrowner: deferred leaf and buffered ACK verified against the committed child\n");
}

static void retry_and_rebind(void) {
    deferred_ack();
    int64_t w = send_while_busy(2);
    CHECK(cell_sync_close() == 0);
    CHECK(kvt_abort(&selected, w) == 0);
    check_row(&selected, 2, 0);
    CHECK(cell_kv_close(&child) == 0);
    CHECK(cell_cap_drop(sender) == 0 && cell_cap_drop(memory) == 0);
    /* Same KV address and hash key, new Space, Channel and Memory. */
    bind_child();
    no_message();
    check_row(&selected, 2, 0);
    w = send_while_busy(3);
    CHECK(kvt_abort(&selected, w) == 0);
    check_ack(3, 1);
    check_row(&selected, 2, 0);
    SAY("kvrowner: rebind discarded the stale leaf and accepted a fresh one\n");

    full_child();
    w = send_while_busy(6);
    CHECK(cell_cap_drop(sender) == 0); /* the ACK recipient exits before retry */
    CHECK(kvt_abort(&selected, w) == 0);
    no_message();
    check_row(&selected, 6, 1);
    CHECK(cell_kv_close(&child) == 0 && cell_cap_drop(memory) == 0);
    bind_child(); /* Close with HELLO delivered but still unread. */
    const struct sys_event* hello = NULL;
    for (uint32_t i = 0; (hello = cell_event_peek(i)) != NULL; i++) {
        if (hello->kind == SYS_EVENT_MESSAGE && (int64_t)hello->endpoint == cell_sync_endpoint())
            break;
    }
    CHECK(hello && hello->ncaps == 1);
    int64_t received = (int64_t)hello->caps[0];
    CHECK(cell_sync_close() == 0);
    CHECK(cell_mem_map(received, NULL) == NULL);
    no_message();
}

/* The child allocates past block zero. Clean its allocation block, then
 * let a different Space use the cell's dirty allowance for large blocks. */
static void dirty_quota(void) {
    for (uint64_t key = 10; child.blocks == 1 && key < 14; key++) {
        int64_t w = kvt_begin_write(&selected, 0, kvt_now_ms(cell_time()));
        CHECK(w == KV_WRITER);
        CHECK(kvt_put(&selected, w, (const uint8_t*)&key, sizeof key, large, sizeof large) == 0);
        CHECK(kvt_commit(&selected, w) > 0);
    }
    CHECK(child.blocks > 1);
    int64_t w = send_while_busy(9);
    CHECK(kvt_abort(&selected, w) == 0);
    CHECK(cell_commit(&child.host, 1, 0) > 0);
    uint64_t id[2];
    int64_t  pressure = cell_space_create(
        cell_store_handle(), SYS_DIRTY_SHARE + 1, SYS_SPACE_PRIVATE, id);
    uint8_t* blocks = cell_space_map(pressure, 0, SYS_DIRTY_SHARE + 1);
    CHECK(blocks != NULL);
    for (uint64_t i = 1; i <= SYS_DIRTY_SHARE; i++)
        CHECK(cell_space_prepare(blocks + i * SYS_BLOCK_SIZE) == 0);
    struct sync_message ack = receive_ack(1);
    CHECK(ack.applied == SYS_E_FULL && !ack.generation && !child.writer.open);
    check_row(&selected, 9, 0);
    CHECK(cell_space_close(pressure) == 0);
    w = send_while_busy(9);
    CHECK(kvt_abort(&selected, w) == 0);
    check_ack(9, 1);
    SAY("kvrowner: dirty quota refused a leaf and retry committed it\n");
}

/* Space publication refuses a child whose parent has yet to be born.
 * Publishing both later must still expose the root preceding the refusal. */
static void refused_publication(void) {
    uint64_t id[2], replica;
    uint8_t  key[SHA256_SIZE], before[SHA256_SIZE], after[SHA256_SIZE];
    int64_t  parent = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    CHECK(parent > 0);
    int64_t space = cell_space_create(parent, 1, SYS_SPACE_PRIVATE, id);
    CHECK(space > 0 && cell_kv_open(space, &child) == 0);
    cell_space_tree_key(logical_id, key, &replica);
    kvt_attach(&selected, &child);
    CHECK(kvt_init(&selected, 0, key, replica, KVT_BRANCH_FACTOR) == 0);
    write_row(&selected, 7);
    root_hash(&selected, before);
    connect_child();
    int64_t w = send_while_busy(8);
    CHECK(kvt_abort(&selected, w) == 0);
    struct sync_message ack = receive_ack(1);
    CHECK(ack.applied == SYS_E_INVALID && !ack.generation);
    root_hash(&selected, after);
    CHECK(!memcmp(before, after, sizeof before));
    int64_t handles[] = { parent, space };
    CHECK(cell_commit(handles, 2, 0) > 0);
    snapshot(space, &committed);
    struct kvt disk;
    kvt_attach(&disk, &committed);
    check_row(&disk, 7, 1);
    check_row(&disk, 8, 0);
    CHECK(cell_kv_close(&committed) == 0);
    w = send_while_busy(8);
    CHECK(kvt_abort(&selected, w) == 0);
    check_ack(8, 1);
    dirty_quota();
    CHECK(cell_kv_close(&child) == 0 && cell_space_close(parent) == 0);
    CHECK(cell_cap_drop(sender) == 0 && cell_cap_drop(memory) == 0);
    SAY("kvrowner: refused publication preserved the prior root; retry committed\n");
}

/* Read exactly n stream bytes. A peer message may split or join frames. */
static void read_peer(int64_t peer, void* dst, uint32_t n) {
    static uint8_t  bytes[SYS_MSG_MAX];
    static uint32_t pos, end;
    uint8_t*        out = dst;
    while (n) {
        if (pos == end) {
            const struct sys_event* e = cell_event_wait();
            if (e->kind == SYS_EVENT_MESSAGE) {
                CHECK((int64_t)e->endpoint == peer && e->size > 0);
                pos = 0;
                end = e->size;
                memcpy(bytes, e->payload, end);
            }
            cell_event_done();
            continue;
        }
        uint32_t take = n < end - pos ? n : end - pos;
        memcpy(out, bytes + pos, take);
        out += take;
        pos += take;
        n -= take;
    }
}

/* The single-row fixture's frames fit one message. Each session reads a
 * committed snapshot. A collected leaf goes through the bound live owner. */
static void session(int64_t peer, int pulling, uint64_t mine, uint64_t theirs) {
    static struct kvts_pull  pull;
    static struct kvts_serve serve;
    static struct kv         db;
    struct kvt               tree;
    snapshot(child.host, &db);
    kvt_attach(&tree, &db);
    if (pulling)
        CHECK(kvts_pull_begin_collect(&pull, &tree, 0, kvt_now_ms(cell_time()), mine) == 0);
    else
        CHECK(kvts_serve_begin(&serve, &tree, 0) == 0);
    uint8_t frame[SYS_MSG_MAX];
    for (;;) {
        uint32_t n = pulling ? kvts_pull_out(&pull, frame, sizeof frame)
                             : kvts_serve_out(&serve, frame, sizeof frame);
        if (n)
            CHECK(cell_msg_send(peer, frame, n, NULL, 0, 0) == 0);
        int64_t status = pulling ? kvts_pull_status(&pull) : kvts_serve_status(&serve);
        if (status == KVTS_DONE)
            break;
        if (status == KVTS_LEAF) {
            send_leaf(pull.leaf.key, pull.leaf.key_len, pull.leaf.entry, pull.leaf.entry_len);
            check_ack(theirs, 0);
            CHECK(kvts_pull_resume(&pull) == 0);
            continue;
        }
        CHECK(status == KVTS_WORKING);
        read_peer(peer, &n, sizeof n);
        CHECK(n >= KVTS_HEADER && n <= sizeof frame);
        memcpy(frame, &n, sizeof n);
        read_peer(peer, frame + sizeof n, n - sizeof n);
        CHECK((pulling ? kvts_pull_in(&pull, frame, n) : kvts_serve_in(&serve, frame, n)) == 0);
    }
    if (pulling)
        CHECK(kvts_pull_finish(&pull) == 1);
    else
        CHECK(kvts_serve_end(&serve) == 0);
    CHECK(cell_kv_close(&db) == 0);
}

static void linked(int64_t peer, uint64_t mine) {
    uint64_t theirs;
    write_row(&selected, mine);
    CHECK(cell_commit(&child.host, 1, 0) > 0);
    CHECK(cell_msg_send(peer, &mine, sizeof mine, NULL, 0, 0) == 0);
    read_peer(peer, &theirs, sizeof theirs);
    CHECK(mine != theirs);
    session(peer, mine < theirs, mine, theirs);
    session(peer, mine > theirs, mine, theirs);
    check_row(&selected, mine, 1);
    check_row(&selected, theirs, 1);
    uint8_t root[SHA256_SIZE], other[SHA256_SIZE];
    root_hash(&selected, root);
    CHECK(cell_msg_send(peer, root, sizeof root, NULL, 0, 0) == 0);
    read_peer(peer, other, sizeof other);
    CHECK(memcmp(root, other, sizeof root) == 0);
    SAY("kvrowner: selected roots match after a pull and a serve\n");
}

void cell_main(const struct sys_boot_info* boot) {
    uint8_t  hash_key[SHA256_SIZE], before[SHA256_SIZE], after[SHA256_SIZE];
    uint64_t replica;
    if (boot->sync) {
        CHECK(cell_kv_open(cell_store_handle(), &child) == SYS_E_BUSY);
        CHECK(cell_sync_close() == SYS_E_BUSY && cell_kv_close(cell_store()) == SYS_E_BUSY);
        CHECK(cell_sync_endpoint() == (int64_t)boot->sync);
        SAY("kvrowner: boot binding retained until exit\n");
        return;
    }
    if (!boot->boot_cap)
        lazy_default();
    cell_store_tree_key(hash_key, &replica);
    kvt_attach(&original, cell_store());
    CHECK(kvt_init(&original, 0, hash_key, replica, KVT_BRANCH_FACTOR) == 0);
    write_row(&original, 0);
    int64_t generation = cell_commit(&original.s->host, 1, 0);
    CHECK(generation > 0);
    write_row(&original, 1); /* live default edit, deliberately unpublished */
    root_hash(&original, before);
    uint64_t mine = bind_child();
    if (boot->boot_cap)
        linked((int64_t)boot->boot_cap, mine);
    else
        retry_and_rebind();
    CHECK(cell_kv_close(&child) == 0 && cell_sync_endpoint() == 0);
    CHECK(cell_cap_drop(sender) == 0 && cell_cap_drop(memory) == 0);
    if (!boot->boot_cap) {
        refused_publication();
        int64_t peer = cell_sync_bind(cell_store());
        CHECK(peer > 0 && cell_kv_close(cell_store()) == SYS_E_BUSY);
        CHECK(cell_sync_close() == 0 && cell_cap_drop(peer) == 0);
        check_row(&original, 0, 1);
    }
    root_hash(&original, after);
    CHECK(memcmp(before, after, sizeof before) == 0);
    CHECK(snapshot(original.s->host, &committed) == (uint64_t)generation);
    struct kvt disk;
    kvt_attach(&disk, &committed);
    check_row(&disk, 0, 1);
    check_row(&disk, 1, 0);
    CHECK(cell_kv_close(&committed) == 0);
    SAY("kvrowner: default root unchanged, local edit still unpublished\n");
}
