/* lang/crtsv.c: the generated runtime's side toward sv (docs/lang.md section
 * 4, docs/lang_plan.md A7, docs/mailbox.md 9): channels across cells, the
 * events of the completion queue, spawn and the entry of a spawned cell. C
 * text written into the declarations between the channel operations and
 * the scheduler of lang/crt.c, which call into it.
 *
 *  - A record crosses. A channel is a record of the cell's table (lang/crt.c)
 *    until one of its handles leaves the cell, as a field of a message on a
 *    channel that crosses already or as an argument of spawn. Then the
 *    record is promoted: CHANNEL_CREATE with its depth, SEND on one
 *    endpoint and RECV on the other, what it buffered and what its parked
 *    senders hold sent into the Channel in order, and from then on its
 *    sends are MSG_SEND and its receives are events. A handle stays the
 *    record's index, so every holder in the cell follows. A capability that
 *    arrives, in a message or as the first message of a spawned cell, gets
 *    a record of its own. Decision: the cell is one holder to sv of each
 *    side, whatever the count of its handles: clone and drop count in the
 *    record, the side's last handle drops the capability, and a handle
 *    that leaves is a CAP_CLONE of it, or the capability itself when it is
 *    the side's last here, so that a channel handed on whole costs no op.
 *  - A message. The value's bytes are the payload, an arr's elements alone
 *    (lang/cmsg.c), and its handles the message's capabilities, in the
 *    order of the type's descriptor (g_caps): on the way out each field is
 *    prepared, the payload goes with the fields zeroed, and once sv has the
 *    message the sender's fields are zeroed and its counts released; a
 *    refused message leaves them as they were. On the way in the bytes are
 *    verified (g_msg_ok), the capabilities counted against the descriptor,
 *    and each becomes the field's handle; a malformed message is dropped,
 *    its capabilities retired, and counted (lang.md 4).
 *  - Sending. A send completes at once, or sv holds it pending and says
 *    TAKEN or CLOSED with its seq, which the sender parks on (docs/mailbox.md
 *    3). Decision: nothing the other side of a channel can bring about ends
 *    the cell in a send. A queue with all its slots used is false, since sv
 *    has no event for room (docs/mailbox.md decision 14) and a channel's
 *    depth and fill are whoever made it's; so is a message whose handles sv
 *    will not carry on that channel. The coroutine keeps which it was, and
 *    a failed try says so. A message is at most SYS_MSG_MAX bytes; a
 *    canceled sender sends with SYS_MSG_NOW and never waits; a send sv
 *    holds pending cannot be taken back, so a sender canceled while it
 *    waits may still be received.
 *  - Receiving. The cell is counted on every endpoint it receives from, by
 *    a MSG_RECV with SYS_RECV_CANCEL when the record is made, and pulls one
 *    credit per receiver parked on the record, pushed, so that the WAIT of
 *    the scheduler flushes it (docs/mailbox.md 4). A message goes to the
 *    first parked receiver, else into the record's stash, the buffer of
 *    lang/crt.c, taken from the arena at its first value; when the stash,
 *    or the table for the records of the message's handles, has no room
 *    the message waits at the head of the queue. Decision: the stash
 *    exists because a message can be here with no receiver: a cell stands
 *    on an endpoint from the moment the capability is in its table until
 *    its first MSG_RECV, so what was sent in between came unasked, and a
 *    select that fired on another case, or a canceled receiver, leaves a
 *    credit behind. A record made for an arrived capability is settling
 *    until the queue has been read out once: what is on it came unasked
 *    and consumes no credit. The boot channel's record is made before main
 *    runs, for the same reason. Decision: a value is taken when the cell
 *    has it (docs/mailbox.md decision 4), so what a cell stashed and never
 *    received is dropped, and counted, when its last rchan drops or
 *    leaves; the sender was told it was taken.
 *  - Kinds. No op says what a capability is, so one that arrived is what the
 *    sender's field said (the record's foreign bit): a wrong one reads as a
 *    closed channel where it is used, and goes on whole, as it came, where
 *    it is passed on; neither ends the cell.
 *
 * Limits stated rather than built, each for want of something sv does not
 * say (lang.md 8): a select does not wait on a send to another cell; a
 * full queue is a false send; a cell that waits on other cells while a
 * message it has no room for heads its queue ends with a message, which a
 * peer that sends it large or handle-laden messages unasked can bring
 * about; two rchans of one Channel that reached a cell by different ways
 * are two records, and sv names one of them in every event, so a receiver
 * on the other may sleep while its value sits in the first.
 * Decisions are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"

static const struct node* at(const struct emitter* em, uint32_t n) {
    return &em->ck->u->nodes[n];
}

static const struct type* ty(const struct emitter* em, uint32_t t) {
    return &em->ck->types[t];
}

/* What crosses with a message, and the capabilities' drop. */
static void rt_xfer(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "/* ---- across cells (docs/lang.md 4, docs/mailbox.md 9): lang/crtsv.c ---- */\n"
        "\n"
        "/* The counts of the boot channel's record: its endpoint is the cell's for\n"
        " * its life (lang.md 2), so its handles' drops never reach zero and a\n"
        " * handle of it that leaves is always a clone. */\n"
        "#define G_HELD_FOR_LIFE ((int32_t)1 << 30)\n"
        "\n"
        "/* What the channel operations of lang/crt.c call stays out of line, as the\n"
        " * byte queue does: inlined, it grew g_send and the scheduler and cost the\n"
        " * round trip between two coroutines a nanosecond in ten\n"
        " * (docs/measurements/lang-a7-actors.md). */\n"
        "#define G_COLD static __attribute__((noinline))\n"
        "\n"
        "static void g_promote(struct g_chan* ch);\n"
        "\n"
        "/* Why g_sv_msg did not send, when no close did it: every slot of the queue\n"
        " * is used, or sv will not carry these handles on this channel. A failed\n"
        " * try names it (lang/cco.c try_fail). */\n"
        "enum { G_NO_ROOM = 1, G_NO_WAY };\n"
        "static uint8_t g_refused;\n"
        "\n"
        "static void g_sv_drop(uint64_t h) {\n"
        "    if (hcall(SYS_OP_CAP_DROP, h, 0, 0, 0, 0, 0) != 0) {\n"
        "        G_FAIL(\"channel: sv refused the drop of a capability\\n\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* A MSG_RECV of n credits pushed: the next doorbell serves it, the WAIT's\n"
        " * when the cell has nothing else to do. cell/hcall.c keeps the slots of at\n"
        " * most SYS_CQ_ENTRIES pushed pulls between two doorbells, so the ring is\n"
        " * rung before one more. */\n"
        "static void g_pull_push(int64_t h, uint32_t n) {\n"
        "    if (g_pulls == SYS_CQ_ENTRIES) {\n"
        "        hcall_flush();\n"
        "        g_pulls = 0;\n"
        "        g_rings++;\n"
        "    }\n"
        "    cell_msg_recv(h, n);\n"
        "    g_pulls++;\n"
        "}\n"
        "\n"
        "/* One credit per receiver parked on the record, at most what a completion\n"
        " * queue holds; a settling record pulls once the queue was read out. */\n"
        "G_COLD void g_sv_pull(struct g_chan* ch) {\n"
        "    if (ch->sv_r == 0 || ch->closed_r || ch->settling) {\n"
        "        return;\n"
        "    }\n"
        "    uint32_t want = 0;\n"
        "    for (int32_t n = ch->recvq; n != 0 && want < SYS_CQ_ENTRIES; n = g_node(n)->next) {\n"
        "        want++;\n"
        "    }\n"
        "    if (ch->credits < want) {\n"
        "        g_pull_push(ch->sv_r, want - ch->credits);\n"
        "        ch->credits = want;\n"
        "        ch->asked = g_rings;\n"
        "    }\n"
        "}\n"
        "\n"
        "/* Room in the record's stash for a value of size bytes: where its bytes\n"
        " * go, or 0. The stash is SYS_CQ_ENTRIES values, what a queue could hold\n"
        " * unasked, in at most a page of bytes, which is one message of the largest\n"
        " * size; it is taken from the arena at its first value, so a record that\n"
        " * never holds one costs none, and an arena with no room for it is no room\n"
        " * for the value. The input events' record has its own from the start,\n"
        " * SYS_INPUT_QUEUE values (g_events_open). */\n"
        "static uint8_t* g_stash_alloc(struct g_chan* ch, int64_t size) {\n"
        "    if (ch->room == 0) {\n"
        "        int64_t  all = (int64_t)SYS_CQ_ENTRIES * g_entry(ch->elem);\n"
        "        uint32_t room = ch->elem != 0 && all < (int64_t)SYS_PAGE_SIZE\n"
        "            ? (uint32_t)all\n"
        "            : (uint32_t)SYS_PAGE_SIZE;\n"
        "        uint32_t at = g_arena_find(room);\n"
        "        if (at == UINT32_MAX) {\n"
        "            return (uint8_t*)0;\n"
        "        }\n"
        "        ch->count = 0;\n"
        "        ch->head = 0;\n"
        "        ch->tail = 0;\n"
        "        ch->cap = SYS_CQ_ENTRIES;\n"
        "        ch->off = at;\n"
        "        ch->room = room;\n"
        "    }\n"
        "    return g_buf_alloc(ch, size);\n"
        "}\n"
        "\n"
        "/* The records free for a channel that arrives. Bound: the table. */\n"
        "static uint32_t g_chan_free(void) {\n"
        "    uint32_t n = 0;\n"
        "    for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {\n"
        "        n += !g_chans[i].live;\n"
        "    }\n"
        "    return n;\n"
        "}\n"
        "\n"
        "/* The first stashed value into dst: 1, or 0 when there is none. */\n"
        "static int g_sv_stashed(struct g_chan* ch, void* dst) {\n"
        "    int64_t  size = 0;\n"
        "    uint8_t* p = g_buf_first(ch, &size);\n"
        "    if (p == (uint8_t*)0) {\n"
        "        return 0;\n"
        "    }\n"
        "    memcpy(dst, p, (size_t)size);\n"
        "    g_buf_pop(ch);\n"
        "    return 1;\n"
        "}\n"
        "\n"
        "static void g_settled(struct g_chan* ch) {\n"
        "    if (ch->settling) {\n"
        "        ch->settling = 0;\n"
        "        g_settling--;\n"
        "    }\n"
        "}\n"
        "\n"
        "/* A record for a capability that arrived: a wchan's with SEND, or an\n"
        " * rchan's with RECV, counted from here with no credit. A capability the\n"
        " * pull refuses is no endpoint with RECV: its record reads as closed. */\n"
        "static int64_t g_chan_import(uint64_t cap, int recv, uint32_t tag) {\n"
        "    int64_t        i = g_chan_slot();\n"
        "    struct g_chan* ch = &g_chans[i];\n"
        "    ch->elem = g_msgs[tag].size;\n"
        "    ch->tag = tag;\n"
        "    ch->sv = 1;\n"
        "    ch->foreign = 1;\n"
        "    ch->live = 1;\n"
        "    if (!recv) {\n"
        "        ch->writers = 1;\n"
        "        ch->sv_w = (int64_t)cap;\n"
        "        return i;\n"
        "    }\n"
        "    ch->readers = 1;\n"
        "    ch->sv_r = (int64_t)cap;\n"
        "    if (hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, cap, 0, 0, 0, 0, 0) != 0) {\n"
        "        ch->closed_r = 1;\n"
        "        return i;\n"
        "    }\n"
        "    ch->settling = 1;\n"
        "    g_settling++;\n"
        "    return i;\n"
        "}\n"
        "\n"
        "/* The record of the boot channel, one capability with both rights, made\n"
        " * before main runs (g_boot_start) when the program has an endpoint T\n"
        " * (lang.md 4), so that what the peer sent before the first use of it is\n"
        " * kept for its first recv, whatever else the cell received on first. */\n"
        "G_RT void g_boot_open(uint32_t tag) {\n"
        "    g_boot_chan = g_chan_import(g_boot->boot_cap, 1, tag);\n"
        "    struct g_chan* ch = &g_chans[g_boot_chan];\n"
        "    ch->sv_w = ch->sv_r;\n"
        "    ch->writers = G_HELD_FOR_LIFE;\n"
        "    ch->readers = G_HELD_FOR_LIFE;\n"
        "}\n"
        "\n"
        "/* The record of the cell's frame or input events (frames T, inputs T,\n"
        " * lang.md 2), made before main runs when the program has one: a record\n"
        " * of sv's with no capability, fed by the FRAME or INPUT events of the\n"
        " * queue as an endpoint's is by its messages, and the cell's for its life,\n"
        " * as the boot channel's. With stash, its stash of that many values is\n"
        " * taken here, before main makes a buffer, else at its first value as\n"
        " * another record's is (g_stash_alloc). */\n"
        "G_RT int64_t g_events_open(uint32_t tag, int64_t stash) {\n"
        "    int64_t        i = g_chan_slot();\n"
        "    struct g_chan* ch = &g_chans[i];\n"
        "    ch->elem = g_msgs[tag].size;\n"
        "    ch->tag = tag;\n"
        "    ch->sv = 1;\n"
        "    ch->live = 1;\n"
        "    ch->writers = G_HELD_FOR_LIFE;\n"
        "    ch->readers = G_HELD_FOR_LIFE;\n"
        "    ch->events = 1;\n"
        "    if (stash != 0) {\n"
        "        ch->cap = stash;\n"
        "        ch->room = (uint32_t)(stash * g_entry(ch->elem));\n"
        "        ch->off = g_arena_take(ch->room);\n"
        "    }\n"
        "    return i;\n"
        "}\n"
        "\n");
}

