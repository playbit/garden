/* tests/captable: a cell's capability table grows as the cell takes
 * capabilities, a step at a time up to every index a handle has
 * (cell/sys.h, SYS_CAP_SLOTS; bedrock/cap.h, struct cap_table).
 *
 *   ./run.sh incognito=1 _build/tests/captable.bin
 *
 * One Memory object of a page, and READ clones of its handle, 500 to a
 * doorbell, until a CAP_CLONE is SYS_E_FULL: 65,535 handles held with
 * those the cell started with, every slot. Each clone's handle is dropped,
 * then dropped again, which is refused, and the table filled again from
 * the slots the drops freed, to the same count, both fills timed: the
 * first grows the table 511 times. A clone and its drop are
 * timed with a few handles held and with the table full but one slot; a
 * message the cell sends itself and its event, with a few held and with
 * the table full, the same, since a delivery walks the cell's records of
 * the endpoints it takes from and not its table (bedrock/cap.h, struct
 * receiver). Then cells spawned from this binary, each filling its table
 * with clones of a clone of the Memory capability, all charged to this
 * cell's slot's share, until one is refused before its table is full: the
 * share bounds the tables of a cell and of the cells it spawns. A leaf is
 * about 10 MiB of the share, its table's steps and its megabyte, so a
 * share of 884 MiB, a half of 2,048 MiB, holds some 87 beside this cell;
 * one past about 4 GiB, a larger machine's or a start's ram=, holds more
 * than the tree's LEAVES_MAX cells, and the test says so and fails. Where
 * the share ends can fall between a leaf's table and the next leaf's
 * start, by what the share is at the boot: this cell holds RESERVE while
 * it spawns, and when a spawn is refused it drops that and spawns again,
 * so that the leaf then started has less of the share than a full table.
 * Bedrock's "capability tables" line at the end says the largest table and the
 * steps refused. Exit 0 when every count is what it should be. */
#include "cell/cell.h"

#define SAY(s)     cell_write(s, sizeof s - 1)
#define SLOTS      (SYS_CAP_SLOTS - 1) /* the capabilities a table holds at once */
#define BATCH      500
#define PAIRS      1000000
#define TRIPS_FEW  10000
#define TRIPS_FULL 1000
#define LEAVES_MAX 400
/* More than a leaf's start takes of the share, its megabyte, and less
 * than its full table's steps, 6.5 MiB. */
#define RESERVE (4 * 1024 * 1024)

static volatile struct sys_ring* const ring = (volatile struct sys_ring*)SYS_RING_IPA;
static int64_t                         held[SLOTS];
static uint64_t                        held_count;

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

/* A count of picoseconds as nanoseconds to a hundredth. */
static void put_ns(uint64_t ps) {
    put_u64(ps / 1000);
    SAY(".");
    put_u64((ps / 100) % 10);
    put_u64((ps / 10) % 10);
    SAY(" ns");
}

static _Noreturn void fail(const char* what, int64_t r) {
    SAY("captable: FAILED: ");
    put_str(what);
    SAY(", result ");
    if (r < 0) {
        SAY("-");
        r = -r;
    }
    put_u64((uint64_t)r);
    SAY("\n");
    cell_exit(1);
}

static uint64_t ticks_to_ps(uint64_t ticks, uint64_t per) {
    return (ticks * 1000000u / cell_ticks_per_second()) * 1000000u / per;
}

/* The handles the cell started with: its boot info's. */
static uint64_t started_with(const struct sys_boot_info* boot) {
    return (boot->boot_cap != 0) + (boot->heap != 0) + (boot->store != 0) + (boot->sync != 0);
}

/* n of op in one doorbell, the i-th with a = as[i], or a for each when as
 * is NULL, and b; the i-th's result at out[i], read from its ring slot. */
static void batch(uint32_t op, const int64_t* as, int64_t a, uint64_t b, uint32_t n, int64_t* out) {
    uint32_t pos[BATCH];
    for (uint32_t i = 0; i < n; i++) {
        pos[i] = ring->head;
        hcall_push(op, (uint64_t)(as != NULL ? as[i] : a), b, 0, 0, 0, 0);
    }
    hcall_flush();
    for (uint32_t i = 0; i < n; i++) {
        out[i] = ring->slots[pos[i]].result;
    }
}

/* READ clones of m until Bedrock refuses one: how many it gave, each in held,
 * and the refusal at *refusal. */
static uint64_t fill(int64_t m, int64_t* refusal) {
    int64_t out[BATCH];
    held_count = 0;
    *refusal = 0;
    while (*refusal == 0) {
        batch(SYS_OP_CAP_CLONE, NULL, m, SYS_RIGHT_READ, BATCH, out);
        for (uint32_t i = 0; i < BATCH; i++) {
            if (out[i] > 0 && (*refusal != 0 || held_count == SLOTS)) {
                fail("a clone given after one was refused, or past every slot", out[i]);
            }
            if (out[i] > 0) {
                held[held_count++] = out[i];
            } else if (*refusal == 0) {
                *refusal = out[i];
            }
        }
    }
    return held_count;
}

