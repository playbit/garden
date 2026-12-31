/* CAP_CLONE and the table part of CAP_DROP. There is no running cell or concurrent writer. */
#include "bedrock/cap.c"
#include "bedrock/cell.c"
#include "bedrock/mailbox.c"
#include "bedrock/test/trial.h"
#include "bedrock/test/lookup.h"
#include "bedrock/test/clone_check.h"

static struct fixture {
    struct bedrock_slot cells[2]; /* caller 1 charges slot 0 */
    struct share        parent;
    struct object       rows[2];
    struct sys_slot     request;
    uint32_t            closed;
    struct cap          slots[SYS_CAP_SLOTS];
    struct receiver     records[CAP_RECORDS_MAX];
} state, expected;
struct bedrock_slot* bedrock_chunks[BEDROCK_CHUNKS_MAX] = { state.cells };
uint32_t             bedrock_cell_count = 2;

#include "bedrock/test/install.h"

static bool     available;
static uint64_t asks;

int room_has(uint64_t bytes, enum room_use use) {
    if (bytes != CAP_STEP_BYTES || use != ROOM_TABLE)
        finish("wrong room request\n");
    asks++;
    return available;
}

typedef int64_t attempt(struct cell*, const struct sys_slot*, struct grant*);
extern int64_t  probe_abi(struct cell*, const struct sys_slot*, struct grant*, attempt*);

static int64_t c_attempt(struct cell* c, const struct sys_slot* s, struct grant* out) {
    struct grant g;
    int64_t      r = c_check(&c->caps, s, &g);
    if (!r)
        r = cell_cap_reserve(c, 1);
    if (!r)
        *out = g;
    return r;
}

/* op_cap_clone asks about the Space object only after any table
 * growth has been charged. Refusal leaves that growth in place. */
static int64_t c_admit(struct cell* c, const struct sys_slot* s, struct grant* out) {
    struct grant g;
    int64_t      r = c_attempt(c, s, &g);
    if (r)
        return r;
    if (g.kind == SYS_OBJ_SPACE && !share_room(cell_share(c), 1))
        return SYS_E_FULL;
    *out = g;
    return 0;
}

#include "bedrock/test/drop.h"

/* This comparison ends at the close mask, before mailbox work. */
static int64_t c_drop(struct cell* c, const struct sys_slot* s, struct grant* unused) {
    (void)unused;
    uint32_t object;
    return c_retire(c, s, &object, &state.closed);
}

static int64_t shell_drop(struct cell* c, const struct sys_slot* s, struct grant* unused) {
    (void)unused;
    uint32_t object;
    return shell_retire(c, s, &object, &state.closed);
}

/* Available bytes in the payer and its parent. Even the last step
 * must fit exactly, with room asked only after both shares agree. */
struct sample {
    uint32_t top, free;
    uint64_t payer, parent;
    bool     room;
    int      expected; /* reservation */
    enum { RESERVE, ADMIT, SHORT, BUSY, MEMORY, SPACE_READ, SEND, RECV, BOTH } admission;
};
enum { STALE = 4, DENIED = 5, FLAGS = 6 };
static const struct sample cases[] = {
    { CAP_STEP, 1, 0, 0, false, READY, RESERVE },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, false, ROOM_FULL, RESERVE },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, GROW, RESERVE },
    { CAP_STEP, CAP_STEP - 2, 0, 0, false, READY, RESERVE },
    { CAP_STEP, 0, CAP_STEP_BYTES - 1, CAP_STEP_BYTES, true, SHARE_FULL, RESERVE },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES - 1, true, SHARE_FULL, RESERVE },
    { SYS_CAP_SLOTS, 0, 0, 0, false, INDEX_FULL, RESERVE },
    { SYS_CAP_SLOTS, 1, 0, 0, false, READY, RESERVE },
    { SYS_CAP_SLOTS - CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, GROW, RESERVE },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, STALE, RESERVE },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, DENIED, RESERVE },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, FLAGS, RESERVE },
};

