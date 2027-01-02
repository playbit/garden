/* lang/program.c: the last checks of a program (lang/program.h). What the
 * checker, the stacks pass and the coroutine pass leave open is what turns on
 * the whole program or on where a value goes: which types cross cells, which
 * spawns name their cell, and whether a variable-size value converted to
 * another type is built in place.
 *
 * Every global's initializer is walked, then every instance the program
 * reaches, from a queue and once each, whatever the number of its call
 * sites. So the work and the memory are the program's, not its expansion's,
 * and the walk recurses through one definition's tree alone. */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "lang/program.h"
#include "lib/schema.h"

static const struct node* at(const struct program* p, uint32_t n) {
    return &p->ck->u->nodes[n];
}

static const struct type* ty(const struct program* p, uint32_t t) {
    return &p->ck->types[t];
}

static uint32_t ntype(const struct program* p, uint32_t n) {
    return p->ck->ntype[n];
}

static bool varsize(struct program* p, uint32_t t) {
    return t != TY_ERR && is_varsize(p->st, t);
}

static bool is_unit(uint32_t t) {
    return t == TY_UNIT || t == TY_NEVER || t == TY_ERR;
}

/* ---- refusals ---------------------------------------------------------------- */

/* A refusal is printed once per code, place and message, since a refused
 * type is met wherever a value of it is declared, passed or read. The
 * table is open-addressed and full means every later refusal prints. */
void refuse(struct program* p, int code, const char* kind, const char* fmt, ...) {
    char    msg[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof msg, fmt, ap);
    va_end(ap);
    uint32_t h = 2166136261u ^ (uint32_t)code ^ p->ck->def * 2654435761u ^ p->ck->stmt * 40503u;
    for (const char* c = msg; *c != 0; c++) {
        h = (h ^ (uint8_t)*c) * 16777619u;
    }
    h = h != 0 ? h : 1;
    for (uint32_t i = 0; i < REFUSALS_MAX; i++) {
        uint32_t* slot = &p->seen[(h + i) & (REFUSALS_MAX - 1)];
        if (*slot == h) {
            return;
        }
        if (*slot == 0) {
            *slot = h;
            break;
        }
    }
    check_error(p->ck, code, kind, "%s", msg);
}

/* ---- message types ------------------------------------------------------------ */

/* Why a value of t, a message, does not cross cells, with the type inside it
 * that says so in *bad: 0 it crosses; 3 *bad stays in its cell, a task,
 * whose coroutine is this cell's, or a capability whose kind the type does
 * not say; 4 *bad is a variable-size message, whose bytes have no check
 * yet. A channel's handle crosses when its values do, since the channel
 * follows it (lang/crtbedrock.c). Kept per type in p->cross (1 while it is
 * being computed: a type that carries a channel of itself crosses if the
 * rest of it does), except an answer that leaned on a type still open,
 * which is asked again, so that what is reported does not turn on which
 * type of a cycle was met first. */
static uint8_t cross_why(struct program* p, uint32_t t, uint32_t* bad);

static uint8_t cross_fields(struct program* p, uint32_t fields, uint32_t* bad) {
    for (uint32_t f = fields; f != 0; f = at(p, f)->next) {
        uint8_t why = cross_why(p, field_type(p->ck, f), bad);
        if (why != 0) {
            return why;
        }
    }
    return 0;
}

/* The same for a part of a fixed-size message: its handles. */
static uint8_t cross_part(struct program* p, uint32_t t, uint32_t* bad) {
    const struct type* x = ty(p, t);
    if (!has_handle(p->st, t)) {
        return 0;
    }
    switch (x->kind) {
        case TY_TASK: *bad = t; return 3;
        case TY_CAP:
            if (x->a == CAP_MEMORY || x->a == CAP_DISPLAY || x->a == CAP_INPUT
                || x->a == CAP_CLIPBOARD || x->a == CAP_SPACE || x->a == CAP_MAILBOX
                || x->a == CAP_INSTANCE)
            {
                return 0;
            }
            *bad = t;
            return 3;
        case TY_PROGRAM:
        case TY_CELL:    return 0;
        case TY_WCHAN:
        case TY_RCHAN:   return cross_why(p, x->a, bad);
        case TY_REC:     return cross_fields(p, at(p, at(p, p->ck->defs[x->a].node)->a)->a, bad);
        case TY_ENUM:    {
            const struct node* body = at(p, at(p, p->ck->defs[x->a].node)->a);
            for (uint32_t v = body->a; v != 0; v = at(p, v)->next) {
                uint8_t why = cross_fields(p, at(p, v)->a, bad);
                if (why != 0) {
                    return why;
                }
            }
            return 0;
        }
        case TY_TUPLE:
            for (uint32_t l = x->a; l != 0; l = ty(p, l)->b) {
                uint8_t why = cross_why(p, ty(p, l)->a, bad);
                if (why != 0) {
                    return why;
                }
            }
            return 0;
        default: return cross_why(p, x->a, bad);
    }
}

static uint8_t cross_why(struct program* p, uint32_t t, uint32_t* bad) {
    const struct type* x = ty(p, t);
    if (t == TY_ERR || p->cross[t] == 2) {
        return 0;
    }
    if (p->cross[t] == 1) {
        p->cross_open = 1; /* the answer for whoever asked depends on t's, still open */
        return 0;
    }
    if (p->cross[t] != 0) {
        *bad = p->cross_bad[t];
        return p->cross[t];
    }
    p->cross[t] = 1;
    p->cross_depth++;
    uint8_t why = 0;
    if (x->kind == TY_ARR && !varsize(p, x->a) && !has_handle(p->st, x->a)) {
        why = 0; /* its elements alone are the message */
    } else if (is_resized(p->st, t)) {
        *bad = t;
        why = 4;
    } else {
        why = cross_part(p, t, bad);
    }
    p->cross_depth--;
    if (why == 0 && p->cross_open && p->cross_depth != 0) {
        p->cross[t] = 0; /* it crosses if a type still open does: not kept */
    } else {
        p->cross[t] = why != 0 ? why : 2;
        p->cross_bad[t] = why != 0 ? *bad : 0;
    }
    if (p->cross_depth == 0) {
        p->cross_open = 0;
    }
    return why;
}

bool transferable(struct program* p, uint32_t t, bool report) {
    char     buf[TYPE_STR_MAX];
    char     sb[TYPE_STR_MAX];
    uint32_t bad = 0;
    if (t == TY_ERR) {
        return false;
    }
    uint8_t why = cross_why(p, t, &bad);
    if (why == 3 && report && bad == t) {
        refuse(p, E_SCHEMA, "Schema", "%s stays in its cell", type_str(p->ck, t, buf));
    } else if (why == 3 && report) {
        refuse(
            p,
            E_SCHEMA,
            "Schema",
            "%s holds %s, which stays in its cell",
            type_str(p->ck, t, buf),
            type_str(p->ck, bad, sb));
    } else if (why == 4 && report) {
        refuse(
            p,
            E_ACTOR,
            "Actor",
            "a variable-size message across cells, %s",
            type_str(p->ck, bad, buf));
    }
    return why == 0;
}

uint32_t inst_of_def(struct checker* ck, uint32_t d) {
    uint32_t none[FN_VARS_MAX] = { 0 };
    return instance_get(ck, d, none, NULL, 0);
}

uint32_t message_tag(struct stacks* st, uint32_t t) {
    for (uint32_t i = 0; t != TY_ERR && i < st->msg_count; i++) {
        if (st->msgs[i].type == t) {
            return i + 1;
        }
    }
    msg_check(st, t);
    return st->msg_count != 0 && st->msgs[st->msg_count - 1].type == t ? st->msg_count : 0;
}

