/* CAP_CLONE up to and including cell_cap_reserve(c, 1). Nothing
 * installs the grant. There is no running cell or concurrent writer. */
#include "bedrock/cap.c"
#include "bedrock/cell.c"
#include "bedrock/test/trial.h"
#include "bedrock/test/lookup.h"
#include "bedrock/test/clone_check.h"

static struct fixture {
    struct bedrock_slot cells[2]; /* caller 1 charges slot 0 */
    struct share        parent;
    struct object       object;
    struct sys_slot     request;
    struct cap          slots[SYS_CAP_SLOTS];
    struct receiver     records[CAP_RECORDS_MAX];
} state, expected;
struct bedrock_slot* bedrock_chunks[BEDROCK_CHUNKS_MAX] = { state.cells };
uint32_t             bedrock_cell_count = 2;

_Noreturn void bedrock_die(const char* msg) {
    print_str(BEDROCK_STDERR, msg);
    finish("\n");
}

int bedrock_locked(void) {
    return 1; /* one thread owns all fixture state */
}

/* No VM, ring or stack aliases. Fail if a check tries to reclaim one. */
int64_t task_unmap(int pidfd, uint64_t va, uint64_t size) {
    (void)pidfd;
    (void)va;
    (void)size;
    finish("unexpected stack eviction\n");
}

static bool     available;
static uint64_t asks;

int room_has(uint64_t bytes, enum room_use use) {
    if (bytes != CAP_STEP_BYTES || use != ROOM_TABLE)
        finish("wrong room request\n");
    asks++;
    return available;
}

enum action {
    READY = 0,
    ASK_SHARE = 1,
    ASK_ROOM = 2,
    GROW = 3,
    INDEX_FULL = -1,
    SHARE_FULL = -2,
    ROOM_FULL = -3,
};
extern int64_t g_clone_reserve(uint32_t free, uint32_t top, int64_t share, int64_t room);

/* The share check can reclaim aliases and a room probe can recount.
 * Ask only on demand. Each answer is obtained at most once. */
static int64_t shell_reserve(struct cell* c) {
    struct cap_table* t = &c->caps;
    int64_t           action = g_clone_reserve(t->free, t->top, -1, -1);
    if (action == READY && t->free)
        return 0;
    if (action == INDEX_FULL) {
        cap_tables.index++;
        return SYS_E_FULL;
    }
    if (action != ASK_SHARE)
        finish("invalid reservation action\n");
    struct share* share = cell_share(c);
    bool          fits = cell_share_fits(share, share_limit(share), CAP_STEP_BYTES);
    action = g_clone_reserve(t->free, t->top, fits, -1);
    if (action == SHARE_FULL) {
        cap_tables.share++;
        return SYS_E_FULL;
    }
    if (!fits || action != ASK_ROOM)
        finish("invalid share action\n");
    int room = room_has(CAP_STEP_BYTES, ROOM_TABLE);
    action = g_clone_reserve(t->free, t->top, fits, room);
    if (action == ROOM_FULL) {
        cap_tables.room++;
        return SYS_E_FULL;
    }
    if (!room || action != GROW || cap_table_grow(t) != 0 || !t->free)
        finish("invalid growth action\n");
    share_add(share, SHARE_CAP_BYTES, CAP_STEP_BYTES);
    if (t->top > cap_tables.top)
        cap_tables.top = t->top;
    return 0;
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

static int64_t shell_attempt(struct cell* c, const struct sys_slot* s, struct grant* out) {
    struct grant g;
    int64_t      r = shell_check(&c->caps, s, &g);
    if (!r)
        r = shell_reserve(c);
    if (!r)
        *out = g;
    return r;
}

/* Available bytes in the payer and its parent. Even the last step
 * must fit exactly, with room asked only after both shares agree. */
struct sample {
    uint32_t top, free;
    uint64_t payer, parent;
    bool     room;
    int      expected;
};
enum { STALE = 4, DENIED = 5 };
static const struct sample cases[] = {
    { CAP_STEP, 1, 0, 0, false, READY },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, false, ROOM_FULL },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, GROW },
    { CAP_STEP, CAP_STEP - 2, 0, 0, false, READY },
    { CAP_STEP, 0, CAP_STEP_BYTES - 1, CAP_STEP_BYTES, true, SHARE_FULL },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES - 1, true, SHARE_FULL },
    { SYS_CAP_SLOTS, 0, 0, 0, false, INDEX_FULL },
    { SYS_CAP_SLOTS, 1, 0, 0, false, READY },
    { SYS_CAP_SLOTS - CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, GROW },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, STALE },
    { CAP_STEP, 0, CAP_STEP_BYTES, CAP_STEP_BYTES, true, DENIED },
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
    objects = &state.object;
    object_made = 1;
    state.object.kind = SYS_OBJ_SPACE;
    state.object.holds = t->top - 1 - t->free;
    state.request = (struct sys_slot){
        .op = SYS_OP_CAP_CLONE, .a = SYS_HANDLE(1ULL, 1), .b = SYS_RIGHT_SNAPSHOT
    };
    if (x->expected == STALE)
        state.request.a = SYS_HANDLE(2ULL, 1);
    if (x->expected == DENIED)
        state.request.b |= 1ULL << 63;

    struct share* payer = &state.cells[0].cell.share;
    payer->limit = 8;
    payer->cap_bytes = cap_table_bytes(t);
    payer->bytes = share_limit(payer) - payer->cap_bytes - x->payer;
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

