/* lang/resolve.c: what each name of a definition refers to (docs/lang.md 2,
 * "Namespaces and files"), and from that the program.
 *
 * The rule: a name is looked for in the namespace of the definition it is
 * written in, then in each enclosing namespace out to the root. Otherwise
 * it is written qualified, "scene.put": the first word is looked for by the
 * same rule, as a namespace, each word after it is a child of the one
 * before, and the name is a definition of exactly the namespace reached.
 * A block can bind a namespace by its last word with use. A local hides a definition of its name,
 * and a dotted name whose first word is a local, or a definition found before a namespace of that
 * name, is a field of a value, as it always was.
 *
 * A full name, "@scene.put", is read from the root and by nothing
 * else: its words are namespaces until one is a definition of the
 * namespace reached, no local hides it, and one that names nothing is
 * reported as a qualified name of nothing is. The parser marked its first
 * word (struct tok, full). It is how the source graph stores a reference
 * (docs/source.md 2) and what the short form writes where nothing shorter
 * reads back.
 *
 * This pass walks a definition once, before the checker, with the scopes
 * the checker will open (lang/expr.c, lang/call.c: every place it binds a
 * name is a place this file binds one), and leaves three things in the
 * unit:
 *   tok_def   for every name token, the definition the name refers to by
 *             the rule, whatever local hides it. The checker and the
 *             passes after it look for a local first, as before, and then
 *             ask names_lookup, which reads this table.
 *   N_NAME    in place of the N_FIELD of a dotted name that names a
 *             definition, with its namespace words as the qualifier
 *             (lang/ast.h), so that no later pass sees a field there.
 *   ref_ns,   for every reference no local hides, the namespace of the
 *   ref_keep  definition and how many of its words the short form writes
 *             (lang/fmt.c).
 *   tok_local for every name that is a local's, the position of its
 *             binding among the bindings in scope there, from 1: what
 *             the code hash writes where the name stood (lang/hash.c).
 * and it marks each function a prog names (struct def, named): a program
 * of its own, whatever its name (docs/source.md 6).
 *
 * The program is its roots and what they reach, in the order reached:
 * breadth first, each definition's references in the order written. A
 * name a local hides reaches nothing: a global of that name is not the
 * program's, and its initializer does not run, so a local's name changes
 * nothing about what is built (docs/lang.md 2, "The two hashes").
 * The order decides the order of the program's globals, stacks and
 * functions, and it does not depend on where a file is, so a definition
 * moved to another namespace builds the same binary.
 *
 * A qualified name that names nothing is reported here (E007), with its
 * namespace, when a program is built: the checker would otherwise take
 * "scene.write" for the builtin once scene.write is gone. A plain name
 * that names nothing may be a builtin or a type variable, which the
 * checker knows.
 *
 * Decision: "it" is taken as bound in every block written as an argument
 * without names of its own for ordinary lookup. Only a unary callback binds
 * the name for namespace alias collisions. The checker binds it when the block
 * takes one parameter, which only types tell. So that the two never read
 * an "it" differently, no definition may be named it (lang/names.c); a
 * namespace named "it" referred to from a block of no parameters is the
 * one case left, and it is then an unresolved name, said.
 *
 * Bounded recursion (Tier B): as deep as the tree the parser bounded. A
 * walk never enters another definition's. */
#include <stdio.h>
#include <string.h>
#include "lang/check.h"

enum block_parameter { BLOCK_NONE, BLOCK_SLOT, BLOCK_IT };

struct resolver {
    struct checker* ck;
    struct unit*    u;
    resolve_edge_fn edge;
    void*           edge_arg;
    int             report;                /* report unresolved names and missing implementations */
    bool            source_operand;        /* resolve a name without adding executable code */
    int             quiet;                 /* a reference adds nothing to the program */
    bool            declaration;           /* the definition walked is a builtin's declaration */
    uint32_t        ns;                    /* the namespace of the definition being walked */
    uint32_t        locals[POSITIONS_MAX]; /* each visible binding node, in order */
    uint32_t        local_count;
    uint32_t        aliases[NS_MAX]; /* visible namespaces, each bound by its last word */
    uint32_t        alias_count;
    uint32_t        tparams; /* the parameters of the generic type being walked, N_TNAMEs, or 0 */
};

static const struct node* at(const struct resolver* rs, uint32_t n) {
    return &rs->u->nodes[n];
}

static const char* text(const struct resolver* rs, uint32_t tok) {
    return rs->u->src + rs->u->toks[tok].off;
}

static uint32_t length(const struct resolver* rs, uint32_t tok) {
    return rs->u->toks[tok].len;
}

/* ---- the program -------------------------------------------------------- */

static uint32_t* bare_slot(struct checker* ck, uint32_t tok) {
    const struct tok* t = &ck->u->toks[tok];
    const char*       s = ck->u->src + t->off;
    uint32_t          h = 2166136261u;
    for (uint32_t i = 0; i < t->len; i++) {
        h = (h ^ (uint8_t)s[i]) * 16777619u;
    }
    /* Bound: at most DEFS_MAX entries in NAMES_MAX slots, twice as many. */
    for (uint32_t i = 0; i < NAMES_MAX; i++) {
        uint32_t* slot = &ck->bare[(h + i) & (NAMES_MAX - 1)];
        if (*slot == 0) {
            return slot;
        }
        const struct tok* o = &ck->u->toks[ck->defs[*slot].tok];
        if (o->len == t->len && memcmp(ck->u->src + o->off, s, t->len) == 0) {
            return slot;
        }
    }
    return NULL; /* unreachable */
}

void program_add(struct checker* ck, uint32_t d) {
    if (ck->defs[d].kind == D_VARIANT) {
        d = ck->defs[d].owner;
    }
    struct def* def = &ck->defs[d];
    if (def->in_prog) {
        return;
    }
    def->in_prog = 1;
    /* How many definitions of the program so far have this bare name: the
     * emitted C names the second "2_name" (lang/emit.c). Decision: not a
     * named type, which the C writes as its structure and never by a name,
     * so that naming a type changes no other definition's C name. */
    uint32_t* slot = type_def_named(ck, d) ? NULL : bare_slot(ck, def->tok);
    if (slot != NULL) {
        def->same = *slot != 0 ? ck->defs[*slot].same + 1 : 0;
        *slot = d;
    }
    if (def->kind == D_GLOBAL)
        def->program_index = ck->prog_count;
    ck->prog[ck->prog_count++] = d; /* bounded by DEFS_MAX: each definition once */
}

/* ---- scopes ------------------------------------------------------------- */

static uint32_t alias_ns(const struct resolver* rs, const char* s, uint32_t len) {
    for (uint32_t i = rs->alias_count; i; i--) {
        uint32_t    ns = rs->aliases[i - 1];
        const char* name = rs->u->paths + rs->u->nss[ns].name;
        if (strlen(name) == len && !memcmp(name, s, len))
            return ns;
    }
    return 0;
}

/* Record the exact local scope on its syntax nodes. Projection can ask
 * which bindings reach a block without repeating the resolver's scope rules. */
static uint32_t scope_head(const struct resolver* rs) {
    return rs->local_count ? rs->locals[rs->local_count - 1] : 0;
}

static void bind(struct resolver* rs, uint32_t n) {
    struct node* e = &rs->u->nodes[n];
    e->d = scope_head(rs);
    int implicit = e->kind == N_BLOCK;
    if (rs->alias_count && (!implicit || (e->flags & NF_BLOCK_IT))) {
        const char* name = implicit ? "it" : text(rs, e->tok);
        uint32_t    len = implicit ? 2 : length(rs, e->tok);
        if (alias_ns(rs, name, len))
            check_error(rs->ck, 6, "Duplicate", "%.*s is already bound", (int)len, name);
    }
    if (!implicit)
        rs->u->tok_def[e->tok] = 0;
    if (rs->local_count < POSITIONS_MAX)
        rs->locals[rs->local_count++] = n;
}

/* An implicit slot preserves historical local positions. A unary callback
 * also binds its name, so an explicit namespace alias can collide with it. */
static uint32_t local_index(const struct resolver* rs, const char* s, uint32_t len, int alias) {
    for (uint32_t i = rs->local_count; i > 0; i--) {
        const struct node* e = at(rs, rs->locals[i - 1]);
        if (e->kind == N_BLOCK) {
            if ((!alias || (e->flags & NF_BLOCK_IT)) && len == 2 && !memcmp(s, "it", 2))
                return i;
        } else if (length(rs, e->tok) == len && !memcmp(text(rs, e->tok), s, len)) {
            return i;
        }
    }
    return 0;
}

/* ---- the rule ----------------------------------------------------------- */