/* Every handle in held dropped, 500 to a doorbell: 1 when each drop's
 * result was expect. */
static int drop_all(int64_t expect) {
    int64_t out[BATCH];
    for (uint64_t at = 0; at < held_count; at += BATCH) {
        uint32_t n = held_count - at < BATCH ? (uint32_t)(held_count - at) : BATCH;
        batch(SYS_OP_CAP_DROP, held + at, 0, 0, n, out);
        for (uint32_t i = 0; i < n; i++) {
            if (out[i] != expect) {
                return 0;
            }
        }
    }
    return 1;
}

/* A clone of m and its drop, PAIRS of them 500 to a doorbell, the best of
 * three passes: ps a pair. The clone takes the slot the drop before it
 * freed, so its handle is that slot at the table's next generation,
 * known before the result is read; a pass's last is checked. */
static uint64_t pairs(int64_t m) {
    uint64_t best = UINT64_MAX;
    for (int p = 0; p < 3; p++) {
        int64_t h = cell_cap_clone(m, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
        if (h <= 0 || cell_cap_drop(h) != 0) {
            fail("a clone and its drop", h);
        }
        uint64_t index = SYS_HANDLE_INDEX((uint64_t)h);
        uint64_t gen = SYS_HANDLE_GENERATION((uint64_t)h);
        uint64_t t0 = cell_ticks();
        for (uint32_t done = 0; done < PAIRS; done += BATCH) {
            for (uint32_t i = 0; i < BATCH; i++) {
                gen++;
                hcall_push(SYS_OP_CAP_CLONE, (uint64_t)m, SYS_RIGHT_READ, 0, 0, 0, 0);
                hcall_push(SYS_OP_CAP_DROP, SYS_HANDLE(gen, index), 0, 0, 0, 0, 0);
            }
            hcall_flush();
        }
        uint64_t t = cell_ticks() - t0;
        int64_t  c = cell_cap_clone(m, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
        if ((uint64_t)c != SYS_HANDLE(gen + 1, index) || cell_cap_drop(c) != 0) {
            fail("a clone's handle is not the one counted", c);
        }
        uint64_t ps = ticks_to_ps(t, PAIRS);
        best = ps < best ? ps : best;
    }
    return best;
}

/* A message to the cell itself, from send to recv, and its event, n
 * times, each send and its wait in one doorbell: ps a round trip. */
static uint64_t round_trips(int64_t send, int64_t recv, uint32_t n) {
    uint64_t t0 = cell_ticks();
    for (uint32_t i = 0; i < n; i++) {
        cell_msg_recv(recv, 1);
        int64_t                 r = cell_msg_send_wait(send, &i, sizeof i, NULL, 0, 0);
        const struct sys_event* e = cell_event_next();
        if (r != 0 || e == NULL || e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)recv) {
            fail("a message to the cell itself", r);
        }
        cell_event_done();
    }
    return ticks_to_ps(cell_ticks() - t0, n);
}

/* What a leaf says: the clones it got, and whether they filled every slot. */
struct leaf_said {
    uint64_t clones;
    uint64_t full;
};

/* Entry 1, a leaf: its first message has a READ clone of the root's Memory
 * capability and a SEND end. It fills its table with clones of the first,
 * says how many on the second, and waits, holding them, for the drop of
 * its Cell handle to end it. */
static _Noreturn void leaf(const struct sys_boot_info* boot) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 2) {
        fail("a leaf without its first message", 0);
    }
    int64_t m = (int64_t)e->caps[0];
    int64_t out = (int64_t)e->caps[1];
    cell_event_done();
    int64_t          refusal;
    struct leaf_said said = { fill(m, &refusal), 0 };
    said.full = said.clones + 2 + started_with(boot) == SLOTS;
    if (refusal != SYS_E_FULL || cell_msg_send(out, &said, sizeof said, NULL, 0, 0) != 0) {
        fail("a leaf that was refused otherwise, or could not say so", refusal);
    }
    for (;;) {
        (void)cell_wait();
        while (cell_event_next() != NULL) {
            cell_event_done();
        }
    }
}

/* The next event that is not the READY or ENDED of a leaf, which come on
 * its Cell handle and are let go. */
static const struct sys_event* event_wait(void) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        cell_event_done();
        e = cell_event_wait();
    }
    return e;
}

/* Leaves spawned one at a time, each holding its full table, until one
 * is refused before its table is full; then every leaf ended. 1 when at
 * least one filled its table and then one was refused. */
