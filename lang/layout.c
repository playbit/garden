/* Record layout for the emitter's C assertions. */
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
 * assertions print them. */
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
