/* lang/hash.c: the two hashes of a definition (docs/lang.md 2, "The two
 * hashes"; docs/source.md 3), both SHA-256 (lib/sha256.c).
 *
 * The text hash is over the full form (lang/fmt.c): the definition's
 * comment and its text with every reference as "@" and a full name. It
 * changes when someone edits the definition or renames what it refers to.
 *
 *   text hash = SHA-256(0x01, the full form)
 *
 * The code hash is over what the emitted code depends on, with every name
 * of a type, field, variant, constant, parameter and local gone: a local is
 * the position of its binding among those in scope (lang/resolve.c), a field its position in the
 * type the checker gave its value, a variant its position in its enum, and
 * a reference to a definition the code hash of what it refers to. So it is
 * computed after the checker, and what is hashed is a graph of nodes: the
 * types, constants, globals and persistent roots a definition reaches, and
 * the instances of the functions it reaches, a function with the types
 * bound to its variables, which is what the checker checks and the emitter
 * emits. A function without variables and block parameters has one
 * instance, and that instance's hash is the function's.
 *
 * Each node is written once as a body, a string of bytes with a slot where
 * each reference stands (the tables below are the format: the byte of each
 * kind is fixed, never an enum's value that a new kind could move).
 * Integers are little-endian, u32 unless said; a string is its length and
 * its bytes, a list its count and its items, so a body delimits itself.
 * Then the graph's strongly connected components are hashed, what is
 * referred to first:
 *
 *   a node alone   SHA-256(0x10, body), each reference 0 and the 32 bytes
 *                  of the code hash referred to
 *   a unit         nodes that reach each other, k of them: types through
 *                  link, a global and a function that reads it when its
 *                  initializer calls the function. Each member m gets
 *                  h(m) = SHA-256(0x13, body) with a reference to a member
 *                  written 1 and 0xFFFFFFFF, then k times
 *                  h(m) = SHA-256(0x13, body) with it written 2 and that
 *                  member's h of the round before: after k rounds two
 *                  members have one h exactly when nothing tells them
 *                  apart. The distinct h in the order of their bytes are
 *                  the unit's classes, numbered from 0, and
 *                  unit hash = SHA-256(0x11, the class count, each class's
 *                  body with a reference to a member written 1 and the
 *                  number of its class)
 *   a member       SHA-256(0x12, the unit hash, its class's number)
 *
 * A function's own bare name is in its body, since a failed check prints
 * it (lang/emit.c fail_line), and a global's and a persistent root's full
 * name, since two globals of one type are two pieces of state; a root's
 * body has its schema hash too (lang/shape.c), since the binary holds the
 * names of its fields and variants and a start compares them. A comment
 * is in no body.
 *
 * Bounded recursion (Tier B): as deep as the tree the parser bounded, and
 * as a type nests. The components are found without recursion, since a
 * chain of calls is as long as the program. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/hash.h"
#include "lib/schema.h"

/* ---- the format --------------------------------------------------------- */

enum { PRE_TEXT = 0x01, PRE_NODE = 0x10, PRE_UNIT = 0x11, PRE_MEMBER = 0x12, PRE_ROUND = 0x13 };

/* A reference inside a preimage. */
enum { REF_HASH = 0, REF_CLASS = 1, REF_ROUND = 2 };

/* The first byte of a node's body. */
enum {
    K_REC = 1,
    K_ENUM = 2,
    K_CONST = 3,
    K_GLOBAL = 4,
    K_PERSIST = 5,
    K_FN = 6,
    K_ENUM_TAGS = 7,        /* explicitly tagged, no variant with fields */
    K_ENUM_TAGS_FIELDS = 8, /* explicitly tagged, some variant with fields */
    K_BOUND_PERSIST = 9,
    K_BLOB = 10 /* in a constant, after its type: the 32-byte id of a blob */
};

/* A type's byte, by the checker's kind. 0: no type is hashed as that kind. */
enum { HT_NAMED = 15 }; /* a rec or an enum: a reference to its definition */
static const uint8_t type_byte[TY_KIND_COUNT] = {
    [TY_UNIT] = 1,        [TY_NEVER] = 2,  [TY_INT] = 3,      [TY_BYTE] = 4,   [TY_FLOAT] = 5,
    [TY_BOOL] = 6,        [TY_I8] = 7,     [TY_I16] = 8,      [TY_I32] = 9,    [TY_U16] = 10,
    [TY_U32] = 11,        [TY_U64] = 12,   [TY_F32] = 13,     [TY_CELL] = 14,  [TY_REC] = HT_NAMED,
    [TY_ENUM] = HT_NAMED, [TY_FIX] = 16,   [TY_ARR] = 17,     [TY_BOUND] = 18, [TY_VEC] = 19,
    [TY_VIEW] = 20,       [TY_REF] = 21,   [TY_LINK] = 22,    [TY_OPT] = 23,   [TY_PACKED] = 24,
    [TY_WCHAN] = 25,      [TY_RCHAN] = 26, [TY_TASK] = 27,    [TY_CAP] = 28,   [TY_FN] = 29,
    [TY_TUPLE] = 30,      [TY_RANGE] = 31, [TY_VAR] = 32,     [TY_PROG] = 33,  [TY_SLICE] = 34,
    [TY_OBJ] = 35,        [TY_OPEN] = 36,  [TY_PROGRAM] = 37,
};

/* A capability kind's byte, after cap's. */
static uint8_t cap_byte(uint32_t kind) {
    switch (kind) {
        case CAP_MEMORY:    return 1;
        case CAP_CHANNEL:   return 2;
        case CAP_ANY:       return 3;
        case CAP_DISPLAY:   return 4;
        case CAP_INPUT:     return 5;
        case CAP_CLIPBOARD: return 8;
        case CAP_SPACE:     return 9;
        case CAP_MAILBOX:   return 10;
        case CAP_INSTANCE:  return 11;
        default:            return 0;
    }
}