/* Ordinary lookup preserves the historical binding positions and full names
 * of nameless callbacks. Explicit aliases only collide with a unary callback parameter. */
static uint32_t is_local(const struct resolver* rs, const char* s, uint32_t len) {
    return local_index(rs, s, len, 0);
}

/* Whether d is a unit and nothing else: a constant with a lower-case name,
 * which is named only after a number (lang.md 2, "Units"). */
static int unit_alone(const struct resolver* rs, uint32_t d) {
    return rs->ck->defs[d].kind == D_CONST && rs->u->toks[rs->ck->defs[d].tok].kind == T_LOWER;
}

/* The definition named s, from the namespace being walked outward. unit:
 * the name stands after a number. Anywhere else a unit alone is passed
 * over, so that it hides nothing there: with the prelude's unit byte in
 * sight, "byte" is still the type and the conversion, and a function m
 * of an outer namespace is still called under a unit m. */
static uint32_t lookup_up(struct resolver* rs, const char* s, uint32_t len, int unit) {
    for (uint32_t ns = rs->ns; ns != 0; ns = rs->u->nss[ns].parent) {
        uint32_t d = names_find(rs->ck, ns, s, len);
        if (d != 0 && rs->declaration && !def_is_prelude(rs->ck, d)) {
            /* a builtin's declaration reads the prelude alone: a text's
             * own type T, in the one root with it, is not the T of
             * "fn send ch wchan T, v T -> bool" */
            continue;
        }
        if (d != 0 && (unit || !unit_alone(rs, d))) {
            return d;
        }
    }
    return 0;
}

/* What the name at tok names with no qualifier before it, where it
 * stands: after a number (unit) or not. Where no number stands and
 * nothing else has the name, no builtin and no type word either, it is
 * the unit of that name, for the checker to say that a unit is named
 * after a number (lang/expr.c check_name). The reader, plain_name and
 * unit_ref, and the writer of the short form, keep_of, both ask here, so
 * that a short form reads back as what was written. */
static uint32_t plain_lookup(struct resolver* rs, uint32_t tok, int unit) {
    const char* s = text(rs, tok);
    uint32_t    len = length(rs, tok);
    uint32_t    d = lookup_up(rs, s, len, unit);
    /* Preserve the binding of a unit called sourceof in existing drafts. */
    if (d == 0 && !unit && rs->u->toks[tok].kind == T_LOWER
        && (!sys_lookup(s, len) || tok_is(rs->ck, tok, "sourceof")) && !type_word_at(rs->ck, tok))
    {
        d = lookup_up(rs, s, len, 1);
    }
    return d;
}

enum head { HEAD_NONE, HEAD_DEF, HEAD_NS };

/* Lookup without input aliases, also the baseline for short projection. A
 * unit alone is no definition here: it has no fields to name. */
static enum head ordinary_head(struct resolver* rs, const char* s, uint32_t len, uint32_t* ns_out) {
    for (uint32_t ns = rs->ns; ns != 0; ns = rs->u->nss[ns].parent) {
        uint32_t d = names_find(rs->ck, ns, s, len);
        if (d != 0 && !unit_alone(rs, d)) {
            return HEAD_DEF;
        }
        uint32_t child = ns_child(rs->u, ns, s, len);
        if (child != 0) {
            *ns_out = child;
            return HEAD_NS;
        }
    }
    return HEAD_NONE;
}

static enum head head_lookup(struct resolver* rs, const char* s, uint32_t len, uint32_t* ns_out) {
    *ns_out = alias_ns(rs, s, len);
    return *ns_out ? HEAD_NS : ordinary_head(rs, s, len, ns_out);
}

/* The shortest namespace suffix that resolves back to ns. */
static uint8_t keep_prefix(struct resolver* rs, uint32_t ns, int lower) {
    uint8_t count = 0;
    for (; ns > NS_ROOT; ns = rs->u->nss[ns].parent) {
        count++;
        const char* head = rs->u->paths + rs->u->nss[ns].name;
        uint32_t    len = (uint32_t)strlen(head);
        uint32_t    found = 0;
        if (!(lower && is_local(rs, head, len)) && ordinary_head(rs, head, len, &found) == HEAD_NS
            && found == ns)
        {
            return count;
        }
    }
    return REF_KEEP_FULL;
}

/* Whether the word at tok is the letter of a parameter of the generic
 * type being walked: bare, it is the parameter there, whatever definition
 * has the name (type_param), so a reference to that definition keeps a
 * qualifier, "type Box T = rec v T, w lib.T". */
static int param_letter(const struct resolver* rs, uint32_t tok) {
    if (length(rs, tok) != 1) {
        return 0;
    }
    for (uint32_t v = rs->tparams; v != 0; v = at(rs, v)->next) {
        if (text(rs, at(rs, v)->tok)[0] == text(rs, tok)[0]) {
            return 1;
        }
    }
    return 0;
}

/* How many words of d's namespace the short form writes before the name
 * here: none when the plain rule finds d, else the fewest trailing words
 * whose first resolves, by the rule, to the namespace it is; REF_KEEP_FULL
 * when no such form reads back as d, a root definition under a local or a
 * nearer definition of its name, a namespace whose first word something
 * nearer has: the short form is then the full name, with its "@". lower:
 * the name could be a field, so a local hides a first word of its name.
 * fields: a field follows the name, "count.n", so the bare name is read
 * as the first word of a dotted name, where a namespace named count
 * nearer than the definition would win. unit: the name stands after a
 * number, which decides what the bare name would be read as, whatever d
 * is. The full form writes every word. */
static uint8_t keep_of(
    struct resolver* rs, uint32_t d, uint32_t tok, int lower, int fields, int unit) {
    uint32_t other = 0;
    if (plain_lookup(rs, tok, unit) == d && !(lower && is_local(rs, text(rs, tok), length(rs, tok)))
        && !(fields && ordinary_head(rs, text(rs, tok), length(rs, tok), &other) != HEAD_DEF)
        && !param_letter(rs, tok))
    {
        return 0;
    }
    return keep_prefix(rs, rs->ck->defs[d].ns, lower);
}

/* What a quiet walk resolves (resolve_quiet): its work list, each
 * definition marked resolved as it is added and so added once, DEFS_MAX at
 * most. One compile at a time, so the table is static. */
static uint32_t quiet_defs[DEFS_MAX];
static uint32_t quiet_count;

static void quiet_add(struct checker* ck, uint32_t d) {
    if (ck->defs[d].kind == D_VARIANT) {
        d = ck->defs[d].owner;
    }
    if (!ck->defs[d].resolved) {
        ck->defs[d].resolved = 1;
        quiet_defs[quiet_count++] = d;
    }
}

/* Both an explicit name and the implicit printers are program dependencies. */
static void reach(struct resolver* rs, uint32_t d) {
    if (rs->source_operand)
        return;
    if (rs->quiet && !rs->edge) {
        /* what d names is resolved too, since the checker reads through
         * it: a type's structure, a count's constant */
        quiet_add(rs->ck, d);
        return;
    }
    if (rs->edge != NULL) {
        uint32_t owner = rs->ck->defs[d].owner;
        rs->edge(rs->edge_arg, rs->ck->def, owner != 0 ? owner : d);
    }
    if (!rs->quiet)
        program_add(rs->ck, d);
}

/* The name at tok of node n names d by the rule. hidden: a local of that
 * name is in scope, so the name is the local's and refers to nothing: d is
 * recorded and not reached. fields: a field of its value follows it.
 * unit: the name stands after a number. */
static void refer(
    struct resolver* rs,
    uint32_t         n,
    uint32_t         tok,
    uint32_t         d,
    int              hidden,
    int              lower,
    int              fields,
    int              unit) {
    rs->u->tok_def[tok] = d;
    if (d == 0 || hidden) {
        return;
    }
    reach(rs, d);
    rs->u->ref_ns[n] = (uint16_t)rs->ck->defs[d].ns;
    rs->u->ref_keep[n] = keep_of(rs, d, tok, lower, fields, unit);
}

/* The name at tok refers to nothing in this unit. A stored model may hold
 * only part of its tree, so ask the graph whether the tree agrees. A word
 * that is a builtin or a type passes over a unit of its name, as
 * plain_lookup does. A builtin's declaration is no stored text. */
static void absent(struct resolver* rs, uint32_t qual, uint32_t tok, int unit) {
    if (!rs->u->bound || rs->declaration)
        return;
    int word = rs->u->toks[tok].kind != T_LOWER || sys_lookup(text(rs, tok), length(rs, tok))
            || type_word_at(rs->ck, tok);
    graph_absent(rs->u->bound, rs->ns, qual, tok, unit || qual || !word);
}

