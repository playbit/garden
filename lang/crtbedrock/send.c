/* lang/crtbedrock/send.c: MSG_SEND of a value, the promotion of a record, and
 * send and recv on a record that crosses. Part of the generated runtime's
 * side toward Bedrock (lang/crtbedrock.c): written into each program's C behind
 * lang/crtbedrock/handles.c and before lang/crtbedrock/events.c. */

/* Whether g_out_sent, once Bedrock has x, only lets go of what the message
 * took: no capability that moves whole (no clone of it made) closes a
 * record another holder or a parked coroutine of this cell still uses, or
 * the receiving side of rc, the record of next, or drops what a record
 * stashed, whose handles would go to Bedrock as drops; and no side the message
 * carries as often as it is held, every one of them a clone, lets go of
 * the side's own capability, a CAP_DROP (g_bedrock_last_w, g_bedrock_last_r). rc's
 * own wchan may go whole, the request that carries where to answer: it
 * closes only rc's sending side, unless rc is a duplex boot endpoint, one
 * capability for both sides. A message that would is sent before the
 * WAIT of the recv after it, as without a ride, so that those drops and
 * wakes come before the cell sleeps. */
static int g_moves_quietly(const struct g_xfer* x, const struct g_chan* rc) {
    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */
        if (x->kind[i] == G_K_MAILBOX)
            return 0; /* retiring its standing traffic may drop attachments */
        if (x->kind[i] == G_K_CAP) {
            continue;
        }
        const struct g_chan* ch = g_chan_at(*x->field[i]);
        int32_t              held = x->kind[i] == G_K_W ? ch->writers : ch->readers;
        if (x->made[i]) {
            int32_t carried = 0;
            for (uint32_t j = 0; j < x->n; j++) { /* Bound: SYS_MSG_CAPS */
                carried += x->kind[j] == x->kind[i] && g_chan_at(*x->field[j]) == ch;
            }
            if (carried >= held) {
                return 0;
            }
            continue;
        }
        int same = ch == rc && (x->kind[i] == G_K_R || rc->bedrock_w == rc->bedrock_r);
        if (same || held != 1 || ch->recvq != 0 || ch->sendq != 0
            || (x->kind[i] == G_K_R && ch->count != 0))
        {
            return 0;
        }
    }
    return 1;
}

static const struct sys_event* g_bedrock_next(void);

/* The record of next, an rchan the sending coroutine receives from as
 * the next thing it does (lang/cco.c send_then), when that receive would
 * park and its WAIT would be the cell's next doorbell; else 0. Then the
 * send rides with the receive's pull and that WAIT (docs/mailbox.md 3,
 * "A send and the WAIT for its answer share a doorbell"), and Bedrock may hand
 * this cell's thread to the peer the send wakes (docs/m3.md 2). Asked
 * once the message x is made, whose promotions may wake coroutines
 * (g_promote). The receive would park: its record crosses, is not closed,
 * holds nothing stashed and has no receiver parked ahead of it, nor a
 * ride whose send is pending, whose credit is not the record's yet (a
 * ride after it would ask for none and sleep without its own), and x
 * moves nothing that Bedrock having it would close or drop here
 * (g_moves_quietly). Its WAIT would come next: nothing else in the cell is
 * ready, no spawn waits and no record settles, which would each run or
 * ring first, and no event is on the queue, looked at last since the
 * look includes a message held aside from a full CQ and takes what is
 * the runtime's own, as dispatch does before WAIT; and the coroutine is not
 * canceled, which sends with SYS_MSG_NOW and receives nothing. The WAIT
 * sleeps only when the send was not refused (cell/sys.h, SYS_OP_WAIT),
 * and then the coroutine would have slept in its receive or on the send's
 * seq all the same, no later than the deadline the scheduler's WAIT would
 * have carried, which the ride's carries (g_bedrock_ride). */
static struct g_chan* g_bedrock_then(int64_t next, const struct g_xfer* x) {
    if (next == 0 || g_runq != 0 || g_spawns != 0 || g_settling != 0 || g_cos[g_current].canceled) {
        return (struct g_chan*)0;
    }
    struct g_chan* rc = g_chan_at(next);
    if (!rc->bedrock || rc->bedrock_r == 0 || rc->aliased || g_recv_dead(rc) || rc->count != 0
        || rc->recvq != 0 || rc->then_seq != 0 || (rc->duplex && g_mail_waiting(rc->bedrock_r))
        || !g_moves_quietly(x, rc) || g_bedrock_next() != (const struct sys_event*)0)
    {
        return (struct g_chan*)0;
    }
    return rc;
}

