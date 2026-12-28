/* After the last drop and type-specific cleanup. Only table and backing
 * release are under test. No cells, store, VM or concurrent writers. */
#include "bedrock/cap.c"
#include "bedrock/mem.h"
#include "bedrock/test/trial.h"

int bedrock_locked(void) {
    return 1;
}
_Noreturn void host_exit_group(int64_t code) {
    linux_exit_group(code);
}

uint64_t room_page(void) {
    return SYS_PAGE_SIZE;
}

uint64_t room_shared_absent(const uint8_t* at, uint64_t size) {
    (void)at;
    (void)size;
    finish("unexpected pool recount\n");
}

static uint8_t* deferred;
static uint64_t length;
void            bedrock_unmap_later(uint8_t* mapping, uint64_t size) {
    if (!mapping || deferred)
        finish("bad deferred unmap\n");
    deferred = mapping;
    length = size;
}

struct release {
    uint64_t bits, result, bytes, taken;
    uint32_t kind, holds, peer_holds, live;
    uint32_t low, made, owned, objects;
    uint32_t queues, reserved, slots, depth;
};
_Static_assert(
    sizeof(struct release) == 80 && SYS_OBJ_MEMORY == 1 && SYS_OBJ_CHANNEL == 2
        && SYS_OBJ_SPACE == 3,
    "object_release.g");
enum { KEEP = 1, FREE, SKIP, DONE };
extern void     g_object_release(struct release*, uint32_t);
typedef int64_t attempt(uint32_t, struct share*);
extern int64_t  probe_abi(uint32_t, struct share*, void*, attempt*);

static __attribute__((noinline)) int64_t c_release(uint32_t i, struct share* s) {
    if (!object_unheld(i))
        return 0;
    if (objects[i].kind == SYS_OBJ_CHANNEL)
        return endpoint_pair_free(i, s) != 0;
    object_free(i, s);
    return 1;
}

static void drained(const struct object* o) {
    if (o->senders || o->receivers || o->recv_count || o->recv_first || o->queue.count
        || o->queue.room_slot)
        bug("release before drain");
}

/* The shell owns the pool and mapping pointers. G gets the charge in
 * bytes and never sees an address into the fixture. */
static void give_back(struct object* o, uint64_t taken) {
    if (o->mapping) {
        if (o->owed > large_owed)
            bug("bad extent debt");
        large_owed -= o->owed;
        bedrock_unmap_later(o->mapping, taken);
    } else {
        pool_give((uint64_t)(o->host - pool) / SYS_MAP_ALIGN, taken / SYS_MAP_ALIGN);
    }
}

/* -1 means the private record did not complete. Only the isolated
 * tests can observe this invariant failure and inspect the old state. */
static __attribute__((noinline)) int64_t shell_release(uint32_t i, struct share* s) {
    locked();
    struct object* o = object_at(i);
    share_check(o->owner, s);
    if (o->kind == SYS_OBJ_MEMORY && o->bound)
        bug("bound Memory outside trial");
    struct release x = {
        .kind = o->kind,
        .live = object_live,
        .low = free_low,
        .made = object_made,
        .taken = o->kind == SYS_OBJ_MEMORY ? object_memory_charge(o) : 0,
        .owned = s != NULL,
        .objects = s ? s->objects : 0,
        .queues = s ? s->queues : 0,
        .bytes = s ? s->bytes : 0,
        .slots = io_reserved,
        .depth = SYS_CHANNEL_DEPTH,
    };
    struct object* p = NULL;
    uint64_t       peer_bits = 0;
    if (o->kind == SYS_OBJ_CHANNEL) {
        p = object_at(o->peer);
        if (p == o || p->kind != SYS_OBJ_CHANNEL || p->peer != i || p->owner != o->owner)
            bug("bad Channel peer");
        x.bits = free_map[o->peer / 64];
        x.holds = p->holds;
        x.peer_holds = o->holds;
        x.reserved = p->queue.reserved;
        g_object_release(&x, o->peer);
        if (x.result != FREE)
            return x.result == KEEP ? 0 : -1;
        drained(p);
        drained(o);
        peer_bits = x.bits;
        x.result = 0;
        x.peer_holds = p->holds;
        x.reserved = o->queue.reserved;
    }
    x.bits = p && o->peer / 64 == i / 64 ? peer_bits : free_map[i / 64];
    x.holds = o->holds;
    g_object_release(&x, i);
    if (x.result != FREE)
        return !p && x.result == KEEP ? 0 : -1;
    if (o->kind == SYS_OBJ_MEMORY)
        give_back(o, x.taken);
    if (s) {
        uint64_t before = share_held(s);
        s->objects = x.objects;
        s->queues = x.queues;
        s->bytes = x.bytes;
        chain_sub(s->parent, before - share_held(s));
        share_unhang_empty(s);
    }
    if (p) {
        io_reserved = x.slots;
        uint64_t span = io_span(io_reserved);
        if (io_owed > span)
            io_owed = span;
        free_map[o->peer / 64] = peer_bits;
        memset(p, 0, sizeof *p);
    }
    free_map[i / 64] = x.bits;
    free_low = x.low;
    object_live = x.live;
    memset(o, 0, sizeof *o);
    return 1;
}

