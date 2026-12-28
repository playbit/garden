/* The second loop of mailbox_discard, after FIFO drain and before
 * unheld endpoint pairs are freed. One thread owns all the tables. */
#include "bedrock/cap.c"
#include "bedrock/mem.h"
#include "bedrock/test/trial.h"

int bedrock_locked(void) {
    return 1;
}
_Noreturn void host_exit_group(int64_t code) {
    linux_exit_group(code);
}

enum { CATALOG, SPACE, PAGER, PEER, TABLE, ROWS };
enum { PAYERS = 2, TABLES = SYS_ASSET_TABLES_MAX, OBJECTS = SYS_ASSET_OBJECTS_MAX };
enum { DONE = 1, DETACH, REPAY, READ, SEND };
struct unbind {
    uint64_t phase, action;
    uint32_t work, bound, count, payer;
    uint32_t paid, queues, cursor, index;
    uint32_t made, holds, senders, nested;
};
_Static_assert(
    sizeof(struct unbind) == 64 && TABLES == 96 && OBJECTS == 60
        && OBJECT_OWNER_BEDROCK == UINT32_MAX && SYS_OBJ_MEMORY == 1 && SYS_OBJ_CHANNEL == 2
        && SYS_OBJ_SPACE == 3,
    "mailbox_unbind.g");
extern void     g_mailbox_unbind(struct unbind*, uint32_t);
typedef int64_t attempt(void);
extern int64_t  probe_abi(void*, void*, void*, attempt*);

struct effect {
    uint32_t kind, index, value, closed;
};

static struct fixture {
    struct object rows[ROWS];
    struct share  payer[PAYERS], parent;
    uint32_t      pending[TABLES], work, copy[OBJECTS];
    uint8_t       lists[sizeof bound_lists];
    struct effect effects[TABLES * (2 + OBJECTS)];
    uint32_t      used;
} state, initial, expected;

static void record(uint32_t kind, uint32_t index, uint32_t value, uint32_t closed) {
    if (state.used >= TABLES * (2 + OBJECTS))
        finish("too many unbind effects\n");
    state.effects[state.used++] = (struct effect){ kind, index, value, closed };
}

/* Space and catalog have outside holders. Capture a last SEND at
 * object_release, before peer delivery and final pair release. */
static void release_hold(uint32_t index, uint32_t rights) {
    uint32_t closed = object_release(index, rights);
    record(rights == SYS_RIGHT_SEND ? SEND : READ, index, rights, closed);
}

static __attribute__((noinline)) int64_t c_unbind(void) {
    while (state.work) {
        uint32_t bound = state.pending[--state.work];
        uint32_t payer;
        uint32_t count = object_unbind(bound, state.copy, &payer);
        record(DETACH, bound, count, 0);
        if (payer != OBJECT_OWNER_BEDROCK) {
            if (payer >= PAYERS)
                finish("bad fixture payer\n");
            share_repay(&state.payer[payer], count);
            record(REPAY, payer, count, 0);
        }
        for (uint32_t i = 0; i < count; i++)
            release_hold(state.copy[i], bound_rights(state.copy[i]));
    }
    return 1;
}

/* Supply one checked list header or one hold from the detached copy.
 * G never sees a pointer into Bedrock storage. */
static uint64_t choose(struct unbind* x) {
    uint32_t kind = 0;
    if (x->phase == 0 && x->work) {
        if (x->work > TABLES)
            return 0;
        uint32_t bound = state.pending[x->work - 1];
        if (!bound || bound > TABLES)
            return 0;
        x->bound = bound;
        x->count = bound_lists[bound - 1].count;
        x->payer = bound_lists[bound - 1].payer;
        if (x->payer != OBJECT_OWNER_BEDROCK) {
            if (x->payer >= PAYERS)
                return 0;
            x->paid = state.payer[x->payer].objects;
            x->queues = state.payer[x->payer].queues;
        }
    } else if (x->phase == 1) {
        if (x->cursor >= x->count || x->cursor >= OBJECTS)
            return 0;
        x->index = state.copy[x->cursor];
        if (x->index >= object_made || x->index >= ROWS)
            return 0;
        const struct object* o = &objects[x->index];
        kind = o->kind;
        x->holds = o->holds;
        x->senders = o->senders;
        x->nested = o->bound;
    }
    x->action = 0;
    g_mailbox_unbind(x, kind);
    return x->action;
}

