/* Channels, capability transfers and completion queues (docs/mailbox.md). */
#include "bedrock/mailbox.h"
#include "bedrock/clipboard.h"
#include "bedrock/display.h"
#include "bedrock/input.h"
#include "bedrock/mem.h"
#include "bedrock/port.h"
#include "bedrock/udp.h"

static void revision_forget(struct cell* c, struct cap* k);
static void waiter_forget(struct cell* c, struct cap* k);

/* The Display's frame buffers leave c's window region, when their grants end: when the cell ends,
 * and when its last capability to the Display with WRITE leaves its table, as a Memory object's
 * mapping goes with its capability (cell/sys.h, CAP_DROP). A later DISPLAY_MAP maps them anew. */
static void display_unmap(struct cell* c) {
    for (uint32_t i = 0; i < 2; i++) {
        if (c->display_ipa[i] != 0) {
            /* Task exit also releases both frame buffers (cell_finish). */
            if (c->vm_made && task_unmap(c->vm.pidfd, c->display_ipa[i], display_buffer_size()) < 0)
            {
                cell_dead(c, "could not revoke a frame buffer");
            }
            c->memory_maps--;
            c->display_ipa[i] = 0;
        }
    }
}

/* c became the Display's holder or stopped being it: its thread's policy
 * follows, and the thread of a lend c is part of comes out of the task and
 * looks (lend_turn), unless it is this thread, which looks at its next
 * turn. */
static void holder_changed(struct cell* c) {
    bedrock_thread_policy(c);
    struct cell* lender = c->lent != NULL ? c : c->borrower;
    if (lender != NULL && bedrock_thread() != 1 + lender->index) {
        cell_kick(lender->lent);
    }
}

/* At c's end, after its every slot left: its table's steps off the share
 * that paid for them, and the table back to its first step. */
static void cap_table_release(struct cell* c) {
    struct share* share = cell_share(c);
    uint64_t      bytes = cap_table_bytes(&c->caps);
    if (share->cap_bytes < bytes) {
        bedrock_die("bug: a table's steps given back to a share that does not hold them");
    }
    share_sub(share, SHARE_CAP_BYTES, bytes);
    cap_table_end(&c->caps);
}

/* ---- Capabilities and their holders (docs/mailbox.md 2, 5, 6) ---------- */

/* The holders follow the capabilities (docs/source.md 8): a cell whose
 * table gets the Display with WRITE holds it, its thread on SCHED_FIFO,
 * and one whose table gets the Input with READ gets the records. One
 * capability to the Display has WRITE (CAP_CLONE never gives it); READ
 * to the Input may be cloned, and then the last cell to get one hears.
 * Init is never the Input's holder: it holds the Input only to pass it on
 * and reads no records, so until it has, a record has no holder and is
 * said on the console rather than lost in init's queue. A cell's slots
 * with each of those rights, and with WRITE on the Instance, are counted
 * as they enter and leave (struct cell, display_writes), so that whether
 * it holds one more, or which other cell holds one, asks no walk of a
 * table, which may be of 65,535 slots. */
static void holder_enter(struct cell* c, uint32_t object, uint32_t rights) {
    uint32_t kind = object_at(object)->kind;
    if (kind == SYS_OBJ_INSTANCE && (rights & SYS_RIGHT_WRITE) != 0) {
        c->instance_writes++;
    } else if (kind == SYS_OBJ_DISPLAY && (rights & SYS_RIGHT_WRITE) != 0) {
        c->display_writes++;
        bedrock_display_holder = c;
        holder_changed(c);
    } else if (kind == SYS_OBJ_INPUT && (rights & SYS_RIGHT_READ) != 0) {
        c->input_reads++;
        if (bedrock_input_holder != c && c != bedrock_init_cell) {
            if (bedrock_input_holder != NULL) {
                input_holder_gone(bedrock_input_holder);
            }
            bedrock_input_holder = c;
        }
    }
}

/* Another live cell than c that holds the Display with WRITE, or the
 * Input with READ, never init for the Input; or NULL. Bound: the slots,
 * each its count (holder_enter): where the holder lets go of it. */
static struct cell* holder_find(const struct cell* c, uint32_t kind) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        struct cell* o = bedrock_cell(i);
        if (o == c || (o->state != CELL_RUNNABLE && o->state != CELL_WAITING)) {
            continue;
        }
        if (kind == SYS_OBJ_DISPLAY
                ? o->display_writes != 0
                : o->input_reads != 0 && o != bedrock_init_cell)
        {
            return o;
        }
    }
    return NULL;
}

/* k leaves c's table. One rule for both objects: when c is the holder and
 * keeps no other slot with the right (WRITE for the Display, READ for the
 * Input), the holder is another live cell that holds the object with it,
 * or none. The Display's buffers leave c's window with its last WRITE, and
 * c's thread policy follows the holder. */
static void holder_leave(struct cell* c, const struct cap* k) {
    uint32_t kind = object_at(k->object)->kind;
    if (kind == SYS_OBJ_INSTANCE && (k->rights & SYS_RIGHT_WRITE) != 0) {
        if (c->instance_writes == 0) {
            bedrock_die("bug: a slot with WRITE on the Instance leaves a table that counts none");
        }
        c->instance_writes--;
    } else if (kind == SYS_OBJ_DISPLAY && (k->rights & SYS_RIGHT_WRITE) != 0) {
        if (c->display_writes == 0) {
            bedrock_die("bug: a slot with WRITE on the Display leaves a table that counts none");
        }
        /* Even a loan delivered to this cell retires the sender's mappings.
         * The receiver's slot can already exist during immediate delivery. */
        display_unmap(c);
        display_cancel();
        c->frame_pending = 0;
        if (--c->display_writes != 0) {
            return;
        }
        if (bedrock_display_holder == c) {
            bedrock_display_holder = holder_find(c, SYS_OBJ_DISPLAY);
            if (bedrock_display_holder != NULL) {
                holder_changed(bedrock_display_holder);
            }
        }
        holder_changed(c);
    } else if (kind == SYS_OBJ_INPUT && (k->rights & SYS_RIGHT_READ) != 0) {
        if (c->input_reads == 0) {
            bedrock_die("bug: a slot with READ on the Input leaves a table that counts none");
        }
        if (--c->input_reads != 0 || bedrock_input_holder != c) {
            return;
        }
        input_holder_gone(c);
        bedrock_input_holder = holder_find(c, SYS_OBJ_INPUT);
    }
}

/* A Cell capability enters c's table as handle h, and c holds it
 * (cell/sys.h, SYS_EVENT_READY): an event waiting for its holder is c's
 * to take from here, naming h, in the delivery that brought the capability
 * or at c's next doorbell. A capability moves into its new table before it
 * leaves the old one (cell_cap_move, op_cell_fork, and op_msg_send's offer,
 * which delivers a message to its sender before the handles leave), so the
 * last slot entered holds it, in another table or in the same one. */
static void cell_holder_enter(struct cell* c, uint32_t object, int64_t h) {
    struct object* o = object_at(object);
    if (o->kind != SYS_OBJ_CELL) {
        return;
    }
    if (o->tell && o->holder != OBJECT_NO_HOLDER) {
        bedrock_cell(o->holder)->cell_tells--; /* entered here before it left there */
    }
    o->holder = c->index;
    o->holder_handle = (uint64_t)h;
    if (o->tell) {
        c->cell_tells++;
    }
}

/* A Cell capability's slot leaves c's table: in transit, dropped, or
 * already in the table it moved to, which holds it then. A Cell capability
 * cannot be cloned (its grant omits DUPLICATE), so the table holds it in this
 * slot alone, but while it moves within the table (a message to the
 * cell's own endpoint): then it entered its new slot first, which holds it
 * and whose handle the object has (cell_holder_enter), and not this one's. */
static void cell_holder_leave(struct cell* c, const struct cap* k) {
    struct object* o = object_at(k->object);
    if (o->kind != SYS_OBJ_CELL || o->holder != c->index
        || o->holder_handle != (uint64_t)cap_handle(&c->caps, k))
    {
        return;
    }
    if (o->tell) {
        if (c->cell_tells == 0) {
            bedrock_die("bug: a Cell event waiting for a holder that counts none");
        }
        c->cell_tells--;
    }
    o->holder = OBJECT_NO_HOLDER;
    o->holder_handle = 0;
}

/* A capability into the cell's table: a slot naming object with rights,
 * the cell's record of an endpoint it holds with RECV, and the holders.
 * Its handle, or SYS_E_FULL. The record is found, or its place for a new
 * one, by a walk of the endpoint's list (endpoint_enter), as long as the
 * cells that hold RECV on the endpoint: no doorbell of tests/hello's makes
 * one, nor a round trip of tests/ping's, which carries no capability. */
static int64_t cap_enter(struct cell* c, uint32_t object, uint32_t rights) {
    int64_t h = cap_alloc(&c->caps, object, rights);
    if (h > 0) {
        endpoint_enter(&c->caps, &c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)], c->index);
        holder_enter(c, object, rights);
        cell_holder_enter(c, object, h);
    }
    return h;
}

int64_t cell_cap_give(struct cell* c, uint32_t object, uint32_t rights) {
    int64_t h = cap_enter(c, object, rights);
    if (h > 0) {
        object_hold(object, rights); /* a capability that was not: made, not moved */
    }
    return h;
}

/* A Channel capability with SEND leaves c's table as handle: the TAKEN
 * and CLOSED c is owed for its sends through it, those in its notes and
 * those its pending messages queued at the endpoint's peer will bring,
 * name no handle from now on (0), so that no event names a handle the
 * cell no longer holds, which a later capability may have once the table
 * has gone round its generations (cell/sys.h, SYS_HANDLE). They are still
 * owed, and their seqs say which send (docs/mailbox.md 3). Bound: the
 * notes, then the peer's queue. */
static void sends_forget(struct cell* c, uint64_t handle, uint32_t endpoint) {
    for (uint32_t i = 0; i < c->note_count; i++) { /* Bound: SYS_SENDS_PENDING_MAX */
        struct cell_note* n = &c->notes[(c->note_head + i) % SYS_SENDS_PENDING_MAX];
        if (n->handle == handle) {
            n->handle = 0;
        }
    }
    struct queue* q = object_queue(object_at(endpoint)->peer);
    for (uint32_t i = 0; i < q->count; i++) { /* Bound: SYS_CHANNEL_DEPTH */
        struct message* m = queue_at(q, i);
        if (m->pending && m->sender == c->index && m->sender_incarnation == c->incarnation
            && m->sender_handle == handle)
        {
            m->sender_handle = 0;
        }
    }
}

/* The slot leaves the table: its mappings go, as cell/sys.h says of
 * CAP_DROP, the cell's record of its endpoint with the cell's last slot
 * for it, the handle the record's events name with the slot (bedrock/cap.c,
 * endpoint_leave), and the holders. The capability itself goes on inside
 * a message or into another table, or the caller releases it. A slot's
 * two words of its kind's own are read by its kind (struct cap). */
