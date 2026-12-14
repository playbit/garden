/* lang/crtbedrock/events.c: the events of the completion queue, each to its
 * record. Part of the generated runtime's side toward Bedrock (lang/crtbedrock.c):
 * written into each program's C behind lang/crtbedrock/send.c and before
 * lang/crtbedrock/spawn.c. */

/* The live record whose capability with RECV (recv) or with SEND is h. */
static struct g_chan* g_bedrock_record(uint64_t h, int recv) {
    for (uint32_t i = 1; h != 0 && i <= G_CHANNELS_MAX; i++) { /* Bound: the table */
        struct g_chan* ch = &g_chans[i];
        if (ch->live && ch->bedrock && (uint64_t)(recv ? ch->bedrock_r : ch->bedrock_w) == h) {
            return ch;
        }
    }
    return (struct g_chan*)0;
}

#if G_PADDED
/* The input protocol is chosen once, before processing (including stashing)
 * any message. Ordinary receivers retain their original exact-size check. */
G_RT int g_bedrock_padded(struct g_chan* ch, int64_t prefix, uint32_t full_kind) {
    const struct g_msgt* m = &g_msgs[ch->tag];
    if (!ch->bedrock || ch->bedrock_r == 0 || ch->closed_r || m->take || prefix < 4
        || prefix >= m->size || m->size > SYS_MSG_MAX
        || (ch->prefix != 0 && (ch->prefix != prefix || ch->full_kind != full_kind)))
        return 0;
    ch->prefix = (uint16_t)prefix;
    ch->full_kind = full_kind;
    return 1;
}

#endif

/* A message, or a frame event, to the record ch, 0 for none: verified as
 * a value of its record's type and its
 * capabilities counted against the descriptor, then copied to the first
 * parked receiver, whose binding has room for any size, or into the
 * stash, and its capabilities made the copy's handles. 1 consumed:
 * delivered, stashed, or dropped and counted (malformed, or for no record
 * of this cell: the last rchan dropped while it was on the queue); 0 it
 * waits at the head, since nothing receives and the stash, or the table
 * for the records of its handles, has no room: what came unasked takes
 * nothing the cell cannot spare. A message a credit asked for consumes
 * it; one on a settling record came unasked. Decision: a frame or input
 * event on a full stash drops the stash's oldest, and is dropped when
 * there is no room at all, never waiting at the head: Bedrock sends them for as
 * long as the Display or the Input is held, unasked, and one at the head
 * would stop every message and TAKEN behind it from reaching coroutines
 * that wait for them. */