static void compare(const struct sample* x, attempt* run) {
    prepare(x);
    if (x->expected == GROW)
        expect_growth();
    int64_t result =
        x->expected == STALE    ? SYS_E_INVALID
        : x->expected == DENIED ? SYS_E_RIGHTS
        : x->expected < 0
            ? SYS_E_FULL
            : 0;
    struct grant grant = { 0 };
    int64_t      got = probe_abi(&state.cells[1].cell, &state.request, &grant, run);
    if (got != result || grant.source != (result ? NULL : &state.slots[1])
        || grant.kind != (result ? 0 : SYS_OBJ_SPACE)
        || grant.rights != (result ? 0 : SYS_RIGHT_SNAPSHOT))
        finish("wrong reservation result or source\n");
    verify(x, 1);
    /* Reserving again before any give must neither consume the new
     * head nor charge a second step. Both shares are now full. */
    if (x->expected == GROW) {
        if (probe_abi(&state.cells[1].cell, &state.request, &grant, run) != 0)
            finish("new slots not reusable\n");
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
    int64_t          result = x->expected == ROOM_FULL ? SYS_E_FULL : 0;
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

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    /* Exercise the initial decision at every made table size. */
    for (uint32_t top = CAP_STEP; top <= SYS_CAP_SLOTS; top += CAP_STEP) {
        if (g_clone_reserve(0, top, -1, -1) != (top == SYS_CAP_SLOTS ? INDEX_FULL : ASK_SHARE)
            || g_clone_reserve(1, top, -1, -1) != READY)
            finish("wrong reservation boundary\n");
    }
    for (uint32_t i = 0; i < sizeof cases / sizeof cases[0]; i++) {
        compare(&cases[i], c_attempt);
        compare(&cases[i], shell_attempt);
    }
    const char* names[] = { "free", "room", "grow" };
    for (uint32_t j = 0; j < 3; j++) {
        const struct sample* x = &cases[j];
        uint32_t             n = j == 2 ? 16384 : 1048576;
        print_str(BEDROCK_STDERR, names[j]);
        print_str(BEDROCK_STDERR, " ");
        begin_samples(n);
        for (uint32_t i = 0; i < 10; i++) {
            uint64_t first = measure(x, i & 1 ? shell_attempt : c_attempt, n);
            uint64_t next = measure(x, i & 1 ? c_attempt : shell_attempt, n);
            print_pair(i, first, next);
        }
    }
    finish("reserve comparison passed\n");
}