/* The send of g_bedrock_msg, n bytes at p with x's handles, ridden with the
 * recv on then (g_bedrock_then): the send, then's pull of one credit when it
 * has none, and a WAIT as one doorbell. Bedrock makes the pull when the send
 * completes (SYS_RECV_IF_SENT), which is when the coroutine goes on to
 * its recv: now, and the credit is counted asked; or for a pending send
 * as its TAKEN or CLOSED is owed, ahead of any message the credit lets
 * in, and the record keeps the seq until that event counts the credit
 * (g_bedrock_note), so that a receiver that parks on it meanwhile still asks
 * for its own (g_bedrock_pull). Behind a refused send nothing is asked, as
 * without the ride. Decision: a pending send's credit is asked whatever
 * the record holds by the time the send completes, where the recv
 * unridden would reuse a credit another receiver left over meanwhile (a
 * select's other case won, a poll, a cancel), so the record may let in
 * one message more, which waits in its stash for the next receive; and a
 * coroutine canceled while its send is pending leaves the credit out, as
 * one canceled parked in its recv does. Telling the cell whether Bedrock made
 * the pull would cost the TAKEN and CLOSED events a field. The WAIT
 * carries the soonest deadline of a parked select (lang/crt.c g_until), as
 * the scheduler's would: one that ends with nothing unread behind a send
 * that was not refused ended at that deadline, and what is due wakes
 * (g_timers) before the coroutine goes on to its recv. With an event the
 * clock is read where the scheduler hands it out, as after its own WAIT. */
static int64_t g_bedrock_ride(
    struct g_chan* ch,
    const uint8_t* p,
    int64_t        n,
    struct g_xfer* x,
    uint32_t       flags,
    struct g_chan* then) {
    int64_t pull = then->credits == 0 ? then->bedrock_r : 0;
    int64_t until = g_until();
    int64_t r = cell_msg_send_pull_wait(
        ch->bedrock_w,
        n != 0 ? p : (const void*)0,
        (uint64_t)n,
        x->caps,
        x->n,
        flags,
        pull,
        (uint64_t)until);
    if (pull != 0 && r == 0) {
        then->credits = 1;
        then->asked = g_rings;
    } else if (pull != 0 && r > 0) {
        then->then_seq = r;
    }
    g_pulls = 0;
    g_rings++;
    g_waits++;
    if (until != 0 && r >= 0 && cell_event_peek(0) == (const struct sys_event*)0) {
        g_timers();
    }
    return r;
}

/* Local sends can hold a larger payload or more attachments than Bedrock. */
enum { G_WIRE_BYTES = 1, G_WIRE_CAPS };

static int g_wire_refusal(const struct g_msgt* m, const uint8_t* p, int64_t size) {
    int64_t bytes = size - (m->elem ? 8 : 0);
    if (bytes < 0 || bytes > SYS_MSG_MAX)
        return G_WIRE_BYTES;
    if (m->ncaps <= SYS_MSG_CAPS)
        return 0;
    uint32_t present = 0;
    for (uint32_t k = 0; k < m->ncaps; k++) {
        const struct g_capd* d = &g_caps[m->caps + k];
        if ((!d->opt || p[d->opt - 1]) && ++present > SYS_MSG_CAPS)
            return G_WIRE_CAPS;
    }
    return 0;
}

/* The value at src, size bytes of the record's message type, as one
 * MSG_SEND: its bytes through RAM when they lie elsewhere or hold handles
 * (the copy goes with the handle fields zeroed), its handles as the
 * message's capabilities. 1 sent, *seq 0 when it completed at once, else
 * the seq its TAKEN or CLOSED names; 0 not sent, g_refused saying why when
 * no close did it; 2 refused but, asked with
 * SYS_MSG_ROOM, Bedrock says when to send again (SYS_EVENT_ROOM, g_bedrock_resend);
 * 3 not now, with SYS_MSG_NOW. Decision: nothing a peer can bring about
 * ends the cell here. A full queue is a wait, since its depth and fill
 * are the other side's choice (docs/mailbox.md 3); a refusal for room Bedrock
 * tells nothing more of is false (G_NO_ROOM): clipboard or network, or a cell
 * with SYS_SENDS_PENDING_MAX sends pending; a refusal of
 * the capability closes a record whose capability arrived, which is then
 * no endpoint with SEND; a refusal of a message with handles, or of an
 * empty one, is false (G_NO_WAY): Bedrock carries no handle of a channel
 * through that channel, and a handle that arrived may be one, and a
 * port's end takes no empty message. Any other refusal is a bug in the
 * program and ends the cell. With next, the rchan the sender receives
 * from next, the send may ride with that receive's pull and the WAIT it
 * would ring, one doorbell (g_bedrock_then, g_bedrock_ride). */
