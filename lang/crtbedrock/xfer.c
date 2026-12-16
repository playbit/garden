/* lang/crtbedrock/xfer.c: what crosses with a message, the capabilities' drop,
 * and the records of what arrives. The first part of the generated
 * runtime's side toward Bedrock (docs/lang.md 4, docs/mailbox.md 9), whose
 * design lang/crtbedrock.c says. Not a translation unit: lang/crtbedrock.c reads this
 * file with #embed and writes it into each program's C, behind the tables
 * and channel operations of lang/crt.c and before lang/crtbedrock/handles.c. */

/* Frame, input and revision channels live for the cell's lifetime. */
#define G_HELD_FOR_LIFE ((int32_t)1 << 30)

/* What the channel operations of lang/crt.c call stays out of line, as the
 * byte queue does: inlined, it grew g_send and the scheduler and cost the
 * round trip between two coroutines a nanosecond in ten
 * (docs/measurements/lang-a7-actors.md). */
#define G_COLD static __attribute__((noinline))

/* Why g_bedrock_msg did not send, when no close did it: Bedrock has no room for the
 * message or its capabilities and says nothing of when it will (clipboard,
 * network, or a cell at its pending limit), or Bedrock will not carry these
 * handles on this channel. A failed try names it (lang/cco.c try_fail). */
enum { G_NO_ROOM = 1, G_NO_WAY };
static uint8_t g_refused;

/* A spawn cannot return a send refusal to its caller. */
G_RT void g_require_xfer_room(void) {
    if (g_refused == G_NO_ROOM)
        G_FAIL("channel: Bedrock has no room to transfer the channel value\n");
}

/* A negative handle is a capability Bedrock refused the cell in an event, SYS_E_FULL in
 * its place (cell/sys.h, SYS_EVENT_MESSAGE): none to drop. */
static void g_bedrock_drop(uint64_t h) {
    if ((int64_t)h < 0) {
        return;
    }
    if (hcall(SYS_OP_CAP_DROP, h, 0, 0, 0, 0, 0) != 0) {
        G_FAIL("channel: Bedrock refused the drop of a capability\n");
    }
}

/* A raw Mailbox can arrive with messages already delivered for its handle.
 * Make it counted before releasing the grant. Only the messages already in
 * this CQ can then precede the first explicit read. Keep their bytes and
 * attachments with that handle until it is opened, read, moved or dropped. */
#if G_MAILBOX_GRANTS
struct g_standing {
    struct g_standing* next;
    uint64_t           port;
    uint32_t           size, ncaps;
    uint64_t           caps[SYS_MSG_CAPS];
    uint8_t            bytes[SYS_MSG_MAX];
};
_Static_assert(sizeof(struct g_standing) <= SYS_PAGE_SIZE, "one standing message per pool page");

static struct g_standing*  g_standing;
static struct g_standing*  g_standing_free;
static struct g_standing** g_mail_tail = &g_standing;

static int g_mail_waiting(int64_t port) {
    for (const struct g_standing* s = g_standing; s; s = s->next) {
        if (s->port == (uint64_t)port)
            return 1;
    }
    return 0;
}

static void g_mail_save(const struct sys_event* e) {
    struct g_standing* s = g_standing_free;
    if (s)
        g_standing_free = s->next;
    else if (!(s = cell_pool_run(1)))
        G_FAIL("mailbox: no RAM for a standing message\n");
    s->port = e->endpoint;
    s->size = e->size;
    s->ncaps = e->ncaps;
    memcpy(s->caps, e->caps, e->ncaps * sizeof(uint64_t));
    memcpy(s->bytes, e->payload, e->size);
    s->next = NULL;
    *g_mail_tail = s;
    g_mail_tail = &s->next;
}

