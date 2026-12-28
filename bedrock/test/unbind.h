/* Shared unbinding pass. Each fixture supplies its effect recorder
 * and the work that follows releasing a hold. */
enum { UNBIND_DONE = 1, DETACH, REFUND, READ, SEND };
static void binding_effect(uint32_t kind, uint32_t index, uint32_t value, uint32_t closed);
static bool release_hold(uint32_t index, uint32_t rights, bool native);

struct unbind {
    uint64_t phase, action;
    uint32_t work, bound, count, payer;
    uint32_t paid, queues, cursor, index;
    uint32_t made, holds, senders, nested;
};
_Static_assert(
    sizeof(struct unbind) == 64 && TABLES == 96 && OBJECTS == 60
        && OBJECT_OWNER_BEDROCK == UINT32_MAX && SYS_OBJ_MEMORY == 1 && SYS_OBJ_CHANNEL == 2
        && SYS_OBJ_SPACE == 3,
    "mailbox_unbind.g");
extern void g_mailbox_unbind(struct unbind*, uint32_t);

static __attribute__((noinline)) int64_t c_unbind(void) {
    while (state.unbound) {
        uint32_t bound = state.pending[--state.unbound];
        uint32_t payer;
        uint32_t count = object_unbind(bound, state.copy, &payer);
        binding_effect(DETACH, bound, count, 0);
        if (payer != OBJECT_OWNER_BEDROCK) {
            if (payer >= PAYERS)
                finish("bad fixture payer\n");
            share_repay(&state.payer[payer], count);
            binding_effect(REFUND, payer, count, 0);
        }
        for (uint32_t i = 0; i < count; i++)
            if (!release_hold(state.copy[i], bound_rights(state.copy[i]), false))
                finish("C hold release failed\n");
    }
    return 1;
}

/* Supply one checked list header or one hold from the detached copy.
 * G never sees a pointer into Bedrock storage. */
static uint64_t choose_unbind(struct unbind* x) {
    uint32_t kind = 0;
    if (x->phase == 0 && x->work) {
        if (x->work > TABLES)
            return 0;
        uint32_t bound = state.pending[x->work - 1];
        if (!bound || bound > TABLES)
            return 0;
        x->bound = bound;
        x->count = bound_lists[bound - 1].count;
        x->payer = bound_lists[bound - 1].payer;
        if (x->payer != OBJECT_OWNER_BEDROCK) {
            if (x->payer >= PAYERS)
                return 0;
            x->paid = state.payer[x->payer].objects;
            x->queues = state.payer[x->payer].queues;
        }
    } else if (x->phase == 1) {
        if (x->cursor >= x->count || x->cursor >= OBJECTS)
            return 0;
        x->index = state.copy[x->cursor];
        if (x->index >= object_made || x->index >= ROWS)
            return 0;
        const struct object* o = &objects[x->index];
        kind = o->kind;
        x->holds = o->holds;
        x->senders = o->senders;
        x->nested = o->bound;
    }
    x->action = 0;
    g_mailbox_unbind(x, kind);
    return x->action;
}

static __attribute__((noinline)) int64_t shell_unbind(void) {
    locked();
    struct unbind x = { .work = state.unbound, .made = object_made };
    /* One detach per table, one release per hold, then UNBIND_DONE. */
    for (uint32_t i = 0; i <= TABLES * (1 + OBJECTS); i++) {
        switch (choose_unbind(&x)) {
            case UNBIND_DONE:
                if (state.unbound || x.phase)
                    finish("unfinished unbind\n");
                return 1;
            case DETACH:
            case REFUND: {
                if (!x.bound || x.bound > TABLES || !x.count || x.count > OBJECTS || !state.unbound
                    || x.work != state.unbound - 1)
                    finish("bad detach\n");
                state.unbound = x.work;
                uint32_t list = x.bound - 1;
                memcpy(state.copy, bound_lists[list].object, x.count * sizeof state.copy[0]);
                bound_lists[list].count = 0;
                bound_lists[list].payer = OBJECT_OWNER_BEDROCK;
                binding_effect(DETACH, x.bound, x.count, 0);
                if (x.action == REFUND) {
                    if (x.payer >= PAYERS)
                        finish("bad repayment\n");
                    share_repay(&state.payer[x.payer], x.count);
                    if (state.payer[x.payer].objects != x.paid)
                        finish("wrong charge\n");
                    binding_effect(REFUND, x.payer, x.count, 0);
                }
                break;
            }
            case READ:
            case SEND:
                if (x.index >= object_made)
                    finish("bad release\n");
                if (!release_hold(
                        x.index, x.action == SEND ? SYS_RIGHT_SEND : SYS_RIGHT_READ, true))
                    return -1;
                break;
            default: return -1;
        }
    }
    finish("unbind step bound\n");
}