enum { N = 16384, PAYERS = 2 };
static struct object rows[N];
static struct share  owner, parent;
static _Alignas(SYS_MAP_ALIGN) uint8_t pages[3 * SYS_MAP_ALIGN];

static void reset_table(uint32_t n) {
    objects = rows;
    object_top = object_made = object_live = n;
    free_low = n / 64;
    memset(rows, 0, n * sizeof *rows);
    memset(free_map, 0, sizeof free_map);
    memset(&owner, 0, sizeof owner);
    memset(&parent, 0, sizeof parent);
    io_reserved = 0;
    io_owed = 0;
}

static void channel(uint32_t a, uint32_t b, uint32_t who, uint32_t directions) {
    rows[a] = (struct object){
        .kind = SYS_OBJ_CHANNEL,
        .peer = b,
        .owner = who,
        .discarded = 1,
        .queue.reserved = (directions & CHANNEL_TO_FIRST) != 0
    };
    rows[b] = (struct object){
        .kind = SYS_OBJ_CHANNEL,
        .peer = a,
        .owner = who,
        .discarded = 1,
        .queue.reserved = (directions & CHANNEL_TO_SECOND) != 0
    };
}

struct example {
    uint32_t kind, index, peer, directions;
    bool     owned, large, held, peer_held;
};

static struct share* setup(struct example e) {
    reset_table(OBJECT_STEP);
    for (uint32_t i = 0; i < OBJECT_STEP; i++)
        rows[i] =
            (struct object){ .kind = SYS_OBJ_SPACE, .holds = 1, .owner = OBJECT_OWNER_BEDROCK };
    pool = pages;
    memset(pages, 0xab, sizeof pages);
    pool_taken[0] = pool_whole[0] = 0;
    pool_owed = 0;
    pool_kept = false;
    deferred = NULL;
    large_owed = length = 0;
    uint32_t       who = e.owned ? 0 : OBJECT_OWNER_BEDROCK;
    struct object* o = &rows[e.index];
    *o = (struct object){ .kind = e.kind, .owner = who, .holds = e.held };
    if (e.kind == SYS_OBJ_MEMORY) {
        o->host = pool + SYS_MAP_ALIGN;
        o->size = SYS_PAGE_SIZE;
        if (e.large) {
            o->mapping = pages;
            o->size += SYS_BLOCK_SIZE;
            large_owed = o->owed = SYS_BLOCK_SIZE;
        } else {
            pool_taken[0] = 2;
            pool_whole[0] = 1;
        }
    } else if (e.kind == SYS_OBJ_CHANNEL) {
        channel(e.index, e.peer, who, e.directions);
        o->holds = e.held;
        rows[e.peer].holds = e.peer_held;
        io_reserved = (o->queue.reserved + rows[e.peer].queue.reserved) * SYS_CHANNEL_DEPTH;
        io_owed = io_span(io_reserved);
    }
    if (!e.owned)
        return NULL;
    owner.parent = &parent;
    share_add(&owner, SHARE_OBJECTS, e.kind == SYS_OBJ_CHANNEL ? 2 : 1);
    if (io_reserved)
        share_add(&owner, SHARE_QUEUES, io_reserved / SYS_CHANNEL_DEPTH);
    if (e.kind == SYS_OBJ_MEMORY)
        share_add(&owner, SHARE_BYTES, object_memory_charge(o));
    return &owner;
}