static void g_mail_grant(int64_t port) {
    if (port <= 0 || hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_COUNTED, port, 0, 0, 0, 0, 0) < 0)
        return; /* A capability without RECV cannot have standing messages. */
    uint32_t k = 0;
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        const struct sys_event* e = cell_event_peek(k);
        if (!e)
            break;
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)port) {
            k++;
            continue;
        }
        g_mail_save(e);
        cell_event_remove(k);
    }
}

/* A saved message can itself carry a reader. Its traffic can arrive
 * before the application opens the outer Mailbox and imports that reader.
 * Stop further standing delivery at the first such event. */
static int g_mail_nested(const struct sys_event* e) {
    for (struct g_standing* s = g_standing; s; s = s->next) {
        for (uint32_t i = 0; i < s->ncaps; i++) {
            if (s->caps[i] != e->endpoint)
                continue;
            if (hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_COUNTED, e->endpoint, 0, 0, 0, 0, 0) < 0)
                G_FAIL("mailbox: cannot count an attached reader\n");
            g_mail_save(e);
            return 1;
        }
    }
    return 0;
}

static void g_mail_release(struct g_standing** at) {
    struct g_standing* s = *at;
    *at = s->next;
    if (!*at)
        g_mail_tail = at;
    s->next = g_standing_free;
    g_standing_free = s;
}

/* Only a grant with standing traffic takes pages. Each page is reused when
 * read or discarded. Handles include their generation. */
static const struct sys_event* g_mail_take(int64_t port) {
    for (struct g_standing** at = &g_standing; *at; at = &(*at)->next) {
        struct g_standing* s = *at;
        if (s->port != (uint64_t)port)
            continue;
        static struct sys_event e;
        e.endpoint = s->port;
        e.kind = SYS_EVENT_MESSAGE;
        e.size = s->size;
        e.ncaps = s->ncaps;
        memcpy(e.caps, s->caps, s->ncaps * sizeof(uint64_t));
        memcpy(e.payload, s->bytes, s->size);
        g_mail_release(at);
        return &e;
    }
    return NULL;
}

/* A saved grant precedes every message saved for its attachments. Mark
 * those messages for the same pass, so dropping a chain needs no recursion. */
static void g_mail_forget(int64_t port) {
    struct g_standing** at = &g_standing;
    while (*at) {
        struct g_standing* s = *at;
        if (s->port && s->port != (uint64_t)port) {
            at = &s->next;
            continue;
        }
        for (uint32_t i = 0; i < s->ncaps; i++) {
            for (struct g_standing* child = s->next; child; child = child->next) {
                if (child->port == s->caps[i])
                    child->port = 0;
            }
            g_bedrock_drop(s->caps[i]);
        }
        g_mail_release(at);
        g_untaken++;
    }
}
#else
    #define g_mail_nested(e)     0
    #define g_mail_waiting(port) 0
    #define g_mail_grant(port)   ((void)0)
    #define g_mail_take(port)    ((const struct sys_event*)0)
    #define g_mail_forget(port)  ((void)0)
#endif

static __attribute__((unused)) void g_mailbox_drop(int64_t h) {
    g_mail_forget(h);
    if (h > 0)
        g_bedrock_drop((uint64_t)h);
}

/* A MSG_RECV of n credits pushed: the next doorbell serves it, the WAIT's
 * when the cell has nothing else to do. cell/hcall.c keeps the slots of at
 * most SYS_CQ_ENTRIES pushed pulls between two doorbells, so the ring is
 * rung before one more. */
static void g_pull_push(int64_t h, uint32_t n) {
    if (g_pulls == SYS_CQ_ENTRIES) {
        hcall_flush();
        g_pulls = 0;
        g_rings++;
    }
    cell_msg_recv(h, n);
    g_pulls++;
}

/* A receiver has one delivery handle and a single credit limit in Bedrock.
 * Mark aliases at import so the common, single-handle pull stays local. */
