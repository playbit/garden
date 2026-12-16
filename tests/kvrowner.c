/* Alone, exercise snapshot attenuation and the selected owner's APPLY binding.
 * Beside sys.replicator, act as its local store owner and a fixture AP peer.
 * See docs/kvr.md, "One selected replica". */
#include "cell/cell.h"
#include "cell/kvr.h"
#include "tests/store_pressure.h"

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

static void bind_child(int fixture_owner) {
    uint64_t id[2], replica;
    uint8_t  hash_key[SHA256_SIZE];
    int64_t  space = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    CHECK(space > 0 && cell_kv_open(space, &child) == 0);
    cell_space_tree_key(logical_id, hash_key, &replica);
    kvt_attach(&selected, &child);
    do {
        CHECK(!hcall(SYS_OP_RANDOM, (uintptr_t)&replica, sizeof replica, 0, 0, 0, 0));
    } while (!replica);
    CHECK(kvt_init(&selected, 0, hash_key, replica, KVT_BRANCH_FACTOR) == 0);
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
    if (fixture_owner)
        connect_child();
    else {
        sender = cell_sync_bind(&child);
        CHECK(sender > 0);
    }
    alias = cell_space_open(cell_store_handle(), id);
    CHECK(alias > 0 && cell_kv_open(alias, &committed) == SYS_E_BUSY);
    CHECK(cell_space_close(alias) == 0);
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
    cell_msg_recv(sender, 1);
    CHECK(cell_msg_send(sender, &apply, sizeof apply, NULL, 0, 0) == 0);
}

/* Read the committed Space independently of the live KV and the ACK. */
static uint64_t snapshot(int64_t space, struct kv* db) {
    struct sys_space_info info;
    int64_t               ro = cell_cap_clone(space, SYS_RIGHT_SNAPSHOT);
    CHECK(ro > 0 && cell_kv_open_snapshot(ro, db, &info) == 0);
    return info.generation;
}

/* Exercise both sides of the transfer, including a child opened through
 * each snapshot handle. The live writer stays open throughout both maps. */