static bool record_layout(
    struct checker* ck, const char* name, const uint32_t* types, unsigned count) {
    const struct node* nodes = ck->u->nodes;
    uint32_t           d = names_full(ck, name);
    if (!d || ck->types[type_of_def(ck, d)].kind != TY_REC)
        return false;
    uint32_t f = nodes[nodes[ck->defs[d].node].a].a;
    for (unsigned i = 0; i < count; i++) {
        if (!f || field_type(ck, f) != types[i])
            return false;
        f = nodes[f].next;
    }
    return !f;
}

/* The legacy KVR peer sends untagged attachments. Keep its layout checks
 * and event decoder, with the reader supplied like any other parameter. */
uint32_t replica_control(struct checker* ck) {
    uint32_t def = names_full(ck, "std.replica.Control");
    uint32_t control = def ? type_of_def(ck, def) : TY_ERR;
    uint32_t mailbox = type_new(ck, TY_OPT, type_new(ck, TY_CAP, CAP_MAILBOX, 0), 0);
    uint32_t reader = type_new(ck, TY_OPT, type_new(ck, TY_RCHAN, control, 0), 0);
    uint32_t header[] = {
        TY_U32,
        TY_U32,
        type_new(ck, TY_FIX, TY_BYTE, 248),
        type_new(ck, TY_OPT, type_new(ck, TY_CAP, CAP_INSTANCE, 0), 0),
        type_new(ck, TY_FIX, TY_BYTE, 48),
        type_new(ck, TY_OPT, type_new(ck, TY_CAP, CAP_SPACE, 0), 0),
        mailbox,
        reader,
        reader
    };
    uint32_t message[] = {
        TY_U32,
        TY_U32,
        type_new(ck, TY_FIX, TY_BYTE, 48),
        type_new(ck, TY_OPT, type_new(ck, TY_CAP, CAP_SPACE, 0), 0),
        mailbox
    };
    if (!record_layout(ck, "std.replica.Boot", header, sizeof header / sizeof header[0])
        || !record_layout(ck, "std.replica.Control", message, sizeof message / sizeof message[0]))
        return TY_ERR;
    return control;
}

/* Whether the bytes of a decode can be a value of elem: flat, with no
 * handle, of a fixed layout or a slice message's. */
static bool decode_type(struct program* p, uint32_t elem) {
    char buf[TYPE_STR_MAX];
    if (has_handle(p->st, elem)) {
        refuse(
            p,
            E_SCHEMA,
            "Schema",
            "%s holds a handle, which bytes cannot carry",
            type_str(p->ck, elem, buf));
        return false;
    }
    if (varsize(p, elem) && !slice_message(p->st, elem)) {
        refuse(
            p, E_ACTOR, "Actor", "decode of a variable-size type, %s", type_str(p->ck, elem, buf));
        return false;
    }
    return true;
}

/* The type a report or an event of Bedrock's is read as, as decode reads
 * bytes: fixed-size and flat, with no handle. False when refused. */
static bool sys_record_ok(struct program* p, uint32_t t, const char* what) {
    char buf[TYPE_STR_MAX];
    if (has_handle(p->st, t)) {
        refuse(
            p,
            E_SCHEMA,
            "Schema",
            "%s %s holds a handle, which Bedrock's bytes cannot carry",
            what,
            type_str(p->ck, t, buf));
        return false;
    }
    if (varsize(p, t)) {
        refuse(
            p,
            E_SCHEMA,
            "Schema",
            "%s %s: a type of variable size, where Bedrock writes a fixed record",
            what,
            type_str(p->ck, t, buf));
        return false;
    }
    return true;
}

/* ---- what reaches a root ------------------------------------------------------ */

/* Accumulate each instance's namespace masks in postorder. Only call edges
 * run in this cell. A spawn edge contributes to naming below. */
static void storage_reach(struct program* p, uint32_t g) {
    struct checker* ck = p->ck;
    uint32_t        top = 0;
    if (p->reach_state[g])
        return;
    p->reach_state[g] = 1;
    p->reach_edge[g] = ck->gnodes[g].edges;
    p->reach_stack[top++] = g;
    while (top) {
        uint32_t n = p->reach_stack[top - 1];
        uint32_t e = p->reach_edge[n];
        if (!e) {
            top--;
            p->reach_state[n] = 2;
            continue;
        }
        uint32_t to = ck->edges[e].to;
        if (!p->reach_state[to]) {
            p->reach_state[to] = 1;
            p->reach_edge[to] = ck->gnodes[to].edges;
            p->reach_stack[top++] = to;
        } else {
            ck->gnodes[n].reads |= ck->gnodes[to].reads;
            ck->gnodes[n].writes |= ck->gnodes[to].writes;
            p->reach_edge[n] = ck->edges[e].next;
        }
    }
}

/* A spawn of g names its cell, and the cell has a table (lang.md 4,
 * "Cells"), when g reaches a root through what it calls, starts with spawn coro
 * and the blocks it runs; when it reaches so a spawn that names its cell,
 * so that a named cell's ancestors are all named and its name holds no
 * entry index (Bedrock refuses a word from a cell spawned without one); and in
 * every program where a global's initializer reaches a root, since every
 * cell runs the initializers. The least fixed point, pass after pass over
 * the calls and the spawns until none marks another node: each pass marks
 * one more node or ends, so there are at most as many as nodes. */
void roots_named(struct program* p) {
    struct checker* ck = p->ck;
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        storage_reach(p, g);
        if (ck->gnodes[g].init) {
            ck->init_reads |= ck->gnodes[g].reads;
            ck->init_writes |= ck->gnodes[g].writes;
        }
    }
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        ck->gnodes[g].reads |= ck->init_reads;
        ck->gnodes[g].writes |= ck->init_writes;
        p->named[g] = ck->gnodes[g].reads != 0 || ck->gnodes[g].spawns_program;
    }
    int changed = 1;
    for (uint32_t pass = 0; changed && pass < ck->gnode_count; pass++) { /* Bound: the nodes */
        changed = 0;
        for (uint32_t g = 1; g < ck->gnode_count; g++) {
            if (p->named[g]) {
                continue;
            }
            for (uint32_t e = ck->gnodes[g].edges; e != 0 && !p->named[g]; e = ck->edges[e].next) {
                p->named[g] = p->named[ck->edges[e].to];
            }
            for (uint32_t e = ck->gnodes[g].spawns; e != 0 && !p->named[g]; e = ck->edges[e].next) {
                p->named[g] = p->named[ck->edges[e].to];
            }
            changed |= p->named[g];
        }
    }
}

int roots_spawn_word(struct program* p, uint32_t n, uint32_t g, char* word) {
    struct checker* ck = p->ck;
    char            f[DEF_STR_MAX];
    char            full[DEF_STR_MAX];
    uint32_t        given = spawn_name_node(ck, n);
    const char*     kind = (at(p, n)->flags & NF_SPAWN_KIND) == NF_SPAWN_PROG ? "prog" : "cell";
    def_str(ck, ck->gnodes[g].def, f);
    word[0] = 0;
    if (!p->named[g]) {
        if (given == 0) {
            return 0;
        }
        refuse(
            p,
            E_PERSISTENT,
            "Persistent",
            "spawn %s %s %.*s names a cell that keeps no persistent root",
            kind,
            f,
            (int)ck->u->toks[at(p, given)->tok].len,
            tok_text(ck, at(p, given)->tok));
        return -1;
    }
    if (given != 0) {
        uint32_t len = ck->u->toks[at(p, given)->tok].len - 2; /* checked: lang/call.c */
        memcpy(word, tok_text(ck, at(p, given)->tok) + 1, len);
        word[len] = 0;
        return 1;
    }
    /* the last word of the function's namespace: f is "a.b.name" */
    char* last = strrchr(f, '.');
    if (last == NULL) {
        refuse(
            p,
            E_PERSISTENT,
            "Persistent",
            "spawn %s %s names its cell, and the root namespace has no word for it: write "
            "spawn %s %s \"name\"",
            kind,
            f,
            kind,
            f);
        return -1;
    }
    *last = 0;
    const char* ns = strrchr(f, '.');
    ns = ns != NULL ? ns + 1 : f;
    if (strlen(ns) > SPAWN_WORD_MAX) {
        refuse(
            p,
            E_PERSISTENT,
            "Persistent",
            "spawn %s %s names its cell by %s, longer than a spawn's name of %u bytes",
            kind,
            def_str(ck, ck->gnodes[g].def, full),
            ns,
            SPAWN_WORD_MAX);
        return -1;
    }
    memcpy(word, ns, strlen(ns) + 1);
    return 1;
}

