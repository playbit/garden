/* lang/names.c: the names of the Garden app language (docs/lang.md section
 * 2). The top-level names of a unit, types, functions, globals, persistent
 * roots, constants and variant constructors, live in one table and resolve
 * in any order; the names inside a definition live on one scope stack that grows
 * into a block and shrinks out of it. A block that is a function value sees
 * the scopes around it, since it is written inside them. */
#include <string.h>
#include "lang/check.h"

/* ---- the top-level table ---------------------------------------------- */

int def_is_prelude(const struct checker* ck, uint32_t d) {
    const struct unit* u = ck->u;
    return u->toks[ck->defs[d].tok].off >= u->user_len;
}

static uint32_t str_hash(const char* s, uint32_t len) {
    uint32_t h = 2166136261u;
    for (uint32_t i = 0; i < len; i++) {
        h = (h ^ (uint8_t)s[i]) * 16777619u;
    }
    return h;
}

static int def_named(const struct checker* ck, uint32_t d, const char* s, uint32_t len) {
    uint32_t tok = ck->defs[d].tok;
    return (uint32_t)tok_len(ck, tok) == len && memcmp(tok_text(ck, tok), s, len) == 0;
}

/* The slot of the name: the definition in it, or the empty slot it would
 * take. Open addressing; the table is never more than half full since
 * DEFS_MAX is half NAMES_MAX, so the probe ends. */
static uint32_t* names_slot(struct checker* ck, const char* s, uint32_t len) {
    uint32_t h = str_hash(s, len) & (NAMES_MAX - 1);
    for (uint32_t i = 0; i < NAMES_MAX; i++) {
        uint32_t* slot = &ck->names[(h + i) & (NAMES_MAX - 1)];
        if (*slot == 0 || def_named(ck, *slot, s, len)) {
            return slot;
        }
    }
    return NULL; /* unreachable: the table is at most half full */
}