static int tree(int64_t m) {
    static int64_t cells[LEAVES_MAX];
    int64_t        reserve = cell_mem_create(RESERVE);
    if (reserve <= 0) {
        fail("the reserve", reserve);
    }
    int64_t send;
    int64_t recv = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &send);
    if (recv <= 0) {
        fail("the leaves' Channel", recv);
    }
    uint32_t         leaves = 0;
    struct leaf_said last = { 0, 1 };
    while (leaves < LEAVES_MAX && last.full) {
        int64_t handles[2] = {
            cell_cap_clone(m, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE),
            cell_cap_clone(send, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE)
        };
        cell_msg_recv(recv, 1);
        int64_t c = cell_fork(1, NULL, 0, handles, 2);
        if (c == SYS_E_FULL && reserve != 0) {
            if (cell_cap_drop(reserve) != 0) {
                fail("the drop of the reserve", 0);
            }
            reserve = 0;
            c = cell_fork(1, NULL, 0, handles, 2);
        }
        if (handles[0] <= 0 || handles[1] <= 0 || c <= 0) {
            fail("a leaf's spawn", c);
        }
        cells[leaves++] = c;
        const struct sys_event* e = event_wait();
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)recv || e->size != sizeof last)
        {
            fail("a leaf that did not say what it got", (int64_t)e->kind);
        }
        memcpy(&last, e->payload, sizeof last);
        cell_event_done();
    }
    for (uint32_t i = 0; i < leaves; i++) {
        if (cell_cap_drop(cells[i]) != 0) {
            fail("the drop of a leaf's Cell handle", 0);
        }
    }
    if (cell_cap_drop(send) != 0 || cell_cap_drop(recv) != 0
        || (reserve != 0 && cell_cap_drop(reserve) != 0))
    {
        fail("the drop of the leaves' Channel or the reserve", 0);
    }
    if (last.full) {
        put_u64(leaves);
        SAY(" cells spawned from it filled their tables and none was refused: a share this large "
            "holds more tables than the tree's LEAVES_MAX\n");
        return 0;
    }
    put_u64(leaves - 1);
    SAY(" cells spawned from it filled their tables, charged to its slot's share; the next was "
        "refused at ");
    put_u64(last.clones);
    SAY(" clones\n");
    return leaves >= 2;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        leaf(boot);
    }
    int64_t m = cell_mem_create(SYS_PAGE_SIZE);
    if (m <= 0) {
        fail("MEM_CREATE", m);
    }
    uint64_t pair_few = pairs(m);
    int64_t  recv;
    int64_t  send = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &recv);
    if (send <= 0) {
        fail("CHANNEL_CREATE", send);
    }
    uint64_t trip_few = round_trips(send, recv, TRIPS_FEW);
    uint64_t own = started_with(boot) + 3; /* the Memory object's and the Channel's */
    int64_t  refusal;
    uint64_t t0 = cell_ticks();
    uint64_t n = fill(m, &refusal);
    uint64_t grown = cell_ticks() - t0;
    uint64_t top = 0;
    for (uint64_t i = 0; i < n; i++) {
        uint64_t index = SYS_HANDLE_INDEX((uint64_t)held[i]);
        top = index > top ? index : top;
    }
    SAY("captable: ");
    put_u64(own);
    SAY(" handles, then ");
    put_u64(n);
    SAY(" clones of a Memory capability, the highest in slot ");
    put_u64(top);
    SAY(", before CAP_CLONE was ");
    put_str(refusal == SYS_E_FULL ? "SYS_E_FULL\n" : "another refusal\n");
    int      counted = refusal == SYS_E_FULL && n + own == SLOTS && top == SLOTS;
    uint64_t trip_full = round_trips(send, recv, TRIPS_FULL);
    if (cell_cap_drop(held[--held_count]) != 0) {
        fail("a drop", 0);
    }
    uint64_t pair_full = pairs(m);
    int      dropped = drop_all(0) && drop_all(SYS_E_INVALID);
    int64_t  again_refusal;
    t0 = cell_ticks();
    uint64_t again = fill(m, &again_refusal);
    uint64_t refill = cell_ticks() - t0;
    int      refilled = again == n && again_refusal == SYS_E_FULL && drop_all(0);
    SAY("captable: every clone dropped, ");
    put_str(dropped ? "and refused when dropped again" : "NOT as it should be");
    SAY("; the table filled again to ");
    put_u64(again);
    SAY("\n");
    SAY("captable: the clones in ");
    put_u64(ticks_to_ps(grown, 1) / 1000000);
    SAY(" us as the table grew a step at a time, ");
    put_u64(ticks_to_ps(refill, 1) / 1000000);
    SAY(" us again from its free slots\n");
    SAY("captable: a clone and its drop, ");
    put_ns(pair_few);
    SAY(" with a few handles held, ");
    put_ns(pair_full);
    SAY(" with all but one slot held\n");
    SAY("captable: a message to itself and its event, ");
    put_ns(trip_few);
    SAY(" with a few handles held, ");
    put_ns(trip_full);
    SAY(" with every slot held\n");
    SAY("captable: ");
    int grew = tree(m);
    int ok = counted && dropped && refilled && grew;
    put_str(ok ? "captable: ok\n" : "captable: FAILED\n");
    cell_exit(ok ? 0 : 1);
}