static __attribute__((noinline)) int64_t shell_unbind(void) {
    locked();
    struct unbind x = { .work = state.work, .made = object_made };
    /* One detach per table, one release per hold, then DONE. */
    for (uint32_t i = 0; i <= TABLES * (1 + OBJECTS); i++) {
        switch (choose(&x)) {
            case DONE:
                if (state.work || x.phase)
                    finish("unfinished unbind\n");
                return 1;
            case DETACH:
            case REPAY:  {
                if (!x.bound || x.bound > TABLES || !x.count || x.count > OBJECTS || !state.work
                    || x.work != state.work - 1)
                    finish("bad detach\n");
                state.work = x.work;
                uint32_t list = x.bound - 1;
                memcpy(state.copy, bound_lists[list].object, x.count * sizeof state.copy[0]);
                bound_lists[list].count = 0;
                bound_lists[list].payer = OBJECT_OWNER_BEDROCK;
                record(DETACH, x.bound, x.count, 0);
                if (x.action == REPAY) {
                    if (x.payer >= PAYERS)
                        finish("bad repayment\n");
                    share_repay(&state.payer[x.payer], x.count);
                    if (state.payer[x.payer].objects != x.paid)
                        finish("wrong charge\n");
                    record(REPAY, x.payer, x.count, 0);
                }
                break;
            }
            case READ:
            case SEND:
                if (x.index >= object_made)
                    finish("bad release\n");
                release_hold(x.index, x.action == SEND ? SYS_RIGHT_SEND : SYS_RIGHT_READ);
                break;
            default: return -1;
        }
    }
    finish("unbind step bound\n");
}

static void setup(void) {
    memset(&state, 0, sizeof state);
    memset(bound_lists, 0, sizeof bound_lists);
    objects = state.rows;
    object_made = ROWS;
    objects[CATALOG] = (struct object){ .kind = SYS_OBJ_MEMORY, .holds = 1 };
    objects[SPACE] = (struct object){ .kind = SYS_OBJ_SPACE, .holds = 1 };
    objects[PAGER] = (struct object){ .kind = SYS_OBJ_CHANNEL, .peer = PEER, .depth = 1 };
    objects[PEER] = (struct object){
        .kind = SYS_OBJ_CHANNEL, .peer = PAGER, .holds = 1, .receivers = 1, .queue.reserved = true
    };
}

/* Reuse the Memory slot after saving its one-based list number,
 * just as release_memory does before freeing a blob table. */
static void bind_table(uint32_t payer, const uint32_t* ids, uint32_t n) {
    objects[TABLE].kind = SYS_OBJ_MEMORY;
    if (state.work >= TABLES || object_bind(TABLE, ids, n))
        finish("cannot bind fixture\n");
    if (payer != OBJECT_OWNER_BEDROCK) {
        if (payer >= PAYERS)
            finish("bad payer\n");
        state.payer[payer].parent = &state.parent;
        object_bound_adopt(TABLE, NULL, payer, &state.payer[payer]);
    }
    state.pending[state.work++] = objects[TABLE].bound;
    objects[TABLE] = (struct object){ 0 };
}

static void restore(void) {
    memcpy(&state, &initial, sizeof state);
    memcpy(bound_lists, state.lists, sizeof bound_lists);
}

static void check(void) {
    memcpy(state.lists, bound_lists, sizeof bound_lists);
    if (memcmp(&expected, &state, sizeof state))
        finish("wrong unbind state or order\n");
}

static void compare(void) {
    memcpy(state.lists, bound_lists, sizeof bound_lists);
    memcpy(&initial, &state, sizeof state);
    if (probe_abi(NULL, NULL, NULL, c_unbind) != 1)
        finish("C unbind failed\n");
    memcpy(state.lists, bound_lists, sizeof bound_lists);
    memcpy(&expected, &state, sizeof state);
    restore();
    if (probe_abi(NULL, NULL, NULL, shell_unbind) != 1)
        finish("G unbind failed\n");
    check();
}

