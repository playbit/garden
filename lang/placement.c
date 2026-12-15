/* Fixed Channel placement (docs/concurrency.md, docs/lang.md). The ownership
 * walk joins the places through which an endpoint might pass. Both ends,
 * aliases, calls at the same definition and indices of an array share a
 * decision. Keep record fields separate until their enclosing value itself
 * crosses or becomes a message. An imported end can require a rights check
 * even on a private queue, so sharing a message constrains both directions. */
#include <string.h>
#include "lang/stacks.h"

enum { PAIR = 1, MESSAGE = 2, BEDROCK = 4 };

static uint16_t value(struct placement* p, uint32_t n) {
    if (!n || p->uncertain)
        return 0;
    uint32_t k = n % (2 * PLACE_VALUES);
    while (p->index[k]) {
        uint16_t i = p->index[k];
        if (p->values[i].node == n)
            return i;
        k = (k + 1) % (2 * PLACE_VALUES);
    }
    if (p->count + 1u == PLACE_VALUES) {
        p->uncertain = true;
        return 0;
    }
    uint16_t i = ++p->count;
    p->index[k] = i;
    p->values[i].node = n;
    p->values[i].parent = i;
    return i;
}

static uint16_t root(struct placement* p, uint16_t i) {
    while (i != p->values[i].parent) {
        p->values[i].parent = p->values[p->values[i].parent].parent;
        i = p->values[i].parent;
    }
    return i;
}

static int join(struct placement* p, uint16_t a, uint16_t b) {
    a = root(p, a);
    b = root(p, b);
    if (!a || !b || a == b)
        return 0;
    if (p->values[a].rank < p->values[b].rank) {
        uint16_t tmp = a;
        a = b;
        b = tmp;
    }
    p->values[b].parent = a;
    p->values[a].rank += p->values[a].rank == p->values[b].rank;
    p->values[a].flags |= p->values[b].flags;
    return 1;
}

/* A reference can write the place. A task can yield handles in its
 * result. Tuples and variants conservatively share one decision. */
static int tracked(struct stacks* st, uint32_t t) {
    const struct checker* ck = st->ck;
    while (
        ck->types[t].kind == TY_OPT || ck->types[t].kind == TY_REF || ck->types[t].kind == TY_VIEW
        || ck->types[t].kind == TY_LINK || ck->types[t].kind == TY_SLICE)
        t = ck->types[t].a;
    if (t <= TY_CELL)
        return 0;
    const struct tinfo* info = tinfo_get(st, t, 0);
    return info->has_handle || info->has_ref || info->any_link || info->tuple_storage
        || ck->types[t].kind == TY_TUPLE;
}

void place_join(struct stacks* st, uint32_t a, uint32_t b, uint32_t t) {
    if (!tracked(st, t))
        return;
    struct placement* p = &st->placement;
    uint16_t          x = value(p, a);
    join(p, x, value(p, b));
}

void place_field(struct stacks* st, uint32_t base, uint32_t field, uint32_t part, uint32_t t) {
    if (!field) {
        place_join(st, base, part, t);
        return;
    }
    if (!tracked(st, t))
        return;
    struct placement* p = &st->placement;
    if (p->nfields + 1u == PLACE_FIELDS) {
        p->uncertain = true;
        return;
    }
    struct place_field* f = &p->fields[++p->nfields];
    f->field = field;
    f->base = value(p, base);
    f->part = value(p, part);
}

void place_export(struct stacks* st, uint32_t n) {
    struct placement* p = &st->placement;
    p->values[root(p, value(p, n))].flags |= BEDROCK;
}

void place_call(struct stacks* st, uint32_t n, uint32_t fn, uint32_t args) {
    const struct node* nodes = st->ck->u->nodes;
    uint32_t           param = nodes[fn].a;
    if (!param && nodes[fn].kind == N_BLOCK)
        param = fn; /* implicit it */
    for (uint32_t a = args; a; a = nodes[a].next) {
        if (!param) {
            place_export(st, a);
            continue;
        }
        place_join(st, a, param, st->ck->ntype[a]);
        param = nodes[param].next;
    }
    if (fn)
        place_join(st, fn, n, st->ck->ntype[n]);
    else
        place_export(st, n);
}

uint32_t channel_depth(struct checker* ck, uint32_t n) {
    const struct node* nodes = ck->u->nodes;
    uint32_t           last = nodes[n].b;
    while (nodes[last].next)
        last = nodes[last].next;
    if (nodes[last].kind == N_NAME) {
        if (ck->u->toks[nodes[last].tok].kind != T_UPPER)
            return 0;
        uint32_t d = names_lookup(ck, nodes[last].tok);
        if (!d || ck->defs[d].kind != D_CONST)
            return 0;
    } else if (nodes[last].kind != N_INT) {
        return 0;
    }
    return const_count(ck, last, UINT16_MAX);
}

static void pair(struct stacks* st, uint32_t n, uint32_t t) {
    const struct type* types = st->ck->types;
    if (types[t].kind != TY_TUPLE)
        return;
    uint32_t          elem = types[types[types[t].a].a].a;
    struct placement* p = &st->placement;
    uint16_t          i = value(p, n);
    p->values[i].flags |= PAIR;
    for (uint32_t k = 0; k < st->msg_count; k++) {
        const struct msg* m = &st->msgs[k];
        if (m->type != elem)
            continue;
        /* Opaque grants include Memory, Display and Cell. Only Bedrock
         * can enforce their rights. A buffered carrier can also require
         * Bedrock if its full reservation does not fit at construction.
         * Its nested ends must already be transferable in that case. */
        if (m->rights || (m->ncaps && channel_depth(st->ck, n)))
            place_export(st, n);
        return;
    }
    place_export(st, n);
}

