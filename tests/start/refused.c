/* Init, except that a program of the boot line named quitter has ended by the
 * time its first start returns. A grant sent only then finds no receiver. See
 * tests/start/check.py and quitter.c. */
#include "cell/cell.h"

static const char QUITTER[] = "/garden/quitter";

static bool ended(int64_t cell) {
    const struct sys_event* e;
    for (uint32_t k = 0; (e = cell_event_peek(k)) != NULL;) {
        if (e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)cell)
            return true;
        if (e->kind == SYS_EVENT_READY)
            cell_event_remove(k); /* init ignores it, and a full queue would hide the end */
        else
            k++;
    }
    return false;
}

static int64_t call(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    int64_t                      r = hcall(op, a, b, c, d, e, f);
    const struct sys_cell_spawn* s = (const struct sys_cell_spawn*)a;
    static bool                  held[SYS_BOOT_BINARIES_MAX];
    if (op == SYS_OP_CELL_SPAWN && r > 0 && !memcmp(s->name, QUITTER, sizeof QUITTER - 1)
        && s->slot < SYS_BOOT_BINARIES_MAX && !held[s->slot])
    {
        held[s->slot] = true;
        uint64_t until = cell_ticks() + 10 * cell_ticks_per_second();
        while (!ended(r))
            cell_assert(cell_ticks() < until);
    }
    return r;
}

#define hcall call
#include "apps/init.c"