/* The last worklist in mailbox_discard. No allocation or index reuse
 * between pops. The trace stops before store_notify. */
struct turn {
    uint32_t index, action;
};
static struct worklist {
    struct share payers[PAYERS];
    uint32_t     pending[N];
    struct turn  turns[N];
} list;

struct teardown {
    uint64_t work, action;
    uint32_t made, index, kind, holds;
    uint32_t peer, peer_kind, back, peer_holds;
    uint32_t owner, peer_owner, senders, receivers;
    uint32_t listed, queued;
};
_Static_assert(sizeof(struct teardown) == 72 && SYS_OBJ_CHANNEL == 2, "endpoint_teardown.g");
extern void g_endpoint_teardown(struct teardown*);

static struct share* payer(struct share* shares, uint32_t who) {
    if (who == OBJECT_OWNER_BEDROCK)
        return NULL;
    if (who >= PAYERS)
        finish("bad endpoint owner\n");
    return &shares[who];
}

static __attribute__((noinline)) int64_t c_teardown(uint32_t count, struct share* shares) {
    if (count > object_made || object_made > N)
        finish("C worklist bound\n");
    uint32_t i = 0;
    while (count) {
        uint32_t e = list.pending[--count];
        uint32_t action = SKIP;
        if (endpoint_unheld(e)) {
            struct share* s = payer(shares, object_at(e)->owner);
            action = endpoint_pair_free(e, s) ? FREE : KEEP;
        }
        list.turns[i++] = (struct turn){ e, action };
    }
    return 1;
}

/* Supply both ends when present. Combine the drain checks across the
 * pair. G checks the peer relation before using those counts. */
static bool supply(struct teardown* x) {
    if (x->work > N)
        return false;
    x->index = list.pending[x->work - 1];
    if (x->index >= x->made)
        return false;
    const struct object* o = &rows[x->index];
    x->kind = o->kind;
    x->holds = o->holds;
    x->owner = o->owner;
    x->peer = o->peer;
    if (o->kind != SYS_OBJ_CHANNEL || o->holds || x->peer >= x->made)
        return true;
    const struct object* p = &rows[x->peer];
    x->peer_kind = p->kind;
    if (p->kind != SYS_OBJ_CHANNEL)
        return true;
    x->back = p->peer;
    x->peer_holds = p->holds;
    x->peer_owner = p->owner;
    x->senders = o->senders | p->senders;
    x->receivers = o->receivers | p->receivers;
    x->listed = o->recv_count || p->recv_count || o->recv_first || p->recv_first;
    x->queued = o->queue.count || p->queue.count || o->queue.room_slot || p->queue.room_slot;
    return true;
}

static __attribute__((noinline)) int64_t shell_teardown(uint32_t count, struct share* shares) {
    locked();
    if (object_made > N)
        return -1;
    struct teardown x = { .work = count, .made = object_made };
    for (uint32_t i = 0; i <= object_made; i++) {
        if (x.work && !supply(&x))
            return -1;
        x.action = 0;
        g_endpoint_teardown(&x);
        if (!x.action)
            return -1;
        if (x.action == DONE) {
            if (x.work || i != count)
                finish("unfinished teardown\n");
            return 1;
        }
        if (i >= count || x.work != count - i - 1 || i >= N)
            finish("bad teardown pop\n");
        if (x.action == FREE) {
            if (shell_release(x.index, payer(shares, x.owner)) != 1)
                return -1;
        } else if (x.action != SKIP && x.action != KEEP) {
            finish("bad teardown action\n");
        }
        list.turns[i] = (struct turn){ x.index, (uint32_t)x.action };
    }
    finish("teardown step bound\n");
}

struct snapshot {
    struct worklist list;
    struct object   entries[N];
    struct share    payer, ancestor;
    uint64_t        map[N / 64], owed, taken, whole, pool_debt, large, size;
    uint32_t        low, live, top, made, slots;
    uint8_t*        unmap;
    bool            kept;
    uint8_t         data[sizeof pages];
};