G_COLD int g_bedrock_msg(
    struct g_chan* ch, void* src, int64_t size, uint32_t flags, int64_t* seq, int64_t next) {
    uint32_t tag = ch->tag;
#if G_PACKET_TAG
    if (ch->duplex && tag == G_PACKET_TAG)
        tag = G_PACKET_SEND_TAG;
#endif
    const struct g_msgt* m = &g_msgs[tag];
    const uint8_t*       p = (const uint8_t*)src;
    int64_t              n = size;
    struct g_xfer        x;
    *seq = 0;
    g_refused = 0;
    if (ch->closed_w) {
        return 0;
    }
    if (m->elem != 0) { /* an arr: its elements alone (lang/cmsg.c) */
        p += 8;
        n -= 8;
    } else if (m->size == 0) {
        G_FAIL("send: a value of this type does not cross cells\n");
    }
    int wire = g_wire_refusal(m, src, size);
    if (wire && (flags & SYS_MSG_NOW)) {
        g_refused = G_NO_WAY;
        return 0;
    }
    if (wire == G_WIRE_BYTES)
        G_FAIL("send: a message larger than SYS_MSG_MAX\n");
    if (wire == G_WIRE_CAPS)
        G_FAIL("send: more than SYS_MSG_CAPS handles in a message\n");
    x.n = 0;
    if (!g_msg_out(tag, src, &x)) {
        g_out_refused(&x);
        /* No ROOM event can report a change to a local attachment. */
        if (g_refused == G_BUFFERED)
            *seq = G_SEQ_DRAIN;
        return 0;
    }
    uint64_t a = (uint64_t)(uintptr_t)p;
    if (x.n != 0 || (n != 0 && (a < SYS_CELL_RAM_IPA || a + (uint64_t)n > SYS_BOOT_END))) {
        memcpy(g_bounce, p, (size_t)n);
        for (uint32_t i = 0; i < x.n; i++) { /* Bound: SYS_MSG_CAPS */
            memset(g_bounce + ((const uint8_t*)x.field[i] - (const uint8_t*)src), 0, 8);
        }
        p = g_bounce;
    }
    struct g_chan* then = g_bedrock_then(next, &x);
    int64_t        r = 0;
    if (then != (struct g_chan*)0) {
        r = g_bedrock_ride(ch, p, n, &x, flags, then);
    } else {
        r = hcall_flags(
            SYS_OP_MSG_SEND,
            flags,
            (uint64_t)ch->bedrock_w,
            n != 0 ? (uint64_t)(uintptr_t)p : 0, /* an empty payload has no address */
            (uint64_t)n,
            x.n != 0 ? (uint64_t)(uintptr_t)x.caps : 0,
            x.n,
            0);
    }
    if (r >= 0) {
        g_out_sent(&x);
        *seq = r;
        return 1;
    }
    g_out_refused(&x);
    g_refused = 0; /* a send inside a promotion above may have left its own */
    if (r == SYS_E_CLOSED) {
        ch->closed_w = 1;
        return 0;
    }
    if (r == SYS_E_AGAIN) {
        return 2;
    }
    if (r == SYS_E_FULL) {
        g_refused = G_NO_ROOM;
        return (flags & SYS_MSG_NOW) != 0 ? 3 : 0;
    }
    if (r == SYS_E_INVALID || r == SYS_E_RIGHTS) {
        if (x.n != 0 || n == 0) { /* an empty message: a port's end takes none */
            g_refused = G_NO_WAY;
            return 0;
        }
        if (ch->foreign) {
            ch->closed_w = 1;
            return 0;
        }
    }
    G_FAIL("send: refused by Bedrock\n");
}

/* The senders parked on the record for room (their wait's seq is
 * G_SEQ_ROOM). A select wakes to retry all its cases in order. Ordinary
 * sends are retried in the order they parked: woken to true,
 * or to false with the reason kept (g_send_resume) when Bedrock refuses the
 * value or the direction has closed, or left parked on the seq of a send
 * that is pending now. A refusal blocks later ordinary sends until
 * another ROOM or cancellation. Still wake every select: a smaller
 * port send may fit. Also used for senders a promotion finds parked. The
 * coroutine stays parked throughout, its value where it left it. One
 * canceled is woken and leaves the queue at its own turn (g_task_drop,
 * g_chan_resume), which may come after this: it is passed over, and has
 * sent nothing. A node waits for no room while it is sent, and what
 * follows it is read after: a value's handle may be the record's own
 * capability on its way out, which wakes those that wait
 * (g_bedrock_room_gone). Bound: the parked senders. */