static bool tok_before(const struct checker* ck, uint32_t a, uint32_t b) {
    uint32_t la = ck->u->toks[a].len, lb = ck->u->toks[b].len;
    int      order = memcmp(tok_text(ck, a), tok_text(ck, b), la < lb ? la : lb);
    return order ? order < 0 : la < lb;
}

/* All bindings in A8e come from one table. The mask names its aliases in
 * this binary. Check the complete requirements of the callee before moving
 * any arguments into the spawn. */
uint32_t roots_bindings(struct program* p, uint32_t n, uint32_t g, const char* word) {
    struct checker* ck = p->ck;
    uint32_t        mask = 0;
    for (uint32_t b = at(p, n)->b; b; b = at(p, b)->next) {
        uint32_t tok = at(p, b)->tok;
        uint32_t bit = storage_mask(ck, tok);
        if (!bit || !(bit & ck->gnodes[g].reads) || (bit & mask)) {
            refuse(
                p,
                E_PERSISTENT,
                "Persistent",
                "%s has an unused or repeated binding %.*s",
                word,
                (int)ck->u->toks[tok].len,
                tok_text(ck, tok));
            return 0;
        }
        mask |= bit;
    }
    /* The first by name of those refused, whatever order the check met them in. */
    uint32_t refused = 0;
    for (uint32_t i = 1; i < ck->storage_count; i++) {
        uint32_t bit = 1u << i;
        if (!(ck->gnodes[g].reads & bit) || ((mask & bit) && !(ck->gnodes[g].writes & bit)))
            continue;
        if (!refused || tok_before(ck, ck->storage_names[i], ck->storage_names[refused]))
            refused = i;
    }
    if (refused) {
        uint32_t tok = ck->storage_names[refused];
        refuse(
            p,
            E_PERSISTENT,
            "Persistent",
            "%s %s %.*s",
            word,
            (mask & 1u << refused) ? "writes" : "needs",
            (int)ck->u->toks[tok].len,
            tok_text(ck, tok));
        return 0;
    }
    return mask;
}

/* ---- records the runtime writes ---------------------------------------------- */

/* std.display.frames T and std.input.events T: one record type of each in a
 * program (lang/cmsg.c). */
static bool event_type(struct program* p, uint32_t n) {
    uint32_t              t = ntype(p, n);
    const struct builtin* bi = sys_at(builtin_of(p->ck, n));
    bool                  input = bi->special == SB_INPUTS;
    uint32_t*             type = input ? &p->inputs_type : &p->frames_type;
    if (t == TY_ERR || ty(p, t)->kind != TY_RCHAN) {
        return false;
    }
    uint32_t msg = ty(p, t)->a;
    if (!sys_record_ok(p, msg, bi->name)) {
        return false;
    }
    if (*type == 0) {
        *type = msg;
    } else if (*type != msg) {
        char want[TYPE_STR_MAX];
        char got[TYPE_STR_MAX];
        refuse(
            p,
            8,
            "Type",
            "%s %s: the %s events are %s in this program",
            bi->name,
            type_str(p->ck, msg, got),
            input ? "input" : "frame",
            type_str(p->ck, *type, want));
        return false;
    }
    return true;
}

/* The arr byte that a mailbox's raw messages are. */
static void bytes_message(struct program* p) {
    message_tag(p->st, type_new(p->ck, TY_ARR, TY_BYTE, 0));
}

/* The record std.mailbox.packets gives, as the runtime writes it. */
static void packet_type(struct program* p) {
    struct checker* ck = p->ck;
    uint32_t        d = names_full(ck, "std.mailbox.Packet");
    uint32_t        t = d ? type_of_def(ck, d) : TY_ERR;
    uint32_t        f = ty(p, t)->kind == TY_REC ? at(p, at(p, ck->defs[d].node)->a)->a : 0;
    const uint32_t  expected[] = {
        TY_INT,
        type_new(ck, TY_OPT, type_new(ck, TY_CAP, CAP_MEMORY, 0), 0),
        type_new(ck, TY_FIX, TY_BYTE, 4000)
    };
    static const char* const names[] = { "size", "gift", "bytes" };
    for (uint32_t i = 0; i < 3; i++) {
        if (!f || !tok_is(ck, at(p, f)->tok, names[i]) || field_type(ck, f) != expected[i]) {
            refuse(
                p,
                E_SCHEMA,
                "Schema",
                "std.mailbox.Packet needs size int, gift opt cap Memory, bytes arr 4000 byte");
            return;
        }
        f = at(p, f)->next;
    }
    if (f) {
        refuse(p, E_SCHEMA, "Schema", "unexpected fields in std.mailbox.Packet");
        return;
    }
    bytes_message(p);
    message_tag(p->st, t);
}

/* Whether the boot message type t has a digest, else refused as what. */
static bool boot_type_ok(struct program* p, uint32_t t, const char* what) {
    uint8_t digest[32];
    if (hash_boot_type(p->hs, p->ck, type_plain(p->ck, t), digest) == HASH_OK) {
        return true;
    }
    refuse(p, E_SCHEMA, "Schema", "%s exceeds the hash graph limits", what);
    return false;
}

/* ---- conversions --------------------------------------------------------- */

/* A value of type from where the type to is wanted and the value cannot be
 * built in place. Decision: a variable-size opt or packed value is built
 * only where it goes, a binding, a field, a pushed element or an
 * assignment (place), since converting one in a value position would need a
 * stack lang/stacks.c did not give it. An explicit Some is a new value,
 * which has one. */
static void conversion(struct program* p, uint32_t from, uint32_t to) {
    const struct type* f = ty(p, from);
    const struct type* t = ty(p, to);
    if (from == to || to == TY_NONE || to == TY_ERR || is_unit(from)) {
        return;
    }
    switch (t->kind) {
        case TY_REF:
        case TY_VIEW:
        case TY_SLICE: return; /* a borrow */
        case TY_LINK:
            /* an offset from its own address, which only a field has */
            check_error(p->ck, E_STACKS, "Stacks", "a link is stored only into a field");
            return;
        case TY_OPT:
            if ((f->kind == TY_OPT && from != t->a) || ty(p, t->a)->kind == TY_LINK) {
                return; /* an opt of the same layout */
            }
            if (!varsize(p, to)) {
                conversion(p, from, t->a);
                return;
            }
            break;
        case TY_TUPLE:
            if (f->kind == TY_TUPLE) {
                for (uint32_t a = f->a, b = t->a; a && b; a = ty(p, a)->b, b = ty(p, b)->b) {
                    conversion(p, ty(p, a)->a, ty(p, b)->a);
                }
                return;
            }
            break;
        default: break;
    }
    if (varsize(p, to)) {
        char x[TYPE_STR_MAX];
        char y[TYPE_STR_MAX];
        check_error(
            p->ck,
            E_STACKS,
            "Stacks",
            "%s converted to %s here needs %s",
            type_str(p->ck, from, x),
            type_str(p->ck, to, y),
            t->kind == TY_OPT ? "an explicit Some" : "a binding first");
    }
}