static void capture(struct snapshot* x) {
    memcpy(&x->list, &list, sizeof list);
    memcpy(x->entries, rows, sizeof x->entries);
    memcpy(x->map, free_map, sizeof x->map);
    x->payer = owner;
    x->ancestor = parent;
    x->low = free_low;
    x->live = object_live;
    x->top = object_top;
    x->made = object_made;
    x->slots = io_reserved;
    x->owed = io_owed;
    x->taken = pool_taken[0];
    x->whole = pool_whole[0];
    x->pool_debt = pool_owed;
    x->kept = pool_kept;
    x->large = large_owed;
    x->unmap = deferred;
    x->size = length;
    memcpy(x->data, pages, sizeof pages);
}

static struct snapshot expected, actual;
static void            compare(struct example e) {
    bool          final = !e.held && !e.peer_held;
    struct share* s = setup(e);
    if (!final)
        capture(&actual);
    if (probe_abi(e.index, s, NULL, c_release) != final)
        finish("wrong C release\n");
    capture(&expected);
    if (!final && memcmp(&expected, &actual, sizeof actual))
        finish("C changed held object\n");
    s = setup(e);
    if (probe_abi(e.index, s, NULL, shell_release) != final)
        finish("wrong G release\n");
    capture(&actual);
    if (memcmp(&expected, &actual, sizeof actual))
        finish("wrong release state\n");
    if (!final)
        return;
    uint32_t first = e.kind == SYS_OBJ_CHANNEL && e.peer < e.index ? e.peer : e.index;
    if (owner.parent || share_held(&owner) || parent.below || io_reserved || io_owed
        || object_new(SYS_OBJ_SPACE, OBJECT_OWNER_BEDROCK, NULL) != &rows[first])
        finish("wrong refund or first reuse\n");
    if (e.kind == SYS_OBJ_CHANNEL) {
        uint32_t next = first == e.index ? e.peer : e.index;
        if (endpoint_unheld(next)
            || object_new(SYS_OBJ_SPACE, OBJECT_OWNER_BEDROCK, NULL) != &rows[next])
            finish("wrong peer reuse\n");
    }
}

static void invalid(void) {
    struct share* s = setup((struct example){
        .kind = SYS_OBJ_CHANNEL,
        .index = 63,
        .peer = 64,
        .directions = CHANNEL_BOTH,
        .owned = true });
    /* Enough for the peer but not the endpoint. Neither may be published. */
    io_reserved = SYS_CHANNEL_DEPTH;
    capture(&expected);
    if (shell_release(63, s) != -1)
        finish("accepted short reservation\n");
    capture(&actual);
    if (memcmp(&expected, &actual, sizeof actual))
        finish("partial pair release\n");
    struct release x = {
        .kind = SYS_OBJ_MEMORY,
        .made = 64,
        .live = 1,
        .owned = 1,
        .objects = 1,
        .taken = SYS_MAP_ALIGN,
        .bytes = SYS_MAP_ALIGN - 1
    };
    g_object_release(&x, 0);
    if (x.result)
        finish("accepted short byte charge\n");
    x.bytes++;
    g_object_release(&x, 64);
    if (x.result)
        finish("accepted past the table\n");
    x.bits = 1;
    g_object_release(&x, 0);
    if (x.result)
        finish("accepted already free\n");
}

/* One indirect call site. Reset and check the entire batch outside the timer. */
static __attribute__((noinline)) uint64_t sample(attempt* run, uint32_t step) {
    reset_table(N);
    struct share* s = step == 2 ? &owner : NULL;
    if (s) {
        owner.parent = &parent;
        share_add(&owner, SHARE_OBJECTS, N);
        for (uint32_t i = 0; i < N; i += 2)
            channel(i, i + 1, 0, CHANNEL_BOTH);
        share_add(&owner, SHARE_QUEUES, N);
        io_reserved = N * SYS_CHANNEL_DEPTH;
        io_owed = io_span(io_reserved);
    } else {
        for (uint32_t i = 0; i < N; i++)
            rows[i] =
                (struct object){ .kind = SYS_OBJ_SPACE, .owner = OBJECT_OWNER_BEDROCK, .space = i };
    }
    uint64_t start = ticks();
    for (uint32_t i = 0; i < N; i += step)
        if (run(i, s) != 1)
            finish("release refused\n");
    uint64_t elapsed = ticks() - start;
    if (object_live || free_low || object_made != N || object_top != N || io_reserved || io_owed
        || owner.parent || share_held(&owner) || parent.below)
        finish("wrong final counts\n");
    for (uint32_t i = 0; i < N / 64; i++)
        if (free_map[i] != UINT64_MAX)
            finish("missing free bit\n");
    static const struct object zero;
    for (uint32_t i = 0; i < N; i++)
        if (memcmp(&rows[i], &zero, sizeof zero))
            finish("uncleared entry\n");
    return elapsed;
}