static void g_bedrock_resend(struct g_chan* ch) {
    int     blocked = 0;
    int64_t seq = 0;
    int32_t next = 0;
    for (int32_t n = ch->sendq; n != 0; n = next) {
        struct g_wait* wn = g_node(n);
        struct g_co*   co = &g_cos[n / (int32_t)G_WAIT_MAX];
        next = wn->next;
        if (wn->seq != G_SEQ_ROOM)
            continue;
        if (co->status == G_WAIT_SELECT) {
            /* Retry the whole select, even in a canceled task. Its other
             * cases leave too, including any on this same queue. */
            g_fire(n, -2);
            continue;
        }
        if (blocked || co->status != G_WAIT_CHAN || co->canceled)
            continue;
        wn->seq = 0;
        int sent = g_bedrock_msg(ch, wn->data, wn->size, SYS_MSG_ROOM, &seq, 0);
        next = wn->next; /* before a fire takes the node off the queue */
        if (sent == 2) {
            wn->seq = G_SEQ_ROOM;
            blocked = 1;
            continue;
        }
        if (sent != 1) {
            co->refused = g_refused;
            g_fire(n, -3);
        } else if (seq == 0) {
            g_fire(n, n % (int32_t)G_WAIT_MAX);
        } else {
            wn->seq = seq;
        }
    }
}

/* Check the whole FIFO and discover every local channel it carries.
 * Walk cursor copies. Each local channel is visited once, even in a cycle.
 * Bedrock forbids sending a reader into its own queue. A clone of the
 * writer is fine: promotion holds the original until replay finishes.
 *
 * Prepare existing capabilities as for a real send, including endpoint
 * clones. An imported endpoint that must move whole can go only once.
 * On a private rendezvous without credit, NOW checks TRANSFER but cannot
 * move anything (mailbox.md 3, 5). A transferable batch gets SYS_E_FULL. */
G_COLD uint32_t g_promotion_queues(struct g_chan** todo) {
    static int64_t reader;
    int64_t        writer = 0;
    uint8_t        seen[G_CHANNELS_MAX + 1] = { 0 };
    seen[todo[0] - g_chans] = 1;
    uint32_t count = 1;
    uint8_t  refused = 0;
    for (uint32_t i = 0; !refused && i < count; i++) {
        struct g_chan        q = *todo[i];
        const struct g_msgt* m = &g_msgs[q.tag];
        int64_t              size = 0;
        if ((!m->size && !m->elem) || q.cap > SYS_CHANNEL_DEPTH) {
            refused = G_BUFFERED;
            break;
        }
        while (!refused && q.count) {
            uint8_t* p = g_buf_first(&q, &size);
            if (g_wire_refusal(m, p, size)) {
                refused = G_BUFFERED;
                break;
            }
            struct g_xfer x = { 0 };
            for (uint32_t k = 0; !refused && k < m->ncaps; k++) {
                const struct g_capd* d = &g_caps[m->caps + k];
                if (d->opt && !p[d->opt - 1])
                    continue;
                int64_t* field = (int64_t*)(void*)(p + d->off);
                int      imported = 0;
                if (d->kind == G_K_W || d->kind == G_K_R) {
                    struct g_chan* ch = g_chan_at(*field);
                    if (!ch->bedrock) {
                        if (ch == todo[i] && d->kind == G_K_R) {
                            refused = G_BUFFERED;
                            break;
                        }
                        if (!seen[*field]) {
                            todo[count++] = ch;
                            seen[*field] = 1;
                        }
                        continue;
                    }
                    imported = ch->foreign;
                }
                if (!g_out_one(&x, field, d->kind)) {
                    refused = g_refused == G_NO_ROOM ? G_NO_ROOM : G_BUFFERED;
                } else if (imported && !x.made[x.n - 1]) {
                    if (seen[*field])
                        refused = G_BUFFERED;
                    seen[*field] = 1;
                }
            }
            g_buf_pop(&q);
            if (refused || !x.n) {
                g_out_refused(&x);
                continue;
            }
            if (!writer) {
                writer = cell_channel_create(0, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &reader);
                if (writer == SYS_E_FULL) {
                    g_out_refused(&x);
                    g_refused = G_NO_ROOM;
                    return 0;
                }
                if (writer <= 0
                    || hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_COUNTED, reader, 0, 0, 0, 0, 0) < 0)
                    G_FAIL("channel: cannot check buffered handles\n");
            }
            int64_t r = cell_msg_send_attached(writer, NULL, 0, x.caps, x.n, SYS_MSG_NOW);
            g_out_refused(&x);
            if (r == SYS_E_RIGHTS || r == SYS_E_INVALID) {
                refused = G_BUFFERED;
            } else if (r != SYS_E_FULL) {
                G_FAIL("channel: unexpected result checking buffered handles\n");
            }
        }
    }
    if (writer) {
        g_bedrock_drop((uint64_t)writer);
        g_bedrock_drop((uint64_t)reader);
    }
    if (refused)
        g_refused = refused;
    return refused ? 0 : count;
}

