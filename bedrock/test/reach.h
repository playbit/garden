/* Both isolated trials supply ROWS and RECORDS for their private tables. */
enum { ROOTS, WALK, SWEEP };
enum { NEXT = 1, MARK, REPORT, REACH_DONE };
struct reach {
    uint64_t remaining, action;
    uint32_t top, phase, row, found;
    uint32_t lost, message, grant, queued;
    uint32_t ncaps, kind, seen, rights;
    uint32_t receivers, dormant, listed, discarded;
};
_Static_assert(
    sizeof(struct reach) == 80 && SYS_CHANNEL_DEPTH == 16 && SYS_MSG_CAPS == 8
        && SYS_RIGHT_RECV == 8 && SYS_OBJ_CHANNEL == 2,
    "mailbox_reach.g");
extern void g_mailbox_reach(struct reach*);

/* For WALK, the cursor indexes the growing discovery list. Read at
 * most one message and one grant, in FIFO and then attachment order.
 * The end of a list, queue or message has no target (object_top). */
static bool target(struct reach* x, uint32_t* index) {
    *index = object_top;
    if (x->row >= object_top)
        return x->row == object_top;
    if (x->phase != WALK) {
        *index = x->row;
    } else {
        if (x->row >= x->found)
            return x->row == x->found;
        uint32_t e = reach_list[x->row];
        if (e >= object_top || objects[e].kind != SYS_OBJ_CHANNEL)
            return false;
        const struct queue* q = &objects[e].queue;
        x->queued = q->count;
        if (x->message >= q->count || q->count > SYS_CHANNEL_DEPTH)
            return true;
        if (!q->reserved || q->head >= SYS_CHANNEL_DEPTH)
            return false;
        uint32_t id = q->records[(q->head + x->message) % SYS_CHANNEL_DEPTH];
        if (id >= io_top || id >= RECORDS || !(io_used[id / 64] & (UINT64_C(1) << (id % 64))))
            return false;
        const struct message* m = &messages[id];
        x->ncaps = m->ncaps;
        if (x->grant >= m->ncaps || m->ncaps > SYS_MSG_CAPS)
            return true;
        const struct msg_cap* k = &m->caps[x->grant];
        if (k->object >= object_top)
            return false;
        *index = k->object;
        x->rights = k->rights;
    }
    const struct object* o = &objects[*index];
    x->kind = o->kind;
    x->seen = reached[*index];
    x->receivers = o->receivers;
    x->dormant = o->dormant_receivers;
    x->listed = o->recv_first != NULL;
    x->discarded = o->discarded;
    return true;
}

/* Scratch lists are valid only on success. Two scans and at most
 * one queue per row, a turn per attachment and one per list end. */
static __attribute__((noinline)) uint32_t shell_reach(uint32_t* out) {
    locked();
    if (object_top > ROWS || object_top > object_made)
        return UINT32_MAX;
    memset(reached, 0, object_top * sizeof reached[0]);
    const uint64_t limit = 3 + (uint64_t)object_top * (3 + SYS_CHANNEL_DEPTH * (1 + SYS_MSG_CAPS));
    struct reach   x = { .remaining = limit, .top = object_top, .phase = ROOTS };
    for (uint64_t i = 0; i < limit; i++) {
        uint32_t index;
        if (!target(&x, &index))
            return UINT32_MAX;
        x.action = 0;
        g_mailbox_reach(&x);
        if (x.action == NEXT)
            continue;
        if (x.action == REACH_DONE) {
            if (x.phase != SWEEP || x.row != object_top || x.lost > object_top)
                return UINT32_MAX;
            reach_count = x.found;
            return x.lost;
        }
        if (index >= object_top)
            return UINT32_MAX;
        if (x.action == MARK && x.found && x.found <= object_top) {
            reached[index] = 1;
            reach_list[x.found - 1] = index;
        } else if (x.action == REPORT && x.lost && x.lost <= object_top) {
            out[x.lost - 1] = index;
        } else {
            return UINT32_MAX;
        }
    }
    return UINT32_MAX;
}