static void directed(void) {
    setup();
    compare();
    bind_table(OBJECT_OWNER_BEDROCK, (uint32_t[]){ CATALOG }, 1);
    bind_table(0, (uint32_t[]){ SPACE, PAGER }, 2);
    compare();
    if (state.work || state.used != 6 || state.effects[0].index != 2
        || state.effects[1].kind != REPAY || state.effects[1].value != 2
        || state.effects[2].index != SPACE || state.effects[3].closed != ENDPOINT_NO_SENDERS
        || state.effects[4].index != 1 || state.effects[5].index != CATALOG || state.parent.below
        || state.payer[0].parent)
        finish("wrong paid and lent lists\n");

    /* Reuse the freed list. The other list stays with a live table. */
    setup();
    bind_table(1, (uint32_t[]){ PAGER, SPACE, PAGER }, 3);
    objects[TABLE].kind = SYS_OBJ_MEMORY;
    if (object_bind(TABLE, (uint32_t[]){ PAGER }, 1))
        finish("live table setup\n");
    compare();
    if (state.used != 5 || objects[PAGER].senders != 1 || object_bound(TABLE, 0) != PAGER
        || state.effects[state.used - 1].closed)
        finish("lost live pager\n");
    if (object_bind(TABLE, (uint32_t[]){ CATALOG }, 1))
        finish("extend live table\n");
    state.pending[state.work++] = objects[TABLE].bound;
    objects[TABLE] = (struct object){ 0 };
    bind_table(0, (uint32_t[]){ SPACE }, 1);
    if (state.pending[1] != 1)
        finish("list not reused\n");
    compare();
    if (objects[PAGER].senders || objects[SPACE].holds != 1 || objects[CATALOG].holds != 1)
        finish("incomplete release\n");
}

/* A bad header cannot pop or refund anything. */
static void refused(void) {
    memcpy(state.lists, bound_lists, sizeof bound_lists);
    memcpy(&expected, &state, sizeof state);
    if (shell_unbind() != -1)
        finish("accepted invalid list\n");
    check();
}

static void invalid(void) {
    setup();
    bind_table(0, (uint32_t[]){ SPACE }, 1);
    state.work = TABLES + 1;
    refused();
    state.work = 1;
    state.pending[0] = 0;
    refused();
    state.pending[0] = TABLES + 1;
    refused();
    state.pending[0] = 1;
    bound_lists[0].count = 0;
    refused();
    bound_lists[0].count = OBJECTS + 1;
    refused();
    bound_lists[0].count = 1;
    bound_lists[0].payer = PAYERS;
    refused();
    bound_lists[0].payer = 0;
    state.payer[0].queues = 1;
    refused();
    state.payer[0].queues = state.payer[0].objects = 0;
    refused();

    /* A broken hold stops at that entry, after the refund and first READ. */
    setup();
    bind_table(1, (uint32_t[]){ SPACE, PAGER }, 2);
    objects[PAGER].senders = 0;
    if (shell_unbind() != -1 || state.used != 3 || state.parent.below || objects[SPACE].holds != 1
        || objects[PAGER].holds != 1)
        finish("accepted missing SEND\n");
    setup();
    bind_table(OBJECT_OWNER_BEDROCK, (uint32_t[]){ CATALOG }, 1);
    bound_lists[0].object[0] = ROWS;
    if (shell_unbind() != -1 || state.used != 1)
        finish("accepted out-of-range object\n");
    setup();
    bind_table(OBJECT_OWNER_BEDROCK, (uint32_t[]){ CATALOG }, 1);
    objects[CATALOG].bound = 1;
    if (shell_unbind() != -1 || state.used != 1 || objects[CATALOG].holds != 2)
        finish("accepted nested table\n");
}

static __attribute__((noinline)) uint64_t sample(attempt* run) {
    restore();
    uint64_t start = ticks();
    int64_t  result = run();
    uint64_t elapsed = ticks() - start;
    if (result != 1)
        finish("batch refused\n");
    check();
    return elapsed;
}

static void batch(uint32_t n) {
    setup();
    static const uint32_t kinds[] = { CATALOG, SPACE, PAGER };
    uint32_t              ids[OBJECTS];
    for (uint32_t i = 0; i < n; i++)
        ids[i] = kinds[i % 3];
    for (uint32_t i = 0; i < TABLES; i++)
        bind_table(i % PAYERS, ids, n);
    compare();
    if (state.work || state.used != TABLES * (2 + n) || state.parent.below || state.payer[0].objects
        || state.payer[1].objects || objects[CATALOG].holds != 1 || objects[SPACE].holds != 1
        || objects[PAGER].holds || objects[PAGER].senders)
        finish("incomplete batch\n");
    print_str(BEDROCK_STDERR, n == 1 ? "single " : "full ");
    begin_samples(1);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = sample(i & 1 ? shell_unbind : c_unbind);
        uint64_t next = sample(i & 1 ? c_unbind : shell_unbind);
        print_pair(i, first, next);
    }
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    side_bytes = 24;
    directed();
    invalid();
    batch(1);
    batch(OBJECTS);
    finish("unbind comparison passed\n");
}