static void snapshot_grants(void) {
    const uint32_t snap = SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE;
    uint64_t       sub_id[2];
    int64_t        sub = cell_space_create(child.host, 1, SYS_SPACE_PRIVATE, sub_id);
    CHECK(sub > 0 && cell_commit(&sub, 1, 0) > 0);
    int64_t rx;
    int64_t tx = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &rx);
    int64_t ro = cell_cap_clone(child.host, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    CHECK(tx > 0 && ro > 0 && cell_cap_clone(ro, snap | SYS_RIGHT_TRANSFER) == SYS_E_RIGHTS);
    int64_t grant = cell_cap_clone(ro, snap);
    CHECK(grant > 0 && cell_cap_drop(grant) == 0 && cell_cap_drop(ro) == 0);
    ro = cell_cap_clone(child.host, SYS_RIGHT_READ);
    CHECK(ro > 0 && cell_cap_clone(ro, SYS_RIGHT_SNAPSHOT) == SYS_E_RIGHTS);
    CHECK(cell_cap_drop(ro) == 0);
    CHECK(cell_cap_clone(child.host, snap | SYS_RIGHT_READ) == SYS_E_RIGHTS);
    CHECK(cell_cap_clone(child.host, snap | SYS_RIGHT_WRITE) == SYS_E_RIGHTS);
    grant = cell_cap_clone(child.host, snap | SYS_RIGHT_TRANSFER);
    CHECK(grant > 0);
    struct sys_attachment a = { (uint64_t)grant, SYS_RIGHT_READ, SYS_CAP_MOVE };
    CHECK(cell_msg_send_attached(tx, NULL, 0, &a, 1, 0) == SYS_E_RIGHTS);
    a.rights = snap;
    cell_msg_recv(rx, 1);
    CHECK(cell_msg_send_attached(tx, NULL, 0, &a, 1, 0) == 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE) {
            CHECK(e->endpoint == (uint64_t)rx && e->ncaps == 1);
            grant = (int64_t)e->caps[0];
            cell_event_done();
            break;
        }
        cell_event_done();
    }
    uint8_t before[32], after[32];
    root_hash(&selected, before);
    int64_t  w = kvt_begin_write(&selected, 0, kvt_now_ms(cell_time()));
    uint64_t marker = 99;
    CHECK(w == KV_WRITER && !kvt_put(&selected, w, (uint8_t*)&marker, 8, (uint8_t*)&marker, 8));
    int64_t handles[] = { cell_cap_clone(grant, snap), cell_cap_clone(grant, snap) };
    for (uint32_t i = 0; i < 2; i++) {
        int64_t h = handles[i];
        CHECK(h > 0 && cell_cap_clone(h, SYS_RIGHT_READ) == SYS_E_RIGHTS);
        CHECK(cell_cap_clone(h, SYS_RIGHT_WRITE) == SYS_E_RIGHTS);
        CHECK(cell_cap_clone(h, snap | SYS_RIGHT_TRANSFER) == SYS_E_RIGHTS);
        CHECK(cell_msg_send(tx, NULL, 0, &h, 1, 0) == SYS_E_RIGHTS);
        int64_t descendant = cell_space_open(h, sub_id);
        CHECK(descendant > 0 && cell_cap_clone(descendant, SYS_RIGHT_READ) == SYS_E_RIGHTS);
        CHECK(cell_space_grow(descendant, 1) == SYS_E_RIGHTS);
        uint64_t va = cell_space_reserve(descendant, 1);
        CHECK(va && cell_space_map_at(descendant, 0, 1, va, NULL) == SYS_E_RIGHTS);
        CHECK(!cell_space_snapshot_at(descendant, 0, 1, va, NULL) && !cell_space_close(descendant));
        va = cell_space_reserve(h, 1);
        CHECK(va && cell_space_map_at(h, 0, 1, va, NULL) == SYS_E_RIGHTS);
        CHECK(!cell_space_snapshot_at(h, 0, 1, va, NULL));
        uint32_t flags;
        CHECK(!kv_root_hash((uint8_t*)va, 0, &flags, after) && !memcmp(before, after, 32));
    }
    CHECK(!kvt_abort(&selected, w));
    snapshot(grant, &committed);
    struct kvt t;
    kvt_attach(&t, &committed);
    root_hash(&t, after);
    CHECK(!memcmp(before, after, 32));
    check_row(&t, marker, 0);
    CHECK(!cell_kv_close(&committed));
    CHECK(!cell_space_close(handles[0]) && !cell_space_close(handles[1]));
    CHECK(!cell_cap_drop(grant) && !cell_space_close(sub));
    CHECK(!cell_cap_drop(tx) && !cell_cap_drop(rx));
    SAY("kvrowner: watch and session saw only the previous commit across an aborted edit\n");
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
    bind_child(1);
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
    bind_child(1); /* Close with HELLO delivered but still unread. */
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

/* A sibling holds checked reservations. With room the APPLY proceeds.
 * On a small disk, the owner must preserve the old root and allow retry. */
static void storage_pressure(void) {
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
    uint32_t admitted;
    int64_t  pressure = store_pressure(320, &admitted);
    CHECK(cell_record_retry(0) == 1);
    if (admitted < 320) {
        struct sync_message ack = receive_ack(1);
        CHECK(ack.applied == SYS_E_FULL && !ack.generation && !child.writer.open);
        check_row(&selected, 9, 0);
        CHECK(cell_space_close(pressure) == 0);
        w = send_while_busy(9);
        CHECK(kvt_abort(&selected, w) == 0);
        check_ack(9, 1);
        SAY("kvrowner: disk refusal preserved the root, retry committed\n");
    } else {
        check_ack(9, 1);
        CHECK(cell_space_close(pressure) == 0);
        SAY("kvrowner: committed beside 320 prepared blocks\n");
    }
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
    storage_pressure();
    CHECK(cell_kv_close(&child) == 0 && cell_space_close(parent) == 0);
    CHECK(cell_cap_drop(sender) == 0 && cell_cap_drop(memory) == 0);
    SAY("kvrowner: refused publication preserved the prior root; retry committed\n");
}

