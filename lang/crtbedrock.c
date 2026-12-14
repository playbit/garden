/* lang/crtbedrock.c: the generated runtime's side toward Bedrock (docs/lang.md section
 * 4, docs/lang_plan.md A7, docs/mailbox.md 9): channels across cells, the
 * events of the completion queue, spawn and the entry of a spawned cell. C
 * written into the declarations between the channel operations and the
 * scheduler of lang/crt.c, which call into it: the source files of
 * lang/crtbedrock/, the same in every program, and g_enter, generated here from
 * the program's roots.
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
 *    a record of its own. Decision: the cell is one holder to Bedrock of each
 *    side, whatever the count of its handles: clone and drop count in the
 *    record, the side's last handle drops the capability, and a handle
 *    that leaves is a CAP_CLONE of it, or the capability itself when it is
 *    the side's last here, so that a channel handed on whole costs no op.
 *  - A message. The value's bytes are the payload, an arr's elements alone
 *    (lang/cmsg.c), and its handles the message's capabilities, in the
 *    order of the type's descriptor (g_caps): on the way out each field is
 *    prepared, the payload goes with the fields zeroed, and once Bedrock has the
 *    message the sender's fields are zeroed and its counts released; a
 *    refused message leaves them as they were. On the way in the bytes are
 *    verified (g_msg_ok), the capabilities counted against the descriptor,
 *    and each becomes the field's handle; a malformed message is dropped,
 *    its capabilities retired, and counted (lang.md 4).
 *  - Sending. A send completes at once, or Bedrock holds it pending and says
 *    TAKEN or CLOSED with its seq, which the sender parks on (docs/mailbox.md
 *    3). Decision: nothing the other side of a channel can bring about ends
 *    the cell in a send. A queue with all its slots used is a wait: the
 *    send asks Bedrock to say when there is room (SYS_MSG_ROOM, docs/mailbox.md
 *    decision 14), the sender parks on the record, and the ROOM event
 *    retries ordinary sends in order (lang/crtbedrock/send.c g_bedrock_resend).
 *    A blocking select asks for ROOM with NOW. Only the coroutine may
 *    retry its cases and commit one. A message whose
 *    handles Bedrock will not carry on that channel is false, and so is a send
 *    Bedrock has no room for and tells nothing more of: one toward a device's
 *    end, or of a cell with SYS_SENDS_PENDING_MAX sends pending. The
 *    coroutine keeps which it was, and a failed try says so. A message is
 *    at most SYS_MSG_MAX bytes; a canceled ordinary send uses SYS_MSG_NOW
 *    and never waits; a send Bedrock holds pending cannot be taken back, so a
 *    sender canceled while it waits for its TAKEN may still be received,
 *    and one canceled while it waits for room has sent nothing. A send
 *    whose next step is a recv, which the compiler finds (lang/cco.c
 *    send_then), rides with that recv's pull and WAIT when nothing else
 *    in the cell would run or ring first (lang/crtbedrock/send.c g_bedrock_then):
 *    one doorbell where a request and its reply rang two, and the one
 *    that ends in WAIT, which Bedrock's hand-off needs (docs/m3.md 2). Bedrock makes
 *    the pull when the send completes, at once or as its TAKEN or CLOSED
 *    is owed (SYS_RECV_IF_SENT), so that no credit is out for a recv the
 *    coroutine has not reached.
 *  - Receiving. The cell is counted on every endpoint it receives from, by
 *    a MSG_RECV with SYS_RECV_COUNTED when the record is made, and pulls one
 *    credit per receiver parked on the record, pushed, so that the WAIT of
 *    the scheduler flushes it. Separate records for the same receiver share
 *    their pulls (docs/mailbox.md 4). A message goes to the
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
 *  - Spawning. spawn parks its coroutine on the Cell capability CELL_FORK gave
 *    until the cell's READY or ENDED (docs/mailbox.md 6), and ends this
 *    cell, as a refused CELL_FORK does, when the cell ended in its start. The
 *    start is looked for between every two turns of the scheduler while a
 *    spawn waits, and behind a message the cell cannot take yet, and each
 *    READY and ENDED so read is taken out of the queue (g_bedrock_notices). The
 *    program rings CELL_READY itself (cell_starts_itself, lang/emit.c), so a
 *    start is all that runs before the entry: the roots, the globals'
 *    initializers and, in a spawned cell, the check of its first message.
 *  - Lending. Track the original Memory handle until RETURNED or drop.
 *    A waiting lender uses the same scan as a waiting spawn. Bedrock
 *    owns the grant even while the message is pending.
 *  - Kinds. No op says what a capability is, so one that arrived is what the
 *    sender's field said (the record's foreign bit): a wrong one reads as a
 *    closed channel where it is used, and goes on whole, as it came, where
 *    it is passed on; neither ends the cell.
 *
 * Limits stated rather than built, each for want of something Bedrock does not
 * say (lang.md 8): a cell that waits on other cells while a message it has no room for
 * heads its queue ends with a message, which a
 * peer that sends it large or handle-laden messages unasked can bring
 * about, but for a spawn or loan waiting for a notice behind that message
 * (g_bedrock_notices) in a loop of WAITs that return at once, for want of an op
 * that sleeps until a new event, unless what came unasked fills the whole
 * queue, which leaves no room for the notice, and but for a cell with a
 * select that waits until a deadline, whose coroutine may receive the
 * message once awake, in the same loop until then; two rchans of one Channel
 * that reached a cell by different ways are two records, and Bedrock names
 * one of them in every event, so a receiver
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

/* The parts that are the same in every program are plain C under
 * lang/crtbedrock/, read into this compiler with #embed and written into a
 * program's declarations as they stand, in this order. None is a
 * translation unit of its own: each names what lang/crt.c generates per
 * program (G_WAIT_MAX, which sizes struct g_co, and the tables g_cos,
 * g_roots and g_msgs), so it is compiled where those are, in the
 * program's C, and cannot be an object linked into every cell. #embed is
 * C23's, which clang 19 and later read in C11 with this one warning. */
