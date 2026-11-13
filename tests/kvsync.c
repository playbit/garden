/* tests/kvsync: two trees synced over a Channel (docs/kvts.md 5,
 * acceptance 2 and 3). Beside a second tests/kvsync in one Garden, with
 * fork=1 so that the second runs on forks of the heap and the store, the
 * two cells share the boot Channel; with peer= the cell holds the peer
 * Channel to another Garden. Each side says HELLO with its replica id;
 * the lower id makes its root a tree when it is none, writes a few
 * entries and serves the higher's pull, which adopts the tree, writes its
 * own entries and serves the lower's pull back; then both exchange their
 * root hashes, which must be one, and commit. The next boot does it
 * again on top. */
#include "cell/cell.h"

#define ENTRIES 3 /* a boot's own, per side */
#define SAY(s)  cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

struct record {
    uint64_t boots;
};

static struct kvt        tree;
static struct kvts_pull  pull;
static struct kvts_serve serve;
static int64_t           peer; /* the Channel to the other side */
static uint8_t           piece[SYS_MSG_MAX];
static uint64_t          replica;
static uint64_t          peer_replica;

static void fail(const char* what) {
    SAY("kvsync: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    if (tree.reason != NULL) {
        SAY("kvsync: kvt_verify: ");
        n = 0;
        while (tree.reason[n] != 0) {
            n++;
        }
        cell_write(tree.reason, n);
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

static void put_hex(const uint8_t* b, uint32_t n) {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < n; i++) {
        char two[2] = { digits[b[i] >> 4], digits[b[i] & 15] };
        cell_write(two, 2);
    }
}

static void put_hex64(uint64_t v) {
    uint8_t b[8];
    for (uint32_t i = 0; i < 8; i++) {
        b[i] = (uint8_t)(v >> (56 - 8 * i));
    }
    put_hex(b, 8);
}

/* The next message on the Channel, other events passed over. */
static const struct sys_event* next_message(void) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == peer) {
            return e;
        }
        cell_event_done();
    }
}

static void send_bytes(const void* p, uint32_t n) {
    EXPECT(cell_msg_send(peer, p, n, NULL, 0, 0) == 0, "a message to the peer");
}

/* HELLO: 8 bytes of magic and the replica id. HASH: 8 of magic and 32 of hash. */
static void hello(void) {
    uint8_t msg[16];
    memcpy(msg, "kvsyncHI", 8);
    for (uint32_t i = 0; i < 8; i++) {
        msg[8 + i] = (uint8_t)(replica >> (56 - 8 * i));
    }
    send_bytes(msg, sizeof msg);
    const struct sys_event* e = next_message();
    EXPECT(e->size == 16 && memcmp(e->payload, "kvsyncHI", 8) == 0, "the peer's HELLO");
    peer_replica = 0;
    for (uint32_t i = 0; i < 8; i++) {
        peer_replica = (peer_replica << 8) | e->payload[8 + i];
    }
    cell_event_done();
    EXPECT(peer_replica != replica, "two replicas, two ids");
}

static void exchange_hash(const uint8_t mine[32]) {
    uint8_t msg[40];
    memcpy(msg, "kvsyncHS", 8);
    memcpy(msg + 8, mine, 32);
    send_bytes(msg, sizeof msg);
    const struct sys_event* e = next_message();
    EXPECT(e->size == 40 && memcmp(e->payload, "kvsyncHS", 8) == 0, "the peer's HASH");
    EXPECT(memcmp(e->payload + 8, mine, 32) == 0, "one root hash on both sides");
    cell_event_done();
}

/* A session as the puller: the frames out in pieces, the peer's in. */
static void pull_session(void) {
    uint64_t now = kvt_now_ms(cell_time());
    EXPECT(kvts_pull_begin(&pull, &tree, 0, now, replica) == 0, "the pull begins");
    for (;;) {
        uint32_t n;
        while ((n = kvts_pull_out(&pull, piece, sizeof piece)) != 0) {
            send_bytes(piece, n);
        }
        if (kvts_pull_status(&pull) != KVTS_WORKING) {
            break;
        }
        const struct sys_event* e = next_message();
        kvts_pull_in(&pull, e->payload, e->size);
        cell_event_done();
    }
    uint64_t frames = pull.io.frames_in;
    uint64_t bytes = pull.io.bytes_in;
    int64_t  applied = kvts_pull_finish(&pull);
    EXPECT(applied >= 0, "the pull ends well");
    SAY("kvsync: pulled ");
    put_u64((uint64_t)applied);
    SAY(" entries in ");
    put_u64(frames);
    SAY(" frames, ");
    put_u64(bytes);
    SAY(" bytes\n");
}