/* Only after every accepted FIFO has crossed may a parked send move an
 * imported endpoint whole. Selects retry all cases. Ordinary senders
 * keep their order and wait for ROOM or TAKEN as on any Bedrock send. */
static void g_promote_resume(struct g_chan* ch) {
    const struct g_msgt* m = &g_msgs[ch->tag];
    int32_t              head = 0;
    int32_t              tail = 0;
    for (int32_t n = g_q_pop(&ch->sendq, &ch->sendq_tail); n != 0;
         n = g_q_pop(&ch->sendq, &ch->sendq_tail)) { /* Bound: the parked senders */
        struct g_co*   co = &g_cos[n / (int32_t)G_WAIT_MAX];
        struct g_wait* offer = g_node(n);
        if (co->status == G_WAIT_SELECT) {
            g_fire(n, -2);
        } else if (!co->canceled && g_wire_refusal(m, offer->data, offer->size)) {
            co->refused = G_NO_WAY;
            g_fire(n, -3);
        } else {
            offer->seq = G_SEQ_ROOM; /* sent below, in the order they parked */
            g_q_push(&head, &tail, n);
        }
    }
    ch->sendq = head;
    ch->sendq_tail = tail;
    g_bedrock_resend(ch);
    ch->room = 0; /* the buffer goes back to the arena; a stash comes with a need */
    ch->cap = 0;
    if (--ch->readers != 0) {
        g_bedrock_pull(ch);
    } else {
        g_bedrock_last_r(ch);
    }
    if (--ch->writers == 0) {
        g_bedrock_last_w(ch);
    }
}

/* Discover the reachable local channels once. Reserve their endpoints
 * before moving anything, so a failed creation leaves every queue local.
 * Hold both sides through replay, even when a queued value carries the
 * last handle. No local coroutine runs here. Each promotion started by a parked
 * sender visits only channels that are still local. */
static int g_promote(struct g_chan* first) {
    static int64_t       other; /* in cell RAM for CHANNEL_CREATE */
    const struct g_msgt* m = &g_msgs[first->tag];
    if (!m->size && !m->elem)
        G_FAIL("channel: values of its type do not cross cells\n");
    if (first->cap > SYS_CHANNEL_DEPTH)
        G_FAIL("channel: a buffer of more than SYS_CHANNEL_DEPTH values does not cross cells\n");

    struct g_chan* todo[G_CHANNELS_MAX] = { first };
    uint32_t       count = g_promotion_queues(todo);
    if (!count)
        return 0;
    for (uint32_t i = 0; i < count; i++) {
        struct g_chan* ch = todo[i];
        int64_t        w = cell_channel_create(
            ch->cap,
            SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
            SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            &other);
        if (w == SYS_E_FULL) {
            for (uint32_t j = 0; j < i; j++) {
                g_bedrock_drop(todo[j]->bedrock_w);
                g_bedrock_drop(todo[j]->bedrock_r);
                todo[j]->bedrock_w = todo[j]->bedrock_r = 0;
            }
            g_refused = G_NO_ROOM;
            return 0;
        }
        if (w <= 0)
            G_FAIL("channel: Bedrock refused to make a Channel\n");
        ch->bedrock_w = w;
        ch->bedrock_r = other;
    }
    for (uint32_t i = 0; i < count; i++) {
        struct g_chan* ch = todo[i];
        if (!g_count_reader(ch))
            G_FAIL("channel: Bedrock refused the pull on a new Channel\n");
        ch->bedrock = 1;
        ch->writers++;
        ch->readers++;
    }
    for (uint32_t i = 0; i < count; i++) {
        struct g_chan* ch = todo[i];
        while (ch->count) {
            int64_t  size, seq;
            uint8_t* p = g_buf_first(ch, &size);
            /* An earlier replay may have put the last local reader into
             * another queue. Its clone still reads this FIFO. */
            int sent = g_bedrock_msg(ch, p, size, SYS_MSG_NOW, &seq, 0);
            if (sent != 1)
                g_require_xfer_room();
            if (sent != 1 || seq)
                G_FAIL("channel: cannot replay an accepted value\n");
            g_buf_pop(ch);
        }
    }
    for (uint32_t i = 0; i < count; i++)
        g_promote_resume(todo[i]);
    return 1;
}