static void prepare(const struct sample* x) {
    memset(&state, 0, sizeof state);
    struct cell* c = &state.cells[1].cell;
    c->index = 1;
    c->charged = 0;
    struct cap_table* t = &c->caps;
    t->top = x->top;
    t->slots = state.slots;
    t->records = state.records;
    t->next_generation = t->top;
    t->free = x->free;
    t->free_first = x->free ? t->top - t->free : 0;
    for (uint32_t i = t->top - t->free; i + 1 < t->top; i++)
        t->slots[i].object = i + 1;
    for (uint32_t i = 1; i < t->top - t->free; i++) {
        t->slots[i].object = 1;
        t->slots[i].generation = i;
        t->slots[i].rights = SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE;
    }
    for (uint32_t i = 0; i < t->top - 1; i++)
        t->records[i].next = i == t->top - 2 ? NULL : &t->records[i + 1];
    t->receiver_free = t->records;
    if (t->top < SYS_CAP_SLOTS) {
        memset(&t->slots[t->top], 0xa5, CAP_STEP * sizeof(struct cap));
        memset(&t->records[t->top - 1], 0xa5, CAP_STEP * sizeof(struct receiver));
    }
    objects = state.rows;
    object_made = 2;
    state.rows[1].kind = x->admission == MEMORY ? SYS_OBJ_MEMORY : SYS_OBJ_SPACE;
    state.rows[1].holds = t->top - 1 - t->free;
    state.request = (struct sys_slot){
        .op = SYS_OP_CAP_CLONE, .a = SYS_HANDLE(1ULL, 1), .b = SYS_RIGHT_SNAPSHOT
    };
    if (x->admission == MEMORY || x->admission == SPACE_READ)
        state.request.b = SYS_RIGHT_READ;
    if (x->admission == SEND || x->admission == RECV || x->admission == BOTH) {
        state.rows[1].kind = SYS_OBJ_CHANNEL;
        state.rows[1].senders = state.rows[1].receivers = 1;
        state.request.b =
            x->admission == SEND ? SYS_RIGHT_SEND
            : x->admission == RECV
                ? SYS_RIGHT_RECV
                : SYS_RIGHT_SEND | SYS_RIGHT_RECV;
        t->slots[1].rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DUPLICATE;
        endpoint_enter(t, &t->slots[1], c->index);
    }
    if (t->top == SYS_CAP_SLOTS)
        t->next_generation = SYS_HANDLE_GENERATION_MAX;
    if (x->expected == FLAGS)
        state.request.flags = 1;
    if (x->expected == STALE)
        state.request.a = SYS_HANDLE(2ULL, 1);
    if (x->expected == DENIED)
        state.request.b |= 1ULL << 63;

    struct share* payer = &state.cells[0].cell.share;
    payer->limit = 8;
    payer->objects = 3;
    payer->cap_bytes = cap_table_bytes(t);
    if (x->admission == BUSY) {
        c->in_task = true;
        c->stack_pages = 1;
        payer->stack_pages = 1;
    }
    payer->bytes = share_limit(payer) - share_held(payer) - x->payer;
    payer->parent = &state.parent;
    state.parent.limit = 16;
    state.parent.below = share_held(payer);
    state.parent.bytes = share_limit(&state.parent) - state.parent.below - x->parent;
    memset(&cap_tables, 0, sizeof cap_tables);
    cap_tables.top = t->top;
    available = x->room;
    asks = 0;
    memcpy(&expected, &state, sizeof state);
}

/* Predict the new chains in ascending order. Pointers in the expected
 * bytes refer to the original storage, including the old record list. */
static void expect_growth(void) {
    struct cap_table* t = &expected.cells[1].cell.caps;
    uint32_t          first = t->top;
    t->top += CAP_STEP;
    t->free = CAP_STEP;
    t->free_first = first;
    memset(&expected.slots[first], 0, CAP_STEP * sizeof(struct cap));
    memset(&expected.records[first - 1], 0, CAP_STEP * sizeof(struct receiver));
    for (uint32_t i = first; i < t->top; i++) {
        bool last = i == t->top - 1;
        expected.slots[i].object = last ? 0 : i + 1;
        expected.records[i - 1].next = last ? t->receiver_free : &state.records[i];
    }
    t->receiver_free = &state.records[first - 1];
    expected.cells[0].cell.share.cap_bytes += CAP_STEP_BYTES;
    expected.parent.below += CAP_STEP_BYTES;
}