static int g_count_reader(struct g_chan* ch) {
    int64_t result = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_COUNTED, ch->bedrock_r, 0, 0, 0, 0, 0);
    if (result < 0)
        return 0;
    ch->sole_port = result & 1;
    ch->receiver = (uint32_t)(result >> 1);
    for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
        struct g_chan* other = &g_chans[i];
        if (other != ch && other->live && other->bedrock_r && other->receiver == ch->receiver) {
            other->aliased = 1;
            ch->aliased = 1;
        }
    }
    return 1;
}

/* Aliases share one blocking credit. Another record can take a
 * delivery already posted for a waiter which left. */
static int g_deferred_pulls;

static void g_alias_pull(struct g_chan* ch) {
    for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
        struct g_chan* other = &g_chans[i];
        if (other->live && other->bedrock_r && other->receiver == ch->receiver && other->credits) {
            g_deferred_pulls = 1;
            return;
        }
    }
    g_pull_push(ch->bedrock_r, 1);
    ch->credits = 1;
    ch->asked = g_rings;
}

/* Subtract only unused demand. Credits include accepted messages still
 * in the CQ. A poll or explicit prefetch belongs to its own reader. */
G_COLD void g_bedrock_unwait(struct g_chan* ch) {
    struct g_chan* owner = ch;
    uint32_t       want = 0;
    if (ch->aliased) {
        for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
            struct g_chan* other = &g_chans[i];
            if (other == ch || !other->live || !other->bedrock_r || other->receiver != ch->receiver)
                continue;
            if (other->credits > other->polled)
                owner = other;
            for (int32_t n = other->recvq; n; n = g_node(n)->next)
                want++;
        }
    }
    if (owner->credits <= owner->polled)
        return;
    for (int32_t n = ch->recvq; n; n = g_node(n)->next)
        want++;
    if (want < owner->polled)
        want = owner->polled;
    if (owner->credits <= want)
        return;
    uint32_t surplus = owner->credits - want;
    int64_t  removed = hcall_flags(
        SYS_OP_MSG_RECV, SYS_RECV_CANCEL, owner->bedrock_r, surplus, 0, 0, 0, 0);
    if (removed < 0 || removed > surplus)
        G_FAIL("recv: Bedrock refused credit withdrawal\n");
    owner->credits -= (uint32_t)removed;
    g_pulls = 0;
    g_rings++;
}

/* One credit per parked receiver up to the CQ bound. A settling
 * record pulls once the queue has been read out. */
G_COLD void g_bedrock_pull(struct g_chan* ch) {
    if (ch->bedrock_r == 0 || g_recv_dead(ch) || ch->settling) {
        return;
    }
    if (ch->aliased) {
        if (ch->recvq)
            g_alias_pull(ch);
        return;
    }
    uint32_t want = 0;
    uint32_t most = SYS_CQ_ENTRIES;
    for (int32_t n = ch->recvq; n != 0 && want < most; n = g_node(n)->next) {
        want++;
    }
    if (ch->credits < want) {
        g_pull_push(ch->bedrock_r, want - ch->credits);
        ch->credits = want;
        ch->asked = g_rings;
    }
}

/* First message held aside from a full CQ to leave a slot for a wakeup.
 * It remains ahead of every ordinary event (g_bedrock_make_room). */
static struct sys_event* g_saved_message;

/* A shared pull can deliver to a handle whose last reader just left.
 * Once the handle has moved, been dropped or retired its pulls, Bedrock
 * can post nothing more for it. Keep already accepted messages in order,
 * routing them to a surviving alias. Unread CQ slots belong to this cell
 * (cell/sys.h, Protocol). Explicit polls stay with the original reader. */