static int g_bedrock_deliver(struct g_chan* ch, const struct sys_event* e, void* direct) {
    struct g_xfer x;
    g_xfer_event(&x, e);
    if (ch == (struct g_chan*)0) {
        g_xfer_retire(&x);
        g_events_dropped++;
        return 1;
    }
    const struct g_msgt* m = &g_msgs[ch->tag];
    int64_t              n = (int64_t)e->size;
    const uint8_t*       payload = e->payload;
    int                  ok = !(ch->strict && ch->malformed);
#if G_PADDED
    if (ch->prefix == 0) {
        ch->prefix = UINT16_MAX;
    } else if (ok && ch->prefix != UINT16_MAX) {
        uint32_t kind = 0;
        if (n >= 4)
            memcpy(&kind, payload, sizeof kind);
        ok = n == (kind == ch->full_kind ? m->size : ch->prefix);
        if (ok && n == ch->prefix) {
            memcpy(g_bounce, payload, (size_t)n);
            memset(g_bounce + n, 0, (size_t)(m->size - n));
            payload = g_bounce;
            n = m->size;
        }
    }
#endif
#if G_CONTROL_TAG
    /* KVR predates tagged grants. Populate the optional slots locally
     * before ordinary channel validation and ownership transfer. */
    if (ch == &g_chans[g_boot_chan] && !n && x.n == 2) {
        static const struct sys_boot_message boot = { .gpu_recv.tag = 1, .clipboard_grant.tag = 1 };
        payload = (const uint8_t*)&boot;
        n = sizeof boot;
    } else if (ch->tag == G_CONTROL_TAG) {
        static struct {
            uint32_t            kind, reserved;
            uint8_t             body[48];
            struct sys_cap_slot grant, port;
        } msg;
        memset(&msg, 0, sizeof msg);
        if (n == sizeof(struct kvr_control) && !x.n) {
            memcpy(&msg, payload, 16);
            ok = ok && (msg.kind == KVR_END || msg.kind == KVR_RETRY);
        } else if (n == sizeof(struct kvr_select) && x.n == 2) {
            memcpy(&msg, payload, 32);
            ok = ok && msg.kind == KVR_SELECT;
            msg.grant.tag = msg.port.tag = 1;
        } else if (n == sizeof(struct kvr_pair) && x.n == 1) {
            memcpy(&msg, payload, 56);
            ok = ok && msg.kind == KVR_PAIR;
            msg.port.tag = 1;
        } else
            ok = 0;
        payload = (const uint8_t*)&msg;
        n = sizeof msg;
    }
#endif
#if G_PACKET_TAG
    /* Construct the G value locally. No peer-provided bytes determine a
     * handle slot. The size query checks a Memory without mapping it. */
    if (ch->duplex && ch->tag == G_PACKET_TAG) {
        static struct {
            int64_t             size;
            struct sys_cap_slot gift;
            uint8_t             bytes[SYS_MSG_MAX];
        } packet;
        ok = ok && n <= SYS_MSG_MAX && x.n <= 1
          && (!x.n || hcall(SYS_OP_MEM_MAP, x.caps[0].handle, 0, 0, 0, 0, 0) >= 0);
        if (ok) {
            packet.size = n;
            packet.gift.tag = x.n;
            memcpy(packet.bytes, payload, (size_t)n);
            memset(packet.bytes + n, 0, SYS_MSG_MAX - (size_t)n);
            payload = (const uint8_t*)&packet;
            n = sizeof packet;
        }
    }
#endif
    if (ok && g_msg_ok(ch->tag, payload, n)) {
        g_msg_in(ch->tag, (void*)(uintptr_t)payload, &x, 0);
        ok = x.i == x.n;
    } else {
        ok = 0;
    }
    int32_t  node = ch->recvq;
    uint8_t* dst = (uint8_t*)0;
    if (ok && direct) {
        dst = direct;
    } else if (ok && node != 0) {
        dst = (uint8_t*)g_node(node)->data;
    } else if (ok) {
        if (x.recs != 0 && g_chan_free() < x.recs) {
            return 0;
        }
        dst = g_stash_alloc(ch, m->elem != 0 ? n + 8 : n);
        if (dst == (uint8_t*)0 && ch->events) {
            int64_t old = 0;
            if (g_buf_first(ch, &old) != (uint8_t*)0) {
                g_buf_pop(ch); /* the oldest goes, as Bedrock drops an old input record */
                g_events_dropped++;
                dst = g_stash_alloc(ch, m->elem != 0 ? n + 8 : n);
            }
            if (dst == (uint8_t*)0) {
                g_events_dropped++; /* no room at all: this one goes */
                return 1;
            }
        }
        if (dst == (uint8_t*)0) {
            return 0;
        }
    }
    if (!direct && !ch->settling && ch->credits != 0) {
        ch->credits--;
        if (ch->polled)
            ch->polled--;
    }
    if (!ok) {
        g_xfer_retire(&x);
        g_malformed++;
        ch->malformed = 1;
        if (ch->strict) {
            g_chan_closed(ch, &ch->recvq, &ch->recvq_tail);
        }
        g_bedrock_pull(ch);
        return 1;
    }
    if (m->elem != 0) { /* an arr: the length is the message's size */
        *(int64_t*)(void*)dst = n / m->elem;
        memcpy(dst + 8, payload, (size_t)n);
    } else {
        if (direct || node != 0)
            g_msg_take(ch->tag, dst, payload, n);
        else
            memcpy(dst, payload, (size_t)n); /* relocatable bytes in the stash */
    }
    x.i = 0;
    g_msg_in(ch->tag, dst, &x, 1);
    if (direct)
        return 2; /* a standing message read directly into its receiver */
    if (node != 0) {
        (void)g_q_pop(&ch->recvq, &ch->recvq_tail);
        g_fire(node, node % (int32_t)G_WAIT_MAX);
        g_bedrock_pull(ch);
    }
    return 1;
}

/* A message to the record of its endpoint. */
static int g_bedrock_message(const struct sys_event* e) {
    struct g_chan* ch = g_bedrock_record(e->endpoint, 1);
    if (ch && ch->aliased && !ch->recvq && ch->credits && !ch->polled) {
        for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
            struct g_chan* other = &g_chans[i];
            if (other->live && other->bedrock_r && other->receiver == ch->receiver && other->recvq
                && !other->credits && !other->settling && !g_recv_dead(other))
            {
                ch->credits--;
                return g_bedrock_deliver(other, e, NULL);
            }
        }
    }
    return g_bedrock_deliver(ch, e, NULL);
}

