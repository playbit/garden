/* tests/revreader: the reader of docs/kvr.md 7 (acceptance 1), beside
 * tests/revision. It opens the writer's store through the READ clone the
 * writer sends, a clone of that for each snapshot, maps it as a snapshot
 * and opens it read-only; at every CHECK it has
 * heard one REVISION per commit, maps the snapshot anew and reads the
 * committed round, never the one the writer has in its live store; at
 * DONE it writes through the snapshot window, which is a fault record and
 * the end of the run. */
#include "cell/cell.h"

#define ROUNDS 10
#define SAY(s) cell_write(s, sizeof s - 1)
#define STR(s) (const uint8_t*)(s), (uint32_t)(sizeof(s) - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static struct kv s;
static int64_t   peer;
static int64_t   handle;
static int64_t   store; /* the writer's store, READ: what each snapshot's handle is a clone of */
static uint64_t  revisions;  /* REVISION events heard */
static uint64_t  generation; /* the last one's */
static uint64_t  heard_at;   /* the host's monotonic clock at the last one, ns */
static uint64_t  delay_sum;  /* ns from each commit to its REVISION, over the checks */

static void fail(const char* what) {
    SAY("revreader: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    if (s.reason != NULL) {
        SAY("revreader: kv_verify: ");
        n = 0;
        while (s.reason[n] != 0) {
            n++;
        }
        cell_write(s.reason, n);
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

static uint64_t get64(const uint8_t* p) {
    uint64_t v = 0;
    for (uint32_t i = 0; i < 8; i++) {
        v |= (uint64_t)p[i] << (8 * i);
    }
    return v;
}

static void send_ok(uint64_t v) {
    uint8_t msg[16];
    memcpy(msg, "revisnOK", 8);
    for (uint32_t i = 0; i < 8; i++) {
        msg[8 + i] = (uint8_t)(v >> (8 * i));
    }
    EXPECT(cell_msg_send(peer, msg, sizeof msg, NULL, 0, 0) == 0, "a message to the writer");
}

/* The store at its committed revision: a handle to the space and a
 * snapshot in it; a commit between the snapshot's two maps is a busy
 * open, closed and tried again. */
static void open_snapshot(void) {
    for (uint32_t tries = 0; tries < 8; tries++) {
        handle = cell_cap_clone(store, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
        EXPECT(handle > 0, "a handle of the writer's store");
        int64_t r = cell_kv_open_snapshot(handle, &s, NULL);
        if (r == 0) {
            return;
        }
        EXPECT(r == KV_E_BUSY, "the snapshot opens");
        EXPECT(cell_space_close(handle) == 0, "the handle closes after a busy open");
    }
    fail("eight busy opens in a row");
}

static uint64_t read_round(void) {
    int64_t r = kv_begin_read(&s, 0);
    EXPECT(r >= 0, "a reader of the snapshot");
    const uint8_t* v;
    EXPECT(kv_get(&s, r, STR("round"), &v) == 8, "the round in the snapshot");
    uint64_t round = get64(v);
    EXPECT(kv_end_read(&s, r) == 0, "the reader ends");
    return round;
}

static uint64_t us_of(uint64_t ticks) {
    return ticks * 1000000u / cell_ticks_per_second();
}

/* A snapshot of the space with id through a handle of its own, timed,
 * its bytes checked: the handle, for the caller to close. */
static int64_t snapshot_timed(const uint64_t id[2], uint64_t blocks, uint64_t* us) {
    int64_t h = cell_space_open(cell_store_handle(), id);
    EXPECT(h > 0, "a handle for a snapshot");
    uint64_t va = cell_space_reserve(h, blocks);
    EXPECT(va != 0, "slots for the snapshot");
    uint64_t t0 = cell_ticks();
    EXPECT(cell_space_snapshot_at(h, 0, blocks, va, NULL) == 0, "the snapshot maps");
    *us = us_of(cell_ticks() - t0);
    for (uint64_t b = 0; b < blocks; b++) {
        EXPECT(
            *(volatile uint8_t*)(va + b * SYS_BLOCK_SIZE) == (uint8_t)(b + 1),
            "the snapshot's bytes");
    }
    return h;
}

/* A snapshot of blocks blocks of a space of its own, written and
 * committed first, three times (docs/snapshots.md 7): under the writer's
 * handle, which is the copy; with the writer's handle closed, which
 * shares the block's unit; and once nothing maps it, which reads the
 * drive. The costs in microseconds. */
static void snapshot_cost(uint64_t blocks, uint64_t us[3]) {
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), blocks, 0, id);
    EXPECT(h > 0, "a space of its own");
    uint8_t* p = cell_space_map(h, 0, blocks);
    EXPECT(p != NULL, "the space maps");
    for (uint64_t b = 0; b < blocks; b++) {
        p[b * SYS_BLOCK_SIZE] = (uint8_t)(b + 1); /* every block a revision */
    }
    EXPECT(cell_commit(&h, 1, 0) > 0, "the space commits");
    int64_t copy = snapshot_timed(id, blocks, &us[0]);
    EXPECT(cell_space_close(h) == 0, "the writer's handle closes");
    int64_t shared = snapshot_timed(id, blocks, &us[1]);
    EXPECT(cell_space_close(copy) == 0 && cell_space_close(shared) == 0, "the snapshots close");
    int64_t drive = snapshot_timed(id, blocks, &us[2]);
    EXPECT(cell_space_close(drive) == 0, "the last snapshot closes");
}

/* CHECK i: the committed round is i, after i REVISION events. */
static void check(uint64_t i, uint64_t committed_at) {
    EXPECT(revisions == i, "one REVISION per commit before the check");
    if (i > 0) {
        delay_sum += heard_at - committed_at;
    }
    if (i > 0) {
        EXPECT(cell_kv_close(&s) == 0, "the old snapshot closes");
        open_snapshot(); /* the new revision */
    }
    uint64_t round = read_round();
    EXPECT(round == i, "the committed round, not the live one");
    EXPECT(kv_verify(&s) == 0, "the snapshot verifies whole");
    SAY("revreader: check ");
    put_u64(i);
    SAY(": round ");
    put_u64(round);
    SAY(" committed, ");
    put_u64(s.blocks);
    SAY(" blocks, after ");
    put_u64(revisions);
    SAY(" REVISION events");
    if (i > 0) {
        SAY(", generation ");
        put_u64(generation);
        SAY(", the REVISION ");
        put_u64((heard_at - committed_at) / 1000);
        SAY(" us after the commit's call, by the host's clock");
    }
    SAY("\n");
    send_ok(i);
}

void cell_main(const struct sys_boot_info* boot) {
    peer = (int64_t)boot->boot_cap;
    EXPECT(peer > 0, "the boot Channel to tests/revision");
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_REVISION) {
            EXPECT(
                e->size == 16 && (int64_t)get64(e->payload) == handle,
                "a REVISION of the snapshot");
            uint64_t g = get64(e->payload + 8);
            EXPECT(g > generation, "a newer generation each time");
            generation = g;
            heard_at = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
            revisions++;
        } else if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == peer) {
            EXPECT(e->size >= 24, "a message of the protocol");
            if (memcmp(e->payload, "revisnST", 8) == 0) {
                EXPECT(e->ncaps == 1, "a READ clone of the store");
                store = (int64_t)e->caps[0];
                open_snapshot();
            } else if (memcmp(e->payload, "revisnCK", 8) == 0) {
                check(get64(e->payload + 8), get64(e->payload + 16));
            } else if (memcmp(e->payload, "revisnDN", 8) == 0) {
                EXPECT(revisions == ROUNDS, "a REVISION for every commit");
                SAY("revreader: a REVISION ");
                put_u64(delay_sum / (ROUNDS - 1) / 1000); /* checks 1 to 9 measure one each */
                SAY(" us after its commit's call on average over nine, by the host's clock\n");
                uint64_t one[3];
                uint64_t many[3];
                snapshot_cost(1, one);
                snapshot_cost(32, many);
                SAY("revreader: a snapshot of 1 block in ");
                put_u64(one[0]);
                SAY(" us under the writer's handle, ");
                put_u64(one[1]);
                SAY(" us shared, ");
                put_u64(one[2]);
                SAY(" us from the drive; of 32 blocks in ");
                put_u64(many[0]);
                SAY(", ");
                put_u64(many[1]);
                SAY(" and ");
                put_u64(many[2]);
                SAY(" us\n");
                SAY("revreader: ");
                put_u64(ROUNDS);
                SAY(" rounds read at their committed revisions, never the live one; now a "
                    "store through the snapshot:\n");
                cell_event_done();
                *(volatile uint8_t*)s.base = 1; /* read-only: a fault record, the run ends */
                fail("a store through a snapshot window went through");
            } else {
                fail("an unknown message");
            }
        }
        cell_event_done();
    }
}
