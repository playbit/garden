/* The mailbox_discard worklists, separately and together. One thread
 * owns the tables. No running cell or live queue. */
#include "bedrock/cap.c"
#include "bedrock/cell.c"
#include "bedrock/mailbox.c"
#include "bedrock/test/trial.h"
#include "bedrock/test/lookup.h"
#include "bedrock/test/clone_check.h"
#include "bedrock/test/install.h"
#include "bedrock/test/drop.h"

/* One step of slots is backed. Never let a growth probe succeed. */
int room_has(uint64_t bytes, enum room_use use) {
    (void)bytes;
    (void)use;
    finish("unexpected table growth\n");
}

enum {
    STREAM_LIMIT = 64,
    ENDPOINTS = 512,
    ROWS = 2 + 2 * ENDPOINTS,
    RECORDS = ENDPOINTS * SYS_CHANNEL_DEPTH,
    MEMORY = 0,
    SPACE = 1,
    /* Slot 0 pays for capabilities and queued Space grants via cell_share.
     * The two other IDs index the fixture shares for unbind and teardown. */
    BINDER = 1,
    OWNER = 2,
    PAYERS = 3,
    N = ROWS,
    TABLES = SYS_ASSET_TABLES_MAX,
    OBJECTS = SYS_ASSET_OBJECTS_MAX
};
#include "bedrock/test/reach.h"
#include "bedrock/test/teardown.h"

enum {
    DONE = 1,
    START,
    CLOSED,
    RELEASE,
    REPAY,
    CASCADE,
    POP,
    DRAINED,
    RETURN_CLAIM,
    CLIPBOARD_CLOSED,
    UDP_CLOSED,
    PORT_CLOSED,
    LIST_ENDPOINT,
    FREE_TABLE,
    OFFER,
    STORE_NOTIFY,
    SPACE_GONE,
    BINDING /* plus the unbind action */
};
struct discard {
    uint64_t bits, action;
    uint32_t work, budget, active, head;
    uint32_t count, first, pending, ncaps;
    uint32_t next, top, receivers, discarded;
};
_Static_assert(
    sizeof(struct discard) == 64 && SYS_CHANNEL_DEPTH == 16 && SYS_MSG_CAPS == 8
        && SYS_OBJ_MEMORY == 1 && SYS_OBJ_CHANNEL == 2 && SYS_OBJ_SPACE == 3 && SYS_RIGHT_RECV == 8
        && OBJECT_OWNER_BEDROCK == UINT32_MAX,
    "mailbox_discard.g");
extern void     g_mailbox_discard(struct discard*, uint32_t, uint32_t, uint32_t, uint32_t);
typedef int64_t attempt(void);
extern int64_t  probe_abi(void*, void*, void*, attempt*);

struct operation {
    struct sys_slot slot;
    uint32_t        source;
};

struct effect {
    uint64_t a, b;
    uint32_t kind, index;
};

static _Alignas(SYS_MAP_ALIGN) uint8_t table_pages[2 * SYS_MAP_ALIGN];

static struct fixture {
    struct bedrock_slot slot;
    struct cap          slots[CAP_STEP];
    struct receiver     receivers[CAP_STEP - 1];
    struct operation    ops[STREAM_LIMIT];
    int64_t             results[STREAM_LIMIT];
    uint32_t            count, completed;
    struct sys_slot     request;
    int64_t             result, cloned;
    uint32_t            closed;
    struct object       rows[ROWS];
    uint8_t             marks[ROWS];
    uint32_t            order[ROWS], candidates[ROWS], found, lost;
    struct message      records[RECORDS];
    uint64_t            used[RECORDS / 64];
    struct share        payer[PAYERS], parent;
    bool                complete;
    uint32_t            pending[TABLES], unbound, copy[OBJECTS], unheld;
    struct worklist     endpoints;
    uint32_t            live, low;
    uint64_t            map[(ROWS + 63) / 64], owed, taken, whole, pool_debt;
    bool                kept;
    uint8_t             lists[sizeof bound_lists], pages[sizeof table_pages];
    uint32_t            list[ENDPOINTS], work;
    uint32_t            first, top, reserved;
    /* At most one note and one pop per message, a release, Space
     * request and loan return per attachment, three closes and a completion
     * per endpoint.
     * Also one listing per row, a free, detach and refund per table,
     * a release and possible peer offer per binding, up to STREAM_LIMIT drops
     * with one offer or Space request and one final notify each. */
    struct effect effects
        [RECORDS * (2 + 3 * SYS_MSG_CAPS) + 4 * ENDPOINTS + ROWS + TABLES * (3 + 2 * OBJECTS)
         + 2 * STREAM_LIMIT];
    uint32_t neffects;
} state, expected, initial;

/* Share the caller's charge between slots and queued Space grants.
 * The object and binding payers have the same parent. */
struct bedrock_slot*      bedrock_chunks[BEDROCK_CHUNKS_MAX] = { &state.slot };
uint32_t                  bedrock_cell_count = 1;
static struct cell* const caller = &state.slot.cell;

static void record(uint32_t kind, uint32_t index, uint64_t a, uint64_t b) {
    if (state.neffects >= sizeof state.effects / sizeof state.effects[0])
        finish("too many effects\n");
    state.effects[state.neffects++] = (struct effect){ a, b, kind, index };
}

enum { QUEUES = 1, BINDINGS, PAIRS };
enum { RETAIN = 1, TABLE, ENDPOINT, START_UNBIND, START_PAIRS, NOTIFY };
_Static_assert(TABLES == 96, "mailbox_finish.g");
extern int64_t g_mailbox_finish(
    uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t);

/* A last Memory hold must save the list number before object_free
 * clears its row. No new object can take that slot during this pass. */
static __attribute__((noinline)) void c_released(uint32_t index) {
    struct object* o = object_at(index);
    if (!object_unheld(index))
        return;
    if (o->kind == SYS_OBJ_CHANNEL) {
        if (state.unheld == object_made)
            finish("too many unheld endpoints\n");
        list.pending[state.unheld++] = index;
        record(LIST_ENDPOINT, index, 0, 0);
    } else {
        if (o->kind != SYS_OBJ_MEMORY || !o->bound || state.unbound == TABLES)
            finish("unexpected final object\n");
        uint32_t bound = o->bound;
        state.pending[state.unbound++] = bound;
        object_free(index, payer(state.payer, o->owner));
        record(FREE_TABLE, index, bound, 0);
    }
}

static __attribute__((noinline)) bool shell_released(uint32_t phase, uint32_t index) {
    struct object* o = object_at(index);
    uint32_t       bound = o->bound;
    switch (
        g_mailbox_finish(phase, o->kind, o->holds, bound, state.unbound, state.unheld, object_made))
    {
        case RETAIN: return true;
        case ENDPOINT:
            if (state.unheld >= object_made || state.unheld >= N)
                finish("bad endpoint push\n");
            list.pending[state.unheld++] = index;
            record(LIST_ENDPOINT, index, 0, 0);
            return true;
        case TABLE:
            if (state.unbound >= TABLES || !bound || bound > TABLES)
                finish("bad table push\n");
            /* Keep the list number locally until both refunds pass. */
            o->bound = 0;
            if (shell_release(index, payer(state.payer, o->owner)) != 1) {
                o->bound = bound;
                return false;
            }
            state.pending[state.unbound++] = bound;
            record(FREE_TABLE, index, bound, 0);
            return true;
        default: return false;
    }
}

#include "bedrock/test/unbind.h"

static void binding_effect(uint32_t kind, uint32_t index, uint32_t value, uint32_t closed) {
    record(BINDING + kind, index, value, closed);
}

static inline __attribute__((always_inline)) bool release_hold(
    uint32_t index, uint32_t rights, bool native) {
    uint32_t closed = object_release(index, rights);
    binding_effect(rights == SYS_RIGHT_SEND ? SEND : READ, index, rights, closed);
    if (closed & ENDPOINT_NO_SENDERS)
        record(OFFER, objects[index].peer, 0, 0);
    if (native)
        return shell_released(BINDINGS, index);
    c_released(index);
    return true;
}

/* Capture the calls to note_push and loan_return, before cell lookup.
 * Queue attachments carry only RECV on Channels. Space and catalog
 * have outside holders. A blob table can lose its last hold here. */
static void note(const struct message* m) {
    record(CLOSED, m->sender, m->sender_handle, m->seq);
}

static __attribute__((noinline)) uint32_t release_cap(const struct msg_cap* k, bool repay) {
    if (repay)
        share_repay(&caller->share, 1);
    uint32_t closed = object_release(k->object, k->rights);
    record(repay ? REPAY : RELEASE, k->object, k->rights, closed);
    /* Like cap_release, report every surviving Space before loan_return. */
    struct object* o = object_at(k->object);
    if (state.complete && o->kind == SYS_OBJ_SPACE && o->holds)
        record(SPACE_GONE, k->object, 0, 0);
    return closed;
}

