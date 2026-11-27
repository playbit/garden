/* lib/schema.c: a persistent root's schema and the walk over two of them
 * (lib/schema.h; docs/lang.md 3, "A type that changed"; docs/store.md, "A
 * persistent root's schema"). The bytes are a pre-order walk of the type:
 * a kind byte per node, a rec's fields and an enum's variants each with
 * its name, a type that reaches itself through a link as a back reference
 * to the rec or enum around it. Every walk here is a loop over an explicit
 * stack of frames, one per level, SCHEMA_DEPTH_MAX deep at most, since a
 * parsed schema is no deeper. Decisions where the plan leaves a choice are
 * marked "Decision:". Tier A. */
#include "lib/schema.h"

#include <stddef.h>

void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memmove(void* dst, const void* src, size_t n);
void* memset(void* dst, int c, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

#define SCHEMA_ASSERT(c)      \
    do {                      \
        if (!(c)) {           \
            __builtin_trap(); \
        }                     \
    } while (0)

/* ---- reading bytes ---------------------------------------------------------- */

static uint64_t roundup(uint64_t n, uint64_t align) {
    return (n + align - 1) / align * align;
}

static uint32_t rd16(const uint8_t* p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8;
}

static uint32_t rd32(const uint8_t* p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

static int64_t rd64(const uint8_t* p) {
    int64_t x;
    memcpy(&x, p, 8);
    return x;
}

static int32_t rdlink(const uint8_t* p) {
    int32_t x;
    memcpy(&x, p, 4);
    return x;
}

/* A rec's or enum's node that a back reference names, or the node. */
static uint32_t resolve(const struct schema* s, uint32_t x) {
    return s->nodes[x].kind == SCHEMA_BACK ? s->nodes[x].child : x;
}

/* Whether node x is a value of the type node t is, both of s: the one
 * node, or one of the same structure, every kind, count and name of a field
 * or variant alike, a back reference taken as the rec or enum it names.
 * Decision: the schema holds no type's name, so two recs of one structure
 * are one type here, where the program's own check (lang/cmsg.c, g_check)
 * tells them apart by type; the walk only needs to find the value a link
 * lands on. Where types reach each other, one is written in full in one
 * place and ends in a back reference in another (lang/shape.c), so the
 * bytes do not tell; the comparison is the usual one of recursive types: a
 * pair a back reference led to is assumed alike while its parts are
 * compared, and taken as alike where one leads to it again. Only a back
 * reference closes a cycle, so a type that reaches nothing again is walked
 * once with no pair assumed. Past its limits, a schema's own count of nodes
 * of pairs and of frames, it says no, which refuses the value. */
struct same_frame {
    uint32_t a, b, ca, cb;
    uint8_t  entered;
};
static struct same_frame same_st[SCHEMA_NODES_MAX];
static uint32_t          same_pairs[SCHEMA_NODES_MAX][2];
static int               same(const struct schema* s, uint32_t x, uint32_t t) {
    struct same_frame* st = same_st;
    uint32_t           npairs = 0;
    uint32_t           top = 0;
    if (x == t) {
        return 1;
    }
    st[top++] = (struct same_frame){ x, t, 0, 0, 0 };
    /* Bound: a node of x's side is entered once per assumed pair, and once */
    for (uint64_t turn = 0;
         top > 0 && turn <= 3 * ((uint64_t)SCHEMA_NODES_MAX + 1) * SCHEMA_NODES_MAX;
         turn++)
    {
        struct same_frame* f = &st[top - 1];
        if (!f->entered) {
            int back = s->nodes[f->a].kind == SCHEMA_BACK || s->nodes[f->b].kind == SCHEMA_BACK;
            f->entered = 1;
            f->a = resolve(s, f->a);
            f->b = resolve(s, f->b);
            const struct schema_node* a = &s->nodes[f->a];
            const struct schema_node* b = &s->nodes[f->b];
            int                       known = f->a == f->b;
            for (uint32_t i = 0; back && i < npairs && !known; i++) { /* Bound: npairs */
                known = same_pairs[i][0] == f->a && same_pairs[i][1] == f->b;
            }
            if (known) {
                top--;
                continue;
            }
            if (a->kind != b->kind || a->count != b->count || a->n != b->n) {
                return 0;
            }
            if (back) {
                if (npairs == SCHEMA_NODES_MAX) {
                    return 0;
                }
                same_pairs[npairs][0] = f->a;
                same_pairs[npairs][1] = f->b;
                npairs++;
            }
            f->ca = a->child;
            f->cb = b->child;
            continue;
        }
        if (f->ca == 0 || f->cb == 0) {
            if (f->ca != f->cb) {
                return 0;
            }
            top--;
            continue;
        }
        const struct schema_node* ca = &s->nodes[f->ca];
        const struct schema_node* cb = &s->nodes[f->cb];
        if (ca->name_len != cb->name_len
            || memcmp(s->bytes + ca->name, s->bytes + cb->name, ca->name_len) != 0)
        {
            return 0;
        }
        if (top == SCHEMA_NODES_MAX) {
            return 0;
        }
        st[top++] = (struct same_frame){ f->ca, f->cb, 0, 0, 0 };
        f->ca = ca->next;
        f->cb = cb->next;
    }
    return top == 0;
}

/* The live variant for a stored ordinal or explicit tag, or 0 for a hole. */
static uint32_t variant_for(const struct schema* s, const struct schema_node* x, uint32_t tag) {
    uint32_t ordinal = 0;
    for (uint32_t v = x->child; v != 0; v = s->nodes[v].next, ordinal++) { /* Bound: its count */
        if ((x->kind == SCHEMA_ENUM_U32 ? s->nodes[v].n : ordinal) == tag) {
            return v;
        }
    }
    return 0;
}

static uint32_t tag_size(const struct schema* s, const struct schema_node* x) {
    if (x->kind == SCHEMA_PACKED) {
        x = &s->nodes[x->child];
    }
    return x->kind == SCHEMA_ENUM_U32 ? 4u : 1u;
}

/* Follow the single variable-size tail. Offsets of fields in a variant
 * already include its union's offset. The parse bounds every field list
 * and fixed offset, and excludes variable-size array elements. */
int64_t schema_value_prefix(const struct schema* s, const uint8_t* v, uint64_t prefix, int copy) {
    uint64_t base = 0;
    uint32_t node = 1;
    for (uint32_t step = 0; step < s->count; step++) {
        const struct schema_node* x = &s->nodes[node];
        if (!x->var)
            return (int64_t)(base + x->size);
        switch (x->kind) {
            case SCHEMA_OPT:
                if (!copy) {
                    if (base + 1 > prefix || v[base] == 0)
                        return (int64_t)(base + 1);
                    if (v[base] > 1)
                        return SCHEMA_E_VALUE;
                }
                node = x->child;
                base += roundup(1, s->nodes[node].align);
                break;
            case SCHEMA_REC:
            case SCHEMA_VARIANT:
                node = x->child;
                while (s->nodes[node].next) /* Bound: x->count fields */
                    node = s->nodes[node].next;
                base += s->nodes[node].off;
                break;
            case SCHEMA_ARR:
            case SCHEMA_BUF: {
                uint64_t head = base + 8;
                if (head > prefix)
                    return (int64_t)head;
                int64_t  len = rd64(v + base);
                uint32_t size = s->nodes[x->child].size;
                if (len < 0 || (uint64_t)len > (INT64_MAX - head) / size)
                    return SCHEMA_E_VALUE;
                return (int64_t)(head + (uint64_t)len * size);
            }
            case SCHEMA_PACKED:
            case SCHEMA_ENUM:
            case SCHEMA_ENUM_U32: {
                int                       packed = x->kind == SCHEMA_PACKED;
                const struct schema_node* e = packed ? &s->nodes[x->child] : x;
                uint32_t                  width = tag_size(s, e);
                if (base + width > prefix)
                    return (int64_t)(base + width);
                node = variant_for(s, e, width == 4 ? rd32(v + base) : v[base]);
                if (!node)
                    return SCHEMA_E_VALUE;
                const struct schema_node* live = &s->nodes[node];
                if (!live->var) {
                    if (copy && !packed)
                        return (int64_t)(base + e->size);
                    return (
                        int64_t)(base + (live->count ? (uint64_t)live->off + live->size : width));
                }
                break;
            }
            default: return SCHEMA_E_VALUE;
        }
    }
    return SCHEMA_E_VALUE;
}

/* close_enum lays out a fieldless enum as the tag alone. */
static int int_to_enum(const struct schema_node* from, const struct schema_node* to) {
    return from->kind == SCHEMA_INT && to->kind == SCHEMA_ENUM_U32 && to->size == sizeof(uint32_t);
}

static int named_children(uint8_t kind) {
    return kind == SCHEMA_REC || kind == SCHEMA_ENUM || kind == SCHEMA_ENUM_U32
        || kind == SCHEMA_VARIANT;
}

/* Whether x is a rec or a variant whose last field grows: one that gains
 * fields before that field, at the end of its fixed ones (docs/lang.md 3,
 * "A type that changed"). */
static int grows(const struct schema* s, uint32_t x) {
    uint8_t k = s->nodes[x].kind;
    return (k == SCHEMA_REC || k == SCHEMA_VARIANT) && s->nodes[x].var;
}

/* What comes next in a walk of the children of a's x from ca and of b's y
 * from cb: a pair, a child only a has, one only b has, or nothing. A rec
 * or variant that grows pairs its fixed fields by position, its extra
 * fixed fields before its growing one, and the two growing fields; any
 * other pairs by position, the extras at the end. */
enum { STEP_DONE, STEP_PAIR, STEP_A, STEP_B };
static int step(
    const struct schema* a,
    uint32_t             x,
    uint32_t             ca,
    const struct schema* b,
    uint32_t             y,
    uint32_t             cb) {
    int la = ca != 0 && grows(a, x) && a->nodes[ca].next == 0;
    int lb = cb != 0 && grows(b, y) && b->nodes[cb].next == 0;
    if (ca != 0 && cb != 0 && la == lb) {
        return STEP_PAIR;
    }
    if (ca != 0 && !la) {
        return STEP_A;
    }
    if (cb != 0 && !lb) {
        return STEP_B;
    }
    return ca != 0 ? STEP_A : cb != 0 ? STEP_B : STEP_DONE;
}

/* b's child that a's child cx, the k-th of x, pairs with in y, by step's
 * rule, or 0 when b has none. */
static uint32_t paired(
    const struct schema* a,
    uint32_t             x,
    uint32_t             cx,
    uint64_t             k,
    const struct schema* b,
    uint32_t             y) {
    uint32_t cy = b->nodes[y].child;
    if (grows(a, x) && a->nodes[cx].next == 0) {
        while (cy != 0 && b->nodes[cy].next != 0) { /* Bound: y's count */
            cy = b->nodes[cy].next;
        }
        return grows(b, y) ? cy : 0;
    }
    for (uint64_t i = 0; i < k && cy != 0; i++) { /* Bound: y's count */
        cy = b->nodes[cy].next;
    }
    if (cy != 0 && grows(b, y) && b->nodes[cy].next == 0) {
        return 0; /* b's growing field, where a has a fixed one b lacks */
    }
    return cy;
}

/* ---- a line ---------------------------------------------------------------- */

struct line {
    char*    p;
    uint32_t n;
};

static void put(struct line* l, const char* s, uint32_t len) {
    /* The caller prints the root key separately. On a long path keep the
     * leaf, the value and the reason at the end of the diagnostic. */
    const uint32_t max = SCHEMA_WHY_MAX - 1;
    if (len > max - l->n) {
        uint32_t added = len < max - 3 ? len : max - 3;
        uint32_t kept = max - 3 - added;
        memmove(l->p + 3, l->p + l->n - kept, kept);
        memcpy(l->p, "...", 3);
        l->n = 3 + kept;
        s += len - added;
        len = added;
    }
    memcpy(l->p + l->n, s, len);
    l->n += len;
    l->p[l->n] = 0;
}

static void puts0(struct line* l, const char* s) {
    uint32_t len = 0;
    while (len < SCHEMA_WHY_MAX && s[len] != 0) { /* Bound: a line */
        len++;
    }
    if (len == SCHEMA_WHY_MAX) {
        put(l, "...", 3); /* a root key too long to repeat in the line */
    } else {
        put(l, s, len);
    }
}

static void putu(struct line* l, uint64_t v) {
    char     d[20];
    uint32_t k = 0;
    do { /* Bound: 20 digits */
        d[k++] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    while (k > 0) {
        put(l, &d[--k], 1);
    }
}

static void put_name(struct line* l, const struct schema* s, uint32_t x) {
    put(l, (const char*)s->bytes + s->nodes[x].name, s->nodes[x].name_len);
}

/* A node's kind in the program's words (docs/lang.md 2, "Types"), a count
 * with it. */
static void put_kind(struct line* l, const struct schema* s, uint32_t x) {
    const struct schema_node* a = &s->nodes[x];
    static const char* const  scalar[] = {
        "", "int", "byte", "float", "bool", "i8", "i16", "i32", "u16", "u32", "u64", "f32", "prog"
    };
    switch (a->kind) {
        case SCHEMA_REC:      puts0(l, "a rec"); return;
        case SCHEMA_ENUM:     puts0(l, "an enum"); return;
        case SCHEMA_ENUM_U32: puts0(l, "an enum u32"); return;
        case SCHEMA_VARIANT:
            puts0(l, "tag ");
            putu(l, a->n);
            return;
        case SCHEMA_ARRN:
            puts0(l, "arr ");
            putu(l, a->n);
            return;
        case SCHEMA_BUFN:
            puts0(l, "buffer ");
            putu(l, a->n);
            return;
        case SCHEMA_ARR:    puts0(l, "arr"); return;
        case SCHEMA_SLICE:  puts0(l, "slice"); return;
        case SCHEMA_BUF:    puts0(l, "buffer"); return;
        case SCHEMA_OPT:    puts0(l, "opt"); return;
        case SCHEMA_OBJ:    puts0(l, "obj"); return;
        case SCHEMA_LINK:   puts0(l, "link"); return;
        case SCHEMA_PACKED: puts0(l, "packed"); return;
        case SCHEMA_BACK:   puts0(l, "a type around it"); return;
        default:            puts0(l, a->kind <= SCHEMA_PROG ? scalar[a->kind] : "?"); return;
    }
}

/* ---- the parse ------------------------------------------------------------- */

enum { PF_FIELD = 1, PF_VARIANT = 2, PF_CHILD = 3 };

struct pframe {
    uint32_t node;
    uint32_t left; /* children still to read */
    uint32_t last; /* the last child read */
    uint8_t  mode;
};

struct parse {
    struct schema* s;
    struct pframe  st[SCHEMA_DEPTH_MAX];
    uint32_t       top;
    uint32_t       pos;
};

/* A name: its length byte, 1 to 255, and its bytes, letters, digits and
 * '_', since a line prints them. */
static int64_t read_name(struct parse* p, uint32_t* name, uint8_t* name_len) {
    const struct schema* s = p->s;
    if (p->pos >= s->len) {
        return SCHEMA_E_FORM;
    }
    uint32_t len = s->bytes[p->pos++];
    if (len == 0 || len > s->len - p->pos) {
        return SCHEMA_E_FORM;
    }
    for (uint32_t i = 0; i < len; i++) {
        uint8_t c = s->bytes[p->pos + i];
        int     ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
                  || c == '_';
        if (!ok) {
            return SCHEMA_E_FORM;
        }
    }
    *name = p->pos;
    *name_len = (uint8_t)len;
    p->pos += len;
    return 0;
}

/* A new node as the next child of the open frame, or the root. */
static int64_t new_node(struct parse* p, uint8_t kind, uint32_t name, uint8_t name_len) {
    struct schema* s = p->s;
    if (s->count == SCHEMA_NODES_MAX) {
        return SCHEMA_E_FORM;
    }
    uint32_t            i = ++s->count;
    struct schema_node* x = &s->nodes[i];
    memset(x, 0, sizeof *x);
    x->kind = kind;
    x->name = name;
    x->name_len = name_len;
    x->depth = (uint8_t)p->top;
    x->start = p->pos;
    if (p->top > 0) {
        struct pframe* f = &p->st[p->top - 1];
        SCHEMA_ASSERT(f->left > 0);
        if (f->last == 0) {
            s->nodes[f->node].child = i;
        } else {
            s->nodes[f->last].next = i;
        }
        f->last = i;
        f->left--;
    }
    return i;
}

static int64_t open_frame(struct parse* p, uint32_t node, uint32_t left, uint8_t mode) {
    if (p->top == SCHEMA_DEPTH_MAX) {
        return SCHEMA_E_FORM;
    }
    p->st[p->top++] = (struct pframe){ node, left, 0, mode };
    return 0;
}

/* A rec's or a variant's fields laid out as C lays out a struct of them;
 * a variable-size field only as the last. */
static int64_t close_fields(struct schema* s, struct schema_node* x) {
    uint64_t off = 0;
    uint32_t align = 1;
    for (uint32_t c = x->child; c != 0; c = s->nodes[c].next) { /* Bound: its count */
        struct schema_node* f = &s->nodes[c];
        if (x->var) {
            return SCHEMA_E_FORM;
        }
        off = roundup(off, f->align);
        f->off = (uint32_t)off;
        off += f->size;
        if (off > UINT32_MAX) {
            return SCHEMA_E_LIMIT;
        }
        align = f->align > align ? f->align : align;
        x->var = f->var;
        x->check |= f->check;
        x->link |= f->link;
        x->no_zero |= f->no_zero;
    }
    x->align = align;
    if (x->count == 0) {
        x->size = x->kind == SCHEMA_REC ? 1 : 0; /* C11 has no empty struct */
        return 0;
    }
    off = roundup(off, align);
    if (off > UINT32_MAX) {
        return SCHEMA_E_LIMIT;
    }
    x->size = (uint32_t)off;
    return 0;
}

/* An enum: the tag, then a union of its variants with fields, at the
 * union's alignment; each variant field's offset made the enum's. */
static int64_t close_enum(struct schema* s, struct schema_node* x) {
    uint32_t ualign = 1;
    uint64_t umax = 0;
    int      any = 0;
    for (uint32_t v = x->child; v != 0; v = s->nodes[v].next) { /* Bound: its count */
        const struct schema_node* vn = &s->nodes[v];
        if (vn->count != 0) {
            any = 1;
            ualign = vn->align > ualign ? vn->align : ualign;
            umax = vn->size > umax ? vn->size : umax;
        }
        x->var |= vn->var;
        x->link |= vn->link;
    }
    x->check = 1;
    uint32_t width = tag_size(s, x);
    uint32_t zero = variant_for(s, x, 0);
    x->no_zero = zero == 0 || s->nodes[zero].no_zero;
    x->align = ualign > width ? ualign : width;
    if (!any) {
        x->size = width;
        return 0;
    }
    uint32_t uo = (uint32_t)roundup(width, ualign);
    uint64_t size = roundup(uo + umax, x->align);
    if (size > UINT32_MAX) {
        return SCHEMA_E_LIMIT;
    }
    x->size = (uint32_t)size;
    for (uint32_t v = x->child; v != 0; v = s->nodes[v].next) {
        s->nodes[v].off = uo;
        for (uint32_t f = s->nodes[v].child; f != 0; f = s->nodes[f].next) {
            s->nodes[f].off += uo;
        }
    }
    return 0;
}

/* Node i's layout, once its children are read. */
static int64_t close_node(struct parse* p, uint32_t i) {
    struct schema*      s = p->s;
    struct schema_node* x = &s->nodes[i];
    struct schema_node* c = x->child != 0 ? &s->nodes[x->child] : NULL;
    uint64_t            size;
    x->end = p->pos;
    if (x->kind == SCHEMA_OBJ)
        x->owns = 1;
    else if (x->kind != SCHEMA_LINK)
        for (uint32_t f = x->child; f; f = s->nodes[f].next) {
            x->owns |= s->nodes[f].owns;
            x->slices |= s->nodes[f].slices;
        }
    switch (x->kind) {
        case SCHEMA_REC:
        case SCHEMA_VARIANT:  return close_fields(s, x);
        case SCHEMA_ENUM:
        case SCHEMA_ENUM_U32: return close_enum(s, x);
        case SCHEMA_ARRN:
        case SCHEMA_BUFN:
            if (c->var || c->size == 0 || c->align > 8) {
                return SCHEMA_E_FORM;
            }
            size = (uint64_t)x->n * c->size;
            if (x->kind == SCHEMA_BUFN) {
                size = roundup(8 + size, 8);
            }
            if (size > UINT32_MAX) {
                return SCHEMA_E_LIMIT;
            }
            x->size = (uint32_t)size;
            x->align = x->kind == SCHEMA_BUFN ? 8 : c->align;
            x->no_zero = x->kind == SCHEMA_ARRN && c->no_zero;
            x->check = (uint8_t)(x->kind == SCHEMA_BUFN || c->check);
            x->link = c->link;
            return 0;
        case SCHEMA_ARR:
        case SCHEMA_BUF:
            if (c->var || c->size == 0 || c->align > 8) {
                return SCHEMA_E_FORM;
            }
            x->size = 8;
            x->align = 8;
            x->var = 1;
            x->check = 1;
            x->link = c->link;
            return 0;
        case SCHEMA_OPT:
            x->check = 1;
            if (c->kind == SCHEMA_LINK) { /* an opt link is the link, 0 its None */
                x->size = 4;
                x->align = 4;
                x->link = 1;
                return 0;
            }
            size = roundup(roundup(1, c->align) + c->size, c->align);
            if (size > UINT32_MAX) {
                return SCHEMA_E_LIMIT;
            }
            x->size = (uint32_t)size;
            x->align = c->align;
            x->var = c->var;
            x->link = c->link;
            return 0;
        case SCHEMA_SLICE:
            if (c->var || !c->size || c->slices || c->owns || c->link)
                return SCHEMA_E_FORM;
            x->slices = 1;
            x->check = 1;
            x->size = 16;
            x->align = 8;
            return 0;
        case SCHEMA_OBJ:
            if (c->slices)
                return SCHEMA_E_FORM;
            x->size = 16;
            x->align = 8;
            return 0;
        case SCHEMA_LINK:
            x->no_zero = 1; /* zero is not a link to a value */
            x->size = 4;
            x->align = 4;
            x->check = 1;
            x->link = 1;
            return 0;
        case SCHEMA_PACKED:
            if (c->kind != SCHEMA_ENUM && c->kind != SCHEMA_ENUM_U32) {
                return SCHEMA_E_FORM;
            }
            x->size = c->size;
            x->align = c->align;
            x->no_zero = c->no_zero;
            x->var = 1;
            x->check = 1;
            x->link = c->link;
            return 0;
        default: SCHEMA_ASSERT(0); return SCHEMA_E_FORM;
    }
}

/* A leaf's layout: a scalar's C type, a prog's 32 bytes. */
static void leaf_layout(struct schema_node* x) {
    static const uint8_t size[] = { 0, 8, 1, 8, 1, 1, 2, 4, 2, 4, 8, 4, 32 };
    x->size = size[x->kind];
    x->align = x->kind == SCHEMA_PROG ? 1 : x->size;
    x->check = x->kind == SCHEMA_BOOL;
}

/* A back reference: the k-th rec or enum among the open frames, the
 * nearest first, under a link, which is the only place a type reaches
 * itself. */
static int64_t back_target(struct parse* p, uint32_t k) {
    const struct schema* s = p->s;
    if (p->top == 0 || s->nodes[p->st[p->top - 1].node].kind != SCHEMA_LINK) {
        return SCHEMA_E_FORM;
    }
    for (uint32_t j = p->top; j > 0; j--) { /* Bound: the depth */
        uint8_t kind = s->nodes[p->st[j - 1].node].kind;
        if (kind == SCHEMA_REC || kind == SCHEMA_ENUM || kind == SCHEMA_ENUM_U32) {
            if (k == 0) {
                return p->st[j - 1].node;
            }
            k--;
        }
    }
    return SCHEMA_E_FORM;
}

/* One node at pos, the next child of the open frame or the root: a leaf
 * laid out at once, any other opened as a frame. */
static int64_t read_node(struct parse* p, uint32_t name, uint8_t name_len) {
    struct schema* s = p->s;
    if (p->pos >= s->len) {
        return SCHEMA_E_FORM;
    }
    uint8_t kind = s->bytes[p->pos];
    int64_t i = new_node(p, kind, name, name_len);
    if (i < 0) {
        return i;
    }
    p->pos++;
    struct schema_node* x = &s->nodes[i];
    uint32_t            left = s->len - p->pos;
    switch (kind) {
        case SCHEMA_INT:
        case SCHEMA_BYTE:
        case SCHEMA_FLOAT:
        case SCHEMA_BOOL:
        case SCHEMA_I8:
        case SCHEMA_I16:
        case SCHEMA_I32:
        case SCHEMA_U16:
        case SCHEMA_U32:
        case SCHEMA_U64:
        case SCHEMA_F32:
        case SCHEMA_PROG:
            leaf_layout(x);
            x->end = p->pos;
            return 0;
        case SCHEMA_REC:
        case SCHEMA_ENUM:
        case SCHEMA_ENUM_U32:
            if (left < 2) {
                return SCHEMA_E_FORM;
            }
            x->count = (uint16_t)rd16(s->bytes + p->pos);
            p->pos += 2;
            if (kind != SCHEMA_REC && x->count == 0) {
                return SCHEMA_E_FORM;
            }
            return open_frame(p, (uint32_t)i, x->count, kind == SCHEMA_REC ? PF_FIELD : PF_VARIANT);
        case SCHEMA_ARRN:
        case SCHEMA_BUFN:
            if (left < 4) {
                return SCHEMA_E_FORM;
            }
            x->n = rd32(s->bytes + p->pos);
            p->pos += 4;
            if (x->n == 0) {
                return SCHEMA_E_FORM;
            }
            return open_frame(p, (uint32_t)i, 1, PF_CHILD);
        case SCHEMA_ARR:
        case SCHEMA_BUF:
        case SCHEMA_OPT:
        case SCHEMA_LINK:
        case SCHEMA_OBJ:
        case SCHEMA_SLICE:
        case SCHEMA_PACKED: return open_frame(p, (uint32_t)i, 1, PF_CHILD);
        case SCHEMA_BACK:   {
            if (left < 2) {
                return SCHEMA_E_FORM;
            }
            x->n = rd16(s->bytes + p->pos);
            p->pos += 2;
            int64_t t = back_target(p, x->n);
            if (t < 0) {
                return t;
            }
            x->child = (uint32_t)t;
            x->align = 1;
            x->end = p->pos;
            return 0;
        }
        default: return SCHEMA_E_FORM;
    }
}

static int64_t read_variant(struct parse* p) {
    struct schema*            s = p->s;
    const struct schema_node* parent = &s->nodes[p->st[p->top - 1].node];
    int                       tagged = parent->kind == SCHEMA_ENUM_U32;
    int                       fields = tagged && p->pos < s->len && s->bytes[p->pos] == 0;
    if (fields) {
        p->pos++; /* a zero name length introduces a tagged variant with fields */
    }
    uint32_t name;
    uint8_t  name_len;
    if (read_name(p, &name, &name_len) != 0 || s->len - p->pos < (tagged ? 4u : 2u)) {
        return SCHEMA_E_FORM;
    }
    uint32_t tag = tagged ? rd32(s->bytes + p->pos) : 0;
    if (tagged && variant_for(s, parent, tag) != 0) {
        return SCHEMA_E_FORM;
    }
    int64_t v = new_node(p, SCHEMA_VARIANT, name, name_len);
    if (v < 0) {
        return v;
    }
    struct schema_node* x = &s->nodes[v];
    if (tagged) {
        x->tagged = 1;
        x->n = tag;
        p->pos += 4;
        if (!fields) {
            x->end = p->pos;
            x->align = 1;
            return 0;
        }
        if (s->len - p->pos < 2 || rd16(s->bytes + p->pos) == 0) {
            return SCHEMA_E_FORM;
        }
    }
    x->count = (uint16_t)rd16(s->bytes + p->pos);
    p->pos += 2;
    return open_frame(p, (uint32_t)v, x->count, PF_FIELD);
}

int64_t schema_parse(struct schema* s, const uint8_t* bytes, uint32_t len) {
    struct parse p = { .s = s };
    s->bytes = bytes;
    s->len = len;
    s->count = 0;
    if (len == 0 || len > SCHEMA_BYTES_MAX) {
        return SCHEMA_E_FORM;
    }
    /* Bound: each turn reads a node or a variant, at most one per byte, or
     * closes a frame opened by one. */
    for (uint32_t turn = 0; turn <= 2 * len + 1; turn++) {
        while (p.top > 0 && p.st[p.top - 1].left == 0) {
            int64_t r = close_node(&p, p.st[p.top - 1].node);
            if (r < 0) {
                return r;
            }
            p.top--;
        }
        if (p.top == 0 && s->count > 0) {
            break;
        }
        uint32_t name = 0;
        uint8_t  name_len = 0;
        int64_t  r = 0;
        if (p.top > 0 && p.st[p.top - 1].mode == PF_VARIANT) {
            r = read_variant(&p);
        } else {
            if (p.top > 0 && p.st[p.top - 1].mode == PF_FIELD) {
                r = read_name(&p, &name, &name_len);
            }
            if (r == 0) {
                r = read_node(&p, name, name_len);
            }
        }
        if (r < 0) {
            return r;
        }
    }
    if (p.top != 0 || s->count == 0 || p.pos != len) {
        return SCHEMA_E_FORM;
    }
    return 0;
}

/* ---- the frames of a walk -------------------------------------------------- */

/* The turns a walk over a value of n bytes may take: a frame is a node at
 * an offset, and at each of the SCHEMA_DEPTH_MAX + 1 levels the frames of
 * one value cover bytes no other frame of that level does, but for a
 * variant with no fields, one to its enum: two a byte. A frame takes a
 * turn to enter, one to leave and one for each frame it pushes. */
#define WALK_TURNS(n) \
    (6 * (uint64_t)(SCHEMA_DEPTH_MAX + 1) * ((uint64_t)(n) + 1) + 8 * (uint64_t)SCHEMA_NODES_MAX)

/* One level of a walk over one schema or two: the nodes, the children
 * being walked, the offsets into the values, an element's index and the
 * count, and what the level adds to a line's path. */
struct frame {
    uint32_t a, b;
    uint32_t ca, cb;
    uint64_t sa, sb;
    uint64_t i, n;
    uint32_t label;
    uint8_t  elem;
    uint8_t  phase;
    uint8_t  cut; /* a packed enum's: its bytes end at its live variant */
};

struct walk {
    struct frame st[SCHEMA_DEPTH_MAX + 1];
    uint32_t     top;
};

static struct frame* push(struct walk* w, uint32_t a, uint32_t b, uint64_t sa, uint64_t sb) {
    SCHEMA_ASSERT(w->top <= SCHEMA_DEPTH_MAX); /* a schema is no deeper */
    struct frame* f = &w->st[w->top++];
    memset(f, 0, sizeof *f);
    f->a = a;
    f->b = b;
    f->sa = sa;
    f->sb = sb;
    return f;
}

/* Schema paths use []; a value walk has advanced the parent's index. */
static void put_path(
    struct line* l, const char* key, const struct schema* s, const struct walk* w) {
    puts0(l, key);
    for (uint32_t j = 0; j < w->top; j++) {
        if (w->st[j].label != 0) {
            put(l, ".", 1);
            put_name(l, s, w->st[j].label);
        }
        if (w->st[j].elem) {
            put(l, "[", 1);
            if (w->st[j - 1].i != 0) {
                putu(l, w->st[j - 1].i - 1);
            }
            put(l, "]", 1);
        }
    }
}

/* ---- compare ----------------------------------------------------------------- */

int64_t schema_compare(
    const struct schema* from,
    const struct schema* to,
    const char*          key,
    const char*          what,
    char                 why[SCHEMA_WHY_MAX],
    uint32_t*            more) {
    struct walk w = { .top = 0 };
    struct line l = { why, 0 };
    why[0] = 0;
    *more = 0;
    push(&w, 1, 1, 0, 0);
    /* Bound: each turn enters or leaves a node of from, each once. */
    for (uint32_t turn = 0; w.top > 0 && turn <= 4 * SCHEMA_NODES_MAX; turn++) {
        struct frame*             f = &w.st[w.top - 1];
        const struct schema_node* a = &from->nodes[f->a];
        const struct schema_node* b = &to->nodes[f->b];
        if (f->phase == 0) {
            f->phase = 1;
            if (int_to_enum(a, b)) {
                *more |= SCHEMA_MORE_TO;
                w.top--;
                continue;
            }
            int differ = a->kind != b->kind;
            differ |= (a->kind == SCHEMA_ARRN || a->kind == SCHEMA_BUFN || a->kind == SCHEMA_BACK
                       || a->kind == SCHEMA_VARIANT)
                   && a->n != b->n;
            if (differ) {
                put_path(&l, key, from, &w);
                puts0(&l, " is ");
                put_kind(&l, from, f->a);
                puts0(&l, " in its ");
                puts0(&l, what);
                puts0(&l, " and ");
                put_kind(&l, to, f->b);
                puts0(&l, " in the program");
                return SCHEMA_E_SHAPE;
            }
            if ((a->kind == SCHEMA_REC || a->kind == SCHEMA_VARIANT) && a->var != b->var) {
                put_path(&l, key, from, &w);
                puts0(&l, a->var ? " grows in its " : " is fixed-size in its ");
                puts0(&l, what);
                puts0(
                    &l, a->var ? " and is fixed-size in the program" : " and grows in the program");
                return SCHEMA_E_SHAPE;
            }
            f->ca = a->kind == SCHEMA_BACK ? 0 : a->child;
            f->cb = b->kind == SCHEMA_BACK ? 0 : b->child;
            continue;
        }
        int next = step(from, f->a, f->ca, to, f->b, f->cb);
        if (next == STEP_DONE) {
            w.top--;
            continue;
        }
        if (next != STEP_PAIR) {
            /* Fields the running program adds need a zero. Fields already
             * in a stored entry keep their values for the next commit. */
            if (next == STEP_B && (a->kind == SCHEMA_REC || a->kind == SCHEMA_VARIANT)
                && to->nodes[f->cb].no_zero)
            {
                put_path(&l, key, from, &w);
                puts0(&l, ".");
                put_name(&l, to, f->cb);
                puts0(&l, " is a new field with no zero value");
                return SCHEMA_E_SHAPE;
            }
            *more |= next == STEP_A ? SCHEMA_MORE_FROM : SCHEMA_MORE_TO;
            if (next == STEP_A) {
                f->ca = from->nodes[f->ca].next;
            } else {
                f->cb = to->nodes[f->cb].next;
            }
            continue;
        }
        uint32_t ca = f->ca;
        uint32_t cb = f->cb;
        f->ca = from->nodes[ca].next;
        f->cb = to->nodes[cb].next;
        int named = named_children(a->kind);
        if (named
            && (from->nodes[ca].name_len != to->nodes[cb].name_len
                || memcmp(
                       from->bytes + from->nodes[ca].name,
                       to->bytes + to->nodes[cb].name,
                       from->nodes[ca].name_len)
                       != 0))
        {
            put_path(&l, key, from, &w);
            puts0(&l, " has ");
            put_name(&l, from, ca);
            puts0(&l, " in its ");
            puts0(&l, what);
            puts0(&l, " where the program has ");
            put_name(&l, to, cb);
            return SCHEMA_E_SHAPE;
        }
        struct frame* c = push(&w, ca, cb, 0, 0);
        c->label = named ? ca : 0;
        c->elem = a->kind == SCHEMA_ARRN || a->kind == SCHEMA_BUFN || a->kind == SCHEMA_ARR
               || a->kind == SCHEMA_BUF;
    }
    SCHEMA_ASSERT(w.top == 0);
    return 0;
}

/* ---- union ------------------------------------------------------------------- */

struct out {
    uint8_t* p;
    uint32_t n;
    uint32_t max;
    int      full;
};

static void emit(struct out* o, const void* p, uint32_t len) {
    if (len > o->max - o->n) {
        o->full = 1;
        return;
    }
    memcpy(o->p + o->n, p, len);
    o->n += len;
}

static void emit_u16(struct out* o, uint32_t v) {
    uint8_t b[2] = { (uint8_t)v, (uint8_t)(v >> 8) };
    emit(o, b, 2);
}

/* A field's or a variant's name, then its node's bytes as they are. */
static void emit_name(struct out* o, const struct schema* s, uint32_t x) {
    uint8_t len = s->nodes[x].name_len;
    if (s->nodes[x].tagged && s->nodes[x].count > 0) {
        uint8_t marker = 0;
        emit(o, &marker, 1);
    }
    emit(o, &len, 1);
    emit(o, s->bytes + s->nodes[x].name, len);
}

static void emit_node(struct out* o, const struct schema* s, uint32_t x) {
    emit(o, s->bytes + s->nodes[x].start, s->nodes[x].end - s->nodes[x].start);
}

/* Decision: a node of either side that the other lacks is copied as its
 * bytes; a back reference in it counts the recs and enums around it, which
 * are the same in the union, so it names the same one. */
int64_t schema_union(const struct schema* a, const struct schema* b, uint8_t* out, uint32_t max) {
    struct walk w = { .top = 0 };
    struct out  o = { out, 0, max, 0 };
    push(&w, 1, 1, 0, 0);
    for (uint32_t turn = 0; w.top > 0 && turn <= 4 * SCHEMA_NODES_MAX; turn++) {
        struct frame*             f = &w.st[w.top - 1];
        const struct schema_node* x = &a->nodes[f->a];
        const struct schema_node* y = &b->nodes[f->b];
        if (f->phase == 0) {
            f->phase = 1;
            if (x->end - x->start == y->end - y->start
                && memcmp(a->bytes + x->start, b->bytes + y->start, x->end - x->start) == 0)
            {
                emit_node(&o, a, f->a);
                w.top--;
                continue;
            }
            if (int_to_enum(x, y)) {
                emit_node(&o, b, f->b);
                w.top--;
                continue;
            }
            SCHEMA_ASSERT(x->kind == y->kind);
            if (x->kind != SCHEMA_VARIANT) {
                emit(&o, &x->kind, 1);
            }
            if (x->tagged || x->kind == SCHEMA_ARRN || x->kind == SCHEMA_BUFN) {
                uint8_t n[4] = {
                    (uint8_t)x->n,
                    (uint8_t)(x->n >> 8),
                    (uint8_t)(x->n >> 16),
                    (uint8_t)(x->n >> 24)
                };
                emit(&o, n, 4);
            }
            if (named_children(x->kind)) {
                emit_u16(&o, x->count > y->count ? x->count : y->count);
            }
            f->ca = x->child;
            f->cb = y->child;
            continue;
        }
        int named = named_children(x->kind);
        int next = step(a, f->a, f->ca, b, f->b, f->cb);
        if (next == STEP_PAIR) {
            uint32_t ca = f->ca;
            uint32_t cb = f->cb;
            f->ca = a->nodes[ca].next;
            f->cb = b->nodes[cb].next;
            if (named) {
                if (a->nodes[ca].tagged && a->nodes[ca].count < b->nodes[cb].count) {
                    emit_name(&o, b, cb);
                } else {
                    emit_name(&o, a, ca);
                }
            }
            push(&w, ca, cb, 0, 0);
        } else if (next != STEP_DONE) {
            const struct schema* s = next == STEP_A ? a : b;
            uint32_t             c = next == STEP_A ? f->ca : f->cb;
            SCHEMA_ASSERT(named);
            emit_name(&o, s, c);
            emit_node(&o, s, c);
            if (next == STEP_A) {
                f->ca = a->nodes[c].next;
            } else {
                f->cb = b->nodes[c].next;
            }
        } else {
            w.top--;
        }
    }
    SCHEMA_ASSERT(w.top == 0);
    if (o.full || o.n > SCHEMA_BYTES_MAX) {
        return SCHEMA_E_LIMIT;
    }
    return o.n;
}

/* ---- where a link lands ----------------------------------------------------- */

/* The child of x that covers rel bytes into x's value at v + base, live:
 * a field, a rec's growing last field past its fixed part too, an opt's
 * value when it has one, an element below a length; its index at *k and
 * its offset into x at *off. 0 for none: a scalar, an enum's variant,
 * padding, a dead part. The caller has rel inside the value's bytes, so
 * that a tag or a length read here is too. */
static uint32_t covering(
    const struct schema* s,
    uint32_t             x,
    const uint8_t*       v,
    uint64_t             base,
    uint64_t             rel,
    uint64_t*            k,
    uint64_t*            off) {
    const struct schema_node* n = &s->nodes[x];
    const struct schema_node* c = n->child != 0 ? &s->nodes[n->child] : NULL;
    switch (n->kind) {
        case SCHEMA_REC: {
            uint64_t i = 0;
            for (uint32_t f = n->child; f != 0; f = s->nodes[f].next, i++) { /* Bound: count */
                const struct schema_node* fn = &s->nodes[f];
                int last = n->var && fn->next == 0; /* the growing field: its parts follow */
                if (rel >= fn->off && (rel < (uint64_t)fn->off + fn->size || last)) {
                    *k = i;
                    *off = fn->off;
                    return f;
                }
            }
            return 0;
        }
        case SCHEMA_OPT: {
            uint64_t vo = roundup(1, c->align);
            if (c->kind == SCHEMA_LINK || v[base] != 1 || rel < vo
                || (rel >= vo + c->size && !c->var))
            {
                return 0;
            }
            *k = 0;
            *off = vo;
            return n->child;
        }
        case SCHEMA_ARRN:
            *k = rel / c->size;
            if (*k >= n->n)
                return 0;
            *off = *k * c->size;
            return n->child;
        case SCHEMA_BUFN:
        case SCHEMA_ARR:
        case SCHEMA_BUF:  {
            if (rel < 8) {
                return 0;
            }
            int64_t len = rd64(v + base);
            if (len < 0 || (rel - 8) / c->size >= (uint64_t)len) {
                return 0;
            }
            *k = (rel - 8) / c->size;
            *off = 8 + *k * c->size;
            return n->child;
        }
        default: return 0;
    }
}

/* ---- check ------------------------------------------------------------------- */

/* A link at pos of the n bytes at v: 0 is None, for an opt link alone; any
 * other offset lands inside the value where its layout has a value of the
 * link's type t that the check reads as one. */
static int link_ok(
    const struct schema* s, const uint8_t* v, uint64_t n, uint64_t pos, uint32_t t, int opt) {
    int64_t a = (int64_t)pos + rdlink(v + pos);
    if (rdlink(v + pos) == 0) {
        return opt;
    }
    if (a < 0 || (uint64_t)a >= n) {
        return 0;
    }
    uint32_t x = 1;
    uint64_t base = 0;
    uint64_t rel = (uint64_t)a;
    for (uint32_t d = 0; d <= SCHEMA_DEPTH_MAX; d++) { /* Bound: one level a turn */
        uint64_t k;
        uint64_t off;
        if (rel == 0 && same(s, x, t)) {
            return 1;
        }
        uint32_t c = covering(s, x, v, base, rel, &k, &off);
        if (c == 0) {
            return 0;
        }
        x = c;
        base += off;
        rel -= off;
    }
    return 0;
}

/* Decode offsets as integers, before forming any pointer to elements.
 * at is inside the already checked fixed part. */
static int slice_extent(
    const uint8_t* v,
    uint64_t       n,
    uint64_t       at,
    uint64_t       first,
    uint32_t       size,
    uint64_t*      data,
    uint64_t*      count) {
    if (at > n || n - at < 16)
        return 0;
    const uint8_t* h = v + at;
    if (h[15] < 16) {
        *count = h[15];
        *data = at;
        if (*count > 15 / size)
            return 0;
        for (uint32_t i = (uint32_t)*count * size; i < 15; i++)
            if (h[i])
                return 0;
        return 1;
    }
    uint64_t off = (uint64_t)rd64(h);
    *count = (uint64_t)rd64(h + 8) & UINT64_C(0x00ffffffffffffff);
    if (h[15] != 0x40 || *count <= 15 / size || off > n - at)
        return 0;
    *data = at + off;
    return *data >= first && *data % 8 == 0 && *count <= (n - *data) / size;
}

/* Each long allocation begins on an eight-byte boundary. Occupying even
 * part of a word prevents a second slice from starting within that word. */
static int mark_slice(uint8_t* marks, uint64_t at, uint64_t bytes) {
    uint64_t word = at / 8, end = word + (bytes + 7) / 8;
    while (word < end) {
        uint32_t bit = (uint32_t)(word % 8);
        uint32_t take = 8 - bit;
        if (take > end - word)
            take = (uint32_t)(end - word);
        uint8_t mask = (uint8_t)(((1u << take) - 1) << bit);
        if (marks[word / 8] & mask)
            return 0;
        marks[word / 8] |= mask;
        word += take;
    }
    return 1;
}

static int64_t check_value(
    const struct schema* s,
    const uint8_t*       v,
    uint64_t             n,
    uint64_t             first,
    uint8_t*             marks,
    uint64_t*            live) {
    struct walk               w = { .top = 0 };
    const struct schema_node* root = &s->nodes[1];
    uint64_t                  tail = first;
    if (root->var && (!live || root->kind != SCHEMA_BUF))
        return SCHEMA_E_VALUE;
    if (first < root->size || n < root->size)
        return SCHEMA_E_VALUE;
    if (live)
        *live = 0;
    push(&w, 1, 0, 0, 0);
    /* Bound: WALK_TURNS, the frames of a value of n bytes. */
    for (uint64_t turn = 0; w.top > 0 && turn <= WALK_TURNS(n); turn++) {
        struct frame*             f = &w.st[w.top - 1];
        const struct schema_node* x = &s->nodes[f->a];
        uint64_t                  at = f->sa;
        if (f->phase == 0) {
            f->phase = 1;
            if (!x->check) {
                w.top--;
                continue;
            }
            switch (x->kind) {
                case SCHEMA_BOOL:
                    if (v[at] > 1) {
                        return SCHEMA_E_VALUE;
                    }
                    w.top--;
                    continue;
                case SCHEMA_LINK:
                    if (!root->var && !link_ok(s, v, first, at, resolve(s, x->child), 0)) {
                        return SCHEMA_E_VALUE;
                    }
                    w.top--;
                    continue;
                case SCHEMA_OPT:
                    if (s->nodes[x->child].kind == SCHEMA_LINK) {
                        uint32_t t = resolve(s, s->nodes[x->child].child);
                        if (!root->var && !link_ok(s, v, first, at, t, 1)) {
                            return SCHEMA_E_VALUE;
                        }
                        w.top--;
                        continue;
                    }
                    if (v[at] > 1) {
                        return SCHEMA_E_VALUE;
                    }
                    f->n = v[at];
                    f->ca = x->child;
                    f->sb = roundup(1, s->nodes[x->child].align);
                    continue;
                case SCHEMA_ENUM_U32:
                case SCHEMA_ENUM:     {
                    uint32_t tag = x->kind == SCHEMA_ENUM_U32 ? rd32(v + at) : v[at];
                    uint32_t variant = variant_for(s, x, tag);
                    if (variant == 0) {
                        return SCHEMA_E_VALUE;
                    }
                    f->ca = s->nodes[variant].child;
                    continue;
                }
                case SCHEMA_SLICE: {
                    uint32_t size = s->nodes[x->child].size;
                    if (!slice_extent(v, n, at, first, size, &f->sb, &f->n))
                        return SCHEMA_E_VALUE;
                    if (f->sb != at) {
                        uint64_t bytes = f->n * size;
                        if (live) {
                            if (bytes > n - first - *live)
                                return SCHEMA_E_VALUE;
                            if (marks) {
                                if (!mark_slice(marks, f->sb - first, bytes))
                                    return SCHEMA_E_VALUE;
                            } else if (f->sb < tail) {
                                return SCHEMA_E_ORDER;
                            }
                            tail = f->sb + bytes;
                            *live += bytes;
                        } else {
                            if (f->sb != roundup(tail, 8))
                                return SCHEMA_E_VALUE;
                            for (; tail < f->sb; tail++)
                                if (v[tail])
                                    return SCHEMA_E_VALUE;
                            tail += bytes;
                        }
                    }
                    if (!s->nodes[x->child].check)
                        f->n = 0;
                    continue;
                }
                case SCHEMA_BUF: {
                    int64_t len = rd64(v + at);
                    if (len < 0
                        || (uint64_t)len > ((first < n ? first : n) - 8) / s->nodes[x->child].size)
                        return SCHEMA_E_VALUE;
                    f->n = s->nodes[x->child].check ? (uint64_t)len : 0;
                    continue;
                }
                case SCHEMA_REC:  f->ca = x->child; continue;
                case SCHEMA_ARRN: f->n = s->nodes[x->child].check ? x->n : 0; continue;
                case SCHEMA_BUFN: {
                    int64_t len = rd64(v + at);
                    if (len < 0 || (uint64_t)len > x->n) {
                        return SCHEMA_E_VALUE;
                    }
                    f->n = s->nodes[x->child].check ? (uint64_t)len : 0;
                    continue;
                }
                default: return SCHEMA_E_VALUE;
            }
        }
        switch (x->kind) {
            case SCHEMA_OPT:
                if (f->n != 0) {
                    f->n = 0;
                    push(&w, f->ca, 0, at + f->sb, 0);
                    continue;
                }
                break;
            case SCHEMA_REC:
            case SCHEMA_ENUM_U32:
            case SCHEMA_ENUM:
                if (f->ca != 0) {
                    uint32_t c = f->ca;
                    f->ca = s->nodes[c].next;
                    push(&w, c, 0, at + s->nodes[c].off, 0);
                    continue;
                }
                break;
            case SCHEMA_SLICE:
            case SCHEMA_BUF:
            case SCHEMA_ARRN:
            case SCHEMA_BUFN:
                if (f->i < f->n) {
                    uint32_t c = x->child;
                    uint64_t base =
                        x->kind == SCHEMA_SLICE ? f->sb
                        : x->kind == SCHEMA_ARRN
                            ? at
                            : at + 8;
                    uint64_t o = base + f->i * s->nodes[c].size;
                    f->i++;
                    push(&w, c, 0, o, 0);
                    continue;
                }
                break;
            default: break;
        }
        w.top--;
    }
    return w.top == 0 && (live || tail == n) ? 0 : SCHEMA_E_VALUE;
}

int64_t schema_check(const struct schema* s, const uint8_t* v, uint64_t n) {
    return check_value(s, v, n, s->nodes[1].size, NULL, NULL);
}

int64_t schema_check_holder(
    const struct schema* s,
    const uint8_t*       v,
    uint64_t             n,
    uint64_t             first,
    uint8_t*             marks,
    uint64_t             mark_bytes,
    uint64_t*            live) {
    if (marks && n > first) {
        uint64_t need = (n - first - 1) / 64 + 1;
        if (need > mark_bytes)
            return SCHEMA_E_LIMIT;
        memset(marks, 0, need);
    }
    return check_value(s, v, n, first, marks, live);
}

/* ---- convert ----------------------------------------------------------------- */

struct conv {
    const struct schema* from;
    const struct schema* to;
    const uint8_t*       v;
    uint64_t             n;
    uint8_t*             out;
    uint64_t             cap;
    uint64_t             tail;
    uint32_t             flags;
    const char*          key;
    struct line          l;
    struct walk          w;
    struct schema_conv   r;
};

static void reach(struct conv* c, uint64_t end) {
    c->r.end = end > c->r.end ? end : c->r.end;
}

/* A link of from at sa, written at sb in to's layout: its target found by
 * its path in from's layout, the same path taken in to's. One that lands
 * on no value is the value's fault, or under SCHEMA_LOOSE written 0. */
static int64_t convert_link(
    struct conv* c, uint64_t sa, uint64_t sb, uint32_t old_link, uint32_t new_link, int opt) {
    uint32_t t = resolve(c->from, c->from->nodes[old_link].child);
    int32_t  off = rdlink(c->v + sa);
    int32_t  w = 0;
    int64_t  a = (int64_t)sa + off;
    if (off != 0 && (a < 0 || (uint64_t)a >= c->n)) {
        goto loose;
    }
    uint32_t x = 1;
    uint32_t y = 1;
    uint64_t rel = (uint64_t)a;
    uint64_t bx = 0;
    uint64_t by = 0;
    for (uint32_t d = 0; off != 0 && d <= SCHEMA_DEPTH_MAX; d++) { /* Bound: a level a turn */
        uint64_t k;
        uint64_t o;
        if (rel == 0 && same(c->from, x, t)) {
            if (!same(c->to, y, resolve(c->to, c->to->nodes[new_link].child))) {
                put_path(&c->l, c->key, c->from, &c->w);
                puts0(&c->l, " links to a value of a different type after conversion");
                return SCHEMA_E_UNKNOWN;
            }
            int64_t to = (int64_t)by - (int64_t)sb;
            w = (int32_t)to;
            if (to != w) {
                return SCHEMA_E_LIMIT;
            }
            break;
        }
        uint32_t cx = covering(c->from, x, c->v, bx, rel, &k, &o);
        if (cx == 0) {
            goto loose;
        }
        const struct schema_node* nx = &c->from->nodes[x];
        const struct schema_node* ny = &c->to->nodes[y];
        uint32_t cy = nx->kind == SCHEMA_REC ? paired(c->from, x, cx, k, c->to, y) : ny->child;
        if (cy == 0) {
            put_path(&c->l, c->key, c->from, &c->w);
            puts0(&c->l, " links to ");
            put_name(&c->l, c->from, cx);
            puts0(&c->l, ", a field this program does not know");
            return SCHEMA_E_UNKNOWN;
        }
        uint64_t oy = o;
        if (nx->kind == SCHEMA_REC) {
            oy = c->to->nodes[cy].off;
        } else if (nx->kind == SCHEMA_OPT) {
            oy = roundup(1, c->to->nodes[cy].align);
        } else if (nx->kind == SCHEMA_ARRN) {
            oy = k * c->to->nodes[cy].size;
        } else {
            oy = 8 + k * c->to->nodes[cy].size; /* buffer n T, arr T, buffer T */
        }
        x = cx;
        y = cy;
        bx += o;
        by += oy;
        rel -= o;
        if (d == SCHEMA_DEPTH_MAX) {
            goto loose;
        }
    }
    if (c->out != 0) {
        memcpy(c->out + sb, &w, 4);
    }
    return 0;
loose:
    if (!(c->flags & SCHEMA_LOOSE)) {
        return SCHEMA_E_VALUE;
    }
    if (!opt) {
        /* a bare link has no None, and 0 would land on the link itself */
        put_path(&c->l, c->key, c->from, &c->w);
        puts0(&c->l, " is a link on no value, which only an opt link can hold");
        return SCHEMA_E_UNKNOWN;
    }
    c->r.loose++;
    if (c->out != 0) {
        memset(c->out + sb, 0, 4);
    }
    return 0;
}

/* A tag at sb of to's node y, which a value of from's tag replaces: the
 * part it heads zeroed when the tag changes, so that nothing of another
 * variant's or of no value's is left in it. */
static int put_tag(struct conv* c, const struct frame* f, uint32_t tag, uint32_t width) {
    if (!c->out)
        return 0;
    uint64_t                  sb = f->sb;
    const struct schema_node* node = &c->to->nodes[f->b];
    uint32_t                  size = node->size;
    uint32_t                  old = width == 4 ? rd32(c->out + sb) : c->out[sb];
    if (old != tag) {
        if ((c->flags & SCHEMA_KEEP_OWNERS) && node->owns) {
            uint32_t live =
                node->kind == SCHEMA_OPT ? (old ? node->child : 0) : variant_for(c->to, node, old);
            if (live && c->to->nodes[live].owns)
                return SCHEMA_E_OWNER;
        }
        /* a packed enum's room may end at its live variant: as far as cap */
        memset(c->out + sb, 0, size < c->cap - sb ? size : c->cap - sb);
        for (uint32_t i = 0; i < width; i++) {
            c->out[sb + i] = (uint8_t)(tag >> (8 * i));
        }
    }
    return 0;
}

/* A length of an arr or a buffer at sa, its elements of xs bytes
 * after it, inside from's n bytes and, at sb with elements of ys, inside
 * cap; written at sb. */
static int64_t put_len(
    struct conv* c, const struct frame* f, uint64_t max, uint64_t xs, uint64_t ys, uint64_t* len) {
    int64_t l = rd64(c->v + f->sa);
    if (l < 0 || (uint64_t)l > max || (uint64_t)l > (c->n - f->sa - 8) / xs) {
        return SCHEMA_E_VALUE;
    }
    if ((uint64_t)l > (c->cap - f->sb - 8) / ys) {
        return SCHEMA_E_LIMIT;
    }
    *len = (uint64_t)l;
    reach(c, f->sb + 8 + *len * ys);
    if (c->out != 0) {
        if ((c->flags & SCHEMA_KEEP_OWNERS) && c->to->nodes[f->b].owns && l < rd64(c->out + f->sb))
            return SCHEMA_E_OWNER;
        memcpy(c->out + f->sb, &l, 8);
    }
    return 0;
}

/* Whether from's x and to's y are written alike and hold no link, so that
 * a value of one is the other's bytes. */
static int alike(const struct conv* c, uint32_t x, uint32_t y) {
    const struct schema_node* a = &c->from->nodes[x];
    const struct schema_node* b = &c->to->nodes[y];
    if (a->kind == SCHEMA_OBJ && b->kind == SCHEMA_OBJ)
        return 1; /* the id survives payload conversion */
    return !a->link && !a->slices && a->end - a->start == b->end - b->start
        && memcmp(c->from->bytes + a->start, c->to->bytes + b->start, a->end - a->start) == 0;
}

/* The bytes a value of x has from its frame's offset whatever its value: a
 * fixed-size one's all, a variant's to its end from its enum's start, none
 * for a variant with no fields, whose enum holds its tag; of a
 * variable-size one, which a packed enum cut at its live variant can be,
 * the tag of an enum, a packed one or an opt, the length of an arr or a
 * buffer, and of a rec or a variant nothing, each field checking its own. */
static uint64_t extent(const struct schema* s, const struct schema_node* x) {
    if (!x->var && x->kind == SCHEMA_VARIANT) {
        return x->count != 0 ? (uint64_t)x->off + x->size : 0; /* no fields: the tag alone */
    }
    if (!x->var) {
        return x->size;
    }
    switch (x->kind) {
        case SCHEMA_ENUM:
        case SCHEMA_ENUM_U32:
        case SCHEMA_PACKED:
        case SCHEMA_OPT:      return tag_size(s, x);
        case SCHEMA_ARR:
        case SCHEMA_BUF:      return 8;
        default:              return 0;
    }
}

/* A size-only projection of an entry overlay first writes just the fixed
 * part, recording slice counts after all option/tag changes. The second
 * walk visits the resulting headers in wire order, including unknown
 * fields. Neither pass needs space for the projected elements. */
#define SCHEMA_COUNTS_ONLY 4u

/* Convert the source elements into the destination element layout. On an
 * overlay matching positions keep fields present only in the retained type. */
static int64_t convert_slice(struct conv* c, struct frame* f) {
    const struct schema_node* x = &c->from->nodes[f->a];
    const struct schema_node* y = &c->to->nodes[f->b];
    const uint8_t*            v = c->v;
    uint8_t*                  out = c->out;

    uint32_t xs = c->from->nodes[x->child].size, ys = c->to->nodes[y->child].size;
    uint64_t src, count;
    if (c->flags & SCHEMA_COUNTS_ONLY) {
        const uint8_t* h = v + f->sa;
        count = h[15] < 16 ? h[15] : (uint64_t)rd64(h + 8) & UINT64_C(0x00ffffffffffffff);
        uint64_t next = roundup(c->tail, 8);
        if (next > INT64_MAX || count > (INT64_MAX - next) / ys)
            return SCHEMA_E_LIMIT;
        if (out) {
            uint64_t header[2] = {
                0, count * ys <= 15 ? count << 56 : count | UINT64_C(0x4000000000000000)
            };
            memcpy(out + f->sb, header, 16);
        } else if (count * ys > 15) {
            c->tail = next + count * ys;
            reach(c, c->tail);
        }
        return 1;
    }
    if (!slice_extent(v, c->n, f->sa, 0, xs, &src, &count))
        return SCHEMA_E_VALUE;
    if (count > INT64_MAX / ys)
        return SCHEMA_E_LIMIT;
    uint64_t bytes = count * ys, dst = f->sb;
    if (bytes > 15) {
        dst = roundup(c->tail, 8);
        if (dst > c->cap || bytes > c->cap - dst)
            return SCHEMA_E_LIMIT;
        if (out)
            memset(out + c->tail, 0, dst - c->tail);
        c->tail = dst + bytes;
        reach(c, c->tail);
    }
    int copy = alike(c, x->child, y->child);
    if (out) {
        /* When overlaying, keep trailing fields of matching elements. */
        uint8_t  small[16] = { 0 };
        uint8_t* d = bytes <= 15 ? small : out + dst;
        if (!copy && (c->flags & SCHEMA_KEEP_OWNERS)) {
            uint64_t old, len;
            if (!slice_extent(out, c->cap, f->sb, 0, ys, &old, &len))
                return SCHEMA_E_VALUE;
            uint64_t keep = (len < count ? len : count) * ys;
            memmove(d, out + old, keep);
            memset(d + keep, 0, bytes - keep);
        } else if (!copy) {
            memset(d, 0, bytes);
        }
        if (bytes <= 15) {
            memcpy(out + f->sb, small, 16);
            out[f->sb + 15] = (uint8_t)count;
        } else {
            uint64_t header[2] = { dst - f->sb, count | UINT64_C(0x4000000000000000) };
            memcpy(out + f->sb, header, 16);
        }
    }
    if (copy) {
        if (out)
            memcpy(out + dst, v + src, bytes);
        return 1;
    }
    f->sa = src;
    f->sb = dst;
    f->n = count;
    return 0;
}

/* A node pair entered: a leaf converted, a container's walk set up; 1 when
 * the pair is done. Every read is inside from's n bytes and every write
 * inside cap, each checked where its offset is known. */
static int64_t convert_enter(struct conv* c, struct frame* f) {
    const struct schema_node* x = &c->from->nodes[f->a];
    const struct schema_node* y = &c->to->nodes[f->b];
    const uint8_t*            v = c->v;
    uint8_t*                  out = c->out;
    /* Decision: a read needs only what a value of x has whatever it is. A
     * write reaches what the program's own check of an object's extent
     * holds a value of y to (lang/croot.c, g_fits): a node's whole fixed
     * part, a variable-size enum's and opt's too, but for a packed enum's
     * cut and the packed node itself, and for a variant its bytes, for a
     * rec or variant that grows nothing, its fields reaching their own,
     * since its growing field's offset is all it holds. */
    uint64_t need = f->cut ? tag_size(c->from, x) : extent(c->from, x);
    uint64_t room = y->size;
    if (f->cut || y->kind == SCHEMA_PACKED) {
        room = tag_size(c->to, y); /* the tag: the live variant reaches its own */
    } else if (y->kind == SCHEMA_VARIANT || grows(c->to, f->b)) {
        room = extent(c->to, y);
    }
    if (f->sa > c->n || need > c->n - f->sa) {
        return SCHEMA_E_VALUE;
    }
    if (f->sb > c->cap || room > c->cap - f->sb) {
        return SCHEMA_E_LIMIT;
    }
    reach(c, f->sb + room);
    /* Decision: a fixed-size part both shapes write alike and that holds
     * no link is copied whole, its dead bytes too, which no reader reads. A
     * variant's frame is at its enum's offset and its bytes at its
     * union's, which the two enums may place apart when their other
     * variants differ. */
    if (!x->var && !f->cut && alike(c, f->a, f->b)) {
        uint64_t xo = x->kind == SCHEMA_VARIANT ? x->off : 0;
        uint64_t yo = y->kind == SCHEMA_VARIANT ? y->off : 0;
        SCHEMA_ASSERT(x->size == y->size);
        if (out != 0) {
            memcpy(out + f->sb + yo, v + f->sa + xo, x->size);
        }
        return 1;
    }
    switch (x->kind) {
        case SCHEMA_SLICE: return convert_slice(c, f);
        case SCHEMA_INT:   {
            SCHEMA_ASSERT(int_to_enum(x, y)); /* identical scalars took the copy above */
            int64_t value = rd64(v + f->sa);
            if (value < 0 || value > UINT32_MAX || variant_for(c->to, y, (uint32_t)value) == 0) {
                put_path(&c->l, c->key, c->from, &c->w);
                puts0(&c->l, " holds ");
                if (value < 0) {
                    put(&c->l, "-", 1);
                }
                putu(&c->l, value < 0 ? 0 - (uint64_t)value : (uint64_t)value);
                puts0(&c->l, ", not a declared enum u32 tag");
                return SCHEMA_E_UNKNOWN;
            }
            if (put_tag(c, f, (uint32_t)value, 4) < 0)
                return SCHEMA_E_OWNER;
            return 1;
        }
        case SCHEMA_LINK: {
            int64_t r = convert_link(c, f->sa, f->sb, f->a, f->b, 0);
            return r < 0 ? r : 1;
        }
        case SCHEMA_OPT: {
            if (c->from->nodes[x->child].kind == SCHEMA_LINK) {
                int64_t r = convert_link(c, f->sa, f->sb, x->child, y->child, 1);
                return r < 0 ? r : 1;
            }
            uint8_t tag = v[f->sa];
            if (tag > 1) {
                return SCHEMA_E_VALUE;
            }
            if (put_tag(c, f, tag, 1) < 0)
                return SCHEMA_E_OWNER;
            f->ca = x->child;
            f->cb = y->child;
            f->n = tag;
            return tag == 0;
        }
        case SCHEMA_ENUM_U32:
        case SCHEMA_ENUM:     {
            uint32_t width = tag_size(c->from, x);
            uint32_t tag = width == 4 ? rd32(v + f->sa) : v[f->sa];
            f->ca = variant_for(c->from, x, tag);
            f->cb = variant_for(c->to, y, tag);
            if (f->ca == 0) {
                return SCHEMA_E_VALUE;
            }
            if (f->cb == 0) {
                put_path(&c->l, c->key, c->from, &c->w);
                puts0(&c->l, " holds ");
                put_name(&c->l, c->from, f->ca);
                puts0(&c->l, ", a variant this program does not know");
                return SCHEMA_E_UNKNOWN;
            }
            if (put_tag(c, f, tag, width) < 0)
                return SCHEMA_E_OWNER;
            f->n = 1;
            return 0;
        }
        case SCHEMA_PACKED:
            f->ca = x->child;
            f->cb = y->child;
            f->n = 1;
            return 0;
        case SCHEMA_REC:
        case SCHEMA_VARIANT:
            f->ca = x->child;
            f->cb = y->child;
            return 0;
        case SCHEMA_ARRN: f->n = x->n; return 0;
        case SCHEMA_BUFN:
        case SCHEMA_ARR:
        case SCHEMA_BUF:  {
            uint64_t xs = c->from->nodes[x->child].size;
            uint64_t ys = c->to->nodes[y->child].size;
            uint64_t len;
            int64_t  r = put_len(c, f, x->kind == SCHEMA_BUFN ? x->n : UINT64_MAX, xs, ys, &len);
            if (r < 0) {
                return r;
            }
            c->r.elements += len;
            if (x->kind == SCHEMA_BUFN && out != 0) {
                /* the elements past the length are no value's */
                memset(out + f->sb + 8 + len * ys, 0, ((uint64_t)y->n - len) * ys);
            }
            if (alike(c, x->child, y->child)) {
                if (out != 0) {
                    memcpy(out + f->sb + 8, v + f->sa + 8, len * xs);
                }
                return 1;
            }
            f->n = len;
            return 0;
        }
        default: SCHEMA_ASSERT(0); return SCHEMA_E_VALUE; /* leaves are alike */
    }
}

/* The pair after f's entry: its next child pair pushed, 1, or 0 when it
 * has none left. */
static int convert_next(struct conv* c, struct frame* f) {
    const struct schema*      from = c->from;
    const struct schema*      to = c->to;
    const struct schema_node* x = &from->nodes[f->a];
    const struct schema_node* y = &to->nodes[f->b];
    struct frame*             g;
    switch (x->kind) {
        case SCHEMA_OPT:
        case SCHEMA_ENUM:
        case SCHEMA_ENUM_U32:
        case SCHEMA_PACKED:
            if (f->n == 0) {
                return 0;
            }
            f->n = 0;
            uint64_t ox = x->kind == SCHEMA_OPT ? roundup(1, from->nodes[f->ca].align) : 0;
            uint64_t oy = x->kind == SCHEMA_OPT ? roundup(1, to->nodes[f->cb].align) : 0;
            g = push(&c->w, f->ca, f->cb, f->sa + ox, f->sb + oy);
            g->label = (x->kind == SCHEMA_ENUM || x->kind == SCHEMA_ENUM_U32) ? f->ca : 0;
            g->cut = x->kind == SCHEMA_PACKED;
            return 1;
        case SCHEMA_REC:
        case SCHEMA_VARIANT: {
            /* Bound: the two lists' counts */
            for (int next = step(from, f->a, f->ca, to, f->b, f->cb); next != STEP_DONE;
                 next = step(from, f->a, f->ca, to, f->b, f->cb))
            {
                uint32_t ca = f->ca;
                uint32_t cb = f->cb;
                if (next == STEP_A) {
                    f->ca = from->nodes[ca].next; /* a field only from has: dropped */
                    continue;
                }
                if (next == STEP_B) {
                    f->cb = to->nodes[cb].next; /* a field only to has: kept as out holds it */
                    continue;
                }
                f->ca = from->nodes[ca].next;
                f->cb = to->nodes[cb].next;
                /* a variant's fields' offsets are its enum's, where it began */
                g = push(&c->w, ca, cb, f->sa + from->nodes[ca].off, f->sb + to->nodes[cb].off);
                g->label = ca;
                return 1;
            }
            return 0;
        }
        case SCHEMA_SLICE:
        case SCHEMA_ARRN:
        case SCHEMA_BUFN:
        case SCHEMA_ARR:
        case SCHEMA_BUF:
            if (f->i < f->n) {
                uint64_t o = x->kind == SCHEMA_ARRN || x->kind == SCHEMA_SLICE ? 0 : 8;
                uint64_t xs = from->nodes[x->child].size;
                uint64_t ys = to->nodes[y->child].size;
                g = push(&c->w, x->child, y->child, f->sa + o + f->i * xs, f->sb + o + f->i * ys);
                g->elem = 1;
                f->i++;
                return 1;
            }
            return 0;
        default: return 0;
    }
}

int64_t schema_convert_tail(
    const struct schema* from,
    const uint8_t*       v,
    uint64_t             n,
    const struct schema* to,
    uint8_t*             out,
    uint64_t             cap,
    uint64_t             tail,
    uint32_t             flags,
    const char*          key,
    char                 why[SCHEMA_WHY_MAX],
    struct schema_conv*  r) {
    struct conv c;
    memset(&c, 0, sizeof c);
    c.from = from;
    c.to = to;
    c.v = v;
    c.n = n;
    c.out = out;
    c.cap = cap;
    c.tail = tail;
    c.flags = flags;
    c.key = key;
    c.l = (struct line){ why, 0 };
    why[0] = 0;
    push(&c.w, 1, 1, 0, 0);
    /* Bound: WALK_TURNS, the frames of a value of from in n bytes. */
    int64_t e = 0;
    for (uint64_t turn = 0; c.w.top > 0 && turn <= WALK_TURNS(n) && e >= 0; turn++) {
        struct frame* f = &c.w.st[c.w.top - 1];
        if (f->phase == 0) {
            f->phase = 1;
            e = convert_enter(&c, f);
            if (e == 1) {
                c.w.top--;
            }
            continue;
        }
        if (!convert_next(&c, f)) {
            c.w.top--;
        }
    }
    if (r != 0) {
        *r = c.r;
    }
    if (e < 0) {
        return e;
    }
    return c.w.top == 0 ? 0 : SCHEMA_E_VALUE;
}

int64_t schema_convert(
    const struct schema* from,
    const uint8_t*       v,
    uint64_t             n,
    const struct schema* to,
    uint8_t*             out,
    uint64_t             cap,
    uint32_t             flags,
    const char*          key,
    char                 why[SCHEMA_WHY_MAX],
    struct schema_conv*  r) {
    return schema_convert_tail(from, v, n, to, out, cap, to->nodes[1].size, flags, key, why, r);
}

int64_t schema_overlay_size(
    const struct schema* from,
    const uint8_t*       v,
    uint64_t             n,
    const struct schema* to,
    uint8_t*             fixed,
    const char*          key,
    char                 why[SCHEMA_WHY_MAX]) {
    uint32_t size = to->nodes[1].size;
    int64_t  r = schema_convert(
        from, v, n, to, fixed, size, SCHEMA_COUNTS_ONLY | SCHEMA_KEEP_OWNERS, key, why, NULL);
    if (r < 0)
        return r;
    struct schema_conv m;
    r = schema_convert(to, fixed, size, to, NULL, INT64_MAX, SCHEMA_COUNTS_ONLY, key, why, &m);
    return r < 0 ? r : (int64_t)m.end;
}