/* An expression's byte. X_NONE stands where an optional part is absent. */
enum {
    X_NONE = 0,
    X_LOCAL = 1,   /* the binding's position among those in scope, from 1 */
    X_INT = 2,     /* the value, u64 */
    X_DEC = 3,     /* the literal as written */
    X_STR = 4,     /* the literal as written */
    X_BOOL = 5,    /* a byte */
    X_REF = 6,     /* a constant, a global, a persistent root or a type: a reference */
    X_VARIANT = 7, /* a reference to the enum, the variant's position */
    X_TVAR = 8,    /* a type variable's index */
    X_WORD = 9,    /* a word of the language: a builtin, a type word, Some, None */
    X_MULTI = 10,  /* a list */
    X_FIELD = 11,  /* the value, the field's position */
    X_LEN = 12,    /* the value: its length */
    X_INDEX = 13,
    X_RANGE = 14,
    X_CALL = 15,   /* the head, the list of arguments */
    X_CALLFN = 16, /* a reference to the instance, the list of arguments */
    X_PRINT = 17,  /* the list of arguments, the list of the printers' references */
    X_CONS = 18,   /* 0 and a reference to the rec, or 1, a reference to the enum and the
                      variant's position; the list of fields, each 0 and a value or 1, the
                      field's position and a value */
    X_BLOCK = 19,  /* the count of its parameters, the list of statements */
    X_UNARY = 20,  /* the operator, the operand */
    X_BINARY = 21, /* the operator, left, right */
    X_PREFIX = 22, /* the word, the operand */
    X_START = 23,  /* spawn coro or cell, a reference to the instance, the list of arguments */
    X_AWAIT = 24,  /* a list */
    X_AT = 25,     /* the address, the type of the place: a ref */
    X_ASM = 26,    /* the string, the list of operands */
    X_IF = 27,     /* condition, then, else */
    X_IFLET = 28,  /* value, then, else */
    X_MATCH = 29,  /* the value, the list of arms */
    X_ARM = 30,    /* the head: 1, a reference to the enum and the variant's position, 0
                      and the word, or 2 and a value; or 3 for _; or 4, the count of heads
                      and each; then the count of names bound; the body */
    X_SELECT = 31, /* the list of cases */
    X_CASE = 32,   /* the word, the channel or the deadline, 1 and the count of names
                      bound or 0 and the value sent, the body */
    X_LOOP = 33,
    X_WHILE = 34,
    X_FOR = 35, /* the iterated, the block */
    X_LET = 36, /* let or var, the count of names, the value */
    X_ASSIGN = 37,
    X_RETURN = 38, /* the value, a byte for from */
    X_BREAK = 39,
    X_CONTINUE = 40,
    X_ASSERT = 41,
    X_PANIC = 42,
    X_PROGRAM_START = 45, /* a program value and its boot interface */
    X_BOUND_START = 44,   /* a spawn with explicit namespace bindings */
    X_PROG = 43,          /* prog f: a reference to f's instance */
    X_UNIT = 47,          /* a number with a unit: its type and the folded value's bits,
                             u64; an int that is not negative is the X_INT of its value */
    X_FOR_VAR = 48,       /* writable receive binding, the channel and the block */
    X_SOURCEOF = 49,      /* exact bound source digest, 32 bytes */
};

/* ---- the hasher's tables ------------------------------------------------ */

static void internal(const struct hasher* h, const char* what) {
    /* A bug in the compiler: the checker passed what this pass cannot hash.
     * Never print a hash of a guess. */
    out_printf(h->ck->u->err, "lang: internal: hash: %s\n", what);
    exit(2);
}

static uint32_t def_node(uint32_t d) {
    return d;
}

static uint32_t inst_node(uint32_t g) {
    return DEFS_MAX + g;
}

static uint32_t boot_node(uint32_t t) {
    return DEFS_MAX + GNODES_MAX + t;
}

static const struct node* at(const struct hasher* h, uint32_t n) {
    return &h->ck->u->nodes[n];
}

/* ---- writing a body ----------------------------------------------------- */

static void put(struct hasher* h, const void* p, uint32_t len) {
    if (h->len + len > HASH_BYTES_MAX) {
        h->overflow = 1;
        return;
    }
    memcpy(h->bytes + h->len, p, len);
    h->len += len;
}

static void put_u8(struct hasher* h, uint8_t v) {
    put(h, &v, 1);
}

static void le32(uint8_t* b, uint32_t v) {
    b[0] = (uint8_t)v;
    b[1] = (uint8_t)(v >> 8);
    b[2] = (uint8_t)(v >> 16);
    b[3] = (uint8_t)(v >> 24);
}

static void put_u32(struct hasher* h, uint32_t v) {
    uint8_t b[4];
    le32(b, v);
    put(h, b, 4);
}

static void put_u64(struct hasher* h, uint64_t v) {
    put_u32(h, (uint32_t)v);
    put_u32(h, (uint32_t)(v >> 32));
}

static void put_str(struct hasher* h, const char* s, uint32_t len) {
    put_u32(h, len);
    put(h, s, len);
}

static void put_tok(struct hasher* h, uint32_t tok) {
    const struct tok* t = &h->ck->u->toks[tok];
    put_str(h, h->ck->u->src + t->off, t->len);
}

/* A reference to node to: a slot in the body, and the node queued to be
 * written when it is new. */
static void put_ref(struct hasher* h, uint32_t to) {
    if (to >= boot_node(h->boot_ready)) {
        /* Field types can be interned while writing a generic instance. */
        uint32_t count = h->ck->type_count;
        memset(
            h->nodes + boot_node(h->boot_ready), 0, (count - h->boot_ready) * sizeof h->nodes[0]);
        h->boot_ready = count;
    }
    if (h->edge_count == HASH_EDGES_MAX) {
        h->overflow = 1;
        return;
    }
    h->edges[h->edge_count].off = h->len;
    h->edges[h->edge_count].to = to;
    h->edge_count++;
    if (!h->nodes[to].queued) {
        h->nodes[to].queued = 1;
        h->work[h->work_tail++] = to; /* bounded by HASH_NODES_MAX: each node once */
    }
}

static uint32_t list_count(const struct hasher* h, uint32_t n) {
    uint32_t count = 0;
    for (; n != 0; n = at(h, n)->next) {
        count++;
    }
    return count;
}

/* ---- types -------------------------------------------------------------- */

static void put_type(struct hasher* h, uint32_t t);

/* A list of types, the checker's cons cells from l. */
static void put_type_list(struct hasher* h, uint32_t l, const uint32_t* bindings) {
    struct checker* ck = h->ck;
    put_u32(h, count_types(ck, l));
    for (; l != 0; l = ck->types[l].b) {
        put_type(h, bindings != NULL ? type_subst(ck, ck->types[l].a, bindings) : ck->types[l].a);
    }
}

static void body_type(struct hasher* h, uint32_t d);

static void type_body(struct hasher* h, uint32_t t) {
    const struct type* x = &h->ck->types[t];
    uint8_t            byte = x->kind < TY_KIND_COUNT ? type_byte[x->kind] : 0;
    if (byte == 0) {
        internal(h, "a value of no type");
    }
    put_u8(h, byte);
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM:
            if (h->boot_fields)
                body_type(h, x->a);
            else
                put_ref(h, def_node(x->a));
            break;
        case TY_PROGRAM:
        case TY_PROG:
            if (h->boot_fields)
                put_type(h, x->a);
            break;
        case TY_FIX:
        case TY_BOUND:
            put_u64(h, x->b);
            put_type(h, x->a);
            break;
        case TY_ARR:
        case TY_VEC:
        case TY_VIEW:
        case TY_SLICE:
        case TY_OBJ:
        case TY_OPEN:
        case TY_REF:
        case TY_LINK:
        case TY_OPT:
        case TY_PACKED:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:   put_type(h, x->a); break;
        case TY_CAP:    put_u8(h, cap_byte(x->a)); break;
        case TY_FN:
            put_type_list(h, x->a, NULL);
            put_type_list(h, x->b, NULL);
            break;
        case TY_TUPLE: put_type_list(h, x->a, NULL); break;
        case TY_VAR:   put_u32(h, x->a); break;
        default:       break; /* a scalar, and a prog, whose T no code depends on: its byte */
    }
}

static void put_type(struct hasher* h, uint32_t t) {
    if (h->boot_fields)
        put_ref(h, boot_node(t));
    else
        type_body(h, t);
}

/* ---- names -------------------------------------------------------------- */

/* The position of the field or variant named as tok is among the list from
 * first. */
static uint32_t position(struct hasher* h, uint32_t first, uint32_t tok) {
    uint32_t i = 0;
    for (uint32_t p = first; p != 0; p = at(h, p)->next, i++) {
        if (tok_eq(h->ck, at(h, p)->tok, tok)) {
            return i;
        }
    }
    internal(h, "a field or variant its type does not have");
    return 0;
}

