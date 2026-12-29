/* Shared by the single-release and combined mailbox comparisons. */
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
enum { KEEP = 1, FREE, SKIP, TEARDOWN_DONE };
extern void g_object_release(struct release*, uint32_t);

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

/* The last worklist in mailbox_discard. No allocation or index reuse
 * between pops. The trace stops before store_notify. */
struct turn {
    uint32_t index, action;
};
static struct worklist {
    uint32_t    pending[N];
    struct turn turns[N];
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
    const struct object* o = &objects[x->index];
    x->kind = o->kind;
    x->holds = o->holds;
    x->owner = o->owner;
    x->peer = o->peer;
    if (o->kind != SYS_OBJ_CHANNEL || o->holds || x->peer >= x->made)
        return true;
    const struct object* p = &objects[x->peer];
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
        if (x.action == TEARDOWN_DONE) {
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
