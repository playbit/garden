/* lang/crtbedrock/handles.c: the handles of a value on their way out and in, by
 * the message type's descriptor. Part of the generated runtime's side
 * toward Bedrock (lang/crtbedrock.c): written into each program's C behind
 * lang/crtbedrock/xfer.c and before lang/crtbedrock/send.c. */

#if G_LOANS
/* Keep the original handle in its binding. Only the send's private copy
 * is negative, so a refused send drops moves but skips offers. A valid
 * handle is positive with a nonzero generation. Small negative errors
 * (a refused capability in a message) must never become handles. */
G_RT int64_t g_offer(int64_t h) {
    return h > 0 ? -h : h;
}

/* Bedrock counts a loan until posting RETURNED. The cell can also have
 * one posted return per unread CQ entry. Track only accepted attachments,
 * including a send still pending TAKEN, until dispatch or abandonment. */
static struct {
    uint64_t handle;
    int32_t  waiter;
} g_loans[SYS_LOANS_MAX + SYS_CQ_ENTRIES];
static uint32_t g_loan_count, g_loan_waiters;

static void g_loan_end(uint64_t h) {
    for (uint32_t i = 0; i < g_loan_count; i++) {
        if (g_loans[i].handle != h)
            continue;
        if (g_loans[i].waiter) {
            g_loan_waiters--;
            g_wake(g_loans[i].waiter);
        }
        g_loans[i] = g_loans[--g_loan_count];
        return;
    }
    /* A drop may race a notice already in the CQ. */
}

G_RT void g_loan_drop(int64_t h) {
    if (h > 0) {
        g_loan_end((uint64_t)h);
        g_bedrock_drop((uint64_t)h);
    }
}

G_RT int g_loan_wait(int64_t h) {
    for (uint32_t i = 0; i < g_loan_count; i++) {
        if (g_loans[i].handle == (uint64_t)h) {
            g_loans[i].waiter = g_current;
            g_loan_waiters++;
            g_cos[g_current].status = G_WAIT_RETURN;
            return 1;
        }
    }
    return 0; /* refused, skipped, or RETURNED before await */
}
#else
    #define g_loan_waiters 0
#endif

/* One handle of a message prepared: the capability that goes, which is
 * the side's own when this is its last handle in the cell, else a clone
 * of it; other capabilities go as they are. Nothing changes in
 * the record until Bedrock has the message. 1, or 0 when the handle cannot go:
 * its record holds no capability any more. Decision: a capability that
 * arrived and that Bedrock will not clone with the right its field's type
 * says is not what the sender called it; it goes whole, as it came, and
 * the record it leaves reads as closed, so that passing a peer's word on
 * never ends the cell. */
static int g_out_one(struct g_xfer* x, int64_t* field, uint8_t kind) {
    uint64_t cap = (uint64_t)*field;
    uint8_t  made = 0;
    if (x->n == SYS_MSG_CAPS) {
        g_refused = G_NO_ROOM;
        return 0;
    }
    if (kind == G_K_W || kind == G_K_R) {
        struct g_chan* ch = g_chan_at(*field);
        if (!ch->bedrock || (ch->duplex && kind == G_K_R)) {
            g_refused = G_NO_WAY;
            return 0;
        }
        int64_t own = kind == G_K_W ? ch->bedrock_w : ch->bedrock_r;
        if (own == 0) {
            g_refused = G_NO_WAY;
            return 0;
        }
        cap = (uint64_t)own;
        /* A duplex boot capability covers both directions, even after
         * one side drops. Clone just the direction being sent. */
        if ((kind == G_K_W ? ch->writers : ch->readers) != 1 || ch->duplex
            || (cap == g_boot->boot_cap
                && g_boot->boot_rights == (SYS_RIGHT_SEND | SYS_RIGHT_RECV)))
        {
            int64_t c = hcall(
                SYS_OP_CAP_CLONE,
                (uint64_t)own,
                (kind == G_K_W ? SYS_RIGHT_SEND : SYS_RIGHT_RECV) | SYS_RIGHT_DELEGATE,
                0,
                0,
                0,
                0);
            if (c > 0) {
                cap = (uint64_t)c;
                made = 1;
            } else if (c == SYS_E_FULL) {
                g_refused = G_NO_ROOM;
                return 0;
            } else if (ch->duplex) {
                g_refused = G_NO_WAY;
                return 0;
            } else if (!ch->foreign || (c != SYS_E_RIGHTS && c != SYS_E_INVALID)) {
                G_FAIL("send: Bedrock refused the clone of a channel's capability\n");
            }
        }
    } else if (cap == 0) {
        G_FAIL("send: a field holds no capability\n");
    }
    uint32_t disposition = SYS_CAP_MOVE;
#if G_LOANS
    if (kind == G_K_CAP && *field <= -(int64_t)SYS_HANDLE(1, 1)) {
        cap = (uint64_t)-*field;
        disposition = SYS_CAP_LEND;
    }
#endif
    x->caps[x->n] = (struct sys_attachment){ cap, SYS_RIGHT_SAME, disposition };
    x->field[x->n] = field;
    x->kind[x->n] = kind;
    x->made[x->n] = made;
    x->n++;
    return 1;
}