static void verify(const struct sample* x, uint64_t count) {
    if (asks != (x->expected == GROW || x->expected == ROOM_FULL ? count : 0)
        || cap_tables.top != expected.cells[1].cell.caps.top
        || cap_tables.index != (x->expected == INDEX_FULL ? count : 0)
        || cap_tables.share != (x->expected == SHARE_FULL ? count : 0)
        || cap_tables.room != (x->expected == ROOM_FULL ? count : 0)
        || memcmp(&state, &expected, sizeof state))
        finish("wrong reservation state or probes\n");
}

static int64_t outcome(const struct sample* x) {
    if (x->expected == STALE || x->expected == FLAGS)
        return SYS_E_INVALID;
    if (x->expected == DENIED)
        return SYS_E_RIGHTS;
    if (x->expected < 0 || x->admission == SHORT || x->admission == BUSY)
        return SYS_E_FULL;
    return 0;
}

static void compare(const struct sample* x, attempt* run) {
    prepare(x);
    if (x->expected == GROW)
        expect_growth();
    int64_t result = outcome(x);
    /* Retry after growth, including after a late refusal. Neither
     * attempt may consume the new head or charge a second step. */
    for (int i = 0; i < (x->expected == GROW ? 2 : 1); i++) {
        /* A refusal must leave even a previously populated output alone. */
        struct grant grant = { &state.slots[0], UINT32_MAX, UINT32_MAX };
        int64_t      got = probe_abi(&state.cells[1].cell, &state.request, &grant, run);
        if (got != result || grant.source != (result ? &state.slots[0] : &state.slots[1])
            || grant.kind != (result ? UINT32_MAX : expected.rows[1].kind)
            || grant.rights != (result ? UINT32_MAX : expected.request.b))
            finish("wrong clone result or source\n");
        verify(x, 1);
    }
}

/* Same indirect call site for C and G. Reset only the fields changed
 * by growth. The next step overwrites all its slots and records. */
__attribute__((noinline)) static uint64_t measure(
    const struct sample* x, attempt* run, uint32_t n) {
    prepare(x);
    bool grow = x->expected == GROW;
    if (grow)
        expect_growth();
    struct cell*     c = &state.cells[1].cell;
    struct share*    payer = &state.cells[0].cell.share;
    struct cap_table initial = c->caps;
    uint64_t         below = state.parent.below;
    uint64_t         bytes = payer->cap_bytes;
    int64_t          result = outcome(x);
    struct grant     grant;
    uint32_t         matches = 0;
    uint64_t         start = ticks();
    for (uint32_t i = 0; i < n; i++) {
        if (grow) {
            c->caps = initial;
            payer->cap_bytes = bytes;
            state.parent.below = below;
        }
        matches += run(c, &state.request, &grant) == result;
    }
    uint64_t elapsed = ticks() - start;
    if (matches != n)
        finish("wrong timed reservation result\n");
    verify(x, n);
    return elapsed;
}

static void timings(const char* name, const struct sample* x, attempt* reference, attempt* shell) {
    uint32_t n = x->expected == GROW ? 16384 : 1048576;
    print_str(BEDROCK_STDERR, name);
    print_str(BEDROCK_STDERR, " ");
    begin_samples(n);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = measure(x, i & 1 ? shell : reference, n);
        uint64_t next = measure(x, i & 1 ? reference : shell, n);
        print_pair(i, first, next);
    }
}

/* Predict a clone independently of either implementation. Pointers
 * embedded in expected still point to the original fixture. */