/* TAKEN and CLOSED (docs/mailbox.md 2, 3). With a seq: a pending send of
 * this cell completed, or its message was discarded with the last
 * receiver; the sender parked on the seq is woken to true or false, and
 * one that left meanwhile (canceled) is told nothing; the record whose
 * pull rode with the send counts the credit Bedrock made with the event
 * (g_bedrock_ride, then_seq). Without: the
 * direction the cell pulls from has no sender left and is drained, so
 * every receiver parked on the record finds None, and later ones too. */
static void g_bedrock_note(const struct sys_event* e) {
    uint64_t seq = 0;
    if (e->size >= sizeof seq) {
        memcpy(&seq, e->payload, sizeof seq);
    }
    if (seq != 0) {
        for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) { /* Bound: the records */
            if (g_chans[i].live && g_chans[i].then_seq == (int64_t)seq) {
                g_chans[i].then_seq = 0;
                g_chans[i].credits++;
                break;
            }
        }
        struct g_chan* ch = g_bedrock_record(e->endpoint, 0);
        if (!ch) {
            /* Moving a writer retires its handle. Bedrock still completes each send by seq. */
            for (uint32_t i = 1; i <= g_co_count; i++) {
                struct g_co* co = &g_cos[i];
                if (co->status == G_WAIT_CHAN && co->w[0].is_send && co->w[0].seq == (int64_t)seq) {
                    ch = g_chan_at(co->w[0].ch);
                    break;
                }
            }
            if (!ch)
                return;
        }
        if (e->kind == SYS_EVENT_CLOSED) {
            ch->closed_w = 1;
        }
        for (int32_t n = ch->sendq; n != 0; n = g_node(n)->next) { /* Bound: the senders */
            if (g_node(n)->seq == (int64_t)seq) {
                g_q_remove(&ch->sendq, &ch->sendq_tail, n);
                g_fire(n, e->kind == SYS_EVENT_TAKEN ? n % (int32_t)G_WAIT_MAX : -2);
                return;
            }
        }
        return;
    }
    if (e->kind != SYS_EVENT_CLOSED) {
        return;
    }
    struct g_chan* ch = g_bedrock_record(e->endpoint, 1);
    if (ch == (struct g_chan*)0) {
        return;
    }
    ch->closed_r = 1;
    ch->credits = 0;
    ch->then_seq = 0;
    g_settled(ch);
    for (int32_t n = g_q_pop(&ch->recvq, &ch->recvq_tail); n != 0;
         n = g_q_pop(&ch->recvq, &ch->recvq_tail)) { /* Bound: the parked receivers */
        g_fire(n, -2);
    }
}

/* READY and ENDED (docs/mailbox.md 6), on a Cell capability this cell
 * holds: to the coroutine parked in the spawn that made it (g_spawn), as
 * its outcome, then woken. An end in the start is a failed spawn, but for
 * a stop, which is somebody's act and no failed start (lang.md 4,
 * "Cells"). An event no spawn waits for is the start or the end of a
 * cell whose spawn returned, which nothing in the language reads yet:
 * released, the handle inert from the end on. */
static void g_bedrock_cell(const struct sys_event* e) {
    for (uint32_t i = 1; i <= g_co_count; i++) { /* Bound: the frames */
        struct g_co* co = &g_cos[i];
        if (co->status != G_WAIT_CELL || (uint64_t)co->task != e->endpoint) {
            continue;
        }
        co->fired = 0;
        g_spawns--;
        if (e->kind == SYS_EVENT_ENDED) {
            struct sys_ended end;
            if (e->size != sizeof end) {
                G_FAIL("spawn: an ENDED without its record\n");
            }
            memcpy(&end, e->payload, sizeof end);
            if ((end.flags & SYS_ENDED_READY) == 0 && end.code != SYS_EXIT_STOPPED) {
                co->fired = 1;
                co->task = end.code;
            }
        }
        g_wake((int32_t)i);
        return;
    }
}

/* A private publication response belongs to exactly one suspended spawn.
 * The reply endpoint stays live until its message or closure is consumed. */
static int g_bedrock_program_reply(const struct sys_event* e) {
    if (!g_spawns || (e->kind != SYS_EVENT_MESSAGE && e->kind != SYS_EVENT_CLOSED))
        return 0;
    for (uint32_t i = 1; i <= g_co_count; i++) {
        struct g_co* co = &g_cos[i];
        if (co->status != G_WAIT_PROGRAM || (uint64_t)co->task != e->endpoint)
            continue;
        int64_t status = SYS_E_INVALID;
        if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof status && !e->ncaps)
            memcpy(&status, e->payload, sizeof status);
        g_bedrock_drop(e->endpoint);
        co->task = status;
        g_spawns--;
        g_wake((int32_t)i);
        return 1;
    }
    return 0;
}