/* The handles of a value on their way out and in, by the descriptor. */
static void rt_handles(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "/* One handle of a message prepared: the capability that goes, which is\n"
        " * the side's own when this is its last handle in the cell, else a clone\n"
        " * of it; a Memory or Cell capability goes as it is. Nothing changes in\n"
        " * the record until sv has the message. 1, or 0 when the handle cannot go:\n"
        " * its record holds no capability any more. Decision: a capability that\n"
        " * arrived and that sv will not clone with the right its field's type\n"
        " * says is not what the sender called it; it goes whole, as it came, and\n"
        " * the record it leaves reads as closed, so that passing a peer's word on\n"
        " * never ends the cell. */\n"
        "static int g_out_one(struct g_xfer* x, int64_t* field, uint8_t kind) {\n"
        "    uint64_t cap = (uint64_t)*field;\n"
        "    uint8_t  made = 0;\n"
        "    if (x->n == SYS_MSG_CAPS) {\n"
        "        G_FAIL(\"send: more than SYS_MSG_CAPS handles in a message\\n\");\n"
        "    }\n"
        "    if (kind != G_K_CAP) {\n"
        "        struct g_chan* ch = g_chan_at(*field);\n"
        "        if (!ch->sv) {\n"
        "            g_promote(ch);\n"
        "        }\n"
        "        int64_t own = kind == G_K_W ? ch->sv_w : ch->sv_r;\n"
        "        if (own == 0) {\n"
        "            return 0;\n"
        "        }\n"
        "        cap = (uint64_t)own;\n"
        "        if ((kind == G_K_W ? ch->writers : ch->readers) != 1) {\n"
        "            int64_t c = hcall(\n"
        "                SYS_OP_CAP_CLONE,\n"
        "                (uint64_t)own,\n"
        "                kind == G_K_W ? SYS_RIGHT_SEND : SYS_RIGHT_RECV,\n"
        "                0,\n"
        "                0,\n"
        "                0,\n"
        "                0);\n"
        "            if (c > 0) {\n"
        "                cap = (uint64_t)c;\n"
        "                made = 1;\n"
        "            } else if (!ch->foreign || (c != SYS_E_RIGHTS && c != SYS_E_INVALID)) {\n"
        "                G_FAIL(\"send: sv refused the clone of a channel's capability\\n\");\n"
        "            }\n"
        "        }\n"
        "    } else if (cap == 0) {\n"
        "        G_FAIL(\"send: a field holds no capability\\n\");\n"
        "    }\n"
        "    x->caps[x->n] = cap;\n"
        "    x->field[x->n] = field;\n"
        "    x->kind[x->n] = kind;\n"
        "    x->made[x->n] = made;\n"
        "    x->n++;\n"
        "    return 1;\n"
        "}\n"
        "\n"
        "/* Every handle of the value at p, a message of type tag, prepared into x\n"
        " * in the descriptor's order; a None holds none. 1, or 0 when one of them\n"
        " * cannot go (g_out_one): the caller gives up what was prepared. */\n"
        "G_RT int g_msg_out(uint32_t tag, void* p, struct g_xfer* x) {\n"
        "    const struct g_msgt* m = &g_msgs[tag];\n"
        "    for (uint32_t k = 0; k < m->ncaps; k++) { /* Bound: the descriptor */\n"
        "        const struct g_capd* d = &g_caps[m->caps + k];\n"
        "        if (d->opt != 0 && ((const uint8_t*)p)[d->opt - 1] == 0) {\n"
        "            continue;\n"
        "        }\n"
        "        if (!g_out_one(x, (int64_t*)(void*)((uint8_t*)p + d->off), d->kind)) {\n"
        "            return 0;\n"
        "        }\n"
        "    }\n"
        "    return 1;\n"
        "}\n"
        "\n"
        "/* sv has the message: each handle left its holder. The record lets go of\n"
        " * the capability it gave away whole, and its count falls as a drop's\n"
        " * does; the sender's field is no handle from here. */\n"
        "static void g_out_sent(struct g_xfer* x) {\n"
        "    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */\n"
        "        int64_t* field = x->field[i];\n"
        "        if (x->kind[i] != G_K_CAP) {\n"
        "            struct g_chan* ch = g_chan_at(*field);\n"
        "            if (x->kind[i] == G_K_W) {\n"
        "                if (!x->made[i]) {\n"
        "                    ch->sv_w = 0;\n"
        "                    ch->closed_w = 1; /* for a handle still here (g_out_one) */\n"
        "                }\n"
        "                g_wchan_drop(*field);\n"
        "            } else {\n"
        "                if (!x->made[i]) {\n"
        "                    g_settled(ch);\n"
        "                    ch->sv_r = 0;\n"
        "                    ch->closed_r = 1;\n"
        "                    ch->credits = 0;\n"
        "                }\n"
        "                g_rchan_drop(*field);\n"
        "            }\n"
        "        }\n"
        "        *field = 0;\n"
        "    }\n"
        "}\n"
        "\n"
        "/* sv refused the message: nothing moved, and the clones made for it go. */\n"
        "static void g_out_refused(struct g_xfer* x) {\n"
        "    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */\n"
        "        if (x->made[i]) {\n"
        "            g_sv_drop(x->caps[i]);\n"
        "        }\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The capabilities of an event into x. */\n"
        "static void g_xfer_event(struct g_xfer* x, const struct sys_event* e) {\n"
        "    x->n = e->ncaps <= SYS_MSG_CAPS ? e->ncaps : SYS_MSG_CAPS;\n"
        "    x->i = 0;\n"
        "    x->recs = 0;\n"
        "    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */\n"
        "        x->caps[i] = e->caps[i];\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The handle fields of the value at p, of type tag, against the\n"
        " * capabilities in x, in order: counted when take is 0 (x->i says how many\n"
        " * the value needs, x->recs how many of them are channels, which take a\n"
        " * record each), each made the field's handle when it is 1. */\n"
        "G_RT void g_msg_in(uint32_t tag, void* p, struct g_xfer* x, int take) {\n"
        "    const struct g_msgt* m = &g_msgs[tag];\n"
        "    for (uint32_t k = 0; k < m->ncaps; k++) { /* Bound: the descriptor */\n"
        "        const struct g_capd* d = &g_caps[m->caps + k];\n"
        "        if (d->opt != 0 && ((const uint8_t*)p)[d->opt - 1] == 0) {\n"
        "            continue;\n"
        "        }\n"
        "        if (!take) {\n"
        "            x->i++;\n"
        "            x->recs += d->kind != G_K_CAP;\n"
        "            continue;\n"
        "        }\n"
        "        int64_t* field = (int64_t*)(void*)((uint8_t*)p + d->off);\n"
        "        uint64_t cap = x->caps[x->i++];\n"
        "        if (d->kind == G_K_CAP) {\n"
        "            *field = (int64_t)cap;\n"
        "        } else {\n"
        "            *field = g_chan_import(cap, d->kind == G_K_R, d->tag);\n"
        "        }\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The capabilities of a message nobody here takes, retired. */\n"
        "static void g_xfer_retire(const struct g_xfer* x) {\n"
        "    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */\n"
        "        g_sv_drop(x->caps[i]);\n"
        "    }\n"
        "}\n"
        "\n"
        "/* Every handle of the value at p dropped: a stashed value nobody will\n"
        " * receive. Bound: a record's drop may drop another record's stash, each\n"
        " * record once. */\n"
        "static void g_msg_drop(uint32_t tag, void* p) {\n"
        "    const struct g_msgt* m = &g_msgs[tag];\n"
        "    for (uint32_t k = 0; k < m->ncaps; k++) { /* Bound: the descriptor */\n"
        "        const struct g_capd* d = &g_caps[m->caps + k];\n"
        "        if (d->opt != 0 && ((const uint8_t*)p)[d->opt - 1] == 0) {\n"
        "            continue;\n"
        "        }\n"
        "        int64_t* field = (int64_t*)(void*)((uint8_t*)p + d->off);\n"
        "        if (d->kind == G_K_W) {\n"
        "            g_wchan_drop(*field);\n"
        "        } else if (d->kind == G_K_R) {\n"
        "            g_rchan_drop(*field);\n"
        "        } else if (*field != 0) {\n"
        "            g_sv_drop((uint64_t)*field);\n"
        "        }\n"
        "        *field = 0;\n"
        "    }\n"
        "}\n"
        "\n"
        "/* What the cell took and no coroutine received (Decision, see the head). */\n"
        "static void g_stash_drop(struct g_chan* ch) {\n"
        "    int64_t size = 0;\n"
        "    for (uint8_t* p = g_buf_first(ch, &size); p != (uint8_t*)0; p = g_buf_first(ch, "
        "&size)) {\n"
        "        g_msg_drop(ch->tag, p); /* Bound: the stash's values */\n"
        "        g_buf_pop(ch);\n"
        "        g_untaken++;\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The last handle of a side dropped: the cell's capability goes, and sv\n"
        " * tells whoever waits on the other side. The record is free when both\n"
        " * sides are gone. */\n"
        "G_COLD void g_sv_last_w(struct g_chan* ch) {\n"
        "    if (ch->sv_w != 0) {\n"
        "        g_sv_drop((uint64_t)ch->sv_w);\n"
        "        ch->sv_w = 0;\n"
        "    }\n"
        "    if (ch->readers == 0) {\n"
        "        ch->live = 0;\n"
        "    }\n"
        "}\n"
        "\n"
        "G_COLD void g_sv_last_r(struct g_chan* ch) {\n"
        "    g_stash_drop(ch);\n"
        "    g_settled(ch);\n"
        "    ch->credits = 0;\n"
        "    if (ch->sv_r != 0) {\n"
        "        g_sv_drop((uint64_t)ch->sv_r);\n"
        "        ch->sv_r = 0;\n"
        "    }\n"
        "    if (ch->writers == 0) {\n"
        "        ch->live = 0;\n"
        "    }\n"
        "}\n"
        "\n");
}

