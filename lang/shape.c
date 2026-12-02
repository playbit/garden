/* lang/shape.c: a persistent root's schema, the stored shape of its type
 * (docs/lang.md 3, "A type that changed"; docs/store.md, "A persistent
 * root's schema"; lib/schema.h). The type is written in pre-order, a kind
 * byte per node, a rec's fields and an enum's variants each with its name,
 * no type's own name, so that renaming or moving a type changes nothing
 * stored, and a rec or enum the walk is inside of written as a back
 * reference, which is how a type that reaches itself through a link ends.
 * deprecated is the source's alone and in no node. The schema is in every
 * entry of the root, and its hash, SHA-256 of these bytes, in the binary
 * (lang/croot.c) and in the root's code hash (lang/hash.c).
 *
 * Bounded recursion (Tier B): as deep as a type nests, which the bytes
 * bound to SCHEMA_DEPTH_MAX. */
#include <string.h>
#include "lang/check.h"
#include "lib/schema.h"

struct shape {
    struct checker* ck;
    uint8_t*        out;
    uint32_t        n;
    int             bad;
    uint32_t        open[SCHEMA_DEPTH_MAX]; /* the recs and enums the walk is inside of */
    uint32_t        open_count;
    uint32_t        depth;
    uint32_t        refused; /* an enum whose tag type the schema has no kind for */
};

static void byte(struct shape* s, uint32_t v) {
    if (s->n == SCHEMA_BYTES_MAX) {
        s->bad = 1;
        return;
    }
    s->out[s->n++] = (uint8_t)v;
}

static void u16(struct shape* s, uint32_t v) {
    if (v > 0xFFFF) {
        s->bad = 1;
    }
    byte(s, v & 0xFF);
    byte(s, v >> 8);
}

static void u32(struct shape* s, uint32_t v) {
    for (uint32_t i = 0; i < 4; i++) {
        byte(s, (v >> (8 * i)) & 0xFF);
    }
}

static void name(struct shape* s, uint32_t tok) {
    const struct tok* t = &s->ck->u->toks[tok];
    if (t->len == 0 || t->len > 255) {
        s->bad = 1;
        return;
    }
    byte(s, t->len);
    for (uint32_t i = 0; i < t->len; i++) {
        byte(s, (uint8_t)s->ck->u->src[t->off + i]);
    }
}

static uint32_t count(const struct node* nodes, uint32_t first) {
    uint32_t k = 0;
    for (uint32_t p = first; p != 0; p = nodes[p].next) {
        k++;
    }
    return k;
}

static void node(struct shape* s, uint32_t t);

/* A field list: each field's name and its type's node. */
static void fields(struct shape* s, uint32_t first) {
    const struct node* nodes = s->ck->u->nodes;
    u16(s, count(nodes, first));
    for (uint32_t p = first; p != 0 && !s->bad; p = nodes[p].next) {
        name(s, nodes[p].tok);
        node(s, field_type(s->ck, p));
    }
}

static void node(struct shape* s, uint32_t t) {
    const struct type*   x = &s->ck->types[t];
    const struct node*   nodes = s->ck->u->nodes;
    static const uint8_t scalar[TY_KIND_COUNT] = {
        [TY_INT] = SCHEMA_INT,   [TY_BYTE] = SCHEMA_BYTE, [TY_FLOAT] = SCHEMA_FLOAT,
        [TY_BOOL] = SCHEMA_BOOL, [TY_I8] = SCHEMA_I8,     [TY_I16] = SCHEMA_I16,
        [TY_I32] = SCHEMA_I32,   [TY_U16] = SCHEMA_U16,   [TY_U32] = SCHEMA_U32,
        [TY_U64] = SCHEMA_U64,   [TY_F32] = SCHEMA_F32,   [TY_PROG] = SCHEMA_PROG,
    };
    if (s->bad || ++s->depth > SCHEMA_DEPTH_MAX) {
        s->bad = 1;
        return;
    }
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: {
            for (uint32_t k = 0; k < s->open_count; k++) {
                if (s->open[s->open_count - 1 - k] == x->a) {
                    byte(s, SCHEMA_BACK);
                    u16(s, k);
                    s->depth--;
                    return;
                }
            }
            const struct node* body = &nodes[nodes[s->ck->defs[x->a].node].a];
            s->open[s->open_count++] = x->a;
            if (x->kind == TY_REC) {
                byte(s, SCHEMA_REC);
                fields(s, body->a);
            } else {
                /* Decision: the schema holds a four-byte tag and no other
                 * (lib/schema.h, SCHEMA_ENUM_U32), so an enum#byte, #u16 or
                 * #u64 does not persist until a root needs one. */
                int tagged = type_enum_tag(s->ck, t) == TY_U32;
                if (body->b != 0 && !tagged) {
                    s->refused = t;
                    s->bad = 1;
                    return;
                }
                byte(s, tagged ? SCHEMA_ENUM_U32 : SCHEMA_ENUM);
                u16(s, count(nodes, body->a));
                for (uint32_t v = body->a; v != 0 && !s->bad; v = nodes[v].next) {
                    if (tagged && nodes[v].a != 0) {
                        byte(s, 0); /* payload follows the variant name and tag */
                    }
                    name(s, nodes[v].tok);
                    if (tagged) {
                        u32(s, (uint32_t)variant_tag(s->ck->u, v));
                    }
                    if (!tagged || nodes[v].a != 0) {
                        fields(s, nodes[v].a);
                    }
                }
            }
            s->open_count--;
            break;
        }
        case TY_SLICE:
        case TY_OBJ:
            byte(s, x->kind == TY_OBJ ? SCHEMA_OBJ : SCHEMA_SLICE);
            node(s, x->a);
            break;
        case TY_FIX:
        case TY_BOUND:
            byte(s, x->kind == TY_FIX ? SCHEMA_ARRN : SCHEMA_BUFN);
            u32(s, x->b);
            node(s, x->a);
            break;
        case TY_ARR:
        case TY_VEC:
        case TY_OPT:
        case TY_LINK:
        case TY_PACKED: {
            uint8_t k =
                x->kind == TY_ARR   ? SCHEMA_ARR
                : x->kind == TY_VEC ? SCHEMA_BUF
                : x->kind == TY_OPT ? SCHEMA_OPT
                : x->kind == TY_LINK
                    ? SCHEMA_LINK
                    : SCHEMA_PACKED;
            byte(s, k);
            node(s, x->a);
            break;
        }
        default:
            if (x->kind >= TY_KIND_COUNT || scalar[x->kind] == 0) {
                s->bad = 1; /* no type that may persist (lang/stacks.c refused it) */
                break;
            }
            byte(s, scalar[x->kind]);
            break;
    }
    s->depth--;
}

uint32_t shape_write(struct checker* ck, uint32_t t, uint8_t out[SCHEMA_BYTES_MAX]) {
    struct shape s;
    memset(&s, 0, sizeof s);
    s.ck = ck;
    s.out = out;
    node(&s, t);
    return s.bad ? 0 : s.n;
}

uint32_t shape_refused_tag(struct checker* ck, uint32_t t, uint8_t out[SCHEMA_BYTES_MAX]) {
    struct shape s;
    memset(&s, 0, sizeof s);
    s.ck = ck;
    s.out = out;
    node(&s, t);
    return s.refused;
}