uint32_t names_lookup(struct checker* ck, uint32_t tok) {
    uint32_t* slot = names_slot(ck, tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
    return slot != NULL ? *slot : 0;
}

static uint32_t def_new(
    struct checker* ck, uint8_t kind, uint32_t node, uint32_t tok, uint32_t owner) {
    if (ck->def_count == DEFS_MAX) {
        check_error(ck, 4, "Limit", "more than %u definitions", DEFS_MAX);
        return 0;
    }
    uint32_t    d = ck->def_count++;
    struct def* def = &ck->defs[d];
    memset(def, 0, sizeof *def);
    def->kind = kind;
    def->node = node;
    def->tok = tok;
    def->owner = owner;
    return d;
}

/* Enters d under its name, or reports the definition already there.
 * Decision: Some and None are the opt constructors and no enum's. */
static void names_enter(struct checker* ck, uint32_t d) {
    uint32_t tok = ck->defs[d].tok;
    if (ck->defs[d].kind == D_VARIANT && (tok_is(ck, tok, "Some") || tok_is(ck, tok, "None"))) {
        check_error(
            ck, 6, "Duplicate", "%.*s is the opt constructor", tok_len(ck, tok), tok_text(ck, tok));
        return;
    }
    uint32_t* slot = names_slot(ck, tok_text(ck, tok), (uint32_t)tok_len(ck, tok));
    if (slot == NULL) {
        return;
    }
    if (*slot != 0) {
        check_error(
            ck, 6, "Duplicate", "%.*s is defined twice", tok_len(ck, tok), tok_text(ck, tok));
        return;
    }
    *slot = d;
}

/* Every definition of the unit, in order, and every variant of every enum.
 * Decision: variant constructors share the top-level namespace, so that
 * "Circle { 1 }" and an arm "Circle r" resolve without a type; two enums
 * may not share a constructor. A definition with the name of a builtin
 * shadows it, as a local shadows a global. */
void names_build(struct checker* ck) {
    memset(ck->names, 0, sizeof ck->names);
    ck->def_count = 1; /* index 0 is none */
    const struct unit* u = ck->u;
    for (uint32_t n = u->nodes[u->root].a; n != 0; n = u->nodes[n].next) {
        const struct node* def = &u->nodes[n];
        uint8_t            kind = D_NONE;
        switch (def->kind) {
            case N_TYPE:    kind = D_TYPE; break;
            case N_FN:      kind = D_FN; break;
            case N_GLOBAL:  kind = D_GLOBAL; break;
            case N_PERSIST: kind = D_PERSIST; break;
            case N_CONST:   kind = D_CONST; break;
            default:        break;
        }
        uint32_t d = def_new(ck, kind, n, def->tok, 0);
        if (d == 0) {
            return;
        }
        ck->def = d;
        ck->stmt = 0;
        names_enter(ck, d);
        if (kind == D_TYPE && u->nodes[def->a].kind == N_ENUM) {
            for (uint32_t v = u->nodes[def->a].a; v != 0; v = u->nodes[v].next) {
                uint32_t dv = def_new(ck, D_VARIANT, v, u->nodes[v].tok, d);
                if (dv == 0) {
                    return;
                }
                names_enter(ck, dv);
            }
        }
    }
    ck->def = 0;
}

/* ---- the scope stack -------------------------------------------------- */

/* The binding of tok visible here, innermost first; 0 for none. A narrowed
 * binding is found before the binding it narrows. */
uint32_t scope_find(struct checker* ck, uint32_t tok) {
    for (uint32_t i = ck->scope_len; i > 1; i--) {
        const struct bind* b = &ck->scope[i - 1];
        if (b->word != NULL ? tok_is(ck, tok, b->word) : tok_eq(ck, b->tok, tok)) {
            return i - 1;
        }
    }
    return 0;
}

/* Binds tok in the innermost scope. Decision: a name is bound once per
 * definition at a time: a let, var or parameter may not shadow one that is
 * visible, while sibling scopes may reuse a name. Returns the binding's
 * index, 0 when it failed. */
uint32_t scope_bind(struct checker* ck, uint8_t kind, uint32_t tok, uint32_t type, uint32_t node) {
    if (scope_find(ck, tok) != 0) {
        check_error(
            ck, 6, "Duplicate", "%.*s is already bound", tok_len(ck, tok), tok_text(ck, tok));
        return 0;
    }
    if (ck->scope_len == SCOPE_MAX) {
        check_error(ck, 4, "Limit", "more than %u bindings", SCOPE_MAX);
        return 0;
    }
    uint32_t     i = ck->scope_len++;
    struct bind* b = &ck->scope[i];
    b->kind = kind;
    b->tok = tok;
    b->word = NULL;
    b->type = type;
    b->node = node;
    return i;
}

/* Binds a name no token spells: "it", the implicit parameter of a block.
 * Decision: "it" may be bound once at a time, like any name; a block with
 * an "it" of its own inside a block with one is an error. */
uint32_t scope_bind_word(struct checker* ck, uint8_t kind, const char* word, uint32_t type) {
    for (uint32_t i = ck->scope_len; i > 1; i--) {
        const struct bind* b = &ck->scope[i - 1];
        if (b->word != NULL ? strcmp(b->word, word) == 0 : tok_is(ck, b->tok, word)) {
            check_error(ck, 6, "Duplicate", "%s is already bound", word);
            return 0;
        }
    }
    if (ck->scope_len == SCOPE_MAX) {
        check_error(ck, 4, "Limit", "more than %u bindings", SCOPE_MAX);
        return 0;
    }
    uint32_t     i = ck->scope_len++;
    struct bind* b = &ck->scope[i];
    b->kind = kind;
    b->tok = 0;
    b->word = word;
    b->type = type;
    b->node = 0;
    return i;
}

/* Narrows the binding at index bind to type until the scope it is pushed in
 * ends (lang.md 2: an opt in a condition, and after assert). */
void scope_narrow(struct checker* ck, uint32_t bind, uint32_t type) {
    if (ck->scope_len == SCOPE_MAX) {
        check_error(ck, 4, "Limit", "more than %u bindings", SCOPE_MAX);
        return;
    }
    uint32_t     i = ck->scope_len++;
    struct bind* b = &ck->scope[i];
    b->kind = B_NARROW;
    b->tok = ck->scope[bind].tok;
    b->word = ck->scope[bind].word;
    b->type = type;
    b->node = bind;
}

void scope_pop(struct checker* ck, uint32_t mark) {
    ck->scope_len = mark;
}