/* MSG_SEND of a value, the promotion of a record, and send and recv on a
 * record that crosses. */
static void rt_send(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "/* The value at src, size bytes of the record's message type, as one\n"
        " * MSG_SEND: its bytes through RAM when they lie elsewhere or hold handles\n"
        " * (the copy goes with the handle fields zeroed), its handles as the\n"
        " * message's capabilities. 1 sent, *seq 0 when it completed at once, else\n"
        " * the seq its TAKEN or CLOSED names; 0 not sent, g_refused saying why when\n"
        " * no close did it; 3 not now, with SYS_MSG_NOW. Decision: nothing a peer\n"
        " * can bring about ends the cell here. Every slot of the queue used is\n"
        " * false (G_NO_ROOM), since sv has no event for room and the queue's depth\n"
        " * and fill are the other side's choice (docs/mailbox.md 3); a refusal of\n"
        " * the capability closes a record whose capability arrived, which is then\n"
        " * no endpoint with SEND; a refusal of a message with handles, or of an\n"
        " * empty one, is false (G_NO_WAY): sv carries no handle of a channel\n"
        " * through that channel, and a handle that arrived may be one, and a\n"
        " * port's end takes no empty message. Any other refusal is a bug in the\n"
        " * program and ends the cell. */\n"
        "G_COLD int g_sv_msg(struct g_chan* ch, void* src, int64_t size, uint32_t flags, int64_t* "
        "seq) {\n"
        "    const struct g_msgt* m = &g_msgs[ch->tag];\n"
        "    const uint8_t*       p = (const uint8_t*)src;\n"
        "    int64_t              n = size;\n"
        "    struct g_xfer        x;\n"
        "    *seq = 0;\n"
        "    g_refused = 0;\n"
        "    if (ch->closed_w) {\n"
        "        return 0;\n"
        "    }\n"
        "    if (m->elem != 0) { /* an arr: its elements alone (lang/cmsg.c) */\n"
        "        p += 8;\n"
        "        n -= 8;\n"
        "    } else if (m->size == 0) {\n"
        "        G_FAIL(\"send: a value of this type does not cross cells\\n\");\n"
        "    }\n"
        "    if (n < 0 || n > (int64_t)SYS_MSG_MAX) {\n"
        "        G_FAIL(\"send: a message larger than SYS_MSG_MAX\\n\");\n"
        "    }\n"
        "    x.n = 0;\n"
        "    if (!g_msg_out(ch->tag, src, &x)) {\n"
        "        g_out_refused(&x);\n"
        "        g_refused = G_NO_WAY;\n"
        "        return 0;\n"
        "    }\n"
        "    uint64_t a = (uint64_t)(uintptr_t)p;\n"
        "    if (x.n != 0 || (n != 0 && (a < SYS_CELL_RAM_IPA || a + (uint64_t)n > "
        "SYS_CELL_RAM_END))) {\n"
        "        memcpy(g_bounce, p, (size_t)n);\n"
        "        for (uint32_t i = 0; i < x.n; i++) { /* Bound: SYS_MSG_CAPS */\n"
        "            memset(g_bounce + ((const uint8_t*)x.field[i] - (const uint8_t*)src), 0, 8);\n"
        "        }\n"
        "        p = g_bounce;\n"
        "    }\n"
        "    int64_t r = hcall_flags(\n"
        "        SYS_OP_MSG_SEND,\n"
        "        flags,\n"
        "        (uint64_t)ch->sv_w,\n"
        "        n != 0 ? (uint64_t)(uintptr_t)p : 0, /* an empty payload has no address */\n"
        "        (uint64_t)n,\n"
        "        x.n != 0 ? (uint64_t)(uintptr_t)x.caps : 0,\n"
        "        x.n,\n"
        "        0);\n"
        "    if (r >= 0) {\n"
        "        g_out_sent(&x);\n"
        "        *seq = r;\n"
        "        return 1;\n"
        "    }\n"
        "    g_out_refused(&x);\n"
        "    g_refused = 0; /* a send inside a promotion above may have left its own */\n"
        "    if (r == SYS_E_CLOSED) {\n"
        "        ch->closed_w = 1;\n"
        "        return 0;\n"
        "    }\n"
        "    if (r == SYS_E_FULL) {\n"
        "        g_refused = G_NO_ROOM;\n"
        "        return (flags & SYS_MSG_NOW) != 0 ? 3 : 0;\n"
        "    }\n"
        "    if (r == SYS_E_INVALID || r == SYS_E_RIGHTS) {\n"
        "        if (x.n != 0 || n == 0) { /* an empty message: a port's end takes none */\n"
        "            g_refused = G_NO_WAY;\n"
        "            return 0;\n"
        "        }\n"
        "        if (ch->foreign) {\n"
        "            ch->closed_w = 1;\n"
        "            return 0;\n"
        "        }\n"
        "    }\n"
        "    G_FAIL(\"send: refused by sv\\n\");\n"
        "}\n"
        "\n"
        "/* A record becomes a Channel of sv, at the first handle of it that leaves\n"
        " * the cell: its depth the buffer's count, SEND on one endpoint and RECV\n"
        " * on the other, the cell counted on it before anything is sent. What the\n"
        " * record buffered enters the Channel's buffer in order, each send\n"
        " * complete at once since the depth is the count; then what its parked\n"
        " * senders hold, each woken or left parked on its seq; a select parked\n"
        " * with a send case is woken to try again. The parked receivers stay and\n"
        " * are pulled for. The record counts as held on both sides until that is\n"
        " * done, so that a value in it that carries the record's own last handle\n"
        " * away does not take the capability the rest is sent with. A buffered\n"
        " * value sv will not carry (it holds a handle of this very channel) is\n"
        " * dropped and counted: its sender was told true when it was buffered, as\n"
        " * the sender of any value nobody comes to receive was. A parked sender\n"
        " * whose value sv refuses, for that or since all 16 slots are the\n"
        " * buffer's, is told false with the reason. Bound: a value's handles may\n"
        " * promote other records, each record once. */\n"
        "static void g_promote(struct g_chan* ch) {\n"
        "    static uint64_t      other; /* in RAM: sv writes endpoint 1's handle here */\n"
        "    const struct g_msgt* m = &g_msgs[ch->tag];\n"
        "    if (m->size == 0 && m->elem == 0) {\n"
        "        G_FAIL(\"channel: values of its type do not cross cells\\n\");\n"
        "    }\n"
        "    if (ch->cap > (int64_t)SYS_CHANNEL_DEPTH) {\n"
        "        G_FAIL(\"channel: a buffer of more than SYS_CHANNEL_DEPTH values does not cross "
        "\"\n"
        "               \"cells\\n\");\n"
        "    }\n"
        "    int64_t w = hcall(\n"
        "        SYS_OP_CHANNEL_CREATE,\n"
        "        (uint64_t)(uintptr_t)&other,\n"
        "        (uint64_t)ch->cap,\n"
        "        SYS_RIGHT_SEND,\n"
        "        SYS_RIGHT_RECV,\n"
        "        0,\n"
        "        0);\n"
        "    if (w <= 0) {\n"
        "        G_FAIL(\"channel: sv has no room for a Channel (SYS_OBJECTS_SHARE objects a "
        "program)\\n\");\n"
        "    }\n"
        "    int64_t r = (int64_t)other;\n"
        "    if (hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)r, 0, 0, 0, 0, 0) != 0) "
        "{\n"
        "        G_FAIL(\"channel: sv refused the pull on a new Channel\\n\");\n"
        "    }\n"
        "    int receivers = ch->readers != 0;\n"
        "    ch->sv = 1;\n"
        "    ch->sv_w = w;\n"
        "    ch->sv_r = r;\n"
        "    ch->writers++;\n"
        "    ch->readers++;\n"
        "    int64_t size = 0;\n"
        "    int64_t seq = 0;\n"
        "    for (uint8_t* p = g_buf_first(ch, &size); p != (uint8_t*)0; p = g_buf_first(ch, "
        "&size)) {\n"
        "        if (receivers && (g_sv_msg(ch, p, size, 0, &seq) != 1 || seq != 0)) {\n"
        "            g_msg_drop(ch->tag, p);\n"
        "            g_untaken++;\n"
        "        }\n"
        "        g_buf_pop(ch); /* Bound: the buffer's values */\n"
        "    }\n"
        "    int32_t head = 0;\n"
        "    int32_t tail = 0;\n"
        "    for (int32_t n = g_q_pop(&ch->sendq, &ch->sendq_tail); n != 0;\n"
        "         n = g_q_pop(&ch->sendq, &ch->sendq_tail))\n"
        "    { /* Bound: the parked senders */\n"
        "        struct g_wait* wn = g_node(n);\n"
        "        if (g_cos[n / (int32_t)G_WAIT_MAX].status == G_WAIT_SELECT) {\n"
        "            g_fire(n, -2);\n"
        "        } else if (g_sv_msg(ch, wn->data, wn->size, 0, &seq) != 1) {\n"
        "            g_cos[n / (int32_t)G_WAIT_MAX].refused = g_refused;\n"
        "            g_fire(n, -3); /* false, for the reason kept (g_send_resume) */\n"
        "        } else if (seq == 0) {\n"
        "            g_fire(n, n % (int32_t)G_WAIT_MAX);\n"
        "        } else {\n"
        "            wn->seq = seq;\n"
        "            g_q_push(&head, &tail, n);\n"
        "        }\n"
        "    }\n"
        "    ch->sendq = head;\n"
        "    ch->sendq_tail = tail;\n"
        "    ch->room = 0; /* the buffer goes back to the arena; a stash comes with a need */\n"
        "    ch->cap = 0;\n"
        "    if (--ch->readers != 0) {\n"
        "        g_sv_pull(ch);\n"
        "    } else {\n"
        "        g_sv_last_r(ch);\n"
        "    }\n"
        "    if (--ch->writers == 0) {\n"
        "        g_sv_last_w(ch);\n"
        "    }\n"
        "}\n"
        "\n"
        "/* send on a record that crosses: 1 true; 0 false (no receiver is left,\n"
        " * the queue has no slot, sv will not carry the value's handles there, or\n"
        " * canceled where it would wait), the coroutine's refused saying which\n"
        " * when it is not a close; 2 parked on the seq of a pending send. */\n"
        "G_COLD int g_sv_send(struct g_chan* ch, int64_t h, void* src, int64_t size) {\n"
        "    struct g_co* me = &g_cos[g_current];\n"
        "    int64_t      seq = 0;\n"
        "    if (g_sv_msg(ch, src, size, me->canceled ? SYS_MSG_NOW : 0, &seq) != 1) {\n"
        "        me->refused = g_refused;\n"
        "        return 0;\n"
        "    }\n"
        "    if (seq == 0) {\n"
        "        return 1;\n"
        "    }\n"
        "    me->nwait = 0;\n"
        "    g_register(h, src, size, 1);\n"
        "    me->w[0].seq = seq;\n"
        "    g_park(G_WAIT_CHAN, 1);\n"
        "    return 2;\n"
        "}\n"
        "\n"
        "/* recv on a record that crosses: 1 Some, from the stash; 0 None (sv said\n"
        " * no sender is left and the stash is drained, or canceled where it would\n"
        " * wait); 2 parked, with a credit pulled for it. */\n"
        "G_COLD int g_sv_recv(struct g_chan* ch, int64_t h, void* dst) {\n"
        "    if (g_sv_stashed(ch, dst)) {\n"
        "        return 1;\n"
        "    }\n"
        "    if (ch->closed_r || g_cos[g_current].canceled) {\n"
        "        return 0;\n"
        "    }\n"
        "    g_cos[g_current].nwait = 0;\n"
        "    g_register(h, dst, 0, 0);\n"
        "    g_park(G_WAIT_CHAN, 1);\n"
        "    return 2;\n"
        "}\n"
        "\n"
        "/* sendraw (lang.md 2): n bytes at p as one message on the channel h, with\n"
        " * a READ clone of the Memory capability gift when it is not 0, the\n"
        " * giver's handle and mapping kept. 1 sent, at once or pending (nobody\n"
        " * waits on its TAKEN); 0 when the peer's queue is full, its direction\n"
        " * closed, or the message empty and the end a port's, the one failure the\n"
        " * raw form shows. */\n"
        "G_RT int g_sendraw(int64_t h, const void* p, int64_t n, int64_t gift) {\n"
        "    struct g_chan* ch = g_chan_at(h);\n"
        "    uint64_t       caps[1] = { 0 };\n"
        "    if (!ch->sv || ch->sv_w == 0) {\n"
        "        G_FAIL(\"sendraw: the channel does not cross cells\\n\");\n"
        "    }\n"
        "    if (n < 0 || n > (int64_t)SYS_MSG_MAX) {\n"
        "        G_FAIL(\"sendraw: a message larger than SYS_MSG_MAX\\n\");\n"
        "    }\n"
        "    if (gift != 0) {\n"
        "        int64_t c = hcall(SYS_OP_CAP_CLONE, (uint64_t)gift, SYS_RIGHT_READ, 0, 0, 0, 0);\n"
        "        if (c <= 0) {\n"
        "            G_FAIL(\"sendraw: the gift cannot be cloned\\n\");\n"
        "        }\n"
        "        caps[0] = (uint64_t)c;\n"
        "    }\n"
        "    uint64_t a = (uint64_t)(uintptr_t)p;\n"
        "    if (n != 0 && (a < SYS_CELL_RAM_IPA || a + (uint64_t)n > SYS_CELL_RAM_END)) {\n"
        "        memcpy(g_bounce, p, (size_t)n);\n"
        "        p = g_bounce;\n"
        "    }\n"
        "    int64_t r = hcall(\n"
        "        SYS_OP_MSG_SEND,\n"
        "        (uint64_t)ch->sv_w,\n"
        "        n != 0 ? (uint64_t)(uintptr_t)p : 0, /* an empty payload has no address */\n"
        "        (uint64_t)n,\n"
        "        gift != 0 ? (uint64_t)(uintptr_t)caps : 0,\n"
        "        gift != 0 ? 1 : 0,\n"
        "        0);\n"
        "    if (r >= 0) {\n"
        "        return 1;\n"
        "    }\n"
        "    if (gift != 0) {\n"
        "        g_sv_drop(caps[0]); /* nothing moved */\n"
        "    }\n"
        "    if (r == SYS_E_FULL || r == SYS_E_CLOSED || (n == 0 && r == SYS_E_INVALID)) {\n"
        "        return 0; /* the last: a port's end takes no empty message */\n"
        "    }\n"
        "    G_FAIL(\"sendraw: refused by sv\\n\");\n"
        "}\n"
        "\n");
}