static void g_reader_left(struct g_chan* ch, const struct g_xfer* moved) {
    if (!ch->aliased || ch->credits <= ch->polled)
        return;
    struct g_chan* next = NULL;
    for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
        struct g_chan* other = &g_chans[i];
        if (other == ch || !other->live || !other->bedrock_r || !other->readers
            || other->receiver != ch->receiver || g_recv_dead(other))
            continue;
        /* A single send can move several aliases out together. */
        if (moved) {
            uint32_t k = 0;
            while (k < moved->n && moved->caps[k].handle != (uint64_t)other->bedrock_r)
                k++;
            if (k != moved->n)
                continue;
        }
        next = other;
        if (other->recvq)
            break;
    }
    if (!next)
        return;
    uint32_t skip = ch->polled;
    for (uint32_t i = 0; i <= SYS_CQ_ENTRIES; i++) {
        const struct sys_event* e = i == 0 ? g_saved_message : cell_event_peek(i - 1);
        if (!e || e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)ch->bedrock_r)
            continue;
        if (skip) {
            skip--;
            continue;
        }
        ((struct sys_event*)e)->endpoint = (uint64_t)next->bedrock_r;
        if (!next->settling)
            next->credits++;
    }
    ch->credits = 0;
    if (next->recvq)
        g_bedrock_pull(next); /* replace an unused pull retired with the handle */
}

#if G_PREFETCH_BYTES
/* Request a batch from a counted byte channel. Start with a drained stash
 * and enough space for every requested message, so even a caller that
 * stops receiving cannot strand an unrelated event behind this batch. */
G_RT int g_bedrock_prefetch(struct g_chan* ch, int64_t count) {
    if (!ch->bedrock || !ch->bedrock_r || ch->events || g_recv_dead(ch) || count < 1 || ch->settling
        || count > SYS_CQ_ENTRIES)
        return 0;
    if (ch->credits || ch->count || g_mail_waiting(ch->bedrock_r))
        return 1;
    uint32_t room = (uint32_t)count * (uint32_t)g_entry(8 + SYS_MSG_MAX);
    uint32_t off = ch->off;
    if (ch->room < room) {
        /* A full byte batch must leave all ordinary channel storage available.
         * This stash is empty, so it can reuse its own extent when growing. */
        uint32_t start = G_CHANNEL_BYTES_MAX + G_INPUT_STASH_BYTES;
        off = g_arena_find(start, start + G_PREFETCH_BYTES, room, ch);
        if (off == UINT32_MAX)
            return 0;
    }
    int64_t n = count;
    if (ch->sole_port) {
        /* Only this reader can have credit. The batch can receive future
         * arrivals while the cell runs, and the next WAIT flushes the pull. */
        g_pull_push(ch->bedrock_r, (uint32_t)count);
        ch->asked = g_rings;
    } else {
        n = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, ch->bedrock_r, count, 0, 0, 0, 0);
        g_pulls = 0;
        g_rings++;
        if (n < 0)
            return 0;
    }
    if (ch->room < room) {
        ch->off = off;
        ch->room = room;
        ch->cap = SYS_CQ_ENTRIES;
        ch->head = ch->tail = 0;
    }
    ch->polled = (uint8_t)n; /* explicit prefetch, independent of parked waiters */
    ch->credits = (uint32_t)n;
    return 1;
}

#endif

/* Room in the record's stash for a value of size bytes: where its bytes
 * go, or 0. The stash is SYS_CQ_ENTRIES values, what a queue could hold
 * unasked, in at most a page of bytes, which is one message of the largest
 * size; it is taken from the arena at its first value, so a record that
 * never holds one costs none, and an arena with no room for it is no room
 * for the value. The input events' record has its own from the start,
 * SYS_INPUT_QUEUE values (g_events_open). */
static uint8_t* g_stash_alloc(struct g_chan* ch, int64_t size) {
    if (ch->room == 0) {
        int64_t  all = (int64_t)SYS_CQ_ENTRIES * g_entry(ch->elem);
        uint32_t room =
            ch->elem != 0 && all < (int64_t)SYS_PAGE_SIZE ? (uint32_t)all : (uint32_t)SYS_PAGE_SIZE;
        uint32_t at = g_arena_find(0, G_CHANNEL_BYTES_MAX, room, NULL);
        if (at == UINT32_MAX) {
            return (uint8_t*)0;
        }
        ch->count = 0;
        ch->head = 0;
        ch->tail = 0;
        ch->cap = SYS_CQ_ENTRIES;
        ch->off = at;
        ch->room = room;
    }
    return g_buf_alloc(ch, size);
}

