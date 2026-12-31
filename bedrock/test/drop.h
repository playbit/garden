/* CAP_DROP from reserved lookup through object_release. These slots
 * have no mappings, pending events, borrower claims or return notices.
 * Save the object index before its slot becomes a free-list link. */
static __attribute__((noinline)) void drop_detach(struct cell* c, struct cap* k) {
    struct object* o = object_at(k->object);
    if ((o->kind != SYS_OBJ_SPACE && o->kind != SYS_OBJ_MEMORY && o->kind != SYS_OBJ_CHANNEL)
        || k->mapped_ipa || k->unmapped || k->room || k->claim.handle || c->returned_count)
        finish("drop outside fixture\n");
    if (k->dormant) {
        if (!c->loans || k->receiver)
            finish("bad dormant slot\n");
        c->loans--;
        if (o->kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_RECV)) {
            if (!o->dormant_receivers)
                finish("missing dormant receiver\n");
            o->dormant_receivers--;
        }
    } else {
        endpoint_leave(&c->caps, k);
        if (k->receiver)
            finish("receiver still attached\n");
    }
}

static inline __attribute__((always_inline)) int64_t
c_retire(struct cell* c, const struct sys_slot* s, uint32_t* released, uint32_t* closed) {
    if (s->flags || (s->b | s->c | s->d | s->e | s->f))
        return SYS_E_INVALID;
    struct cap* k = cap_lookup_reserved(&c->caps, s->a);
    if (!k)
        return SYS_E_INVALID;
    uint32_t object = k->object, rights = k->rights;
    drop_detach(c, k);
    cap_uncharge(cell_share(c), k);
    cap_drop(&c->caps, k);
    *released = object;
    *closed = object_release(object, rights);
    return 0;
}

struct drop {
    uint64_t generation, retired;
    uint32_t free, first, link, kind;
    uint32_t holds, snapshots, senders, receivers;
    uint32_t objects, charged, writers, closed;
};
_Static_assert(sizeof(struct drop) == 64, "cap_drop.g Drop");
extern void g_cap_drop(struct drop* x, uint32_t index, uint32_t rights, uint32_t queues);

static inline __attribute__((always_inline)) int64_t
shell_retire(struct cell* c, const struct sys_slot* s, uint32_t* released, uint32_t* closed) {
    if (s->flags || (s->b | s->c | s->d | s->e | s->f))
        return SYS_E_INVALID;
    struct cap_table* t = &c->caps;
    uint64_t          index = g_lookup_index(s->a, t->top);
    if (!index)
        return SYS_E_INVALID;
    if (index >= t->top || index != SYS_HANDLE_INDEX(s->a))
        finish("invalid drop index\n");
    struct cap* k = &t->slots[index];
    /* Like op_cap_drop, accept the reservation even while dormant. */
    int64_t match = g_lookup_match(SYS_HANDLE_GENERATION(s->a), k->generation, 0, 0, 0);
    if (!match)
        return SYS_E_INVALID;
    if (match != 1 || k->generation != SYS_HANDLE_GENERATION(s->a))
        finish("invalid drop match\n");
    struct share*  payer = cell_share(c);
    struct object* o = object_at(k->object);
    struct drop    x = {
        .generation = k->generation,
        .free = t->free,
        .first = t->free_first,
        .kind = o->kind,
        .holds = o->holds,
        .snapshots = o->snapshot_holds,
        .senders = o->senders,
        .receivers = o->receivers,
        .objects = payer->objects,
        .charged = k->charged,
        .writers = o->writers,
    };
    g_cap_drop(&x, (uint32_t)index, k->rights, payer->queues);
    if (!x.retired || x.retired != k->generation || x.generation || x.charged || x.first != index
        || x.link != t->free_first || x.free != t->free + 1)
        finish("incomplete drop\n");
    drop_detach(c, k);
    if (k->charged) {
        payer->objects = x.objects;
        chain_sub(payer->parent, objects_charge(1));
        share_unhang_empty(payer);
    }
    *released = k->object;
    __builtin_memset(k, 0, sizeof *k);
    k->object = x.link;
    t->free_first = x.first;
    t->free = x.free;
    o->holds = x.holds;
    o->snapshot_holds = x.snapshots;
    o->writers = x.writers;
    o->senders = x.senders;
    o->receivers = x.receivers;
    *closed = x.closed;
    return 0;
}
