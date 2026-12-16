#ifndef LANG_LAYOUT_H
#define LANG_LAYOUT_H

#include "lang/check.h"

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

#endif