/* A fixture AP and KVTS peer on the other end of the production KVR cell.
 * Inspect every outgoing OPEN and CHANGED, including those between turns. */
static int64_t         control, data;
static uint8_t         wire[KVTS_FRAME_MAX];
static const uint64_t  account_a = UINT64_C(0x0102030405060708);
static const uint64_t  account_b = UINT64_C(0x0102030505060708);
static const uint64_t* expected_id = logical_id;
static struct kv       remote_db, sentinel_db;
static struct kvt      remote_tree, sentinel_tree;
static uint64_t        sentinel_id[2];
static int             hints;
static uint8_t         last_hint[32];

static void send_data(const void* bytes, uint32_t n) {
    if (n <= SYS_MSG_MAX) {
        CHECK(cell_msg_send(data, bytes, n, NULL, 0, 0) >= 0);
        return;
    }
    int64_t  mem = cell_mem_create((n + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1));
    uint8_t* dst = cell_mem_map(mem, NULL);
    CHECK(dst != NULL);
    memcpy(dst, bytes, n);
    struct sys_attachment a = { (uint64_t)mem, SYS_RIGHT_READ, SYS_CAP_MOVE };
    CHECK(cell_msg_send_attached(data, &n, sizeof n, &a, 1, 0) >= 0);
}

static void control_frame(uint16_t type, const void* payload, uint32_t bytes) {
    uint8_t  frame[64] = { 0 };
    uint32_t n = bytes + 8;
    CHECK(n <= sizeof frame);
    memcpy(frame, &n, 4);
    memcpy(frame + 4, &type, 2);
    memcpy(frame + 8, payload, bytes);
    send_data(frame, n);
}

/* A selected owner can refuse an actual APPLY without a logical quota
 * change. Keep the pair and tree unchanged until AP's delayed local echo. */
static int     storage_retry_requested;
static int64_t refusal = SYS_E_FULL;
static int64_t refuse_import(
    struct kvt*             t,
    int64_t                 w,
    const uint8_t*          key,
    uint32_t                len,
    const struct kvt_entry* old,
    const struct kvt_entry* next) {
    (void)t;
    (void)w;
    (void)key;
    (void)len;
    (void)old;
    (void)next;
    return refusal;
}

static uint32_t receive_message(void) {
    cell_msg_recv(data, 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        CHECK(e->kind != SYS_EVENT_CLOSED || (int64_t)e->endpoint != data);
        if (e->kind != SYS_EVENT_MESSAGE || (int64_t)e->endpoint == cell_sync_endpoint()) {
            cell_event_done();
            continue;
        }
        CHECK((int64_t)e->endpoint == data);
        uint32_t n = e->size;
        if (n == 1 && !e->ncaps && e->payload[0] == KVR_STORAGE_RETRY) {
            CHECK(!storage_retry_requested);
            cell_msg_recv(data, 1);
            storage_retry_requested = 1;
            cell_event_done();
            continue;
        }
        if (e->ncaps) {
            CHECK(e->ncaps == 1 && n == 4);
            memcpy(&n, e->payload, 4);
            struct sys_mem_info info;
            const uint8_t*      p = cell_mem_map((int64_t)e->caps[0], &info);
            CHECK(
                p && info.rights == SYS_RIGHT_READ && n > SYS_MSG_MAX && n <= sizeof wire
                && n <= info.size);
            memcpy(wire, p, n);
            CHECK(!cell_cap_drop((int64_t)e->caps[0]));
        } else {
            memcpy(wire, e->payload, n);
        }
        cell_event_done();
        uint32_t size;
        memcpy(&size, wire, 4);
        CHECK(n >= 8 && n == size);
        if (wire[4] == 101 || wire[4] == 105)
            CHECK(n >= 24 && !memcmp(wire + 8, expected_id, 16));
        return n;
    }
}

static uint32_t receive_frame(void) {
    for (;;) {
        uint32_t n = receive_message();
        if (wire[4] != 105)
            return n;
        CHECK(n == 56);
        memcpy(last_hint, wire + 24, sizeof last_hint);
        hints++;
    }
}