static void cap_detach(struct cell* c, struct cap* k) {
    if (object_at(k->object)->kind == SYS_OBJ_CLIPBOARD) {
        clipboard_grant_left(c, (uint64_t)cap_handle(&c->caps, k));
    }
    holder_leave(c, k);
    cell_holder_leave(c, k);
    uint32_t kind = object_at(k->object)->kind;
    if (kind == SYS_OBJ_SPACE) {
        revision_forget(c, k); /* its event goes with it */
        space_release_cap(c, (uint32_t)(k - c->caps.slots));
    } else if (kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_SEND) != 0) {
        sends_forget(c, (uint64_t)cap_handle(&c->caps, k), k->object);
        waiter_forget(c, k); /* the ROOM it waits for goes with it */
    } else if (kind == SYS_OBJ_MEMORY && k->mapped_ipa != 0) {
        /* A large grant can already be revoked, and task exit revokes all. */
        if (!k->unmapped && c->vm_made
            && task_unmap(c->vm.pidfd, k->mapped_ipa, memory_map_size(object_at(k->object))) < 0)
        {
            cell_dead(c, "could not revoke a Memory object");
        }
        c->memory_maps--;
        if (object_at(k->object)->mapping != NULL) {
            if (c->large_maps == 0) {
                bedrock_die("bug: a large mapping left a cell that counted none");
            }
            c->large_maps--;
        }
    }
    endpoint_leave(&c->caps, k);
    k->mapped_ipa = 0;
    k->unmapped = 0;
}

/* Out of the table, and off the share of the cell that held it. */
static void cap_leave(struct cell* c, struct cap* k) {
    cap_detach(c, k);
    cap_uncharge(cell_share(c), k);
    cap_drop(&c->caps, k);
}

/* Into the new table before out of the old: for a moment both cells have
 * a record of an endpoint k names with RECV, each in its own table. A
 * charge moves with it, off the old share before onto the new, which may
 * be the same; a root's spawn checked the new one for room (bedrock/main.c, root_admit). */
int64_t cell_cap_move(struct cell* from, struct cap* k, struct cell* to) {
    bool charged = k->charged;
    cap_uncharge(cell_share(from), k);
    int64_t h = cap_enter(to, k->object, k->rights);
    if (h < 0) {
        bedrock_die("bug: no room in a fresh table for a moved capability");
    }
    if (charged) {
        cap_charge(cell_share(to), &to->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)]);
    }
    cap_leave(from, k);
    return h;
}

static void deliver_and_wake(struct cell* k);

/* The endpoints whose queues are to be discarded (docs/mailbox.md 2): a
 * worklist, not recursion, since releasing a queued message's capabilities
 * may close other directions. An endpoint is listed once. */
static uint32_t* discard_list;
static uint32_t  discard_count;

/* The endpoints that lost their last holder since the last mailbox_discard: a
 * Channel is freed as a pair, once neither end has a holder and both
 * queues are discarded, so not inside cap_release, where a queue may be
 * about to be discarded. An endpoint's holders reach zero once, since a
 * capability is only made from one, so it is listed once. */
static uint32_t* unheld_list;
static uint32_t  unheld_count;

/* The lists of bound objects whose blob table was freed since the last
 * mailbox_discard (bedrock/cap.h, object_bind): Bedrock's hold of each object is
 * released there, a worklist and no recursion, as for a queue's. A table
 * is freed once, so a list is here once. */
static uint32_t unbound_list[SYS_ASSET_TABLES_MAX];
static uint32_t unbound_count;

/* A capability with rights on object is destroyed: the object's count of
 * holders, the endpoint's counts and the close rule (docs/mailbox.md 2;
 * Decision 2 of docs/mailbox.md 13: close by count, drain then CLOSED, no
 * close op), or a Cell's stop (docs/mailbox.md 6): the capability of a
 * cell that has ended, or whose slot runs another cell by now, is inert.
 * An object nothing holds any more is freed, its slot's share charged no
 * longer: here, or for an endpoint in the mailbox_discard that every caller
 * runs after its releases; a space's writes not yet committed go with it
 * (space_discard), and once its object is freed the store's walk may let
 * a new space go (space_unheld). A space still held whose capabilities
 * left are snapshot-only or the replicator's loses those writes too (space_cap_gone).
 * A blob table's bound objects are released in mailbox_discard too. */
static void cap_release(uint32_t object, uint32_t rights) {
    struct object* o = object_at(object);
    if (o->kind == SYS_OBJ_CELL && o->holds == 1
        && bedrock_cell(o->cell)->incarnation == o->incarnation)
    {
        (void)bedrock_cell_stop(o->cell); /* SYS_E_INVALID once ended: inert */
    }
    uint32_t closed = object_release(object, rights);
    if ((closed & ENDPOINT_NO_SENDERS) != 0) {
        cell_offer(o->peer);
    }
    if ((closed & ENDPOINT_NO_RECEIVERS) != 0 && !o->discarded) {
        o->discarded = 1; /* closed for senders: nobody can ever take its queue */
        discard_list[discard_count++] = object;
        clipboard_closed(object);
        udp_closed(object);
        port_closed(object); /* a port bound to it reads no further (bedrock/port.c); a send
                                toward its end is SYS_E_CLOSED from now on, as toward
                                any end Bedrock keeps (bedrock_holds in bedrock/main.c) */
    }
    if (!object_unheld(object)) {
        if (o->kind == SYS_OBJ_SPACE) {
            space_cap_gone(object);
        }
        return;
    }
    if (o->kind == SYS_OBJ_CHANNEL) {
        if (unheld_count == objects_made()) {
            bedrock_die("bug: more endpoints without a holder than there are objects");
        }
        unheld_list[unheld_count++] = object;
    } else {
        uint32_t kind = o->kind;
        uint32_t space = o->space;
        if (kind == SYS_OBJ_SPACE) {
            space_discard(space);
        }
        if (o->bound != 0) {
            if (unbound_count == SYS_ASSET_TABLES_MAX) {
                bedrock_die("bug: more blob tables freed than there are lists of bound objects");
            }
            unbound_list[unbound_count++] = o->bound;
        }
        if (kind == SYS_OBJ_CELL && bedrock_cell(o->cell)->incarnation == o->incarnation) {
            if (bedrock_cell(o->cell)->cell_object != object) {
                bedrock_die("bug: a spawned cell that does not name its Cell object");
            }
            bedrock_cell(o->cell)->cell_object = CELL_NO_OBJECT; /* freed before its cell ended */
        }
        object_free(object, share_of(o->owner));
        if (kind == SYS_OBJ_SPACE) {
            space_unheld(space); /* no object names the space now: the walk may let it go */
        }
    }
}

void mailbox_release_space(uint32_t object) {
    if (object_at(object)->kind != SYS_OBJ_SPACE)
        bedrock_die("bug: publisher held a non-Space");
    cap_release(object, SYS_RIGHT_WRITE);
}

/* A reservation keeps the object's original rights alive while the borrower
 * holds a separate, attenuated grant. Only its return claim can reactivate it. */
static void loan_return(const struct loan_claim* claim) {
    if (claim->handle == 0) {
        return;
    }
    struct cell* c = bedrock_cell(claim->lender);
    if (c->incarnation != claim->incarnation
        || (c->state != CELL_RUNNABLE && c->state != CELL_WAITING))
    {
        return;
    }
    struct cap* k = cap_lookup_reserved(&c->caps, claim->handle);
    if (k == NULL || !k->dormant) {
        return;
    }
    if (c->loans == 0 || c->returned_count == SYS_LOANS_MAX) {
        bedrock_die("bug: return without a reserved notice");
    }
    c->returned[(c->returned_head + c->returned_count) % SYS_LOANS_MAX] = claim->handle;
    c->returned_count++;
    deliver_and_wake(c);
}

void cell_cap_close(struct cell* c, struct cap* k) {
    uint32_t          object = k->object;
    uint32_t          rights = k->rights;
    struct loan_claim claim = k->claim;
    if (k->dormant) {
        if (object_at(object)->kind == SYS_OBJ_CHANNEL && (rights & SYS_RIGHT_RECV) != 0) {
            object_at(object)->dormant_receivers--;
        }
        /* A returned borrower may be waiting for space on a full CQ. */
        uint64_t handle = (uint64_t)cap_handle(&c->caps, k);
        for (uint32_t i = 0; i < c->returned_count; i++) {
            if (c->returned[(c->returned_head + i) % SYS_LOANS_MAX] == handle) {
                for (uint32_t j = i + 1; j < c->returned_count; j++) {
                    c->returned[(c->returned_head + j - 1) % SYS_LOANS_MAX] =
                        c->returned[(c->returned_head + j) % SYS_LOANS_MAX];
                }
                c->returned_count--;
                break;
            }
        }
        c->loans--;
        cap_uncharge(cell_share(c), k);
        cap_drop(&c->caps, k);
    } else {
        cap_leave(c, k);
    }
    cap_release(object, rights);
    loan_return(&claim);
}

static void note_push(struct message* m, uint32_t kind);

static void discard_caps(uint32_t payer, const struct msg_cap* caps, uint32_t ncaps) {
    for (uint32_t i = 0; i < ncaps; i++) { /* Bound: SYS_MSG_CAPS */
        if (payer != OBJECT_OWNER_BEDROCK && object_at(caps[i].object)->kind == SYS_OBJ_SPACE) {
            share_repay(share_of(payer), 1);
        }
        cap_release(caps[i].object, caps[i].rights);
        loan_return(&caps[i].claim);
    }
}

/* Every discard listed, each queue once: a pending sender told CLOSED, the
 * capabilities inside each message released, which may list more. Bound:
 * the table's endpoints, SYS_CHANNEL_DEPTH messages each. Decision 11
 * of docs/mailbox.md 13: the cascade is a loop, not recursion. Then the
 * Channels nothing holds are freed: an endpoint listed whose peer has no
 * holder either goes with it, and one whose peer went with it already is
 * passed over; nothing is made in between, so a listed index is still the
 * endpoint's or free. */
void mailbox_discard(void) {
    while (discard_count != 0) {
        uint32_t      e = discard_list[--discard_count];
        struct queue* q = object_queue(e);
        while (q->count != 0) {
            struct message* m = queue_peek(q);
            if (m->pending) {
                m->pending = 0;
                note_push(m, SYS_EVENT_CLOSED);
            }
            discard_caps(m->payer, m->caps, m->ncaps);
            queue_pop(q);
        }
        cell_tell_room(e);     /* a send again is SYS_E_CLOSED: nothing is left to wait for */
        bedrock_queue_left(e); /* init's boot queue: what Bedrock owed it goes with its messages */
    }
    while (unbound_count != 0) { /* Bound: SYS_ASSET_TABLES_MAX */
        /* Only a Space, the catalog or a SEND hold. None holds RECV or
         * names another table, so none queues more discards above. */
        static uint32_t objects[SYS_ASSET_OBJECTS_MAX];
        uint32_t        payer;
        uint32_t        count = object_unbind(unbound_list[--unbound_count], objects, &payer);
        if (payer != OBJECT_OWNER_BEDROCK) {
            share_repay(share_of(payer), count); /* the table's share paid one each */
        }
        for (uint32_t i = 0; i < count; i++) { /* Bound: SYS_ASSET_OBJECTS_MAX */
            cap_release(objects[i], bound_rights(objects[i]));
        }
    }
    while (unheld_count != 0) { /* Bound: the table; a free makes no entry */
        uint32_t e = unheld_list[--unheld_count];
        if (endpoint_unheld(e)) {
            (void)endpoint_pair_free(e, share_of(object_at(e)->owner));
        }
    }
}

/* The queues nothing can ever take are listed for discard (docs/mailbox.md
 * 3; Decision 18 of docs/mailbox.md 13): a capability inside a queued
 * message is held, so two Channels that each hold the other's last RECV
 * in their queues would stay for the run, with all they carry, charged as
 * they were when they were made, and no table leads to them. Where a cell
 * ends, every endpoint that counts a receiver and that no RECV in a
 * cell's table reaches (bedrock/cap.h, reach_unreached) is discarded as one
 * whose last RECV was dropped; the discard releases what its queue holds,
 * the other queue's RECV with it, and the cascade frees the rest. A cell
 * that parks such a cycle and lives on is charged for it until some cell
 * ends, its own end included. Before mailbox_discard; untakeable_check after. */