/* The fields a construction of d names: a rec's, or a variant's own. */
static uint32_t fields_of(const struct hasher* h, uint32_t d) {
    const struct def* def = &h->ck->defs[d];
    return def->kind == D_VARIANT ? at(h, def->node)->a : at(h, at(h, def->node)->a)->a;
}

/* A variant: a reference to its enum and its position in it. t is the
 * enum type the checker gave the value, or 0: of a generic enum the
 * variant is its instance's (def_in_type). */
static void put_variant(struct hasher* h, uint32_t d, uint32_t t) {
    d = t != 0 ? def_in_type(h->ck, t, d) : d;
    const struct def* def = &h->ck->defs[d];
    uint32_t          body = at(h, h->ck->defs[def->owner].node)->a;
    put_ref(h, def_node(def->owner));
    put_u32(h, position(h, at(h, body)->a, def->tok));
}

/* The definition the name at tok names, when no local of that name is in
 * scope; 0 for a local's name and for a word. */
static uint32_t named_def(const struct hasher* h, uint32_t tok) {
    const struct unit* u = h->ck->u;
    if (u->tok_def[tok] == UINT32_MAX) {
        internal(h, "a name the resolver did not walk");
    }
    return u->tok_local[tok] != 0 ? 0 : u->tok_def[tok];
}

/* A name where a value or a type word stands, t the type the checker gave
 * it or 0. */
static void put_name(struct hasher* h, uint32_t tok, uint32_t t) {
    struct checker*    ck = h->ck;
    const struct unit* u = ck->u;
    uint32_t           d = named_def(h, tok);
    if (u->tok_local[tok] != 0) {
        put_u8(h, X_LOCAL);
        put_u32(h, u->tok_local[tok]);
        return;
    }
    if (d != 0) {
        if (type_def_named(ck, d)) {
            internal(h, "a named type where no type is written"); /* put_list writes one */
            return;
        }
        switch (ck->defs[d].kind) {
            case D_VARIANT:
                put_u8(h, X_VARIANT);
                put_variant(h, d, t);
                return;
            case D_FN: internal(h, "a function named where it is not called"); return;
            default:
                put_u8(h, X_REF);
                put_ref(h, def_node(d));
                return;
        }
    }
    /* a type variable of the function walked: a letter of its signature */
    if (h->def != 0 && u->toks[tok].kind == T_UPPER) {
        const struct def* def = &ck->defs[h->def];
        for (uint32_t k = 0; k < def->nvars; k++) {
            if (tok_eq(ck, def->vars[k], tok)) {
                put_u8(h, X_TVAR);
                put_u32(h, k);
                return;
            }
        }
    }
    put_u8(h, X_WORD);
    put_tok(h, tok);
}

/* ---- expressions -------------------------------------------------------- */

static void put_expr(struct hasher* h, uint32_t n);

static void put_word(struct hasher* h, const char* word) {
    put_u8(h, X_WORD);
    put_str(h, word, (uint32_t)strlen(word));
}

/* A type where it is written as an expression, after channel, endpoint,
 * decode or load and in an empty value, as the words that write it are
 * hashed: a word each for a scalar and a prefix, a count as its literal, a
 * rec or an enum as a reference. Returns how many words; writes them with
 * write set. Bounded as put_type is. */
static uint32_t put_words(struct hasher* h, uint32_t t, int write) {
    struct checker*    ck = h->ck;
    const struct type* x = &ck->types[t];
    uint32_t           n = 0;
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM:
            if (write) {
                put_u8(h, X_REF);
                put_ref(h, def_node(x->a));
            }
            return 1;
        case TY_PROG:
            if (write) {
                put_word(h, x->a == TY_UNIT ? "prog0" : "prog");
            }
            return x->a == TY_UNIT ? 1 : 1 + put_words(h, x->a, write);
        case TY_PROGRAM:
            if (write) {
                put_word(h, "cap");
                put_word(h, x->a == TY_UNIT ? "prog0" : "prog");
            }
            return x->a == TY_UNIT ? 2 : 2 + put_words(h, x->a, write);
        case TY_CAP:
            if (cap_word(x->a) == NULL) {
                internal(h, "a capability of no kind's word");
                return 2;
            }
            if (write) {
                put_word(h, type_word(x->kind));
                put_word(h, cap_word(x->a));
            }
            return 2;
        case TY_FIX:
        case TY_BOUND:
            if (write) {
                put_word(h, type_word(x->kind));
                put_u8(h, X_INT);
                put_u64(h, x->b);
            }
            return 2 + put_words(h, x->a, write);
        case TY_FN: /* no expression writes one: words that tell it apart */
            if (write) {
                put_word(h, "fn");
            }
            n = 2;
            for (uint32_t l = x->a; l != 0; l = ck->types[l].b) {
                n += put_words(h, ck->types[l].a, write);
            }
            if (write) {
                put_word(h, "->");
            }
            for (uint32_t l = x->b; l != 0; l = ck->types[l].b) {
                n += put_words(h, ck->types[l].a, write);
            }
            return n;
        default:
            if (type_word(x->kind) == NULL) {
                internal(h, "a named type of no type word");
            }
            if (write) {
                put_word(h, type_word(x->kind));
            }
            return x->kind <= TY_CELL ? 1 : 1 + put_words(h, x->a, write);
    }
}

/* The named type a list's item names, where a type is written as an
 * expression: 0 for any other item. */
static uint32_t named_item(const struct hasher* h, uint32_t n) {
    const struct node* e = at(h, n);
    uint32_t           d = e->kind == N_NAME ? named_def(h, e->tok) : 0;
    return d != 0 && type_def_named(h->ck, d) ? d : 0;
}

/* The type a list's item is, where a type is written as an expression in
 * parentheses, a generic type's name and its arguments, "(Box int)": what
 * the checker left on the call the parser made of it (lang/call.c
 * paren_type); 0 for any other item. Some v, the one value with an
 * upper-case head, is an opt and no rec or enum. */
static uint32_t paren_item(const struct hasher* h, uint32_t n) {
    const struct node* e = at(h, n);
    if (e->kind != N_CALL || at(h, e->a)->kind != N_NAME
        || h->ck->u->toks[at(h, e->a)->tok].kind != T_UPPER)
    {
        return 0;
    }
    uint32_t t = h->ck->ntype[n];
    return h->ck->types[t].kind == TY_REC || h->ck->types[t].kind == TY_ENUM ? t : 0;
}

/* A list, with a named type in it written as its structure's words, so
 * that "rchan Msg" is hashed as "rchan arr byte" is (lang.md 2, "The
 * two hashes": a named type is its structure to the code). */
static void put_list(struct hasher* h, uint32_t n) {
    uint32_t count = 0;
    for (uint32_t m = n; m != 0; m = at(h, m)->next) {
        uint32_t d = named_item(h, m);
        count += d != 0 ? put_words(h, h->ck->defs[d].type, 0) : 1;
    }
    put_u32(h, count);
    for (; n != 0; n = at(h, n)->next) {
        uint32_t d = named_item(h, n);
        uint32_t t = paren_item(h, n);
        if (d != 0) {
            put_words(h, h->ck->defs[d].type, 1);
        } else if (t != 0) {
            put_words(h, t, 1); /* an instance of a generic type: one reference */
        } else {
            put_expr(h, n);
        }
    }
}