/* Every handle of the value at p, a message of type tag, prepared into x
 * in the descriptor's order; a None holds none. 1, or 0 when one of them
 * cannot go (g_out_one): the caller gives up what was prepared. */
G_RT int g_msg_out(uint32_t tag, void* p, struct g_xfer* x) {
    const struct g_msgt* m = &g_msgs[tag];
    for (uint32_t k = 0; k < m->ncaps; k++) { /* Bound: the descriptor */
        const struct g_capd* d = &g_caps[m->caps + k];
        if (d->opt != 0 && ((const uint8_t*)p)[d->opt - 1] == 0) {
            continue;
        }
        if (!g_out_one(x, (int64_t*)(void*)((uint8_t*)p + d->off), d->kind)) {
            return 0;
        }
    }
    return 1;
}

/* The record's capability with SEND has left the cell: Bedrock tells of no
 * room for it now (cell/sys.h, SYS_MSG_ROOM), so the senders parked for
 * room are told false, as a close tells them. Bound: the parked senders. */
static void g_bedrock_room_gone(struct g_chan* ch) {
    int32_t next = 0;
    for (int32_t n = ch->sendq; n != 0; n = next) {
        next = g_node(n)->next; /* a fire takes the node off the queue */
        if (g_node(n)->seq == G_SEQ_ROOM) {
            g_fire(n, -2);
        }
    }
}

static void g_cell_wake(uint64_t handle, int ended);

/* Bedrock has the message: each handle left its holder. The record lets go of
 * the capability it gave away whole, and its count falls as a drop's
 * does; the sender's field is no handle from here. */
static void g_out_sent(struct g_xfer* x) {
    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */
        int64_t* field = x->field[i];
#if G_LOANS
        if (x->caps[i].disposition == SYS_CAP_LEND) {
            if (g_loan_count == SYS_LOANS_MAX + SYS_CQ_ENTRIES)
                G_FAIL("send: too many accepted loans\n");
            g_loans[g_loan_count].handle = x->caps[i].handle;
            g_loans[g_loan_count++].waiter = 0;
        }
#endif
        if (x->kind[i] == G_K_W || x->kind[i] == G_K_R) {
            struct g_chan* ch = g_chan_at(*field);
            ch->unshared = 0;
            if (!x->made[i]) {
                int64_t moved = (int64_t)x->caps[i].handle;
                /* Both directions of a duplex boot endpoint can share this handle. */
                if (ch->bedrock_w == moved) {
                    ch->bedrock_w = 0;
                    ch->closed_w = 1;
                    g_bedrock_room_gone(ch);
                }
                if (ch->bedrock_r == moved) {
                    g_mail_forget(moved);
                    g_reader_left(ch, x);
                    g_settled(ch);
                    ch->bedrock_r = 0;
                    ch->closed_r = 1;
                    ch->credits = 0;
                    g_chan_closed(ch, &ch->recvq, &ch->recvq_tail);
                }
            }
            if (x->kind[i] == G_K_W)
                g_wchan_drop(*field);
            else
                g_rchan_drop(*field);
        } else if (x->kind[i] == G_K_MAILBOX) {
            g_mail_forget(*field);
        } else if (x->kind[i] == G_K_CELL) {
            /* A later select arm can move a Cell before the earlier
             * await has parked and entered g_cell_waiters. */
            g_cell_wake((uint64_t)*field, 0);
        }
        *field = 0;
    }
}

/* Bedrock refused the message: nothing moved, and the clones made for it go. */
static void g_out_refused(struct g_xfer* x) {
    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */
        if (x->made[i]) {
            g_bedrock_drop(x->caps[i].handle);
        }
    }
}

/* The capabilities of an event into x. */
static void g_xfer_event(struct g_xfer* x, const struct sys_event* e) {
    x->n = e->ncaps <= SYS_MSG_CAPS ? e->ncaps : SYS_MSG_CAPS;
    x->i = 0;
    x->recs = 0;
    x->entry_kinds = e->entry_kinds;
    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */
        x->caps[i].handle = e->caps[i];
    }
}

/* The handle fields of the value at p, of type tag, against the
 * capabilities in x, in order: counted when take is 0 (x->i says how many
 * the value needs, x->recs how many of them are channels, which take a
 * record each), each made the field's handle when it is 1. */