static uint32_t* untakeable_list;
static uint32_t  untakeable_count;

/* The three lists above are tables by object index (bedrock/cap.h,
 * objects_side_table): an endpoint is on each once at the most. */
int64_t mailbox_init(void) {
    discard_list = objects_side_table(sizeof discard_list[0]);
    unheld_list = objects_side_table(sizeof unheld_list[0]);
    untakeable_list = objects_side_table(sizeof untakeable_list[0]);
    return discard_list != NULL && unheld_list != NULL && untakeable_list != NULL ? 0 : -1;
}

static void untakeable_discard(void) {
    untakeable_count = reach_unreached(untakeable_list);
    for (uint32_t i = 0; i < untakeable_count; i++) { /* Bound: the table */
        if (discard_count == objects_made()) {
            bedrock_die("bug: more endpoints to discard than there are objects");
        }
        object_at(untakeable_list[i])->discarded = 1;
        discard_list[discard_count++] = untakeable_list[i];
        clipboard_closed(untakeable_list[i]);
        udp_closed(untakeable_list[i]);
        port_closed(untakeable_list[i]);
    }
}

/* What untakeable_discard counted on, checked once mailbox_discard has run:
 * every RECV on a listed endpoint was inside a queue listed with it, so
 * the discards released them all and none counts a receiver any more. One
 * that did would be discarded and still take sends into a queue nothing
 * empties. A listed endpoint that went with its peer is a free entry. */
static void untakeable_check(void) {
    for (uint32_t i = 0; i < untakeable_count; i++) { /* Bound: the table */
        if (endpoint_receiving(untakeable_list[i])) {
            bedrock_die("bug: an endpoint nothing could take from still counts a receiver");
        }
    }
    untakeable_count = 0;
}

/* ---- Channels (docs/mailbox.md) ---------------------------------------- */

/* CHANNEL_CREATE: two endpoint objects, each the other's peer, with the
 * depth b and rights c and d, each including SEND or RECV.
 * Endpoint 0's handle is the result, endpoint 1's is written at a. */
int64_t op_channel_create(struct cell* c, const struct sys_slot* s) {
    const uint64_t mask = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
    if ((s->e | s->f) != 0 || s->b > SYS_CHANNEL_DEPTH) {
        return SYS_E_INVALID;
    }
    if ((s->c & (SYS_RIGHT_SEND | SYS_RIGHT_RECV)) == 0 || (s->c & ~mask) != 0
        || (s->d & (SYS_RIGHT_SEND | SYS_RIGHT_RECV)) == 0 || (s->d & ~mask) != 0)
    {
        return SYS_E_INVALID;
    }
    if (!cell_ram_writable(c, s->a, sizeof(uint64_t))) {
        return SYS_E_BOUNDS;
    }
    int64_t r = cell_cap_reserve(c, 2);
    if (r < 0) {
        return r;
    }
    uint32_t directions = 0;
    if ((s->c & SYS_RIGHT_RECV) && (s->d & SYS_RIGHT_SEND))
        directions |= CHANNEL_TO_FIRST;
    if ((s->d & SYS_RIGHT_RECV) && (s->c & SYS_RIGHT_SEND))
        directions |= CHANNEL_TO_SECOND;
    uint32_t e0, e1;
    if (!object_create_channel((uint32_t)s->b, directions, c->charged, cell_share(c), &e0, &e1))
        return SYS_E_FULL;
    int64_t h0 = cell_cap_give(c, e0, (uint32_t)s->c);
    int64_t h1 = cell_cap_give(c, e1, (uint32_t)s->d);
    if (h0 < 0 || h1 < 0) {
        bedrock_die("bug: capability slots counted free were not");
    }
    uint64_t v = (uint64_t)h1;
    memcpy(cell_ram_at(c, s->a), &v, sizeof v);
    return h0;
}

/* Is k, whose record of an endpoint r is, a taker of it (docs/mailbox.md
 * 4): live, holding RECV on it, and standing there or with a credit? */
static int taker(const struct receiver* r, const struct cell* k) {
    if (k->state != CELL_RUNNABLE && k->state != CELL_WAITING) {
        return 0;
    }
    if (r->recv_held == 0) {
        return 0; /* counted ahead of a capability that has not come */
    }
    return !r->counted || r->credit != 0;
}

/* The oldest message queued at any endpoint the cell may take from now,
 * and the cell's record of that endpoint; NULL when there is none. The
 * optional one-shot receiver is eligible even with zero credit. The
 * same pass finds in *closed a record of an endpoint the cell pulls from
 * with a credit left, closed for receivers and drained, which is owed
 * CLOSED (docs/mailbox.md 2). One walk per delivered event of the cell's
 * records in use (struct cap_table, records_first), one an endpoint it
 * holds RECV on, as many as the endpoints there are at most: what it
 * costs is the endpoints the cell takes from, and not the capabilities it
 * holds, so that a cell of a full table does not hold Bedrock's lock longer for
 * it, which every other cell's doorbell waits for. Bound: the records
 * made. */
static struct message* oldest_takeable(
    struct cell*           c,
    const struct receiver* once,
    struct receiver**      taker,
    struct receiver**      closed) {
    struct message* best = NULL;
    *taker = NULL;
    *closed = NULL;
    uint32_t made = c->caps.top - 1 + CAP_AHEAD_MAX;
    uint32_t n = 0;
    for (struct receiver* r = cap_records_first(&c->caps); r != NULL;
         r = cap_records_next(&c->caps, r))
    {
        if (n++ == made) {
            bedrock_die("bug: a cell's records in use are more than its table made");
        }
        if (r->recv_held == 0 || (r->counted && r->credit == 0 && r != once)) {
            continue; /* counted ahead of a capability that has not come, or no credit */
        }
        struct queue*   q = object_queue(r->object);
        struct message* m = queue_peek(q);
        if (m != NULL) {
            if (best == NULL || m->seq < best->seq) {
                best = m;
                *taker = r;
            }
        } else if (q->room_slot != 0 && (!r->counted || r->credit != 0)) {
            /* A one-shot poll cannot take a later send. Otherwise this
             * same walk sees new credits, new holders and CQ releases.
             * Delivery defers the notes until after this walk. */
            cell_tell_room(r->object);
        } else if (
            *closed == NULL && r->counted && r->credit != 0
            && object_at(object_at(r->object)->peer)->senders == 0)
        {
            *closed = r;
        }
    }
    return best;
}

/* The pull a MSG_RECV with SYS_RECV_IF_SENT left on k's pending send
 * (op_msg_recv), made as the send completes: one credit on the endpoint
 * of handle, as the op makes at once behind a send that completed at once,
 * unless the handle has left k's table or holds RECV no more, or its
 * record's credits are at their bound. A send may stay pending for as
 * long as its peer likes, and a handle's value comes back once the table
 * has gone round its generations (cell/sys.h, SYS_HANDLE): a capability
 * that took the value since is pulled on only if it is one to the same
 * endpoint, object, so that no credit goes out on an endpoint the cell
 * never asked on (sends_forget does as much for the handle a TAKEN
 * names). The delivery that follows the note finds the credit; the record
 * moves nowhere, since adding a credit takes no slot. */
static void pull_after_send(struct cell* k, uint64_t handle, uint32_t object) {
    struct cap* ep = cap_lookup(&k->caps, handle, SYS_OBJ_CHANNEL);
    if (ep == NULL || ep->object != object || (ep->rights & SYS_RIGHT_RECV) == 0) {
        return;
    }
    struct receiver* r = cap_receiver(&k->caps, ep);
    if (r->credit >= SYS_CQ_ENTRIES) {
        return;
    }
    r->counted = 1;
    r->credit++;
    r->pull_handle = handle;
}

/* A send completed, or its message was discarded (docs/mailbox.md 3): the
 * sender, if it is still the cell that sent, is owed the event, which
 * mailbox_deliver puts on its CQ as its notes' turn comes, and the pull
 * that rode with the send is made (pull_after_send). */
static void note_push(struct message* m, uint32_t kind) {
    if (m->sender >= bedrock_cell_count) {
        return; /* Bedrock's own message: nobody waits for it */
    }
    struct cell* k = bedrock_cell(m->sender);
    if (k->incarnation != m->sender_incarnation
        || (k->state != CELL_RUNNABLE && k->state != CELL_WAITING))
    {
        return; /* the sender ended, or its slot runs another cell */
    }
    /* A WAIT may split a doorbell between MSG_SEND and RECV_IF_SENT.
     * Retire its pointer before a different queue can reuse this record. */
    if (k->send_waits == m)
        k->send_waits = NULL;
    if (m->offer) {
        k->offers[m->offer - 1] = 0;
        m->offer = 0;
    }
    if (k->note_count == SYS_SENDS_PENDING_MAX) {
        bedrock_die("bug: a cell owed more notes than it has sends pending");
    }
    struct cell_note* n = &k->notes[(k->note_head + k->note_count) % SYS_SENDS_PENDING_MAX];
    n->kind = kind;
    n->handle = m->sender_handle;
    n->seq = m->seq;
    k->note_count++;
    if (m->then_pull != 0) {
        pull_after_send(k, m->then_pull, m->then_object);
    }
    deliver_and_wake(k);
}

/* ---- Room for a send (docs/mailbox.md 3) --------------------------
 *
 * A refused send that asked (SYS_MSG_ROOM) waits at the peer's queue
 * for a free slot, or with SYS_MSG_NOW for buffer space or a taker.
 * One list suffices: every wake is advice to try the send again.
 * A take that frees a slot can wake a NOW sender too early. Nothing
 * is held for the sender meanwhile, no message, capability or place
 * in the queue. A waiter is one of its cell's
 * pending sends, so the notes it turns into have their room in the ring
 * (struct cell, notes), and a slot waits once however many of its sends
 * ask. */

/* The slot at a place in a queue's list: one of k's that waits. */
static struct cap* waiter_at(struct cell* k, uint32_t slot) {
    struct cap* w = &k->caps.slots[slot];
    if (slot == 0 || slot >= k->caps.top || w->generation == 0 || !w->room) {
        bedrock_die("bug: a queue's list of waiters names a slot that does not wait for room");
    }
    return w;
}

/* c's send through ep could not proceed and asked to be told:
 * the slot waits, after those that came before, unless it waits already.
 * At the pending limit NOW callers share one retry when a slot frees.
 * An ordinary send can report the refusal to its caller. */
static int64_t waiter_add(struct cell* c, struct cap* ep, struct queue* q, bool now) {
    uint32_t peer = object_at(ep->object)->peer;
    /* A byte stream uses the list here, but its buffer is the port ring. */
    if (q->count < object_at(peer)->depth && port_of_endpoint(peer) == PORT_COUNT) {
        bedrock_die("bug: a slot waits for room at a queue that has some");
    }
    if (ep->room) {
        return SYS_E_AGAIN;
    }
    if (c->pending == SYS_SENDS_PENDING_MAX) {
        if (!now)
            return SYS_E_FULL;
        c->needs_send_slot = true;
        return SYS_E_AGAIN;
    }
    uint32_t slot = (uint32_t)(ep - c->caps.slots);
    ep->room = true;
    ep->room_cell = 0;
    ep->room_slot = 0;
    if (q->room_slot == 0) {
        q->room_cell = c->index;
        q->room_slot = slot;
    } else {
        struct cap* last = waiter_at(bedrock_cell(q->room_last_cell), q->room_last_slot);
        last->room_cell = c->index;
        last->room_slot = slot;
    }
    q->room_last_cell = c->index;
    q->room_last_slot = slot;
    c->pending++;
    return SYS_E_AGAIN;
}