/* The instance the checker made for the call or spawn at n. */
static void put_instance(struct hasher* h, uint32_t n) {
    uint32_t g = h->ck->ninst[n];
    if (g == 0) {
        internal(h, "a call with no instance");
    }
    put_ref(h, inst_node(g));
}

/* print expands to the prelude's printers by its arguments' types
 * (lang/ccall.c): the ones the tree has, in this order. */
static void put_printers(struct hasher* h) {
    static const char* const printers[] = {
        "printbytes", "printint", "printuint", "printfloat", "printbool", "printflush",
    };
    struct checker* ck = h->ck;
    uint32_t        none[FN_VARS_MAX] = { 0 };
    uint32_t        found[sizeof printers / sizeof printers[0]];
    uint32_t        count = 0;
    for (uint32_t i = 0; i < sizeof printers / sizeof printers[0]; i++) {
        uint32_t d = names_find(ck, NS_ROOT, printers[i], (uint32_t)strlen(printers[i]));
        if (d != 0 && ck->defs[d].kind == D_FN && ck->defs[d].rooted) {
            found[count++] = instance_get(ck, d, none, NULL, 0);
        }
    }
    put_u32(h, count);
    for (uint32_t i = 0; i < count; i++) {
        put_ref(h, inst_node(found[i]));
    }
}

static void put_call(struct hasher* h, uint32_t n) {
    struct checker*    ck = h->ck;
    const struct node* e = at(h, n);
    const struct node* head = at(h, e->a);
    uint32_t           d = head->kind == N_NAME ? named_def(h, head->tok) : 0;
    if (d && ck->defs[d].builtin) {
        const char* name = sys_at(ck->defs[d].builtin)->name;
        put_u8(h, X_CALL);
        put_word(h, name);
        if (!strcmp(name, "std.instance.start") || !strcmp(name, "std.instance.start_program"))
            put_ref(h, boot_node(type_plain(ck, start_arg(ck, e->b))));
        if (!strcmp(name, "std.instance.open_boot")) {
            uint32_t program = start_arg(ck, e->b);
            put_ref(h, boot_node(type_plain(ck, ck->types[program].a)));
        }
        put_list(h, e->b);
        return;
    }
    if (d != 0 && ck->defs[d].kind == D_FN) {
        put_u8(h, X_CALLFN);
        put_instance(h, n);
        put_list(h, e->b);
        return;
    }
    if (head->kind == N_NAME && d == 0 && ck->u->tok_local[head->tok] == 0) {
        uint32_t s = sys_lookup(tok_text(ck, head->tok), (uint32_t)tok_len(ck, head->tok));
        if (s != 0 && sys_at(s)->special == SB_PRINT) {
            put_u8(h, X_PRINT);
            put_list(h, e->b);
            put_printers(h);
            return;
        }
        if (s != 0 && sys_at(s)->special == SB_SOURCEOF) {
            put_u8(h, X_SOURCEOF);
            put(h, &ck->cfields[e->c], 32);
            return;
        }
        if (s != 0 && sys_at(s)->special == SB_PROG) {
            /* the program's code hash: so the hash of what holds it covers
             * what the program reaches, a cycle when it holds itself */
            put_u8(h, X_PROG);
            put_instance(h, n);
            return;
        }
    }
    put_u8(h, X_CALL);
    put_expr(h, e->a);
    put_list(h, e->b);
}

static void put_cons(struct hasher* h, uint32_t n) {
    const struct node* e = at(h, n);
    uint32_t           d = named_def(h, e->tok);
    if (d == 0 || (h->ck->defs[d].kind != D_TYPE && h->ck->defs[d].kind != D_VARIANT)) {
        internal(h, "a construction of no type");
    }
    d = def_in_type(h->ck, h->ck->ntype[n], d); /* of a generic type, its instance */
    put_u8(h, X_CONS);
    if (h->ck->defs[d].kind == D_VARIANT) {
        put_u8(h, 1);
        put_variant(h, d, 0);
    } else {
        put_u8(h, 0);
        put_ref(h, def_node(d));
    }
    put_u32(h, list_count(h, e->a));
    for (uint32_t a = e->a; a != 0; a = at(h, a)->next) {
        if (at(h, a)->kind == N_NAMED) {
            put_u8(h, 1);
            put_u32(h, position(h, fields_of(h, d), at(h, a)->tok));
            put_expr(h, at(h, a)->a);
        } else {
            put_u8(h, 0);
            put_expr(h, a);
        }
    }
}

/* x.f: the position of f in the rec the checker gave x, or the length of a
 * sized value (lang/expr.c check_field). */
static void put_field(struct hasher* h, uint32_t n) {
    struct checker*    ck = h->ck;
    const struct node* e = at(h, n);
    uint32_t           base = ck->ntype[e->a];
    uint32_t           through = base != 0 ? type_through(ck, base) : 0;
    if (through != 0 && type_is_sized(ck, through) && tok_is(ck, e->tok, "len")) {
        put_u8(h, X_LEN);
        put_expr(h, e->a);
        return;
    }
    if (through == 0 || ck->types[through].kind != TY_REC) {
        internal(h, "a field of no rec");
    }
    put_u8(h, X_FIELD);
    put_expr(h, e->a);
    put_u32(h, position(h, fields_of(h, ck->types[through].a), e->tok));
}

/* One head of an arm: a variant, Some or None, or a value, a literal or a
 * constant, put as the expression it is. */
static void put_head(struct hasher* h, uint32_t n) {
    const struct node* e = at(h, n);
    uint32_t           d = e->kind == N_NAME ? named_def(h, e->tok) : 0;
    if (d != 0 && h->ck->defs[d].kind == D_VARIANT) {
        put_u8(h, 1);
        put_variant(h, d, h->scrut);
    } else if (e->kind == N_INT || d != 0) {
        put_u8(h, 2);
        put_expr(h, n);
    } else {
        put_u8(h, 0);
        put_tok(h, e->tok); /* Some, None */
    }
}

static void put_arm(struct hasher* h, uint32_t n) {
    const struct node* e = at(h, n);
    uint32_t           heads = list_count(h, e->c);
    put_u8(h, X_ARM);
    if (heads == 1) {
        put_head(h, e->c);
    } else if (heads == 0) {
        put_u8(h, 3); /* _ */
    } else {
        put_u8(h, 4);
        put_u32(h, heads);
        for (uint32_t c = e->c; c != 0; c = at(h, c)->next) {
            put_head(h, c);
        }
    }
    put_u32(h, list_count(h, e->a));
    put_expr(h, e->b);
}

static void put_case(struct hasher* h, uint32_t n) {
    const struct node* e = at(h, n);
    put_u8(h, X_CASE);
    put_tok(h, e->tok);
    put_expr(h, e->a);
    put_expr(h, e->b);
    put_u32(h, list_count(h, e->d));
    put_expr(h, e->c);
}

/* spawn coro f a b, spawn cell f a b: the instance started and its arguments. */
/* A spawn with no name given names its cell, when it names one, by the
 * last word of its function's namespace (lang/program.c, roots_spawn_word),
 * which is in no node the hash covers: the word is put, so that a spawned
 * function moved to another namespace changes the spawner's code hash.
 * Decision: put for every such spawn, named or not, since which spawns
 * name a cell is known from the whole program alone (lang/program.c,
 * roots_named), and a hash that differs where the emitted code does not
 * is safe, where one alike for two tables is not. */