/* print expands to the prelude's printers, which no text names
 * (lang/ccall.c): a program that prints reaches them. */
static void reach_printers(struct resolver* rs) {
    static const char* const printers[] = {
        "printbytes", "printint", "printuint", "printfloat", "printbool", "printflush",
    };
    for (uint32_t i = 0; i < sizeof printers / sizeof printers[0]; i++) {
        uint32_t d = names_find(rs->ck, NS_ROOT, printers[i], (uint32_t)strlen(printers[i]));
        if (d != 0) {
            reach(rs, d);
        }
    }
}

/* A name with no qualifier: a local, a definition by the rule, a builtin
 * or nothing, which the checker tells apart and reports. fields: a field
 * of its value follows it. */
static void plain_name(struct resolver* rs, uint32_t n, uint32_t tok, int fields) {
    const char* s = text(rs, tok);
    uint32_t    len = length(rs, tok);
    int         lower = rs->u->toks[tok].kind == T_LOWER;
    uint32_t    local = lower ? is_local(rs, s, len) : 0;
    int         hidden = local != 0;
    uint32_t    d = plain_lookup(rs, tok, 0);
    rs->u->tok_local[tok] = (uint16_t)local;
    refer(rs, n, tok, d, hidden, lower, fields, 0);
    if (d == 0 && !hidden)
        absent(rs, 0, tok, 0);
    if (d == 0 && !hidden && len == 5 && memcmp(s, "print", 5) == 0) {
        reach_printers(rs);
    }
}

static uint32_t namespace_head(struct resolver* rs, uint32_t tok) {
    if (rs->u->toks[tok].full) {
        return ns_child(rs->u, NS_ROOT, text(rs, tok), length(rs, tok));
    }
    uint32_t ns = 0;
    return head_lookup(rs, text(rs, tok), length(rs, tok), &ns) == HEAD_NS ? ns : 0;
}

/* The namespace a qualifier names: its first word by the rule, or for a
 * full name a child of the root, and each word after it a child. 0 when
 * it names none. Its words are no references. */
static uint32_t qualifier_ns(struct resolver* rs, uint32_t qual) {
    for (uint32_t q = qual; q != 0; q = at(rs, q)->next) {
        rs->u->tok_def[at(rs, q)->tok] = 0;
    }
    uint32_t ns = namespace_head(rs, at(rs, qual)->tok);
    for (uint32_t q = at(rs, qual)->next; q != 0 && ns != 0; q = at(rs, q)->next) {
        ns = ns_child(rs->u, ns, text(rs, at(rs, q)->tok), length(rs, at(rs, q)->tok));
    }
    return ns;
}

/* Whether namespace m is n or one under it. */
static bool ns_within(const struct unit* u, uint32_t m, uint32_t n) {
    /* Bound: one turn per level of the namespace, at most NS_DEPTH_MAX. */
    for (uint32_t i = 0; m != 0 && i <= NS_DEPTH_MAX; i++) {
        if (m == n) {
            return true;
        }
        m = u->nss[m].parent;
    }
    return false;
}

/* What a name of nothing is read as (unresolved): a reference; a use
 * path, all of whose words name namespaces and whose first word a local
 * hides (bind_use); or a word that no name resolves, "cap @Memory"
 * (kind_word). */
enum unresolved_as { AS_NAME, AS_USE, AS_NEVER };

/* Whether a definition of the namespace being walked, or of one under it,
 * can still supply the name of nothing at tok with its qualifier qual and
 * the namespace its alias stands for, prefix (lang.md 5, E007). It reads
 * lookup as it resolves today: a namespace the writer could add to shadow
 * what the first word reaches is not counted. Every rule below is E028's:
 * a namespace and a definition of its parent, a unit or a root's declared
 * builtin among them (names_entry), never share a name.
 * - Never, for a word no name resolves, or a qualified name or a use path
 *   in a text, which can make no namespace.
 * - The first word decides where the walk begins: an alias's namespace;
 *   for a full name the root's child, or the root for a word of the root
 *   itself; otherwise what the word names by the rule. A definition, or
 *   in a use path a local, makes the name final. A word that names nothing
 *   yet is pending unless a definition of the walked namespace has its
 *   name, and for a full name unless the walk is in the root.
 * - The qualifier's words are walked as far as namespaces exist; a word
 *   that names a definition there makes the name final.
 * - The last word: a use path's that names a definition, or another
 *   name's that names a namespace, makes the name final.
 * - Else the name is pending when the walk ends in the walked namespace or
 *   under it. */
static bool unresolved_pending(
    struct resolver* rs, uint32_t qual, uint32_t tok, uint32_t prefix, enum unresolved_as as) {
    uint32_t    head = qual != 0 ? at(rs, qual)->tok : tok;
    uint32_t    q = qual != 0 ? at(rs, qual)->next : 0;
    const char* s = text(rs, head);
    uint32_t    len = length(rs, head);
    uint32_t    ns = 0;
    if (as == AS_NEVER || ((qual != 0 || as == AS_USE) && rs->u->has_text)) {
        return false; /* no name resolves there; a text can make no namespace */
    }
    if (prefix != 0) {
        ns = prefix;
    } else if (rs->u->toks[head].full) {
        ns = qual != 0 ? ns_child(rs->u, NS_ROOT, s, len) : NS_ROOT;
        if (ns == 0) {
            /* a namespace of the root's still to be made, unless a root
             * definition has its name (E028) */
            return rs->ns == NS_ROOT && names_entry(rs->ck, NS_ROOT, s, len) == 0;
        }
    } else if (
        (as == AS_USE && local_index(rs, s, len, 1) != 0)
        || ordinary_head(rs, s, len, &ns) == HEAD_DEF)
    {
        return false;
    } else if (ns == 0) {
        /* a namespace under the walked one still to be made, unless one of
         * its definitions, a unit among them, has the name (E028) */
        return names_entry(rs->ck, rs->ns, s, len) == 0;
    }
    /* Bound: one turn per word of the qualifier. */
    for (; q != 0; q = at(rs, q)->next) {
        const char* w = text(rs, at(rs, q)->tok);
        uint32_t    wlen = length(rs, at(rs, q)->tok);
        uint32_t    child = ns_child(rs->u, ns, w, wlen);
        if (child == 0) {
            /* a word of ns's definitions, a unit's too, takes no namespace (E028) */
            return names_entry(rs->ck, ns, w, wlen) == 0 && ns_within(rs->u, ns, rs->ns);
        }
        ns = child;
    }
    const char* last = text(rs, tok);
    uint32_t    last_len = length(rs, tok);
    if (as == AS_USE ? names_entry(rs->ck, ns, last, last_len) != 0
                     : ns_child(rs->u, ns, last, last_len) != 0)
    {
        /* a use path's last word names a namespace, which a definition of
         * that name forbids; a name's names a definition, which a namespace
         * of that name forbids (E028) */
        return false;
    }
    return ns_within(rs->u, ns, rs->ns);
}

/* E007 for the qualified or full name at tok, which names no definition,
 * read as as says (enum unresolved_as). */
static void unresolved(
    struct resolver* rs, uint32_t qual, uint32_t tok, int required, enum unresolved_as as) {
    uint32_t qual0 = qual; /* the loop below moves qual past an alias */
    uint32_t prefix = 0;
    if (qual && !rs->u->toks[at(rs, qual)->tok].full) {
        uint32_t head = at(rs, qual)->tok;
        prefix = alias_ns(rs, text(rs, head), length(rs, head));
        rs->u->nodes[qual].d = prefix; /* preserve a missing member when erasing its input alias */
    }
    if (qual && as == AS_NAME) {
        /* A draft can name an existing namespace followed by a missing member.
         * Remember how much of its qualifier a namespace move can carry. */
        uint32_t ns = namespace_head(rs, at(rs, qual)->tok);
        for (uint32_t q = qual; q && ns;) {
            _Static_assert(NS_MAX <= UINT16_MAX, "qualifier namespace index");
            rs->u->nodes[q].qualifier_ns = (uint16_t)ns;
            q = at(rs, q)->next;
            if (q)
                ns = ns_child(rs->u, ns, text(rs, at(rs, q)->tok), length(rs, at(rs, q)->tok));
        }
    }
    char     name[DEF_STR_MAX + 1];
    uint32_t len = 0;
    if (as == AS_NAME)
        absent(rs, qual0, tok, 1);
    if (!rs->report && !required) {
        return;
    }
    name[0] = 0;
    if (prefix) {
        name[0] = '@';
        ns_str(rs->u, prefix, name + 1, sizeof name - 2);
        len = (uint32_t)strlen(name);
        name[len++] = '.';
        name[len] = 0;
        qual = at(rs, qual)->next;
    } else if (rs->u->toks[qual != 0 ? at(rs, qual)->tok : tok].full) {
        name[len++] = '@';
        name[len] = 0;
    }
    for (uint32_t q = qual; q != 0; q = at(rs, q)->next) {
        int n = snprintf(
            name + len,
            sizeof name - len,
            "%.*s.",
            (int)length(rs, at(rs, q)->tok),
            text(rs, at(rs, q)->tok));
        if (n < 0 || (uint32_t)n >= sizeof name - len) {
            break;
        }
        len += (uint32_t)n;
    }
    check_unresolved(
        rs->ck,
        unresolved_pending(rs, qual0, tok, prefix, as),
        "%s%.*s",
        name,
        tok_len(rs->ck, tok),
        text(rs, tok));
}