/* Even a same-cell borrower needs a distinct, nondelegable grant. */
#if G_LOANS
G_RT int g_send_lent(int64_t h, void* src, int64_t size, int64_t next) {
    struct g_chan* ch = g_chan_at(h);
    if (!ch->bedrock && (!ch->readers || !g_promote(ch))) {
        g_cos[g_current].refused = ch->readers ? g_refused : 0;
        return 0;
    }
    return g_bedrock_send(ch, h, src, size, next);
}
#endif

/* send on a record that crosses: 1 true; 0 false (no receiver is left,
 * Bedrock has no room it tells of, Bedrock will not carry the value's handles
 * there, or canceled where it would wait), the coroutine's refused saying
 * which when it is not a close; 2 parked, on the seq of a pending send or
 * for room at a queue with every slot used (G_SEQ_ROOM, g_bedrock_resend). With
 * next, the rchan the coroutine receives from next, the send may ride
 * with that receive's WAIT (g_bedrock_then): the cell sleeps in the send,
 * and the receive finds its credit asked for and its message on the
 * queue or on the way. */
G_COLD int g_bedrock_send(struct g_chan* ch, int64_t h, void* src, int64_t size, int64_t next) {
    struct g_co* me = &g_cos[g_current];
    int64_t      seq = 0;
    int sent = g_bedrock_msg(ch, src, size, me->canceled ? SYS_MSG_NOW : SYS_MSG_ROOM, &seq, next);
    if (sent == 2) {
        seq = G_SEQ_ROOM;
    } else if (sent != 1) {
        me->refused = g_refused;
        return 0;
    } else if (seq == 0) {
        return 1;
    }
    me->nwait = 0;
    g_register(h, src, size, 1)->seq = seq;
    g_park(G_WAIT_CHAN, 1);
    return 2;
}

/* Post at most one message. Bedrock may keep it pending until a peer receives.
 * No coroutine parks on its completion. A local rendezvous needs a reader. */
G_RT int g_chan_post(int64_t h, void* src, int64_t size) {
    struct g_chan* ch = g_chan_at(h);
    int64_t        seq = 0;
    return ch->bedrock ? g_bedrock_msg(ch, src, size, 0, &seq, 0) == 1
                       : ch->readers && g_chan_send_now(ch, src, size);
}

/* recv on a record that crosses: 1 Some, from the stash; 0 None (Bedrock said
 * no sender is left and the stash is drained, or canceled where it would
 * wait); 2 parked, with a credit pulled for it. */
G_COLD int g_bedrock_recv(struct g_chan* ch, int64_t h, void* dst) {
    if (g_bedrock_stashed(ch, dst)) {
        return 1;
    }
    if (g_recv_dead(ch) || g_cos[g_current].canceled) {
        return 0;
    }
    g_cos[g_current].nwait = 0;
    g_register(h, dst, 0, 0);
    g_park(G_WAIT_CHAN, 1);
    return 2;
}

G_RT uint8_t g_randombytes(void* dst, int64_t n) {
    if (n < 1 || n > SYS_RANDOM_MAX)
        return 0;
    if (hcall(SYS_OP_RANDOM, (uintptr_t)g_bounce, (uint64_t)n, 0, 0, 0, 0) != 0)
        return 0;
    memcpy(dst, g_bounce, (size_t)n);
    cell_erase(g_bounce, (size_t)n);
    return 1;
}

/* A raw duplex mailbox has no G channel record. Opt in to counted
 * delivery before passing the peer end. */
G_RT int64_t g_mail_offer(int64_t control, const void* bytes, int64_t size) {
    struct g_chan* ch = g_chan_at(control);
    if (size < 0 || size > SYS_MSG_MAX || !ch->bedrock)
        return SYS_E_INVALID;
    if (!ch->bedrock_w || ch->closed_w)
        return SYS_E_CLOSED;
    int64_t        peer = 0;
    const uint32_t duplex = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    int64_t        port = cell_channel_create(
        SYS_CHANNEL_DEPTH, duplex, duplex | SYS_RIGHT_TRANSFER, &peer);
    if (port < 0)
        return port;
    int64_t result = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, port, 0, 0, 0, 0, 0);
    if (result >= 0) {
        struct sys_attachment end = { (uint64_t)peer, duplex, SYS_CAP_MOVE };
        memcpy(g_bounce, bytes, (size_t)size);
        result = cell_msg_send_attached(ch->bedrock_w, size ? g_bounce : NULL, size, &end, 1, 0);
    }
    if (result >= 0)
        return port;
    g_bedrock_drop(peer);
    g_bedrock_drop(port);
    return result;
}

