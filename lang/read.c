/* lang/read.c: show and find, two of the reading commands of the compiler
 * (docs/lang.md 2, "Reading"; docs/source.md 6): what a definition refers
 * to, and what refers to a definition. Both read what lang/resolve.c left
 * in the unit after resolve_all: a node the resolver recorded a namespace
 * for (ref_ns) is a reference that no local hides, and the definition its
 * name token refers to (tok_def) is what it means. So a name in a comment,
 * a local of the name and another namespace's definition of it are never
 * taken for a reference, which is what a search of the text cannot tell.
 *
 * A reference to a variant constructor is a reference to its enum, as it
 * is for what a program reaches (lang/resolve.c, program_add).
 *
 * Bounded recursion (Tier B): as deep as the tree the parser bounded. */
#include <stdio.h>
#include <string.h>
#include "lang/check.h"

typedef void ref_fn(void* arg, uint32_t d);

static void refs_list(const struct checker* ck, uint32_t n, ref_fn* fn, void* arg);

/* Calls fn with the definition each reference of the subtree at n refers
 * to, in the order written. Every a, b and c of a node is a node or a list
 * of nodes or 0 (lang/ast.h) but a field's b, the token of the name its
 * view is "in". A definition's comments, d, name no definitions. A call of a builtin the prelude
 * declares is a reference to its declaration here, though its name refers to no definition
 * (lang/names.c declare): a reader of the call is shown what the builtin is. */
static void refs_node(const struct checker* ck, uint32_t n, ref_fn* fn, void* arg) {
    const struct unit* u = ck->u;
    const struct node* e = &u->nodes[n];
    if (e->kind == N_USE)
        return; /* it contains no reference to a definition */
    if (u->ref_ns[n] != 0) {
        fn(arg, u->tok_def[e->tok]);
    }
    uint32_t s = e->kind == N_CALL ? builtin_of(ck, n) : 0;
    if (s != 0 && ck->sys_decl[s - 1] != 0 && !u->ref_ns[e->a]) {
        fn(arg, ck->sys_decl[s - 1]);
    }
    if (e->kind == N_ARM) {
        refs_list(ck, e->c, fn, arg); /* the heads, written before the names and the body */
    }
    refs_list(ck, e->a, fn, arg);
    if (e->kind != N_PARAM) {
        refs_list(ck, e->b, fn, arg);
    }
    if (e->kind != N_ARM) {
        refs_list(ck, e->c, fn, arg);
    }
}

static void refs_list(const struct checker* ck, uint32_t n, ref_fn* fn, void* arg) {
    for (; n != 0; n = ck->u->nodes[n].next) {
        refs_node(ck, n, fn, arg);
    }
}

/* ---- show --------------------------------------------------------------- */

/* What one definition refers to, each once, in the order first referred
 * to. One compile shows one definition, so the tables are static. */
struct reach {
    const struct checker* ck;
    uint32_t              self;
    uint32_t              count;
};
static uint8_t  reach_seen[DEFS_MAX];
static uint32_t reach_order[DEFS_MAX];

static void reach_add(void* arg, uint32_t d) {
    struct reach* r = arg;
    if (r->ck->defs[d].kind == D_VARIANT) {
        d = r->ck->defs[d].owner;
    }
    if (d == r->self || reach_seen[d]) {
        return;
    }
    reach_seen[d] = 1;
    reach_order[r->count++] = d; /* bounded by DEFS_MAX: each definition once */
}

int read_show(struct checker* ck, const char* name, uint32_t columns) {
    struct unit* u = ck->u;
    struct reach r = { ck, names_full(ck, name), 0 };
    char         full[DEF_STR_MAX];
    if (r.self == 0) {
        out_put3(ck->u->err, "lang: no definition named ", name, "\n");
        return 2;
    }
    memset(reach_seen, 0, sizeof reach_seen);
    fmt_shown(u, ck->defs[r.self].node, columns);
    refs_node(ck, ck->defs[r.self].node, reach_add, &r);
    /* An empty line after the definition, and around a head that has a
     * comment: a run of heads without one, a table of constants, stays
     * together, as in a file. */
    int apart = 1;
    for (uint32_t i = 0; i < r.count; i++) {
        uint32_t node = ck->defs[reach_order[i]].node;
        int      comment = u->nodes[node].d != 0;
        if (apart || comment) {
            fmt_text(u, "\n");
        }
        fmt_comments(u, node);
        fmt_head(u, node, def_str(ck, reach_order[i], full), columns);
        fmt_text(u, "\n");
        apart = comment;
    }
    return 0;
}