/* Hand out spawn and loan notices between runnable coroutines' turns
 * and behind a message the cell cannot take yet (g_bedrock_dispatch
 * returned 1). Either waiter may be the reader that can free room.
 * Remove each notice, leaving the events around it in order. What is
 * handed so takes no entry of the queue, which Bedrock needs for what it owes
 * this cell next. 1 when the queue has room after it, which Bedrock fills with
 * the cell's own events before any message (bedrock/mailbox.c deliver_one), at
 * the next doorbell, a WAIT that returns at once behind the message; 0
 * when it is full of others, messages that came unasked and have no
 * room, where no notice can come. Bound: the queue's entries, and four
 * queues' worth of what Bedrock appends meanwhile. */
G_COLD int g_bedrock_notices(void) {
    uint32_t k = 0;
    for (uint32_t turn = 0; turn < 4 * SYS_CQ_ENTRIES; turn++) {
        const struct sys_event* e = cell_event_peek(k);
        if (e == (const struct sys_event*)0) {
            return k < SYS_CQ_ENTRIES;
        }
#if G_LOANS
        if (e->kind == SYS_EVENT_RETURNED) {
            g_loan_end(e->endpoint);
            cell_event_remove(k);
            continue;
        }
#endif
        if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
            g_bedrock_cell(e);
            cell_event_remove(k);
        } else if (g_bedrock_program_reply(e)) {
            cell_event_remove(k);
        } else {
            k++;
        }
    }
    return 1;
}

/* The queue read out, each event to its record, in order. 0 the queue is
 * empty: every settling record has seen what came unasked and pulls for
 * its receivers from here; 1 a message waits at the head (g_bedrock_message);
 * 2 the turn's bound yields to a runnable receiver, so a peer feeding
 * the queue as fast as it is read cannot keep the coroutines it woke
 * from running. Bound: four queues of events a call. */
G_COLD int g_bedrock_dispatch(void) {
    for (uint32_t turn = 0; turn < 4 * SYS_CQ_ENTRIES; turn++) {
        const struct sys_event* e = cell_event_next();
        if (e == (const struct sys_event*)0) {
            for (uint32_t i = 1; g_settling != 0 && i <= G_CHANNELS_MAX; i++) {
                struct g_chan* ch = &g_chans[i]; /* Bound: the table */
                if (ch->live && ch->settling) {
                    g_settled(ch);
                    g_bedrock_pull(ch);
                }
            }
            if (g_deferred_pulls) {
                g_deferred_pulls = 0;
                for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
                    struct g_chan* ch = &g_chans[i];
                    if (ch->live && ch->aliased && ch->recvq && !ch->credits)
                        g_bedrock_pull(ch);
                }
            }
            return 0;
        }
        if (g_bedrock_program_reply(e)) {
            cell_event_done();
            continue;
        }
#if G_LOANS
        if (e->kind == SYS_EVENT_RETURNED) {
            g_loan_end(e->endpoint);
            cell_event_done();
            continue;
        }
#endif
        if (e->kind == SYS_EVENT_ROOM) {
            /* Released first: the sends below ring, and Bedrock has the entry
             * for what they bring. */
            uint64_t       endpoint = e->endpoint;
            struct g_chan* ch = g_bedrock_record(endpoint, 0);
            cell_event_done();
            /* A receive probe may dispatch ROOM for an earlier send in the
             * same choice, registered but not on the queue yet. Make park
             * retry it just as for a channel promoted during selection. */
            struct g_co* me = &g_cos[g_current];
            for (uint32_t k = 0; k < me->nwait; k++) {
                struct g_wait* w = &me->w[k];
                if (w->seq == G_SEQ_ROOM && (!endpoint || ch == &g_chans[w->ch]))
                    w->seq = G_SEQ_LOCAL;
            }
            if (ch != (struct g_chan*)0) {
                g_bedrock_resend(ch);
            } else if (endpoint == 0) {
                /* One pending slot became available to the whole cell.
                 * A retired handle's late ROOM can also name zero.
                 * Either way only wake selects, never commit a send. */
                for (uint32_t i = 1; i <= g_co_count; i++) {
                    struct g_co* co = &g_cos[i];
                    if (co->status != G_WAIT_SELECT)
                        continue;
                    for (uint32_t k = 0; k < co->nwait; k++) {
                        if (co->w[k].seq == G_SEQ_ROOM) {
                            g_fire((int32_t)(i * G_WAIT_MAX + k), -2);
                            break;
                        }
                    }
                }
            }
            continue;
        }
        if (e->kind == SYS_EVENT_MESSAGE) {
            if (!g_bedrock_message(e)) {
                return 1;
            }
        } else if (e->kind == SYS_EVENT_TAKEN || e->kind == SYS_EVENT_CLOSED) {
            g_bedrock_note(e);
        } else if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
            g_bedrock_cell(e);
#if G_REVISIONS
        } else if (e->kind == SYS_EVENT_REVISION) {
            /* A watch is level triggered. Keep at most one mask while the
             * reader is busy, even for a burst of commits to many stores. */
            int64_t handle, size;
            memcpy(&handle, e->payload, sizeof handle);
            uint64_t       mask = cell_replica_revision(handle);
            struct g_chan* ch = &g_chans[g_revisions_chan];
            if (mask && ch->recvq) {
                int32_t node = g_q_pop(&ch->recvq, &ch->recvq_tail);
                memcpy(g_node(node)->data, &mask, sizeof mask);
                g_fire(node, node % (int32_t)G_WAIT_MAX);
            } else if (mask) {
                uint8_t* dst = g_buf_first(ch, &size);
                if (dst) {
                    uint64_t pending;
                    memcpy(&pending, dst, sizeof pending);
                    mask |= pending;
                } else {
                    dst = g_stash_alloc(ch, sizeof mask);
                    if (!dst)
                        G_FAIL("revision: no room for the pending mask\n");
                }
                memcpy(dst, &mask, sizeof mask);
            }
#endif
        } else if (e->kind == SYS_EVENT_FRAME && g_frames_chan != 0) {
            if (!g_bedrock_deliver(&g_chans[g_frames_chan], e, NULL)) {
                return 1;
            }
        } else if (e->kind == SYS_EVENT_INPUT && g_inputs_chan != 0) {
            if (!g_bedrock_deliver(&g_chans[g_inputs_chan], e, NULL)) {
                return 1;
            }
        } else {
            g_events_dropped++;
        }
        cell_event_done();
    }
    return 2;
}