/* A session as the server. */
static void serve_session(void) {
    EXPECT(kvts_serve_begin(&serve, &tree, 0) == 0, "the server begins");
    for (;;) {
        uint32_t n;
        while ((n = kvts_serve_out(&serve, piece, sizeof piece)) != 0) {
            send_bytes(piece, n);
        }
        if (kvts_serve_status(&serve) != KVTS_WORKING) {
            break;
        }
        const struct sys_event* e = next_message();
        kvts_serve_in(&serve, e->payload, e->size);
        cell_event_done();
    }
    uint64_t frames = serve.io.frames_out;
    uint64_t bytes = serve.io.bytes_out;
    EXPECT(kvts_serve_end(&serve) == 0, "the server ends well");
    SAY("kvsync: served ");
    put_u64(frames);
    SAY(" frames, ");
    put_u64(bytes);
    SAY(" bytes\n");
}

/* This boot's entries: "<replica>-<boot>-<i>", a line each. */
static void write_entries(uint64_t boot) {
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    EXPECT(w == KV_WRITER, "the writer for this boot's entries");
    for (uint32_t i = 0; i < ENTRIES; i++) {
        uint8_t  key[32];
        uint32_t n = 0;
        for (uint32_t j = 0; j < 8; j++) {
            key[n++] = "0123456789abcdef"[(replica >> (60 - 4 * j)) & 15];
        }
        key[n++] = '-';
        key[n++] = (uint8_t)('0' + boot % 10);
        key[n++] = '-';
        key[n++] = (uint8_t)('0' + i);
        EXPECT(
            kvt_put(&tree, w, key, n, (const uint8_t*)"written here", 12) == 0,
            "an entry of this boot");
    }
    EXPECT(kvt_commit(&tree, w) > 0, "this boot's entries commit");
}

void cell_main(const struct sys_boot_info* boot) {
    uint8_t hash_key[32];
    uint8_t root[32];
    peer = (int64_t)boot->boot_cap;
    EXPECT(peer > 0, "a Channel to the peer: a second cell, or peer=");
    kvt_attach(&tree, cell_store());
    cell_store_tree_key(hash_key, &replica);
    struct record* rec = cell_root();
    if (rec == NULL) {
        rec = cell_palloc(sizeof *rec);
        cell_set_root(rec);
    }
    rec->boots++;
    SAY("kvsync: replica ");
    put_hex64(replica);
    SAY(", boot ");
    put_u64(rec->boots);
    SAY("\n");
    hello();
    struct kvt_info info;
    int64_t         r = kv_begin_read(tree.s, 0);
    int64_t         is_tree = kvt_info(&tree, r, &info);
    EXPECT(kv_end_read(tree.s, r) == 0, "the first reader ends");
    if (replica < peer_replica) { /* the lower id: a tree of its own key, then the other pulls */
        SAY("kvsync: the lower id: serving first\n");
        if (is_tree == KV_E_INVALID) {
            EXPECT(
                kvt_init(&tree, 0, hash_key, replica, KVT_BRANCH_FACTOR) == 0,
                "root 0 becomes a tree");
        }
        write_entries(rec->boots);
        serve_session();
        pull_session();
    } else {
        SAY("kvsync: the higher id: pulling first\n");
        pull_session(); /* adopts the lower's tree when this root has none */
        write_entries(rec->boots);
        serve_session();
    }
    EXPECT(kvt_verify(&tree, 0) == 0, "the tree verifies");
    r = kv_begin_read(tree.s, 0);
    EXPECT(kvt_info(&tree, r, &info) == 0 && kvt_root_hash(&tree, r, root) == 0, "the tree's info");
    struct kvt_cursor c;
    uint32_t          live = 0;
    for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
        live++;
    }
    EXPECT(kv_end_read(tree.s, r) == 0, "the reader ends");
    exchange_hash(root);
    SAY("kvsync: one root hash ");
    put_hex(root, 8);
    SAY(" over ");
    put_u64(live);
    SAY(" entries, ");
    put_u64(info.levels);
    SAY(" levels\n");
    int64_t both[2] = {
        (int64_t)boot->heap, cell_store_handle()
    }; /* the count and the tree together */
    EXPECT(cell_commit(both, 2, SYS_COMMIT_SYNC) > 0, "the commit of heap and store");
    SAY("kvsync: ok\n");
}
