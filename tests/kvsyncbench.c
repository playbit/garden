/* tests/kvsyncbench: the sync's numbers (docs/kvts.md 7, acceptance 4).
 * Two of them, beside each other with fork=1 or in two Gardens linked by
 * garden link, say HELLO with their replica ids as tests/kvsync does; the
 * lower id makes its root a tree, writes 10,000 entries and serves, the
 * higher pulls them as a snapshot; then 10 more and a pull, then 1,000
 * more and a pull: the puller prints each pull's frames and bytes each
 * way, its round trips and its time, the server what it served. Both end
 * with one root hash. Nothing is committed: the next run starts over. */
#include "cell/cell.h"

#define BASE   10000
#define SMALL  10
#define LARGE  1000
#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static struct kvt        tree;
static struct kvts_pull  pull;
static struct kvts_serve serve;
static int64_t           peer; /* the Channel to the other side */
static uint8_t           piece[SYS_MSG_MAX];
static uint64_t          replica;
static uint64_t          peer_replica;
static uint8_t           vbuf[32];

static void fail(const char* what) {
    SAY("kvsyncbench: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    if (tree.reason != NULL) {
        SAY("kvsyncbench: kvt_verify: ");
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

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static uint64_t us_of(uint64_t ticks) {
    return ticks * 1000000u / cell_ticks_per_second();
}

/* Ask for a message only when the CQ runs dry. A counted receiver
 * also hears CLOSED if its peer exits partway through the reply. */
static const struct sys_event* peer_event(uint32_t kind) {
    bool requested = false;
    for (;;) {
        const struct sys_event* e = cell_event_next();
        if (e == NULL) {
            if (kind == SYS_EVENT_MESSAGE && !requested) {
                cell_msg_recv(peer, 1);
                requested = true;
            }
            e = cell_event_wait();
        }
        if ((int64_t)e->endpoint == peer) {
            EXPECT(e->kind != SYS_EVENT_CLOSED, "peer closed");
            EXPECT(e->kind == kind, "unexpected peer event");
            return e;
        }
        cell_event_done();
    }
}

/* KVTS has advanced past this piece. Keep it until accepted. Only
 * AGAIN promises a wake, and ROOM reserves no slot. */
static void send_bytes(const void* p, uint32_t n) {
    for (;;) {
        int64_t r = cell_msg_send(peer, p, n, NULL, 0, SYS_MSG_NOW | SYS_MSG_ROOM);
        if (r != SYS_E_AGAIN) {
            EXPECT(r == 0, "a message to the peer");
            return;
        }
        peer_event(SYS_EVENT_ROOM);
        cell_event_done();
    }
}

/* HELLO: 8 bytes of magic and the replica id, as tests/kvsync says it. */
static void hello(void) {
    uint8_t msg[16];
    memcpy(msg, "kvsyncHI", 8);
    for (uint32_t i = 0; i < 8; i++) {
        msg[8 + i] = (uint8_t)(replica >> (56 - 8 * i));
    }
    send_bytes(msg, sizeof msg);
    const struct sys_event* e = peer_event(SYS_EVENT_MESSAGE);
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
    const struct sys_event* e = peer_event(SYS_EVENT_MESSAGE);
    EXPECT(e->size == 40 && memcmp(e->payload, "kvsyncHS", 8) == 0, "the peer's HASH");
    EXPECT(memcmp(e->payload + 8, mine, 32) == 0, "one root hash on both sides");
    cell_event_done();
}

/* A pull, timed from the first frame out to the last in. */
static void pull_session(const char* what, uint32_t expected) {
    uint64_t t0 = cell_ticks();
    EXPECT(
        kvts_pull_begin(&pull, &tree, 0, kvt_now_ms(cell_time()), replica) == 0, "the pull begins");
    for (;;) {
        uint32_t n;
        while ((n = kvts_pull_out(&pull, piece, sizeof piece)) != 0) {
            send_bytes(piece, n);
        }
        if (kvts_pull_status(&pull) != KVTS_WORKING) {
            break;
        }
        const struct sys_event* e = peer_event(SYS_EVENT_MESSAGE);
        kvts_pull_in(&pull, e->payload, e->size);
        cell_event_done();
    }
    uint64_t frames_in = pull.io.frames_in;
    uint64_t bytes_in = pull.io.bytes_in;
    uint64_t frames_out = pull.io.frames_out;
    uint64_t bytes_out = pull.io.bytes_out;
    int64_t  applied = kvts_pull_finish(&pull);
    uint64_t us = us_of(cell_ticks() - t0);
    EXPECT(applied == expected, "the pull applies every new entry");
    SAY("kvsyncbench: ");
    put_str(what);
    SAY(": ");
    put_u64((uint64_t)applied);
    SAY(" entries applied, ");
    put_u64(frames_in);
    SAY(" frames and ");
    put_u64(bytes_in);
    SAY(" bytes in, ");
    put_u64(frames_out);
    SAY(" frames and ");
    put_u64(bytes_out);
    SAY(" bytes out, ");
    put_u64(frames_out);
    SAY(" round trips, ");
    put_u64(us);
    SAY(" us\n");
}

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
        const struct sys_event* e = peer_event(SYS_EVENT_MESSAGE);
        kvts_serve_in(&serve, e->payload, e->size);
        cell_event_done();
    }
    uint64_t frames = serve.io.frames_out;
    uint64_t bytes = serve.io.bytes_out;
    EXPECT(kvts_serve_end(&serve) == 0, "the server ends well");
    SAY("kvsyncbench: served ");
    put_u64(frames);
    SAY(" frames, ");
    put_u64(bytes);
    SAY(" bytes\n");
}

