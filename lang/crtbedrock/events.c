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

/* Verify a message against its descriptor before importing any handles.
 * Return 2 for delivery into direct and 1 for a parked receiver, stash
 * or discard. Return 0 to leave an unsolicited message at the head if
 * the stash or handle table has no room. Standing mail and messages on
 * a settling record consume no credit.
 *
 * Frame and input events arrive unasked while the cell holds the device.
 * To keep later messages and TAKEN moving, discard the oldest stashed
 * event if necessary, or the new event if even that leaves no room. */
static int g_bedrock_deliver(
    struct g_chan* ch, const struct sys_event* e, void* direct, int standing) {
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
    if (e->endpoint == g_boot->boot_cap && !n && x.n == 2) {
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
    if (!standing && !ch->settling && ch->credits != 0) {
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
        return 2; /* read directly into the current receiver */
    if (node != 0) {
        (void)g_q_pop(&ch->recvq, &ch->recvq_tail);
        g_fire(node, node % (int32_t)G_WAIT_MAX);
        g_bedrock_pull(ch);
    }
    return 1;
}

/* A message to the record of its endpoint. */
static int g_bedrock_message(
    const struct sys_event* e, struct g_chan* target, void* dst, int waiting_only) {
    struct g_chan* ch = g_bedrock_record(e->endpoint, 1);
    if (ch && ch->aliased && !ch->recvq && ch->credits && !ch->polled) {
        for (uint32_t i = 1; i <= G_CHANNELS_MAX; i++) {
            struct g_chan* other = &g_chans[i];
            if (other->live && other->bedrock_r && other->receiver == ch->receiver && other->recvq
                && !other->credits && !other->settling && !g_recv_dead(other))
            {
                ch->credits--;
                return g_bedrock_deliver(other, e, NULL, 0);
            }
        }
    }
    if (waiting_only && (!ch || (!ch->recvq && ch != target)))
        return 0;
    /* Older waiters take precedence. A probing receiver already has
     * storage, even when the arena cannot accommodate a stash. */
    return g_bedrock_deliver(ch, e, ch && ch == target && !ch->recvq ? dst : NULL, 0);
}

/* A pending sender is identified by sequence alone. Its writer may
 * have moved and its old handle may already name another Channel.
 * An asynchronous post has no matching waiter. */
static void g_bedrock_completion(uint64_t seq, uint32_t kind) {
    for (uint32_t i = 1; i <= g_co_count; i++) {
        struct g_co*   co = &g_cos[i];
        struct g_wait* w = &co->w[0];
        if (co->status != G_WAIT_CHAN || !w->is_send || w->seq != (int64_t)seq)
            continue;
        if (kind == SYS_EVENT_CLOSED)
            g_chan_at(w->ch)->closed_w = 1;
        g_fire((int32_t)(i * G_WAIT_MAX), kind == SYS_EVENT_TAKEN ? 0 : -2);
        return;
    }
}

/* Receive closure stays behind all messages on this handle. */
static void g_bedrock_closed(const struct sys_event* e) {
    struct g_chan* ch = g_bedrock_record(e->endpoint, 1);
    if (ch == (struct g_chan*)0) {
        return;
    }
    ch->closed_r = 1;
    ch->credits = 0;
    g_settled(ch);
    for (int32_t n = g_q_pop(&ch->recvq, &ch->recvq_tail); n != 0;
         n = g_q_pop(&ch->recvq, &ch->recvq_tail)) { /* Bound: the parked receivers */
        g_fire(n, -2);
    }
}

/* One take at the choice, then sleep on ENDED if still live. The receipt
 * may have been dispatched before observation or posted in another cell.
 * As with a foreign Channel, a wrong grant acts closed. */
static int g_cell_take(int64_t h, int64_t* dst) {
    int64_t result = hcall(SYS_OP_CELL_TAKE, (uint64_t)h, 0, 0, 0, 0, 0);
    if (result == SYS_E_AGAIN)
        return 2;
    if (result == SYS_E_CLOSED || result == SYS_E_INVALID || result == SYS_E_RIGHTS)
        return 0;
    if (result < 0)
        G_FAIL("await: Bedrock refused Cell completion\n");
    *dst = result + SYS_EXIT_FAULTED;
    return 1;
}

G_RT int g_await_cell(int64_t h, int64_t* dst) {
    int result = g_cell_take(h, dst);
    if (result != 2)
        return result;
    if (g_cos[g_current].canceled)
        return 0;
    g_cos[g_current].nwait = 0;
    g_register(0, dst, h, 0);
    g_park(G_WAIT_CHAN, 1);
    return 2;
}

G_RT int g_sel_cell(int64_t h, int64_t* dst, uint8_t* tag) {
    int result = g_cell_take(h, dst);
    *tag = result != 0;
    if (result != 2)
        return 1;
    g_register(0, dst, h, 0);
    return 0;
}

/* Several coroutines may borrow one global Cell. Only one can take its
 * result. A drop or transfer closes the old handle for every borrower. */
static void g_cell_wake(uint64_t handle, int ended) {
    for (uint32_t i = 1; i <= g_co_count; i++) {
        struct g_co* co = &g_cos[i];
        if (co->status != G_WAIT_CHAN && !g_select_pending(co) && co->status != G_RUNNING)
            continue;
        for (uint32_t k = 0; k < co->nwait; k++) {
            struct g_wait* w = &co->w[k];
            if (w->ch || (uint64_t)w->cell != handle)
                continue;
            if (co->status == G_RUNNING) {
                /* A later receive dispatched ENDED during the choice. */
                w->seq = G_CELL_RETRY;
            } else {
                /* As on Channel close, a select retries to bind None. */
                int result = ended ? g_cell_take(w->cell, w->data) : 0;
                if (result == 2)
                    G_FAIL("await: live Cell after ENDED\n");
                ended = 0;
                g_fire((int32_t)(i * G_WAIT_MAX + k), result ? (int32_t)k : -2);
            }
            break;
        }
    }
}

G_RT void g_cell_drop(int64_t h) {
    if (h > 0) {
        g_bedrock_drop((uint64_t)h);
        g_cell_wake((uint64_t)h, 0);
    }
}

/* Spawn consumes the startup decision alone, including a folded READY.
 * A later ENDED can pass a blocked message just like the start. */
static void g_bedrock_cell(const struct sys_event* e) {
    if (e->kind == SYS_EVENT_ENDED)
        g_cell_wake(e->endpoint, 1);
    for (uint32_t i = 1; g_spawns && i <= g_co_count; i++) {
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

/* These completions can pass an unread message. They name a
 * particular waiter and never take a value from a Channel. */
static int g_bedrock_notice(const struct sys_event* e) {
#if G_LOANS
    if (e->kind == SYS_EVENT_RETURNED) {
        g_loan_end(e->endpoint);
        return 1;
    }
#endif
    if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        g_bedrock_cell(e);
        return 1;
    }
    /* Send completions can pass a blocked message. Receive-side CLOSED
     * has no sequence and stays behind the messages it closes. */
    if (e->kind == SYS_EVENT_TAKEN || e->kind == SYS_EVENT_CLOSED) {
        uint64_t seq = 0;
        if (e->size >= sizeof seq)
            memcpy(&seq, e->payload, sizeof seq);
        if (seq) {
            g_bedrock_completion(seq, e->kind);
            return 1;
        }
    }
    return g_bedrock_program_reply(e);
}

enum g_dispatch { G_DRAINED, G_BLOCKED, G_MORE, G_RECEIVED };

static const struct sys_event* g_bedrock_next(void) {
    return g_saved_message && g_saved_message->kind ? g_saved_message : cell_event_next();
}

static void g_bedrock_make_room(void) {
    const struct sys_event* e = cell_event_peek(0);
    if (!e || e->kind != SYS_EVENT_MESSAGE || (g_saved_message && g_saved_message->kind))
        G_FAIL("events: completion queue full with no room for a wakeup\n");
    if (!g_saved_message && !(g_saved_message = cell_pool_run(1)))
        G_FAIL("events: no RAM to hold the first message of a full queue\n");
    *g_saved_message = *e;
    cell_event_done();
}

/* Dispatch in order until a message cannot fit. A receiver waiting on
 * another handle has its own storage and can still take its next message.
 * Between runnable turns take only notices. Removal preserves the skipped
 * prefix and leaves the next event at the same offset. The budget includes both
 * skipped and consumed events. G_MORE always gets another turn before WAIT. */
G_COLD enum g_dispatch g_bedrock_dispatch(int notices_only, struct g_chan* target, void* dst) {
    uint32_t k = 0;
    int      blocked = 0;
    for (uint32_t turn = 0; turn < 4 * SYS_CQ_ENTRIES; turn++) {
        const struct sys_event* e = notices_only || blocked ? cell_event_peek(k) : g_bedrock_next();
        if (!e) {
            if (notices_only)
                return G_BLOCKED;
            for (uint32_t i = 1; g_settling != 0 && i <= G_CHANNELS_MAX; i++) {
                struct g_chan* ch = &g_chans[i]; /* Bound: the table */
                /* A blocked scan also drained every standing delivery for
                 * a reader that still has storage. Other imports must wait. */
                if (ch->live && ch->settling && (!blocked || ch->recvq || ch == target)) {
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
            return blocked ? G_BLOCKED : G_DRAINED;
        }
        if (g_bedrock_notice(e)) {
            cell_event_remove(k);
            continue;
        }
        if (notices_only) {
            k++;
            continue;
        }
        if (blocked) {
            /* Nobody joins a receive queue during dispatch. For a reader
             * with storage, every earlier delivery on its handle has gone
             * first, including before CLOSED. Leave other handles in place. */
            int taken = 0;
            if (e->kind == SYS_EVENT_MESSAGE) {
                taken = g_bedrock_message(e, target, dst, 1);
            } else if (e->kind == SYS_EVENT_CLOSED) {
                struct g_chan* ch = g_bedrock_record(e->endpoint, 1);
                if (ch && (ch->recvq || ch == target)) {
                    g_bedrock_closed(e);
                    taken = 1;
                }
            }
            if (!taken) {
                k++;
                continue;
            }
            cell_event_remove(k);
            if (taken == 2)
                return G_RECEIVED;
            continue;
        }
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
        int taken = 1;
        if (e->kind == SYS_EVENT_MESSAGE) {
            taken = g_bedrock_message(e, target, dst, 0);
        } else if (e->kind == SYS_EVENT_CLOSED) {
            g_bedrock_closed(e);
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
            taken = g_bedrock_deliver(&g_chans[g_frames_chan], e, NULL, 0);
        } else if (e->kind == SYS_EVENT_INPUT && g_inputs_chan != 0) {
            taken = g_bedrock_deliver(&g_chans[g_inputs_chan], e, NULL, 0);
        } else {
            g_events_dropped++;
        }
        if (!taken) {
            blocked = 1;
            k = e == g_saved_message ? 0 : 1;
        } else if (e == g_saved_message) {
            g_saved_message->kind = 0;
        } else {
            cell_event_done();
        }
        if (taken == 2)
            return G_RECEIVED;
    }
    return G_MORE;
}

/* An immediate send can have delivered to a parked select in this cell.
 * Finish that choice and retire its other pulls before the caller can
 * send again. Only the outer send calls this, never a retry from dispatch. */
static void g_bedrock_choices(void) {
    if ((!g_saved_message || !g_saved_message->kind) && !cell_event_peek(0))
        return;
    for (uint32_t i = 1; i <= g_co_count; i++) {
        if (g_select_pending(&g_cos[i])) {
            (void)g_bedrock_dispatch(0, NULL, NULL);
            return;
        }
    }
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
    if (g_bedrock_dispatch(0, ch, dst) == G_RECEIVED || g_bedrock_stashed(ch, dst)) {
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
    enum g_dispatch state = g_bedrock_dispatch(0, ch, dst);
    if (state == G_RECEIVED)
        return 1;
    if (state != G_MORE && result == SYS_E_CLOSED) {
        /* A complete scan drained this handle, even when another
         * handle still has a message waiting for stash space. */
        ch->closed_r = 1;
    }
    return g_bedrock_stashed(ch, dst);
}

/* Whether a coroutine waits on something only Bedrock can bring: a receive on
 * a record that crosses and is not closed, a send Bedrock holds pending or one
 * that waits for room (G_SEQ_ROOM), a Memory return, or a cell's start or end. */
G_COLD int g_bedrock_waiting(int blocked) {
    if (g_spawns || g_cell_waiters || g_loan_waiters) {
        return 1;
    }
    for (uint32_t i = 1; i <= g_co_count; i++) { /* Bound: the frames */
        const struct g_co* co = &g_cos[i];
        if (co->status != G_WAIT_CHAN && co->status != G_WAIT_SELECT) {
            continue;
        }
        for (uint32_t k = 0; k < co->nwait; k++) { /* Bound: G_WAIT_MAX */
            const struct g_chan* ch = &g_chans[co->w[k].ch];
            /* Only direct deliveries and pending send completions can
             * pass a blocked head. Device events and ROOM wait behind it. */
            if (blocked && (co->w[k].is_send ? co->w[k].seq <= 0 : !ch->bedrock_r))
                continue;
            if (ch->live && ch->bedrock
                && (co->w[k].is_send ? co->w[k].seq != 0 : !g_recv_dead(ch)))
            {
                return 1;
            }
        }
    }
    return 0;
}
