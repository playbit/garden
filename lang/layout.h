/* lang/layout.h: the front end's layout of a value (lang/layout.c): of a
 * rec whose fields a constant may hold, and a constant of one written in
 * it, the bytes encode gives the value in a program. */
#ifndef LANG_LAYOUT_H
#define LANG_LAYOUT_H

#include "lang/hash.h"

struct rec_layout {
    uint32_t size;               /* bytes: sizeof the emitted struct T_<name> */
    uint32_t align;              /* its alignment */
    uint32_t count;              /* its fields */
    uint32_t offset[FIELDS_MAX]; /* each field's, in field order */
};

/* The layout of the rec type t when each of its fields is a scalar, a
 * buffer n byte or a prog T (const_field): 1, with l filled; 0 for any
 * other type, and for such a rec of more than UINT32_MAX bytes, which l
 * does not describe. */
int rec_layout(struct checker* ck, uint32_t t, struct rec_layout* l);

/* The folded value of the constant of a rec d, written to out in its rec's
 * layout. The checker passed d and what it reaches, then check_structural
 * ran, as hash_code needs; h is the caller's, for the code hash of each
 * prog's program. Returns the bytes written, the layout's size, or 0 when
 * d is no such constant, when the size passes max, or when a program's
 * hash failed, said. */
uint32_t const_bytes(struct hasher* h, struct checker* ck, uint32_t d, uint8_t* out, uint32_t max);

#endif