/* ---- layouts ------------------------------------------------------------------- */

/* The type of every value the program computes has a layout, and so has
 * what a view, a slice or a reference in it reaches. What lies behind a
 * handle has one only where it is dropped: the values a receiver or a task
 * still holds. lang/stacks.c refuses the ones that have none, where first
 * asked. */
#define LAID_VALUE 1u /* as a value's type */
#define LAID_DROP  2u /* as the type of a value dropped */

static void laid(struct program* p, uint32_t t, uint32_t as);

static void laid_fields(struct program* p, uint32_t fields, uint32_t as) {
    for (uint32_t f = fields; f != 0; f = at(p, f)->next) {
        laid(p, field_type(p->ck, f), as);
    }
}

/* Bound: each type once for each use. */
static void laid(struct program* p, uint32_t t, uint32_t as) {
    const struct type* x = ty(p, t);
    uint8_t            kind;
    if (t == TY_ERR || (p->laid[t] & as)) {
        return;
    }
    p->laid[t] |= (uint8_t)as;
    if (as == LAID_DROP && !has_handle(p->st, t)) {
        return;
    }
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: {
            (void)tinfo_get(p->st, t, 0);
            const struct node* body = at(p, at(p, p->ck->defs[x->a].node)->a);
            if (body->kind == N_REC) {
                laid_fields(p, body->a, as);
                return;
            }
            for (uint32_t v = body->a; v != 0; v = at(p, v)->next) {
                laid_fields(p, at(p, v)->a, as);
            }
            return;
        }
        case TY_TUPLE:
            for (uint32_t l = x->a; l != 0; l = ty(p, l)->b) {
                laid(p, ty(p, l)->a, as);
            }
            return;
        case TY_ARR:
        case TY_VEC:
        case TY_FIX:
            (void)tinfo_get(p->st, t, 0);
            laid(p, x->a, as);
            return;
        case TY_OPT:
            kind = ty(p, x->a)->kind;
            if (kind != TY_REF && kind != TY_VIEW && kind != TY_LINK) {
                (void)tinfo_get(p->st, t, 0); /* the others are the pointer or the link */
            }
            laid(p, x->a, as);
            return;
        case TY_BOUND:
        case TY_PACKED: laid(p, x->a, as); return;
        case TY_VIEW:
        case TY_SLICE:
        case TY_REF:
            if (as == LAID_VALUE) {
                laid(p, x->a, as);
            }
            return;
        case TY_RCHAN:
        case TY_TASK:
            if (as == LAID_DROP) {
                laid(p, x->a, as);
            }
            return;
        default: return;
    }
}

/* A new variable-size value read where it stands: lang/stacks.c gives it a
 * stack of its own, but for one whose place a try hides. */
static void stacked(struct program* p, uint32_t n) {
    uint32_t t = ntype(p, n);
    if (varsize(p, t) && stack_item(p->st, p->node, n) == 0) {
        char buf[TYPE_STR_MAX];
        check_error(
            p->ck, E_STACKS, "Stacks", "a value of %s has no stack", type_str(p->ck, t, buf));
    }
}

/* The same of what the task a gives, in the opt an await builds at site. */
static void awaited(struct program* p, uint32_t a, uint32_t site) {
    const struct type* t = ty(p, ntype(p, a));
    if (t->kind == TY_TASK && varsize(p, t->a) && stack_item(p->st, p->node, site) == 0) {
        check_error(p->ck, E_STACKS, "Stacks", "an awaited value has no stack");
    }
}

/* A local of type t is open from here to the end of its scope, where, or at
 * a return before it, it is dropped. */
static void hold(struct program* p, uint32_t t) {
    if (t == TY_ERR || (p->laid[t] & LAID_DROP) || !has_handle(p->st, t)) {
        return;
    }
    if (p->held_count == HELD_MAX) {
        laid(p, t, LAID_DROP);
        return;
    }
    p->held[p->held_count++] = t;
}

static void drop_from(struct program* p, uint32_t mark) {
    for (uint32_t i = p->held_count; i > mark; i--) {
        laid(p, p->held[i - 1], LAID_DROP);
    }
}

static void close_scope(struct program* p, uint32_t mark) {
    drop_from(p, mark);
    p->held_count = mark;
}

/* ---- the walk ------------------------------------------------------------------ */

/* The name n where a value stands. A constant of a record cannot yet be
 * read in a program. */
static void name(struct program* p, uint32_t n) {
    uint32_t d = names_lookup(p->ck, at(p, n)->tok);
    if (d == 0 || p->ck->defs[d].kind != D_CONST) {
        return;
    }
    if (ty(p, p->ck->defs[d].type)->kind == TY_REC) {
        char full[DEF_STR_MAX];
        refuse(
            p,
            E_PROG,
            "Prog",
            "%s: a constant of a record, which no program reads yet",
            def_str(p->ck, d, full));
    }
}

/* A string where its value is read, its literal's or a constant's: every
 * escape is known. */
static void string(struct program* p, uint32_t n) {
    uint32_t tok = str_literal_tok(p->ck, n);
    if (tok == 0) {
        return;
    }
    const struct tok* tk = &p->ck->u->toks[tok];
    const char*       s = p->ck->u->src + tk->off + 1; /* inside the quotes */
    uint32_t          len = tk->len - 2;
    for (uint32_t i = 0; i < len; i++) {
        if (s[i] != '\\') {
            continue;
        }
        i++;
        char c = i < len ? s[i] : ' ';
        if (str_escape(c) < 0) {
            check_error(p->ck, 10, "Literal", "unknown escape \\%c", c);
            return;
        }
    }
}

/* The three positions of an expression. value: read as a value of type
 * want, or of its own type for want 0. place: built where a value of the
 * variable-size type want lies. stmt: a statement whose value is the
 * enclosing form's, in the position that form is in, want 0 for none. */
static void value(struct program* p, uint32_t n, uint32_t want);
static void place(struct program* p, uint32_t n, uint32_t want);
static void expression(struct program* p, uint32_t n);
static void stmt(struct program* p, uint32_t n, uint32_t want, bool in_place);

static void into(struct program* p, uint32_t n, uint32_t want) {
    if (varsize(p, want)) {
        place(p, n, want);
    } else {
        value(p, n, want);
    }
}

/* Whether the argument n is a type in parentheses, "(Pair int str)", which
 * the parser makes a call (lang/call.c paren_type). Some v is the one value
 * with an upper-case head. */
static bool paren_type(const struct program* p, uint32_t n) {
    if (at(p, n)->kind != N_CALL) {
        return false;
    }
    uint32_t tok = at(p, at(p, n)->a)->tok;
    return p->ck->u->toks[tok].kind == T_UPPER && !tok_is(p->ck, tok, "Some");
}

static void values(struct program* p, uint32_t list) {
    for (uint32_t a = list; a != 0; a = at(p, a)->next) {
        if (!paren_type(p, a)) {
            value(p, a, 0);
        }
    }
}

/* The statements of a block, numbered for messages in a function's body. */
static void block(struct program* p, uint32_t n, uint32_t want, bool in_place, bool top) {
    uint32_t i = 0;
    uint32_t mark = p->held_count;
    for (uint32_t s = at(p, n)->b; s != 0; s = at(p, s)->next) {
        i++;
        if (top) {
            p->ck->stmt = i;
        }
        bool last = at(p, s)->next == 0;
        stmt(p, s, last ? want : 0, last && in_place);
    }
    close_scope(p, mark);
}

/* Queues an instance the program reaches. One that runs in its caller's
 * frame goes before the functions called, so that the refusals of a
 * coroutine's body stand together. */