/* The events of the completion queue, each to its record. */
static void rt_events(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "/* The live record whose capability with RECV (recv) or with SEND is h. */\n"
        "static struct g_chan* g_sv_record(uint64_t h, int recv) {\n"
        "    for (uint32_t i = 1; h != 0 && i <= G_CHANNELS_MAX; i++) { /* Bound: the table */\n"
        "        struct g_chan* ch = &g_chans[i];\n"
        "        if (ch->live && ch->sv && (uint64_t)(recv ? ch->sv_r : ch->sv_w) == h) {\n"
        "            return ch;\n"
        "        }\n"
        "    }\n"
        "    return (struct g_chan*)0;\n"
        "}\n"
        "\n"
        "/* A message, or a frame event, to the record ch, 0 for none: verified as\n"
        " * a value of its record's type and its\n"
        " * capabilities counted against the descriptor, then copied to the first\n"
        " * parked receiver, whose binding has room for any size, or into the\n"
        " * stash, and its capabilities made the copy's handles. 1 consumed:\n"
        " * delivered, stashed, or dropped and counted (malformed, or for no record\n"
        " * of this cell: the last rchan dropped while it was on the queue); 0 it\n"
        " * waits at the head, since nothing receives and the stash, or the table\n"
        " * for the records of its handles, has no room: what came unasked takes\n"
        " * nothing the cell cannot spare. A message a credit asked for consumes\n"
        " * it; one on a settling record came unasked. Decision: a frame or input\n"
        " * event on a full stash drops the stash's oldest, and is dropped when\n"
        " * there is no room at all, never waiting at the head: sv sends them for as\n"
        " * long as the Display or the Input is held, unasked, and one at the head\n"
        " * would stop every message and TAKEN behind it from reaching coroutines\n"
        " * that wait for them. */\n"
        "static int g_sv_deliver(struct g_chan* ch, const struct sys_event* e) {\n"
        "    struct g_xfer x;\n"
        "    g_xfer_event(&x, e);\n"
        "    if (ch == (struct g_chan*)0) {\n"
        "        g_xfer_retire(&x);\n"
        "        g_events_dropped++;\n"
        "        return 1;\n"
        "    }\n"
        "    const struct g_msgt* m = &g_msgs[ch->tag];\n"
        "    int64_t              n = (int64_t)e->size;\n"
        "    int                  ok = g_msg_ok(ch->tag, e->payload, n);\n"
        "    if (ok) {\n"
        "        g_msg_in(ch->tag, (void*)(uintptr_t)e->payload, &x, 0);\n"
        "        ok = x.i == x.n;\n"
        "    }\n"
        "    int32_t  node = ch->recvq;\n"
        "    uint8_t* dst = (uint8_t*)0;\n"
        "    if (ok && node != 0) {\n"
        "        dst = (uint8_t*)g_node(node)->data;\n"
        "    } else if (ok) {\n"
        "        if (x.recs != 0 && g_chan_free() < x.recs) {\n"
        "            return 0;\n"
        "        }\n"
        "        dst = g_stash_alloc(ch, m->elem != 0 ? n + 8 : n);\n"
        "        if (dst == (uint8_t*)0 && ch->events) {\n"
        "            int64_t old = 0;\n"
        "            if (g_buf_first(ch, &old) != (uint8_t*)0) {\n"
        "                g_buf_pop(ch); /* the oldest goes, as sv drops an old input record */\n"
        "                g_events_dropped++;\n"
        "                dst = g_stash_alloc(ch, m->elem != 0 ? n + 8 : n);\n"
        "            }\n"
        "            if (dst == (uint8_t*)0) {\n"
        "                g_events_dropped++; /* no room at all: this one goes */\n"
        "                return 1;\n"
        "            }\n"
        "        }\n"
        "        if (dst == (uint8_t*)0) {\n"
        "            return 0;\n"
        "        }\n"
        "    }\n"
        "    if (!ch->settling && ch->credits != 0) {\n"
        "        ch->credits--;\n"
        "    }\n"
        "    if (!ok) {\n"
        "        g_xfer_retire(&x);\n"
        "        g_malformed++;\n"
        "        g_sv_pull(ch);\n"
        "        return 1;\n"
        "    }\n"
        "    if (m->elem != 0) { /* an arr: the length is the message's size */\n"
        "        *(int64_t*)(void*)dst = n / m->elem;\n"
        "        memcpy(dst + 8, e->payload, (size_t)n);\n"
        "    } else {\n"
        "        memcpy(dst, e->payload, (size_t)n);\n"
        "    }\n"
        "    x.i = 0;\n"
        "    g_msg_in(ch->tag, dst, &x, 1);\n"
        "    if (node != 0) {\n"
        "        (void)g_q_pop(&ch->recvq, &ch->recvq_tail);\n"
        "        g_fire(node, node % (int32_t)G_WAIT_MAX);\n"
        "        g_sv_pull(ch);\n"
        "    }\n"
        "    return 1;\n"
        "}\n"
        "\n"
        "/* A message to the record of its endpoint. */\n"
        "static int g_sv_message(const struct sys_event* e) {\n"
        "    return g_sv_deliver(g_sv_record(e->endpoint, 1), e);\n"
        "}\n"
        "\n"
        "/* TAKEN and CLOSED (docs/mailbox.md 2, 3). With a seq: a pending send of\n"
        " * this cell completed, or its message was discarded with the last\n"
        " * receiver; the sender parked on the seq is woken to true or false, and\n"
        " * one that left meanwhile (canceled) is told nothing. Without: the\n"
        " * direction the cell pulls from has no sender left and is drained, so\n"
        " * every receiver parked on the record finds None, and later ones too. */\n"
        "static void g_sv_note(const struct sys_event* e) {\n"
        "    uint64_t seq = 0;\n"
        "    if (e->size >= sizeof seq) {\n"
        "        memcpy(&seq, e->payload, sizeof seq);\n"
        "    }\n"
        "    if (seq != 0) {\n"
        "        struct g_chan* ch = g_sv_record(e->endpoint, 0);\n"
        "        if (ch == (struct g_chan*)0) {\n"
        "            return;\n"
        "        }\n"
        "        if (e->kind == SYS_EVENT_CLOSED) {\n"
        "            ch->closed_w = 1;\n"
        "        }\n"
        "        for (int32_t n = ch->sendq; n != 0; n = g_node(n)->next) { /* Bound: the senders "
        "*/\n"
        "            if (g_node(n)->seq == (int64_t)seq) {\n"
        "                g_q_remove(&ch->sendq, &ch->sendq_tail, n);\n"
        "                g_fire(n, e->kind == SYS_EVENT_TAKEN ? n % (int32_t)G_WAIT_MAX : -2);\n"
        "                return;\n"
        "            }\n"
        "        }\n"
        "        return;\n"
        "    }\n"
        "    if (e->kind != SYS_EVENT_CLOSED) {\n"
        "        return;\n"
        "    }\n"
        "    struct g_chan* ch = g_sv_record(e->endpoint, 1);\n"
        "    if (ch == (struct g_chan*)0) {\n"
        "        return;\n"
        "    }\n"
        "    ch->closed_r = 1;\n"
        "    ch->credits = 0;\n"
        "    g_settled(ch);\n"
        "    for (int32_t n = g_q_pop(&ch->recvq, &ch->recvq_tail); n != 0;\n"
        "         n = g_q_pop(&ch->recvq, &ch->recvq_tail))\n"
        "    { /* Bound: the parked receivers */\n"
        "        g_fire(n, -2);\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The queue read out, each event to its record, in order. 0 the queue is\n"
        " * empty: every settling record has seen what came unasked and pulls for\n"
        " * its receivers from here; 1 a message waits at the head (g_sv_message);\n"
        " * 2 the turn's bound was reached with events left, so that a peer feeding\n"
        " * the queue as fast as it is read cannot keep the coroutines it woke\n"
        " * from running. Bound: four queues of events a call. */\n"
        "G_COLD int g_sv_dispatch(void) {\n"
        "    for (uint32_t turn = 0; turn < 4 * SYS_CQ_ENTRIES; turn++) {\n"
        "        const struct sys_event* e = cell_event_next();\n"
        "        if (e == (const struct sys_event*)0) {\n"
        "            for (uint32_t i = 1; g_settling != 0 && i <= G_CHANNELS_MAX; i++) {\n"
        "                struct g_chan* ch = &g_chans[i]; /* Bound: the table */\n"
        "                if (ch->live && ch->settling) {\n"
        "                    g_settled(ch);\n"
        "                    g_sv_pull(ch);\n"
        "                }\n"
        "            }\n"
        "            return 0;\n"
        "        }\n"
        "        if (e->kind == SYS_EVENT_MESSAGE) {\n"
        "            if (!g_sv_message(e)) {\n"
        "                return 1;\n"
        "            }\n"
        "        } else if (e->kind == SYS_EVENT_TAKEN || e->kind == SYS_EVENT_CLOSED) {\n"
        "            g_sv_note(e);\n"
        "        } else if (e->kind == SYS_EVENT_FRAME && g_frames_chan != 0) {\n"
        "            if (!g_sv_deliver(&g_chans[g_frames_chan], e)) {\n"
        "                return 1;\n"
        "            }\n"
        "        } else if (e->kind == SYS_EVENT_INPUT && g_inputs_chan != 0) {\n"
        "            if (!g_sv_deliver(&g_chans[g_inputs_chan], e)) {\n"
        "                return 1;\n"
        "            }\n"
        "        } else {\n"
        "            g_events_dropped++;\n"
        "        }\n"
        "        cell_event_done();\n"
        "    }\n"
        "    return 2;\n"
        "}\n"
        "\n"
        "/* A recv case of a select on a record that crosses: 1 with the first\n"
        " * stashed value in dst, else 0. In a select with default, poll, nothing\n"
        " * else would ask sv for a message or read the queue, since the coroutine\n"
        " * does not park: so the queue is read here, and when the record has no\n"
        " * request out one is made, and a request of the record's not yet rung is\n"
        " * rung at once, which sv answers in the doorbell with a message it holds.\n"
        " * A request a coroutine parked on the record left would otherwise wait\n"
        " * for the next WAIT, which a cell that polls makes only when it parks. */\n"
        "G_COLD int g_sv_poll(struct g_chan* ch, void* dst, int poll) {\n"
        "    if (g_sv_stashed(ch, dst)) {\n"
        "        return 1;\n"
        "    }\n"
        "    if (!poll || ch->closed_r) {\n"
        "        return 0;\n"
        "    }\n"
        "    (void)g_sv_dispatch();\n"
        "    if (ch->credits == 0 && ch->count == 0 && ch->sv_r != 0 && !ch->closed_r && "
        "!ch->settling) {\n"
        "        g_pull_push(ch->sv_r, 1);\n"
        "        ch->credits = 1;\n"
        "        ch->asked = g_rings;\n"
        "    }\n"
        "    if (ch->credits != 0 && ch->asked == g_rings) {\n"
        "        hcall_flush();\n"
        "        g_pulls = 0;\n"
        "        g_rings++;\n"
        "        (void)g_sv_dispatch();\n"
        "    }\n"
        "    return g_sv_stashed(ch, dst);\n"
        "}\n"
        "\n"
        "/* Whether a coroutine waits on something only sv can bring: a receive on\n"
        " * a record that crosses and is not closed, or a send sv holds pending. */\n"
        "G_COLD int g_sv_waiting(void) {\n"
        "    for (uint32_t i = 1; i <= g_co_count; i++) { /* Bound: the frames */\n"
        "        const struct g_co* co = &g_cos[i];\n"
        "        if (co->status != G_WAIT_CHAN && co->status != G_WAIT_SELECT) {\n"
        "            continue;\n"
        "        }\n"
        "        for (uint32_t k = 0; k < co->nwait; k++) { /* Bound: G_WAIT_MAX */\n"
        "            const struct g_chan* ch = &g_chans[co->w[k].ch];\n"
        "            if (ch->live && ch->sv && (co->w[k].is_send ? co->w[k].seq != 0 : "
        "!ch->closed_r)) "
        "{\n"
        "                return 1;\n"
        "            }\n"
        "        }\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
        "\n");
}