/* k is owed the ROOM its slot waited for, which named handle: a note
 * among its TAKEN and CLOSED, in the order they arose, and one of its
 * pending sends until it is on the CQ (deliver_note). A cell that has
 * ended is owed no event (cell_finish): its slots are about to go, and
 * what its end delivers to others may take from the queue first. */
static void waiter_note(struct cell* k, uint64_t handle) {
    if (k->pending == 0) {
        bedrock_die("bug: a slot waited for room in a cell with no send pending");
    }
    if (k->state != CELL_RUNNABLE && k->state != CELL_WAITING) {
        return;
    }
    if (k->note_count == SYS_SENDS_PENDING_MAX) {
        bedrock_die("bug: a cell owed more notes than it has sends pending");
    }
    struct cell_note* n = &k->notes[(k->note_head + k->note_count) % SYS_SENDS_PENDING_MAX];
    n->kind = SYS_EVENT_ROOM;
    n->handle = handle;
    n->seq = 0;
    k->note_count++;
    deliver_and_wake(k);
}

/* A take, a waiting receiver, a port drain or a close at endpoint e: every
 * slot that waits there is owed its ROOM, the first to wait first, and
 * waits no longer. All of them, since the event says to send again and no
 * more: one told alone that did not send would leave the rest waiting
 * beside a free slot. Each waiter leaves the list before its cell is
 * told, so the list is whole at every delivery. Bound: the capabilities
 * with SEND on the peer, one waiter each at most. */
void cell_tell_room(uint32_t e) {
    struct queue* q = object_queue(e);
    uint32_t      senders = object_at(object_at(e)->peer)->senders;
    for (uint32_t n = 0; q->room_slot != 0; n++) {
        if (n == senders) {
            bedrock_die("bug: more slots wait for room at a queue than hold SEND on its peer");
        }
        struct cell* k = bedrock_cell(q->room_cell);
        struct cap*  w = waiter_at(k, q->room_slot);
        q->room_cell = w->room_cell;
        q->room_slot = w->room_slot;
        w->room = false;
        w->room_cell = 0;
        w->room_slot = 0;
        waiter_note(k, (uint64_t)cap_handle(&k->caps, w));
    }
    q->room_cell = 0;
    q->room_last_cell = 0;
    q->room_last_slot = 0;
}

/* The slot k leaves c's table while it waits for room: it leaves the list
 * of its peer's queue, and c's pending sends, and no ROOM comes for it.
 * Bound: the list, as cell_tell_room's. */
static void waiter_forget(struct cell* c, struct cap* k) {
    if (!k->room) {
        return;
    }
    struct object* sending = object_at(k->object);
    struct queue*  q = object_queue(sending->peer);
    uint32_t       slot = (uint32_t)(k - c->caps.slots);
    struct cap*    before = NULL;
    uint32_t       before_cell = 0;
    uint32_t       before_slot = 0;
    uint32_t       cell = q->room_cell;
    uint32_t       at = q->room_slot;
    for (uint32_t n = 0; cell != c->index || at != slot; n++) {
        if (at == 0 || n == sending->senders) {
            bedrock_die("bug: a slot that waits for room is on no list of its peer's queue");
        }
        before = waiter_at(bedrock_cell(cell), at);
        before_cell = cell;
        before_slot = at;
        cell = before->room_cell;
        at = before->room_slot;
    }
    if (before == NULL) {
        q->room_cell = k->room_cell;
        q->room_slot = k->room_slot;
    } else {
        before->room_cell = k->room_cell;
        before->room_slot = k->room_slot;
    }
    if (k->room_slot == 0) { /* it was the last: the one before it is, or none */
        q->room_last_cell = before_cell;
        q->room_last_slot = before_slot;
    }
    k->room = false;
    k->room_cell = 0;
    k->room_slot = 0;
    if (c->pending == 0) {
        bedrock_die("bug: a slot waited for room in a cell with no send pending");
    }
    c->pending--;
}

/* A device accepted, or discarded on disconnect, the oldest pending
 * message at its end of a channel. Device messages carry no capabilities. */
void cell_device_complete(struct queue* q, uint32_t kind) {
    struct message* m = queue_peek(q);
    if (m == NULL || !m->pending || m->ncaps != 0) {
        bedrock_die("bug: no pending device send to complete");
    }
    m->pending = 0;
    note_push(m, kind);
    queue_pop(q);
}

static void deliver_later(struct cell* c);

/* The queue is empty. If its last sender is gone, every outstanding pull
 * is owed CLOSED. Schedule all of them before delivery resumes, so the
 * receiver list stays stable throughout this walk. */
static void tell_if_closed(const struct object* o) {
    if (object_at(o->peer)->senders != 0)
        return;
    uint32_t n = 0;
    for (const struct receiver* r = o->recv_first; r != NULL; r = r->next) {
        if (n++ == bedrock_cell_count)
            bedrock_die("bug: an endpoint lists more receivers than cells");
        if (r->recv_held && r->counted && r->credit)
            deliver_later(bedrock_cell(r->cell));
    }
}

/* The oldest message at endpoint e leaves its queue into a taker, and the
 * send it completes is told (docs/mailbox.md 3): with depth 0 the taken
 * message's, else the one now entering the buffer, which the take moved
 * to position depth - 1. Then Bedrock's own pending send, last, since a push
 * reuses the taken message's slot: an EXITED owed to init into the room
 * the take made in init's boot queue (bedrock/main.c, bedrock_queue_left), the one
 * place a message leaves a queue for a completion queue. */
static void queue_take(uint32_t e, uint32_t taker_index) {
    struct object*  o = object_at(e);
    struct queue*   q = object_queue(e);
    struct message* m = queue_peek(q);
    if (!o->depth && m->pending) {
        m->pending = 0;
        note_push(m, SYS_EVENT_TAKEN); /* delivery defers this wake until after the pop */
    }
    queue_pop(q);
    o->cursor = taker_index;
    if (o->depth != 0 && q->count >= o->depth) {
        struct message* b = queue_at(q, o->depth - 1);
        if (b->pending) {
            b->pending = 0;
            note_push(b, SYS_EVENT_TAKEN);
        }
    }
    bedrock_queue_left(e);
    if (q->room_slot && (q->count == SYS_CHANNEL_DEPTH - 1 || q->count < o->depth))
        cell_tell_room(e); /* a full queue lost a message, or the buffer has space */
    if (!q->count)
        tell_if_closed(o); /* the last queued message can be taken after the last SEND drop */
}

/* The next event's page on c's CQ, and a header into it. */
static struct sys_event* cq_entry(struct cell* c) {
    return (struct sys_event*)cell_ram_at(
        c, SYS_CQ_IPA + (uint64_t)(c->cq_head % SYS_CQ_ENTRIES) * SYS_PAGE_SIZE);
}

static void event_header(
    struct sys_event* e, uint64_t endpoint, uint32_t kind, uint64_t seq, uint32_t size) {
    e->endpoint = endpoint;
    e->size = size;
    e->kind = kind;
    e->seq = seq;
    e->ncaps = 0;
    e->entry_kinds = 0;
    memset(e->caps, 0, sizeof e->caps);
}

/* The slot whose REVISION waits, at index i of c's list (struct cell,
 * revision_first): a Space capability's, in use. */
static struct cap* revision_slot(struct cell* c, uint32_t i) {
    struct cap* k = &c->caps.slots[i];
    if (i == 0 || i >= c->caps.top || k->generation == 0 || k->revision == 0
        || object_at(k->object)->kind != SYS_OBJ_SPACE)
    {
        bedrock_die("bug: a REVISION waits on a slot that is no Space capability's");
    }
    return k;
}

/* The oldest REVISION pending into e, its slot off the list (docs/kvr.md 2). */
static void revision_event(struct cell* c, struct sys_event* e) {
    struct cap* k = revision_slot(c, c->revision_first);
    uint64_t    v[2] = { (uint64_t)cap_handle(&c->caps, k), k->revision };
    event_header(e, 0, SYS_EVENT_REVISION, 0, sizeof v);
    memcpy(e->payload, v, sizeof v);
    c->revision_first = k->revision_next;
    if (c->revision_first == 0) {
        c->revision_last = 0;
    }
    k->revision = 0;
    k->revision_next = 0;
}

/* The Cell object CELL_FORK or CELL_SPAWN made for c, which names c's slot and
 * incarnation for as long as c->cell_object names it (cap_release, fresh_state). */
static struct object* cell_object_of(const struct cell* c) {
    struct object* o = object_at(c->cell_object);
    if (o->kind != SYS_OBJ_CELL || o->cell != c->index || o->incarnation != c->incarnation) {
        bedrock_die("bug: a cell's Cell object names another cell");
    }
    return o;
}

/* The cell a Cell object names rang CELL_READY or ended: the holder of its
 * capability is told with one event, however much happened since it last
 * took one (cell_tell_event), and a capability in transit takes the event
 * to the table it enters (cell_holder_enter). A holder that has ended
 * takes nothing (deliver_one). */
static void cell_tell(struct object* o) {
    if (!o->tell) {
        o->tell = true;
        if (o->holder != OBJECT_NO_HOLDER) {
            bedrock_cell(o->holder)->cell_tells++;
        }
    }
    if (o->holder != OBJECT_NO_HOLDER) {
        deliver_and_wake(bedrock_cell(o->holder));
    }
}

/* One READY or ENDED into e, for the Cell object of the lowest index
 * that c's table holds and that has an event waiting for c: ENDED once
 * its cell has ended, saying whether it had rung CELL_READY, else READY;
 * named by the handle c holds it by, which in the middle of a move within
 * the table is the slot that stays (cell_holder_leave). Found in the
 * object table, whatever c's table holds (bedrock/cap.c, object_next_told). */
static void cell_tell_event(struct cell* c, struct sys_event* e) {
    int64_t i = object_next_told(c->index);
    if (i < 0) {
        bedrock_die("bug: a cell counts Cell events its table does not hold");
    }
    struct object* o = object_at((uint32_t)i);
    uint64_t       handle = o->holder_handle;
    if (o->ended) {
        struct sys_ended v = { o->code, o->ready ? SYS_ENDED_READY : 0 };
        event_header(e, handle, SYS_EVENT_ENDED, 0, sizeof v);
        memcpy(e->payload, &v, sizeof v);
    } else {
        event_header(e, handle, SYS_EVENT_READY, 0, 0);
    }
    o->tell = false;
    c->cell_tells--;
}

/* The cell's own events, in their order: COMMITTED (the flush is done),
 * FRAME, SPACES, REVISION, the READY and ENDED of the cells whose Cell
 * capabilities it holds, then the hand's records. 1 when one was written. */