/* Bind paths left to right, resolving each target before its own binding
 * becomes visible. A directive adds no definition to the program. */
static void bind_use(struct resolver* rs, uint32_t decl) {
    for (uint32_t p = at(rs, decl)->a; p; p = at(rs, p)->next) {
        struct node* path = &rs->u->nodes[p];
        uint32_t     tok = path->tok;
        const char*  name = text(rs, tok);
        uint32_t     len = length(rs, tok);
        uint32_t     first = path->a ? at(rs, path->a)->tok : tok;
        uint32_t     ns = 0;
        if (rs->u->toks[first].full || !local_index(rs, text(rs, first), length(rs, first), 1)) {
            ns = path->a ? ns_child(rs->u, qualifier_ns(rs, path->a), name, len)
                         : namespace_head(rs, tok);
        }
        if (!ns) {
            unresolved(rs, path->a, tok, 1, AS_USE);
            continue;
        }
        if (local_index(rs, name, len, 1) || alias_ns(rs, name, len)) {
            check_error(rs->ck, 6, "Duplicate", "%.*s is already bound", (int)len, name);
            continue;
        }
        path->qualifier_ns = (uint16_t)ns;
        path->d = 0;
        /* A structural edit probes with absolute use paths. Record which
         * suffixes still denote the same target before adding this alias. */
        if (rs->u->toks[first].full) {
            uint32_t bit = 1;
            for (uint32_t k = ns; k > NS_ROOT; k = rs->u->nss[k].parent, bit <<= 1) {
                const char* word = rs->u->paths + rs->u->nss[k].name;
                uint32_t    found;
                if (head_lookup(rs, word, (uint32_t)strlen(word), &found) == HEAD_NS && found == k)
                    path->d |= bit;
            }
        }
        /* At most one visible binding for each namespace's leaf. */
        rs->aliases[rs->alias_count++] = ns;
    }
}

/* A full name of one word, "@print": the root's definition of that name,
 * whatever is nearer, and never a local. fields: a field of its value
 * follows it. */
static void root_name(struct resolver* rs, uint32_t n, uint32_t tok, int fields) {
    uint32_t d = names_find(rs->ck, NS_ROOT, text(rs, tok), length(rs, tok));
    rs->u->toks[tok].qual = 1;
    refer(rs, n, tok, d, 0, rs->u->toks[tok].kind == T_LOWER, fields, 0);
    if (d == 0) {
        unresolved(rs, 0, tok, 0, AS_NAME);
    }
}

/* A name of node n at tok, with its qualifier or 0. */
static void name_ref(struct resolver* rs, uint32_t n, uint32_t tok, uint32_t qual) {
    if (qual == 0) {
        if (rs->u->toks[tok].full) {
            root_name(rs, n, tok, 0);
        } else {
            plain_name(rs, n, tok, 0);
        }
        return;
    }
    uint32_t ns = qualifier_ns(rs, qual);
    uint32_t d = ns != 0 ? names_find(rs->ck, ns, text(rs, tok), length(rs, tok)) : 0;
    refer(rs, n, tok, d, 0, rs->u->toks[tok].kind == T_LOWER, 0, 0);
    if (d == 0) {
        unresolved(rs, qual, tok, 0, AS_NAME);
    }
}

/* The unit of a number, "12ms" (lang.md 2, "Units"): a name by the rule
 * that no local hides, since nothing but a definition's name stands
 * directly after a number; qualified or full as any reference is. What it
 * names, a constant or not, is the checker's to say. */
static void unit_ref(struct resolver* rs, uint32_t n) {
    uint32_t tok = at(rs, n)->tok;
    uint32_t qual = at(rs, n)->a;
    uint32_t d;
    int      named = qual != 0 || rs->u->toks[tok].full;
    if (qual != 0) {
        uint32_t ns = qualifier_ns(rs, qual);
        d = ns != 0 ? names_find(rs->ck, ns, text(rs, tok), length(rs, tok)) : 0;
    } else if (rs->u->toks[tok].full) {
        d = names_find(rs->ck, NS_ROOT, text(rs, tok), length(rs, tok));
        rs->u->toks[tok].qual = 1;
    } else {
        d = plain_lookup(rs, tok, 1);
    }
    rs->u->tok_local[tok] = 0;
    refer(rs, n, tok, d, 0, 0, 0, 1);
    if (d == 0 && named) {
        unresolved(rs, qual, tok, 0, AS_NAME);
    } else if (d == 0) {
        absent(rs, 0, tok, 1);
    }
}

/* The word after cap, Memory, Channel, Any, Display or Input, is a capability kind by its
 * text (lang/types.c resolve_cap_name) and never a name: a type Memory in
 * sight does not make "cap Memory" a reference to it. */
static void kind_word(struct resolver* rs, uint32_t n) {
    if (n == 0) {
        return;
    }
    rs->u->tok_def[at(rs, n)->tok] = 0;
    for (uint32_t q = at(rs, n)->a; q != 0; q = at(rs, q)->next) {
        rs->u->tok_def[at(rs, q)->tok] = 0;
    }
    /* "cap @Memory": a kind has no full name. What is no name after cap,
     * "cap buffer T", is the checker's to refuse. */
    int name = at(rs, n)->kind == N_TNAME || at(rs, n)->kind == N_NAME;
    if (name && rs->u->toks[at(rs, n)->a != 0 ? at(rs, at(rs, n)->a)->tok : at(rs, n)->tok].full) {
        unresolved(rs, at(rs, n)->a, at(rs, n)->tok, 0, AS_NEVER);
    }
}

static int tok_word(const struct resolver* rs, uint32_t tok, const char* word) {
    return length(rs, tok) == strlen(word) && memcmp(text(rs, tok), word, strlen(word)) == 0;
}

/* Whether the builtin s, which a call's head names, reads a
 * type from its arguments, as the checker's type_from_exprs does
 * (lang/call.c): channel, endpoint, decode, load and the empty values
 * buffer and arr. 0 for no, 1 when the type is the first argument, 2 when
 * a count may stand before it, as after arr and buffer in a type
 * (buffer Item, buffer n Item, arr n Item). */
static int types_follow(uint32_t s) {
    if (s == 0) {
        return 0;
    }
    switch (sys_at(s)->special) {
        case SB_CHANNEL:
        case SB_SPLIT:
        case SB_DECODE:
        case SB_DISPLAYINFO:
        case SB_FRAMES:
        case SB_INPUTS:
        case SB_LOAD:        return 1;
        case SB_EMPTY:       return 2;
        default:             return 0;
    }
}

static void     walk(struct resolver* rs, uint32_t n);
static void     walk_list(struct resolver* rs, uint32_t n);
static uint32_t type_run(struct resolver* rs, uint32_t a, int counted);

/* Whether the word at tok is a parameter of the generic type being walked,
 * "type Box T = rec v T": its letter, with no qualifier and no "@". It is
 * the parameter whatever definition has its name, as a local hides one. */
static int type_param(const struct resolver* rs, uint32_t tok, uint32_t qual) {
    return qual == 0 && !rs->u->toks[tok].full && param_letter(rs, tok);
}

/* Whether the argument a, where a type is written as an expression, is a
 * type in parentheses: the parser made it a call (lang/parse.c parse_atom). */
static int paren_type_arg(const struct resolver* rs, uint32_t a) {
    return a != 0 && at(rs, a)->kind == N_CALL && at(rs, at(rs, a)->a)->kind == N_NAME;
}

/* A type in parentheses where a type is written as an expression, the
 * N_CALL at n, as the checker's paren_type reads it (lang/call.c): a
 * generic type's name and its arguments, "(Pair int (opt str))", each
 * argument one word or a type in parentheses; or, as an argument of one, a
 * type word and what it takes, "(opt str)", "(arr 4 byte)". Every node is
 * walked once. */