G_RT int64_t
g_mail_write(int64_t port, const void* bytes, int64_t size, int64_t gift, uint32_t flags) {
    int64_t result = SYS_E_BOUNDS;
    if (size >= 0 && size <= SYS_MSG_MAX) {
        struct sys_attachment mem = { (uint64_t)gift, SYS_RIGHT_READ, SYS_CAP_MOVE };
        /* As for typed sends, only cell RAM is directly readable by Bedrock. */
        uintptr_t a = (uintptr_t)bytes;
        if (size && (a < SYS_CELL_RAM_IPA || a > SYS_BOOT_END - (uint64_t)size)) {
            memcpy(g_bounce, bytes, (size_t)size);
            bytes = g_bounce;
        }
        result = cell_msg_send_attached(port, size ? bytes : NULL, size, &mem, gift != 0, flags);
    }
    if (result < 0 && gift)
        g_bedrock_drop(gift);
    return result;
}

/* Submit one channel depth at most, and publish every result in order.
 * Bedrock can read a cell-RAM span directly. A slice in a Memory mapping or
 * on a G data stack must stay in RAM until the last slot completes. */
G_RT int g_mail_submit_many(
    struct g_chan* ch,
    const uint8_t* bytes,
    int64_t        size,
    int64_t        width,
    int64_t*       results,
    int64_t        count) {
    if (!ch->bedrock_w || ch->closed_w || count < 1 || count > SYS_CHANNEL_DEPTH || width < 1
        || width > SYS_MSG_MAX || size != count * width)
        return 0;
    uintptr_t a = (uintptr_t)bytes;
    if (a < SYS_CELL_RAM_IPA || a > SYS_BOOT_END - (uint64_t)size) {
        static uint8_t stage[SYS_CHANNEL_DEPTH * SYS_MSG_MAX];
        memcpy(stage, bytes, (size_t)size);
        bytes = stage;
    }
    _Static_assert(SYS_CHANNEL_DEPTH < SYS_RING_SLOT_COUNT, "a send batch fits an empty ring");
    volatile struct sys_ring* ring = (volatile struct sys_ring*)SYS_RING_IPA;
    hcall_flush();
    uint32_t first = ring->head;
    for (int64_t i = 0; i < count; i++) {
        hcall_push(SYS_OP_MSG_SEND, ch->bedrock_w, (uintptr_t)(bytes + i * width), width, 0, 0, 0);
    }
    hcall_flush();
    g_pulls = 0; /* any earlier MSG_RECVs were rung before this batch */
    g_rings++;
    for (int64_t i = 0; i < count; i++) {
        results[i] = ring->slots[first].result;
        first = first + 1 == SYS_RING_SLOT_COUNT ? 0 : first + 1;
    }
    return 1;
}

/* Messages already captured with the grant precede its CQ events. A
 * nonzero-sequence CLOSED completes a send and belongs to its sender. */
static int64_t mail_read_queued(int64_t port, void* out, int64_t capacity, int64_t* gift) {
    const struct sys_event* saved = g_mail_take(port);
    for (uint32_t k = 0; k < SYS_CQ_ENTRIES; k++) {
        const struct sys_event* e = saved ? saved : cell_event_peek(k);
        if (!e)
            break;
        if (e->endpoint != (uint64_t)port)
            continue;
        if (e->kind == SYS_EVENT_CLOSED && e->size == sizeof(uint64_t)) {
            uint64_t seq;
            memcpy(&seq, e->payload, sizeof seq);
            if (seq != 0)
                continue;
            cell_event_remove(k);
            return SYS_E_CLOSED;
        }
        if (e->kind != SYS_EVENT_MESSAGE)
            continue;
        int64_t result;
        if (e->size > capacity || e->ncaps > 1
            || (e->ncaps && hcall(SYS_OP_MEM_MAP, e->caps[0], 0, 0, 0, 0, 0) < 0))
        {
            for (uint32_t i = 0; i < e->ncaps; i++)
                g_bedrock_drop(e->caps[i]);
            result = SYS_E_INVALID;
        } else {
            memcpy(out, e->payload, e->size);
            *gift = e->ncaps ? (int64_t)e->caps[0] : 0;
            result = e->size;
        }
        if (!saved)
            cell_event_remove(k);
        return result;
    }
    return SYS_E_BUSY;
}