static void return_claim(const struct msg_cap* k) {
    if (k->claim.handle)
        record(RETURN_CLAIM, k->claim.lender, k->claim.handle, k->claim.incarnation);
}

static void closes(uint32_t e) {
    record(CLIPBOARD_CLOSED, e, 0, 0);
    record(UDP_CLOSED, e, 0, 0);
    record(PORT_CLOSED, e, 0, 0);
}

/* C reference for the first loop of mailbox_discard and discard_caps.
 * Use the real FIFO, hold and share operations. Record the calls out
 * to the shell in order, including the end of an empty queue. */
static __attribute__((noinline)) int64_t c_discard(void) {
    uint32_t left = ENDPOINTS;
    while (state.work) {
        if (state.work > left)
            finish("C worklist bound\n");
        left--;
        uint32_t      e = state.list[--state.work];
        struct queue* q = object_queue(e);
        while (q->count) {
            struct message* m = queue_peek(q);
            if (m->pending) {
                m->pending = 0;
                note(m);
            }
            for (uint32_t i = 0; i < m->ncaps; i++) {
                const struct msg_cap* k = &m->caps[i];
                struct object*        o = object_at(k->object);
                bool     repay = m->payer != OBJECT_OWNER_BEDROCK && o->kind == SYS_OBJ_SPACE;
                uint32_t closed = release_cap(k, repay);
                if ((closed & ENDPOINT_NO_RECEIVERS) && !o->discarded) {
                    if (state.work == left)
                        finish("C cascade bound\n");
                    o->discarded = 1;
                    state.list[state.work++] = k->object;
                    if (state.complete)
                        closes(k->object);
                }
                if (state.complete)
                    c_released(k->object);
                return_claim(k);
            }
            record(POP, e, m->seq, q->records[q->head]);
            queue_pop(q);
        }
        record(DRAINED, e, 0, 0);
    }
    return 1;
}

struct front {
    uint32_t              id;
    struct message*       m;
    const struct msg_cap* cap;
    struct object*        object;
};

/* Only read a checked front record and attachment. A zero action
 * rejects this step before the shell applies any of its effects. */
static uint64_t choose(struct discard* x, struct queue* q, struct front* f) {
    if (q && q->count) {
        if (q->head >= SYS_CHANNEL_DEPTH || q->count > SYS_CHANNEL_DEPTH || !q->reserved)
            return 0;
        uint32_t id = q->records[q->head];
        if (id >= io_top || id >= RECORDS)
            return 0;
        f->id = id;
        x->bits = io_used[id / 64];
        if (!(x->bits & (UINT64_C(1) << (id % 64))))
            return 0;
        f->m = &messages[id];
        x->pending = f->m->pending;
        x->ncaps = f->m->ncaps;
        if (x->next < x->ncaps && x->ncaps <= SYS_MSG_CAPS) {
            f->cap = &f->m->caps[x->next];
            if (f->cap->object >= object_made)
                return 0;
            f->object = &objects[f->cap->object];
            x->receivers = f->object->receivers;
            x->discarded = f->object->discarded;
        }
    }
    x->action = 0;
    g_mailbox_discard(
        x,
        f->id,
        f->object ? f->object->kind : 0,
        f->cap ? f->cap->rights : 0,
        f->m ? f->m->payer : 0);
    return x->action;
}

static __attribute__((noinline)) int64_t shell_discard(void) {
    struct discard x = {
        .work = state.work, .budget = ENDPOINTS, .top = io_top, .first = io_first
    };
    struct queue* q = NULL;
    uint32_t      e = 0;
    /* Start and finish, then at most a note, eight releases and a pop
     * per message, plus one final DONE for the entire worklist. */
    const uint32_t limit = ENDPOINTS * (2 + SYS_CHANNEL_DEPTH * (2 + SYS_MSG_CAPS));
    for (uint32_t step = 0; step <= limit; step++) {
        struct front f = { 0 };
        switch (choose(&x, q, &f)) {
            case DONE:
                if (q || x.work)
                    finish("unfinished discard\n");
                state.work = x.work;
                return 1;
            case START:
                if (q || x.work >= ENDPOINTS)
                    finish("bad worklist index\n");
                e = state.list[x.work];
                q = object_queue(e);
                x.head = q->head;
                x.count = q->count;
                break;
            case CLOSED:
                if (!f.m || x.pending)
                    finish("bad notice\n");
                f.m->pending = (uint16_t)x.pending;
                note(f.m);
                break;
            case REPAY:
            case RELEASE:
            case CASCADE:
                if (!f.cap || x.work > ENDPOINTS || (x.action == CASCADE && !x.work))
                    finish("bad attachment action\n");
                (void)release_cap(f.cap, x.action == REPAY);
                if (x.action == CASCADE) {
                    f.object->discarded = 1;
                    state.list[x.work - 1] = f.cap->object;
                    if (state.complete)
                        closes(f.cap->object);
                }
                if (state.complete && !shell_released(QUEUES, f.cap->object))
                    return -1;
                return_claim(f.cap);
                break;
            case POP:
                if (!f.m || x.head >= SYS_CHANNEL_DEPTH || x.count >= SYS_CHANNEL_DEPTH)
                    finish("bad pop\n");
                record(POP, e, f.m->seq, f.id);
                io_used[f.id / 64] = x.bits;
                io_first = x.first;
                q->head = x.head;
                q->count = x.count;
                break;
            case DRAINED:
                if (!q || q->count)
                    finish("queue still occupied\n");
                record(DRAINED, e, 0, 0);
                q = NULL;
                break;
            default: return -1;
        }
    }
    finish("G step bound\n");
}

static __attribute__((noinline)) int64_t c_finish(void) {
    c_discard();
    c_unbind();
    c_teardown(state.unheld, state.payer);
    state.unheld = 0;
    record(STORE_NOTIFY, 0, 0, 0);
    return 1;
}

static __attribute__((noinline)) int64_t shell_finish(void) {
    if (shell_discard() != 1)
        return -1;
    uint32_t phase = QUEUES;
    /* Two more worklists and the request to notify the store. */
    /* Keep one call site per pass for the linked call check. */
#pragma clang loop unroll(disable)
    for (uint32_t step = 0; step < 3; step++) {
        int64_t action = g_mailbox_finish(
            phase, 0, state.work, 0, state.unbound, state.unheld, object_made);
        switch (action) {
            case START_UNBIND:
                if (shell_unbind() != 1)
                    return -1;
                phase = BINDINGS;
                break;
            case START_PAIRS:
                if (shell_teardown(state.unheld, state.payer) != 1)
                    return -1;
                state.unheld = 0;
                phase = PAIRS;
                break;
            case NOTIFY:
                if (phase != PAIRS || state.work || state.unbound || state.unheld)
                    finish("unfinished mailbox work\n");
                record(STORE_NOTIFY, 0, 0, 0);
                return 1;
            default: return -1;
        }
    }
    finish("mailbox pass bound\n");
}

static void setup(uint32_t n) {
    memset(&state, 0, sizeof state);
    objects = state.rows;
    object_top = object_made = 2 + 2 * n;
    reach_count = 0;
    reached = state.marks;
    reach_list = state.order;
    messages = state.records;
    io_used = state.used;
    io_top = io_first = 0;
    io_reserved = n * SYS_CHANNEL_DEPTH;
    message_seq = 0;
    objects[MEMORY] = (struct object){ .kind = SYS_OBJ_MEMORY, .holds = 1 };
    objects[SPACE] =
        (struct object){ .kind = SYS_OBJ_SPACE, .holds = 1, .owner = OBJECT_OWNER_BEDROCK };
    for (uint32_t e = 2; e < object_made; e += 2) {
        objects[e] =
            (struct object){ .kind = SYS_OBJ_CHANNEL, .peer = e + 1, .queue.reserved = true };
        objects[e + 1] =
            (struct object){ .kind = SYS_OBJ_CHANNEL, .peer = e, .holds = 1, .senders = 1 };
    }
}

static void list_endpoint(uint32_t e) {
    if (state.work == ENDPOINTS || objects[e].discarded)
        finish("bad initial worklist\n");
    objects[e].discarded = 1;
    state.list[state.work++] = e;
}

/* op_cap_drop and cap_release for a Channel, a charged Space with
 * another holder or the last hold on a pooled blob table. A refused
 * request returns to the harness without touching earlier work. */
static __attribute__((noinline)) int64_t c_close(void) {
    uint32_t index;
    state.result = c_retire(caller, &state.request, &index, &state.closed);
    if (state.result)
        return 1;
    struct object* o = object_at(index);
    if (state.closed & ENDPOINT_NO_SENDERS)
        record(OFFER, o->peer, 0, 0);
    if ((state.closed & ENDPOINT_NO_RECEIVERS) && !o->discarded) {
        list_endpoint(index);
        closes(index);
    }
    if (o->kind == SYS_OBJ_SPACE && o->holds)
        record(SPACE_GONE, index, 0, 0);
    c_released(index);
    return c_finish();
}