static void put_spawn_word(struct hasher* h, uint32_t n) {
    char     f[DEF_STR_MAX];
    uint32_t g = h->ck->ninst[n];
    if (g == 0) {
        internal(h, "a spawn with no instance");
    }
    def_str(h->ck, h->ck->gnodes[g].def, f);
    char* last = strrchr(f, '.');
    if (last == NULL) {
        put_str(h, "", 0); /* the root namespace: no word, which the last checks refuse */
        return;
    }
    *last = 0;
    const char* word = strrchr(f, '.');
    word = word != NULL ? word + 1 : f;
    put_str(h, word, (uint32_t)strlen(word));
}

static void put_start(struct hasher* h, uint32_t n) {
    const struct node* e = at(h, n);
    int                program = h->ck->ninst[n] == 0;
    put_u8(h, program ? X_PROGRAM_START : e->b ? X_BOUND_START : X_START);
    put_tok(h, e->tok);
    put_u8(h, e->flags & NF_SPAWN_KIND);
    if (program) {
        h->writing->contextual = 1;
        uint32_t head = at(h, e->a)->a;
        put_expr(h, head);
        put_ref(h, boot_node(h->ck->types[h->ck->ntype[head]].a));
    } else
        put_instance(h, n);
    put_list(h, at(h, e->a)->kind == N_CALL ? at(h, e->a)->b : 0);
    if (e->b != 0) {
        put_u32(h, list_count(h, e->b));
        for (uint32_t p = e->b; p != 0; p = at(h, p)->next) {
            put_tok(h, at(h, p)->tok);
        }
    }
    if (!program && (e->flags & NF_SPAWN_KIND) != NF_SPAWN_CORO && spawn_name_node(h->ck, n) == 0) {
        put_spawn_word(h, n);
    }
}

/* The nodes that are a byte and their parts in order: a, b, c as far as
 * the kind has them. */
static int put_plain(struct hasher* h, const struct node* e) {
    static const struct {
        uint8_t byte;
        uint8_t parts;
    } plain[N_KIND_COUNT] = {
        [N_INDEX] = { X_INDEX, 2 },       [N_RANGE] = { X_RANGE, 2 },   [N_IF] = { X_IF, 3 },
        [N_IFLET] = { X_IFLET, 3 },       [N_LOOP] = { X_LOOP, 1 },     [N_WHILE] = { X_WHILE, 2 },
        [N_FOR] = { X_FOR, 2 },           [N_ASSIGN] = { X_ASSIGN, 2 }, [N_BREAK] = { X_BREAK, 0 },
        [N_CONTINUE] = { X_CONTINUE, 0 }, [N_ASSERT] = { X_ASSERT, 1 }, [N_PANIC] = { X_PANIC, 1 },
    };
    if (plain[e->kind].byte == 0) {
        return 0;
    }
    put_u8(h, e->kind == N_FOR && (e->flags & NF_FOR_VAR) ? X_FOR_VAR : plain[e->kind].byte);
    if (plain[e->kind].parts > 0) {
        put_expr(h, e->a);
    }
    if (plain[e->kind].parts > 1) {
        put_expr(h, e->b);
    }
    if (plain[e->kind].parts > 2) {
        put_expr(h, e->c);
    }
    return 1;
}

/* The literals and the nodes that hold a word of the language. */
static int put_leaf(struct hasher* h, uint32_t n) {
    struct checker*    ck = h->ck;
    const struct node* e = at(h, n);
    uint64_t           v = 0;
    if ((e->kind == N_INT || e->kind == N_DEC) && e->a != 0) {
        /* Decision: the folded value and its type, as a constant is its
         * type and value to the code: 5ms and 5000us are one code, a unit
         * whose constant changes in value or in type changes what is
         * written with it. A literal's type is its place's, which the
         * code around it hashes; a unit's is the constant's and stands
         * nowhere else, so it is written here. An int that is not
         * negative is the one case a literal with no context writes, and
         * is hashed as that literal: the 5000000 of a twin written without
         * units, with Time as its structure, is the same code. */
        uint32_t t = type_scalar(ck, ck->ntype[n]);
        int64_t  i;
        v = unit_bits(ck, n);
        memcpy(&i, &v, sizeof i);
        if (t == TY_INT && i >= 0) {
            put_u8(h, X_INT);
        } else {
            put_u8(h, X_UNIT);
            put_type(h, ck->ntype[n]);
        }
        put_u64(h, v);
        return 1;
    }
    switch (e->kind) {
        case N_INT:
            if (!tok_u64(ck->u, e->tok, &v)) {
                internal(h, "an integer literal past 64 bits");
            }
            put_u8(h, X_INT);
            put_u64(h, v);
            return 1;
        case N_DEC:
        case N_STR:
            put_u8(h, e->kind == N_DEC ? X_DEC : X_STR);
            put_tok(h, e->tok);
            return 1;
        case N_BOOL:
            put_u8(h, X_BOOL);
            put_u8(h, ck->u->toks[e->tok].kind == T_TRUE);
            return 1;
        case N_UNARY:
            put_u8(h, X_UNARY);
            put_tok(h, e->tok);
            put_expr(h, e->a);
            return 1;
        case N_BINARY:
            put_u8(h, X_BINARY);
            put_tok(h, e->tok);
            put_expr(h, e->a);
            put_expr(h, e->b);
            return 1;
        case N_LET:
            put_u8(h, X_LET);
            put_tok(h, e->tok);
            put_u32(h, list_count(h, e->a));
            put_expr(h, e->b);
            return 1;
        case N_ASM:
            put_u8(h, X_ASM);
            put_tok(h, at(h, e->a)->tok);
            put_list(h, e->b);
            return 1;
        default: return 0;
    }
}

static void put_expr(struct hasher* h, uint32_t n) {
    struct checker* ck = h->ck;
    if (n == 0) {
        put_u8(h, X_NONE);
        return;
    }
    const struct node* e = at(h, n);
    if (put_plain(h, e) || put_leaf(h, n)) {
        return;
    }
    switch (e->kind) {
        case N_NAME:  put_name(h, e->tok, h->ck->ntype[n]); break;
        case N_FIELD: put_field(h, n); break;
        case N_CALL:  put_call(h, n); break;
        case N_CONS:  put_cons(h, n); break;
        case N_ARM:   put_arm(h, n); break;
        case N_CASE:  put_case(h, n); break;
        case N_MULTI:
        case N_AWAIT:
            put_u8(h, e->kind == N_MULTI ? X_MULTI : X_AWAIT);
            put_list(h, e->a);
            break;
        case N_BLOCK:
            put_u8(h, X_BLOCK);
            put_u32(h, list_count(h, e->a));
            put_list(h, e->b);
            break;
        case N_PREFIX:
            if (ck->u->toks[e->tok].kind == T_SPAWN) {
                put_start(h, n);
                break;
            }
            put_u8(h, X_PREFIX);
            put_tok(h, e->tok);
            put_expr(h, e->a);
            break;
        case N_AT:
            /* the type the checker left on the node, a ref to what is at
             * the address: in a generic instance the type written may be
             * a variable, which only the instance's check resolves */
            put_u8(h, X_AT);
            put_expr(h, e->a);
            put_type(h, ck->ntype[n]);
            break;
        case N_MATCH: {
            /* the enum matched, which an arm's variant is of (put_arm) */
            uint32_t saved = h->scrut;
            uint32_t t = h->ck->ntype[e->a] != 0 ? type_through(h->ck, h->ck->ntype[e->a]) : 0;
            put_u8(h, X_MATCH);
            put_expr(h, e->a);
            h->scrut = h->ck->types[t].kind == TY_PACKED ? h->ck->types[t].a : t;
            put_list(h, e->b);
            h->scrut = saved;
            break;
        }
        case N_SELECT:
            put_u8(h, X_SELECT);
            put_list(h, e->a);
            break;
        case N_RETURN:
            put_u8(h, X_RETURN);
            put_expr(h, e->a);
            put_u8(h, e->b != 0);
            break;
        default: internal(h, "a node that is no expression"); break;
    }
}

