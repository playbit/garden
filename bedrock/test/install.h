/* The reservation and mailbox trials use the same CAP_CLONE paths. */
_Noreturn void bedrock_die(const char* msg) {
    print_str(BEDROCK_STDERR, msg);
    finish("\n");
}

int bedrock_locked(void) {
    return 1; /* one thread owns all fixture state */
}

/* No VM or ring. A busy cell cannot offer a stack for eviction. */
int64_t task_unmap(int pidfd, uint64_t va, uint64_t size) {
    (void)pidfd;
    (void)va;
    (void)size;
    finish("unexpected stack eviction\n");
}

/* These hooks are reachable from mailbox.c for device holders. The
 * isolated fixtures have no devices, scheduler or running tasks. */
struct cell *bedrock_display_holder, *bedrock_input_holder, *bedrock_init_cell;
void         bedrock_thread_policy(struct cell* c) {
    (void)c;
    finish("unexpected thread policy\n");
}
uint64_t bedrock_thread(void) {
    finish("unexpected thread query\n");
}
void vm_kick(struct vm* vm) {
    (void)vm;
    finish("unexpected VM kick\n");
}
void input_holder_gone(const struct cell* c) {
    (void)c;
    finish("unexpected input handoff\n");
}

enum action {
    READY = 0,
    ASK_SHARE = 1,
    ASK_ROOM = 2,
    GROW = 3,
    INDEX_FULL = -1,
    SHARE_FULL = -2,
    ROOM_FULL = -3,
};
extern int64_t g_clone_reserve(uint32_t free, uint32_t top, int64_t share, int64_t room);

/* The share check can reclaim aliases and a room probe can recount.
 * Ask only on demand. Each answer is obtained at most once. */
static int64_t shell_reserve(struct cell* c) {
    struct cap_table* t = &c->caps;
    int64_t           action = g_clone_reserve(t->free, t->top, -1, -1);
    if (action == READY && t->free)
        return 0;
    if (action == INDEX_FULL) {
        cap_tables.index++;
        return SYS_E_FULL;
    }
    if (action != ASK_SHARE)
        finish("invalid reservation action\n");
    struct share* share = cell_share(c);
    bool          fits = cell_share_fits(share, share_limit(share), CAP_STEP_BYTES);
    action = g_clone_reserve(t->free, t->top, fits, -1);
    if (action == SHARE_FULL) {
        cap_tables.share++;
        return SYS_E_FULL;
    }
    if (!fits || action != ASK_ROOM)
        finish("invalid share action\n");
    int room = room_has(CAP_STEP_BYTES, ROOM_TABLE);
    action = g_clone_reserve(t->free, t->top, fits, room);
    if (action == ROOM_FULL) {
        cap_tables.room++;
        return SYS_E_FULL;
    }
    if (!room || action != GROW || cap_table_grow(t) != 0 || !t->free)
        finish("invalid growth action\n");
    share_add(share, SHARE_CAP_BYTES, CAP_STEP_BYTES);
    if (t->top > cap_tables.top)
        cap_tables.top = t->top;
    return 0;
}

static int64_t shell_attempt(struct cell* c, const struct sys_slot* s, struct grant* out) {
    struct grant g;
    int64_t      r = shell_check(&c->caps, s, &g);
    if (!r)
        r = shell_reserve(c);
    if (!r)
        *out = g;
    return r;
}

enum { ASK_BUDGET = 1, ASK_RECLAIM = 2 };
extern int64_t g_clone_admit(uint32_t kind, uint64_t cost, uint64_t left, uint64_t stack_pages);

static int64_t shell_admit(struct cell* c, const struct sys_slot* s, struct grant* out) {
    struct grant g;
    int64_t      r = shell_attempt(c, s, &g);
    if (r)
        return r;
    r = g_clone_admit(g.kind, 0, 0, 0);
    if (r == ASK_BUDGET) {
        struct share* share = cell_share(c);
        r = g_clone_admit(g.kind, objects_charge(1), share_chain_left(share), share->stack_pages);
        /* Only the shell can reclaim idle aliases. Let the ordinary
         * share check decide whether reclamation can make enough room. */
        if (r == ASK_RECLAIM)
            r = share_room(share, 1) ? 0 : SYS_E_FULL;
        if (r == SYS_E_FULL)
            return r;
    }
    if (r != 0)
        finish("invalid admission action\n");
    *out = g;
    return 0;
}

/* An admitted clone gets a private copy of the fields G can change.
 * No pointer to a table, object or share crosses the call. The shell
 * publishes only a complete result, under the same lock as admission. */
struct install {
    uint64_t generation, handle;
    uint32_t free, first, link, kind;
    uint32_t holds, snapshots, senders, receivers;
    uint32_t objects, charged, object, rights;
};
_Static_assert(sizeof(struct install) == 64, "clone_install.g Install");
extern void g_clone_install(struct install* x, uint32_t object, uint32_t rights);

/* dispatch checks flags before calling the production operation. */
static int64_t c_install(struct cell* c, const struct sys_slot* s, struct grant* unused) {
    (void)unused;
    if (s->flags)
        return SYS_E_INVALID;
    int64_t h = op_cap_clone(c, s);
    if (!h)
        finish("missing clone handle\n");
    return h;
}

static int64_t shell_install(struct cell* c, const struct sys_slot* s, struct grant* g) {
    int64_t r = shell_admit(c, s, g);
    if (r)
        return r;
    struct cap_table* t = &c->caps;
    uint32_t          i = t->free_first;
    if (!i || i >= t->top)
        finish("missing reserved head\n");
    struct cap* k = &t->slots[i];
    if (k->generation || k->charged || k->object >= t->top)
        finish("bad reserved slot\n");
    struct share*  payer = cell_share(c);
    struct object* o = object_at(g->source->object);
    struct install x = {
        .generation = t->next_generation,
        .free = t->free,
        .first = i,
        .link = k->object,
        .kind = g->kind,
        .holds = o->holds,
        .snapshots = o->snapshot_holds,
        .senders = o->senders,
        .receivers = o->receivers,
        .objects = payer->objects,
    };
    g_clone_install(&x, g->source->object, g->rights);
    if (!x.handle || x.handle > INT64_MAX || SYS_HANDLE_INDEX(x.handle) != i
        || SYS_HANDLE_GENERATION(x.handle) != t->next_generation || x.first != k->object
        || x.object != g->source->object || x.rights != g->rights
        || x.charged != (g->kind == SYS_OBJ_SPACE))
        finish("invalid clone installation\n");
    t->free_first = x.first;
    t->free = x.free;
    t->next_generation = x.generation;
    *k = (struct cap){
        .generation = SYS_HANDLE_GENERATION(x.handle),
        .object = x.object,
        .rights = x.rights,
        .charged = x.charged != 0
    };
    endpoint_enter(t, k, c->index);
    holder_enter(c, k->object, k->rights);
    cell_holder_enter(c, k->object, (int64_t)x.handle);
    o->holds = x.holds;
    o->snapshot_holds = x.snapshots;
    o->senders = x.senders;
    o->receivers = x.receivers;
    if (x.charged) {
        payer->objects = x.objects;
        chain_add(payer->parent, objects_charge(1));
    }
    return (int64_t)x.handle;
}