enum { CONTINUE = 1, OFFER_PEER, DISCARD, OFFER_DISCARD, TELL_SPACE };
_Static_assert(
    ENDPOINTS == 512 && ENDPOINT_NO_SENDERS == 1 && ENDPOINT_NO_RECEIVERS == 2, "mailbox_close.g");
extern int64_t g_mailbox_close(uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t);

static __attribute__((noinline)) int64_t shell_close(void) {
    uint32_t index;
    state.result = shell_retire(caller, &state.request, &index, &state.closed);
    if (state.result)
        return 1;
    struct object* o = object_at(index);
    int64_t        action = g_mailbox_close(
        o->kind, state.closed, o->senders, o->receivers, o->discarded, state.work);
    if (action < CONTINUE || action > TELL_SPACE)
        return -1;
    if (action == OFFER_PEER || action == OFFER_DISCARD)
        record(OFFER, o->peer, 0, 0);
    if (action == DISCARD || action == OFFER_DISCARD) {
        list_endpoint(index);
        closes(index);
    }
    if (action == TELL_SPACE)
        record(SPACE_GONE, index, 0, 0);
    if (!shell_released(QUEUES, index))
        return -1;
    return shell_finish();
}

/* The two loops around mailbox_discard in cell_finish. Capture the
 * requests to the three services in call order. No callback runs. */
static __attribute__((noinline)) int64_t c_collect(void) {
    state.lost = reach_unreached(state.candidates);
    for (uint32_t i = 0; i < state.lost; i++) {
        uint32_t e = state.candidates[i];
        list_endpoint(e);
        closes(e);
    }
    if (state.complete)
        c_finish();
    else
        c_discard();
    for (uint32_t i = 0; i < state.lost; i++)
        if (endpoint_receiving(state.candidates[i]))
            finish("C retained a receiver\n");
    return 1;
}

enum { VERIFY = 2 };
enum { ADVANCE = 1, APPEND, DRAIN, VERIFIED };
struct handoff {
    uint64_t phase, action;
    uint32_t count, vacant, work, cursor;
    uint32_t index, previous, top, kind;
    uint32_t receivers, discarded, reached, queued;
};
_Static_assert(
    sizeof(struct handoff) == 64 && SYS_OBJ_CHANNEL == 2 && ENDPOINTS == 512, "mailbox_handoff.g");
extern void g_mailbox_handoff(struct handoff*);

/* One visit per candidate and one end turn per pass. Only the private
 * sweep survives teardown. Reload each row and its free bit by index. */
static __attribute__((noinline)) int64_t shell_handoff(void) {
    struct handoff x = { .count = state.lost, .work = state.work, .top = object_top };
    for (uint32_t i = 0; i < 3 * (ENDPOINTS + 1); i++) {
        struct object* o = NULL;
        uint32_t       e = 0;
        if (x.cursor < x.count) {
            if (x.cursor >= ROWS)
                return -1;
            e = state.candidates[x.cursor];
            if (e >= object_top || e >= ROWS)
                return -1;
            o = &objects[e];
            x.index = e;
            x.previous = x.cursor ? state.candidates[x.cursor - 1] : 0;
            x.kind = o->kind;
            x.receivers = o->receivers;
            x.discarded = o->discarded;
            x.reached = reached[e];
            x.queued = o->queue.count;
            x.vacant = state.complete && (free_map[e / 64] & (UINT64_C(1) << (e % 64)));
        }
        x.action = 0;
        g_mailbox_handoff(&x);
        switch (x.action) {
            case ADVANCE: break;
            case APPEND:
                if (!o || state.work >= ENDPOINTS || x.work != state.work + 1)
                    finish("bad append\n");
                o->discarded = 1;
                state.list[state.work++] = e;
                closes(e);
                break;
            case DRAIN:
                if ((state.complete ? shell_finish() : shell_discard()) != 1)
                    return -1;
                x.work = state.work;
                break;
            case VERIFIED: return 1;
            default:       return -1;
        }
    }
    finish("handoff step bound\n");
}

static __attribute__((noinline)) int64_t shell_collect(void) {
    uint32_t n = shell_reach(state.candidates);
    if (n == UINT32_MAX)
        return -1;
    state.lost = n;
    if (shell_handoff() != 1)
        return -1;
    if (state.work)
        finish("undrained worklist\n");
    return 1;
}

static struct message* push(uint32_t e, bool pending) {
    struct message* m = queue_push(object_queue(e), (const uint8_t*)"x", 1, NULL, 0, e, 1, 65537);
    if (!m)
        finish("overfull fixture\n");
    m->pending = pending;
    m->payer = caller->charged;
    return m;
}

static struct msg_cap* attach(struct message* m, uint32_t object, uint32_t rights) {
    if (m->ncaps == SYS_MSG_CAPS)
        finish("too many grants\n");
    object_hold(object, rights);
    if (object == SPACE && m->payer != OBJECT_OWNER_BEDROCK) {
        caller->share.parent = &state.parent;
        share_pay(&caller->share, 1);
    }
    struct msg_cap* k = &m->caps[m->ncaps++];
    k->object = object;
    k->rights = rights;
    return k;
}

static void snapshot(void) {
    state.found = reach_count;
    state.first = io_first;
    state.top = io_top;
    state.reserved = io_reserved;
    if (state.complete) {
        state.endpoints = list;
        state.live = object_live;
        state.low = free_low;
        state.owed = io_owed;
        state.taken = pool_taken[0];
        state.whole = pool_whole[0];
        state.pool_debt = pool_owed;
        state.kept = pool_kept;
        memcpy(state.map, free_map, sizeof state.map);
        memcpy(state.lists, bound_lists, sizeof bound_lists);
        memcpy(state.pages, table_pages, sizeof table_pages);
    }
}

static void compare(attempt* c, attempt* g) {
    snapshot();
    memcpy(&initial, &state, sizeof state);
    if (probe_abi(NULL, NULL, NULL, c) != 1)
        finish("bad C discard\n");
    snapshot();
    memcpy(&expected, &state, sizeof state);
    memcpy(&state, &initial, sizeof state);
    reach_count = state.found;
    io_first = state.first;
    io_top = state.top;
    io_reserved = state.reserved;
    if (state.complete) {
        list = state.endpoints;
        object_live = state.live;
        free_low = state.low;
        io_owed = state.owed;
        pool_taken[0] = state.taken;
        pool_whole[0] = state.whole;
        pool_owed = state.pool_debt;
        pool_kept = state.kept;
        memcpy(free_map, state.map, sizeof state.map);
        memcpy(bound_lists, state.lists, sizeof bound_lists);
        memcpy(table_pages, state.pages, sizeof table_pages);
    }
    if (probe_abi(NULL, NULL, NULL, g) != 1)
        finish("bad G discard\n");
    snapshot();
    if (memcmp(&expected, &state, sizeof state))
        finish("wrong discard state or effect order\n");
}

static void directed(void) {
    setup(1);
    compare(c_discard, shell_discard);
    list_endpoint(2);
    compare(c_discard, shell_discard);

    /* The front wraps. Two releases list 4 then 6. Finish 2 before
     * draining 6 then 4. The first RECV on 4 leaves another holder. */
    setup(3);
    object_queue(2)->head = SYS_CHANNEL_DEPTH - 1;
    struct message* m = push(2, true);
    attach(m, 4, SYS_RIGHT_RECV);
    attach(m, 4, SYS_RIGHT_RECV);
    attach(m, 6, SYS_RIGHT_RECV);
    attach(m, MEMORY, SYS_RIGHT_READ)->claim = (struct loan_claim){
        .lender = m->sender, .handle = 65538, .incarnation = m->sender_incarnation
    };
    attach(m, SPACE, SYS_RIGHT_SNAPSHOT);
    attach(push(2, true), MEMORY, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    m = push(4, false);
    m->payer = m->sender = OBJECT_OWNER_BEDROCK;
    attach(m, SPACE, SYS_RIGHT_READ);
    push(6, true);
    list_endpoint(2);
    compare(c_discard, shell_discard);
    if (state.work || caller->share.objects || state.parent.below || state.used[0]
        || objects[MEMORY].holds != 1 || objects[MEMORY].writers || !state.neffects
        || state.effects[state.neffects - 1].index != 4)
        finish("wrong cascade\n");

    /* Reachability already listed both sides of a cycle. Neither
     * final RECV may put an endpoint on the worklist twice. */
    setup(2);
    attach(push(2, false), 4, SYS_RIGHT_RECV);
    attach(push(4, true), 2, SYS_RIGHT_RECV);
    list_endpoint(2);
    list_endpoint(4);
    compare(c_discard, shell_discard);

    /* A live record above a shrunken reservation stays where it is. */
    setup(1);
    m = push(2, false);
    messages[64] = *m;
    messages[64].payload = messages[64].small;
    object_queue(2)->records[0] = 64;
    io_top = 65;
    io_used[0] = 0;
    io_used[1] = 1;
    list_endpoint(2);
    compare(c_discard, shell_discard);

    /* All steps for one FIFO. The adjacent live record must survive. */
    setup(2);
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++) {
        m = push(2, true);
        for (uint32_t j = 0; j < SYS_MSG_CAPS; j++)
            attach(m, SPACE, SYS_RIGHT_SNAPSHOT);
    }
    push(4, false);
    object_hold(4, SYS_RIGHT_RECV);
    list_endpoint(2);
    compare(c_discard, shell_discard);
    if (io_used[0] != (UINT64_C(1) << SYS_CHANNEL_DEPTH) || object_queue(4)->count != 1)
        finish("discard touched another queue\n");
}

