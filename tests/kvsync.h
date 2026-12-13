/* The byte stream shared by the two K3 tests. One peer, one session
 * at a time. The test supplies EXPECT for its own failure report. */
#include "cell/cell.h"

static struct kvts_pull  pull;
static struct kvts_serve serve;
static int64_t           peer; /* the Channel to the other side */
static uint8_t           piece[SYS_MSG_MAX];
static uint64_t          replica;
static uint64_t          peer_replica;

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
            /* Flush a pushed credit even if a standing delivery raced
             * the empty check. cell_event_wait could skip the doorbell. */
            (void)cell_wait();
            continue;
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

/* A port read can end anywhere, including after BYE inside the next
 * PULL or HASH. Keep the CQ entry until its last byte is consumed. */
static const uint8_t* input;
static uint32_t       left;

static void receive(void) {
    if (left != 0)
        return;
    const struct sys_event* e = peer_event(SYS_EVENT_MESSAGE);
    EXPECT(e->size != 0 && e->ncaps == 0, "bytes from the peer");
    input = e->payload;
    left = e->size;
}

static void consume(uint64_t n) {
    EXPECT(n != 0 && n <= left, "progress reading the peer");
    input += n;
    left -= (uint32_t)n;
    if (left == 0)
        cell_event_done();
}

static void read_bytes(uint8_t* p, uint32_t n) {
    while (n != 0) {
        receive();
        uint32_t take = left < n ? left : n;
        memcpy(p, input, take);
        consume(take);
        p += take;
        n -= take;
    }
}

/* HELLO and HASH have fixed sizes. Only KVTS knows where its sessions end. */
static void hello(void) {
    uint8_t msg[16];
    memcpy(msg, "kvsyncHI", 8);
    for (uint32_t i = 0; i < 8; i++) {
        msg[8 + i] = (uint8_t)(replica >> (56 - 8 * i));
    }
    /* Even the boot Channel must exercise a split record. */
    send_bytes(msg, 8);
    send_bytes(msg + 8, 8);
    read_bytes(msg, sizeof msg);
    EXPECT(memcmp(msg, "kvsyncHI", 8) == 0, "the peer's HELLO");
    peer_replica = 0;
    for (uint32_t i = 0; i < 8; i++) {
        peer_replica = (peer_replica << 8) | msg[8 + i];
    }
    EXPECT(peer_replica != replica, "two replicas, two ids");
}

static void exchange_hash(const uint8_t mine[32], uint32_t prefix) {
    uint8_t msg[40];
    EXPECT(prefix <= sizeof piece - sizeof msg, "room for the hash");
    memcpy(piece + prefix, "kvsyncHS", 8);
    memcpy(piece + prefix + 8, mine, 32);
    send_bytes(piece, prefix + sizeof msg);
    read_bytes(msg, sizeof msg);
    EXPECT(memcmp(msg, "kvsyncHS", 8) == 0, "the peer's HASH");
    EXPECT(memcmp(msg + 8, mine, 32) == 0, "one root hash on both sides");
}

/* In the small test the last puller sends BYE and HASH together.
 * Return the prefix already in piece for exchange_hash. */
static uint32_t run_pull(bool join_hash) {
    for (;;) {
        uint32_t n;
        while ((n = kvts_pull_out(&pull, piece, sizeof piece)) != 0) {
            if (join_hash && kvts_pull_status(&pull) == KVTS_DONE) {
                EXPECT(n == KVTS_HEADER, "a final BYE");
                return n;
            }
            send_bytes(piece, n);
        }
        if (kvts_pull_status(&pull) != KVTS_WORKING) {
            return 0;
        }
        receive();
        uint64_t before = pull.io.bytes_in;
        kvts_pull_in(&pull, input, left);
        consume(pull.io.bytes_in - before);
    }
}

static void run_serve(void) {
    for (;;) {
        uint32_t n;
        while ((n = kvts_serve_out(&serve, piece, sizeof piece)) != 0) {
            send_bytes(piece, n);
        }
        if (kvts_serve_status(&serve) != KVTS_WORKING) {
            break;
        }
        receive();
        uint64_t before = serve.io.bytes_in;
        kvts_serve_in(&serve, input, left);
        consume(serve.io.bytes_in - before);
    }
}