/* ---- find --------------------------------------------------------------- */

struct hit {
    const struct checker* ck;
    uint32_t              target;
    int                   found;
};

static void hit_test(void* arg, uint32_t d) {
    struct hit*       h = arg;
    const struct def* def = &h->ck->defs[d];
    if (d == h->target || (def->kind == D_VARIANT && def->owner == h->target)) {
        h->found = 1;
    }
}

/* Whether the subtree at n, or with list every node of the list at n,
 * refers to target. */
static int refers(const struct checker* ck, uint32_t n, int list, uint32_t target) {
    struct hit h = { ck, target, 0 };
    if (n == 0) {
        return 0;
    }
    if (list) {
        refs_list(ck, n, hit_test, &h);
    } else {
        refs_node(ck, n, hit_test, &h);
    }
    return h.found;
}

/* Adds "  name:statement": a place, as a diagnostic names one (lang.md 5). */
static void place(struct checker* ck, uint32_t d, uint32_t stmt) {
    char line[DEF_STR_MAX + 16];
    char full[DEF_STR_MAX];
    snprintf(line, sizeof line, "  %s:%u\n", def_str(ck, d, full), stmt);
    fmt_text(ck->u, line);
}

/* The places that refer to target, in the order of the unit's definitions,
 * a statement once however often it does. The statement is the checker's
 * and the resolver's (lang/resolve.c, resolve_def): 0 in a header, the
 * statement of a function's outermost block from 1, 1 for a body or a
 * value that is one expression. */
static void find_refs(struct checker* ck, uint32_t target) {
    const struct unit* u = ck->u;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind == D_VARIANT) {
            continue; /* its fields are in its enum's header */
        }
        const struct node* n = &u->nodes[ck->defs[d].node];
        if (n->kind != N_FN) {
            /* a: a type's body, or the type of a persist, a global or a
             * const; b: the value of a global or a const */
            int value = (n->kind == N_GLOBAL || n->kind == N_CONST) && refers(ck, n->b, 1, target);
            if (refers(ck, n->a, 1, target)) {
                place(ck, d, 0);
            }
            if (value) {
                place(ck, d, 1);
            }
            continue;
        }
        if (refers(ck, n->a, 1, target) || refers(ck, n->b, 1, target)) {
            place(ck, d, 0);
        }
        if (n->c == 0 || u->nodes[n->c].kind != N_BLOCK) {
            if (refers(ck, n->c, 0, target)) {
                place(ck, d, 1);
            }
            continue;
        }
        uint32_t stmt = 1;
        /* Bound: the statements of the block, which the parser counted. */
        for (uint32_t s = u->nodes[n->c].b; s != 0; s = u->nodes[s].next, stmt++) {
            if (refers(ck, s, 0, target)) {
                place(ck, d, stmt);
            }
        }
    }
}

int read_find(struct checker* ck, const char* name, bool refs) {
    struct unit* u = ck->u;
    size_t       want = strlen(name);
    int          any = 0;
    char         full[DEF_STR_MAX];
    char         owner[DEF_STR_MAX];
    fmt_start(u);
    for (uint32_t d = 1; d < ck->def_count; d++) {
        size_t len = strlen(def_str(ck, d, full));
        /* its full name, or the last words of it */
        if (len != want && !(len > want && full[len - want - 1] == '.')) {
            continue;
        }
        if (strcmp(full + (len - want), name) != 0) {
            continue;
        }
        any = 1;
        if (ck->defs[d].kind == D_VARIANT) {
            fmt_text(u, "variant ");
            fmt_text(u, full);
            fmt_text(u, " of ");
            fmt_text(u, def_str(ck, ck->defs[d].owner, owner));
        } else {
            fmt_head(u, ck->defs[d].node, full, 0);
        }
        fmt_text(u, "\n");
        if (refs)
            find_refs(ck, d);
    }
    if (!any) {
        out_put3(ck->u->err, "lang: no definition named ", name, "\n");
        return 2;
    }
    return 0;
}