static void invalid(void) {
    setup(1);
    struct message* m = push(2, true);
    m->ncaps = SYS_MSG_CAPS + 1;
    list_endpoint(2);
    snapshot();
    memcpy(&expected, &state, sizeof state);
    int64_t result = shell_discard();
    snapshot();
    if (result != -1 || memcmp(&state, &expected, sizeof state))
        finish("accepted excess attachments\n");
    struct discard x = { .active = 1, .count = 1, .top = 1 };
    g_mailbox_discard(&x, 0, 0, 0, 0);
    if (x.action)
        finish("accepted free record\n");
    x.bits = 1;
    x.ncaps = x.receivers = 1;
    g_mailbox_discard(&x, 0, SYS_OBJ_CHANNEL, SYS_RIGHT_RECV, 0);
    if (x.action)
        finish("accepted cascade past budget\n");
}

static void root(uint32_t e) {
    object_hold(e, SYS_RIGHT_RECV);
    objects[e].dormant_receivers++;
}

static void connected(void) {
    /* A cycle, a second cycle kept by a dormant receiver, and one
     * earlier entry. Mark both orphans before dropping either RECV. */
    setup(5);
    struct message* m = push(2, true);
    attach(m, 4, SYS_RIGHT_RECV);
    attach(m, SPACE, SYS_RIGHT_SNAPSHOT);
    attach(push(4, false), 2, SYS_RIGHT_RECV);
    root(6);
    attach(push(6, false), 8, SYS_RIGHT_RECV);
    attach(push(8, true), 6, SYS_RIGHT_RECV);
    attach(push(10, true), 4, SYS_RIGHT_RECV);
    list_endpoint(10);
    compare(c_collect, shell_collect);
    if (state.lost != 2 || state.candidates[0] != 2 || state.candidates[1] != 4 || state.found != 2
        || caller->share.objects || state.work || state.neffects < 7 || state.effects[0].index != 2
        || state.effects[3].index != 4 || state.effects[6].kind != RELEASE
        || state.effects[state.neffects - 1].index != 10 || objects[6].discarded
        || objects[8].discarded || !object_queue(8)->count)
        finish("wrong cycle handoff\n");
    for (uint32_t i = 0; i < 6; i++)
        if (state.effects[i].kind != CLIPBOARD_CLOSED + i % 3)
            finish("wrong service close order\n");
    uint32_t effects = state.neffects;
    compare(c_collect, shell_collect);
    if (state.lost || state.neffects != effects)
        finish("repeated close\n");

    /* Even an empty sweep must drain earlier work. */
    setup(1);
    push(2, false);
    list_endpoint(2);
    compare(c_collect, shell_collect);
    if (state.lost || state.work || io_used[0])
        finish("skipped prior discard\n");
}

static void refused(void) {
    memcpy(&expected, &state, sizeof state);
    if (shell_handoff() != -1 || memcmp(&expected, &state, sizeof state))
        finish("bad sweep applied\n");
}

static void invalid_handoff(void) {
    setup(2);
    root(2);
    object_queue(2)->count = SYS_CHANNEL_DEPTH + 1;
    list_endpoint(4);
    if (shell_collect() != -1 || state.work != 1 || state.neffects)
        finish("drained after failed walk\n");

    setup(2);
    attach(push(2, false), 4, SYS_RIGHT_RECV);
    attach(push(4, false), 2, SYS_RIGHT_RECV);
    state.lost = 2;
    state.candidates[0] = state.candidates[1] = 2;
    refused();
    state.candidates[0] = 4;
    refused();
    state.candidates[0] = 2;
    state.candidates[1] = object_top;
    refused();
    state.candidates[1] = 4;
    objects[4].discarded = 1;
    refused();
    objects[4].discarded = 0;
    reached[4] = 1;
    refused();
    reached[4] = 0;
    state.work = ENDPOINTS - 1;
    refused();

    /* A bad attachment in the first queue drained stops the trial
     * after both closes, before releasing a grant. */
    state.work = 0;
    queue_peek(object_queue(4))->ncaps = SYS_MSG_CAPS + 1;
    if (shell_collect() != -1 || state.neffects != 6 || !objects[2].discarded
        || !objects[4].discarded)
        finish("missed discard refusal\n");

    /* An unaccounted holder survives the drain. The postcondition
     * fails after the effects, just where untakeable_check would. */
    setup(1);
    attach(push(2, false), 2, SYS_RIGHT_RECV);
    object_hold(2, SYS_RIGHT_RECV);
    if (shell_collect() != -1 || state.work || !state.neffects || !endpoint_receiving(2))
        finish("missed retained receiver\n");
}

static void cycle(bool kept) {
    setup(ENDPOINTS);
    for (uint32_t e = 2; e < object_made; e += 2)
        attach(push(e, false), e + 2 == object_made ? 2 : e + 2, SYS_RIGHT_RECV);
    if (kept)
        root(2);
}

/* Queue 2 starts a chain of last RECV grants. Its table holds SEND
 * on the odd-numbered peers starting at 5. Queue 4's table holds
 * the others. No pair may go until both lists have been released. */
static void bound_queues(uint32_t n, bool held, bool lent) {
    if (n < 2 || n % 2 || n > 2 * OBJECTS || 4 + 2 * n > OBJECT_STEP)
        finish("bad chain size\n");
    setup(n);
    state.complete = true;
    memset(&list, 0, sizeof list);
    memset(bound_lists, 0, sizeof bound_lists);
    uint32_t first = object_top;
    object_top = object_live = first + 2;
    object_made = OBJECT_STEP;
    free_low = object_top / 64;
    memset(free_map, 0, sizeof state.map);
    for (uint32_t i = object_top; i < object_made; i++)
        free_map[i / 64] |= UINT64_C(1) << (i % 64);
    io_owed = io_span(io_reserved);
    pool = table_pages;
    memset(pool, 0xab, sizeof table_pages);
    pool_taken[0] = 3;
    pool_whole[0] = 1;
    pool_owed = 0;
    pool_kept = false;
    struct share* s = &state.payer[OWNER];
    s->parent = &state.parent;
    share_add(s, SHARE_OBJECTS, 2 * n + 2);
    share_add(s, SHARE_QUEUES, n);
    share_add(s, SHARE_BYTES, sizeof table_pages);
    for (uint32_t e = 2; e < first; e += 2) {
        objects[e].owner = objects[e + 1].owner = OWNER;
        objects[e + 1].holds = objects[e + 1].senders = held;
        objects[e + 1].depth = 1;
    }
    for (uint32_t i = 0; i < 2; i++) {
        uint32_t       table = first + i;
        struct object* o = &objects[table];
        o->kind = SYS_OBJ_MEMORY;
        o->owner = OWNER;
        o->size = SYS_PAGE_SIZE;
        o->host = pool + i * SYS_MAP_ALIGN;
        uint32_t ids[OBJECTS];
        for (uint32_t j = 0; j < n / 2; j++)
            ids[j] = 5 - 2 * i + 4 * j;
        if (object_bind(table, ids, n / 2) != 0)
            finish("cannot bind pager list\n");
        if (!lent || !i) {
            state.payer[BINDER].parent = &state.parent;
            object_bound_adopt(table, NULL, BINDER, &state.payer[BINDER]);
        }
    }
    for (uint32_t e = 2; e < first; e += 2) {
        struct message* m = push(e, e == 2);
        if (e + 2 < first)
            attach(m, e + 2, SYS_RIGHT_RECV);
        if (e == 2)
            attach(m, SPACE, SYS_RIGHT_SNAPSHOT);
        if (e <= 4)
            attach(m, first + e / 2 - 1, SYS_RIGHT_READ);
    }
}

static void chain(uint32_t n, bool held, bool lent) {
    bound_queues(n, held, lent);
    list_endpoint(2);
    list.pending[state.unheld++] = 2;
}