static void message(struct stacks* st, uint32_t ch, uint32_t v) {
    const struct checker* ck = st->ck;
    uint32_t              t = ck->ntype[ch];
    while (ck->types[t].kind == TY_REF || ck->types[t].kind == TY_OPT)
        t = ck->types[t].a;
    if (ck->types[t].kind != TY_WCHAN && ck->types[t].kind != TY_RCHAN)
        return; /* select on Cell */
    if (!tracked(st, ck->types[t].a))
        return;
    struct placement* p = &st->placement;
    uint16_t          i = value(p, ch);
    join(p, i, value(p, v));
    p->values[root(p, i)].flags |= MESSAGE;
}

static void call(struct stacks* st, uint32_t n, const struct node* e) {
    struct checker*    ck = st->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           t = ck->ntype[n], a = e->b;
    uint32_t           s = builtin_of(ck, n);
    if (!s) {
        if (ck->u->toks[nodes[e->a].tok].kind == T_UPPER)
            place_join(st, a, n, t); /* Some */
        return;                      /* roots.c resolved the callee or block */
    }
    const struct builtin* bi = sys_at(s);
    switch (bi->special) {
        case SB_CHANNEL: pair(st, n, t); return;
        case SB_DROP:
        case SB_EMPTY:
        case SB_TRIM:    return;
        case SB_CLONE:   place_join(st, a, n, t); return;
        case SB_PUSH:
            place_join(st, nodes[a].next, a, ck->ntype[nodes[a].next]);
            place_join(st, a, n, t);
            return;
        default: break;
    }
    if (!strcmp(bi->name, "send")) {
        message(st, a, nodes[a].next);
    } else if (!strcmp(bi->name, "recv")) {
        message(st, a, n);
    } else {
        /* Imported ends, raw gifts, asynchronous submission, mailbox
         * operations and any unrecognized boundary. */
        if (tracked(st, t))
            place_export(st, n);
        for (; a; a = nodes[a].next)
            if (tracked(st, ck->ntype[a]))
                place_export(st, a);
    }
}

void place_expr(struct stacks* st, uint32_t n) {
    const struct node* nodes = st->ck->u->nodes;
    const struct node* e = &nodes[n];
    uint32_t           t = st->ck->ntype[n], a = e->a, b = e->b;
    switch (e->kind) {
        case N_CALL:   call(st, n, e); break;
        case N_ASSIGN: place_join(st, a, b, st->ck->ntype[b]); break;
        case N_INDEX:  place_join(st, a, n, t); break;
        case N_PREFIX:
            if (st->ck->u->toks[e->tok].kind != T_SPAWN)
                place_join(st, a, n, t);
            break;
        case N_MULTI:
        case N_AWAIT:
            for (; a; a = nodes[a].next)
                place_join(st, a, n, t);
            break;
        case N_IFLET:
        case N_IF:
            place_join(st, b, n, t);
            if (e->c)
                place_join(st, e->c, n, t);
            break;
        case N_MATCH:
            for (; b; b = nodes[b].next) {
                for (uint32_t p = nodes[b].a; p; p = nodes[p].next)
                    place_join(st, a, p, st->ck->ntype[a]);
                place_join(st, nodes[b].b, n, t);
            }
            break;
        case N_SELECT:
            for (; a; a = nodes[a].next) {
                const struct node* cs = &nodes[a];
                if (cs->b)
                    message(st, cs->a, cs->b);
                else if (cs->d)
                    message(st, cs->a, cs->d);
                place_join(st, cs->c, n, t);
            }
            break;
        case N_FOR:
            if (st->ck->types[st->ck->ntype[a]].kind == TY_RCHAN)
                message(st, a, n);
            else
                place_join(st, a, n, st->ck->ntype[a]);
            break;
        case N_NAME:
        case N_FIELD:
        case N_BLOCK:
        case N_CONS:
        case N_LET:
        case N_RETURN: break; /* joined at resolution */
        case N_ASM:
            for (; b; b = nodes[b].next)
                if (tracked(st, st->ck->ntype[b]))
                    place_export(st, b);
            if (tracked(st, t))
                place_export(st, n);
            break;
        default:
            if (tracked(st, t))
                st->placement.uncertain = true;
            break;
    }
}

/* Match reads and writes of a field by enclosing class and declaration.
 * Joining two field values may also join their subfields on the next
 * pass. An exported aggregate exposes every field. A message joins all
 * its endpoints to the carrier, including endpoints in nested messages. */
void place_finish(struct stacks* st) {
    struct placement* p = &st->placement;
    for (uint32_t pass = 0; !p->uncertain && pass < TINFO_DEPTH_MAX; pass++) {
        int changed = 0;
        memset(p->by_field, 0, sizeof p->by_field);
        for (uint16_t i = 1; i <= p->nfields; i++) {
            const struct place_field* f = &p->fields[i];
            uint16_t                  base = root(p, f->base);
            if (p->values[base].flags & (BEDROCK | MESSAGE)) {
                changed |= join(p, base, f->part);
                continue;
            }
            uint32_t k = (base * 31u + f->field) % (2 * PLACE_FIELDS);
            while (p->by_field[k]) {
                const struct place_field* prev = &p->fields[p->by_field[k]];
                if (prev->field == f->field && root(p, prev->base) == base) {
                    changed |= join(p, prev->part, f->part);
                    break;
                }
                k = (k + 1) % (2 * PLACE_FIELDS);
            }
            p->by_field[k] = i;
        }
        if (!changed)
            return;
    }
    p->uncertain = true;
}

int place_private(struct stacks* st, uint32_t n) {
    struct placement* p = &st->placement;
    uint16_t          i = value(p, n);
    return !p->uncertain && (p->values[i].flags & PAIR) && !(p->values[root(p, i)].flags & BEDROCK);
}