static int deliver_own(struct cell* c, struct sys_event* e) {
    if (c->returned_count != 0) {
        uint64_t    handle = c->returned[c->returned_head];
        struct cap* k = cap_lookup_reserved(&c->caps, handle);
        if (k == NULL || !k->dormant) {
            bedrock_die("bug: return notice without its reserved handle");
        }
        if (object_at(k->object)->kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_RECV) != 0) {
            object_at(k->object)->dormant_receivers--;
        }
        k->dormant = false;
        endpoint_enter(&c->caps, k, c->index);
        holder_enter(c, k->object, k->rights);
        cell_holder_enter(c, k->object, (int64_t)handle);
        c->returned_head = (c->returned_head + 1) % SYS_LOANS_MAX;
        c->returned_count--;
        c->loans--;
        event_header(e, handle, SYS_EVENT_RETURNED, 0, 0);
        return 1;
    }
    if (c->committed_pending != 0) {
        event_header(e, 0, SYS_EVENT_COMMITTED, 0, sizeof(uint64_t));
        memcpy(e->payload, &c->committed_pending, sizeof(uint64_t));
        c->committed_pending = 0;
        return 1;
    }
    if (c->frame_pending != 0) {
        uint64_t v[3] = { c->frame_pending, c->frame_pending_ns, display_mode()->period_ns };
        event_header(e, 0, SYS_EVENT_FRAME, 0, sizeof v);
        memcpy(e->payload, v, sizeof v);
        c->frame_pending = 0;
        return 1;
    }
    if (c->spaces == SPACES_PENDING) {
        event_header(e, 0, SYS_EVENT_SPACES, 0, 0);
        c->spaces = SPACES_IDLE;
        return 1;
    }
    if (c->revision_first != 0) {
        revision_event(c, e);
        return 1;
    }
    if (c->cell_tells != 0) {
        cell_tell_event(c, e);
        return 1;
    }
    if (c->input_head != c->input_tail || c->input_move_pending) {
        const struct sys_input* r;
        if (c->input_head != c->input_tail) { /* the queue in order, then the latest move */
            r = &c->input_queue[c->input_tail % SYS_INPUT_QUEUE];
            c->input_tail++;
        } else {
            r = &c->input_move;
            c->input_move_pending = 0;
        }
        event_header(e, 0, SYS_EVENT_INPUT, 0, sizeof *r);
        memcpy(e->payload, r, sizeof *r);
        return 1;
    }
    return 0;
}

/* Posting the oldest TAKEN, CLOSED or per-handle ROOM releases one
 * pending slot. The cell-wide retry below uses none (docs/mailbox.md 3). */
static int deliver_note(struct cell* c, struct sys_event* e) {
    if (c->note_count == 0) {
        /* Posting a note or retiring a waiting handle frees a slot.
         * No endpoint or slot was held for this retry. */
        if (!c->needs_send_slot || c->pending == SYS_SENDS_PENDING_MAX)
            return 0;
        c->needs_send_slot = false;
        event_header(e, 0, SYS_EVENT_ROOM, 0, sizeof(uint64_t));
        memset(e->payload, 0, sizeof(uint64_t));
        return 1;
    }
    const struct cell_note* n = &c->notes[c->note_head % SYS_SENDS_PENDING_MAX];
    event_header(e, n->handle, n->kind, 0, sizeof(uint64_t));
    memcpy(e->payload, &n->seq, sizeof(uint64_t));
    c->note_head = (c->note_head + 1) % SYS_SENDS_PENDING_MAX;
    c->note_count--;
    if (c->pending == 0) {
        bedrock_die("bug: a note for a cell with no send pending");
    }
    c->pending--;
    return 1;
}

/* The capabilities a taker refused (take_cap) of the message whose send
 * is offering it (op_msg_send): kept until the send has made a loan's
 * lender dormant and a narrowed move's hold (attachment_sent), with the
 * sender's table still holding what the message carries until then, and
 * released after them, as a drop would release them. One send at a time,
 * under Bedrock's lock. */
static struct {
    uint64_t       seq; /* the message its send offers; 0 for none */
    uint32_t       count;
    struct msg_cap caps[SYS_MSG_CAPS];
} refused_in_send;

/* A capability no taker will hold: its hold released, a loan returned. */
static void refuse_cap(const struct message* m, const struct msg_cap* sent) {
    if (m->seq != refused_in_send.seq) {
        cap_release(sent->object, sent->rights);
        loan_return(&sent->claim);
        return;
    }
    if (refused_in_send.count == SYS_MSG_CAPS) {
        bedrock_die("bug: more refused capabilities than one message carries");
    }
    refused_in_send.caps[refused_in_send.count++] = *sent;
}

/* A message's capability into c's table at its take: its handle. A Space
 * capability of a cell's message is paid for by c's share from now on, not
 * the sender's; with no room there it is released, as a drop would, and
 * the event says SYS_E_FULL in its place (cell/sys.h, SYS_EVENT_MESSAGE),
 * so that a cell at its share is refused what it was sent, and neither the
 * sender's share pays for it nor the receiver ends. */
static int64_t take_cap(struct cell* c, const struct message* m, const struct msg_cap* sent) {
    bool pays = m->payer != OBJECT_OWNER_BEDROCK && object_at(sent->object)->kind == SYS_OBJ_SPACE;
    if (pays) {
        share_repay(share_of(m->payer), 1);
        if (!share_room(cell_share(c), 1)) {
            refuse_cap(m, sent);
            return SYS_E_FULL;
        }
    }
    int64_t h = cap_enter(c, sent->object, sent->rights);
    if (h < 0) {
        bedrock_die("bug: capability slots counted free were not");
    }
    struct cap* k = &c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)];
    k->claim = sent->claim;
    if (pays) {
        cap_charge(cell_share(c), k);
    }
    return h;
}

/* One MSG_RECV with SYS_RECV_NOW. Only the syscall's first delivery pass
 * can use the requested slots, after outstanding credits have received. */
struct receive_poll {
    struct receiver* receiver;
    uint64_t         handle;
    uint32_t         remaining;
};

/* The oldest message the cell may take: its capabilities into the table
 * (no room for them ends the cell; no room in its share for a Space one
 * refuses that one, take_cap), a credit consumed where the cell
 * pulls, the send it completes told (Decision 4 of docs/mailbox.md 13:
 * taken means on the receiving cell's CQ). With none, CLOSED for an
 * endpoint the cell pulls from with a credit left, closed for receivers
 * and drained, its credits cleared (docs/mailbox.md 2). */
static int deliver_message(struct cell* c, struct sys_event* e, struct receive_poll* poll) {
    struct receiver* r;
    struct receiver* closed;
    struct message*  m = oldest_takeable(
        c, poll && poll->remaining ? poll->receiver : NULL, &r, &closed);
    if (m == NULL) {
        if (closed == NULL) {
            return 0;
        }
        event_header(e, closed->pull_handle, SYS_EVENT_CLOSED, 0, sizeof(uint64_t));
        memset(e->payload, 0, sizeof(uint64_t));
        closed->credit = 0;
        return 1;
    }
    if (cell_cap_reserve(c, m->ncaps) < 0) {
        cell_receiver_full(c);
        return 0;
    }
    /* The record of the endpoint the message is taken from, good to the
     * end: it goes with the cell's last slot for the endpoint, and nothing
     * here takes a slot from c, nor moves a record, a growth included; the
     * capabilities that enter below enter records of their own, and what
     * the take owes (queue_take) is delivered after this delivery, not
     * inside it (mailbox_deliver). The poll takes its turn after this
     * record's credits have received on their own handle. */
    bool        polled = poll && poll->remaining && poll->receiver == r && r->credit == 0;
    uint64_t    endpoint = polled ? poll->handle : r->pull_handle;
    struct cap* named = cap_lookup(&c->caps, endpoint, SYS_OBJ_CHANNEL);
    if (named == NULL || named->object != r->object || (named->rights & SYS_RIGHT_RECV) == 0) {
        bedrock_die("bug: a record's handle names no slot of the cell's with RECV on its endpoint");
    }
    event_header(e, endpoint, SYS_EVENT_MESSAGE, m->seq, (uint32_t)m->size);
    e->ncaps = m->ncaps;
    for (uint32_t i = 0; i < m->ncaps; i++) { /* Bound: SYS_MSG_CAPS */
        e->caps[i] = (uint64_t)take_cap(c, m, &m->caps[i]);
    }
    if (m->size != 0) {
        memcpy(e->payload, m->payload, m->size);
    }
    if (polled) {
        poll->remaining--;
    } else if (r->counted) {
        if (r->credit == 0) {
            bedrock_die("bug: a counted cell took a message without a credit");
        }
        r->credit--;
    }
    queue_take(r->object, c->index);
    return 1;
}

/* Appends the cell's events to its CQ while it has room (cell/sys.h,
 * "Protocol"): its own, then the notes it is owed, then messages, oldest
 * first, or a CLOSED for an endpoint it pulls from. The cell may be
 * running on another core (docs/m3.md 2): its cq_tail only grows, so one
 * read of it is a safe bound, and the barriers here pair with the
 * runtime's (cell/hcall.c). A cell that has ended gets nothing. */
static void deliver_one(struct cell* c, const struct queue* offered, struct receive_poll* poll) {
    if (c->state == CELL_DONE || c->state == CELL_FREE || c->stopping) {
        return; /* a cell about to end takes nothing more */
    }
    volatile struct sys_ring* ring = c->ring;
    uint32_t                  tail = ring->cq_tail;
    __asm__ volatile("dmb ishld" ::: "memory"); /* the cell's reads of what it released are done */
    if (c->cq_head - tail > SYS_CQ_ENTRIES) {
        cell_dead(c, "cell moved cq_tail past cq_head");
        return;
    }
    uint32_t first = offered ? offered->head : 0;
    /* Bound: room is at most SYS_CQ_ENTRIES. */
    for (uint32_t room = SYS_CQ_ENTRIES - (c->cq_head - tail); room > 0; room--) {
        struct sys_event* e = cq_entry(c);
        if (!deliver_own(c, e) && !deliver_note(c, e) && !deliver_message(c, e, poll)) {
            break;
        }
        c->cq_head++;
        if (offered && offered->head != first && offered->count) {
            /* Another taker has the next turn on this endpoint. Finish any
             * other events for this cell after all the offered messages. */
            if (room > 1)
                deliver_later(c);
            break;
        }
    }
    __asm__ volatile(
        "dmb ish" ::
            : "memory"); /* the entries are in memory before the head says so */
    ring->cq_head = c->cq_head;
}

/* One delivery runs at a time: a take completes a send and so owes
 * another cell a note, perhaps the cell being delivered to, so a delivery
 * asked for while one runs is noted and run after it, a loop, not
 * recursion. The cells asked for meanwhile wait in a queue through struct
 * cell, each in it once however often it is asked for, and are served in
 * the order they were first asked for: what a delivery costs is the cells
 * it reaches, not the cells there are. Bound: follow-up deliveries are
 * charged to messages taken and waiters removed. Even a ROOM on an empty
 * rendezvous consumes a waiter. No cell can add either under the lock.
 * Bedrock can add an EXITED owed to init for each take from its boot queue
 * (queue_take), at most one per cell. */
static uint32_t     deliver_depth;
static struct cell* deliver_first; /* the queue's oldest, NULL when it is empty */
static struct cell* deliver_last;  /* its newest, which the next one follows */

/* c joins the queue of the delivery that runs, unless it is in it. */
static void deliver_later(struct cell* c) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a delivery queued without the lock");
    }
    if (c->deliver_queued) {
        return;
    }
    c->deliver_queued = 1;
    c->deliver_next = NULL;
    if (deliver_last == NULL) {
        deliver_first = c;
    } else {
        deliver_last->deliver_next = c;
    }
    deliver_last = c;
}

/* k's events onto its CQ, then wake it if the CQ meets its WAIT condition. */
static void deliver_and_wake(struct cell* k) {
    if (deliver_depth != 0) {
        deliver_later(k); /* woken by the delivery running */
        return;
    }
    mailbox_deliver(k);
    cell_wake_if_waiting(k);
}

void cell_deliver(struct cell* c) {
    deliver_and_wake(c);
}

/* Offer the oldest message to receivers in [lo, hi], in cell index order.
 * A turn serves higher-priority events and older messages from any endpoint
 * before this one. A delivery can change the receiver list, so look up the
 * next record by index after it runs. */