static void enqueue(struct program* p, uint32_t g) {
    if (g == 0 || p->queued[g]) {
        return;
    }
    p->queued[g] = 1;
    if (co_inlined(p->co, g)) {
        p->inlined[p->inlined_tail++] = g; /* bounded by GNODES_MAX: each once */
    } else {
        p->work[p->work_tail++] = g;
    }
}

static bool function_ok(struct program* p, uint32_t d) {
    struct checker* ck = p->ck;
    if (!(at(p, ck->defs[d].node)->flags & NF_RAW)) {
        return true;
    }
    uint32_t tok = ck->defs[d].tok;
    refuse(p, E_RAW, "Raw", "raw fn %.*s (A9)", tok_len(ck, tok), tok_text(ck, tok));
    return false;
}

/* The arguments of a call against the parameter types in list, with the
 * instance's bindings when given. A block is walked where it is written, a
 * return in it giving the block's result. */
static void arguments(struct program* p, uint32_t arg, uint32_t list, const uint32_t* bindings) {
    for (uint32_t a = arg; a != 0; a = at(p, a)->next) {
        uint32_t t = list ? ty(p, list)->a : 0;
        if (t && bindings) {
            t = type_subst(p->ck, t, bindings);
        }
        if (at(p, a)->kind == N_BLOCK && ty(p, t)->kind == TY_FN) {
            uint32_t outer = p->result;
            uint32_t mark = p->held_mark;
            uint32_t node = p->node;
            uint32_t result = type_results(p->ck, ty(p, t)->b);
            p->result = is_unit(result) ? 0 : result;
            p->held_mark = p->held_count;
            p->node = block_gnode(p->ck, a, node);
            for (uint32_t l = ty(p, t)->a; l != 0; l = ty(p, l)->b) {
                laid(p, ty(p, l)->a, LAID_VALUE);
                hold(p, ty(p, l)->a); /* its parameters */
            }
            block(p, a, p->result, false, false);
            close_scope(p, p->held_mark);
            p->held_mark = mark;
            p->node = node;
            p->result = outer;
        } else {
            value(p, a, t);
            laid(p, t, LAID_VALUE);
        }
        list = list ? ty(p, list)->b : 0;
    }
}

/* spawn cell f a b and spawn coro f a b. */
static void spawn_function(struct program* p, uint32_t n, uint32_t g) {
    struct checker* ck = p->ck;
    uint32_t        call = at(p, n)->a;
    uint32_t        args = at(p, call)->kind == N_CALL ? at(p, call)->b : 0;
    bool            coro = (at(p, n)->flags & NF_SPAWN_KIND) == NF_SPAWN_CORO;
    if (!coro) {
        char word[SPAWN_WORD_MAX + 1];
        if (roots_spawn_word(p, n, g, word) < 0) {
            return;
        }
        roots_bindings(p, n, g, word);
        uint32_t given = spawn_name_node(ck, n);
        args = given ? at(p, given)->next : args;
    }
    enqueue(p, g);
    uint32_t l = ty(p, ck->defs[ck->gnodes[g].def].type)->a;
    for (uint32_t a = args; a != 0 && l != 0; a = at(p, a)->next, l = ty(p, l)->b) {
        uint32_t t = type_subst(ck, ty(p, l)->a, ck->gnodes[g].bindings);
        value(p, a, 0);
        laid(p, t, LAID_VALUE);
        if (varsize(p, t)) {
            continue; /* its caller's value, which the root copies */
        }
        if (!coro) {
            if (!transferable(p, t, true)) {
                return;
            }
            message_tag(p->st, t);
            laid(p, t, LAID_DROP); /* a start that fails */
        }
        conversion(p, ntype(p, a), t);
    }
}

/* spawn prog p a: a program given as a value. */
static void spawn_program(struct program* p, uint32_t n) {
    struct checker* ck = p->ck;
    uint32_t        call = at(p, n)->a;
    uint32_t        head = at(p, call)->a;
    uint32_t        word = spawn_name_node(ck, n);
    uint32_t        arg = word ? at(p, word)->next : at(p, call)->b;
    uint32_t        t = ty(p, ntype(p, head))->a;
    if ((arg && !transferable(p, t, true)) || !boot_type_ok(p, t, "the program argument type")) {
        return;
    }
    uint32_t count = 0;
    for (uint32_t b = at(p, n)->b; b != 0; b = at(p, b)->next) {
        if (++count >= 32 || ck->u->toks[at(p, b)->tok].len > NAME_MAX_BYTES) {
            refuse(p, 4, "Limit", "a spawn takes at most 31 bindings of at most 64 bytes");
            return;
        }
    }
    value(p, head, 0);
    if (arg) {
        value(p, arg, varsize(p, t) ? 0 : t);
        message_tag(p->st, t);
    }
}

/* send w v and std.mailbox.post w v. A loan uses Bedrock even within a
 * cell, so its entire message must cross. */
static void send(struct program* p, uint32_t args) {
    uint32_t v = at(p, args)->next;
    uint32_t t = ntype(p, args);
    if (ty(p, t)->kind != TY_WCHAN) {
        return;
    }
    uint32_t elem = ty(p, t)->a;
    bool     outer = p->lending;
    value(p, args, 0);
    p->lending = false;
    value(p, v, 0);
    if ((!p->lending || transferable(p, elem, true)) && !varsize(p, elem)) {
        conversion(p, ntype(p, v), elem);
    }
    laid(p, elem, LAID_DROP); /* a send that fails */
    p->lending = outer;
}

/* std.instance.start, start0 and start_program: the argument is the cell's
 * first message. */
static void instance_start(struct program* p, uint32_t args, bool empty) {
    uint32_t t = empty ? TY_UNIT : start_arg(p->ck, args);
    if (!empty && !transferable(p, t, true)) {
        return;
    }
    values(p, args);
    if (boot_type_ok(p, t, "the argument") && !empty) {
        message_tag(p->st, t);
    }
}

/* A function print calls, which no node of the program names. */
static void printer(struct program* p, const char* fn) {
    uint32_t d = print_def(p->ck, fn);
    if (d == 0) {
        check_unresolved(p->ck, false, "%s, which print expands to", fn);
        return;
    }
    enqueue(p, inst_of_def(p->ck, d));
}

static void print(struct program* p, uint32_t args) {
    struct checker* ck = p->ck;
    values(p, args);
    if (print_is_literal(ck, args)) {
        return;
    }
    for (uint32_t a = args; a != 0; a = at(p, a)->next) {
        const char* fn = print_fn(type_scalar(ck, type_through(ck, ntype(p, a))));
        printer(p, fn != NULL ? fn : "printbytes");
    }
    printer(p, "printflush");
}