G_RT int64_t g_mail_read(int64_t port, void* out, int64_t capacity, int64_t* gift) {
    *gift = 0;
    int64_t result = mail_read_queued(port, out, capacity, gift);
    if (result != SYS_E_BUSY)
        return result;
    int64_t poll = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, port, 1, 0, 0, 0, 0);
    if (poll < 0 && poll != SYS_E_CLOSED && poll != SYS_E_BUSY)
        return poll;
    /* An older pull can also have delivered to this handle. */
    result = mail_read_queued(port, out, capacity, gift);
    return result == SYS_E_BUSY && poll == SYS_E_CLOSED ? SYS_E_CLOSED : result;
}

/* sendraw (lang.md 2): n bytes at p as one message on the channel h, with
 * the gift when it is not 0. how says what the gift is (lang/cmsg.c
 * xsendraw): a Memory capability, of which a READ clone goes, the giver's
 * handle and mapping kept (0); such a clone the program made, which goes
 * itself (1); or a channel's sending handle (2), which goes as a typed
 * message's does (g_out_one, g_out_sent) and is dropped where nothing was
 * sent, since its binding is dead either way. 1 sent, at once or pending
 * (nobody waits on its TAKEN); 0 when the peer's queue is full, a new
 * pending send would exceed the cell's limit, the direction closed,
 * a device write failed, an empty message met a port,
 * or Bedrock will not carry the channel's handle on this channel: it is this
 * channel's own, it arrived without the right to pass on, or this
 * channel's far end takes no handle, as a port's, the clipboard's and a
 * UDP end's take none. That is a peer's word, which never ends the cell,
 * and as a typed send's (g_bedrock_msg) it is any refusal Bedrock calls invalid
 * or a matter of rights while a handle is attached. Other refusals are
 * errors in the caller. */
G_RT int g_sendraw(int64_t h, const void* p, int64_t n, int64_t gift, int how) {
    struct g_chan*        ch = g_chan_at(h);
    struct sys_attachment caps[1] = { 0 };
    struct g_xfer         x;
    int64_t               end = gift;
    x.n = 0;
    if (ch->bedrock && ch->closed_w) {
        if (how == 1 && gift)
            g_bedrock_drop((uint64_t)gift);
        if (how == 2)
            g_wchan_drop(gift);
        return 0;
    }
    if (!ch->bedrock || ch->bedrock_w == 0) {
        G_FAIL("sendraw: the channel does not cross cells\n");
    }
    if (n < 0 || n > (int64_t)SYS_MSG_MAX) {
        G_FAIL("sendraw: a message larger than SYS_MSG_MAX\n");
    }
    if (how == 2) {
        if (!g_out_one(&x, &end, G_K_W)) {
            g_wchan_drop(gift); /* its record holds no capability any more */
            return 0;
        }
        caps[0] = x.caps[0];
    } else if (gift != 0) {
        uint32_t rights = SYS_RIGHT_READ | SYS_RIGHT_DELEGATE;
        int64_t  c = how == 1 ? gift : hcall(SYS_OP_CAP_CLONE, (uint64_t)gift, rights, 0, 0, 0, 0);
        if (c <= 0) {
            G_FAIL("sendraw: the gift cannot be cloned\n");
        }
        caps[0] = (struct sys_attachment){ (uint64_t)c, rights, SYS_CAP_MOVE };
    }
    uint64_t a = (uint64_t)(uintptr_t)p;
    if (n != 0 && (a < SYS_CELL_RAM_IPA || a + (uint64_t)n > SYS_BOOT_END)) {
        memcpy(g_bounce, p, (size_t)n);
        p = g_bounce;
    }
    int64_t r = hcall(
        SYS_OP_MSG_SEND,
        (uint64_t)ch->bedrock_w,
        n != 0 ? (uint64_t)(uintptr_t)p : 0, /* an empty payload has no address */
        (uint64_t)n,
        gift != 0 ? (uint64_t)(uintptr_t)caps : 0,
        gift != 0 ? 1 : 0,
        0);
    if (r >= 0) {
        if (how == 2)
            g_out_sent(&x);
        return 1;
    }
    if (how == 2) { /* nothing moved */
        g_out_refused(&x);
        g_wchan_drop(gift);
        if (r == SYS_E_INVALID || r == SYS_E_RIGHTS)
            return 0;
    } else if (gift != 0) {
        g_bedrock_drop(caps[0].handle);
    }
    if (r == SYS_E_FULL || r == SYS_E_CLOSED || r == SYS_E_IO || (n == 0 && r == SYS_E_INVALID)) {
        return 0; /* the last: a port's end takes no empty message */
    }
    G_FAIL("sendraw: refused by Bedrock\n");
}