static void expect_frame(uint16_t type, uint32_t size) {
    CHECK(receive_frame() == size && wire[4] == type && !wire[5]);
}

/* Serialize at the AP fixture offsets independently of KVR's C struct. */
static void pair(uint64_t generation, uint64_t account_generation) {
    int64_t  end;
    uint32_t both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    data = cell_channel_create(SYS_CHANNEL_DEPTH, both, both | SYS_RIGHT_TRANSFER, &end);
    CHECK(data > 0);
    uint8_t m[56] = { KVR_PAIR };
    memcpy(m + 8, &generation, 8);
    memcpy(m + 16, &account_generation, 8);
    for (uint8_t i = 0; i < 32; i++)
        m[24 + i] = i;
    struct sys_attachment a = { (uint64_t)end, both, SYS_CAP_MOVE };
    CHECK(cell_msg_send_attached(control, m, sizeof m, &a, 1, 0) >= 0);
}

static void peer_hello(uint8_t claimed_peer) {
    uint8_t hello[18];
    for (uint8_t i = 0; i < 16; i++)
        hello[i] = i + 16;
    hello[17] = 0;
    hello[0] = claimed_peer;
    hello[16] = 2;
    control_frame(100, hello, sizeof hello);
}

static void end_pair(uint64_t generation) {
    struct kvr_control m = { KVR_END, 0, generation };
    CHECK(cell_msg_send(control, &m, sizeof m, NULL, 0, 0) >= 0);
}

static void hello_open(void) {
    expect_frame(100, 26);
    for (uint8_t i = 0; i < 16; i++)
        CHECK(wire[8 + i] == i);
    CHECK(wire[24] == 2 && !wire[25]);
    expect_frame(101, 24);
}

static void fixture_tree(
    struct kv* db, struct kvt* tree, uint64_t id[2], const uint64_t logical[2]) {
    int64_t h = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    CHECK(h > 0 && !cell_kv_open(h, db));
    uint64_t replica;
    uint8_t  key[32];
    cell_space_tree_key(logical, key, &replica);
    kvt_attach(tree, db);
    CHECK(!kvt_init(tree, 0, key, id[0], KVT_BRANCH_FACTOR));
}

/* End with the KVR batch outstanding while this owner still holds its writer. */
static void remote_serves(void) {
    static struct kvts_serve server;
    CHECK(!kvts_serve_begin(&server, &remote_tree, 0));
    control_frame(102, NULL, 0);
    while (kvts_serve_status(&server) == KVTS_WORKING) {
        uint32_t n = receive_frame();
        CHECK(!kvts_serve_in(&server, wire, n));
        while ((n = kvts_serve_out(&server, wire, sizeof wire)))
            send_data(wire, n);
    }
    CHECK(!kvts_serve_end(&server));
}

static void remote_pulls(void) {
    static struct kvts_pull puller;
    control_frame(101, logical_id, 16);
    expect_frame(102, 8);
    CHECK(!kvts_pull_begin(&puller, &remote_tree, 0, kvt_now_ms(cell_time()), 1));
    for (;;) {
        uint32_t n;
        while ((n = kvts_pull_out(&puller, wire, sizeof wire)))
            send_data(wire, n);
        if (kvts_pull_status(&puller) != KVTS_WORKING)
            break;
        n = receive_frame();
        CHECK(!kvts_pull_in(&puller, wire, n));
    }
    CHECK(kvts_pull_finish(&puller) == 1);
    CHECK(cell_commit(&remote_db.host, 1, SYS_COMMIT_SYNC) > 0);
}

static void select_child(
    int64_t selection, uint64_t generation, int64_t space, const uint64_t id[2]) {
    int64_t               grant = cell_cap_clone(space, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DELEGATE);
    struct sys_attachment caps[] = {
        { (uint64_t)grant, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE, SYS_CAP_MOVE },
        { (uint64_t)sender, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_CAP_MOVE }
    };
    struct kvr_select select = { .header = { KVR_SELECT, 0, generation } };
    memcpy(select.id, id, 16);
    expected_id = id;
    CHECK(grant > 0 && cell_msg_send_attached(selection, &select, sizeof select, caps, 2, 0) >= 0);
}