static uint64_t expect_install(void) {
    struct cap_table* t = &expected.cells[1].cell.caps;
    uint32_t          i = t->free_first;
    struct cap*       k = &expected.slots[i];
    t->free_first = k->object;
    t->free--;
    k->generation = t->next_generation;
    if (++t->next_generation > SYS_HANDLE_GENERATION_MAX)
        t->next_generation = 1;
    k->object = expected.slots[1].object;
    k->rights = (uint32_t)expected.request.b;
    struct object* o = &expected.rows[k->object];
    o->holds++;
    if (o->kind == SYS_OBJ_SPACE) {
        o->snapshot_holds += (k->rights & SYS_RIGHT_SNAPSHOT) != 0;
        k->charged = true;
        expected.cells[0].cell.share.objects++;
        expected.parent.below += objects_charge(1);
    } else if (o->kind == SYS_OBJ_CHANNEL) {
        o->senders += (k->rights & SYS_RIGHT_SEND) != 0;
        if (k->rights & SYS_RIGHT_RECV) {
            o->receivers++;
            k->receiver = expected.slots[1].receiver;
            expected.records[k->receiver - 1].recv_held++;
        }
    }
    return SYS_HANDLE(k->generation, (uint64_t)i);
}

/* Only one endpoint and one receiver record in this fixture. */
static void expect_drop(uint32_t index) {
    struct cell*      c = &expected.cells[1].cell;
    struct cap_table* t = &c->caps;
    struct cap*       k = &expected.slots[index];
    struct object*    o = &expected.rows[k->object];
    expected.closed = 0;
    if (k->dormant) {
        c->loans--;
        if (o->kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_RECV))
            o->dormant_receivers--;
    }
    if (k->charged) {
        struct share* payer = &expected.cells[0].cell.share;
        payer->objects--;
        expected.parent.below -= objects_charge(1);
        if (!expected.parent.below)
            payer->parent = NULL;
    }
    o->holds--;
    if (o->kind == SYS_OBJ_SPACE && (k->rights & SYS_RIGHT_SNAPSHOT))
        o->snapshot_holds--;
    if ((o->kind == SYS_OBJ_SPACE || o->kind == SYS_OBJ_MEMORY) && (k->rights & SYS_RIGHT_WRITE))
        o->writers--;
    if (o->kind == SYS_OBJ_CHANNEL) {
        if ((k->rights & SYS_RIGHT_SEND) && !--o->senders)
            expected.closed |= ENDPOINT_NO_SENDERS;
        if ((k->rights & SYS_RIGHT_RECV) && !--o->receivers)
            expected.closed |= ENDPOINT_NO_RECEIVERS;
        if (k->receiver) {
            struct receiver* r = &expected.records[k->receiver - 1];
            if (r->pull_handle == SYS_HANDLE(k->generation, (uint64_t)index)) {
                r->pull_handle = 0;
                r->credit = 0;
            }
            if (!--r->recv_held) {
                memset(r, 0, sizeof *r);
                r->next = t->receiver_free;
                t->receiver_free = &state.records[k->receiver - 1];
                t->records_first = 0;
                o->recv_first = NULL;
                o->recv_count = 0;
            }
        }
    }
    memset(k, 0, sizeof *k);
    k->object = t->free_first;
    t->free_first = index;
    t->free++;
}

static void check_drop(
    const struct sample* x, attempt* run, struct sys_slot request, int64_t result) {
    if (result == 0)
        expect_drop((uint32_t)SYS_HANDLE_INDEX(request.a));
    struct sys_slot s = request;
    struct cell*    c = &state.cells[1].cell;
    if (probe_abi(c, &s, NULL, run) != result || memcmp(&s, &request, sizeof s))
        finish("wrong drop result or request\n");
    verify(x, 1);
}

/* Return the exact charge needed to repeat the clone. Check the stale
 * handle both on a free slot and after the same index is occupied. */
static void reuse(const struct sample* x, attempt* install, attempt* drop, uint64_t handle) {
    struct sys_slot request = { .op = SYS_OP_CAP_DROP, .a = handle };
    check_drop(x, drop, request, 0);
    check_drop(x, drop, request, SYS_E_INVALID);
    uint64_t     next = expect_install();
    struct grant grant;
    if (SYS_HANDLE_INDEX(next) != SYS_HANDLE_INDEX(handle) || next == handle
        || probe_abi(&state.cells[1].cell, &state.request, &grant, install) != (int64_t)next)
        finish("failed to reuse dropped slot\n");
    verify(x, 1);
    check_drop(x, drop, request, SYS_E_INVALID);
}