/* ---- the bodies --------------------------------------------------------- */

static void put_full_name(struct hasher* h, uint32_t d) {
    char name[DEF_STR_MAX];
    def_str(h->ck, d, name);
    put_str(h, name, (uint32_t)strlen(name));
}

/* A rec or an enum. A named type is its structure as put_type writes it, so
 * its code hash is its structure's as a node alone; no other node refers
 * to it, since every type is its structure to the hasher (lang/check.c,
 * check_structural). */
static void body_type(struct hasher* h, uint32_t d) {
    struct checker*    ck = h->ck;
    const struct node* body = at(h, at(h, ck->defs[d].node)->a);
    if (type_def_named(ck, d)) {
        put_type(h, ck->defs[d].type);
        return;
    }
    if (body->kind == N_REC) {
        put_u8(h, K_REC);
        put_u32(h, list_count(h, body->a));
        for (uint32_t p = body->a; p != 0; p = at(h, p)->next) {
            put_type(h, field_type(ck, p));
        }
        return;
    }
    int tag_only = type_is_tag_only(ck, type_of_def(ck, d));
    put_u8(h, tag_only ? K_ENUM_TAGS : body->b ? K_ENUM_TAGS_FIELDS : K_ENUM);
    if (body->b) {
        put_u8(h, type_byte[type_enum_tag(ck, type_of_def(ck, d))]);
    }
    put_u32(h, list_count(h, body->a));
    for (uint32_t v = body->a; v != 0; v = at(h, v)->next) {
        if (body->b) {
            put_u64(h, variant_tag(h->ck->u, v));
            if (tag_only) {
                continue;
            }
        }
        put_u32(h, list_count(h, at(h, v)->a));
        for (uint32_t p = at(h, v)->a; p != 0; p = at(h, p)->next) {
            put_type(h, field_type(ck, p));
        }
    }
}

/* A constant of a rec, after the reference to the rec put_type wrote: each
 * field's folded value in field order (lang/const.c), a scalar's as a
 * scalar constant's value is written, a buffer n byte's bytes as a string, and a
 * prog as prog f is, X_PROG and a reference to the program's instance, or
 * X_NONE for the zero prog a construction left out. So its code hash
 * changes with the rec, a field's value and the program's code hash, and
 * not with a name. */
static void put_const_rec(struct hasher* h, uint32_t d) {
    struct checker*    ck = h->ck;
    const struct def*  def = &ck->defs[d];
    const uint64_t*    v = &ck->cfields[def->value];
    const struct node* body = at(h, at(h, ck->defs[ck->types[def->type].a].node)->a);
    uint32_t           i = 0;
    for (uint32_t p = body->a; p != 0; p = at(h, p)->next, i++) {
        switch (const_field(ck, field_type(ck, p))) {
            case CF_SCALAR: put_u64(h, v[i]); break;
            case CF_BOUND:  {
                uint32_t len = v[i] != 0 ? str_decode(ck, (uint32_t)v[i], NULL, 0) : 0;
                put_u32(h, len);
                if (h->len + len > HASH_BYTES_MAX) {
                    h->overflow = 1;
                    return;
                }
                h->len += len != 0 ? str_decode(ck, (uint32_t)v[i], h->bytes + h->len, len) : 0;
                break;
            }
            case CF_PROG:
                if (v[i] == 0) {
                    put_u8(h, X_NONE);
                    break;
                }
                put_u8(h, X_PROG);
                put_ref(h, inst_node((uint32_t)v[i]));
                break;
            default: internal(h, "a field of a constant the checker did not fold"); break;
        }
    }
}

static void body_def(struct hasher* h, uint32_t d) {
    struct checker*    ck = h->ck;
    const struct def*  def = &ck->defs[d];
    const struct node* n = at(h, def->node);
    /* a type's own type is made where it is named (lang/types.c), so its
     * definition holds none */
    if (def->state != DS_DONE || def->type == TY_ERR || (def->type == 0 && def->kind != D_TYPE)) {
        internal(h, "a definition the checker did not pass");
    }
    h->def = 0;
    switch (def->kind) {
        case D_TYPE: body_type(h, d); break;
        case D_CONST:
            put_u8(h, K_CONST);
            put_type(h, def->type);
            uint8_t blob[32];
            if (const_blob(ck, d, blob)) {
                put_u8(h, K_BLOB);
                put(h, blob, sizeof blob);
            } else if (ck->types[def->type].kind == TY_SLICE) {
                put_tok(h, at(h, (uint32_t)def->value)->tok); /* the literal as written */
            } else if (ck->types[def->type].kind == TY_REC) {
                put_const_rec(h, d);
            } else {
                put_u64(h, def->value);
            }
            break;
        case D_GLOBAL:
            put_u8(h, K_GLOBAL);
            put_full_name(h, d);
            put_type(h, def->type);
            put_expr(h, n->b);
            put_u32(h, list_count(h, n->c));
            for (uint32_t a = n->c; a != 0; a = at(h, a)->next) {
                put_u8(h, at(h, a)->kind == N_ALIGN ? 1 : 2);
                put_tok(h, at(h, at(h, a)->a)->tok);
            }
            break;
        case D_PERSIST: {
            /* the schema hash too: the binary holds the schema, its fields'
             * and variants' names, which a start compares with an entry's */
            uint8_t  schema[SCHEMA_BYTES_MAX];
            uint8_t  sh[SHA256_SIZE];
            uint32_t len = shape_write(ck, def->type, schema);
            put_u8(h, n->b ? K_BOUND_PERSIST : K_PERSIST);
            if (n->b)
                put_tok(h, n->b);
            put_full_name(h, d);
            put_type(h, def->type);
            sha256(schema, len, sh);
            put(h, sh, len != 0 ? SHA256_SIZE : 0);
            break;
        }
        default: internal(h, "a definition that is no node"); break;
    }
}

/* An instance: the function's bare name, the types bound to its variables,
 * its signature with them in, and its body. A generic instance has its
 * types put on the nodes first, as the passes after the checker do
 * (lang/roots.c walk_instance). */
static void body_instance(struct hasher* h, uint32_t g) {
    struct checker*     ck = h->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    const struct def*   def = &ck->defs[d];
    const struct node*  fn = at(h, def->node);
    uint32_t            sig = def->type;
    if (gn->kind != G_FN || sig == 0 || sig == TY_ERR) {
        internal(h, "an instance the checker did not pass");
    }
    if (def->nvars != 0 || ck->gnodes[g].nblocks) {
        uint32_t errors = ck->errors;
        check_instance(ck, g);
        ck->def = 0;
        ck->stmt = 0;
        if (ck->errors != errors) {
            internal(h, "an instance that checks differently the second time");
        }
    }
    h->def = d;
    put_u8(h, K_FN);
    put_tok(h, def->tok);
    put_u8(h, fn->flags & (NF_RAW | NF_SCRUB));
    put_u32(h, def->nvars);
    for (uint32_t k = 0; k < def->nvars; k++) {
        put_type(h, gn->bindings[k]);
    }
    put_type_list(h, ck->types[sig].a, gn->bindings);
    put_type_list(h, ck->types[sig].b, gn->bindings);
    /* The trailer commits even to nested prog arguments erased by ordinary code. */
    if (fn->a && !fn->b && !def->nvars) {
        uint32_t arg = program_arg(ck, d);
        if (arg != TY_ERR)
            put_ref(h, boot_node(type_plain(ck, arg)));
    }
    put_expr(h, fn->c);
    h->def = 0;
}