static bool offer_cells(struct object* o, struct queue* q, uint64_t lo, uint32_t hi) {
    struct receiver* r = endpoint_receiver_from(o, lo);
    for (uint32_t turns = 0; r != NULL && r->cell <= hi; turns++) {
        if (turns == bedrock_cell_count) {
            bedrock_die("bug: an offer went on past the cells there are");
        }
        uint32_t     cell = r->cell;
        struct cell* k = bedrock_cell(cell);
        if (!taker(r, k)) {
            r = r->next;
            continue;
        }
        uint32_t first = q->head;
        deliver_one(k, q, NULL);
        cell_wake_if_waiting(k);
        if (q->head != first)
            return true;
        r = endpoint_receiver_from(o, (uint64_t)cell + 1);
    }
    return false;
}

/* A private one-message channel for this fault. The stopped cell owns the
 * only RECV. Its zero credits keep even an immediate reply off the CQ.
 * Teardown closes it with the rest of the cell's caps. */
int64_t mailbox_page_request(struct cell* c, const struct sys_slot* s) {
    if (s->flags || s->c || s->d || s->e || s->f || s->b % SYS_BLOCK_SIZE || !c->assets)
        return SYS_E_INVALID;
    int64_t bound = object_bound(c->assets - 1, s->a);
    if (bound < 0 || object_at((uint32_t)bound)->kind != SYS_OBJ_CHANNEL)
        return SYS_E_RIGHTS;
    uint32_t dest = object_at((uint32_t)bound)->peer;
    if (!object_at(dest)->receivers)
        return SYS_E_CLOSED;
    /* The privileged binder sponsors the reply channel: its far end may
     * stay with sys.fs after this reader's slot is available for reuse. */
    uint32_t owner = object_at((uint32_t)bound)->owner;
    if (object_queue(dest)->count >= object_at(dest)->depth)
        return SYS_ASSET_PAGE_FULL;
    if (cell_cap_reserve(c, 1) < 0)
        return SYS_E_FULL;
    uint32_t rx, tx;
    if (!object_create_channel(1, CHANNEL_TO_FIRST, owner, share_of(owner), &rx, &tx))
        return SYS_ASSET_PAGE_FULL;
    int64_t h = cell_cap_give(c, rx, SYS_RIGHT_RECV);
    if (h < 0)
        bedrock_die("bug: no slot for reserved pager reply");
    struct cap* k = cap_lookup(&c->caps, h, SYS_OBJ_CHANNEL);
    cap_receiver(&c->caps, k)->counted = 1;
    struct sys_asset_page page = { .offset = s->b };
    struct msg_cap        reply = { .object = tx, .rights = SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE };
    object_hold(tx, reply.rights);
    if (!queue_push(
            object_queue(dest), (const uint8_t*)&page, sizeof page, &reply, 1, UINT32_MAX, 0, 0))
        bedrock_die("bug: no reserved pager queue entry");
    c->page_reply = h;
    c->wait_until = bedrock_now_ns() + SYS_ASSET_PAGE_WAIT_NS;
    bedrock_cell_state_set(c, CELL_WAITING);
    cell_offer(dest);
    return 0;
}

/* The cell's own turn consumes the answer. Only a read-only Space can
 * cross here, with the same charge transfer as a normal message. Closing
 * an invalid answer releases every attachment still in the mailbox. */
void mailbox_page_finish(struct cell* c) {
    struct cap*     k = cap_lookup(&c->caps, c->page_reply, SYS_OBJ_CHANNEL);
    uint32_t        rx = k->object;
    struct message* m = queue_peek(object_queue(rx));
    int64_t         result = SYS_E_CLOSED;
    bool            waiting = bedrock_now_ns() < c->wait_until;
    if (m && waiting) {
        struct sys_asset_page_reply reply;
        result = SYS_E_INVALID;
        if (m->size == sizeof reply) {
            memcpy(&reply, m->payload, sizeof reply);
            if (reply.status && !reply.space.tag && !m->ncaps)
                result = -(int64_t)SYS_ASSET_PAGE_STATUS - reply.status;
            if (!reply.status && reply.space.tag == 1 && m->ncaps == 1
                && object_at(m->caps[0].object)->kind == SYS_OBJ_SPACE
                && (m->caps[0].rights & ~SYS_RIGHT_TRANSFER) == SYS_RIGHT_READ)
            {
                result = cell_cap_reserve(c, 1);
                if (result >= 0) {
                    result = take_cap(c, m, &m->caps[0]);
                    queue_take(rx, c->index);
                }
            }
        }
    } else if (waiting && object_at(object_at(rx)->peer)->senders) {
        bedrock_cell_state_set(c, CELL_WAITING);
        return;
    }
    k = cap_lookup(&c->caps, c->page_reply, SYS_OBJ_CHANNEL);
    c->page_reply = 0;
    c->wait_until = 0;
    cell_cap_close(c, k);
    mailbox_discard();
    struct sys_slot* slot = (void*)cell_ram_at(c, SYS_FAULT_SLOT_IPA);
    slot->result = result;
}

/* Choose a taker anew for each queued message. Only bedrock_queue_left can add
 * to this queue under us, at most one EXITED per cell slot. An unsuccessful
 * lap leaves the oldest message queued for a later credit or CQ release. */
static void offer(uint32_t e) {
    struct object* o = object_at(e);
    struct queue*  q = object_queue(e);
    if (o->recv_first) {
        struct cell* c = bedrock_cell(o->recv_first->cell);
        if (c->page_reply && o->recv_first->pull_handle == (uint64_t)c->page_reply
            && c->state == CELL_WAITING)
        {
            bedrock_cell_state_set(c, CELL_RUNNABLE);
            cell_wake(c);
        }
    }
    if (!q->count) {
        tell_if_closed(o); /* a last SEND drop with no messages to offer */
        return;
    }
    for (uint32_t n = 0; q->count; n++) {
        if (n > SYS_CHANNEL_DEPTH + bedrock_cell_count)
            bedrock_die("bug: more messages offered than queued and owed");
        uint32_t after = o->cursor;
        if (!offer_cells(o, q, (uint64_t)after + 1, UINT32_MAX) && !offer_cells(o, q, 0, after))
            break;
    }
}

/* Finish the offer before serving the cells it reached, so a sender's
 * completion cannot make it take the next offered message out of turn.
 * Resuming a port may queue its deferred EOF once (docs/m6.md 2). */
static void run_delivery(struct cell* c, uint32_t endpoint, struct receive_poll* poll) {
    if (!bedrock_locked() || deliver_depth || deliver_first || deliver_last)
        bedrock_die("bug: delivery outside the lock or another delivery still running");
    deliver_depth = 1;
    if (c != NULL)
        deliver_one(c, NULL, poll);
    do {
        if (endpoint != UINT32_MAX)
            offer(endpoint);
        while (deliver_first != NULL) {
            struct cell* k = deliver_first;
            deliver_first = k->deliver_next;
            if (deliver_first == NULL)
                deliver_last = NULL;
            k->deliver_next = NULL;
            k->deliver_queued = 0;
            deliver_one(k, NULL, NULL);
            cell_wake_if_waiting(k);
        }
        clipboard_resume();
        udp_resume();
        endpoint = port_resume();
    } while (endpoint != UINT32_MAX);
    deliver_depth = 0;
}

void mailbox_deliver(struct cell* c) {
    if (deliver_depth)
        deliver_later(c);
    else
        run_delivery(c, UINT32_MAX, NULL);
}

void cell_offer(uint32_t endpoint) {
    run_delivery(NULL, endpoint, NULL);
}

/* Validate e distinct attachments, already copied from the cell, before
 * moving any. MSG_SEND excludes its sending handle and every handle to the
 * destination endpoint. A different handle to the sending endpoint may
 * travel. A last RECV in its own queue would keep the direction open
 * (docs/mailbox.md 3). CELL_FORK and CELL_SPAWN have no sending handle. */
int64_t check_handles(
    struct cell*                 c,
    const struct sys_attachment* handles,
    uint64_t                     e,
    const struct cap*            ep,
    struct cap**                 sent,
    struct msg_cap*              caps) {
    if (e > SYS_MSG_CAPS) {
        return SYS_E_INVALID;
    }
    uint32_t loans = c->loans;
    for (uint64_t i = 0; i < e; i++) { /* Bound: SYS_MSG_CAPS */
        struct cap* k = cap_lookup(&c->caps, handles[i].handle, 0);
        if (k == NULL || k == ep || (ep != NULL && k->object == object_at(ep->object)->peer)) {
            return SYS_E_INVALID;
        }
        for (uint64_t j = 0; j < i; j++) {
            if (sent[j] == k) {
                return SYS_E_INVALID;
            }
        }
        if ((k->rights & SYS_RIGHT_TRANSFER) == 0) {
            return SYS_E_RIGHTS;
        }
        uint32_t rights = handles[i].rights == SYS_RIGHT_SAME ? k->rights : handles[i].rights;
        if ((rights & ~k->rights) != 0 || (rights & ~SYS_RIGHT_DELEGATE) == 0) {
            return SYS_E_RIGHTS;
        }
        uint32_t kind = object_at(k->object)->kind;
        if (kind == SYS_OBJ_SPACE && (k->rights & SYS_RIGHT_SNAPSHOT)) {
            if ((rights & ~SYS_RIGHT_DELEGATE) != SYS_RIGHT_SNAPSHOT)
                return SYS_E_RIGHTS;
        } else if (
            (kind == SYS_OBJ_MEMORY || kind == SYS_OBJ_SPACE || kind == SYS_OBJ_DISPLAY)
            && (rights & SYS_RIGHT_READ) == 0)
        {
            return SYS_E_RIGHTS; /* A writable mapping is necessarily readable. */
        }
        sent[i] = k;
        caps[i] = (struct msg_cap){ .object = k->object, .rights = rights };
        switch (handles[i].disposition) {
            case SYS_CAP_MOVE: break;
            case SYS_CAP_LEND:
                if (++loans > SYS_LOANS_MAX) {
                    return SYS_E_FULL;
                }
                caps[i].claim = (struct loan_claim){
                    .lender = c->index, .incarnation = c->incarnation, .handle = handles[i].handle
                };
                caps[i].rights &= ~SYS_RIGHT_DELEGATE;
                break;
            default: return SYS_E_INVALID;
        }
    }
    uint32_t cost = attachments_cost(sent, caps, e);
    if (cost != 0 && !share_room(cell_share(c), cost)) {
        return SYS_E_FULL;
    }
    return (int64_t)e;
}

uint32_t attachments_cost(struct cap* const* sent, const struct msg_cap* caps, uint64_t n) {
    uint32_t cost = 0;
    for (uint64_t i = 0; i < n; i++) { /* Bound: SYS_MSG_CAPS */
        if (object_at(caps[i].object)->kind == SYS_OBJ_SPACE
            && (caps[i].claim.handle != 0 || !sent[i]->charged))
        {
            cost++;
        }
    }
    return cost;
}

/* The e attachments at d in the cell's memory, which is untrusted: a copy,
 * then check_handles. */
int64_t read_handles(
    struct cell*      c,
    uint64_t          d,
    uint64_t          e,
    const struct cap* ep,
    struct cap**      sent,
    struct msg_cap*   caps) {
    if (e > SYS_MSG_CAPS || (d == 0) != (e == 0)) {
        return SYS_E_INVALID;
    }
    if (e == 0) {
        return 0;
    }
    if (!cell_in_ram(c, d, e * sizeof(struct sys_attachment))) {
        return SYS_E_BOUNDS;
    }
    struct sys_attachment handles[SYS_MSG_CAPS];
    memcpy(handles, cell_ram_at(c, d), e * sizeof(handles[0]));
    return check_handles(c, handles, e, ep, sent, caps);
}

