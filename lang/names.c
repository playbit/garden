/* lang/names.c: the names of the Garden app language (docs/lang.md section
 * 2). The definitions of a unit, types, functions, globals, persistent
 * roots, constants and variant constructors, live in one table keyed by
 * namespace and name and resolve in any order; lang/resolve.c applies the
 * rule that finds a name from where it is written. The names inside a
 * definition live on one scope stack that grows into a block and shrinks
 * out of it. A block that is a function value sees the scopes around it,
 * since it is written inside them. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/check.h"

/* ---- the table of definitions ----------------------------------------- */

int def_is_prelude(const struct checker* ck, uint32_t d) {
    const struct def* def = &ck->defs[d];
    return def->ns == NS_ROOT && !(ck->u->has_text && def->file == 0);
}

const char* def_str(const struct checker* ck, uint32_t d, char* buf) {
    const struct tok* t = &ck->u->toks[ck->defs[d].tok];
    ns_str(ck->u, ck->defs[d].ns, buf, DEF_STR_MAX);
    size_t len = strlen(buf);
    snprintf(
        buf + len,
        DEF_STR_MAX - len,
        "%s%.*s",
        len != 0 ? "." : "",
        (int)t->len,
        ck->u->src + t->off);
    return buf;
}

/* A word of a full name: a namespace's name or a definition's. */
struct name_word {
    const char* s;
    uint32_t    len;
};

/* The words of d's full name as def_str writes them, the root's
 * namespace's first: their count, at most NS_DEPTH_MAX + 1. */
static uint32_t def_words(const struct checker* ck, uint32_t d, struct name_word* words) {
    const struct unit* u = ck->u;
    uint32_t           count = 0;
    /* Bound: as ns_str, one turn a level, at most NS_DEPTH_MAX. */
    for (uint32_t n = ck->defs[d].ns; n > NS_ROOT && count < NS_DEPTH_MAX; n = u->nss[n].parent) {
        count++;
    }
    uint32_t i = count;
    for (uint32_t n = ck->defs[d].ns; i > 0; n = u->nss[n].parent) {
        const char* name = u->paths + u->nss[n].name;
        words[--i] = (struct name_word){ name, (uint32_t)strlen(name) };
    }
    const struct tok* t = &u->toks[ck->defs[d].tok];
    words[count] = (struct name_word){ u->src + t->off, t->len };
    return count + 1;
}

/* Two words of full names, as strcmp orders them where each ends. */
static int word_order(const char* a, uint32_t a_len, const char* b, uint32_t b_len) {
    int c = memcmp(a, b, a_len < b_len ? a_len : b_len);
    return c != 0 ? c : (int)a_len - (int)b_len;
}

/* Word by word from the root's namespace: a word's bytes are letters,
 * digits and underscores, which all sort after the "." def_str writes
 * between two words and after the end of the name, so the first word
 * that differs, or the name that ends first, decides as strcmp would. */
int def_order(const struct checker* ck, uint32_t a, uint32_t b) {
    const struct unit* u = ck->u;
    if (ck->defs[a].ns == ck->defs[b].ns) {
        const struct tok* x = &u->toks[ck->defs[a].tok];
        const struct tok* y = &u->toks[ck->defs[b].tok];
        return word_order(u->src + x->off, x->len, u->src + y->off, y->len);
    }
    struct name_word wa[NS_DEPTH_MAX + 1], wb[NS_DEPTH_MAX + 1];
    uint32_t         na = def_words(ck, a, wa);
    uint32_t         nb = def_words(ck, b, wb);
    for (uint32_t i = 0; i < na && i < nb; i++) {
        int c = word_order(wa[i].s, wa[i].len, wb[i].s, wb[i].len);
        if (c != 0) {
            return c;
        }
    }
    return (int)na - (int)nb;
}