#ifndef __has_embed
    #error \
        "lang/crtbedrock.c reads lang/crtbedrock/ with #embed: clang 19 (Apple clang 17) or later"
#endif
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
static const char rt_xfer[] = {
#embed "crtbedrock/xfer.c" suffix(, 0)
};
static const char rt_handles[] = {
#embed "crtbedrock/handles.c" suffix(, 0)
};
static const char rt_send[] = {
#embed "crtbedrock/send.c" suffix(, 0)
};
static const char rt_events[] = {
#embed "crtbedrock/events.c" suffix(, 0)
};
static const char rt_spawn[] = {
#embed "crtbedrock/spawn.c" suffix(, 0)
};
#pragma clang diagnostic pop

void emit_runtime_cells(struct emitter* em) {
    ebuf_put(&em->decls, rt_xfer);
    ebuf_put(&em->decls, rt_handles);
    ebuf_put(&em->decls, rt_send);
    ebuf_put(&em->decls, rt_events);
    ebuf_put(&em->decls, rt_spawn);
}

/* g_enter: what a spawned cell runs, by the entry CELL_FORK was given, a root's
 * tag (lang/cco.c xspawn). The first message is the arguments' record:
 * verified field by field as a message of each parameter's type, its
 * capabilities counted, then the fields into the root's frame and the
 * capabilities made their handles. Decision: the parent is this binary, so a
 * first message that is not the entry's arguments is a bug and ends the
 * cell with a message. The root runs as the cell's first coroutine on
 * stacks from the free list, as a root spawn coro starts does, once CELL_READY has
 * told the spawner that the start is done, and its return ends the cell
 * with 0. */
void emit_runtime_enter(struct emitter* em) {
    struct checker* ck = em->ck;
    struct ebuf*    b = &em->decls;
    char            rn[CX_MAX];
    /* Before main: the boot channel's record, when the program has an
     * endpoint T and Bedrock gave the cell a boot Channel (lang/cmsg.c xendpoint
     * keeps the one message type of it). */
    ebuf_put(b, "static void g_boot_start(void) {\n");
    if (em->envelope_tag)
        ebuf_printf(
            b,
            "    if (g_boot->boot_grants) g_envelope_chan = g_boot_open(%u);\n",
            em->envelope_tag);
    if (em->boot_tag != 0) {
        ebuf_printf(
            b,
            "    if (!g_envelope_chan && g_boot->boot_cap != 0) {\n"
            "        g_boot_chan = g_boot_open(%u);\n"
            "    }\n",
            em->boot_tag);
    }
    if (em->revisions_tag)
        ebuf_put(b, "    g_revisions_chan = g_events_open(G_REVISIONS, 0);\n");
    if (em->frames_tag != 0) {
        ebuf_printf(b, "    g_frames_chan = g_events_open(%u, 0);\n", em->frames_tag);
    }
    /* Decision: the input events' stash is SYS_INPUT_QUEUE records, what Bedrock
     * holds for a slow holder, so that a burst Bedrock would hold for a C cell is
     * held here too. Moves count among them, where Bedrock keeps only the latest
     * beside its others, so a program that leaves a long run of moves
     * unread loses an older record sooner than Bedrock would. Bedrock refills the
     * completion queue while the scheduler reads it, and the scheduler reads
     * it out before a coroutine runs, so the records of one INPUT_WRITE
     * reach the record together, not one at a time as a C cell takes them
     * from Bedrock's queue: with another record's SYS_CQ_ENTRIES, a move and 25
     * wheel steps in one write left the compositor the move and the last
     * 16. Only programs with std.input.events T reserve this storage, separate
     * from the buffers available to application channels. */
    if (em->inputs_tag != 0) {
        ebuf_printf(b, "    g_inputs_chan = g_events_open(%u, SYS_INPUT_QUEUE);\n", em->inputs_tag);
    }
    ebuf_put(b, "}\n\n");
    if (em->entry_named) {
        ebuf_put(
            b,
            "/* Whether a spawned cell of the entry was named, and has a table of its\n"
            " * own, which it reads before its initializers (lang/croot.c). */\n"
            "static int g_entry_named(uint64_t entry) {\n");
        uint32_t cases = 0;
        for (uint32_t k = 1; k <= em->co_count; k++) {
            uint32_t g = em->co_roots[k];
            if (em->spawned[g] && em->named[g]) {
                ebuf_printf(b, "%s    case %u:\n", cases == 0 ? "    switch (entry) {\n" : "", k);
                cases++;
            }
        }
        ebuf_put(
            b,
            cases == 0 ? "    (void)entry;\n    return 0;\n}\n\n"
                       : "        return 1;\n    default: return 0;\n    }\n}\n\n");
    }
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
                "        g_cos[slot].u->fr_%s.p%u = a.p%u;\n",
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
        "    default: G_FAIL(\"spawn: an entry the binary does not have\\n\");\n"
        "    }\n"
        "    cell_event_done();\n"
        "    cell_ready(); /* the start is done: the root runs next */\n"
        "    g_sched(slot);\n"
        "}\n");
}