static void finish_cases(void) {
    chain(2, false, true);
    compare(c_finish, shell_finish);
    const struct turn turns[] = { { 5, FREE }, { 3, FREE }, { 4, SKIP }, { 2, SKIP } };
    if (memcmp(list.turns, turns, sizeof turns) || object_live != 2 || io_reserved
        || state.parent.below || state.neffects == 0
        || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
        finish("wrong final pair order\n");

    /* Work can already be waiting when the discard stack is empty. */
    chain(2, false, false);
    c_discard();
    if (state.work || state.unbound != 2 || state.unheld != 2)
        finish("bad pending lists\n");
    compare(c_finish, shell_finish);
    uint32_t before = state.neffects;
    compare(c_finish, shell_finish);
    if (object_live != 2 || state.neffects != before + 1
        || state.effects[before].kind != STORE_NOTIFY)
        finish("wrong empty pass\n");

    if (g_mailbox_finish(QUEUES, SYS_OBJ_MEMORY, 0, 1, TABLES, 0, object_made)
        || g_mailbox_finish(BINDINGS, SYS_OBJ_CHANNEL, 0, 0, 0, object_made, object_made)
        || g_mailbox_finish(BINDINGS, SYS_OBJ_MEMORY, 0, 1, 0, 0, object_made)
        || g_mailbox_finish(PAIRS, 0, 0, 0, 0, 1, object_made))
        finish("accepted invalid mailbox transition\n");

    /* Stop in the failed pass. No later release or store notification. */
    chain(2, false, false);
    queue_peek(object_queue(4))->ncaps = SYS_MSG_CAPS + 1;
    if (shell_finish() != -1 || state.unbound != 1 || !bound_lists[0].count || list.turns[0].action)
        finish("continued after bad FIFO\n");
    chain(2, false, false);
    bound_lists[1].count = 0;
    if (shell_finish() != -1 || state.unbound != 2 || list.turns[0].action)
        finish("continued after bad binding\n");
    chain(2, false, false);
    objects[5].peer = 2;
    if (shell_finish() != -1 || !state.neffects || state.unbound || list.turns[0].action
        || state.effects[state.neffects - 1].kind == STORE_NOTIFY)
        finish("continued after bad pair\n");
}

static void pipeline(bool held) {
    chain(2 * OBJECTS, held, false);
}

static void batch(bool cascade) {
    setup(ENDPOINTS);
    for (uint32_t e = 2; e < object_made; e += 2) {
        for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++) {
            bool            last = i == SYS_CHANNEL_DEPTH - 1;
            struct message* m = push(e, cascade && last);
            if (cascade) {
                if (last && e + 2 < object_made)
                    attach(m, e + 2, SYS_RIGHT_RECV);
                else
                    attach(m, SPACE, SYS_RIGHT_SNAPSHOT);
            }
        }
        if (!cascade || e == 2)
            list_endpoint(e);
    }
}

/* Prepare identical inputs and compare every byte outside the timer. */
typedef void                              prepare(bool);
static __attribute__((noinline)) uint64_t sample(attempt* run, prepare* build, bool flag) {
    build(flag);
    uint64_t start = ticks();
    int64_t  result = run();
    uint64_t elapsed = ticks() - start;
    snapshot();
    if (result != 1 || memcmp(&expected, &state, sizeof state))
        finish("wrong batch\n");
    return elapsed;
}

static void pairs(attempt* c, attempt* g, prepare* build, bool flag, uint32_t count) {
    begin_samples(count);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = sample(i & 1 ? g : c, build, flag);
        uint64_t next = sample(i & 1 ? c : g, build, flag);
        print_pair(i, first, next);
    }
}

/* Close the chain into a cycle. Only the reachability sweep can
 * start a discard. A SEND on the peer keeps the second pair. */