G_RT void g_msg_in(uint32_t tag, void* p, struct g_xfer* x, int take, const struct g_chan* from) {
    (void)from;
    const struct g_msgt* m = &g_msgs[tag];
    for (uint32_t k = 0; k < m->ncaps; k++) { /* Bound: the descriptor */
        const struct g_capd* d = &g_caps[m->caps + k];
        if (d->opt != 0 && ((const uint8_t*)p)[d->opt - 1] == 0) {
            continue;
        }
        if (!take) {
            if (x->entry_kinds) {
                uint32_t kind = x->i < x->n ? (x->entry_kinds >> (4 * x->i)) & 15 : 0;
#if G_MAILBOX_GRANTS
                if (d->kind == G_K_MAILBOX
                    && (kind == SYS_ENTRY_READER || kind == SYS_ENTRY_WRITER
                        || kind == SYS_ENTRY_DUPLEX))
                    kind = SYS_OBJ_CHANNEL;
#endif
                if (kind != d->object)
                    G_FAIL("entry: attachment kind or direction mismatch\n");
            }
            x->i++;
            x->recs += d->kind == G_K_W || d->kind == G_K_R;
            continue;
        }
        int64_t* field = (int64_t*)(void*)((uint8_t*)p + d->off);
        uint64_t cap = x->caps[x->i++].handle;
        /* A native peer can give a duplex handle for a writer field.
         * Only a reader or Mailbox can take its saved reverse traffic. */
        if (d->kind != G_K_R && d->kind != G_K_MAILBOX)
            g_mail_forget((int64_t)cap);
        if (d->kind == G_K_MAILBOX) {
            g_mail_grant((int64_t)cap);
            *field = (int64_t)cap;
        } else if (d->kind == G_K_CAP || d->kind == G_K_CELL) {
            *field = (int64_t)cap;
        } else {
            *field = g_chan_import(cap, d->kind == G_K_R, d->tag);
#if G_CONTROL_TAG
            /* Only readers from the adapted native handoff use KVR framing.
             * An ordinary Channel of the same type carries ordinary G values. */
            if (from && from->replica && d->tag == G_CONTROL_TAG)
                g_chan_at(*field)->replica = 1;
#endif
        }
    }
}

/* The capabilities of a message nobody here takes, retired. */
static void g_xfer_retire(const struct g_xfer* x) {
    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */
        g_mail_forget((int64_t)x->caps[i].handle);
        g_bedrock_drop(x->caps[i].handle);
    }
}

/* Every handle of the value at p dropped: a stashed value nobody will
 * receive. Bound: a record's drop may drop another record's stash, each
 * record once. */
static void g_msg_drop(uint32_t tag, void* p) {
    const struct g_msgt* m = &g_msgs[tag];
    for (uint32_t k = 0; k < m->ncaps; k++) { /* Bound: the descriptor */
        const struct g_capd* d = &g_caps[m->caps + k];
        if (d->opt != 0 && ((const uint8_t*)p)[d->opt - 1] == 0) {
            continue;
        }
        int64_t* field = (int64_t*)(void*)((uint8_t*)p + d->off);
        if (d->kind == G_K_W) {
            g_wchan_drop(*field);
        } else if (d->kind == G_K_R) {
            g_rchan_drop(*field);
        } else if (d->kind == G_K_MAILBOX) {
            g_mailbox_drop(*field);
        } else if (*field != 0) {
            g_bedrock_drop((uint64_t)*field);
        }
        *field = 0;
    }
}

/* What the cell took and no coroutine received (Decision, see the head). */
static void g_stash_drop(struct g_chan* ch) {
    int64_t size = 0;
    for (uint8_t* p = g_buf_first(ch, &size); p != (uint8_t*)0; p = g_buf_first(ch, &size)) {
        if (G_CHANNEL_CAPS)
            g_msg_drop(ch->tag, p); /* Bound: the stash's values */
        g_buf_pop(ch);
        g_untaken++;
    }
}

/* The last handle of a side dropped: the cell's capability goes, and Bedrock
 * tells whoever waits on the other side. The record is free when both
 * sides are gone. */
G_COLD void g_bedrock_last_w(struct g_chan* ch) {
    if (ch->bedrock_w != 0) {
        if (ch->bedrock_w != ch->bedrock_r)
            g_bedrock_drop((uint64_t)ch->bedrock_w);
        ch->bedrock_w = 0;
        g_bedrock_room_gone(ch);
    }
    if (ch->readers == 0) {
        ch->live = 0;
    }
}

G_COLD void g_bedrock_last_r(struct g_chan* ch) {
    g_mail_forget(ch->bedrock_r);
    /* With the writer alive the slot stays in Bedrock, so dropping it cannot
     * retire a pull. Only a reader that asked may cancel the shared credit. */
    if (ch->bedrock_r && ch->bedrock_r == ch->bedrock_w && ch->credits
        && (ch->sole_port || ch->credits > ch->polled)
        && hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, ch->bedrock_r, 0, 0, 0, 0, 0) != 0)
        G_FAIL("channel: Bedrock refused to retire a reader's credit\n");
    g_stash_drop(ch);
    ch->room = 0; /* only readers use the stash; a surviving writer needs no extent */
    ch->cap = 0;
    g_settled(ch);
    if (ch->bedrock_r != 0) {
        if (ch->bedrock_r != ch->bedrock_w)
            g_bedrock_drop((uint64_t)ch->bedrock_r);
        g_reader_left(ch, NULL);
        ch->bedrock_r = 0;
    }
    ch->credits = 0;
    if (ch->writers == 0) {
        ch->live = 0;
    }
}
