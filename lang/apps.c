/* Source's apps query (docs/source.md 11). Browsing is a read of declarations.
 * Only selection needs the value of a record, including its actual prog target. */
#include <stdlib.h>
#include "lang/graph_in.h"

struct declaration {
    const struct checker* ck;
    uint32_t              d;
};

static int by_name(const void* a, const void* b) {
    const struct declaration* x = a;
    const struct declaration* y = b;
    return def_order(x->ck, x->d, y->d);
}

static int declaration(
    struct checker* ck, uint32_t d, struct out* out, uint32_t f, const char* hash) {
    struct unit* u = ck->u;
    char         name[DEF_STR_MAX];
    fmt_start(u);
    fmt_head(u, ck->defs[d].node, def_str(ck, d, name), 0);
    if (u->out_overflow) {
        out_printf(u->err, "lang: declaration of %s exceeds %u bytes\n", name, OUT_MAX);
        return 2;
    }
    /* Keep each entry on one line even for an unfinished expression. */
    for (uint32_t i = 0; i < u->out_len; i++)
        if (u->out[i] == '\n' || u->out[i] == '\r')
            u->out[i] = ' ';
    if (f)
        out_printf(out, "%s %s ", def_str(ck, f, name), hash);
    out_bytes(out, u->out, u->out_len);
    out_char(out, '\n');
    return 0;
}

static int browse(struct checker* ck, uint32_t app, char* passes, struct out* out) {
    if (!app)
        return 0;
    struct declaration* records = (void*)passes;
    _Static_assert(DEFS_MAX * sizeof *records <= sizeof(struct hasher), "declarations fit");
    uint32_t count = 0;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        const struct def* f = &ck->defs[d];
        if (f->kind != D_CONST)
            continue;
        const struct node* t = &ck->u->nodes[ck->u->nodes[f->node].a];
        if (t->kind == N_TNAME && ck->u->tok_def[t->tok] == app)
            records[count++] = (struct declaration){ ck, d };
    }
    qsort(records, count, sizeof *records, by_name);
    for (uint32_t i = 0; i < count; i++)
        if (declaration(ck, records[i].d, out, 0, NULL))
            return 2;
    return 0;
}

/* Match the launch field by name and nominal argument type. Other fields
 * belong to the presenter. The checker folds named and positional fields in
 * declaration order, with a zero instance for an omitted program. */
static uint32_t target(struct checker* ck, const struct def* record, uint32_t app) {
    uint32_t t = record->type;
    if (!app || ck->types[t].kind != TY_REC || ck->types[t].a != app)
        return 0;
    const struct node* body = &ck->u->nodes[ck->u->nodes[ck->defs[app].node].a];
    uint32_t           i = 0;
    for (uint32_t p = body->a; p; p = ck->u->nodes[p].next, i++) {
        if (!tok_is(ck, ck->u->nodes[p].tok, "main"))
            continue;
        const struct type* ft = &ck->types[field_type(ck, p)];
        if (ft->kind != TY_PROG)
            return 0;
        const struct type* arg = &ck->types[ft->a];
        if (arg->kind != TY_REC || arg->a != names_full(ck, "std.start.Grants"))
            return 0;
        uint32_t g = (uint32_t)ck->cfields[record->value + i];
        return g ? ck->gnodes[g].def : 0;
    }
    return 0;
}

int run_apps(struct checker* ck, char* passes, const char* record, struct out* out) {
    uint32_t app = names_find(ck, NS_ROOT, "App", 3);
    if (app
        && (ck->defs[app].kind != D_TYPE
            || ck->u->nodes[ck->u->nodes[ck->defs[app].node].a].kind != N_REC))
        app = 0;
    if (!record[0])
        return browse(ck, app, passes, out);
    uint32_t d = names_full(ck, record);
    if (!d || ck->defs[d].kind != D_CONST) {
        out_put3(ck->u->err, "lang: no constant named ", record, "\n");
        return 2;
    }
    program_add(ck, d);
    if (program_reach(ck) || check(ck))
        return 1;
    uint32_t f = target(ck, &ck->defs[d], app);
    if (!f) {
        out_printf(
            ck->u->err,
            "lang: %s requires an App with main set to a prog std.start.Grants\n",
            record);
        return 1;
    }
    check_structural(ck);
    uint8_t digest[32];
    char    hex[65];
    if (hash_code((struct hasher*)(void*)passes, ck, f, digest) != HASH_OK)
        return 2;
    graph_hex(digest, hex);
    return declaration(ck, d, out, f, hex);
}