static void pair(uint32_t a, uint32_t b, uint32_t who, uint32_t directions) {
    channel(a, b, who, directions);
    uint32_t queues = rows[a].queue.reserved + rows[b].queue.reserved;
    io_reserved += queues * SYS_CHANNEL_DEPTH;
    struct share* s = payer(list.payers, who);
    if (s) {
        s->parent = &parent;
        share_add(s, SHARE_OBJECTS, 2);
        share_add(s, SHARE_QUEUES, queues);
    }
}

static void mixed(void) {
    reset_table(OBJECT_STEP);
    memset(&list, 0, sizeof list);
    for (uint32_t i = 0; i < OBJECT_STEP; i++)
        rows[i] =
            (struct object){ .kind = SYS_OBJ_SPACE, .holds = 1, .owner = OBJECT_OWNER_BEDROCK };
    pair(63, 64, 0, CHANNEL_BOTH);
    pair(0, OBJECT_STEP - 1, OBJECT_OWNER_BEDROCK, CHANNEL_TO_FIRST);
    pair(1, 2, 1, CHANNEL_TO_SECOND);
    pair(4, 5, 1, CHANNEL_BOTH);
    object_hold(5, SYS_RIGHT_SEND);
    io_owed = io_span(io_reserved);
    const uint32_t pending[] = { 63, 0, 4, 1, 64, OBJECT_STEP - 1 };
    memcpy(list.pending, pending, sizeof pending);
}

static void check_teardown(void) {
    capture(&actual);
    if (memcmp(&expected, &actual, sizeof actual))
        finish("wrong teardown order or state\n");
}

static void compare_teardown(void (*setup_list)(void), uint32_t count) {
    setup_list();
    if (probe_abi(count, list.payers, NULL, c_teardown) != 1)
        finish("bad C teardown\n");
    capture(&expected);
    setup_list();
    if (probe_abi(count, list.payers, NULL, shell_teardown) != 1)
        finish("bad G teardown\n");
    check_teardown();
}

static void refused(uint32_t count) {
    capture(&expected);
    if (shell_teardown(count, list.payers) != -1)
        finish("accepted broken endpoint\n");
    check_teardown();
}

static void teardown_cases(void) {
    compare_teardown(mixed, 0);
    compare_teardown(mixed, 6);
    const struct turn order[] = {
        { OBJECT_STEP - 1, FREE }, { 64, FREE }, { 1, FREE }, { 4, KEEP }, { 0, SKIP }, { 63, SKIP }
    };
    if (memcmp(order, list.turns, sizeof order) || object_live != OBJECT_STEP - 6
        || list.payers[0].parent || list.payers[1].objects != 2 || list.payers[1].queues != 2
        || io_reserved != 2 * SYS_CHANNEL_DEPTH || io_owed != io_span(io_reserved)
        || rows[5].senders != 1
        || object_new(SYS_OBJ_SPACE, OBJECT_OWNER_BEDROCK, NULL) != &rows[0])
        finish("wrong paired teardown\n");

    mixed();
    refused(object_made + 1);
    list.pending[0] = object_made;
    refused(1);
    list.pending[0] = 63;
    rows[63].peer = object_made;
    refused(1);
    rows[63].peer = 63;
    refused(1);
    rows[63].peer = 64;
    rows[64].peer = 1;
    refused(1);
    rows[64].peer = 63;
    rows[64].owner = 1;
    refused(1);
    rows[64].owner = 0;
    rows[64].senders = 1;
    refused(1);
    rows[64].senders = 0;
    rows[63].recv_count = 1;
    refused(1);
    rows[63].recv_count = 0;
    rows[64].queue.count = 1;
    refused(1);
    rows[64].queue.count = 0;
    rows[63].queue.room_slot = 1;
    refused(1);
    rows[63].queue.room_slot = 0;
    io_reserved = SYS_CHANNEL_DEPTH;
    refused(1);

    /* The entry above a broken pair has already been consumed. */
    mixed();
    rows[64].receivers = 1;
    if (shell_teardown(2, list.payers) != -1 || list.turns[0].action != FREE || list.turns[1].action
        || rows[0].kind || rows[OBJECT_STEP - 1].kind || rows[63].kind != SYS_OBJ_CHANNEL
        || rows[64].kind != SYS_OBJ_CHANNEL || object_live != OBJECT_STEP - 2)
        finish("wrong partial teardown\n");
}