static void last_drop(attempt* run) {
    const struct sample x = { CAP_STEP, CAP_STEP - 2, 0, 0, false, READY, ADMIT };
    struct sys_slot     s = { .op = SYS_OP_CAP_DROP, .a = SYS_HANDLE(1ULL, 1) };
    prepare(&x);
    struct cap*    k = &state.slots[1];
    struct object* o = &state.rows[1];
    struct share*  payer = &state.cells[0].cell.share;
    /* The final charge also releases the payer's parent link. */
    payer->objects = 1;
    payer->bytes = 0;
    state.parent.below = objects_charge(1);
    k->charged = true;
    k->dormant = true;
    state.cells[1].cell.loans = 1;
    memcpy(&expected, &state, sizeof state);
    state.closed = expected.closed = UINT32_MAX;
    s.flags = 1;
    check_drop(&x, run, s, SYS_E_INVALID);
    s.flags = 0;
    s.f = 1;
    check_drop(&x, run, s, SYS_E_INVALID);
    s.f = 0;
    s.a |= 1ULL << 63;
    check_drop(&x, run, s, SYS_E_INVALID);
    s.a = SYS_HANDLE(1ULL, 1);
    check_drop(&x, run, s, 0);

    /* Uncharged Space and Memory writers owe no object refund. */
    const uint32_t kinds[] = { SYS_OBJ_SPACE, SYS_OBJ_MEMORY };
    for (uint32_t i = 0; i < 2; i++) {
        prepare(&x);
        o->kind = kinds[i];
        o->writers = 1;
        k->rights = SYS_RIGHT_WRITE;
        memcpy(&expected, &state, sizeof state);
        check_drop(&x, run, s, 0);
    }
    const struct sample channel = { CAP_STEP, CAP_STEP - 2, 0, 0, false, READY, BOTH };
    for (uint32_t i = 0; i < 3; i++) {
        prepare(&channel);
        /* Another SEND or RECV in transit, then neither. */
        o->senders += i == 0;
        o->receivers += i == 1;
        o->holds += i != 2;
        state.records[0].credit = 1;
        state.records[0].pull_handle = s.a;
        memcpy(&expected, &state, sizeof state);
        check_drop(&channel, run, s, 0);
    }
    prepare(&channel);
    struct cell* c = &state.cells[1].cell;
    endpoint_leave(&c->caps, k);
    k->dormant = true;
    c->loans = 1;
    o->dormant_receivers = 1;
    memcpy(&expected, &state, sizeof state);
    check_drop(&channel, run, s, 0);
}

static void installed(const struct sample* x, attempt* run, attempt* drop) {
    prepare(x);
    if (x->expected == GROW)
        expect_growth();
    int64_t result = outcome(x);
    if (!result)
        result = (int64_t)expect_install();
    struct grant grant;
    struct cell* c = &state.cells[1].cell;
    if (probe_abi(c, &state.request, &grant, run) != result)
        finish("wrong installed handle or refusal\n");
    verify(x, 1);
    if (result > 0) {
        uint64_t h = (uint64_t)result;
        if (cap_lookup(&c->caps, h, state.rows[1].kind) != &state.slots[SYS_HANDLE_INDEX(h)]
            || cap_lookup(&c->caps, h ^ (1ULL << SYS_HANDLE_INDEX_BITS), 0))
            finish("installed handle lookup\n");
        reuse(x, run, drop, h);
    }
}

/* A nonsequential free list. Two charges exhaust both budgets, so the
 * third head must stay free. The second handle uses generation one. */
static void wrap_and_fill(attempt* run) {
    uint64_t            room = objects_charge(2);
    const struct sample x = { CAP_STEP, 3, room, room, false, READY, ADMIT };
    prepare(&x);
    struct cell* c = &state.cells[1].cell;
    c->caps.next_generation = SYS_HANDLE_GENERATION_MAX;
    c->caps.free_first = CAP_STEP - 1;
    state.slots[CAP_STEP - 1].object = CAP_STEP - 3;
    state.slots[CAP_STEP - 2].object = 0;
    memcpy(&expected, &state, sizeof state);
    for (uint32_t i = 0; i < 3; i++) {
        struct grant grant;
        int64_t      want = i == 2 ? SYS_E_FULL : (int64_t)expect_install();
        if (probe_abi(c, &state.request, &grant, run) != want)
            finish("wrong clone across generation wrap\n");
        verify(&x, 1);
    }
}

