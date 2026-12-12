/* tests/revision: the writer of docs/kvr.md 7 (acceptance 1), beside
 * tests/revreader. A store of its own is the subject, made under its
 * default store at its first boot and kept by id in the heap's root
 * record, so that it opens again through the default store by its id
 * (docs/store_plan.md 13): it commits round 0, sends the reader a READ
 * clone of the store, and then, ten times, writes the next round into
 * the live store without committing it and asks the reader to check
 * that a snapshot shows the committed round, not the live one; the
 * reader's OK lets it commit, which is a REVISION to the reader. After
 * every commit it closes the store and opens it again by its id before
 * the next round (docs/snapshots.md 6), so that the reader's snapshots
 * take every path of the pool in turn: the block's unit shared while nothing can
 * write it, the copy when the writer maps it again, the shadow while a
 * round is in the live store, and the old revision pinned across a
 * commit. DONE at the end, after which the reader ends the run with a
 * fault. */
#include "cell/cell.h"

#define ROUNDS 10
#define FILL   (256 * 1024) /* a value per round: the store grows across blocks */
#define SAY(s) cell_write(s, sizeof s - 1)
#define STR(s) (const uint8_t*)(s), (uint32_t)(sizeof(s) - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static struct kv* s;
static int64_t    peer;
static uint8_t    fill[FILL];

static void fail(const char* what) {
    SAY("revision: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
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

static void le64(uint8_t out[8], uint64_t v) {
    for (uint32_t i = 0; i < 8; i++) {
        out[i] = (uint8_t)(v >> (8 * i));
    }
}

/* The next message from the reader, other events passed over. */
static const struct sys_event* next_message(void) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == peer) {
            return e;
        }
        cell_event_done();
    }
}

/* A message of an 8-byte tag, 8 bytes, and the host's monotonic clock at
 * the last commit, ns: the clock both cells share (a cell's counter is
 * its own). */
static uint64_t committed_at;

static void send_word(const char tag[8], uint64_t v) {
    uint8_t msg[24];
    memcpy(msg, tag, 8);
    le64(msg + 8, v);
    le64(msg + 16, committed_at);
    EXPECT(cell_msg_send(peer, msg, sizeof msg, NULL, 0, 0) == 0, "a message to the reader");
}

/* Round r into the live store, committed in memory only: "round" and a
 * fill of 256 KiB that makes the store grow. */
static void put_round(uint64_t r) {
    int64_t w = kv_begin_write(s, 0);
    EXPECT(w == KV_WRITER, "the writer");
    uint8_t v[8];
    le64(v, r);
    EXPECT(kv_put(s, w, STR("round"), v, sizeof v) == 0, "the round's put");
    for (uint32_t i = 0; i < FILL; i++) {
        fill[i] = (uint8_t)(r + i);
    }
    uint8_t key[6] = { 'f', 'i', 'l', 'l', (uint8_t)('0' + r / 10 % 10), (uint8_t)('0' + r % 10) };
    EXPECT(kv_put(s, w, key, sizeof key, fill, FILL) == 0, "the fill's put");
    EXPECT(kv_commit(s, w) > 0, "the round commits in memory");
}

static struct kv own;      /* the store through a handle of its own, closed between rounds */
static uint64_t  store[2]; /* its id, in RAM, where Bedrock reads it */

struct record {
    uint64_t id[2]; /* the store's */
};

/* The store opened anew, by its id through the default store, for a
 * round. */
static int64_t reopen(void) {
    int64_t handle = cell_space_open(cell_store_handle(), store);
    EXPECT(handle > 0 && cell_kv_open(handle, &own) == 0, "the store opens again");
    s = &own;
    return handle;
}

void cell_main(const struct sys_boot_info* boot) {
    peer = (int64_t)boot->boot_cap;
    EXPECT(peer > 0, "the boot Channel to tests/revreader");
    int64_t        heap = (int64_t)boot->heap;
    struct record* r = cell_root();
    int64_t        handle;
    if (r == NULL) {
        handle = cell_space_create(cell_store_handle(), 1, 0, store);
        EXPECT(handle > 0 && cell_kv_open(handle, &own) == 0, "a store of its own");
        s = &own;
        r = cell_palloc(sizeof *r);
        memcpy(r->id, store, sizeof store);
        cell_set_root(r);
    } else {
        memcpy(store, r->id, sizeof store);
        handle = reopen();
    }
    put_round(0);
    committed_at = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    int64_t both[2] = { heap, handle };
    EXPECT(cell_commit(both, 2, 0) > 0, "round 0 commits, with the record that names the store");
    int64_t ro = cell_cap_clone(handle, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(ro > 0, "a READ clone of the store");
    EXPECT(cell_kv_close(s) == 0, "the store closes after round 0");
    uint8_t msg[24];
    memcpy(msg, "revisnST", 8);
    le64(msg + 8, 0);
    le64(msg + 16, committed_at);
    EXPECT(cell_msg_send(peer, msg, sizeof msg, &ro, 1, 0) == 0, "the store to the reader");
    for (uint64_t i = 0; i < ROUNDS; i++) {
        handle = reopen(); /* a writable map under the reader's snapshot: the split */
        put_round(i + 1);  /* the live store is a round ahead of the drive */
        send_word("revisnCK", i);
        const struct sys_event* e = next_message();
        EXPECT(e->size == 16 && memcmp(e->payload, "revisnOK", 8) == 0, "the reader's OK");
        uint64_t ok = 0;
        memcpy(&ok, e->payload + 8, 8);
        EXPECT(ok == i, "the OK is for this check");
        cell_event_done();
        committed_at = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
        EXPECT(cell_commit(&handle, 1, 0) > 0, "the next round commits"); /* a REVISION */
        EXPECT(cell_kv_close(s) == 0, "the store closes after the round");
    }
    send_word("revisnDN", ROUNDS);
    SAY("revision: ");
    put_u64(ROUNDS);
    SAY(" rounds committed with the live store a round ahead, each checked at its revision\n");
}