static void prepare_pairs(bool held) {
    reset_table(N);
    memset(&list, 0, sizeof list);
    for (uint32_t i = 0; i < N; i += 2) {
        pair(i, i + 1, i / 2 % PAYERS, CHANNEL_BOTH);
        if (held) {
            object_hold(i + 1, SYS_RIGHT_SEND);
            list.pending[i / 2] = i;
        } else {
            list.pending[i] = i;
            list.pending[i + 1] = i + 1;
        }
    }
    io_owed = io_span(io_reserved);
}

static void both(void) {
    prepare_pairs(false);
}

static void held(void) {
    prepare_pairs(true);
}

static __attribute__((noinline)) uint64_t
time_teardown(attempt* run, void (*setup_list)(void), uint32_t count) {
    setup_list();
    uint64_t start = ticks();
    int64_t  result = run(count, list.payers);
    uint64_t elapsed = ticks() - start;
    if (result != 1)
        finish("teardown refused\n");
    check_teardown();
    return elapsed;
}

static void batch(void (*setup_list)(void), uint32_t count) {
    compare_teardown(setup_list, count);
    uint32_t left = count == N ? 0 : N;
    if (object_live != left || io_reserved != left * SYS_CHANNEL_DEPTH)
        finish("wrong remaining endpoints\n");
    print_str(BEDROCK_STDERR, count == N ? "both " : "held ");
    begin_samples(1);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = time_teardown(i & 1 ? shell_teardown : c_teardown, setup_list, count);
        uint64_t next = time_teardown(i & 1 ? c_teardown : shell_teardown, setup_list, count);
        print_pair(i, first, next);
    }
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    side_bytes = 24;
    compare((struct example){ .kind = SYS_OBJ_SPACE });
    compare((struct example){ .kind = SYS_OBJ_SPACE, .index = OBJECT_STEP - 1 });
    compare((struct example){ .kind = SYS_OBJ_MEMORY, .index = 63, .owned = true, .held = true });
    compare((struct example){ .kind = SYS_OBJ_MEMORY, .index = 63, .owned = true });
    compare((struct example){ .kind = SYS_OBJ_MEMORY, .index = 64, .owned = true, .large = true });
    compare((struct example){
        .kind = SYS_OBJ_CHANNEL,
        .index = 63,
        .peer = 64,
        .directions = CHANNEL_BOTH,
        .owned = true,
        .peer_held = true });
    compare((struct example){
        .kind = SYS_OBJ_CHANNEL,
        .index = 64,
        .peer = 63,
        .directions = CHANNEL_TO_FIRST,
        .owned = true,
        .held = true });
    for (uint32_t d = 0; d <= CHANNEL_BOTH; d++) {
        compare((struct example){
            .kind = SYS_OBJ_CHANNEL, .index = 63, .peer = 64, .directions = d, .owned = true });
        compare(
            (struct example){ .kind = SYS_OBJ_CHANNEL, .index = 63, .peer = 0, .directions = d });
    }
    invalid();
    for (uint32_t step = 1; step <= 2; step++) {
        print_str(BEDROCK_STDERR, step == 1 ? "space " : "pair ");
        begin_samples(N / step);
        for (uint32_t i = 0; i < 10; i++) {
            uint64_t first = sample(i & 1 ? shell_release : c_release, step);
            uint64_t next = sample(i & 1 ? c_release : shell_release, step);
            print_pair(i, first, next);
        }
    }
    teardown_cases();
    batch(both, N);
    batch(held, N / 2);
    finish("release comparison passed\n");
}