/* Fill the same free list once per runner. All clones accumulate,
 * including every charge. Fixture setup and prediction are untimed. */
__attribute__((noinline)) static uint64_t fill_slots(const struct sample* x, attempt* run) {
    prepare(x);
    for (uint32_t i = 0; i < x->free; i++)
        (void)expect_install();
    struct grant grant;
    uint32_t     matches = 0;
    uint64_t     start = ticks();
    for (uint32_t i = 0; i < x->free; i++) {
        uint64_t want = SYS_HANDLE((uint64_t)x->top + i, (uint64_t)x->top - x->free + i);
        matches += (uint64_t)run(&state.cells[1].cell, &state.request, &grant) == want;
    }
    uint64_t elapsed = ticks() - start;
    if (matches != x->free)
        finish("wrong handle sequence\n");
    verify(x, 1);
    return elapsed;
}

/* Both runners start with the same full table predicted above. Drop
 * all clones in index order, leaving the source and a reversed list. */
__attribute__((noinline)) static uint64_t drain_slots(const struct sample* x, attempt* run) {
    prepare(x);
    for (uint32_t i = 0; i < x->free; i++)
        (void)expect_install();
    memcpy(&state, &expected, sizeof state);
    for (uint32_t i = 0; i < x->free; i++)
        expect_drop(x->top - x->free + i);
    struct sys_slot request = { .op = SYS_OP_CAP_DROP };
    uint32_t        matches = 0;
    uint64_t        start = ticks();
    for (uint32_t i = 0; i < x->free; i++) {
        request.a = SYS_HANDLE((uint64_t)x->top + i, (uint64_t)x->top - x->free + i);
        matches += run(&state.cells[1].cell, &request, NULL) == 0;
    }
    uint64_t elapsed = ticks() - start;
    if (matches != x->free)
        finish("wrong drop sequence\n");
    verify(x, 1);
    return elapsed;
}

static void batch_timings(
    const char*          name,
    const struct sample* x,
    uint64_t (*batch)(const struct sample*, attempt*),
    attempt* reference,
    attempt* shell) {
    print_str(BEDROCK_STDERR, name);
    print_str(BEDROCK_STDERR, " ");
    begin_samples(x->free);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = batch(x, i & 1 ? shell : reference);
        uint64_t next = batch(x, i & 1 ? reference : shell);
        print_pair(i, first, next);
    }
}

static void installation(void) {
    uint64_t            cost = objects_charge(1);
    const struct sample tests[] = {
        { SYS_CAP_SLOTS, 1, cost, cost, false, READY, ADMIT },
        { CAP_STEP, 1, cost, cost, false, READY, SPACE_READ },
        { CAP_STEP, CAP_STEP - 2, 0, 0, false, READY, SEND },
        { CAP_STEP, CAP_STEP - 2, 0, 0, false, READY, RECV },
        { CAP_STEP, CAP_STEP - 2, 0, 0, false, READY, BOTH },
    };
    for (uint32_t i = 0; i < sizeof tests / sizeof tests[0]; i++) {
        installed(&tests[i], c_install, c_drop);
        installed(&tests[i], shell_install, shell_drop);
    }
    wrap_and_fill(c_install);
    wrap_and_fill(shell_install);
    /* A broken host invariant must never publish a partial result,
     * even when a checked increment fails after earlier writes. */
    struct install bad = {
        .generation = 1, .free = 1, .first = 2, .kind = SYS_OBJ_SPACE, .objects = UINT32_MAX
    };
    g_clone_install(&bad, 1, SYS_RIGHT_READ);
    if (bad.handle || bad.holds != 1 || bad.objects != UINT32_MAX)
        finish("overflow published a clone\n");
    enum { TOP = 32768, N = TOP - 2 };
    const struct sample space = { TOP, N, N * cost, N * cost, false, READY, ADMIT };
    const struct sample memory = { TOP, N, 0, 0, false, READY, MEMORY };
    batch_timings("snapshot", &space, fill_slots, c_install, shell_install);
    batch_timings("memory", &memory, fill_slots, c_install, shell_install);
    batch_timings("drop_snapshot", &space, drain_slots, c_drop, shell_drop);
    batch_timings("drop_memory", &memory, drain_slots, c_drop, shell_drop);
}