/* Writes every node the root reaches, each once. */
static void write_bodies(struct hasher* h, uint32_t root) {
    h->nodes[root].queued = 1;
    h->work[h->work_tail++] = root;
    /* Bound: each node is queued once. */
    while (h->work_head < h->work_tail && !h->overflow) {
        uint32_t      id = h->work[h->work_head++];
        struct hnode* node = &h->nodes[id];
        h->writing = node;
        node->off = h->len;
        node->edge_first = h->edge_count;
        if (id >= boot_node(0)) {
            h->boot_fields = 1;
            type_body(h, id - boot_node(0));
            h->boot_fields = 0;
        } else if (id >= DEFS_MAX) {
            body_instance(h, id - DEFS_MAX);
        } else {
            node->contextual = h->ck->defs[id].kind == D_PERSIST;
            body_def(h, id);
        }
        node->len = h->len - node->off;
        node->edge_count = h->edge_count - node->edge_first;
    }
}

/* ---- hashing ------------------------------------------------------------ */

/* The class of a member of the unit being hashed, or its h of the round
 * before; what a reference to it is written as. */
struct unit_view {
    int             mode;                /* REF_HASH: no unit; REF_CLASS, REF_ROUND */
    uint32_t        unit;                /* the unit's number */
    const uint32_t* klass;               /* REF_CLASS: per member; NULL writes 0xFFFFFFFF */
    const uint8_t (*round)[SHA256_SIZE]; /* REF_ROUND: per member */
};

/* SHA-256 of pre and the node's body, each reference written by the view. */
static void feed_body(
    const struct hasher* h, struct sha256* sha, uint32_t id, const struct unit_view* view) {
    const struct hnode* node = &h->nodes[id];
    if (node->contextual && id >= DEFS_MAX && id < boot_node(0)) {
        uint32_t           d = h->ck->gnodes[id - DEFS_MAX].def;
        const struct node* fn = at(h, h->ck->defs[d].node);
        if (!fn->b && (!fn->a || program_arg(h->ck, d) != TY_ERR)) {
            /* A program's namespace determines its default word and relative root keys. */
            char ns[DEF_STR_MAX];
            ns_str(h->ck->u, h->ck->defs[d].ns, ns, sizeof ns);
            uint8_t header[5] = { 0xf0 };
            size_t  n = strlen(ns);
            le32(header + 1, (uint32_t)n);
            sha256_update(sha, header, sizeof header);
            sha256_update(sha, ns, n);
        }
    }
    uint32_t from = node->off;
    for (uint32_t i = 0; i < node->edge_count; i++) {
        const struct hedge* e = &h->edges[node->edge_first + i];
        const struct hnode* to = &h->nodes[e->to];
        uint8_t             b[5];
        sha256_update(sha, h->bytes + from, e->off - from);
        from = e->off;
        if (view->mode == REF_HASH || to->unit != view->unit) {
            b[0] = REF_HASH;
            sha256_update(sha, b, 1);
            sha256_update(sha, to->hash, SHA256_SIZE);
        } else if (view->mode == REF_ROUND) {
            b[0] = REF_ROUND;
            sha256_update(sha, b, 1);
            sha256_update(sha, view->round[to->member], SHA256_SIZE);
        } else {
            b[0] = REF_CLASS;
            le32(b + 1, view->klass != NULL ? view->klass[to->member] : UINT32_MAX);
            sha256_update(sha, b, 5);
        }
    }
    sha256_update(sha, h->bytes + from, node->off + node->len - from);
}

static void hash_body(
    const struct hasher* h, uint8_t pre, uint32_t id, const struct unit_view* view, uint8_t* out) {
    struct sha256 sha;
    sha256_init(&sha);
    sha256_update(&sha, &pre, 1);
    feed_body(h, &sha, id, view);
    sha256_final(&sha, out);
}

/* The members' numbers in the order of their h's bytes, by insertion:
 * a unit has at most HASH_UNIT_MAX members. */
static void sort_members(struct hasher* h, uint32_t k, uint32_t* order) {
    for (uint32_t i = 0; i < k; i++) {
        uint32_t j = i;
        for (; j > 0 && memcmp(h->round[order[j - 1]], h->round[i], SHA256_SIZE) > 0; j--) {
            order[j] = order[j - 1];
        }
        order[j] = i;
    }
}

/* Hashes the unit whose k members are members[0..k). */
static int hash_unit(struct hasher* h, const uint32_t* members, uint32_t k, uint32_t unit) {
    static uint32_t  order[HASH_UNIT_MAX];
    static uint32_t  klass[HASH_UNIT_MAX];
    struct unit_view view = { REF_CLASS, unit, NULL, NULL };
    if (k > HASH_UNIT_MAX) {
        out_printf(
            h->ck->u->err,
            "lang: hash: more than %u definitions reach each other in one cycle\n",
            HASH_UNIT_MAX);
        return 0;
    }
    for (uint32_t i = 0; i < k; i++) {
        h->nodes[members[i]].member = i;
        hash_body(h, PRE_ROUND, members[i], &view, h->round[i]);
    }
    view.mode = REF_ROUND;
    view.round = h->round;
    for (uint32_t r = 0; r < k; r++) {
        for (uint32_t i = 0; i < k; i++) {
            hash_body(h, PRE_ROUND, members[i], &view, h->next[i]);
        }
        memcpy(h->round, h->next, (size_t)k * SHA256_SIZE);
    }
    sort_members(h, k, order);
    uint32_t classes = 0;
    for (uint32_t i = 0; i < k; i++) {
        if (i != 0 && memcmp(h->round[order[i - 1]], h->round[order[i]], SHA256_SIZE) != 0) {
            classes++;
        }
        klass[order[i]] = classes;
    }
    classes++;
    /* the unit: each class's body, a reference to a member as its class */
    struct sha256 sha;
    uint8_t       b[5] = { PRE_UNIT };
    uint8_t       uhash[SHA256_SIZE];
    view.mode = REF_CLASS;
    view.klass = klass;
    le32(b + 1, classes);
    sha256_init(&sha);
    sha256_update(&sha, b, 5);
    for (uint32_t i = 0; i < k; i++) {
        if (i == 0 || klass[order[i]] != klass[order[i - 1]]) {
            feed_body(h, &sha, members[order[i]], &view);
        }
    }
    sha256_final(&sha, uhash);
    for (uint32_t i = 0; i < k; i++) {
        b[0] = PRE_MEMBER;
        le32(b + 1, klass[i]);
        sha256_init(&sha);
        sha256_update(&sha, b, 1);
        sha256_update(&sha, uhash, SHA256_SIZE);
        sha256_update(&sha, b + 1, 4);
        sha256_final(&sha, h->nodes[members[i]].hash);
    }
    return 1;
}

/* One strongly connected component, its members members[0..k): a node
 * alone that does not refer to itself, or a unit. */