const char* root_key(const struct checker* ck, uint32_t d, char* buf) {
    char ns[DEF_STR_MAX];
    if (ck->u->nodes[ck->defs[d].node].b != 0) {
        const struct tok* name = &ck->u->toks[ck->defs[d].tok];
        snprintf(buf, DEF_STR_MAX, "%.*s", (int)name->len, ck->u->src + name->off);
        return buf;
    }
    uint32_t prog = ck->root != 0 ? ck->defs[ck->root].ns : NS_ROOT;
    def_str(ck, d, buf);
    ns_str(ck->u, prog, ns, sizeof ns);
    size_t n = strlen(ns);
    if (n != 0 && strncmp(buf, ns, n) == 0 && buf[n] == '.') {
        memmove(buf, buf + n + 1, strlen(buf + n + 1) + 1);
    }
    return buf;
}

/* The hash of a name in a namespace. */
static uint32_t name_hash(uint32_t ns, const char* s, uint32_t len) {
    uint32_t h = 2166136261u ^ ns * 2654435761u;
    for (uint32_t i = 0; i < len; i++) {
        h = (h ^ (uint8_t)s[i]) * 16777619u;
    }
    return h;
}

static int def_named(
    const struct checker* ck, uint32_t d, uint32_t ns, const char* s, uint32_t len) {
    const struct tok* t = &ck->u->toks[ck->defs[d].tok];
    return ck->defs[d].ns == ns && t->len == len && memcmp(ck->u->src + t->off, s, len) == 0;
}

/* The slot of the name: the definition in it, or the empty slot it would
 * take. Open addressing; the table is never more than half full since
 * DEFS_MAX is half NAMES_MAX, so the probe ends. */
static uint32_t* names_slot(struct checker* ck, uint32_t ns, const char* s, uint32_t len) {
    uint32_t h = name_hash(ns, s, len) & (NAMES_MAX - 1);
    for (uint32_t i = 0; i < NAMES_MAX; i++) {
        uint32_t* slot = &ck->names[(h + i) & (NAMES_MAX - 1)];
        if (*slot == 0 || def_named(ck, *slot, ns, s, len)) {
            return slot;
        }
    }
    return NULL; /* unreachable: the table is at most half full */
}

uint32_t names_find(struct checker* ck, uint32_t ns, const char* s, uint32_t len) {
    uint32_t* slot = names_slot(ck, ns, s, len);
    return slot != NULL ? *slot : 0;
}

uint32_t names_entry(struct checker* ck, uint32_t ns, const char* s, uint32_t len) {
    uint32_t d = names_find(ck, ns, s, len);
    if (d == 0 && ns == NS_ROOT) {
        uint32_t b = sys_declarable(s, len);
        return b != 0 ? ck->sys_decl[b - 1] : 0;
    }
    return d;
}

uint32_t names_lookup(struct checker* ck, uint32_t tok) {
    uint32_t d = ck->u->tok_def[tok];
    if (d == UINT32_MAX) {
        /* A bug in the compiler: a pass asked for a name the resolver did
         * not walk. Never continue with a guess. */
        out_printf(
            ck->u->err,
            "lang: internal: the name %.*s was not resolved\n",
            tok_len(ck, tok),
            tok_text(ck, tok));
        exit(2);
    }
    return d;
}

uint32_t names_any(struct checker* ck, const char* s) {
    uint32_t ns = NS_ROOT;
    /* Bound: each turn consumes a word and its dot. */
    for (const char* dot = strchr(s, '.'); dot != NULL; dot = strchr(s, '.')) {
        ns = ns_child(ck->u, ns, s, (uint32_t)(dot - s));
        if (ns == 0) {
            return 0;
        }
        s = dot + 1;
    }
    return names_entry(ck, ns, s, (uint32_t)strlen(s));
}

uint32_t names_full(struct checker* ck, const char* s) {
    uint32_t d = names_any(ck, s);
    return d != 0 && ck->defs[d].kind != D_VARIANT ? d : 0;
}