static void admission(void) {
    uint64_t            cost = objects_charge(1);
    uint64_t            both = CAP_STEP_BYTES + cost;
    const struct sample tests[] = {
        { CAP_STEP, 1, cost, cost, false, READY, ADMIT },
        { CAP_STEP, 1, cost - 1, cost, false, READY, SHORT },
        { CAP_STEP, 0, both, both - 1, true, GROW, SHORT },
        { CAP_STEP, 1, cost, cost - 1, false, READY, SHORT },
        { CAP_STEP, 1, cost - 1, cost, false, READY, BUSY },
        { CAP_STEP, 0, both, both, true, GROW, ADMIT },
        { CAP_STEP, 0, both - 1, both, true, GROW, SHORT },
        { CAP_STEP, 1, 0, 0, false, READY, MEMORY },
        { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, GROW, MEMORY },
    };
    for (uint32_t i = 0; i < sizeof tests / sizeof tests[0]; i++) {
        compare(&tests[i], c_admit);
        compare(&tests[i], shell_admit);
        installed(&tests[i], c_install, c_drop);
        installed(&tests[i], shell_install, shell_drop);
    }
    if (g_clone_admit(SYS_OBJ_MEMORY, 0, 0, 0) != 0
        || g_clone_admit(SYS_OBJ_SPACE, 0, 0, 0) != ASK_BUDGET
        || g_clone_admit(SYS_OBJ_SPACE, cost, cost - 1, 1) != ASK_RECLAIM
        || g_clone_admit(SYS_OBJ_SPACE, cost, cost, 1) != 0
        || g_clone_admit(SYS_OBJ_SPACE, cost, UINT64_MAX, 0) != 0
        || g_clone_admit(SYS_OBJ_SPACE, UINT64_MAX, cost, 0) != SYS_E_FULL)
        finish("wrong admission boundary\n");
    timings("admit", &tests[0], c_admit, shell_admit);
    timings("short", &tests[1], c_admit, shell_admit);
    timings("grown_short", &tests[2], c_admit, shell_admit);
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    side_bytes = 24; /* include the cost of rows indexed by object */
    /* Exercise the initial decision at every made table size. */
    for (uint32_t top = CAP_STEP; top <= SYS_CAP_SLOTS; top += CAP_STEP) {
        if (g_clone_reserve(0, top, -1, -1) != (top == SYS_CAP_SLOTS ? INDEX_FULL : ASK_SHARE)
            || g_clone_reserve(1, top, -1, -1) != READY)
            finish("wrong reservation boundary\n");
    }
    for (uint32_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        compare(&cases[i], c_attempt);
        compare(&cases[i], shell_attempt);
        if (cases[i].expected != READY && cases[i].expected != GROW) {
            compare(&cases[i], c_admit);
            compare(&cases[i], shell_admit);
            installed(&cases[i], c_install, c_drop);
            installed(&cases[i], shell_install, shell_drop);
        }
    }
    timings("free", &cases[0], c_attempt, shell_attempt);
    timings("room", &cases[1], c_attempt, shell_attempt);
    timings("grow", &cases[2], c_attempt, shell_attempt);
    admission();
    last_drop(c_drop);
    last_drop(shell_drop);
    struct drop bad = {
        .generation = 1, .kind = SYS_OBJ_SPACE, .holds = 1, .objects = 2, .charged = 1
    };
    g_cap_drop(&bad, 1, SYS_RIGHT_SNAPSHOT, 0);
    if (bad.retired || bad.holds || bad.snapshots)
        finish("snapshot underflow published a drop\n");
    struct drop queues = {
        .generation = 1, .kind = SYS_OBJ_SPACE, .holds = 1, .objects = 2, .charged = 1
    };
    g_cap_drop(&queues, 1, SYS_RIGHT_READ, 2);
    if (queues.retired || queues.objects != 2)
        finish("drop spent a queue charge\n");
    installation();
    finish("reserve comparison passed\n");
}