static int hash_component(void* arg, uint32_t* members, uint32_t k, uint32_t unit) {
    struct hasher*      h = arg;
    const struct hnode* node = &h->nodes[members[0]];
    int                 cyclic = k > 1;
    for (uint32_t i = 0; i < node->edge_count && !cyclic; i++) {
        cyclic = h->edges[node->edge_first + i].to == members[0];
    }
    /* Dependencies outside the component already have their answer. */
    int contextual = 0;
    for (uint32_t i = 0; i < k && !contextual; i++) {
        const struct hnode* member = &h->nodes[members[i]];
        contextual = member->contextual;
        for (uint32_t j = 0; j < member->edge_count && !contextual; j++)
            contextual = h->nodes[h->edges[member->edge_first + j].to].contextual;
    }
    for (uint32_t i = 0; i < k; i++) {
        h->nodes[members[i]].unit = unit;
        h->nodes[members[i]].contextual = contextual;
    }
    if (cyclic) {
        return hash_unit(h, members, k, unit);
    }
    struct unit_view view = { REF_HASH, 0, NULL, NULL };
    hash_body(h, PRE_NODE, members[0], &view, h->nodes[members[0]].hash);
    return 1;
}

/* Tarjan's algorithm from root, with its recursion as a stack of nodes and
 * a cursor into each one's references: a component is complete, and
 * hashed, after every component it refers to. */
int hash_components(
    struct hnode*       nodes,
    const struct hedge* edges,
    uint32_t*           path,
    uint32_t*           stack,
    uint32_t            root,
    hash_component_fn   visit,
    void*               arg) {
    uint32_t next = 1;  /* the next index; 0 is "not visited" */
    uint32_t depth = 0; /* of path */
    uint32_t held = 0;  /* of stack */
    path[depth++] = root;
    nodes[root].index = nodes[root].low = next++;
    nodes[root].cursor = 0;
    stack[held++] = root;
    nodes[root].on_stack = 1;
    /* Bound: every turn advances one node's cursor or pops it. */
    while (depth != 0) {
        uint32_t      id = path[depth - 1];
        struct hnode* node = &nodes[id];
        if (node->cursor < node->edge_count) {
            uint32_t      to = edges[node->edge_first + node->cursor++].to;
            struct hnode* t = &nodes[to];
            if (t->index == 0) {
                t->index = t->low = next++;
                t->cursor = 0;
                t->on_stack = 1;
                stack[held++] = to;
                path[depth++] = to; /* bounded by HASH_NODES_MAX: each node once */
            } else if (t->on_stack && t->index < node->low) {
                node->low = t->index;
            }
            continue;
        }
        depth--;
        if (depth != 0 && node->low < nodes[path[depth - 1]].low) {
            nodes[path[depth - 1]].low = node->low;
        }
        if (node->low != node->index) {
            continue;
        }
        uint32_t first = held;
        do {
            first--;
            nodes[stack[first]].on_stack = 0;
        } while (stack[first] != id);
        if (!visit(arg, stack + first, held - first, id + 1)) {
            return 0;
        }
        held = first;
    }
    return 1;
}

/* ---- the command -------------------------------------------------------- */

static void print_hex(const uint8_t* hash, struct out* out) {
    static const char digits[] = "0123456789abcdef";
    char              s[2 * SHA256_SIZE];
    for (uint32_t i = 0; i < SHA256_SIZE; i++) {
        s[2 * i] = digits[hash[i] >> 4];
        s[2 * i + 1] = digits[hash[i] & 15];
    }
    out_bytes(out, s, sizeof s);
}

void hash_text(struct unit* u, uint32_t def, uint8_t out[SHA256_SIZE]) {
    struct sha256 sha;
    uint8_t       pre = PRE_TEXT;
    fmt_one(u, def, FMT_STORED);
    sha256_init(&sha);
    sha256_update(&sha, &pre, 1);
    sha256_update(&sha, u->out, u->out_len);
    sha256_final(&sha, out);
}

static int hash_graph(
    struct hasher* h, struct checker* ck, uint32_t root, uint8_t out[SHA256_SIZE]) {
    /* The arena is not zeroed: the counters, and the nodes there can be. */
    h->ck = ck;
    h->def = 0;
    h->scrut = 0;
    h->boot_fields = 0;
    h->len = 0;
    h->overflow = 0;
    h->edge_count = 0;
    h->work_head = 0;
    h->work_tail = 0;
    memset(h->nodes, 0, sizeof h->nodes[0] * ck->def_count);
    /* the definitions the checker made, instances of generic types */
    memset(h->nodes + ck->made_first, 0, sizeof h->nodes[0] * (DEFS_MAX - ck->made_first));
    memset(h->nodes + DEFS_MAX, 0, sizeof h->nodes[0] * ck->gnode_count);
    h->boot_ready = root >= boot_node(0) ? ck->type_count : 0;
    memset(h->nodes + boot_node(0), 0, sizeof h->nodes[0] * h->boot_ready);
    write_bodies(h, root);
    if (h->overflow) {
        out_printf(
            ck->u->err,
            "lang: hash graph exceeds %u bytes or %u references\n",
            HASH_BYTES_MAX,
            HASH_EDGES_MAX);
        return HASH_FAILED;
    }
    if (!hash_components(h->nodes, h->edges, h->path, h->stack, root, hash_component, h)) {
        return HASH_FAILED;
    }
    memcpy(out, h->nodes[root].hash, SHA256_SIZE);
    return HASH_OK;
}
int hash_boot_type(struct hasher* h, struct checker* ck, uint32_t t, uint8_t out[SHA256_SIZE]) {
    return hash_graph(h, ck, boot_node(t), out);
}

int hash_code(struct hasher* h, struct checker* ck, uint32_t d, uint8_t out[SHA256_SIZE]) {
    const struct def* def = &ck->defs[d];
    uint32_t          none[FN_VARS_MAX] = { 0 };
    uint32_t          root = def_node(d);
    if (def->kind == D_VARIANT) {
        return HASH_NONE; /* a name of its enum, no definition */
    }
    if (def->kind == D_TYPE && def->nvars != 0) {
        return HASH_NONE; /* a generic type: its instances are what code refers to */
    }
    if (def->kind == D_FN) {
        if (!def->rooted) {
            return HASH_NONE; /* a template: its instances have code hashes */
        }
        root = inst_node(instance_get(ck, d, none, NULL, 0));
    }
    return hash_graph(h, ck, root, out);
}

uint32_t hash_print(
    struct hasher*  h,
    struct checker* ck,
    uint32_t        d,
    const char*     name,
    const uint8_t*  source,
    struct out*     out) {
    uint8_t text[SHA256_SIZE];
    uint8_t code[SHA256_SIZE];
    if (source == NULL) {
        hash_text(ck->u, ck->defs[d].node, text);
        if (ck->u->out_overflow) {
            out_printf(
                ck->u->err, "lang: the full form of %s does not fit %u bytes\n", name, OUT_MAX);
            return UINT32_MAX;
        }
        source = text;
    }
    int r = hash_code(h, ck, d, code);
    if (r == HASH_FAILED) {
        return UINT32_MAX;
    }
    print_hex(source, out);
    out_char(out, ' ');
    if (r == HASH_OK) {
        print_hex(code, out);
    } else {
        out_char(out, '-');
    }
    out_printf(out, " %s\n", name);
    return 0;
}