static uint32_t def_new(
    struct checker* ck, uint8_t kind, uint32_t node, uint32_t tok, uint32_t owner, uint32_t file) {
    if (ck->def_count == ck->made_first) {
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
    def->file = file;
    def->ns = ck->u->files[file].ns;
    return d;
}

uint32_t names_made_room(struct checker* ck, uint32_t count) {
    if (ck->made_first - ck->def_count < count) {
        check_error(ck, 4, "Limit", "more than %u definitions", DEFS_MAX);
        return 0;
    }
    ck->made_first -= count;
    return ck->made_first;
}

void names_made(
    struct checker* ck, uint32_t d, uint8_t kind, uint32_t node, uint32_t like, uint32_t owner) {
    struct def* def = &ck->defs[d];
    memset(def, 0, sizeof *def);
    def->kind = kind;
    def->state = DS_DONE; /* its fields are made with it: nothing is left to check */
    def->resolved = 1;    /* and its nodes name nothing the resolver has to find */
    def->node = node;
    def->tok = ck->defs[like].tok;
    def->owner = owner;
    def->file = ck->defs[like].file;
    def->ns = ck->defs[like].ns;
}

/* The parameters of a generic type, "type Pair A B = ...": their count and
 * their letters, each once. */
static void type_params(struct checker* ck, uint32_t d) {
    struct def* def = &ck->defs[d];
    for (uint32_t v = ck->u->nodes[def->node].b; v != 0; v = ck->u->nodes[v].next) {
        uint32_t tok = ck->u->nodes[v].tok;
        if (def->nvars == FN_VARS_MAX) {
            check_error(ck, 4, "Limit", "more than %u type parameters", FN_VARS_MAX);
            return;
        }
        for (uint32_t k = 0; k < def->nvars; k++) {
            if (tok_eq(ck, def->vars[k], tok)) {
                check_error(
                    ck,
                    6,
                    "Duplicate",
                    "parameter %.*s is defined twice",
                    tok_len(ck, tok),
                    tok_text(ck, tok));
            }
        }
        def->vars[def->nvars++] = tok;
    }
}

/* Enters d under its name in its namespace, or reports the definition
 * already there.
 * Decision: Some and None are the opt constructors and no definition's:
 * the checker knows them by their text, the passes after it by what a
 * name refers to, and a constant named None would have them disagree. */
static void names_enter(struct checker* ck, uint32_t d) {
    const struct def* def = &ck->defs[d];
    const struct tok* t = &ck->u->toks[def->tok];
    const char*       s = ck->u->src + t->off;
    uint32_t          tok = def->tok;
    if (tok_is(ck, tok, "Some") || tok_is(ck, tok, "None")) {
        check_error(
            ck, 6, "Duplicate", "%.*s is the opt constructor", tok_len(ck, tok), tok_text(ck, tok));
        return;
    }
    if (tok_is(ck, tok, "it")) {
        /* a block's implicit parameter, which lang/resolve.c takes as bound
         * in every nameless block: a definition of the name would be read
         * as one thing there and another by the checker */
        check_error(ck, 6, "Duplicate", "it is a block's parameter");
        return;
    }
    if (t->len > NAME_MAX_BYTES) {
        check_error(ck, 4, "Limit", "a name longer than %u bytes", NAME_MAX_BYTES);
        return;
    }
    uint32_t* slot = names_slot(ck, def->ns, s, t->len);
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

/* Bodyless functions declare compiler builtins. Root declarations stay
 * outside ordinary name lookup. Device declarations enter their namespace
 * so references and dependencies resolve to the declared definition. */
static void declare(struct checker* ck, uint32_t d) {
    uint32_t tok = ck->defs[d].tok;
    uint32_t s =
        def_is_prelude(ck, d) ? sys_declarable(tok_text(ck, tok), ck->u->toks[tok].len) : 0;
    if (ck->defs[d].ns != NS_ROOT) {
        char full[DEF_STR_MAX];
        def_str(ck, d, full);
        s = sys_lookup(full, (uint32_t)strlen(full));
        if (s) {
            names_enter(ck, d);
            ck->defs[d].builtin = (uint8_t)s;
        }
    }
    if (s == 0) {
        names_enter(ck, d);
        if (ck->u->graph_source && ck->defs[d].ns != NS_ROOT)
            return; /* program_reach diagnoses a missing implementation */
        check_error(ck, 32, "Undefined", "%.*s has no body", tok_len(ck, tok), tok_text(ck, tok));
    } else if (ck->sys_decl[s - 1] != 0) {
        check_error(
            ck, 6, "Duplicate", "%.*s is declared twice", tok_len(ck, tok), tok_text(ck, tok));
    } else {
        ck->sys_decl[s - 1] = d;
    }
}

/* Every definition of the unit, file by file, and every variant of every
 * enum, then the namespaces that share a name with a definition (E028):
 * scene.put must not be both a field of a value named scene and a
 * definition of a namespace named scene.
 * Decision: variant constructors are names of their type's namespace, so
 * that "Circle { 1 }" and an arm "Circle r" resolve without a type; two
 * enums of one namespace may not share a constructor. A definition with
 * the name of a builtin shadows it, as a local shadows a global. */
void names_build(struct checker* ck) {
    memset(ck->names, 0, sizeof ck->names);
    memset(ck->bare, 0, sizeof ck->bare);
    memset(ck->sys_decl, 0, sizeof ck->sys_decl);
    ck->def_count = 1; /* index 0 is none */
    ck->prog_count = 0;
    ck->root = 0;
    const struct unit* u = ck->u;
    for (uint32_t f = 0; f < u->file_count; f++) {
        for (uint32_t n = u->files[f].entries; n != 0; n = u->nodes[n].next) {
            const struct node* def = &u->nodes[n];
            if (def->kind == N_FREE) {
                continue; /* a comment names nothing */
            }
            uint8_t kind = D_NONE;
            switch (def->kind) {
                case N_TYPE:    kind = D_TYPE; break;
                case N_FN:      kind = D_FN; break;
                case N_GLOBAL:  kind = D_GLOBAL; break;
                case N_PERSIST: kind = D_PERSIST; break;
                case N_CONST:   kind = D_CONST; break;
                default:        break;
            }
            uint32_t d = def_new(ck, kind, n, def->tok, 0, f);
            if (d == 0) {
                return;
            }
            ck->def = d;
            ck->stmt = 0;
            if (kind == D_FN && def->c == 0) {
                declare(ck, d);
            } else {
                names_enter(ck, d);
            }
            if (kind == D_TYPE) {
                type_params(ck, d);
            }
            if (kind == D_TYPE && u->nodes[def->a].kind == N_ENUM) {
                for (uint32_t v = u->nodes[def->a].a; v != 0; v = u->nodes[v].next) {
                    uint32_t dv = def_new(ck, D_VARIANT, v, u->nodes[v].tok, d, f);
                    if (dv == 0) {
                        return;
                    }
                    names_enter(ck, dv);
                }
            }
        }
    }
    /* A declaration and a definition of one name in the prelude would be
     * two entries of the root that one name finds (names_entry). */
    for (uint32_t i = 0; i < SYS_MAX; i++) {
        uint32_t decl = ck->sys_decl[i];
        if (decl == 0 || ck->defs[decl].builtin) {
            continue;
        }
        uint32_t tok = ck->defs[decl].tok;
        uint32_t d = names_find(ck, NS_ROOT, tok_text(ck, tok), u->toks[tok].len);
        if (d != 0 && def_is_prelude(ck, d)) {
            ck->def = d;
            check_error(
                ck, 6, "Duplicate", "%.*s is defined twice", tok_len(ck, tok), tok_text(ck, tok));
        }
    }
    for (uint32_t ns = NS_ROOT + 1; ns < u->ns_count; ns++) {
        const char* name = u->paths + u->nss[ns].name;
        /* a declaration too: the root's object holds one entry of a name
         * (lang/graph.c ns_entries) */
        uint32_t d = names_entry(ck, u->nss[ns].parent, name, (uint32_t)strlen(name));
        if (d != 0) {
            ck->def = d;
            check_error(ck, 28, "Namespace", "%s is a namespace and a definition", name);
        }
    }
    ck->def = 0;
}

/* ---- the scope stack -------------------------------------------------- */

/* The binding of tok visible here, innermost first; 0 for none. A narrowed
 * binding is found before the binding it narrows. */
uint32_t scope_find(struct checker* ck, uint32_t tok) {
    if (ck->u->toks[tok].qual || ck->u->toks[tok].kind == T_BLANK) {
        return 0;
    }
    for (uint32_t i = ck->scope_len; i > 1; i--) {
        const struct bind* b = &ck->scope[i - 1];
        if (b->kind == B_FIELD) {
            continue; /* no name */
        }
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
    b->unused_stmt =
        kind != B_PARAM && type != TY_ERR && ck->u->toks[tok].kind != T_BLANK ? ck->stmt : 0;
    b->tok = tok;
    b->word = NULL;
    b->type = type;
    b->node = node;
    return i;
}

/* Binds a name no token spells: "it", the implicit parameter of a block.
 * Decision: "it" may be bound once at a time, like any name; a block with
 * an "it" of its own inside a block with one is an error. */
uint32_t scope_bind_word(
    struct checker* ck, uint8_t kind, uint32_t tok, const char* word, uint32_t type) {
    for (uint32_t i = ck->scope_len; i > 1; i--) {
        const struct bind* b = &ck->scope[i - 1];
        if (b->kind == B_FIELD) {
            continue; /* no name */
        }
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
    b->unused_stmt = 0;
    b->tok = tok;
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
    b->unused_stmt = 0;
    b->tok = ck->scope[bind].tok;
    b->word = ck->scope[bind].word;
    b->type = type;
    b->node = bind;
}

/* Narrows the field read at node field, n.f or n.f.g, to type until the
 * scope it is pushed in ends: lang/expr.c check_cond has checked that it
 * is a chain of fields of a let or a parameter, which nothing can change
 * while the name is visible, since such a name is immutable through its
 * fields, never referenced and never shadowed. */
void scope_narrow_field(struct checker* ck, uint32_t field, uint32_t type) {
    if (ck->scope_len == SCOPE_MAX) {
        check_error(ck, 4, "Limit", "more than %u bindings", SCOPE_MAX);
        return;
    }
    struct bind* b = &ck->scope[ck->scope_len++];
    b->kind = B_FIELD;
    b->unused_stmt = 0;
    b->tok = 0;
    b->word = NULL;
    b->type = type;
    b->node = field;
}

/* Whether the field reads at a and b are one chain: the same fields, in
 * order, of the same name. */
static int same_fields(const struct checker* ck, uint32_t a, uint32_t b) {
    for (uint32_t depth = 0; depth <= PARSE_DEPTH_MAX; depth++) {
        const struct node* x = &ck->u->nodes[a];
        const struct node* y = &ck->u->nodes[b];
        if (x->kind != y->kind || !tok_eq(ck, x->tok, y->tok)) {
            return 0;
        }
        if (x->kind == N_NAME) {
            return 1;
        }
        if (x->kind != N_FIELD) {
            return 0;
        }
        a = x->a;
        b = y->a;
    }
    return 0;
}

/* The type a narrowing gives the field read at node field, or 0 when no
 * narrowing in scope names that chain. */
uint32_t scope_field_type(struct checker* ck, uint32_t field) {
    for (uint32_t i = ck->scope_len; i > 1; i--) {
        const struct bind* b = &ck->scope[i - 1];
        if (b->kind == B_FIELD && same_fields(ck, b->node, field)) {
            return b->type;
        }
    }
    return 0;
}

void scope_pop(struct checker* ck, uint32_t mark) {
    uint32_t stmt = ck->stmt;
    for (uint32_t i = mark; i < ck->scope_len; i++) {
        const struct bind* b = &ck->scope[i];
        if (b->unused_stmt) {
            if (ck->said != NULL && ck->said[ck->def] == SAID_NOW)
                continue; /* the use can be in what an error kept from being read */
            uint32_t tok = b->tok;
            uint8_t  mask = (uint8_t)(1u << (tok % 8));
            if (ck->unused_reported[tok / 8] & mask)
                continue;
            ck->unused_reported[tok / 8] |= mask;
            ck->stmt = b->unused_stmt;
            check_error(ck, 38, "Unused", "%.*s", tok_len(ck, tok), tok_text(ck, tok));
        }
    }
    ck->stmt = stmt;
    ck->scope_len = mark;
}