/* The records free for a channel that arrives. Bound: the table. */
static uint32_t g_chan_free(void) {
    uint32_t n = 0;
    for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
        n += !g_chans[i].live;
    }
    return n;
}

static int g_bedrock_deliver(
    struct g_chan* ch, const struct sys_event* e, void* direct, int standing);

/* The first stashed value into dst: 1, or 0 when there is none. */
static int g_bedrock_stashed(struct g_chan* ch, void* dst) {
    if (G_MAILBOX_GRANTS) {
        const struct sys_event* e;
        while ((e = g_mail_take(ch->bedrock_r))) {
            if (g_bedrock_deliver(ch, e, dst, 1) == 2)
                return 1;
            if (ch->strict && ch->malformed)
                return 0;
        }
    }
    int64_t  size = 0;
    uint8_t* p = g_buf_first(ch, &size);
    if (p == (uint8_t*)0) {
        return 0;
    }
    g_msg_take(ch->tag, dst, p, size);
    g_buf_pop(ch);
    return 1;
}

static void g_settled(struct g_chan* ch) {
    if (ch->settling) {
        ch->settling = 0;
        g_settling--;
    }
}

/* A record for a capability that arrived: a wchan's with SEND, or an
 * rchan's with RECV. Import adds no credit and preserves any pull on
 * another handle for the same endpoint. A refused reader is closed. */
static int64_t g_chan_import(uint64_t cap, int recv, uint32_t tag) {
    int64_t        i = g_chan_slot();
    struct g_chan* ch = &g_chans[i];
    ch->elem = g_msgs[tag].take ? 0 : g_msgs[tag].size;
    ch->tag = tag;
    ch->bedrock = 1;
    ch->foreign = 1;
    ch->live = 1;
    if (!recv) {
        ch->writers = 1;
        ch->bedrock_w = (int64_t)cap;
        return i;
    }
    ch->readers = 1;
    ch->bedrock_r = (int64_t)cap;
    if (!g_count_reader(ch)) {
        ch->closed_r = 1;
        return i;
    }
    ch->settling = 1;
    g_settling++;
    return i;
}

/* Both views share a single capability until the last drop. */
G_RT int64_t g_split(int64_t cap, uint32_t tag) {
    int64_t        index = g_chan_import((uint64_t)cap, 1, tag);
    struct g_chan* ch = &g_chans[index];
    ch->bedrock_w = cap;
    ch->duplex = 1;
    ch->writers = 1;
    return index;
}

/* The record of the cell's frame or input events (std.display.frames T, std.input.events T,
 * lang.md 2), made before main runs when the program has one: a record
 * of Bedrock's with no capability, fed by the FRAME or INPUT events of the
 * queue as an endpoint's is by its messages, and the cell's for its life.
 * With stash, its stash of that many values is
 * taken here, before main makes a buffer, else at its first value as
 * another record's is (g_stash_alloc). */
G_RT int64_t g_events_open(uint32_t tag, int64_t stash) {
    int64_t        i = g_chan_slot();
    struct g_chan* ch = &g_chans[i];
    ch->elem = g_msgs[tag].size;
    ch->tag = tag;
    ch->bedrock = 1;
    ch->live = 1;
    ch->writers = G_HELD_FOR_LIFE;
    ch->readers = G_HELD_FOR_LIFE;
    ch->events = 1;
    if (stash != 0) {
        ch->cap = stash;
        ch->room = (uint32_t)(stash * g_entry(ch->elem));
        if (ch->room != G_INPUT_STASH_BYTES) {
            G_FAIL("input: unexpected event stash size\n");
        }
        ch->off = G_CHANNEL_BYTES_MAX; /* reserved beyond the general channel arena */
    }
    return i;
}