static void paren_type(struct resolver* rs, uint32_t n) {
    uint32_t head = at(rs, n)->a;
    uint32_t tok = at(rs, head)->tok;
    uint32_t args = at(rs, n)->b;
    int      word = rs->u->toks[tok].kind == T_LOWER && at(rs, head)->a == 0;
    walk(rs, head);
    if (word) {
        rs->u->tok_local[tok] = 0; /* the word, not a local of its name */
    }
    if (word && rs->u->tok_def[tok] == 0) {
        if (tok_word(rs, tok, "cap") && args != 0 && at(rs, args)->kind == N_NAME) {
            int program = !at(rs, args)->a && tok_word(rs, at(rs, args)->tok, "prog");
            kind_word(rs, args);
            args = at(rs, args)->next;
            if (program)
                args = type_run(rs, args, 0);
        } else {
            args = type_run(rs, args, tok_word(rs, tok, "arr") || tok_word(rs, tok, "buffer"));
        }
        walk_list(rs, args); /* what the checker refuses after the type */
        return;
    }
    /* Bound: one turn per argument. */
    for (uint32_t a = args; a != 0; a = at(rs, a)->next) {
        if (paren_type_arg(rs, a)) {
            paren_type(rs, a);
            continue;
        }
        walk(rs, a);
        if (at(rs, a)->kind == N_NAME && at(rs, a)->a == 0
            && rs->u->toks[at(rs, a)->tok].kind == T_LOWER)
        {
            rs->u->tok_local[at(rs, a)->tok] = 0; /* a type word */
        }
    }
}

/* Whether the argument a, which walk has resolved, is a count after arr or
 * buffer: a literal, or a name of a constant (lang/const.c
 * const_is_count, which the checker asks of the same node). */
static int count_arg(struct resolver* rs, uint32_t a) {
    if (at(rs, a)->kind == N_INT) {
        return 1;
    }
    if (at(rs, a)->kind != N_NAME || rs->u->toks[at(rs, a)->tok].kind != T_UPPER) {
        return 0;
    }
    uint32_t d = rs->u->tok_def[at(rs, a)->tok];
    return d != 0 && d != UINT32_MAX && rs->ck->defs[d].kind == D_CONST;
}

/* Whether the argument a, after arr or buffer and not yet walked, is meant
 * as the count though it is none, as the checker's const_miscount says: a
 * lower-case name with no qualifier that is no type word, which no type
 * is, before an argument that begins a type, a type's name or a type
 * word. An upper-case name that finds a constant by the rule begins none
 * (lang/const.c type_begins says why); one with a qualifier or a full name,
 * "lib.DEPTH" or "@DEPTH", is taken to begin one, since only its walk
 * resolves it, so that the two passes read such a run apart, which changes
 * nothing: the checker refuses item either way, with one message, and every
 * argument is walked once. */
static int miscount_arg(struct resolver* rs, uint32_t a) {
    const struct node* x = at(rs, a);
    if (x->kind != N_NAME || x->a != 0 || rs->u->toks[x->tok].kind != T_LOWER
        || rs->u->toks[x->tok].full || type_word_at(rs->ck, x->tok) || x->next == 0)
    {
        return 0;
    }
    const struct node* y = at(rs, x->next);
    uint32_t           kind = rs->u->toks[y->tok].kind;
    if (y->kind != N_NAME) {
        return 0;
    }
    if (kind == T_UPPER) {
        uint32_t d =
            y->a == 0 && !rs->u->toks[y->tok].full
                ? lookup_up(rs, text(rs, y->tok), length(rs, y->tok), 0)
                : 0;
        return d == 0 || rs->ck->defs[d].kind != D_CONST;
    }
    return kind == T_LOWER && y->a == 0 && !rs->u->toks[y->tok].full
        && type_word_at(rs->ck, y->tok);
}

/* The arguments that are one type written as an expression, from a: the
 * run the checker's type_from_exprs reads (lang/call.c), word for word.
 * A capability kind like Memory is a word. In cap prog T, keep
 * walking through the signature so T resolves in the caller. Returns the argument after the type.
 * Past the type, "cap OFF" is a local and a constant again ("load int cap OFF"). counted says that
 * a count may stand at a, as one may after arr and buffer: a literal or a
 * name walk finds a constant by is the count, anything else the element
 * type, so that in "channel arr Item DEPTH" the run is "arr Item" and in
 * "channel arr N Item" it is all three; where names are resolved, since
 * the text alone does not say which. A name miscount_arg takes is a count
 * too, which the checker refuses. A word of the run is the word whatever
 * local has its name (lang.md 2, "Types"), so it is no local's reference:
 * the hash writes it as the word (lang/hash.c put_name). */
static uint32_t type_run(struct resolver* rs, uint32_t a, int counted) {
    static const char* const cons[] = {
        "view",  "slice",  "ref",  "link", "opt", "wchan",
        "rchan", "packed", "task", "prog", "obj", "opened",
    };
    /* Bound: every turn consumes an argument or returns. */
    while (a != 0) {
        uint32_t next = at(rs, a)->next;
        if (counted) {
            counted = 0;
            if (at(rs, a)->kind == N_INT) {
                walk(rs, a); /* a unit after it, which the checker refuses of a count */
                a = next;    /* the count; the element type follows */
                continue;
            }
            if (miscount_arg(rs, a)) {
                walk(rs, a); /* meant as the count: the checker refuses it */
                a = next;
                continue;
            }
            const struct node* x = at(rs, a);
            if (x->kind == N_FIELD
                || (x->kind == N_NAME && (x->a != 0 || rs->u->toks[x->tok].kind == T_UPPER)))
            {
                walk(rs, a); /* a qualified name is one node once walked (walk_chain) */
                if (count_arg(rs, a)) {
                    a = next;
                    continue;
                }
                return next; /* the element type's name, or what the checker refuses */
            }
        }
        if (paren_type_arg(rs, a)) {
            paren_type(rs, a); /* a generic type's name and its arguments: the type's end */
            return next;
        }
        if (at(rs, a)->kind != N_NAME) {
            return a;
        }
        uint32_t tok = at(rs, a)->tok;
        int      qualified = at(rs, a)->a != 0;
        int      more = 0;
        walk(rs, a);
        if (rs->u->toks[tok].kind == T_LOWER && !qualified) {
            rs->u->tok_local[tok] = 0; /* the word, not a local of its name */
        }
        if (rs->u->toks[tok].kind != T_LOWER || qualified || rs->u->tok_def[tok] != 0) {
            return next; /* a type's name, or a definition, which the checker refuses */
        }
        for (uint32_t i = 0; i < sizeof cons / sizeof cons[0]; i++) {
            more |= tok_word(rs, tok, cons[i]);
        }
        if (more) {
            a = next; /* its argument is a type */
        } else if (tok_word(rs, tok, "arr") || tok_word(rs, tok, "buffer")) {
            a = next; /* a count, or its argument */
            counted = 1;
        } else if (tok_word(rs, tok, "cap")) {
            if (next == 0 || at(rs, next)->kind != N_NAME) {
                return next;
            }
            kind_word(rs, next);
            if (!at(rs, next)->a && tok_word(rs, at(rs, next)->tok, "prog")) {
                a = at(rs, next)->next;
                continue;
            }
            return at(rs, next)->next;
        } else {
            return next; /* a scalar, or no type: the checker's to say */
        }
    }
    return a;
}

static void walk_list(struct resolver* rs, uint32_t n) {
    for (; n != 0; n = at(rs, n)->next) {
        walk(rs, n);
    }
}

/* prog f, its argument walked as the name it is, by the rule a call's head
 * is: a function f names is marked, since it is a program the tree's check
 * holds to what a build refuses (lang/run.c run_tree). What is no
 * function is the checker's to refuse (lang/call.c check_prog). */
static void prog_named(struct resolver* rs, uint32_t args) {
    if (rs->source_operand)
        return; /* like reach: a source reference never adds a program requirement */
    if (args == 0 || at(rs, args)->next != 0 || at(rs, args)->kind != N_NAME
        || rs->u->tok_local[at(rs, args)->tok] != 0)
    {
        return;
    }
    uint32_t d = rs->u->tok_def[at(rs, args)->tok];
    if (d != 0 && d != UINT32_MAX && rs->ck->defs[d].kind == D_FN) {
        rs->ck->defs[d].named = 1;
    }
}

/* a.b.c with a lower word last: n is the outermost N_FIELD. When a is no
 * local and is a namespace by the rule, the words after it are its
 * children until one is a definition: that N_FIELD becomes the N_NAME of
 * a qualified name, and the fields after it stay fields of its value. A
 * word that is neither a child nor a definition becomes a qualified name
 * of nothing, which the checker reports with its namespace. */