/* Called under the same lock as delivery after the operation can no longer
 * fail. A loan reserves the original hold; a narrowed move replaces it. */
void attachment_sent(struct cell* c, struct cap* k, const struct msg_cap* sent) {
    if (sent->claim.handle != 0) {
        object_hold(k->object, sent->rights);
        cap_detach(c, k);
        k->dormant = true;
        c->loans++;
        if (object_at(k->object)->kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_RECV) != 0) {
            object_at(k->object)->dormant_receivers++;
        }
    } else {
        uint32_t object = k->object;
        uint32_t rights = k->rights;
        k->charged = false; /* its charge went with it (attachments_cost) */
        cap_leave(c, k);
        if (rights != sent->rights) {
            object_hold(object, sent->rights);
            cap_release(object, rights);
        }
    }
}

/* The handles leave after the offer, so that a refusal leaves them where
 * they were; a cell that took its own message just now was checked for
 * room with them still here (docs/mailbox.md 5). Then what a taker refused
 * during the offer is released (refused_in_send). */
static void send_done_with(
    struct cell* c, struct cap* const* sent, const struct msg_cap* caps, int64_t n) {
    if (refused_in_send.seq != 0) {
        bedrock_die("bug: a send done with while its message is still offered");
    }
    for (int64_t i = 0; i < n; i++) { /* Bound: SYS_MSG_CAPS */
        attachment_sent(c, sent[i], &caps[i]);
    }
    for (uint32_t i = 0; i < refused_in_send.count; i++) { /* Bound: SYS_MSG_CAPS */
        cap_release(refused_in_send.caps[i].object, refused_in_send.caps[i].rights);
        loan_return(&refused_in_send.caps[i].claim);
    }
    refused_in_send.count = 0;
}

/* The message m, just queued, offered to the peer endpoint's takers: its
 * Space capabilities paid for by c's share while they travel, before the
 * offer, which may move each to its taker's (bedrock/cap.h, struct message,
 * payer), and what a taker refuses of it kept for send_done_with
 * (refused_in_send). The objects paid, for a send refused after all. */
static uint32_t offer_paid(
    struct cell*          c,
    struct message*       m,
    struct cap* const*    sent,
    const struct msg_cap* caps,
    int64_t               n,
    uint32_t              peer) {
    if (refused_in_send.seq != 0 || refused_in_send.count != 0) {
        bedrock_die("bug: a send offered while another's refusals were kept");
    }
    uint32_t cost = attachments_cost(sent, caps, (uint64_t)n);
    share_pay(cell_share(c), cost); /* read_handles found the room */
    m->payer = c->charged;
    refused_in_send.seq = m->seq;
    cell_offer(peer);
    refused_in_send.seq = 0;
    return cost;
}

/* The ordinary send retains its sequence even if the handle moves.
 * Deferred IF_SENT applies only to irrevocable submissions: the next
 * receive of a pending ordinary sender must wait for its actual result. */
static int64_t track_offer(struct cell* c, uint32_t peer, struct message* m) {
    for (uint32_t i = 0; i < SYS_SENDS_PENDING_MAX; i++) {
        if (!c->offers[i]) {
            c->offers[i] = peer + 1;
            m->offer = (uint16_t)(i + 1);
            c->send_waits = NULL;
            return (int64_t)m->seq;
        }
    }
    bedrock_die("bug: more offers than pending slots");
}

/* Under bedrock_lock a pending message is either still outside the
 * buffer, or its completion has already retired the offer. Do not touch
 * a completion in flight or match by a possibly reused handle. */
int64_t op_msg_withdraw(struct cell* c, const struct sys_slot* s) {
    if (s->a == 0 || s->a > INT64_MAX || (s->b | s->c | s->d | s->e | s->f))
        return SYS_E_INVALID;
    for (uint32_t i = 0; i < SYS_SENDS_PENDING_MAX; i++) {
        if (!c->offers[i])
            continue;
        uint32_t      peer = c->offers[i] - 1;
        struct queue* q = object_queue(peer);
        for (uint32_t j = 0; j < q->count; j++) { /* Bound: SYS_CHANNEL_DEPTH */
            struct message* m = queue_at(q, j);
            if (m->seq != s->a || m->offer != i + 1 || m->sender != c->index
                || m->sender_incarnation != c->incarnation)
                continue;
            if (!m->pending || !c->pending)
                bedrock_die("bug: withdrawing a completed send");
            c->offers[i] = 0;
            c->pending--;
            /* Releasing a last writer or returning a loan can start delivery.
             * Remove the record first. Only its attachments survive the pop. */
            uint32_t       payer = m->payer, ncaps = m->ncaps;
            struct msg_cap caps[SYS_MSG_CAPS];
            memcpy(caps, m->caps, ncaps * sizeof *caps);
            queue_withdraw(q, j);
            if (clipboard_peer(peer)) {
                clipboard_withdraw();
            } else {
                if (q->room_slot)
                    cell_tell_room(peer);
                bedrock_queue_left(peer);
                cell_offer(peer);
            }
            discard_caps(payer, caps, ncaps);
            mailbox_discard();
            mailbox_deliver(c); /* a shared retry may now have a slot */
            return 1;
        }
    }
    return 0;
}

/* MSG_SEND (docs/mailbox.md 3, 5): the payload at b (c bytes) and the e
 * handles at d queue at the peer endpoint and go to its takers; then each
 * handle leaves this cell's table, so that a refused send moves nothing.
 * The result says whether the send completed at once or is pending:
 * Decision 3 of docs/mailbox.md 13, at once when taken during the send or
 * into the buffer, pending until its message enters the buffer; and
 * Decision 14, a refusal for lack of space or a taker can ask for
 * a ROOM event (waiter_add). */
int64_t op_msg_send(struct cell* c, const struct sys_slot* s) {
    const uint32_t flags = SYS_MSG_NOW | SYS_MSG_ROOM;
    bool           offer = s->flags == (SYS_MSG_ROOM | SYS_MSG_OFFER);
    if (s->f != 0 || (!offer && (s->flags & ~flags) != 0)) {
        return SYS_E_INVALID;
    }
    struct cap* ep = cap_lookup(&c->caps, s->a, SYS_OBJ_CHANNEL);
    if (ep == NULL) {
        return SYS_E_INVALID;
    }
    if ((ep->rights & SYS_RIGHT_SEND) == 0) {
        return SYS_E_RIGHTS;
    }
    if (s->c > SYS_MSG_MAX) {
        return SYS_E_INVALID;
    }
    if (s->c == 0 ? s->b != 0 : !cell_in_ram(c, s->b, s->c)) {
        return s->c == 0 ? SYS_E_INVALID : SYS_E_BOUNDS;
    }
    struct cap*    sent[SYS_MSG_CAPS];
    struct msg_cap caps[SYS_MSG_CAPS];
    int64_t        n = read_handles(c, s->d, s->e, ep, sent, caps);
    if (n < 0) {
        return n;
    }
    uint32_t       peer = object_at(ep->object)->peer;
    const uint8_t* payload = s->c == 0 ? NULL : cell_ram_at(c, s->b);
    /* A port's end: the bytes go to the Mac (docs/m6.md 2). */
    if (clipboard_peer(peer)) {
        int64_t r = n == 0 ? clipboard_send(c, s, peer, payload) : SYS_E_INVALID;
        return offer && r > 0 ? track_offer(c, peer, c->send_waits) : r;
    }
    if (udp_peer(peer)) {
        return n == 0 ? udp_send(payload, s->c) : SYS_E_INVALID;
    }
    uint32_t port = port_of_endpoint(peer);
    if (port != PORT_COUNT) {
        if (n != 0 || s->c == 0) {
            return SYS_E_INVALID; /* a capability cannot cross; an empty message says nothing */
        }
        int64_t result = port_send(port, payload, s->c);
        if (result == SYS_E_FULL && (s->flags & SYS_MSG_ROOM))
            return waiter_add(c, ep, object_queue(peer), s->flags == flags);
        return result;
    }
    struct object* o = object_at(peer);
    if (o->receivers == 0) {
        return SYS_E_CLOSED; /* nobody could ever take it (docs/mailbox.md 2) */
    }
    struct queue*   q = object_queue(peer);
    struct message* m = queue_push(
        q, payload, s->c, caps, (uint32_t)n, c->index, c->incarnation, s->a);
    if (m == NULL) {
        return (s->flags & SYS_MSG_ROOM) ? waiter_add(c, ep, q, s->flags == flags) : SYS_E_FULL;
    }
    uint64_t seq = m->seq;
    uint32_t cost = offer_paid(c, m, sent, caps, n, peer);
    int64_t  result = 0;
    if (q->count != 0 && queue_at(q, q->count - 1)->seq == seq && q->count - 1 >= o->depth) {
        /* Still queued, past the buffer: pending, unless the sender asked
         * for now or has too many pending already, in which case the
         * message leaves the tail and the handles stay where they are. */
        if ((s->flags & SYS_MSG_NOW) != 0 || c->pending == SYS_SENDS_PENDING_MAX) {
            if (refused_in_send.count != 0) {
                bedrock_die("bug: a message still queued had a take refused");
            }
            queue_pop_last(q);
            share_repay(cell_share(c), cost);
            return s->flags == flags ? waiter_add(c, ep, q, true) : SYS_E_FULL;
        }
        m->pending = 1;
        c->pending++;
        c->send_waits = m;
        result = offer ? track_offer(c, peer, m) : (int64_t)seq;
    }
    send_done_with(c, sent, caps, n);
    mailbox_discard();
    return result;
}

/* MSG_RECV (docs/mailbox.md 4): b credits on the endpoint a, the cell
 * counted there from now (Decision 5 of docs/mailbox.md 13: standing by
 * default, counted by opt-in, for good); with SYS_RECV_CANCEL and b = 0,
 * its credits cleared. What the credits let it take is delivered now, so
 * that a WAIT in the same doorbell finds it. With SYS_RECV_IF_SENT, the
 * pull follows the latest MSG_SEND of this doorbell that no such MSG_RECV
 * followed yet: made now if the send has completed,
 * left on its message if it is pending, to be made
 * when the send completes (note_push), and nothing if it was refused or
 * there is none, once the slot is found well formed, b = 1. */