static void sweep_cases(void) {
    bound_queues(2, false, false);
    attach(queue_peek(object_queue(4)), 2, SYS_RIGHT_RECV);
    object_hold(5, SYS_RIGHT_SEND);
    compare(c_collect, shell_collect);
    if (state.lost != 2 || state.candidates[0] != 2 || state.candidates[1] != 4 || objects[2].kind
        || objects[3].kind || objects[4].kind != SYS_OBJ_CHANNEL || !objects[4].discarded
        || objects[4].receivers || objects[5].senders != 1 || object_live != 4
        || io_reserved != SYS_CHANNEL_DEPTH || state.payer[OWNER].objects != 2
        || state.payer[BINDER].objects || pool_taken[0] || !state.neffects
        || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
        finish("wrong sweep teardown\n");

    /* Revisit the holes. With no new candidates only the notification remains. */
    uint32_t before = state.neffects;
    compare(c_collect, shell_collect);
    if (state.lost || state.neffects != before + 1 || state.effects[before].kind != STORE_NOTIFY)
        finish("repeated sweep teardown\n");

    /* Queue 2 was listed earlier. A root protects queue 4 and
     * its table, so the walk adds nothing to the discard stack. */
    chain(2, false, false);
    root(4);
    compare(c_collect, shell_collect);
    if (state.lost || state.found != 1 || state.work || state.unheld || state.unbound
        || object_queue(4)->count != 1 || pool_taken[0] != 2 || state.payer[BINDER].objects != 1
        || !state.neffects || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
        finish("skipped pending sweep work\n");
}

static void invalid_sweep(void) {
    struct handoff x = { .phase = VERIFY, .count = 1, .top = 4, .index = 2 };
    g_mailbox_handoff(&x);
    if (x.action)
        finish("accepted a cleared row without a free bit\n");
    x.vacant = 1;
    x.kind = SYS_OBJ_CHANNEL;
    x.discarded = 1;
    g_mailbox_handoff(&x);
    if (x.action)
        finish("accepted a free bit on a live Channel\n");

    chain(2, false, false);
    root(4);
    object_queue(4)->count = SYS_CHANNEL_DEPTH + 1;
    if (shell_collect() != -1 || state.neffects || state.work != 1 || state.unheld != 1)
        finish("ran passes after a failed walk\n");

    chain(2, false, false);
    bound_lists[0].count = 0;
    if (shell_collect() != -1 || state.lost != 1 || state.work || state.unbound != 2
        || list.turns[0].action || !state.neffects
        || state.effects[state.neffects - 1].kind == STORE_NOTIFY)
        finish("continued sweep after failed unbind\n");

    /* The extra RECV is in neither a live table nor a message.
     * Only the final check can see it survived all three passes. */
    chain(2, false, false);
    object_hold(4, SYS_RIGHT_RECV);
    if (shell_collect() != -1 || state.lost != 1 || !endpoint_receiving(4) || !state.neffects
        || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
        finish("missed receiver after teardown\n");
}

static void sweep(bool mixed) {
    const uint32_t n = 2 * OBJECTS;
    if (mixed) {
        chain(n, false, false);
        root(n + 2);
        object_hold(5, SYS_RIGHT_SEND);
    } else {
        bound_queues(n, false, false);
        attach(queue_peek(object_queue(2 * n)), 2, SYS_RIGHT_RECV);
    }
}

static void sweep_samples(void) {
    for (uint32_t mixed = 0; mixed <= 1; mixed++) {
        sweep(mixed);
        compare(c_collect, shell_collect);
        uint32_t kept = mixed ? OBJECTS + 1 : 0;
        if (state.found != (mixed ? OBJECTS : 0)
            || state.lost != (mixed ? OBJECTS - 1 : 2 * OBJECTS) || state.work || state.unbound
            || state.unheld || pool_taken[0] || state.payer[BINDER].objects
            || object_live != 2 + 2 * kept || io_reserved != kept * SYS_CHANNEL_DEPTH
            || state.payer[OWNER].objects != 2 * kept || !state.neffects
            || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
            finish("wrong sweep counts\n");
        for (uint32_t i = 0; i < 2 * OBJECTS; i++) {
            uint32_t e = 2 + 2 * i;
            bool     live = mixed && i >= OBJECTS;
            if (reached[e] != live || objects[e].queue.count != (uint32_t)live
                || objects[e].kind != (live || (mixed && e == 4) ? SYS_OBJ_CHANNEL : 0))
                finish("wrong surviving queue\n");
        }
        print_str(BEDROCK_STDERR, mixed ? "mixed " : "sweep ");
        pairs(c_collect, shell_collect, sweep, mixed, 1);
    }
}

/* A real table step in inert storage. Allocate one slot and, for
 * RECV, its receiver record. No task or running cell is involved. */
static void drop_slot(uint32_t index, uint32_t rights) {
    struct cap_table* t = &caller->caps;
    t->slots = state.slots;
    t->records = state.receivers;
    cap_table_init(t);
    int64_t handle = cap_alloc(t, index, rights);
    if (handle != (int64_t)SYS_HANDLE(1ULL, 1))
        finish("bad initial handle\n");
    object_hold(index, rights);
    endpoint_enter(t, &t->slots[1], caller->index);
    if (objects[index].kind == SYS_OBJ_SPACE)
        cap_charge(&caller->share, &t->slots[1]);
    state.request = (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = (uint64_t)handle };
}

static void drop_cases(void) {
    bound_queues(2, false, false);
    drop_slot(2, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    compare(c_close, shell_close);
    if (state.result || object_live != 2 || state.parent.below || state.neffects < 6
        || state.effects[0].kind != OFFER || state.effects[0].index != 3
        || state.effects[4].kind != LIST_ENDPOINT || state.effects[4].index != 2
        || state.effects[5].kind != CLOSED)
        finish("wrong duplex close\n");
    for (uint32_t i = 1; i <= 3; i++)
        if (state.effects[i].kind != CLIPBOARD_CLOSED + i - 1 || state.effects[i].index != 2)
            finish("wrong drop service order\n");

    /* The last RECV closes even when a SEND keeps the endpoint.
     * A dormant slot has no active receiver record to detach. */
    bound_queues(2, false, false);
    drop_slot(2, SYS_RIGHT_RECV);
    object_hold(2, SYS_RIGHT_SEND);
    endpoint_leave(&caller->caps, &state.slots[1]);
    state.slots[1].dormant = true;
    caller->loans = objects[2].dormant_receivers = 1;
    compare(c_close, shell_close);
    if (state.result || state.closed != ENDPOINT_NO_RECEIVERS || caller->loans
        || objects[2].dormant_receivers || !objects[2].discarded || objects[2].holds != 1
        || object_live != 4 || pool_taken[0])
        finish("wrong dormant drop\n");

    /* Another receiver keeps both queues and tables. Only the
     * sender closes. Offer the peer before the final notification. */
    bound_queues(2, false, false);
    root(2);
    drop_slot(2, SYS_RIGHT_RECV | SYS_RIGHT_SEND);
    compare(c_close, shell_close);
    if (state.result || state.closed != ENDPOINT_NO_SENDERS || state.neffects != 2
        || state.effects[0].kind != OFFER || state.effects[0].index != 3
        || state.effects[1].kind != STORE_NOTIFY || objects[2].discarded
        || object_queue(2)->count != 1 || pool_taken[0] != 3)
        finish("discarded a reachable queue\n");

    /* A Space slot refunds its own charge before the earlier
     * discard refunds the queued snapshot on the same share. */
    chain(2, false, false);
    drop_slot(SPACE, SYS_RIGHT_SNAPSHOT);
    compare(c_close, shell_close);
    if (state.result || state.closed || state.parent.below || objects[SPACE].snapshot_holds
        || object_live != 2 || state.neffects < 10 || state.effects[0].kind != SPACE_GONE
        || state.effects[0].index != SPACE || state.effects[1].kind != CLOSED
        || state.effects[7].kind != REPAY || state.effects[8].kind != SPACE_GONE
        || state.effects[8].index != SPACE || state.effects[9].kind != RELEASE
        || state.effects[9].index != 6)
        finish("wrong Space drop\n");

    /* Move the first table's grant out of the message and into
     * the slot. Unbind it even though there is no queue to drain. */
    bound_queues(2, false, false);
    root(2);
    struct message* m = queue_peek(object_queue(2));
    struct msg_cap* k = &m->caps[--m->ncaps];
    drop_slot(k->object, k->rights);
    (void)object_release(k->object, k->rights);
    compare(c_close, shell_close);
    if (state.result || state.closed || state.effects[0].kind != FREE_TABLE || pool_taken[0] != 2
        || state.payer[BINDER].objects != 1 || objects[5].holds || object_queue(2)->count != 1
        || list.turns[0].action != KEEP)
        finish("wrong table drop\n");
}

static void refused_drop(void) {
    state.result = 0;
    compare(c_close, shell_close);
    initial.result = SYS_E_INVALID;
    if (memcmp(&initial, &state, sizeof state))
        finish("refused drop had effects\n");
}

static void invalid_close(void) {
    chain(2, false, false);
    drop_slot(SPACE, SYS_RIGHT_SNAPSHOT);
    state.request.flags = 1;
    refused_drop();
    state.request.flags = 0;
    state.request.b = 1;
    refused_drop();
    state.request.b = 0;
    state.request.a = SYS_HANDLE(2ULL, 1);
    refused_drop();
    state.request.a = SYS_HANDLE(1ULL, CAP_STEP);
    refused_drop();

    if (g_mailbox_close(SYS_OBJ_CHANNEL, ENDPOINT_NO_RECEIVERS, 0, 0, 1, ENDPOINTS) != CONTINUE
        || g_mailbox_close(SYS_OBJ_CHANNEL, ENDPOINT_NO_RECEIVERS, 0, 0, 0, ENDPOINTS)
        || g_mailbox_close(SYS_OBJ_CHANNEL, ENDPOINT_NO_RECEIVERS, 0, 1, 0, 0)
        || g_mailbox_close(SYS_OBJ_CHANNEL, ENDPOINT_NO_SENDERS, 1, 0, 0, 0)
        || g_mailbox_close(SYS_OBJ_MEMORY, ENDPOINT_NO_SENDERS, 0, 0, 0, 0))
        finish("accepted invalid close\n");

    /* A later failure does not undo retirement or the closes. */
    bound_queues(2, false, false);
    drop_slot(2, SYS_RIGHT_RECV);
    bound_lists[1].count = 0;
    if (shell_close() != -1 || state.slots[1].generation || state.unbound != 2
        || !objects[2].discarded || !state.neffects || list.turns[0].action
        || state.effects[state.neffects - 1].kind == STORE_NOTIFY)
        finish("continued drop after bad binding\n");
}

static void drop_queues(bool mixed) {
    bound_queues(2 * OBJECTS, false, false);
    if (mixed) {
        root(2 + 2 * OBJECTS);
        object_hold(5, SYS_RIGHT_SEND);
    }
}

static void dropping(bool mixed) {
    drop_queues(mixed);
    drop_slot(2, mixed ? SYS_RIGHT_SEND | SYS_RIGHT_RECV : SYS_RIGHT_RECV);
}

static void drop_samples(void) {
    for (uint32_t mixed = 0; mixed <= 1; mixed++) {
        dropping(mixed);
        compare(c_close, shell_close);
        uint32_t          kept = mixed ? OBJECTS + 1 : 0;
        struct cap_table* t = &caller->caps;
        uint32_t          closed = ENDPOINT_NO_RECEIVERS | (mixed ? ENDPOINT_NO_SENDERS : 0);
        if (state.result || state.closed != closed || t->free_first != 1 || t->free != CAP_STEP - 1
            || t->next_generation != 2 || t->records_first || state.slots[1].generation
            || state.slots[1].object != 2 || t->receiver_free != state.receivers || state.work
            || state.unbound || state.unheld || object_live != 2 + 2 * kept
            || io_reserved != kept * SYS_CHANNEL_DEPTH || state.payer[OWNER].objects != 2 * kept
            || state.payer[BINDER].objects || pool_taken[0] || state.neffects < 6
            || state.effects[mixed].kind != CLIPBOARD_CLOSED
            || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
            finish("incomplete drop and discard\n");
        if (mixed
            && (state.effects[0].kind != OFFER || state.effects[0].index != 3
                || !objects[4].discarded || object_queue(2 + 2 * OBJECTS)->count != 1))
            finish("wrong mixed drop\n");
        print_str(BEDROCK_STDERR, mixed ? "drop_mixed " : "drop_chain ");
        pairs(c_close, shell_close, dropping, mixed, 1);
        refused_drop();
    }
}

/* The request stream belongs to the caller. Each side uses its own
 * returned handle. No table or queue is rebuilt between operations. */
static __attribute__((noinline)) int64_t c_clone(void) {
    state.cloned = c_install(caller, &state.request, NULL);
    return 1;
}

static __attribute__((noinline)) int64_t shell_clone(void) {
    struct grant grant;
    state.cloned = shell_install(caller, &state.request, &grant);
    return 1;
}

static void request_drop(uint64_t handle) {
    state.request = (struct sys_slot){ .op = SYS_OP_CAP_DROP, .a = handle };
}

/* One-based source positions name earlier results. Zero uses the
 * literal handle. A refusal consumes one position and no capability. */
struct stream_step {
    uint64_t handle, action;
    uint32_t count, next, op, source;
};
enum { STREAM_DONE = 1, FETCH, INVALID, RUN_CLONE, RUN_DROP };
_Static_assert(
    sizeof(struct stream_step) == 32 && STREAM_LIMIT == 64 && SYS_OP_CAP_CLONE == 26
        && SYS_OP_CAP_DROP == 10 && STREAM_LIMIT + 1 < CAP_STEP,
    "cap_stream.g");
extern void g_cap_stream(struct stream_step*, uint32_t loaded);

static int64_t c_stream(void) {
    if (state.count > STREAM_LIMIT)
        return -1;
    for (uint32_t i = 0; i < state.count; i++) {
        state.request = state.ops[i].slot;
        uint32_t source = state.ops[i].source;
        int64_t  result = SYS_E_INVALID;
        if (state.request.op != SYS_OP_CAP_CLONE && state.request.op != SYS_OP_CAP_DROP)
            goto complete;
        if (source) {
            if (source > i || state.request.a || state.results[source - 1] <= 0)
                goto complete;
            state.request.a = (uint64_t)state.results[source - 1];
        }
        if (state.request.op == SYS_OP_CAP_CLONE) {
            c_clone();
            result = state.cloned;
        } else {
            if (c_close() != 1)
                return -1;
            result = state.result;
        }
    complete:
        state.results[i] = result;
        state.completed = i + 1;
    }
    return 1;
}

/* G owns the cursor. One fetch at most per operation. Check the
 * cursor and every index again before using them in the shell. */
static int64_t shell_stream(void) {
    struct stream_step x = { .count = state.count };
    for (uint32_t turn = 0; turn <= STREAM_LIMIT; turn++) {
        uint32_t i = x.next;
        if (i < state.count && state.count <= STREAM_LIMIT) {
            state.request = state.ops[i].slot;
            x.op = state.request.op;
            x.source = state.ops[i].source;
            x.handle = state.request.a;
        }
        x.action = 0;
        g_cap_stream(&x, 0);
        if (x.action == STREAM_DONE)
            return i == state.count && x.next == i ? 1 : -1;
        if (i >= state.count || state.count > STREAM_LIMIT)
            return -1;
        if (x.action == FETCH) {
            if (x.next != i || !x.source || x.source > i || state.request.a)
                return -1;
            x.handle = (uint64_t)state.results[x.source - 1];
            x.action = 0;
            g_cap_stream(&x, x.source);
        }
        if (x.next != i + 1)
            return -1;
        int64_t result;
        if (x.action == INVALID) {
            result = SYS_E_INVALID;
        } else if (x.action == RUN_CLONE && state.request.op == SYS_OP_CAP_CLONE) {
            state.request.a = x.handle;
            shell_clone();
            result = state.cloned;
        } else if (x.action == RUN_DROP && state.request.op == SYS_OP_CAP_DROP) {
            state.request.a = x.handle;
            if (shell_close() != 1)
                return -1;
            result = state.result;
        } else {
            return -1;
        }
        state.results[i] = result;
        state.completed = x.next;
    }
    return -1;
}

static void append(uint32_t op, uint32_t source, uint64_t handle, uint64_t rights) {
    if (state.count >= STREAM_LIMIT)
        finish("overlong fixture\n");
    struct operation* entry = &state.ops[state.count++];
    entry->slot = (struct sys_slot){ .op = op, .a = handle, .b = rights };
    entry->source = source;
}

static void clone_source(uint32_t object, uint32_t held, uint32_t wanted) {
    drop_slot(object, held | SYS_RIGHT_DUPLICATE);
    state.request.op = SYS_OP_CAP_CLONE;
    state.request.b = wanted;
}

/* An invalid clone must not consume a slot or start earlier work. */
static void refused_clone(int64_t error) {
    state.cloned = 0;
    compare(c_clone, shell_clone);
    initial.cloned = error;
    if (memcmp(&initial, &state, sizeof state))
        finish("refused clone had effects\n");
}

static void clone_cases(void) {
    chain(2, false, false);
    clone_source(SPACE, SYS_RIGHT_READ, SYS_RIGHT_SNAPSHOT);
    caller->share.limit = 8;
    state.parent.limit = 16;
    uint64_t source = state.request.a;
    state.request.a = SYS_HANDLE(2ULL, 1);
    refused_clone(SYS_E_INVALID);
    state.request.a = source;
    state.request.b |= 1ULL << 63;
    refused_clone(SYS_E_RIGHTS);
    state.request.b = SYS_RIGHT_SNAPSHOT;
    state.parent.bytes = share_limit(&state.parent) - state.parent.below;
    refused_clone(SYS_E_FULL);
    state.parent.bytes = 0;

    /* Drop the clone first. This refunds the new slot and the queued
     * snapshot, but the source remains charged through all three passes. */
    uint64_t before = state.parent.below;
    compare(c_clone, shell_clone);
    if (state.cloned != (int64_t)SYS_HANDLE(2ULL, 2) || !state.slots[2].charged
        || state.slots[2].rights != SYS_RIGHT_SNAPSHOT || objects[SPACE].snapshot_holds != 2
        || caller->share.objects != 3 || caller->share.parent != &state.parent
        || state.payer[OWNER].objects != 6 || state.payer[OWNER].queues != 2
        || state.parent.below != before + objects_charge(1) || state.neffects)
        finish("wrong snapshot clone\n");
    request_drop((uint64_t)state.cloned);
    compare(c_close, shell_close);
    if (state.result || state.parent.below != objects_charge(1) || caller->share.objects != 1
        || caller->share.parent != &state.parent || state.payer[OWNER].parent
        || !state.slots[1].charged || objects[SPACE].snapshot_holds || object_live != 2)
        finish("wrong snapshot refund\n");
    refused_drop();
    request_drop(source);
    compare(c_close, shell_close);
    if (state.result || state.parent.below || caller->share.objects || caller->share.parent
        || objects[SPACE].holds != 1)
        finish("wrong source refund\n");
}

static void cloning(bool mixed) {
    drop_queues(mixed);
    clone_source(2, SYS_RIGHT_RECV | SYS_RIGHT_SEND, mixed ? SYS_RIGHT_SEND : SYS_RIGHT_RECV);
    if (mixed)
        caller->caps.next_generation = SYS_HANDLE_GENERATION_MAX;
    append(SYS_OP_CAP_CLONE, 0, state.request.a, state.request.b);
    append(SYS_OP_CAP_DROP, 0, state.request.a, 0);
    append(SYS_OP_CAP_DROP, 1, 0, 0);
}

/* Compare after each operation. Then time one call over all three
 * against the same final bytes, including both notification requests. */
static void clone_samples(void) {
    for (uint32_t mixed = 0; mixed <= 1; mixed++) {
        cloning(mixed);
        uint64_t source = state.request.a;
        uint64_t generation = caller->caps.next_generation;
        compare(c_clone, shell_clone);
        if (state.cloned != (int64_t)SYS_HANDLE(generation, 2) || state.neffects
            || state.slots[2].rights != state.request.b || objects[2].holds != 2
            || objects[2].recv_count != 1 || state.receivers[0].recv_held != 2 - mixed
            || objects[2].senders != 1 + mixed || object_queue(2)->count != 1)
            finish("wrong channel clone\n");
        request_drop(source);
        compare(c_close, shell_close);
        if (state.result || state.slots[1].generation || objects[2].holds != 1
            || state.closed != (mixed ? ENDPOINT_NO_RECEIVERS : ENDPOINT_NO_SENDERS)
            || !state.neffects || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
            finish("wrong source drop\n");
        if (mixed) {
            if (!objects[2].discarded || object_queue(2)->count || pool_taken[0]
                || state.effects[0].kind != CLIPBOARD_CLOSED || objects[3].holds)
                finish("sender clone kept the queue\n");
        } else if (
            objects[2].discarded || object_queue(2)->count != 1 || pool_taken[0] != 3
            || state.neffects != 2 || state.effects[0].kind != OFFER || state.effects[0].index != 3
            || state.receivers[0].recv_held != 1)
        {
            finish("receiver clone lost the queue\n");
        }
        uint32_t next = state.neffects;
        request_drop((uint64_t)state.cloned);
        compare(c_close, shell_close);
        uint32_t kept = mixed ? OBJECTS + 1 : 0;
        if (state.result || state.closed != (mixed ? ENDPOINT_NO_SENDERS : ENDPOINT_NO_RECEIVERS)
            || caller->caps.free != CAP_STEP - 1 || caller->caps.free_first != 2
            || state.slots[2].object != 1 || caller->caps.next_generation != (mixed ? 1 : 3)
            || caller->caps.records_first || caller->caps.receiver_free != state.receivers
            || state.neffects <= next
            || state.effects[next].kind != (mixed ? OFFER : CLIPBOARD_CLOSED)
            || state.effects[state.neffects - 1].kind != STORE_NOTIFY || objects[2].kind
            || object_live != 2 + 2 * kept || io_reserved != kept * SYS_CHANNEL_DEPTH
            || caller->share.objects || caller->share.parent || state.payer[BINDER].objects
            || state.payer[OWNER].objects != 2 * kept || state.payer[OWNER].queues != kept
            || state.payer[OWNER].parent != (kept ? &state.parent : NULL)
            || state.parent.below != share_held(&state.payer[OWNER]) || state.work || state.unbound
            || state.unheld || pool_taken[0])
            finish("wrong clone teardown\n");
        print_str(BEDROCK_STDERR, mixed ? "clone_mixed " : "clone_chain ");
        /* The two checked drops returned zero. Compare the stream
         * against the three separately checked operations above. */
        expected.results[0] = state.cloned;
        expected.completed = 3;
        pairs(c_stream, shell_stream, cloning, mixed, 1);
        refused_drop();
    }
}

/* Reuse slot 2 twenty-nine times before a clone of a clone. A
 * reference to the first occupant cannot drop the current one. */
static void stream_input(bool space) {
    if (space) {
        chain(2, false, false);
        clone_source(SPACE, SYS_RIGHT_READ, SYS_RIGHT_SNAPSHOT);
        caller->share.limit = 8;
        state.parent.limit = 16;
    } else {
        drop_queues(false);
        clone_source(2, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_RIGHT_RECV);
    }
    uint64_t h = state.request.a;
    if (space) {
        for (uint32_t i = 0; i < STREAM_LIMIT; i += 8) {
            append(SYS_OP_CAP_CLONE, 0, h, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE);
            append(SYS_OP_CAP_CLONE, i + 1, 0, SYS_RIGHT_SNAPSHOT);
            append(SYS_OP_CAP_CLONE, i + 2, 0, SYS_RIGHT_READ);
            append(SYS_OP_CAP_DROP, i + 1, 0, 0);
            append(SYS_OP_CAP_DROP, i + 1, 0, 0);
            append(SYS_OP_CAP_DROP, i + 3, 0, 0);
            append(SYS_OP_CAP_DROP, i + 2, 0, 0);
            append(SYS_OP_CAP_DROP, i + 7, 0, 0);
        }
    } else {
        for (uint32_t i = 0; i < STREAM_LIMIT - 6; i += 2) {
            append(SYS_OP_CAP_CLONE, 0, h, SYS_RIGHT_RECV);
            append(SYS_OP_CAP_DROP, i + 1, 0, 0);
        }
        append(SYS_OP_CAP_CLONE, 0, h, SYS_RIGHT_RECV | SYS_RIGHT_DUPLICATE);
        append(SYS_OP_CAP_CLONE, 59, 0, SYS_RIGHT_RECV);
        append(SYS_OP_CAP_DROP, 1, 0, 0);
        append(SYS_OP_CAP_DROP, 0, h, 0);
        append(SYS_OP_CAP_DROP, 59, 0, 0);
        append(SYS_OP_CAP_DROP, 60, 0, 0);
    }
}

static void stream_samples(void) {
    for (uint32_t space = 0; space <= 1; space++) {
        /* Compare all intermediate states outside the timer. */
        for (uint32_t n = 1; n <= STREAM_LIMIT; n++) {
            stream_input(space);
            state.count = n;
            compare(c_stream, shell_stream);
            if (state.completed != n)
                finish("short stream\n");
        }
        const int64_t* r = state.results;
        if (space) {
            for (uint32_t i = 0; i < STREAM_LIMIT; i += 8)
                if (r[i] <= 0 || r[i + 1] <= 0 || r[i + 2] != SYS_E_RIGHTS || r[i + 3]
                    || r[i + 4] != SYS_E_INVALID || r[i + 5] != SYS_E_INVALID || r[i + 6]
                    || r[i + 7] != SYS_E_INVALID)
                    finish("wrong Space stream result\n");
            if (!state.slots[1].charged || caller->share.objects != 1
                || state.parent.below != objects_charge(1) || objects[SPACE].snapshot_holds
                || object_live != 2 || caller->caps.free != CAP_STEP - 2)
                finish("wrong stream charge\n");
        } else {
            for (uint32_t i = 0; i < 58; i += 2)
                if (r[i] != (int64_t)SYS_HANDLE(2ULL + i / 2, 2) || r[i + 1])
                    finish("wrong reused slot\n");
            if (r[58] != (int64_t)SYS_HANDLE(31ULL, 2) || r[59] != (int64_t)SYS_HANDLE(32ULL, 3)
                || r[60] != SYS_E_INVALID || r[61] || r[62] || r[63] || object_live != 2
                || state.parent.below || caller->caps.free != CAP_STEP - 1 || pool_taken[0]
                || io_reserved || state.work || state.unbound || state.unheld)
                finish("wrong stream teardown\n");
        }
        print_str(BEDROCK_STDERR, space ? "stream_space " : "stream_channel ");
        pairs(c_stream, shell_stream, stream_input, space, STREAM_LIMIT);
    }
}

/* A broken private binding is fatal, unlike a refused submission.
 * Keep the first two results and do not touch the fourth operation. */
static void broken_stream(void) {
    cloning(false);
    append(SYS_OP_CAP_DROP, 1, 0, 0);
    bound_lists[1].count = 0;
    if (shell_stream() != -1 || state.completed != 2
        || state.results[0] != (int64_t)SYS_HANDLE(2ULL, 2) || state.results[1]
        || state.slots[2].generation || state.unbound != 2 || list.turns[0].action
        || !state.neffects || state.effects[state.neffects - 1].kind == STORE_NOTIFY)
        finish("continued stream after bad binding\n");
}

static void stream_edges(void) {
    stream_input(false);
    state.count = 0;
    compare(c_stream, shell_stream);
    if (memcmp(&initial, &state, sizeof state))
        finish("empty stream changed state\n");
    state.count = STREAM_LIMIT + 1;
    initial.count = state.count;
    if (c_stream() != -1 || shell_stream() != -1)
        finish("accepted overlong stream\n");
    snapshot();
    if (memcmp(&initial, &state, sizeof state))
        finish("overlong stream changed state\n");

    state.count = 0;
    uint64_t h = state.request.a;
    append(SYS_OP_CAP_DROP, 1, 0, 0);
    append(SYS_OP_CAP_CLONE, UINT32_MAX, 0, SYS_RIGHT_RECV);
    append(SYS_OP_CAP_CLONE, 0, h, SYS_RIGHT_RECV);
    append(SYS_OP_CAP_DROP, 3, h, 0);
    append(UINT32_MAX, 3, 0, 0);
    append(SYS_OP_CAP_DROP, 3, 0, 1);
    append(SYS_OP_CAP_CLONE, 0, h, 1ULL << 63);
    append(SYS_OP_CAP_DROP, 3, 0, 0);
    state.ops[7].slot.flags = 1;
    append(SYS_OP_CAP_DROP, 3, 0, 0);
    compare(c_stream, shell_stream);
    const int64_t want[] = {
        SYS_E_INVALID, SYS_E_INVALID, SYS_HANDLE(2ULL, 2),
        SYS_E_INVALID, SYS_E_INVALID, SYS_E_INVALID,
        SYS_E_RIGHTS,  SYS_E_INVALID, 0
    };
    if (state.completed != 9 || memcmp(state.results, want, sizeof want) || state.neffects != 1
        || state.effects[0].kind != STORE_NOTIFY || objects[2].receivers != 1
        || objects[2].discarded)
        finish("bad stream refusal\n");

    stream_input(false);
    state.count = 0;
    for (uint32_t i = 0; i < STREAM_LIMIT; i++)
        append(SYS_OP_CAP_CLONE, 0, h, SYS_RIGHT_RECV);
    compare(c_stream, shell_stream);
    if (state.completed != STREAM_LIMIT || objects[2].receivers != STREAM_LIMIT + 1
        || state.receivers[0].recv_held != STREAM_LIMIT + 1 || state.neffects)
        finish("wrong full clone stream\n");
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    side_bytes = 24;
    directed();
    invalid();
    connected();
    invalid_handoff();
    for (uint32_t cascade = 0; cascade <= 1; cascade++) {
        batch(cascade);
        compare(c_discard, shell_discard);
        if (state.work || io_first || caller->share.objects || caller->share.parent
            || state.parent.below || objects[SPACE].holds != 1 || objects[SPACE].snapshot_holds)
            finish("incomplete discard\n");
        for (uint32_t i = 0; i < RECORDS / 64; i++)
            if (io_used[i])
                finish("record still in use\n");
        print_str(BEDROCK_STDERR, cascade ? "cascade " : "buffered ");
        pairs(c_discard, shell_discard, batch, cascade, RECORDS);
    }
    for (uint32_t kept = 0; kept <= 1; kept++) {
        cycle(kept);
        compare(c_collect, shell_collect);
        if (state.lost != (kept ? 0 : ENDPOINTS) || state.found != (kept ? ENDPOINTS : 0)
            || state.neffects != (kept ? 0 : 6 * ENDPOINTS))
            finish("wrong cycle counts\n");
        print_str(BEDROCK_STDERR, kept ? "kept " : "orphan ");
        pairs(c_collect, shell_collect, cycle, kept, 1);
    }
    finish_cases();
    for (uint32_t held = 0; held <= 1; held++) {
        pipeline(held);
        compare(c_finish, shell_finish);
        uint32_t left = held ? 2 * OBJECTS : 0;
        if (!state.neffects || state.work || state.unbound || state.unheld || pool_taken[0]
            || object_live != 2 + 2 * left || io_reserved != left * SYS_CHANNEL_DEPTH
            || state.payer[OWNER].objects != 2 * left || state.payer[BINDER].objects
            || state.effects[state.neffects - 1].kind != STORE_NOTIFY)
            finish("incomplete mailbox pass\n");
        print_str(BEDROCK_STDERR, held ? "retain " : "retire ");
        pairs(c_finish, shell_finish, pipeline, held, 1);
    }
    sweep_cases();
    invalid_sweep();
    sweep_samples();
    drop_cases();
    invalid_close();
    drop_samples();
    clone_cases();
    clone_samples();
    stream_edges();
    broken_stream();
    stream_samples();
    finish("discard comparison passed\n");
}