/* spawn in the parent. */
static void rt_spawn(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "/* spawn f args (lang.md 4): SPAWN of the entry, the root's tag, with the\n"
        " * n bytes at p, the arguments' record, as the first message and their\n"
        " * handles, prepared in x, as its capabilities; the Cell capability, whose\n"
        " * drop ends the cell. Decision: a refusal ends the cell with what sv's\n"
        " * limits are, since spawn gives a cell and has no None. */\n"
        "G_RT int64_t g_spawn(uint64_t entry, void* p, int64_t n, struct g_xfer* x) {\n"
        "    if (n > (int64_t)SYS_MSG_MAX) {\n"
        "        G_FAIL(\"spawn: arguments larger than SYS_MSG_MAX\\n\");\n"
        "    }\n"
        "    if (n != 0) {\n"
        "        memcpy(g_bounce, p, (size_t)n);\n"
        "    }\n"
        "    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */\n"
        "        memset(g_bounce + ((const uint8_t*)x->field[i] - (const uint8_t*)p), 0, 8);\n"
        "    }\n"
        "    int64_t r = hcall(\n"
        "        SYS_OP_SPAWN,\n"
        "        entry,\n"
        "        n != 0 ? (uint64_t)(uintptr_t)g_bounce : 0,\n"
        "        (uint64_t)n,\n"
        "        x->n != 0 ? (uint64_t)(uintptr_t)x->caps : 0,\n"
        "        x->n,\n"
        "        0);\n"
        "    if (r > 0) {\n"
        "        g_out_sent(x);\n"
        "        return r;\n"
        "    }\n"
        "    g_out_refused(x);\n"
        "    G_FAIL(\"spawn: refused by sv (no free cell slot, SYS_OBJECTS_SHARE objects a "
        "program, \"\n"
        "           \"or the replicator holds the image's store)\\n\");\n"
        "}\n"
        "\n");
}