/* Entries [first, first + count): "k" and five digits, a value of 32 bytes
 * from i, in one transaction. */
static void write_entries(uint32_t first, uint32_t count) {
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    EXPECT(w == KV_WRITER, "the writer for the entries");
    for (uint32_t i = first; i < first + count; i++) {
        uint8_t key[6] = {
            'k',
            (uint8_t)('0' + i / 10000 % 10),
            (uint8_t)('0' + i / 1000 % 10),
            (uint8_t)('0' + i / 100 % 10),
            (uint8_t)('0' + i / 10 % 10),
            (uint8_t)('0' + i % 10)
        };
        for (uint32_t j = 0; j < 32; j++) {
            vbuf[j] = (uint8_t)(i * 7 + j * 13 + 1);
        }
        EXPECT(kvt_put(&tree, w, key, sizeof key, vbuf, 32) == 0, "a put of the entries");
    }
    EXPECT(kvt_commit(&tree, w) > 0, "the entries commit");
}

void cell_main(const struct sys_boot_info* boot) {
    uint8_t hash_key[32];
    uint8_t root[32];
    peer = (int64_t)boot->boot_cap;
    EXPECT(peer > 0, "a Channel to the peer: a second cell, or peer=");
    kvt_attach(&tree, cell_store());
    cell_store_tree_key(hash_key, &replica);
    hello();
    if (replica < peer_replica) {
        SAY("kvsyncbench: the lower id: writing and serving\n");
        EXPECT(
            kvt_init(&tree, 0, hash_key, replica, KVT_BRANCH_FACTOR) == 0,
            "root 0 becomes a tree (a tree there already: wipe the store image)");
        write_entries(0, BASE);
        serve_session();
        write_entries(BASE, SMALL);
        serve_session();
        write_entries(BASE + SMALL, LARGE);
        serve_session();
    } else {
        SAY("kvsyncbench: the higher id: pulling\n");
        pull_session("the snapshot of 10,000 entries", BASE);
        pull_session("10 entries apart", SMALL);
        pull_session("1,000 entries apart", LARGE);
    }
    EXPECT(kvt_verify(&tree, 0) == 0, "the tree verifies");
    int64_t r = kv_begin_read(tree.s, 0);
    EXPECT(r >= 0 && kvt_root_hash(&tree, r, root) == 0, "the root hash");
    struct kvt_cursor c;
    uint32_t          live = 0;
    for (int64_t ok = kvt_seek(&tree, r, &c, NULL, 0); ok == 0; ok = kvt_next(&tree, &c)) {
        live++;
    }
    EXPECT(kv_end_read(tree.s, r) == 0, "the reader ends");
    EXPECT(live == BASE + SMALL + LARGE, "every entry on both sides");
    exchange_hash(root);
    SAY("kvsyncbench: one root hash ");
    put_hex(root, 8);
    SAY(" over ");
    put_u64(live);
    SAY(" entries\n");
}