static void builtin_call(struct program* p, uint32_t n, uint32_t s) {
    const struct builtin* bi = sys_at(s);
    uint32_t              args = at(p, n)->b;
    uint32_t              t = ntype(p, n);
    switch (bi->special) {
        case SB_PUSH: {
            uint32_t xs = type_through(p->ck, ntype(p, args));
            into(p, at(p, args)->next, ty(p, xs)->a);
            value(p, args, 0);
            return;
        }
        case SB_SPLIT:
            if (!transferable(p, ty(p, ty(p, ty(p, t)->a)->a)->a, true)) {
                return;
            }
            break;
        case SB_PRINT: print(p, args); return;
        case SB_LEND:  p->lending = true; break;
        case SB_DROP:
            values(p, args);
            laid(p, ntype(p, args), LAID_DROP);
            return;
        case SB_TRIM:
            values(p, args);
            laid(p, type_through(p->ck, ntype(p, args)), LAID_DROP);
            return;
        case SB_DECODE:
            if (ty(p, t)->kind != TY_OPT || !decode_type(p, ty(p, t)->a)) {
                return;
            }
            break;
        case SB_DISPLAYINFO:
            if (ty(p, t)->kind != TY_OPT || !sys_record_ok(p, ty(p, t)->a, bi->name)) {
                return;
            }
            break;
        case SB_NEWOBJ: {
            uint32_t b = at(p, args)->next;
            uint32_t elem = ty(p, ntype(p, args))->a;
            value(p, args, 0);
            if (elem == ntype(p, b)) {
                value(p, b, 0);
            } else {
                into(p, b, elem);
            }
            return;
        }
        case SB_FRAMES:
        case SB_INPUTS:   event_type(p, n); return;
        case SB_BEDROCK:
        case SB_BINARY:
        case SB_PROG:
        case SB_SOURCEOF: return; /* names, no values */
        default:          break;
    }
    if (strcmp(bi->name, "send") == 0 || strcmp(bi->name, "std.mailbox.post") == 0) {
        send(p, args);
        return;
    }
    if (strcmp(bi->name, "sendraw") == 0) {
        /* An exported writer needs the same wire layout as a typed gift. */
        uint32_t gift = ntype(p, at(p, at(p, args)->next)->next);
        if (ty(p, gift)->kind == TY_WCHAN && !transferable(p, gift, true)) {
            return;
        }
    } else if (
        strcmp(bi->name, "std.instance.start0") == 0
        || strcmp(bi->name, "std.instance.group0") == 0)
    {
        instance_start(p, args, true);
        return;
    } else if (
        strcmp(bi->name, "std.instance.start") == 0
        || strcmp(bi->name, "std.instance.start_program") == 0)
    {
        instance_start(p, args, false);
        return;
    } else if (
        strcmp(bi->name, "std.instance.open_boot") == 0
        && !boot_type_ok(p, start_arg(p->ck, args), "the argument"))
    {
        return;
    }
    values(p, args);
    if (strcmp(bi->name, "std.mailbox.packets") == 0) {
        packet_type(p);
    } else if (strcmp(bi->name, "std.clipboard.device.open") == 0) {
        bytes_message(p);
    } else if (strcmp(bi->name, "std.instance.changes") == 0) {
        message_tag(p->st, TY_BOOL);
    } else if (strcmp(bi->name, "std.replica.adapt") == 0) {
        uint32_t control = replica_control(p->ck);
        if (control == TY_ERR) {
            refuse(p, E_SCHEMA, "Schema", "expected the std.replica.Boot and Control layouts");
            return;
        }
        message_tag(p->st, control);
    }
}

/* The function type of the parameter named by tok in the instance walked,
 * 0 for none: a call of it runs the caller's block. */
static uint32_t block_param(struct program* p, uint32_t tok) {
    struct checker*     ck = p->ck;
    const struct gnode* g = &ck->gnodes[p->inst];
    uint32_t            l = ty(p, ck->defs[g->def].type)->a;
    for (uint32_t f = at(p, ck->defs[g->def].node)->a; f != 0 && l != 0;
         f = at(p, f)->next, l = ty(p, l)->b)
    {
        if (tok_eq(ck, at(p, f)->tok, tok)) {
            return type_subst(ck, ty(p, l)->a, g->bindings);
        }
    }
    return 0;
}

static void call(struct program* p, uint32_t n) {
    struct checker*    ck = p->ck;
    const struct node* e = at(p, n);
    uint32_t           tok = at(p, e->a)->tok;
    uint32_t           t = ntype(p, n);
    if (ck->u->toks[tok].kind == T_UPPER) { /* Some v, new where it is needed */
        if (varsize(p, t)) {
            place(p, e->b, ty(p, t)->a);
        } else {
            value(p, e->b, t);
        }
        return;
    }
    uint32_t s = builtin_of(ck, n);
    if (s) {
        builtin_call(p, n, s);
        return;
    }
    uint32_t g = ck->ninst[n];
    if (g == 0) {
        uint32_t f = p->inst ? block_param(p, tok) : 0;
        arguments(p, e->b, f ? ty(p, f)->a : 0, NULL);
        return;
    }
    uint32_t d = ck->gnodes[g].def;
    if (function_ok(p, d)) {
        arguments(p, e->b, ty(p, ck->defs[d].type)->a, ck->gnodes[g].bindings);
        enqueue(p, g);
    }
}

/* Item { 1, x = 0 }: a link takes the reference as it is. */
static void construction(struct program* p, uint32_t n) {
    struct checker*    ck = p->ck;
    const struct node* e = at(p, n);
    uint32_t           d = names_lookup(ck, e->tok);
    if (d == 0 || ntype(p, n) == TY_ERR) {
        return;
    }
    d = def_in_type(ck, ntype(p, n), d); /* of a generic type, its instance's fields */
    uint32_t body = ck->defs[d].node;
    uint32_t fields = ck->defs[d].kind == D_VARIANT ? at(p, body)->a : at(p, at(p, body)->a)->a;
    uint32_t next = fields;
    for (uint32_t a = e->a; a != 0; a = at(p, a)->next) {
        uint32_t f = given_field(ck, fields, a, &next);
        if (f != 0) {
            uint32_t t = field_type(ck, f);
            into(
                p,
                at(p, a)->kind == N_NAMED ? at(p, a)->a : a,
                ty(p, t)->kind == TY_LINK ? 0 : t); /* the field's own address is known */
        }
    }
}

/* Whether n makes a new value, rather than naming one or choosing among
 * them. */
static bool makes(struct program* p, uint32_t n) {
    const struct node* e = at(p, n);
    switch (e->kind) {
        case N_CALL:
        case N_CONS:   return true;
        case N_PREFIX: return p->ck->u->toks[e->tok].kind == T_COPY;
        case N_NAME:   {
            uint32_t d = names_lookup(p->ck, e->tok);
            return p->ck->u->toks[e->tok].kind == T_UPPER
                && (d == 0 || p->ck->defs[d].kind != D_CONST);
        }
        default: return false;
    }
}

static void value(struct program* p, uint32_t n, uint32_t want) {
    if (makes(p, n)) {
        stacked(p, n);
    }
    expression(p, n);
    laid(p, ntype(p, n), LAID_VALUE);
    conversion(p, ntype(p, n), want);
}

/* The parts of n, whose own value has a place. */
static void expression(struct program* p, uint32_t n) {
    const struct node* e = at(p, n);
    uint32_t           t = ntype(p, n);
    switch (e->kind) {
        case N_STR: string(p, n); break;
        case N_NAME:
            name(p, n);
            string(p, n);
            break;
        case N_CALL:   call(p, n); break;
        case N_CONS:   construction(p, n); break;
        case N_FIELD:
        case N_UNARY:  value(p, e->a, 0); break;
        case N_INDEX:
        case N_BINARY:
        case N_RANGE:
            value(p, e->a, 0);
            value(p, e->b, 0);
            break;
        case N_PREFIX:
            if (p->ck->u->toks[e->tok].kind != T_SPAWN) {
                value(p, e->a, 0);
            } else if (p->ck->ninst[n]) {
                spawn_function(p, n, p->ck->ninst[n]);
            } else {
                spawn_program(p, n);
            }
            break;
        case N_AWAIT:
            for (uint32_t a = e->a; a != 0; a = at(p, a)->next) {
                value(p, a, 0);
                awaited(p, a, ty(p, t)->kind == TY_TUPLE ? a : n);
            }
            break;
        case N_AT:     refuse(p, E_RAW, "Raw", "at (A9)"); break;
        case N_ASM:    refuse(p, E_RAW, "Raw", "asm (A9)"); break;
        case N_LET:
        case N_ASSIGN:
        case N_RETURN:
        case N_ASSERT:
        case N_PANIC:
        case N_IF:
        case N_IFLET:
        case N_MATCH:
        case N_SELECT:
        case N_MULTI:
        case N_BLOCK:
        case N_LOOP:
        case N_WHILE:
        case N_FOR:    stmt(p, n, is_unit(t) ? 0 : t, false); break;
        default:       break; /* a literal, a type's word, a jump */
    }
}