/* Check before a competing case can win. Read queued events and ring any
 * pending pull for this record. With no pull of its own, poll once:
 * earlier credits, including those on another handle for this endpoint,
 * receive first. Only a MESSAGE actually posted counts toward the stash. */
G_COLD int g_bedrock_poll(struct g_chan* ch, void* dst, int poll) {
    if (g_bedrock_stashed(ch, dst)) {
        return 1;
    }
    if (!poll || g_recv_dead(ch)) {
        return 0;
    }
    (void)g_bedrock_dispatch();
    if (g_bedrock_stashed(ch, dst)) {
        return 1;
    }
    if (ch->bedrock_r == 0 || g_recv_dead(ch) || ch->settling) {
        return 0;
    }
    int64_t result = 0;
    if (ch->credits == 0) {
        result = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, ch->bedrock_r, 1, 0, 0, 0, 0);
        if (result == 1) {
            ch->polled = 1;
            ch->credits = 1;
        } else if (result != 0 && result != SYS_E_BUSY && result != SYS_E_CLOSED) {
            G_FAIL("select: Bedrock refused a receive poll\n");
        }
    } else if (ch->asked == g_rings) {
        hcall_flush();
    } else {
        return 0;
    }
    g_pulls = 0;
    g_rings++;
    if (g_bedrock_dispatch() == 0 && result == SYS_E_CLOSED) {
        /* A completion or message owed by an earlier pull is read first. */
        ch->closed_r = 1;
        ch->then_seq = 0;
    }
    return g_bedrock_stashed(ch, dst);
}

/* Whether a coroutine waits on something only Bedrock can bring: a receive on
 * a record that crosses and is not closed, a send Bedrock holds pending or one
 * that waits for room (G_SEQ_ROOM), a Memory return, or a cell's start, which comes
 * whatever this cell does. */
G_COLD int g_bedrock_waiting(void) {
    if (g_spawns || g_loan_waiters) {
        return 1;
    }
    for (uint32_t i = 1; i <= g_co_count; i++) { /* Bound: the frames */
        const struct g_co* co = &g_cos[i];
        if (co->status != G_WAIT_CHAN && co->status != G_WAIT_SELECT) {
            continue;
        }
        for (uint32_t k = 0; k < co->nwait; k++) { /* Bound: G_WAIT_MAX */
            const struct g_chan* ch = &g_chans[co->w[k].ch];
            if (ch->live && ch->bedrock
                && (co->w[k].is_send ? co->w[k].seq != 0 && co->w[k].seq != G_SEQ_DRAIN
                                     : !g_recv_dead(ch)))
            {
                return 1;
            }
        }
    }
    return 0;
}