static void walk_chain(struct resolver* rs, uint32_t n) {
    uint32_t depth = 0;
    uint32_t head = n;
    while (at(rs, head)->kind == N_FIELD) {
        head = at(rs, head)->a;
        depth++;
    }
    const struct node* h = at(rs, head);
    uint32_t           ns = 0;
    if (h->kind != N_NAME || h->a != 0 || rs->u->toks[h->tok].kind != T_LOWER) {
        walk(rs, head); /* fields of an expression's value */
        return;
    }
    if (rs->u->toks[h->tok].full) {
        /* "@count.n", "@lib.count.n": the first word is a definition of the
         * root, whose fields follow, or a namespace of it; one that is
         * neither is a full name of nothing */
        ns = ns_child(rs->u, NS_ROOT, text(rs, h->tok), length(rs, h->tok));
        if (ns == 0) {
            root_name(rs, head, h->tok, 1);
            return;
        }
    } else {
        const char* name = text(rs, h->tok);
        uint32_t    len = length(rs, h->tok);
        ns = alias_ns(rs, name, len);
        if (local_index(rs, name, len, ns != 0)
            || (!ns && ordinary_head(rs, name, len, &ns) != HEAD_NS))
        {
            plain_name(rs, head, h->tok, 1); /* fields of a local, a global or nothing known */
            return;
        }
    }
    /* Bound: one turn per field of the chain, innermost first. */
    for (uint32_t i = 1; i <= depth; i++) {
        uint32_t f = n;
        for (uint32_t k = i; k < depth; k++) {
            f = at(rs, f)->a;
        }
        uint32_t tok = at(rs, f)->tok;
        uint32_t child = ns_child(rs->u, ns, text(rs, tok), length(rs, tok));
        if (child != 0 && i < depth) {
            ns = child;
            continue;
        }
        uint32_t qual = chain_qualifier(rs->u, at(rs, f)->a);
        for (uint32_t q = qual; q != 0; q = at(rs, q)->next) {
            rs->u->tok_def[at(rs, q)->tok] = 0;
        }
        uint32_t d = names_find(rs->ck, ns, text(rs, tok), length(rs, tok));
        rs->u->nodes[f].kind = N_NAME;
        rs->u->nodes[f].a = qual;
        rs->u->toks[tok].qual = 1;
        refer(rs, f, tok, d, 0, 1, i < depth, 0);
        if (d == 0) {
            unresolved(rs, qual, tok, 0, AS_NAME);
        }
        return;
    }
    rs->u->tok_def[h->tok] = 0;
}

/* The definition the target of "spawn prog f" names, looked up by the rule
 * walk_chain follows and without a reference recorded: f, lib.f or @f.
 * 0 for a local, a field of a value, any other expression or nothing. */
static uint32_t target_def(struct resolver* rs, uint32_t n) {
    uint32_t depth = 0;
    uint32_t head = n;
    while (at(rs, head)->kind == N_FIELD) {
        head = at(rs, head)->a;
        depth++;
    }
    const struct node* h = at(rs, head);
    if (h->kind != N_NAME || rs->u->toks[h->tok].kind != T_LOWER) {
        return 0;
    }
    const char* name = text(rs, h->tok);
    uint32_t    len = length(rs, h->tok);
    uint32_t    ns = 0;
    if (h->a != 0) {
        /* a chain an earlier walk made a qualified name (walk_chain) */
        if (depth != 0) {
            return 0;
        }
        ns = qualifier_ns(rs, h->a);
        return ns != 0 ? names_find(rs->ck, ns, name, len) : 0;
    }
    if (rs->u->toks[h->tok].full) {
        if (depth == 0) {
            return names_find(rs->ck, NS_ROOT, name, len);
        }
        ns = ns_child(rs->u, NS_ROOT, name, len);
    } else {
        ns = alias_ns(rs, name, len);
        if (local_index(rs, name, len, ns != 0)) {
            return 0;
        }
        if (depth == 0) {
            return plain_lookup(rs, h->tok, 0);
        }
        if (!ns && ordinary_head(rs, name, len, &ns) != HEAD_NS) {
            return 0;
        }
    }
    /* Bound: one turn per field of the chain, innermost first. */
    for (uint32_t i = 1; i <= depth && ns != 0; i++) {
        uint32_t f = n;
        for (uint32_t k = i; k < depth; k++) {
            f = at(rs, f)->a;
        }
        uint32_t tok = at(rs, f)->tok;
        uint32_t child = ns_child(rs->u, ns, text(rs, tok), length(rs, tok));
        if (child != 0 && i < depth) {
            ns = child;
            continue;
        }
        return i == depth ? names_find(rs->ck, ns, text(rs, tok), length(rs, tok)) : 0;
    }
    return 0;
}

/* spawn prog f: the parser made f "prog f" (lang/parse.c prog_target).
 * Decision (lang.md 4, "Cells"): name lookup tells a program's
 * function from a value of type prog T, so where f names no function of
 * the tree, a local, a global or any other expression, the prog goes and
 * the value is spawned. A function's prog stays, for check_prog to hold
 * to a program's main. Run before the walk, on every walk of the
 * definition: once the prog is gone nothing is left to take. */
static void spawn_target(struct resolver* rs, uint32_t n) {
    uint32_t call = at(rs, n)->a;
    uint32_t holder = n; /* the node whose a is the prog: n, or the application */
    if (!(at(rs, call)->flags & NF_PROG_TARGET) && at(rs, call)->kind == N_CALL) {
        holder = call;
        call = at(rs, call)->a;
    }
    if (at(rs, call)->kind != N_CALL || !(at(rs, call)->flags & NF_PROG_TARGET)) {
        return;
    }
    uint32_t target = at(rs, call)->b;
    uint32_t d = target_def(rs, target);
    if (d != 0 && d != UINT32_MAX && rs->ck->defs[d].kind == D_FN && !rs->ck->defs[d].builtin) {
        return;
    }
    rs->u->nodes[holder].a = target;
}

/* A block's statements in a scope of their own. A nameless call argument
 * reserves a local slot, with an implicit parameter for a unary callback. */
static void walk_block(struct resolver* rs, uint32_t n, enum block_parameter implicit, int top) {
    const struct node* b = at(rs, n);
    uint32_t           mark = rs->local_count;
    uint32_t           alias = rs->alias_count;
    rs->u->nodes[n].d = scope_head(rs);
    for (uint32_t p = b->a; p != 0; p = at(rs, p)->next) {
        bind(rs, p);
    }
    if (implicit && b->a == 0) {
        if (implicit == BLOCK_IT)
            rs->u->nodes[n].flags |= NF_BLOCK_IT;
        bind(rs, n);
    }
    uint32_t statements = b->b;
    uint32_t uses = b->c;
    while (statements || uses) {
        uint32_t item = block_next_item(rs->u, &statements, &uses);
        if (at(rs, item)->kind == N_USE) {
            bind_use(rs, item);
        } else {
            walk(rs, item);
            if (top) {
                rs->ck->stmt++;
            }
        }
    }
    rs->alias_count = alias;
    rs->local_count = mark;
}

/* The names a let, an arm or a recv binds: no references. */
static void bind_names(struct resolver* rs, uint32_t names) {
    for (uint32_t p = names; p != 0; p = at(rs, p)->next) {
        bind(rs, p);
    }
}

/* The definition a declared signature names at the type node t, of any
 * kind, or 0. Named types resolve in ns, the namespace the signature is
 * written in, regardless of the caller's local imports. */
static uint32_t signature_def(struct resolver* rs, uint32_t ns, const struct node* t) {
    if (t->kind != N_TNAME) {
        return 0;
    }
    uint32_t saved_ns = rs->ns, saved_alias = rs->alias_count;
    rs->ns = ns;
    rs->alias_count = 0;
    uint32_t tok = t->tok;
    int      absolute = rs->u->toks[tok].full;
    uint32_t q = t->a ? qualifier_ns(rs, t->a) : NS_ROOT;
    uint32_t d = t->a || absolute ? names_find(rs->ck, q, text(rs, tok), length(rs, tok))
                                  : lookup_up(rs, text(rs, tok), length(rs, tok), 0);
    rs->ns = saved_ns;
    rs->alias_count = saved_alias;
    return d;
}

/* The type a declared signature names at the type node t: a D_TYPE, or 0. */
static uint32_t signature_type(struct resolver* rs, uint32_t ns, const struct node* t) {
    uint32_t d = signature_def(rs, ns, t);
    return d && rs->ck->defs[d].kind == D_TYPE ? d : 0;
}

