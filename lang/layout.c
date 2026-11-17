/* lang/layout.c: the front end's layout of a value (docs/lang.md 3, "What
 * the compiler settles": C's with natural alignment), for the recs a
 * constant may be of (lang/const.c), and a folded constant of one written
 * in it: the bytes encode gives the value in a program, so that a program
 * reads them with decode (docs/source.md 11, the app index). The C
 * compiler is on no path that folds a constant, the source graph's
 * included, so the front end lays the value out itself, and the emitter
 * holds the two to each other: a static assertion per rec it covers that
 * sizeof, _Alignof and each field's offset are these (lang/emit.c), which
 * every program the tests and make compile checks. */
#include <stdio.h>
#include <string.h>
#include "lang/layout.h"

static uint64_t roundup(uint64_t n, uint32_t align) {
    return (n + align - 1) / align * align;
}

/* A scalar's size and alignment: its C type's on aarch64 (lang/emit.c
 * scalar_c), a bool a uint8_t. */
static uint32_t scalar_size(uint32_t t) {
    switch (t) {
        case TY_INT:
        case TY_FLOAT:
        case TY_U64:   return 8;
        case TY_I32:
        case TY_U32:
        case TY_F32:   return 4;
        case TY_I16:
        case TY_U16:   return 2;
        default:       return 1; /* byte, bool, i8 */
    }
}

/* A field's size and alignment, as C lays out what the emitter declares
 * for it (lang/emit.c ctype): a scalar its C type, a buffer n byte
 * "struct { int64_t len; uint8_t b[n]; }", a prog struct g_prog, 32 bytes
 * of alignment 1. 0 for a type no constant's field may have. */
static int field_layout(const struct checker* ck, uint32_t t, uint64_t* size, uint32_t* align) {
    switch (const_field(ck, t)) {
        case CF_SCALAR:
            *size = scalar_size(type_scalar(ck, t));
            *align = *size;
            return 1;
        case CF_BOUND:
            *align = 8;
            *size = roundup(8 + (uint64_t)ck->types[t].b, 8);
            return 1;
        case CF_PROG:
            *size = 32;
            *align = 1;
            return 1;
        default: return 0;
    }
}

/* Decision: a rec without fields is one byte, the padding byte the
 * emitter declares since C11 has no empty struct, so that the layout is
 * what sizeof says of every rec it covers.
 * Decision: the offsets and sizes are counted in 64 bits, where a buffer
 * n byte of n near 2^32 cannot wrap, and a rec of more than UINT32_MAX bytes is
 * not covered: the layout's numbers are 32 bits, as the emitter's
 * assertions print them and an app entry's size field holds them. The
 * store's value, KV_VALUE_MAX, is not this bound: it is the app index's
 * limit, which the tree's check says with the entry's size (lang/apps.c,
 * apps_check), and a program's rec may be larger. */
int rec_layout(struct checker* ck, uint32_t t, struct rec_layout* l) {
    if (ck->types[t].kind != TY_REC) {
        return 0;
    }
    const struct node* body = &ck->u->nodes[ck->u->nodes[ck->defs[ck->types[t].a].node].a];
    uint64_t           size = 0;
    l->align = 1;
    l->count = 0;
    for (uint32_t p = body->a; p != 0; p = ck->u->nodes[p].next) {
        uint64_t fsize;
        uint32_t align;
        if (l->count == FIELDS_MAX || !field_layout(ck, field_type(ck, p), &fsize, &align)) {
            return 0;
        }
        uint64_t offset = roundup(size, align);
        /* under 2^34: an offset of at most UINT32_MAX rounded up and a
         * field of at most 2^32 + 8 bytes */
        size = offset + fsize;
        if (size > UINT32_MAX) {
            return 0;
        }
        l->offset[l->count++] = (uint32_t)offset;
        l->align = align > l->align ? align : l->align;
    }
    size = l->count == 0 ? 1 : roundup(size, l->align);
    if (size > UINT32_MAX) {
        return 0;
    }
    l->size = (uint32_t)size;
    return 1;
}

static void put_le(uint8_t* at, uint64_t v, uint32_t size) {
    for (uint32_t k = 0; k < size; k++) {
        at[k] = (uint8_t)(v >> (8 * k));
    }
}

/* A scalar field's folded bits (lang/const.c cval_bits) as its C type
 * holds them, little-endian: an f32 is the float the double rounds to, as
 * the emitter's (float) of the literal is. */
static void put_scalar(uint8_t* at, uint32_t t, uint64_t bits) {
    if (t == TY_F32) {
        double   d;
        float    f;
        uint32_t b;
        memcpy(&d, &bits, sizeof d);
        f = (float)d;
        memcpy(&b, &f, sizeof b);
        put_le(at, b, 4);
        return;
    }
    put_le(at, bits, scalar_size(t));
}

uint32_t const_bytes(struct hasher* h, struct checker* ck, uint32_t d, uint8_t* out, uint32_t max) {
    const struct def* def = &ck->defs[d];
    struct rec_layout l;
    char              name[DEF_STR_MAX];
    if (def->kind != D_CONST || def->state != DS_DONE || def->type == TY_ERR
        || !rec_layout(ck, def->type, &l))
    {
        out_printf(ck->u->err, "lang: %s is no constant of a rec\n", def_str(ck, d, name));
        return 0;
    }
    if (l.size > max) {
        out_printf(
            ck->u->err, "lang: %s is %u bytes, more than %u\n", def_str(ck, d, name), l.size, max);
        return 0;
    }
    memset(out, 0, l.size);
    const uint64_t*    v = &ck->cfields[def->value];
    const struct node* body = &ck->u->nodes[ck->u->nodes[ck->defs[ck->types[def->type].a].node].a];
    uint32_t           i = 0;
    for (uint32_t p = body->a; p != 0; p = ck->u->nodes[p].next, i++) {
        uint32_t ft = field_type(ck, p);
        uint8_t* at = out + l.offset[i];
        switch (const_field(ck, ft)) {
            case CF_SCALAR: put_scalar(at, type_scalar(ck, ft), v[i]); break;
            case CF_BOUND:  {
                /* the length, then its bytes, zero after them: no more than
                 * the field's room, n, and the record's end, which the
                 * checker held the string to (lang/const.c) and the layout
                 * makes room for */
                uint32_t len = v[i] != 0 ? str_decode(ck, (uint32_t)v[i], NULL, 0) : 0;
                if (len > ck->types[ft].b || (uint64_t)l.offset[i] + 8 + len > l.size) {
                    out_printf(
                        ck->u->err,
                        "lang: %s: field %u's string passes its room in the record\n",
                        def_str(ck, d, name),
                        i);
                    return 0;
                }
                if (len != 0) {
                    str_decode(ck, (uint32_t)v[i], at + 8, len);
                }
                put_le(at, len, 8);
                break;
            }
            case CF_PROG: {
                /* the program's code hash, which prog f is; the zero prog's
                 * 32 bytes are zero */
                int r = v[i] != 0 ? hash_code(h, ck, ck->gnodes[v[i]].def, at) : HASH_OK;
                if (r == HASH_NONE) {
                    out_printf(
                        ck->u->err,
                        "lang: %s: a prog of a function with no code hash\n",
                        def_str(ck, d, name));
                }
                if (r != HASH_OK) {
                    return 0;
                }
                break;
            }
            default: return 0; /* rec_layout covers no other field */
        }
    }
    return l.size;
}