/* Whether n is a recv or an await of one task. Its value lands straight in
 * the place it goes to, also under a try. */
static bool lands(struct program* p, uint32_t n) {
    const struct node* e = at(p, n);
    if (e->kind == N_AWAIT) {
        return at(p, e->a)->next == 0;
    }
    uint32_t s = e->kind == N_CALL ? builtin_of(p->ck, n) : 0;
    return s != 0 && strcmp(sys_at(s)->name, "recv") == 0;
}

static void place(struct program* p, uint32_t n, uint32_t want) {
    uint32_t t = ntype(p, n);
    if (t == TY_ERR || want == TY_ERR) {
        return;
    }
    if (t != want && t != TY_NEVER && ty(p, want)->kind == TY_OPT) {
        place(p, n, ty(p, want)->a); /* T where opt T is wanted */
        return;
    }
    const struct node* e = at(p, n);
    bool               tried = e->kind == N_PREFIX && p->ck->u->toks[e->tok].kind == T_TRY;
    uint32_t           source = tried ? e->a : n;
    if (lands(p, source)) {
        if (at(p, source)->kind == N_AWAIT) {
            value(p, at(p, source)->a, 0);
        } else {
            expression(p, source);
        }
        if (!tried) {
            laid(p, t, LAID_VALUE);
        }
        return;
    }
    if (t != want && ty(p, want)->kind == TY_PACKED) {
        value(p, n, 0); /* an enum, packed from where it stands */
        return;
    }
    switch (at(p, n)->kind) {
        case N_IF:
        case N_IFLET:
        case N_MATCH:
        case N_SELECT:
        case N_BLOCK:  stmt(p, n, want, true); return; /* built in each branch */
        default:       break;
    }
    if (makes(p, n)) {
        expression(p, n);
        laid(p, t, LAID_VALUE);
    } else {
        value(p, n, 0);
    }
}

/* x = e, x.f = e, xs[i] = e: a reference retargets what holds one, and any
 * other value is written through. */
static void assign(struct program* p, uint32_t n) {
    const struct node* e = at(p, n);
    if (type_is_reference(p->ck, ntype(p, e->b))) {
        value(p, e->b, 0);
    } else {
        uint32_t t = type_through(p->ck, ntype(p, e->a));
        into(p, e->b, t);
        laid(p, t, LAID_DROP); /* the value written over */
    }
    value(p, e->a, 0);
}

/* The value a pattern takes apart: a new one is held until the pattern's
 * scope ends, and one that has a name already by its own scope. */
static void scrutinee(struct program* p, uint32_t n) {
    uint8_t kind = at(p, n)->kind;
    value(p, n, 0);
    if (kind != N_NAME && kind != N_FIELD && kind != N_INDEX) {
        hold(p, ntype(p, n));
    }
}

/* A name of type t that a for, a case or an arm binds: a value of its own,
 * dropped at the end of the body. */
static void bound(struct program* p, uint32_t t) {
    laid(p, t, LAID_VALUE);
    hold(p, t);
}

/* What the names of an arm of a match on n hold. */
static void arm_names(struct program* p, uint32_t arm, uint32_t n) {
    const struct node* a = at(p, arm);
    uint32_t           t = type_through(p->ck, ntype(p, n));
    if (a->a == 0) {
        return; /* binds no name: a value, a case of none, several or _ */
    }
    t = ty(p, t)->kind == TY_PACKED ? ty(p, t)->a : t;
    if (ty(p, t)->kind == TY_OPT) {
        bound(p, ty(p, t)->a);
        return;
    }
    uint32_t d = def_in_type(p->ck, t, names_lookup(p->ck, a->tok));
    for (uint32_t f = at(p, p->ck->defs[d].node)->a; f != 0; f = at(p, f)->next) {
        bound(p, read_type(p->ck, field_type(p->ck, f)));
    }
}

/* What a for over n binds: each value received or a copy of each element. */
static void loop_name(struct program* p, uint32_t n) {
    uint32_t t = ntype(p, n);
    if (ty(p, t)->kind == TY_RCHAN) {
        bound(p, ty(p, t)->a);
    } else if (ty(p, t)->kind != TY_RANGE) {
        bound(p, read_type(p->ck, ty(p, type_through(p->ck, t))->a));
    }
}

/* What the cases of a select wait on, from the case c on: a channel to
 * receive from or an offer to one, dropped unless its case is the one
 * taken. False if the select is refused. */
static bool waits(struct program* p, uint32_t c) {
    for (uint32_t count = 0; c != 0; c = at(p, c)->next) {
        const struct node* cs = at(p, c);
        if (cs->a == 0) {
            continue; /* default */
        }
        bool until = tok_is(p->ck, cs->tok, "until");
        if (!until && count++ == FN_PARAMS_MAX) {
            check_error(p->ck, 4, "Limit", "more than %u cases", FN_PARAMS_MAX);
            return false;
        }
        value(p, cs->a, 0);
        if (cs->b != 0) {
            uint32_t ch = ntype(p, cs->a);
            ch = ty(p, ch)->kind == TY_OPT ? ty(p, ch)->a : ch;
            uint32_t elem = ty(p, ch)->a;
            value(p, cs->b, varsize(p, elem) ? 0 : elem);
            if (ntype(p, cs->b) != TY_NEVER) {
                hold(p, elem);
            }
        } else if (!until && varsize(p, ntype(p, cs->d)) && stack_item(p->st, p->node, cs->d) == 0)
        {
            check_error(p->ck, E_STACKS, "Stacks", "a received value has no stack");
            return false;
        }
    }
    return true;
}

static void stmt(struct program* p, uint32_t n, uint32_t want, bool in_place) {
    const struct node* e = at(p, n);
    uint32_t           mark = p->held_count;
    switch (e->kind) {
        case N_LET:
            if (varsize(p, ntype(p, e->b))) {
                place(p, e->b, ntype(p, e->b));
            } else {
                value(p, e->b, 0);
            }
            hold(p, ntype(p, e->b));
            return;
        case N_ASSIGN: assign(p, n); return;
        case N_RETURN:
            if (e->a != 0) {
                stmt(p, e->a, e->b != 0 ? p->fn_result : p->result, false);
            }
            drop_from(p, e->b != 0 ? 0 : p->held_mark);
            return;
        case N_BREAK:
        case N_CONTINUE: return;
        case N_ASSERT:
        case N_PANIC:    value(p, e->a, 0); return;
        case N_IF:
        case N_IFLET:
            scrutinee(p, e->a);
            if (e->kind == N_IFLET) {
                bound(p, ty(p, ntype(p, e->a))->a);
            }
            stmt(p, e->b, e->c ? want : 0, e->c && in_place);
            close_scope(p, mark);
            if (e->c) {
                stmt(p, e->c, want, in_place);
            }
            return;
        case N_MATCH: {
            scrutinee(p, e->a);
            uint32_t inner = p->held_count;
            for (uint32_t arm = e->b; arm != 0; arm = at(p, arm)->next) {
                arm_names(p, arm, e->a);
                stmt(p, at(p, arm)->b, want, in_place);
                close_scope(p, inner);
            }
            close_scope(p, mark);
            return;
        }
        case N_SELECT:
            if (!waits(p, e->a)) {
                p->held_count = mark;
                return;
            }
            close_scope(p, mark);
            for (uint32_t c = e->a; c != 0; c = at(p, c)->next) {
                if (at(p, c)->d != 0) {
                    bound(p, ntype(p, at(p, c)->d));
                }
                stmt(p, at(p, c)->c, want, in_place);
                close_scope(p, mark);
            }
            return;
        case N_MULTI: {
            uint32_t l = want && ty(p, want)->kind == TY_TUPLE ? ty(p, want)->a : 0;
            for (uint32_t a = e->a; a != 0; a = at(p, a)->next) {
                value(p, a, l ? ty(p, l)->a : 0);
                l = l ? ty(p, l)->b : 0;
            }
            return;
        }
        case N_BLOCK: block(p, n, want, in_place, false); return;
        case N_LOOP:  stmt(p, e->a, 0, false); return;
        case N_WHILE:
        case N_FOR:
            value(p, e->a, 0);
            if (e->kind == N_FOR) {
                loop_name(p, e->a);
            }
            stmt(p, e->b, 0, false);
            close_scope(p, mark);
            return;
        default: break;
    }
    if (in_place && varsize(p, want)) {
        place(p, n, want);
    } else {
        value(p, n, want);
    }
}