/* Whether the type node t of a declared signature, which names no type, is
 * the signature's error: an upper-case name, written without a qualifier,
 * that is no type variable, a letter alone that names nothing
 * (lang/types.c resolve_type_app). The callee's check says that error
 * (E005, E009), so braces at the parameter say nothing more
 * (lang/call.c check_cons). */
static int signature_wrong(struct resolver* rs, uint32_t ns, const struct node* t) {
    const struct tok* k = &rs->u->toks[t->tok];
    if (t->kind != N_TNAME || k->kind != T_UPPER || t->a != 0 || k->full) {
        return 0;
    }
    return t->b != 0 || k->len != 1 || signature_def(rs, ns, t) != 0;
}

/* The type callee's parameter takes, from the declared signature, a named
 * type followed to what it names: a fn type where it takes a block. Stop at
 * a missing type or a cycle in an unchecked draft. */
static const struct node* param_type(struct resolver* rs, uint32_t callee, uint32_t param) {
    const struct node* type = at(rs, at(rs, param)->a);
    uint32_t           ns = rs->ck->defs[callee].ns;
    for (uint32_t i = 0; type->kind == N_TNAME && i < rs->ck->def_count; i++) {
        uint32_t d = signature_type(rs, ns, type);
        if (!d)
            break;
        ns = rs->ck->defs[d].ns;
        type = at(rs, at(rs, rs->ck->defs[d].node)->a);
    }
    return type;
}

/* Whether the argument at n is braces that construct a value where a
 * parameter takes one: a construction that names no type, or a block the
 * parser could not tell from one, "{ }" or "{ a = 1 }", with no parameters
 * and no use (lang/parse.c parse_bare_cons). */
static int bare_braces(const struct resolver* rs, uint32_t n) {
    const struct node* e = at(rs, n);
    if (e->kind == N_CONS) {
        return (e->flags & NF_CONS_BARE) != 0;
    }
    if (e->kind != N_BLOCK || e->a != 0 || e->c != 0) {
        return 0;
    }
    if (e->b == 0) {
        return 1;
    }
    const struct node* s = at(rs, e->b);
    if (s->next != 0 || s->kind != N_ASSIGN) {
        return 0;
    }
    const struct node* place = at(rs, s->a);
    const struct tok*  t = &rs->u->toks[place->tok];
    return place->kind == N_NAME && place->a == 0 && t->kind == T_LOWER && !t->full;
}

static void walk_fields(struct resolver* rs, uint32_t n) {
    for (uint32_t a = at(rs, n)->a; a != 0; a = at(rs, a)->next) {
        walk(rs, at(rs, a)->kind == N_NAMED ? at(rs, a)->a : a);
    }
}

/* The braces at n (bare_braces), an argument where the parameter's
 * declared type is t: a construction of t, as if its name were written
 * there. A block turns into one, its assignment into its field. Its "{"
 * refers to t as a written name does, so every pass after this one finds t
 * there, and d holds t's name, which the full form writes (lang/fmt.c
 * fmt_cons); the short form leaves it out. */
static void bare_cons(struct resolver* rs, uint32_t n, uint32_t t) {
    struct node* e = &rs->u->nodes[n];
    if (e->kind == N_BLOCK) {
        uint32_t s = e->b;
        if (s != 0) {
            struct node* f = &rs->u->nodes[s];
            f->kind = N_NAMED;
            f->tok = at(rs, f->a)->tok;
            f->a = f->b;
            f->b = 0;
        }
        e->kind = N_CONS;
        e->a = s;
        e->b = 0;
    }
    e->flags = NF_CONS_BARE | NF_CONS_SHORT;
    e->d = rs->ck->defs[t].tok;
    rs->u->tok_def[e->tok] = t;
    rs->u->tok_local[e->tok] = 0;
    rs->u->ref_ns[n] = (uint16_t)rs->ck->defs[t].ns;
    rs->u->ref_keep[n] = REF_KEEP_FULL;
    reach(rs, t);
    walk_fields(rs, n);
}

/* Whether the construction at n, written with its name, an argument where
 * the parameter's declared type is t, is one the short form writes without
 * it (lang/fmt.c fmt_cons): one of t whose fields are all named, which is
 * what braces read back as there (bare_braces, lang/parse.c
 * parse_bare_cons). */
static int short_cons(const struct resolver* rs, uint32_t n, uint32_t t) {
    const struct node* e = at(rs, n);
    if (e->kind != N_CONS || (e->flags & NF_CONS_BARE) || rs->u->ref_ns[n] == 0
        || rs->u->tok_def[e->tok] != t)
    {
        return 0;
    }
    for (uint32_t a = e->a; a != 0; a = at(rs, a)->next) {
        if (at(rs, a)->kind != N_NAMED) {
            return 0;
        }
    }
    return 1;
}