void emit_runtime_cells(struct emitter* em) {
    rt_xfer(em);
    rt_handles(em);
    rt_send(em);
    rt_events(em);
    rt_spawn(em);
}

/* g_enter: what a spawned cell runs, by the entry SPAWN was given, a root's
 * tag (lang/cco.c xspawn). The first message is the arguments' record:
 * verified field by field as a message of each parameter's type, its
 * capabilities counted, then the fields into the root's frame and the
 * capabilities made their handles. Decision: the parent is this image, so a
 * first message that is not the entry's arguments is a bug and ends the
 * cell with a message. The root runs as the cell's first coroutine on
 * stacks from the free list, as a root go starts does, and its return ends
 * the cell with 0. */
void emit_runtime_enter(struct emitter* em) {
    struct checker* ck = em->ck;
    struct ebuf*    b = &em->decls;
    char            rn[CX_MAX];
    /* Before main: the boot channel's record, when the program has an
     * endpoint T and sv gave the cell a boot Channel (lang/cmsg.c xendpoint
     * keeps the one message type of it). */
    ebuf_put(b, "static void g_boot_start(void) {\n");
    if (em->boot_tag != 0) {
        ebuf_printf(
            b,
            "    if (g_boot->boot_cap != 0) {\n"
            "        g_boot_open(%u);\n"
            "    }\n",
            em->boot_tag);
    }
    if (em->frames_tag != 0) {
        ebuf_printf(b, "    g_frames_chan = g_events_open(%u, 0);\n", em->frames_tag);
    }
    /* Decision: the input events' stash is SYS_INPUT_QUEUE records, what sv
     * holds for a slow holder, so that a burst sv would hold for a C cell is
     * held here too. Moves count among them, where sv keeps only the latest
     * beside its others, so a program that leaves a long run of moves
     * unread loses an older record sooner than sv would. sv refills the
     * completion queue while the scheduler reads it, and the scheduler reads
     * it out before a coroutine runs, so the records of one INPUT_WRITE
     * reach the record together, not one at a time as a C cell takes them
     * from sv's queue: with another record's SYS_CQ_ENTRIES, a move and 25
     * wheel steps in one write left the compositor the move and the last
     * 16. 10 KiB of the arena, before main makes a buffer, in a program
     * with inputs T. */
    if (em->inputs_tag != 0) {
        ebuf_printf(b, "    g_inputs_chan = g_events_open(%u, SYS_INPUT_QUEUE);\n", em->inputs_tag);
    }
    ebuf_put(b, "}\n\n");
    ebuf_put(
        b,
        "/* The entry of a spawned cell (lang.md 4, docs/mailbox.md 6). */\n"
        "static void g_enter(uint64_t entry) {\n"
        "    const struct sys_event* e = cell_event_next();\n"
        "    struct g_xfer           x;\n"
        "    int32_t                 slot = 0;\n"
        "    if (e == (const struct sys_event*)0 || e->kind != SYS_EVENT_MESSAGE || e->endpoint != "
        "0) "
        "{\n"
        "        G_FAIL(\"spawn: the cell has no first message\\n\");\n"
        "    }\n"
        "    g_xfer_event(&x, e);\n"
        "    switch (entry) {\n");
    for (uint32_t k = 1; k <= em->co_count; k++) {
        uint32_t g = em->co_roots[k];
        if (!em->spawned[g]) {
            continue;
        }
        const struct gnode* gn = &ck->gnodes[g];
        const struct node*  fn = at(em, ck->defs[gn->def].node);
        uint32_t            sig = ck->defs[gn->def].type;
        uint32_t            count = 0;
        root_name(em, g, rn);
        for (uint32_t p = fn->a; p != 0; p = at(em, p)->next) {
            count++;
        }
        ebuf_printf(b, "    case %u: {\n", k);
        if (count == 0) {
            ebuf_put(
                b,
                "        if (e->size != 0 || x.n != 0) {\n"
                "            G_FAIL(\"spawn: the first message is not the entry's "
                "arguments\\n\");\n"
                "        }\n");
            ebuf_printf(b, "        slot = g_co_new(%u, %u);\n", k, k == 1 ? 0 : em->co->rneed[g]);
            ebuf_put(b, "        break;\n    }\n");
            continue;
        }
        ebuf_printf(
            b,
            "        struct g_args_%s a;\n"
            "        int                ok = e->size == sizeof a;\n"
            "        if (ok) {\n"
            "            memcpy(&a, e->payload, sizeof a);\n"
            "        }\n",
            rn);
        uint32_t i = 0;
        for (uint32_t l = ty(em, sig)->a; l != 0 && i < count; l = ty(em, l)->b, i++) {
            uint32_t tag = msg_tag(em, type_subst(ck, ty(em, l)->a, gn->bindings));
            ebuf_printf(
                b,
                "        ok = ok && g_msg_ok(%u, (const uint8_t*)&a.p%u, (int64_t)sizeof a.p%u);\n",
                tag,
                i,
                i);
        }
        ebuf_put(b, "        if (ok) {\n");
        i = 0;
        for (uint32_t l = ty(em, sig)->a; l != 0 && i < count; l = ty(em, l)->b, i++) {
            uint32_t tag = msg_tag(em, type_subst(ck, ty(em, l)->a, gn->bindings));
            ebuf_printf(b, "            g_msg_in(%u, &a.p%u, &x, 0);\n", tag, i);
        }
        ebuf_put(
            b,
            "        }\n"
            "        if (!ok || x.i != x.n) {\n"
            "            G_FAIL(\"spawn: the first message is not the entry's arguments\\n\");\n"
            "        }\n"
            "        x.i = 0;\n");
        ebuf_printf(b, "        slot = g_co_new(%u, %u);\n", k, k == 1 ? 0 : em->co->rneed[g]);
        i = 0;
        for (uint32_t l = ty(em, sig)->a; l != 0 && i < count; l = ty(em, l)->b, i++) {
            uint32_t tag = msg_tag(em, type_subst(ck, ty(em, l)->a, gn->bindings));
            ebuf_printf(
                b,
                "        g_msg_in(%u, &a.p%u, &x, 1);\n"
                "        g_cos[slot].u.fr_%s.p%u = a.p%u;\n",
                tag,
                i,
                rn,
                i,
                i);
        }
        ebuf_put(b, "        break;\n    }\n");
    }
    ebuf_put(
        b,
        "    default: G_FAIL(\"spawn: an entry the image does not have\\n\");\n"
        "    }\n"
        "    cell_event_done();\n"
        "    g_sched(slot);\n"
        "}\n");
}