int64_t op_msg_recv(struct cell* c, const struct sys_slot* s) {
    if ((s->c | s->d | s->e | s->f) != 0
        || (s->flags != 0 && s->flags != SYS_RECV_CANCEL && s->flags != SYS_RECV_IF_SENT
            && s->flags != SYS_RECV_COUNTED && s->flags != SYS_RECV_NOW))
    {
        return SYS_E_INVALID;
    }
    struct cap* ep = cap_lookup(&c->caps, s->a, SYS_OBJ_CHANNEL);
    if (ep == NULL) {
        return SYS_E_INVALID;
    }
    if ((ep->rights & SYS_RIGHT_RECV) == 0) {
        return SYS_E_RIGHTS;
    }
    const struct object* o = object_at(ep->object);
    struct receiver*     r = cap_receiver(&c->caps, ep); /* the handle's slot's own: no search */
    if (s->flags == SYS_RECV_CANCEL && s->b != 0) {
        if (s->b > SYS_CQ_ENTRIES)
            return SYS_E_INVALID;
        if (r->pull_handle != s->a)
            return 0;
        uint8_t remove = r->credit < s->b ? r->credit : (uint8_t)s->b;
        r->credit -= remove;
        return remove;
    }
    if (s->flags == SYS_RECV_COUNTED || s->flags == SYS_RECV_CANCEL) {
        if (s->b != 0) {
            return SYS_E_INVALID;
        }
        r->counted = 1;
        if (s->flags == SYS_RECV_CANCEL) {
            r->credit = 0;
            r->pull_handle = s->a;
            return 0;
        }
        /* give_port sends the cell side once. receivers includes RECV in
         * other cells, in transit and held by a dormant lender. A sole
         * nondelegable handle cannot acquire an alias while held. Require
         * zero credit too: an earlier slot may have left its pull here. */
        ep->scoped_pull = true;
        bool sole = !(ep->rights & SYS_RIGHT_DELEGATE) && o->receivers == 1 && !o->dormant_receivers
                 && !r->credit && port_of_endpoint(o->peer) != PORT_COUNT;
        return ((int64_t)ep->receiver << 1) | sole;
    }
    if (s->b == 0 || s->b > SYS_CQ_ENTRIES) {
        return SYS_E_INVALID;
    }
    if (s->flags == SYS_RECV_NOW) {
        struct receive_poll poll = { .receiver = r, .handle = s->a, .remaining = (uint32_t)s->b };
        r->counted = 1;
        run_delivery(c, UINT32_MAX, &poll);
        if (poll.remaining < s->b)
            return (int64_t)(s->b - poll.remaining);
        if (object_queue(r->object)->count == 0
            && object_at(object_at(r->object)->peer)->senders == 0)
            return SYS_E_CLOSED;
        return r->credit && r->pull_handle != s->a ? SYS_E_BUSY : 0;
    }
    if (r->credit + s->b > SYS_CQ_ENTRIES) {
        return SYS_E_INVALID; /* a cell cannot hold more events than its CQ */
    }
    if ((s->flags & SYS_RECV_IF_SENT) != 0) {
        if (s->b != 1) {
            return SYS_E_INVALID; /* a pending send's message holds one credit's pull */
        }
        struct message* m = c->send_waits;
        int             accepted = c->send_accepted;
        c->send_accepted = 0;
        c->send_waits = NULL;
        if (m != NULL) {
            if (!m->pending)
                bedrock_die("bug: deferred pull on a completed message");
            m->then_pull = s->a; /* its TAKEN or CLOSED makes the pull */
            m->then_object = ep->object;
            return 0;
        }
        if (!accepted) {
            return 0; /* nothing was sent, or the send was refused */
        }
    }
    /* Closed for receivers and drained at the pull: nothing will ever
     * come (docs/mailbox.md 2), so the credits become the CLOSED event
     * the delivery below puts on the CQ, which ends a WAIT a pushed pull
     * came with, and the op says so too (Decision 17 of docs/mailbox.md 13). */
    int closed = object_queue(ep->object)->count == 0 && object_at(o->peer)->senders == 0;
    r->counted = 1;
    r->credit += (uint8_t)s->b;
    r->pull_handle = s->a;
    mailbox_deliver(c);
    /* The record is the cell's still: it goes with the cell's last slot
     * for the endpoint, and only the cell's own ops and its end take a
     * slot of its table, neither of which a delivery runs. */
    return closed ? SYS_E_CLOSED : r->credit;
}

/* CELL_READY (cell/sys.h): the cell's start is done. A spawned cell's
 * holder is told (cell_tell). */
int64_t op_cell_ready(struct cell* c, const struct sys_slot* s) {
    if ((s->a | s->b | s->c | s->d | s->e | s->f) != 0 || c->ready) {
        return SYS_E_INVALID;
    }
    c->ready = true;
    if (c->cell_object != CELL_NO_OBJECT) {
        struct object* o = cell_object_of(c);
        o->ready = true;
        cell_tell(o);
    }
    return 0;
}

/* An ENDED already on a CQ belongs to that queue. Its result belongs
 * to the Cell, even in transit and after the child slot is reused. */
int64_t op_cell_take(struct cell* c, const struct sys_slot* s) {
    if (s->b | s->c | s->d | s->e | s->f)
        return SYS_E_INVALID;
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_CELL);
    if (!k)
        return SYS_E_INVALID;
    if (!(k->rights & SYS_RIGHT_WRITE))
        return SYS_E_RIGHTS;
    struct object* o = object_at(k->object);
    if (!o->ended)
        return SYS_E_AGAIN;
    if (o->taken)
        return SYS_E_CLOSED;
    o->taken = true;
    return o->code - SYS_EXIT_FAULTED;
}

int64_t cell_endpoint_enter(struct cell* c, const struct msg_cap* endpoint) {
    int64_t h = cap_enter(c, endpoint->object, endpoint->rights);
    if (h < 0) {
        bedrock_die("bug: no slot in a fresh table for a new cell's endpoint");
    }
    return h;
}

void cell_first_message(
    struct cell*          c,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps) {
    if (c->cq_head != 0 || size > SYS_MSG_MAX || ncaps > SYS_MSG_CAPS) {
        bedrock_die("bug: a first message that is not first, or past the limits");
    }
    struct sys_event* e = cq_entry(c);
    event_header(e, 0, SYS_EVENT_MESSAGE, message_seq_next(), (uint32_t)size);
    e->ncaps = ncaps;
    for (uint32_t i = 0; i < ncaps; i++) { /* Bound: SYS_MSG_CAPS */
        int64_t h = cap_enter(c, caps[i].object, caps[i].rights);
        if (h < 0) {
            bedrock_die("bug: a fresh table with no room for a first message's capabilities");
        }
        struct cap* k = &c->caps.slots[SYS_HANDLE_INDEX((uint64_t)h)];
        k->claim = caps[i].claim;
        /* A child's Space is prepaid on the common share. Independent
         * roots cannot receive Spaces through their first message. */
        uint32_t kind = object_at(caps[i].object)->kind;
        k->charged = kind == SYS_OBJ_SPACE;
        if (kind == SYS_OBJ_CHANNEL) {
            uint32_t ends = caps[i].rights & (SYS_RIGHT_SEND | SYS_RIGHT_RECV);
            if (ends == SYS_RIGHT_SEND)
                kind = SYS_ENTRY_WRITER;
            else if (ends == SYS_RIGHT_RECV)
                kind = SYS_ENTRY_READER;
            else if (ends == (SYS_RIGHT_SEND | SYS_RIGHT_RECV))
                kind = SYS_ENTRY_DUPLEX;
        }
        e->entry_kinds |= kind << (4 * i);
        e->caps[i] = (uint64_t)h;
    }
    if (size != 0) {
        memcpy(e->payload, payload, size);
    }
    c->cq_head = 1; /* before the cell runs: no barrier to pair with yet */
    c->ring->cq_head = 1;
}

void cell_committed(struct cell* c, uint64_t generation) {
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
        return;
    }
    c->committed_pending = generation;
    deliver_and_wake(c);
}

/* The REVISION pending for the slot k, if one is, leaves the list: the
 * handle is leaving the cell, and an event naming it would name nothing.
 * What keeps the list within a cell's live handles. Bound: the list, at
 * most the slots the table made. */
static void revision_forget(struct cell* c, struct cap* k) {
    if (k->revision == 0) {
        return;
    }
    uint32_t index = (uint32_t)(k - c->caps.slots);
    uint32_t before = 0;
    uint32_t i = c->revision_first;
    for (uint32_t n = 0; i != index; n++) {
        if (i == 0 || n == c->caps.top) {
            bedrock_die("bug: a slot's REVISION waits on no list of its cell's");
        }
        before = i;
        i = revision_slot(c, i)->revision_next;
    }
    if (before == 0) {
        c->revision_first = k->revision_next;
    } else {
        revision_slot(c, before)->revision_next = k->revision_next;
    }
    if (c->revision_last == index) {
        c->revision_last = before;
    }
    k->revision = 0;
    k->revision_next = 0;
}

int cell_revision(struct cell* c, uint32_t slot, uint64_t generation) {
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
        return 0;
    }
    struct cap* k = &c->caps.slots[slot];
    if (slot == 0 || slot >= c->caps.top || generation == 0 || k->generation == 0
        || object_at(k->object)->kind != SYS_OBJ_SPACE)
    {
        bedrock_die(
            "bug: a REVISION for a slot that is no Space capability's, or of no generation");
    }
    if (k->revision == generation) {
        return 0; /* noted for another window of the handle's */
    }
    if (k->revision == 0) { /* at the end of the list */
        k->revision_next = 0;
        if (c->revision_last == 0) {
            c->revision_first = slot;
        } else {
            revision_slot(c, c->revision_last)->revision_next = slot;
        }
        c->revision_last = slot;
    }
    k->revision = generation; /* one event, the newest revision */
    return 1;
}

void cell_input(struct cell* c, const struct sys_input* r) {
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
        return;
    }
    if (r->kind == SYS_INPUT_MOVE) {
        c->input_move = *r;
        c->input_move_pending = 1;
    } else {
        if (c->input_head - c->input_tail == SYS_INPUT_QUEUE) {
            c->input_tail++; /* the oldest goes: the holder is too slow */
            c->input_dropped++;
        }
        c->input_queue[c->input_head % SYS_INPUT_QUEUE] = *r;
        c->input_head++;
    }
    deliver_and_wake(c);
}

uint64_t cell_input_dropped(const struct cell* c) {
    return c->input_dropped;
}

void cell_frame(struct cell* c, uint64_t frame, uint64_t when_ns) {
    if (c->state == CELL_DONE || c->state == CELL_FREE) {
        return;
    }
    c->frame_pending = frame;
    c->frame_pending_ns = when_ns;
    deliver_and_wake(c);
}

void cell_notify_ended(struct cell* c, int64_t code) {
    if (c->cell_object != CELL_NO_OBJECT) { /* its spawner's handle, wherever it is now */
        struct object* o = cell_object_of(c);
        o->ended = true;
        o->code = code;
        cell_tell(o);
    }
}

void cell_caps_end(struct cell* c) {
    /* A cell's end is a cold place for a check of the lists of the
     * endpoints it takes from: once an endpoint, by the cell's records,
     * whatever number of its slots name each. Bound: the records made. */
    uint32_t checked = 0;
    for (struct receiver* r = cap_records_first(&c->caps); r != NULL;
         r = cap_records_next(&c->caps, r))
    {
        if (checked++ == c->caps.top - 1 + CAP_AHEAD_MAX) {
            bedrock_die("bug: a cell's records in use are more than its table made");
        }
        endpoint_check(r->object);
    }
    for (uint32_t i = 1; i < c->caps.top; i++) { /* Bound: the slots the table made */
        struct cap* k = &c->caps.slots[i];
        if (k->generation == 0) {
            continue;
        }
        cell_cap_close(c, k);
    }
    /* No record of the cell's is in an endpoint's list from here. Before
     * the discards below, which free an endpoint nothing holds any more:
     * a record names its endpoint by index, and one the cell was counted
     * ahead by has no slot to keep the entry. Today the only such record
     * is init's of a port's end, whose pair stays for the run, since Bedrock
     * never drops its own end (bedrock/main.c, give_port): so the order is a
     * precaution today, and endpoint_pair_free checks what it is for. */
    cap_table_release(c);
    if (c->assets)
        cap_release(c->assets - 1, SYS_RIGHT_READ);
    cap_release(
        c->binary_object, SYS_RIGHT_READ); /* Bedrock's own, taken where the cell was made */
    untakeable_discard();
    mailbox_discard();
    untakeable_check();
    display_unmap(c); /* none left: the last Display capability's leave unmapped them */
}