static void wait_closed(int64_t endpoint) {
    cell_msg_recv(endpoint, 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        int closed = e->kind == SYS_EVENT_CLOSED && (int64_t)e->endpoint == endpoint;
        /* An APPLY notice can accompany the ACK that retires the pair. */
        CHECK(e->kind != SYS_EVENT_MESSAGE || (int64_t)e->endpoint == cell_sync_endpoint());
        cell_event_done();
        if (closed)
            break;
    }
    CHECK(!cell_cap_drop(endpoint));
}

/* Hold the answer to OPEN and stop taking messages as AP can while it
 * awaits a relay receipt. The first hint proves KVR saw a revision. */
static void stalled_ap(struct kvt* tree) {
    CHECK(!hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, data, 0, 0, 0, 0, 0));
    write_row(tree, 100);
    CHECK(cell_commit(&tree->s->host, 1, SYS_COMMIT_SYNC) > 0);
    CHECK(receive_message() == 56 && wire[4] == 105);
    for (unsigned i = 0; i < 4 * SYS_CHANNEL_DEPTH; i++) {
        write_row(tree, 101 + i);
        CHECK(cell_commit(&tree->s->host, 1, SYS_COMMIT_SYNC) > 0);
    }
    uint8_t root[32];
    root_hash(tree, root);
    int before = hints;
    control_frame(103, NULL, 0);
    expect_frame(104, 8);
    CHECK(hints == before);
    control_frame(104, NULL, 0);
    expect_frame(104, 8);
    CHECK(hints == before + 1 && !memcmp(last_hint, root, 32));
    control_frame(104, NULL, 0);
    SAY("kvrowner: stalled AP got the latest committed root on the same Pair\n");
}

/* B's admission arrives while A is selected. Closing A's owner must
 * preserve the waiting B endpoint. A delayed admission for A after the
 * switch has a fresh pair generation and must still close without HELLO. */
static void replace_account(int64_t selection) {
    static struct kv      replacement;
    struct kvt            tree;
    uint64_t              space_id[2];
    static const uint64_t new_id[2] = { 3, 4 };
    fixture_tree(&replacement, &tree, space_id, new_id);
    write_row(&tree, 91);
    CHECK(cell_commit(&replacement.host, 1, 0) > 0);

    int64_t old = data;
    pair(12, account_b);
    peer_hello(16);
    wait_closed(old); /* KVR installed 12 while A still owns the selection. */
    old = data;
    pair(13, account_b);
    peer_hello(16);
    wait_closed(old); /* 12 retired without sending a single frame. */

    CHECK(!cell_sync_close());
    sender = cell_sync_bind(&replacement);
    CHECK(sender > 0);
    select_child(selection, account_b, replacement.host, new_id);
    hello_open(); /* 13 names B's logical store in its first OPEN. */

    int64_t current = data;
    pair(14, account_a);
    wait_closed(data);
    data = current;
    stalled_ap(&tree);
    end_pair(13);
    wait_closed(data);
    CHECK(!cell_kv_close(&replacement));
    SAY("kvrowner: matching account generation required before HELLO across owner replacement\n");
}