static void walk(struct resolver* rs, uint32_t n) {
    if (n == 0) {
        return;
    }
    const struct node* e = at(rs, n);
    uint32_t           mark = rs->local_count;
    switch (e->kind) {
        case N_NAME: name_ref(rs, n, e->tok, e->a); break;
        case N_TNAME:
            if (type_param(rs, e->tok, e->a)) {
                rs->u->tok_def[e->tok] = 0; /* the parameter: no definition's name */
            } else {
                name_ref(rs, n, e->tok, e->a);
            }
            walk_list(rs, e->b); /* its arguments */
            break;
        case N_FIELD: walk_chain(rs, n); break;
        case N_CONS:
            /* not an argument where the parameter's declared type is its
             * type, which the call took (bare_cons, short_cons) */
            rs->u->nodes[n].flags &= (uint8_t)~(NF_CONS_SHORT | NF_CONS_SAID);
            if (e->flags & NF_CONS_BARE) {
                /* of no type: the checker says so (check_cons) */
                rs->u->tok_def[e->tok] = 0;
                rs->u->tok_local[e->tok] = 0;
                rs->u->ref_ns[n] = 0;
                rs->u->nodes[n].d = 0;
            } else {
                name_ref(rs, n, e->tok, e->b);
            }
            walk_fields(rs, n);
            break;
        case N_CALL: {
            if (e->flags & NF_PROG_TARGET) {
                /* spawn prog's kind word: the builtin prog whatever has its
                 * name here, a local, a parameter or a definition */
                rs->u->tok_def[at(rs, e->a)->tok] = 0;
                rs->u->tok_local[at(rs, e->a)->tok] = 0;
            } else {
                walk(rs, e->a);
            }
            uint32_t s = builtin_of(rs->ck, n);
            int      types = types_follow(s);
            uint32_t a = e->b;
            /* A call of monotime depends on the prelude's MonoTime, which
             * its text does not name: without the type, in a tree made of
             * what the caller reaches (lang/share.c), the builtin would
             * give an int (lang/sys.c sig_monotime). */
            const char* named = s != 0 ? sys_named(s) : NULL;
            uint32_t    t =
                named != NULL ? names_find(rs->ck, NS_ROOT, named, (uint32_t)strlen(named)) : 0;
            if (t != 0) {
                reach(rs, t);
            }
            if (s && sys_at(s)->special == SB_SOURCEOF && rs->report && !rs->quiet) {
                /* A stored source walk takes the ordinary edge below. In a
                 * program the operand contributes bytes, never a call. */
                if (!rs->ck->executable) {
                    bool outer = rs->source_operand;
                    rs->source_operand = true;
                    walk_list(rs, a);
                    rs->source_operand = outer;
                    rs->u->nodes[n].d = rs->ck->source_calls;
                    rs->ck->source_calls = n;
                }
                break;
            }
            if (rs->ck->executable && s && sys_at(s)->special == SB_PROG) {
                /* Keep the checked direct edge. The target body belongs to its own binary. */
                prog_named(rs, e->b);
                break;
            }
            /* The one argument of map m is a value even if named like a type. */
            if (types != 0 || (s && !strcmp(sys_at(s)->name, "map") && a && at(rs, a)->next)) {
                a = type_run(rs, a, types == 2);
            }
            const struct node* head = at(rs, e->a);
            uint32_t           d = rs->u->ref_ns[e->a] ? rs->u->tok_def[head->tok] : 0;
            uint32_t           param =
                d && rs->ck->defs[d].kind == D_FN ? at(rs, rs->ck->defs[d].node)->a : 0;
            for (; a != 0; a = at(rs, a)->next) {
                /* A block where the parameter takes a fn binds it when
                 * that has one parameter; braces where it takes a value
                 * of a named type construct one, and a construction of
                 * that type there may leave its name out. Only braces and
                 * constructions ask. */
                int                braces = at(rs, a)->kind == N_BLOCK || at(rs, a)->kind == N_CONS;
                const struct node* pt = braces && param != 0 ? param_type(rs, d, param) : NULL;
                uint32_t           named =
                    pt != NULL && pt->kind != N_TFN
                        ? signature_type(rs, rs->ck->defs[d].ns, at(rs, at(rs, param)->a))
                        : 0;
                if (named != 0 && bare_braces(rs, a)) {
                    bare_cons(rs, a, named);
                } else if (at(rs, a)->kind == N_BLOCK) {
                    int unary = pt != NULL && pt->kind == N_TFN && pt->a && !at(rs, pt->a)->next;
                    walk_block(rs, a, unary ? BLOCK_IT : BLOCK_SLOT, 0);
                } else {
                    walk(rs, a);
                    if (named != 0 && short_cons(rs, a, named)) {
                        rs->u->nodes[a].flags |= NF_CONS_SHORT;
                    } else if (
                        named == 0 && param != 0 && bare_braces(rs, a)
                        && signature_wrong(rs, rs->ck->defs[d].ns, at(rs, at(rs, param)->a)))
                    {
                        rs->u->nodes[a].flags |= NF_CONS_SAID;
                    }
                }
                param = at(rs, param)->next;
            }
            if (!rs->quiet && s != 0 && sys_at(s)->special == SB_PROG) {
                prog_named(rs, e->b);
            }
            break;
        }
        case N_BLOCK: walk_block(rs, n, BLOCK_NONE, 0); break;
        case N_LET:
            walk(rs, e->b);
            bind_names(rs, e->a); /* to the end of the block it is written in */
            break;
        case N_IF:
        case N_IFLET:
            walk(rs, e->a);
            if (e->kind == N_IFLET)
                bind(rs, n);
            walk(rs, e->b);
            rs->local_count = mark;
            walk(rs, e->c);
            rs->local_count = mark;
            break;
        case N_MATCH:
            walk(rs, e->a);
            walk_list(rs, e->b);
            break;
        case N_ARM:
            walk_list(rs, e->c); /* the heads: constructors, constants, numbers */
            bind_names(rs, e->a);
            walk(rs, e->b);
            rs->local_count = mark;
            break;
        case N_SELECT: walk_list(rs, e->a); break;
        case N_CASE:
            walk(rs, e->a);
            walk(rs, e->b);
            bind_names(rs, e->d);
            walk(rs, e->c);
            rs->local_count = mark;
            break;
        case N_LOOP:
            walk(rs, e->a);
            rs->local_count = mark;
            break;
        case N_WHILE:
            walk(rs, e->a);
            walk(rs, e->b);
            rs->local_count = mark;
            break;
        case N_FOR:
            walk(rs, e->a);
            bind(rs, n);
            walk(rs, e->b);
            rs->local_count = mark;
            break;
        case N_RETURN:
            walk(rs, e->a);
            if (e->b != 0) {
                rs->u->tok_def[at(rs, e->b)->tok] = 0; /* the enclosing function's own name */
            }
            break;
        case N_MULTI:
        case N_AWAIT: walk_list(rs, e->a); break;
        case N_TFN:
            walk_list(rs, e->a);
            walk_list(rs, e->b);
            break;
        case N_ASM:    walk_list(rs, e->b); break;
        case N_INDEX:
        case N_RANGE:
        case N_BINARY:
        case N_ASSIGN:
        case N_AT:
        case N_TFIX:
            walk(rs, e->a);
            walk(rs, e->b);
            break;
        case N_TCON:
            if (tok_word(rs, e->tok, "cap") && at(rs, e->a)->kind == N_TNAME) {
                kind_word(rs, e->a);
            } else {
                walk(rs, e->a);
            }
            break;
        case N_PREFIX:
            if ((e->flags & NF_SPAWN_KIND) == NF_SPAWN_PROG) {
                spawn_target(rs, n);
            }
            walk(rs, e->a);
            break;
        case N_UNARY:
        case N_ASSERT:
        case N_PANIC:
        case N_PARAM:  walk(rs, e->a); break;
        case N_INT:
        case N_DEC:
            if (e->a != 0) {
                unit_ref(rs, e->a);
            }
            break;
        default: break; /* the other literals, a primitive type, break, continue */
    }
}

/* ---- definitions -------------------------------------------------------- */

/* Walks definition d. The statement index for a message is the checker's:
 * 0 in a header, the statement of a function's outermost block, 1 for a
 * body or a value that is one expression. quiet: d is of resolve_quiet's
 * work list, marked there, and what it refers to is added to that list
 * and not to the program. */
static void resolve_def(
    struct checker* ck, uint32_t d, int report, resolve_edge_fn edge, void* arg, int quiet) {
    struct resolver rs;
    struct def*     def = &ck->defs[d];
    if (!quiet) {
        if (def->resolved || def->kind == D_VARIANT) {
            return;
        }
        def->resolved = 1;
    }
    rs.ck = ck;
    rs.u = ck->u;
    rs.report = report;
    rs.quiet = quiet;
    rs.source_operand = false;
    /* A declaration's signature still reads the prelude alone after
     * its builtin is retired. Its stored bindings must verify as before. */
    rs.declaration = def->kind == D_FN && ck->u->nodes[def->node].c == 0
                  && (def_is_prelude(ck, d) || def->builtin || rs.u->graph_source);
    rs.edge = edge;
    rs.edge_arg = arg;
    rs.ns = def->ns;
    rs.local_count = 0;
    rs.alias_count = 0;
    rs.tparams = 0;
    ck->def = d;
    ck->stmt = 0;
    const struct node* n = at(&rs, def->node);
    switch (n->kind) {
        case N_TYPE: {
            const struct node* body = at(&rs, n->a);
            rs.tparams = n->b;
            for (uint32_t v = n->b; v != 0; v = at(&rs, v)->next) {
                ck->u->tok_def[at(&rs, v)->tok] = 0; /* a parameter's own letter */
            }
            if (body->kind == N_REC) {
                walk_list(&rs, body->a);
                break;
            }
            if (body->kind != N_ENUM) {
                walk(&rs, n->a); /* a named type's structure */
                break;
            }
            for (uint32_t v = body->a; v != 0; v = at(&rs, v)->next) {
                walk_list(&rs, at(&rs, v)->a);
            }
            break;
        }
        case N_FN:
            if (report && rs.declaration && def->ns != NS_ROOT && !def->builtin) {
                uint32_t tok = def->tok;
                check_error(
                    ck, 32, "Undefined", "%.*s has no body", tok_len(ck, tok), tok_text(ck, tok));
            }
            for (uint32_t p = n->a; p != 0; p = at(&rs, p)->next) {
                walk(&rs, p);
                bind(&rs, p);
            }
            walk_list(&rs, n->b);
            ck->stmt = 1;
            if (n->c != 0 && at(&rs, n->c)->kind == N_BLOCK) {
                walk_block(&rs, n->c, BLOCK_NONE, 1);
            } else {
                walk(&rs, n->c);
            }
            break;
        case N_GLOBAL:
        case N_CONST:
            walk(&rs, n->a);
            ck->stmt = 1;
            walk(&rs, n->b);
            break;
        case N_PERSIST: walk(&rs, n->a); break;
        default:        break;
    }
    ck->def = 0;
    ck->stmt = 0;
}

void resolve_source(struct checker* ck, uint32_t d, resolve_edge_fn edge, void* arg) {
    resolve_def(ck, d, 0, edge, arg, 1);
}

uint32_t program_reach(struct checker* ck, char* passes) {
    uint32_t errors = ck->errors;
    /* Bound: prog_count grows by a definition once each, DEFS_MAX at most. */
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        resolve_def(ck, ck->prog[i], 1, NULL, NULL, 0);
    }
    if (!ck->errors && ck->source_calls && !source_fold(ck, passes))
        return 1;
    return ck->errors - errors;
}

void resolve_quiet(struct checker* ck, uint32_t d) {
    quiet_count = 0;
    quiet_add(ck, d);
    /* Bound: the list grows by a definition once each. A qualified name
     * of nothing is said here, since no program's walk may come to a
     * declaration and the checker would read "lib.T" as a type variable;
     * a tree's check then says it a second time. */
    for (uint32_t i = 0; i < quiet_count; i++) {
        resolve_def(ck, quiet_defs[i], 1, NULL, NULL, 1);
    }
    for (uint32_t i = 0; i < quiet_count; i++) {
        ck->defs[quiet_defs[i]].resolved = 0;
    }
}

void resolve_all(struct checker* ck, resolve_edge_fn edge, void* arg) {
    for (uint32_t d = 1; d < ck->def_count; d++) {
        resolve_def(ck, d, 0, edge, arg, 0);
    }
}