/* ---- the program ---------------------------------------------------------------- */

/* Whether the root can start a program. */
static bool entry_ok(struct checker* ck) {
    uint32_t d = ck->root;
    if (d == 0) {
        ck->def = 0;
        check_unresolved(ck, true, "fn main");
        return false;
    }
    if (ck->defs[d].kind != D_FN || program_arg(ck, d) == TY_ERR) {
        ck->def = d;
        ck->stmt = 0;
        check_error(
            ck,
            8,
            "Type",
            "a program needs a body, no result and at most one transferable argument");
        return false;
    }
    return true;
}

/* The persistent roots: each one's schema has room for its bytes, and the
 * default store has one writer. False when the program is refused whole. */
static bool persistent_ok(struct program* p) {
    static uint8_t       bytes[SCHEMA_BYTES_MAX];
    static struct schema s;
    struct checker*      ck = p->ck;
    uint32_t             count = 0;
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (ck->defs[d].kind != D_PERSIST) {
            continue;
        }
        ck->def = d;
        ck->stmt = 0;
        uint32_t len = shape_write(ck, ck->defs[d].type, bytes);
        if (len == 0 || schema_parse(&s, bytes, len) != 0) {
            uint32_t tok = ck->defs[d].tok;
            check_error(ck, 4, "Limit", "the schema of %.*s", tok_len(ck, tok), tok_text(ck, tok));
            continue;
        }
        count++;
    }
    ck->def = 0;
    if (count == 0 || !ck->raw_store) {
        return true;
    }
    refuse(
        p, E_PERSISTENT, "Persistent", "private records and persistent roots need separate stores");
    return false;
}

static void globals(struct program* p) {
    struct checker* ck = p->ck;
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t           d = ck->prog[i];
        const struct node* g = at(p, ck->defs[d].node);
        if (ck->defs[d].kind != D_GLOBAL) {
            continue;
        }
        ck->def = d;
        ck->stmt = 0;
        laid(p, ck->defs[d].type, LAID_VALUE);
        if (g->c != 0) {
            const char* what = at(p, g->c)->kind == N_ALIGN ? "align" : "section";
            refuse(p, E_RAW, "Raw", "%s on a global (A9)", what);
        } else if (g->b != 0) {
            ck->stmt = 1;
            into(p, g->b, ck->defs[d].type);
        }
    }
}

/* The body of an instance. A generic one has its types refreshed on the
 * nodes first, as the stacks pass does. */
static void instance(struct program* p, uint32_t g) {
    struct checker*     ck = p->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    uint32_t            body = at(p, ck->defs[d].node)->c;
    ck->def = d;
    ck->stmt = 0;
    if (!function_ok(p, d)) {
        return;
    }
    if (ck->defs[d].nvars != 0 || gn->nblocks) {
        check_instance(ck, g);
        ck->def = d;
    }
    ck->stmt = 1;
    uint32_t result = type_subst(ck, type_results(ck, ty(p, ck->defs[d].type)->b), gn->bindings);
    p->inst = p->node = g;
    laid(p, result, LAID_VALUE);
    p->result = p->fn_result = is_unit(result) ? 0 : result;
    p->held_count = p->held_mark = 0;
    for (uint32_t l = ty(p, ck->defs[d].type)->a; l != 0; l = ty(p, l)->b) {
        uint32_t t = type_subst(ck, ty(p, l)->a, gn->bindings);
        laid(p, t, LAID_VALUE);
        hold(p, t);
    }
    if (at(p, body)->kind == N_BLOCK) {
        block(p, body, p->result, false, true);
    } else {
        stmt(p, body, p->result, false);
    }
    close_scope(p, 0);
}

void program_begin(
    struct program* p, struct checker* ck, struct stacks* st, struct co* co, struct hasher* hs) {
    memset(p, 0, sizeof *p);
    p->ck = ck;
    p->st = st;
    p->co = co;
    p->hs = hs;
}

/* The channels a message of type t carries: what one of them moves is a
 * message too. A handle is at a fixed offset (lang/stacks.c), so none lies
 * past the first field whose size varies. */
static void carried(struct program* p, uint32_t t) {
    const struct type* x = ty(p, t);
    if (!has_handle(p->st, t)) {
        return;
    }
    switch (x->kind) {
        case TY_WCHAN:
        case TY_RCHAN: message_tag(p->st, x->a); return;
        case TY_OPT:
            if (type_is_handle(p->ck, x->a)) {
                carried(p, x->a);
            }
            return;
        case TY_FIX: carried(p, x->a); return;
        case TY_REC: {
            const struct node* body = at(p, at(p, p->ck->defs[x->a].node)->a);
            for (uint32_t f = body->a; f != 0; f = at(p, f)->next) {
                uint32_t part = field_type(p->ck, f);
                if (is_resized(p->st, part)) {
                    return;
                }
                carried(p, part);
            }
            return;
        }
        default: return;
    }
}

uint32_t program_validate(struct program* p, const uint32_t* runtime) {
    struct checker* ck = p->ck;
    uint32_t        errors = ck->errors;
    p->blob_count = blob_slots(ck, p->blobs);
    if (p->blob_count > BLOBS_MAX) {
        ck->def = 0;
        check_error(ck, 4, "Limit", "more than %u blobs in a program", BLOBS_MAX);
        return ck->errors - errors;
    }
    if (runtime) {
        for (uint32_t i = 0; i < 3; i++) {
            enqueue(p, inst_of_def(ck, runtime[i]));
        }
    } else {
        if (!entry_ok(ck)) {
            return ck->errors - errors;
        }
        roots_named(p);
        if (!persistent_ok(p)) {
            return UINT32_MAX;
        }
        uint32_t arg = program_arg(ck, ck->root);
        ck->def = ck->root;
        ck->stmt = 0;
        if (arg != TY_UNIT && transferable(p, arg, true)) {
            message_tag(p->st, arg);
        }
        laid(p, arg, LAID_VALUE);
        globals(p);
        enqueue(p, inst_of_def(ck, ck->root));
    }
    /* Bound: each instance is queued once. */
    while (p->inlined_head < p->inlined_tail || p->work_head < p->work_tail) {
        instance(
            p,
            p->inlined_head < p->inlined_tail
                ? p->inlined[p->inlined_head++]
                : p->work[p->work_head++]);
    }
    ck->def = ck->stmt = 0;
    /* Bound: MSGS_MAX. A type met behind a handle joins the table. */
    for (uint32_t i = 0; i < p->st->msg_count; i++) {
        uint32_t t = p->st->msgs[i].type;
        if (ty(p, t)->kind != TY_ARR && transferable(p, t, false)) {
            carried(p, t);
        }
    }
    return ck->errors - errors;
}