static void paired(int64_t bootstrap) {
    uint64_t remote_id[2];
    fixture_tree(&remote_db, &remote_tree, remote_id, logical_id);
    fixture_tree(&sentinel_db, &sentinel_tree, sentinel_id, logical_id);
    write_row(&sentinel_tree, 77);
    CHECK(cell_commit(&sentinel_db.host, 1, 0) > 0);
    /* This leaf exercises the one-Memory frame in both directions. */
    uint64_t large_key = 88;
    int64_t  w = kvt_begin_write(&remote_tree, 0, kvt_now_ms(cell_time()));
    CHECK(
        w == KV_WRITER && !kvt_put(&remote_tree, w, (uint8_t*)&large_key, 8, large, sizeof large));
    CHECK(kvt_commit(&remote_tree, w) > 0 && cell_commit(&remote_db.host, 1, 0) > 0);
    write_row(&selected, 42);
    CHECK(cell_commit(&child.host, 1, 0) > 0);

    int64_t  ends[2];
    uint32_t recv = SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER;
    int64_t  selection = cell_channel_create(1, SYS_RIGHT_SEND, recv, &ends[0]);
    control = cell_channel_create(1, SYS_RIGHT_SEND, recv, &ends[1]);
    struct sys_attachment ports[] = {
        { (uint64_t)ends[0], SYS_RIGHT_RECV, SYS_CAP_MOVE },
        { (uint64_t)ends[1], SYS_RIGHT_RECV, SYS_CAP_MOVE }
    };
    CHECK(selection > 0 && control > 0);
    CHECK(cell_msg_send_attached(bootstrap, NULL, 0, ports, 2, 0) >= 0);
    pair(5, account_a);
    peer_hello(17); /* no selection yet, and HELLO contradicts the admitted peer */
    wait_closed(data);
    pair(6, account_a - 1);
    peer_hello(16);
    select_child(selection, account_a, child.host, logical_id);
    wait_closed(data); /* Select overtook the pending Pair. */
    pair(7, account_a);
    peer_hello(16);
    hello_open();
    int64_t busy = kvt_begin_write(&selected, 0, kvt_now_ms(cell_time()));
    CHECK(busy == KV_WRITER);
    remote_serves();
    /* BYE precedes the final APPLY. Wait until that actual message is in
     * the owner CQ, leaving its ACK pending through End and the new OPEN. */
    for (;;) {
        const struct sys_event* e = cell_event_peek(0);
        if (!e) {
            cell_wait();
            continue;
        }
        if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == cell_sync_endpoint()
            && e->size == sizeof(struct sync_message)
            && ((const struct sync_message*)e->payload)->kind == SYNC_APPLY)
            break;
        CHECK(e->kind != SYS_EVENT_MESSAGE);
        cell_event_done();
    }
    end_pair(7);
    CHECK(!cell_cap_drop(data));
    pair(8, account_a);
    peer_hello(16);
    hello_open();
    end_pair(7); /* a stale End cannot retire the replacement */
    CHECK(!kvt_abort(&selected, busy));
    remote_serves();
    expect_frame(104, 8);
    write_row(&sentinel_tree, 78);
    CHECK(cell_commit(&sentinel_db.host, 1, 0) > 0);
    uint8_t sentinel_root[32], root[32], other[32];
    root_hash(&sentinel_tree, sentinel_root);
    uint8_t hint[48];
    memcpy(hint, sentinel_id, 16);
    memcpy(hint + 16, sentinel_root, 32);
    control_frame(105, hint, sizeof hint);
    control_frame(101, sentinel_id, 16);
    expect_frame(103, 8);
    /* A requester unable to open its own snapshot declines HAVE. Its
     * later pull must still reach this server on the same endpoint. */
    control_frame(101, logical_id, 16);
    expect_frame(102, 8);
    const uint8_t snapshot_refusal[2] = { 0, 0 };
    control_frame(KVTS_ERROR, snapshot_refusal, sizeof snapshot_refusal);
    remote_pulls();
    control_frame(104, NULL, 0);
    /* Wait for a protocol barrier before withdrawing the selection. */
    CHECK(hints > 0);
    expect_frame(104, 8);
    control_frame(104, NULL, 0);
    /* A later edit at the peer must restart the idle Pair. */
    write_row(&remote_tree, 89);
    CHECK(cell_commit(&remote_db.host, 1, 0) > 0);
    memcpy(hint, logical_id, 16);
    root_hash(&remote_tree, hint + 16);
    cell_sync_set_admit(refuse_import);
    control_frame(105, hint, sizeof hint);
    expect_frame(101, 24);
    remote_serves();
    expect_frame(104, 8);
    CHECK(storage_retry_requested);
    check_row(&selected, 89, 0);
    control_frame(104, NULL, 0);
    /* An intervening OPEN gets NONE while the peer cannot open a snapshot.
     * The timer must clear that result. If a timed OPEN also gets NONE,
     * the serving peer announces relief by repeating its unchanged root. */
    control_frame(105, hint, sizeof hint);
    expect_frame(101, 24);
    control_frame(103, NULL, 0);
    expect_frame(104, 8);
    control_frame(104, NULL, 0);
    storage_retry_requested = 0;
    uint8_t retry = KVR_STORAGE_RETRY;
    int     before_retry = hints;
    root_hash(&selected, root);
    send_data(&retry, sizeof retry);
    expect_frame(101, 24);
    CHECK(hints > before_retry && !memcmp(last_hint, root, 32));
    control_frame(103, NULL, 0);
    expect_frame(104, 8);
    CHECK(!storage_retry_requested); /* A permanent NONE must be allowed to stay idle. */
    control_frame(104, NULL, 0);
    cell_sync_set_admit(NULL);
    control_frame(105, hint, sizeof hint); /* Peer recovered, same root and endpoint. */
    expect_frame(101, 24);
    remote_serves();
    expect_frame(104, 8);
    control_frame(104, NULL, 0);
    expect_frame(104, 8);
    control_frame(104, NULL, 0);
    check_row(&selected, 89, 1);
    check_row(&selected, 77, 0);
    root_hash(&selected, root);
    root_hash(&remote_tree, other);
    CHECK(!memcmp(root, other, 32));
    snapshot(child.host, &committed);
    struct kvt disk;
    kvt_attach(&disk, &committed);
    root_hash(&disk, other);
    CHECK(!memcmp(root, other, 32) && !cell_kv_close(&committed));
    snapshot(sentinel_db.host, &committed);
    kvt_attach(&disk, &committed);
    root_hash(&disk, other);
    CHECK(!memcmp(other, sentinel_root, 32));
    check_row(&disk, 77, 1);
    check_row(&disk, large_key, 0);
    CHECK(!cell_kv_close(&committed));
    /* With a new owner binding, a fresh Pair works at this same account
     * generation. Last round's endpoints and selection cannot advance it. */
    CHECK(!cell_sync_close());
    wait_closed(data);
    sender = cell_sync_bind(&child);
    CHECK(sender > 0);
    select_child(selection, account_a, child.host, logical_id);
    pair(9, account_a);
    peer_hello(16);
    hello_open();
    remote_serves();
    expect_frame(104, 8);
    control_frame(104, NULL, 0);
    /* Replace Pair 9 with its reader parked. A late close of 9 must
     * not end 10. A refused APPLY is an ACK, so 11 can use the batch
     * again without waiting for another reply from the same binding. */
    int64_t old = data;
    pair(10, account_a);
    peer_hello(16);
    hello_open();
    CHECK(!cell_cap_drop(old));
    write_row(&remote_tree, 90);
    CHECK(cell_commit(&remote_db.host, 1, 0) > 0);
    refusal = KV_E_FORMAT;
    cell_sync_set_admit(refuse_import);
    remote_serves();
    wait_closed(data);
    check_row(&selected, 90, 0);
    cell_sync_set_admit(NULL);
    pair(11, account_a);
    peer_hello(16);
    hello_open();
    remote_serves();
    expect_frame(104, 8);
    control_frame(104, NULL, 0);
    /* Drain the round triggered by the successful owner commit. */
    expect_frame(104, 8);
    control_frame(104, NULL, 0);
    check_row(&selected, 90, 1);
    SAY("kvrowner: live Pair replaced and refused batch recovered on the same binding\n");
    replace_account(selection);
    CHECK(!cell_cap_drop(selection) && !cell_cap_drop(control));
    CHECK(!cell_kv_close(&remote_db) && !cell_kv_close(&sentinel_db));
    SAY("kvrowner: both selected pulls, pending ACK across Pair, equal committed roots and "
        "isolated sentinel\n");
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
    bind_child(!boot->boot_cap);
    if (boot->boot_cap) {
        paired((int64_t)boot->boot_cap);
    } else {
        snapshot_grants();
        retry_and_rebind();
    }
    CHECK(cell_kv_close(&child) == 0 && cell_sync_endpoint() == 0);
    if (!boot->boot_cap) {
        CHECK(cell_cap_drop(sender) == 0 && cell_cap_drop(memory) == 0);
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
