/* lang/stacks.c: the memory model of the Garden app language, the static
 * half of docs/lang.md section 3 (docs/lang_plan.md A3). It runs after
 * check, on a clean unit, and applies four rules of lang.md 2 and 3:
 *
 *  - Stacks. A value is fixed-size, sized (arr, packed: sized at
 *    construction, then frozen) or growable (buffer). Every variable-size
 *    local, parameter copied in and temporary has a data stack of its own
 *    while it is live, so the growable one on it is always on top. An
 *    instance's stacks are numbered from its base, its callees' bases
 *    start above everything it uses, and the program's count is computed
 *    over the call graph. At most 64 (STACKS_MAX).
 *  - Roots. Every reference has a root: the binding or definition that
 *    bounds its target's lifetime. A reference may not be returned past
 *    its root, bound or stored where it would outlive it, or kept across
 *    the trim or drop of its root.
 *  - Links. A reference stored into a link field must share the root of
 *    the field's own storage, and a value that holds links is read and
 *    written in place: a copy of it is pinned, its links are not read and
 *    it goes nowhere.
 *  - Flatness. A message type holds no ref or view at any depth and its
 *    capabilities lie at fixed offsets, which are its descriptor; a
 *    persistent root's type holds no ref, view or handle, has a zero
 *    value, and no two roots of a program are kept under one key.
 *
 * This file holds the shape of each type, the message types and their
 * descriptors, the definitions, the order and bases over the call graph
 * and the report; lang/roots.c walks one instance for its stacks, roots
 * and links. Diagnostics are lang.md section 5's, E021 to E026, in the
 * format of check_error. Decisions where lang.md leaves a rule open are
 * marked "Decision:". */
#include <string.h>
#include "lang/co.h"
#include "lang/stacks.h"
#include "lib/schema.h"

static const struct node* at(const struct stacks* st, uint32_t n) {
    return &st->ck->u->nodes[n];
}

static const struct type* ty(const struct stacks* st, uint32_t t) {
    return &st->ck->types[t];
}

/* ---- the shape of a type ------------------------------------------------- */

static uint64_t roundup(uint64_t x, uint32_t a) {
    return a == 0 ? x : (x + a - 1) / a * a;
}

struct tinfo* tinfo_get(struct stacks* st, uint32_t t, uint32_t depth);
static void   holder_shape(struct stacks* st, struct tinfo* info, uint32_t t);

static void tinfo_error(
    struct stacks* st, int code, const char* kind, uint32_t t, const char* why) {
    char buf[TYPE_STR_MAX];
    check_error(st->ck, code, kind, "%s %s", type_str(st->ck, t, buf), why);
}

/* A collection copies elements inline. A tuple header alone cannot own
 * variable-size fields, whose stacks are reserved for individual bindings. */
static const struct tinfo* element_info(struct stacks* st, uint32_t t, uint32_t depth) {
    const struct tinfo* in = tinfo_get(st, ty(st, t)->a, depth + 1);
    if (in->tuple_parts) {
        tinfo_error(st, E_STACKS, "Stacks", t, "has elements with variable-size tuple fields");
    }
    return in;
}

/* Layout offsets are 32 bits. Check the computed size before narrowing. */
static uint32_t layout_size(struct stacks* st, uint32_t t, uint64_t size) {
    if (size > UINT32_MAX) {
        tinfo_error(st, 4, "Limit", t, "has a layout larger than 4294967295 bytes");
        return 0;
    }
    return (uint32_t)size;
}

/* The fields of a rec, or of one variant of t, laid out as C lays out a
 * struct: each at the next multiple of its alignment, the whole padded to
 * the largest. Merges the flags into info and returns the growable parts.
 * Decision (A5): a variable-size field is the last field, so that every
 * field is at a constant offset, the C struct of the fixed fields
 * describes the whole prefix, and the one growable part grows at the end
 * of the value; a record that wants two strings keeps them in bounds. */
static uint32_t tinfo_fields(
    struct stacks* st, struct tinfo* info, uint32_t t, uint32_t fields, uint32_t depth) {
    uint32_t grows = 0;
    uint64_t size = 0;
    int      late = 0;
    for (uint32_t p = fields; p != 0; p = at(st, p)->next) {
        uint32_t            ft = field_type(st->ck, p);
        const struct tinfo* fi = tinfo_get(st, ft, depth + 1);
        info->plain &= fi->plain;
        info->has_ref |= fi->has_ref;
        if (at(st, p)->b == 0) {
            info->has_root |= fi->has_root; /* an in field's view is the record's own */
            info->tuple_root |= fi->tuple_root;
        }
        info->has_link |= fi->has_link;
        info->any_link |= fi->any_link;
        info->has_cap |= fi->has_cap;
        info->has_chan |= fi->has_chan;
        info->has_handle |= fi->has_handle;
        info->has_obj |= fi->has_obj;
        info->has_mapping |= fi->has_mapping;
        info->has_address |= fi->has_address;
        info->has_open |= fi->has_open;
        info->has_slice |= fi->has_slice;
        if (fi->tuple_storage) {
            info->tuple_storage = TUPLE_INDIRECT;
        }
        if (fi->shape > info->shape) {
            info->shape = fi->shape;
        }
        if (fi->shape == SH_GROW) {
            grows++;
        }
        if (fi->shape >= SH_SIZED && at(st, p)->next != 0 && !late) {
            late = 1;
            tinfo_error(st, E_SCHEMA, "Schema", t, "has a variable-size field before its last");
        }
        if (fi->align > info->align) {
            info->align = fi->align;
        }
        size = roundup(size, fi->align) + fi->size;
    }
    info->size = layout_size(st, t, roundup(size, info->align));
    return grows;
}

static void tinfo_scalar(struct tinfo* info, uint32_t size) {
    info->shape = SH_FIXED;
    info->size = size;
    info->align = size;
}

/* A rec: its fields as a struct. An enum: its tag, a byte or the type an
 * explicitly tagged one names, then the largest variant at the variants'
 * alignment. Each holds at most one growable part. */
static void tinfo_def(struct stacks* st, struct tinfo* info, uint32_t t, uint32_t depth) {
    const struct node* body = at(st, at(st, st->ck->defs[ty(st, t)->a].node)->a);
    uint32_t           size = 0;
    info->shape = SH_FIXED;
    info->align = 1;
    if (body->kind == N_REC) {
        if (body->a == 0) {
            info->size = 1; /* the padding byte in the emitted C struct */
            return;
        }
        info->plain = 1;
        if (tinfo_fields(st, info, t, body->a, depth) > 1) {
            tinfo_error(st, E_STACKS, "Stacks", t, "has two growable parts");
        }
        return;
    }
    uint32_t tag_size = body->b ? tinfo_get(st, type_enum_tag(st->ck, t), 0)->size : 1;
    uint32_t payload_align = 1;
    for (uint32_t v = body->a; v != 0; v = at(st, v)->next) {
        struct tinfo vi;
        memset(&vi, 0, sizeof vi);
        vi.align = 1;
        if (tinfo_fields(st, &vi, t, at(st, v)->a, depth) > 1) {
            tinfo_error(st, E_STACKS, "Stacks", t, "has two growable parts");
        }
        info->has_ref |= vi.has_ref;
        info->has_root |= vi.has_root;
        info->tuple_root |= vi.tuple_root;
        info->has_link |= vi.has_link;
        info->any_link |= vi.any_link;
        info->has_cap |= vi.has_cap;
        info->has_chan |= vi.has_chan;
        info->has_handle |= vi.has_handle;
        info->has_obj |= vi.has_obj;
        info->has_mapping |= vi.has_mapping;
        info->has_address |= vi.has_address;
        info->has_open |= vi.has_open;
        info->has_slice |= vi.has_slice;
        info->tuple_storage |= vi.tuple_storage;
        if (vi.shape > info->shape) {
            info->shape = vi.shape;
        }
        if (vi.align > payload_align) {
            payload_align = vi.align;
        }
        if (vi.size > size) {
            size = vi.size;
        }
    }
    info->align = tag_size > payload_align ? tag_size : payload_align;
    info->size = layout_size(st, t, roundup(roundup(tag_size, payload_align) + size, info->align));
}

/* The shape, flags and fixed layout of t, computed once. Decision: the
 * layout is C's with natural alignment, an enum is a byte or explicit tag followed by
 * the largest variant at the variants' alignment, an opt of a value is a
 * byte tag and the value, an opt of a reference is the reference with 0
 * for None; a handle (cap, wchan, rchan, cell, task) is 8 bytes as cell/sys.h
 * defines one; a link is a 4-byte offset; a view is 16 bytes; a prog is a
 * code hash, 32 bytes whatever it speaks. A4 emits C that matches, and the
 * message descriptors below are offsets in it.
 * Decision: an arr or buffer element may not grow (a value grows only
 * on top of its stack), a rec or variant holds at most one growable part,
 * and a counted buffer's element is fixed-size, since its capacity is
 * inline. Decision (A5): the element of an arr or a buffer without a
 * count is fixed-size too, so that every element is at a constant offset
 * and indexable; a buffer of
 * variable-size elements, iterated and not indexed, comes with the first
 * program that needs one (docs/lang_plan.md A6). */
static void tinfo_compute(struct stacks* st, struct tinfo* info, uint32_t t, uint32_t depth) {
    const struct type*  ty_ = ty(st, t);
    const struct tinfo* in;
    switch (ty_->kind) {
        case TY_INT:
        case TY_FLOAT:
        case TY_U64:     tinfo_scalar(info, 8); break;
        case TY_PROGRAM:
        case TY_CELL:    /* A non-mappable capability, moved as one attachment. */
            tinfo_scalar(info, 8);
            info->has_cap = 1;
            info->has_handle = 1;
            break;
        case TY_I32:
        case TY_U32:
        case TY_F32:  tinfo_scalar(info, 4); break;
        case TY_I16:
        case TY_U16:  tinfo_scalar(info, 2); break;
        case TY_BYTE:
        case TY_BOOL:
        case TY_I8:   tinfo_scalar(info, 1); break;
        case TY_CAP:
            tinfo_scalar(info, 8);
            info->has_cap = 1;
            info->has_handle = 1;
            info->has_mapping =
                ty_->a != CAP_CHANNEL && ty_->a != CAP_INPUT && ty_->a != CAP_CLIPBOARD
                && ty_->a != CAP_SPACE && ty_->a != CAP_MAILBOX && ty_->a != CAP_INSTANCE;
            break;
        case TY_WCHAN:
        case TY_RCHAN:
            tinfo_scalar(info, 8);
            info->has_cap = 1;
            info->has_chan = 1;
            info->has_handle = 1;
            break;
        case TY_OPEN:
            tinfo_scalar(info, 8);
            info->has_handle = 1;
            info->has_open = 1;
            info->has_mapping = 1; /* objref borrows this handle's mapping */
            break;
        case TY_TASK:
            tinfo_scalar(info, 8);
            info->has_handle = 1;
            break;
        case TY_REF:
            tinfo_scalar(info, 8);
            info->has_ref = 1;
            info->has_root = 1;
            info->has_address = 1;
            break;
        case TY_VIEW:
            tinfo_scalar(info, 8);
            info->size = 16;
            info->has_ref = 1;
            info->has_root = 1;
            info->has_address = 1;
            break;
        case TY_SLICE:
            /* 16 bytes (lang.md 3, "Slices"). A local's is a borrow, which
             * lang/roots.c roots as a view's; a field's or an element's
             * holds its elements behind its holder, so it is rooted in
             * nothing outside: has_root stays clear. A message record keeps
             * only owned slices, as a persistent holder does.
             * Decision: an element is a value that a holder can keep, so
             * it holds no slice, reference, handle, link or owned object. */
            in = element_info(st, t, depth);
            tinfo_scalar(info, 8);
            info->size = 16;
            info->has_ref = 1;
            info->tuple_root = in->tuple_root; /* a view's elements, for local_apart */
            info->has_slice = 1;
            if (in->shape != SH_FIXED) {
                tinfo_error(
                    st,
                    E_STACKS,
                    "Stacks",
                    t,
                    in->shape == SH_GROW ? "has growable elements" : "has sized elements");
            } else if (in->has_slice) {
                tinfo_error(st, E_SCHEMA, "Schema", t, "has elements that hold a slice");
            } else if (in->has_ref || in->has_handle || in->has_link) {
                tinfo_error(
                    st,
                    E_SCHEMA,
                    "Schema",
                    t,
                    in->has_handle ? "has elements that hold a handle"
                    : in->has_ref  ? "has elements that hold a reference"
                                   : "has elements that hold a link");
            } else if (in->has_obj) {
                tinfo_error(st, E_SCHEMA, "Schema", t, "has elements that hold an owned object");
            }
            break;
        case TY_LINK:
            tinfo_scalar(info, 4);
            info->has_link = 1;
            info->any_link = 1;
            break;
        case TY_OBJ:
            tinfo_scalar(info, 8);
            info->has_obj = 1;
            info->size = 16;
            in = element_info(st, t, depth);
            if (in->has_handle || in->has_ref || in->has_obj) {
                tinfo_error(
                    st,
                    E_SCHEMA,
                    "Schema",
                    t,
                    "requires a persistent payload without owned fields");
            }
            break;
        case TY_PROG: /* a program's code hash, laid out as an arr 32 byte is */
            tinfo_scalar(info, 1);
            info->size = 32;
            break;
        case TY_TUPLE: {
            tinfo_scalar(info, 0); /* the result header holds its sized fields by pointer */
            info->align = 1;
            uint32_t parts = 0;
            for (uint32_t l = ty_->a; l; l = ty(st, l)->b) {
                in = tinfo_get(st, ty(st, l)->a, depth + 1);
                if (in->tuple_storage || in->has_ref) {
                    info->tuple_storage = TUPLE_INDIRECT;
                } else if (in->shape != SH_FIXED && info->tuple_storage == TUPLE_INLINE) {
                    info->tuple_storage = TUPLE_DIRECT;
                }
                parts += in->shape != SH_FIXED ? 1 : in->tuple_parts;
                info->tuple_root |= in->has_root | in->tuple_root;
                info->has_link |= in->has_link;
                info->any_link |= in->any_link;
                info->has_handle |= in->has_handle;
                info->has_cap |= in->has_cap;
                info->has_chan |= in->has_chan;
                info->has_obj |= in->has_obj;
                info->has_mapping |= in->has_mapping;
                info->has_address |= in->has_address;
                info->has_open |= in->has_open;
            }
            info->tuple_parts = parts > STACKS_MAX ? STACKS_MAX + 1 : (uint8_t)parts;
            break;
        }
        case TY_OPT:
            in = tinfo_get(st, ty_->a, depth + 1);
            *info = *in;
            if (ty(st, ty_->a)->kind != TY_REF && ty(st, ty_->a)->kind != TY_LINK
                && ty(st, ty_->a)->kind != TY_VIEW)
            {
                info->align = in->align > 1 ? in->align : 1;
                info->size = layout_size(
                    st, t, roundup((uint64_t)in->size + info->align, info->align));
            }
            break;
        case TY_FIX:
            in = element_info(st, t, depth);
            *info = *in;
            info->size = layout_size(st, t, (uint64_t)in->size * ty_->b);
            if (in->shape >= SH_SIZED) {
                tinfo_error(
                    st,
                    E_STACKS,
                    "Stacks",
                    t,
                    in->shape == SH_GROW ? "has growable elements" : "has sized elements");
                info->shape = SH_FIXED;
                info->size = 0;
                info->align = 1;
            }
            break;
        case TY_BOUND:
            in = element_info(st, t, depth);
            *info = *in;
            if (in->shape != SH_FIXED) {
                tinfo_error(st, E_SCHEMA, "Schema", t, "has no inline size");
            }
            info->align = in->align > 8 ? in->align : 8;
            info->size = layout_size(st, t, roundup(8 + (uint64_t)in->size * ty_->b, info->align));
            info->shape = SH_FIXED;
            break;
        case TY_ARR:
        case TY_VEC:
            in = element_info(st, t, depth);
            info->has_ref = in->has_ref;
            info->has_root = in->has_root;
            info->tuple_root = in->tuple_root;
            info->has_cap = in->has_cap;
            info->has_chan = in->has_chan;
            info->has_handle = in->has_handle;
            info->has_obj = in->has_obj;
            info->has_mapping = in->has_mapping;
            info->has_address = in->has_address;
            info->has_open = in->has_open;
            info->has_slice = in->has_slice;
            info->tuple_storage = in->tuple_storage;
            info->any_link = in->any_link; /* links between its elements, or out of them */
            info->shape = ty_->kind == TY_VEC ? SH_GROW : SH_SIZED;
            if (in->shape >= SH_SIZED) {
                tinfo_error(
                    st,
                    E_STACKS,
                    "Stacks",
                    t,
                    in->shape == SH_GROW ? "has growable elements" : "has sized elements");
            }
            break;
        case TY_PACKED:
            in = tinfo_get(st, ty_->a, depth + 1);
            *info = *in;
            info->shape = in->shape == SH_GROW ? SH_GROW : SH_SIZED;
            info->size = 0;
            info->align = 0;
            break;
        case TY_REC:
        case TY_ENUM:
            if (ty_->b != 0) {
                /* a generic type's name before a variable, in a signature:
                 * no shape, as a variable has none; an instance has its own */
                tinfo_scalar(info, 0);
                info->align = 1;
                break;
            }
            tinfo_def(st, info, t, depth);
            break;
        default:
            tinfo_scalar(info, 0);
            info->align = 1;
            break;
    }
    if (ty_->kind != TY_TUPLE && ty_->kind != TY_OPT) {
        info->tuple_parts = 0;
    }
    if (ty_->kind != TY_TUPLE && info->tuple_storage) {
        info->tuple_storage = TUPLE_INDIRECT;
    }
    /* Only a fixed array inherits this property from its element. */
    if (ty_->kind != TY_REC && ty_->kind != TY_FIX)
        info->plain = type_is_numeric(type_scalar(st->ck, t));
    holder_shape(st, info, t);
    if (info->shape >= SH_SIZED) {
        info->size = 0;
        info->align = 0;
    }
}

/* Bounded by TINFO_DEPTH_MAX through definitions; a type that holds
 * itself without a link or buffer between has no layout and is reported. */
/* A type that holds a slice keeps its elements (lang.md 3, "Slices"):
 * behind it when its layout is fixed, a rec or an arr n T, which is so a
 * holder (SH_HELD) and lies on a data stack as a sized value does; in the
 * second part of its stack when it grows, a buffer, whose own elements
 * stay contiguous. An opt of a record keeps its present value the same
 * way. An enum, a packed, an arr T and a counted buffer of slices
 * wait for a program that needs one, and so does a rec that holds a
 * slice and a variable-size field, whose elements would have no fixed
 * place behind it. A ref of a slice is none: a slice is a borrow, passed
 * as itself. */
static void holder_shape(struct stacks* st, struct tinfo* info, uint32_t t) {
    const struct type* x = ty(st, t);
    if (x->kind == TY_REF && ty(st, x->a)->kind == TY_SLICE) {
        tinfo_error(
            st, E_SCHEMA, "Schema", t, "is a reference to a slice, which is passed as itself");
        return;
    }
    if (!info->has_slice || x->kind == TY_SLICE || x->kind == TY_VEC) {
        return;
    }
    if ((x->kind == TY_REC || x->kind == TY_FIX
         || (x->kind == TY_OPT && ty(st, x->a)->kind == TY_REC))
        && info->shape <= SH_HELD)
    {
        info->shape = SH_HELD;
        return;
    }
    tinfo_error(
        st,
        E_STACKS,
        "Stacks",
        t,
        x->kind == TY_REC
            ? "holds a slice and a variable-size field"
            : "cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer");
    info->has_slice = 0; /* said once, here */
}

struct tinfo* tinfo_get(struct stacks* st, uint32_t t, uint32_t depth) {
    struct tinfo* info = &st->tinfo[t];
    if (info->state == 2) {
        return info;
    }
    if (info->state == 1 || depth > TINFO_DEPTH_MAX) {
        if (info->state == 1) {
            tinfo_error(st, E_SCHEMA, "Schema", t, "contains itself");
        } else {
            check_error(st->ck, 4, "Limit", "types nest deeper than %u", TINFO_DEPTH_MAX);
        }
        info->state = 2;
        tinfo_scalar(info, 0);
        info->align = 1;
        return info;
    }
    info->state = 1;
    struct tinfo computed;
    memset(&computed, 0, sizeof computed);
    tinfo_compute(st, &computed, t, depth);
    computed.mapped = 0;
    computed.state = 2;
    *info = computed;
    return info;
}

int is_varsize(struct stacks* st, uint32_t t) {
    return tinfo_get(st, t, 0)->shape != SH_FIXED;
}

/* A copied sized result owns its bytes. A tuple, reference or value with
 * outside roots can still point at a data stack after its header is copied. */
int stack_result_type(struct stacks* st, uint32_t t, int copy) {
    const struct tinfo* info = tinfo_get(st, t, 0);
    return info->tuple_storage || type_is_reference(st->ck, t) || info->has_root
        || (!copy && info->shape != SH_FIXED);
}

int is_holder(struct stacks* st, uint32_t t) {
    const struct tinfo* info = tinfo_get(st, t, 0);
    return info->shape == SH_HELD || (ty(st, t)->kind == TY_VEC && info->has_slice);
}

int slice_message(struct stacks* st, uint32_t t) {
    return ty(st, t)->kind == TY_REC && tinfo_get(st, t, 0)->shape == SH_HELD;
}

int is_resized(struct stacks* st, uint32_t t) {
    return tinfo_get(st, t, 0)->shape >= SH_SIZED;
}

int has_ref(struct stacks* st, uint32_t t) {
    return tinfo_get(st, t, 0)->has_ref;
}

int has_root(struct stacks* st, uint32_t t) {
    return tinfo_get(st, t, 0)->has_root;
}

/* The same, a reference that a tuple carries too. */
int reaches_out(struct stacks* st, uint32_t t) {
    const struct tinfo* info = tinfo_get(st, t, 0);
    return info->has_root | info->tuple_root;
}

int has_link(struct stacks* st, uint32_t t) {
    return tinfo_get(st, t, 0)->has_link;
}

int has_any_link(struct stacks* st, uint32_t t) {
    return tinfo_get(st, t, 0)->any_link;
}

int has_handle(struct stacks* st, uint32_t t) {
    return t != TY_ERR && tinfo_get(st, t, 0)->has_handle;
}

/* ---- messages: flatness and descriptors ----------------------------------- */

/* What first_part looks for: a ref or view, which a message may not hold; a
 * handle, which a persistent root may not. */
enum part { PART_REF, PART_ADDRESS, PART_HANDLE };

static int has_part(struct stacks* st, uint32_t t, enum part what) {
    switch (what) {
        case PART_ADDRESS:
        case PART_REF:     return has_ref(st, t);
        case PART_HANDLE:  return has_handle(st, t);
    }
    return 0;
}

static int is_part(struct stacks* st, uint32_t t, enum part what) {
    uint8_t k = ty(st, t)->kind;
    switch (what) {
        case PART_ADDRESS: return k == TY_REF || k == TY_VIEW;
        case PART_REF:     return k == TY_REF || k == TY_VIEW || k == TY_SLICE;
        case PART_HANDLE:  return type_is_handle(st->ck, t);
    }
    return 0;
}

/* The first part of the kind among fields; 0 when there is none. */
static uint32_t first_part(struct stacks* st, uint32_t t, uint32_t depth, enum part what);

static uint32_t first_part_fields(
    struct stacks* st, uint32_t fields, uint32_t depth, enum part what) {
    for (uint32_t p = fields; p != 0; p = at(st, p)->next) {
        uint32_t r = first_part(st, field_type(st->ck, p), depth + 1, what);
        if (r != 0) {
            return r;
        }
    }
    return 0;
}

/* The first part of the kind inside t: a ref or view, for a message; a
 * handle or a link, for a persistent root; 0 when there is none. */
static uint32_t first_part(struct stacks* st, uint32_t t, uint32_t depth, enum part what) {
    const struct type* x = ty(st, t);
    if (depth > TINFO_DEPTH_MAX || !has_part(st, t, what)) {
        return 0;
    }
    if (is_part(st, t, what)) {
        return t;
    }
    switch (x->kind) {
        case TY_REC:
            return first_part_fields(
                st, at(st, at(st, st->ck->defs[x->a].node)->a)->a, depth, what);
        case TY_ENUM: {
            const struct node* body = at(st, at(st, st->ck->defs[x->a].node)->a);
            for (uint32_t v = body->a; v != 0; v = at(st, v)->next) {
                uint32_t r = first_part_fields(st, at(st, v)->a, depth, what);
                if (r != 0) {
                    return r;
                }
            }
            return 0;
        }
        default: return first_part(st, x->a, depth + 1, what);
    }
}

static uint32_t first_ref(struct stacks* st, uint32_t t, uint32_t depth) {
    return first_part(st, t, depth, PART_REF);
}

/* The capability offsets of t at base, into m. A capability counts only at
 * a fixed offset: in a rec, a counted arr, an opt cap, before any
 * variable-size field. Decision: one inside an enum, an arr without a
 * count, a buffer or a packed is
 * refused, since Bedrock reads the descriptor without reading the value. */
static int desc_walk(
    struct stacks* st, struct msg* m, uint32_t msgt, uint32_t t, uint32_t base, uint32_t depth) {
    const struct type*  x = ty(st, t);
    const struct tinfo* info = tinfo_get(st, t, 0);
    char                buf[TYPE_STR_MAX];
    if (!info->has_cap)
        return 1;
    if (depth > TINFO_DEPTH_MAX) {
        check_error(st->ck, 4, "Limit", "types nest deeper than %u", TINFO_DEPTH_MAX);
        return 0;
    }
    switch (x->kind) {
        case TY_CAP:
        case TY_PROGRAM:
        case TY_CELL:
        case TY_WCHAN:
        case TY_RCHAN:
            if (m->ncaps == CAPS_MAX) {
                check_error(st->ck, 4, "Limit", "more than %u capabilities in a message", CAPS_MAX);
                return 0;
            }
            m->rights |= x->kind == TY_CAP || x->kind == TY_CELL || x->kind == TY_PROGRAM;
            m->caps[m->ncaps++] = base;
            return 1;
        case TY_OPT:
            if (ty(st, x->a)->kind == TY_PROGRAM || ty(st, x->a)->kind == TY_CAP
                || ty(st, x->a)->kind == TY_CELL || ty(st, x->a)->kind == TY_WCHAN
                || ty(st, x->a)->kind == TY_RCHAN)
            {
                return desc_walk(st, m, msgt, x->a, base, depth + 1);
            }
            break;
        case TY_FIX: {
            const struct tinfo* ei = tinfo_get(st, x->a, 0);
            for (uint32_t i = 0; i < x->b; i++) {
                if (!desc_walk(st, m, msgt, x->a, base + i * ei->size, depth + 1))
                    return 0;
            }
            return 1;
        }
        case TY_REC: {
            const struct node* body = at(st, at(st, st->ck->defs[x->a].node)->a);
            uint32_t           off = 0;
            int                moving = 0;
            int                late = 0;
            for (uint32_t p = body->a; p != 0 && !late; p = at(st, p)->next) {
                uint32_t            ft = field_type(st->ck, p);
                const struct tinfo* fi = tinfo_get(st, ft, 0);
                late = fi->has_cap && moving;
                off = roundup(off, fi->align);
                if (!late && !desc_walk(st, m, msgt, ft, base + off, depth + 1))
                    return 0;
                off += fi->size;
                moving |= fi->shape >= SH_SIZED;
            }
            if (!late) {
                return 1;
            }
            break;
        }
        default: break;
    }
    check_error(
        st->ck,
        E_SCHEMA,
        "Schema",
        "a capability in %s has no fixed offset",
        type_str(st->ck, msgt, buf));
    return 0;
}

/* A message type, the T of a wchan T, an rchan T or of decode T: flat, and its
 * descriptor computed, once per type. */
void msg_check(struct stacks* st, uint32_t t) {
    if (t == TY_ERR || st->msg_seen[t]) {
        return;
    }
    const struct tinfo* info = tinfo_get(st, t, 0);
    if (info->has_obj || info->has_open) {
        check_error(
            st->ck,
            E_NOTFLAT,
            "NotFlat",
            "object ownership and open handles are local to their table");
        return;
    }
    st->msg_seen[t] = 1;
    uint32_t r = slice_message(st, t) ? first_part(st, t, 0, PART_ADDRESS) : first_ref(st, t, 0);
    if (r == t) {
        char x[TYPE_STR_MAX];
        check_error(st->ck, E_NOTFLAT, "NotFlat", "%s is a reference", type_str(st->ck, t, x));
        return;
    }
    if (r != 0) {
        char x[TYPE_STR_MAX];
        char y[TYPE_STR_MAX];
        check_error(
            st->ck,
            E_NOTFLAT,
            "NotFlat",
            "%s holds %s",
            type_str(st->ck, t, x),
            type_str(st->ck, r, y));
        return;
    }
    /* Leaf-first layout can cache a deeper type than first_part can
     * name. Its flags still cover the whole value. */
    if (info->has_address || (!slice_message(st, t) && info->has_ref)) {
        check_error(st->ck, E_NOTFLAT, "NotFlat", "message holds a reference");
        return;
    }
    if (st->msg_count == MSGS_MAX) {
        check_error(st->ck, 4, "Limit", "more than %u message types", MSGS_MAX);
        return;
    }
    struct msg* m = &st->msgs[st->msg_count++];
    memset(m, 0, sizeof *m);
    m->type = t;
    desc_walk(st, m, t, t, 0, 0);
}

/* A channel handle met anywhere, a wchan T or an rchan T, or the pair channel T
 * gives: its element is a message type, of any size (lang.md 4, "Channels
 * are Go's": a variable-size value is copied into the receiver's binding or
 * a byte queue, since A6b gave every coroutine stacks of its own). */
void handle_check(struct stacks* st, uint32_t t) {
    if (t == TY_ERR) {
        return;
    }
    if (ty(st, t)->kind == TY_TUPLE) {
        for (uint32_t l = ty(st, t)->a; l != 0; l = ty(st, l)->b) {
            handle_check(st, ty(st, l)->a);
        }
        return;
    }
    if (ty(st, t)->kind == TY_WCHAN || ty(st, t)->kind == TY_RCHAN) {
        msg_check(st, ty(st, t)->a);
    }
}

/* ---- definitions --------------------------------------------------------------- */

/* A persistent root (lang.md 3, "Persistent roots"): its type holds no ref or
 * view, since links are the only references inside persistent data, so the
 * rule that a value stored there holds no volatile-rooted ref is the link
 * rule; no handle, since a capability is this cell's and this run's; and
 * has a zero value, which is what the root holds before anything was
 * committed. A fixed-size root is an entry of the instance's table, static
 * data as a fixed-size global is, and its value fits an entry. It may hold
 * links: their targets are parts of the root's own value, which a copy
 * keeps, and an entry, read on its bytes' word, which may be another
 * Garden's, is checked as decode checks a message (lang/cmsg.c), each link
 * landing on a value of its type. Any other root is an object of its own
 * (lang/croot.c), whose region is a run of the space slots in the high
 * half and no data stack: at most ROOT_OBJECTS_MAX of them. */
static void persist_check(struct stacks* st, uint32_t d) {
    struct checker* ck = st->ck;
    uint32_t        t = ck->defs[d].type;
    char            x[TYPE_STR_MAX];
    char            y[TYPE_STR_MAX];
    uint32_t        r = first_part(st, t, 0, PART_ADDRESS);
    int             handle = r == 0;
    if (r == 0) {
        r = first_part(st, t, 0, PART_HANDLE);
    }
    if (r == t) {
        check_error(
            ck,
            E_NOTFLAT,
            "NotFlat",
            "%s is a %s",
            type_str(ck, t, x),
            handle ? "handle" : "reference");
        return;
    }
    if (r != 0) {
        check_error(
            ck, E_NOTFLAT, "NotFlat", "%s holds %s", type_str(ck, t, x), type_str(ck, r, y));
        return;
    }
    if (!type_has_zero(ck, t)) {
        check_error(ck, E_PERSIST, "Persist", "%s has no zero value", type_str(ck, t, x));
        return;
    }
    uint8_t  schema[SCHEMA_BYTES_MAX];
    uint32_t schema_len = shape_write(ck, t, schema);
    uint32_t refused = schema_len == 0 ? shape_refused_tag(ck, t, schema) : 0;
    if (refused != 0) {
        check_error(
            ck,
            E_PERSIST,
            "Persist",
            "%s has a %s tag, and a persistent root holds an enum#u32 or an ordinary enum",
            type_str(ck, refused, x),
            type_str(ck, type_enum_tag(ck, refused), y));
        return;
    }
    if (schema_len == 0) {
        check_error(
            ck,
            E_PERSIST,
            "Persist",
            "%s has a schema past %u bytes or %u levels",
            type_str(ck, t, x),
            SCHEMA_BYTES_MAX,
            SCHEMA_DEPTH_MAX);
        return;
    }
    if (is_resized(st, t)) {
        if (++st->objects > ROOT_OBJECTS_MAX) {
            check_error(
                ck,
                E_PERSIST,
                "Persist",
                "%s is not fixed-size, and a program keeps at most %u such roots",
                type_str(ck, t, x),
                ROOT_OBJECTS_MAX);
        }
        return;
    }
    if (tinfo_get(st, t, 0)->has_slice)
        st->global_stack[d] = st->globals++;
    uint32_t size = tinfo_get(st, t, 0)->size;
    uint32_t room = ROOT_VALUE_MAX - (schema_len + 7) / 8 * 8;
    if (size > room) {
        check_error(
            ck,
            E_PERSIST,
            "Persist",
            "%s is %u bytes, more than an entry holds beside its schema, %u",
            type_str(ck, t, x),
            size,
            room);
    }
}

/* Every type's shape, reported at its definition; wchan and rchan fields carry
 * message types; a persistent root is checked (persist_check); a variable-size
 * global is a stack. Decision: a fixed-size global is static data and takes
 * no stack. */
static void walk_defs(struct stacks* st) {
    struct checker* ck = st->ck;
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t          d = ck->prog[i];
        const struct def* def = &ck->defs[d];
        st->global_stack[d] = NO_STACK;
        if (def->state != DS_DONE) {
            continue; /* a declaration the checker left */
        }
        ck->def = d;
        ck->stmt = 0;
        switch (def->kind) {
            case D_TYPE: {
                if (def->nvars != 0) {
                    break; /* a generic type has no shape: its instances have theirs */
                }
                if (def_inst_of(ck, d) != 0 && def->inst.site != 0) {
                    /* an instance's shape is said where it was first
                     * named, since the generic type is right for others */
                    ck->def = def->inst.site;
                    ck->stmt = def->inst.stmt;
                }
                uint32_t t = type_of_def(ck, d);
                tinfo_get(st, t, 0);
                if (type_def_named(ck, d)) {
                    /* Decision: a named type's shape is said here, as a
                     * rec's is; the message types in it are said where a
                     * value of it is, as they are for its structure written
                     * there, so that the table of messages, and the C, is
                     * the structure's. */
                    break;
                }
                const struct node* body = at(st, at(st, def->node)->a);
                for (uint32_t v = body->a; v != 0; v = at(st, v)->next) {
                    uint32_t fields = body->kind == N_REC ? v : at(st, v)->a;
                    for (uint32_t p = fields; p != 0; p = at(st, p)->next) {
                        handle_check(st, field_type(ck, p));
                    }
                    if (body->kind == N_REC) {
                        break;
                    }
                }
                break;
            }
            case D_GLOBAL:
                if (def->type != TY_ERR) {
                    handle_check(st, def->type);
                    if (is_varsize(st, def->type)) {
                        st->global_stack[d] = st->globals++;
                    }
                }
                break;
            case D_PERSIST:
                if (def->type != TY_ERR) {
                    persist_check(st, d);
                }
                break;
            default: break;
        }
    }
    ck->def = 0;
}

/* No two roots of the program are kept under one key (lang.md 3, "Its name"),
 * and a key fits the table's: the roots by their keys' hash in an
 * open-addressed table, half full at most since a program has at most
 * DEFS_MAX definitions, each probe comparing the two keys. The error is
 * said at the later root and names both. */
static void persist_keys(struct stacks* st) {
    struct checker* ck = st->ck;
    uint32_t        taken = 0;
    char            key[DEF_STR_MAX];
    char            other[DEF_STR_MAX];
    char            name[DEF_STR_MAX];
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (ck->defs[d].kind != D_PERSIST || ck->defs[d].state != DS_DONE) {
            continue;
        }
        ck->def = d;
        ck->stmt = 0;
        size_t len = strlen(root_key(ck, d, key));
        if (len > ROOT_KEY_MAX) {
            check_error(
                ck,
                E_PERSIST,
                "Persist",
                "its key, %s, is %u bytes, more than a key holds, %u",
                key,
                (uint32_t)len,
                (uint32_t)ROOT_KEY_MAX);
            continue;
        }
        uint32_t h = 2166136261u;
        for (size_t c = 0; c < len; c++) {
            h = (h ^ (uint8_t)key[c]) * 16777619u;
        }
        for (uint32_t probe = 0; probe < ROOT_SLOTS; probe++) { /* Bound: the table is not full */
            uint32_t* slot = &st->root_slot[(h + probe) & (ROOT_SLOTS - 1)];
            if (*slot == 0) {
                *slot = d;
                st->root_taken[taken++] = (h + probe) & (ROOT_SLOTS - 1);
                break;
            }
            uint32_t ns = ck->u->nodes[ck->defs[d].node].b;
            uint32_t prev = ck->u->nodes[ck->defs[*slot].node].b;
            if ((ns == prev || (ns && prev && tok_eq(ck, ns, prev)))
                && strcmp(root_key(ck, *slot, other), key) == 0)
            {
                check_error(
                    ck,
                    E_PERSIST,
                    "Persist",
                    "%s and %s are both kept as %s",
                    def_str(ck, *slot, other),
                    def_str(ck, d, name),
                    key);
                break;
            }
        }
    }
    for (uint32_t i = 0; i < taken; i++) {
        st->root_slot[st->root_taken[i]] = 0;
    }
    ck->def = 0;
}

/* ---- the graph ------------------------------------------------------------------- */

/* The graph nodes in post-order: every callee before its callers, so a
 * callee's result roots are known when a call is walked, and the reverse
 * is a topological order for the bases. An explicit stack, as the cycle
 * search of lang/check.c. */
static void graph_order(struct stacks* st) {
    struct checker* ck = st->ck;
    uint32_t*       stack = st->gstack;
    uint32_t*       via = ck->work; /* drained after check: free */
    st->order_count = 0;
    for (uint32_t root = 1; root < ck->gnode_count; root++) {
        if (st->ginfo[root].state != 0) {
            continue;
        }
        uint32_t top = 0;
        stack[0] = root;
        via[0] = ck->gnodes[root].edges;
        st->ginfo[root].state = 1;
        /* Bound: every turn advances one node's edge cursor or pops it. */
        while (top != UINT32_MAX) {
            uint32_t e = via[top];
            if (e == 0) {
                st->ginfo[stack[top]].state = 2;
                st->order[st->order_count++] = stack[top];
                top--;
                continue;
            }
            uint32_t to = ck->edges[e].to;
            via[top] = ck->edges[e].next;
            if (st->ginfo[to].state == 0) {
                top++;
                stack[top] = to;
                via[top] = ck->gnodes[to].edges;
                st->ginfo[to].state = 1;
            }
        }
    }
}

static void raise_base(struct ginfo* gi, uint32_t base) {
    if (gi->base < base)
        gi->base = base;
}

/* Which stacks each instance runs on: static, a coroutine's own, or both
 * when main's calls and a coroutine reach it. Every caller comes first.
 * What spawn cell starts has stacks of its own cell, where no main waits,
 * so only a coroutine that main's cell starts counts as a task. */
static void graph_marks(struct stacks* st) {
    struct checker* ck = st->ck;
    for (uint32_t i = st->order_count; i > 0; i--) {
        uint32_t      g = st->order[i - 1];
        struct ginfo* gi = &st->ginfo[g];
        /* A block runs where its callers do, and nowhere if never called. */
        if (!gi->dynamic && ck->gnodes[g].kind == G_FN)
            gi->fixed = 1;
        for (uint32_t e = ck->gnodes[g].edges; e != 0; e = ck->edges[e].next) {
            struct ginfo* to = &st->ginfo[ck->edges[e].to];
            if (gi->home)
                to->home = 1;
            if (ck->edges[e].go) {
                if (gi->home)
                    to->task = 1;
                continue;
            }
            int inlined = co_inlined(st->co, ck->edges[e].to);
            if (gi->dynamic && inlined)
                to->dynamic = 1;
            if (gi->task && inlined)
                to->task = 1;
            if (gi->fixed || !inlined)
                to->fixed = 1;
        }
    }
}

/* The end of the static stacks that can hold values across a wait: those
 * of main and of the suspending calls inlined into it. Only a suspending
 * instance calls one. Without a root there is no main to wait. */
static uint32_t held_stacks(struct stacks* st) {
    struct checker* ck = st->ck;
    uint32_t        held = st->globals;
    if (!ck->root)
        return held;
    for (uint32_t i = st->order_count; i > 0; i--) {
        uint32_t            g = st->order[i - 1];
        const struct ginfo* gi = &st->ginfo[g];
        if (!gi->fixed || !st->co->suspends[g])
            continue;
        uint32_t top = gi->base + gi->need;
        if (top > held)
            held = top;
        for (uint32_t e = ck->gnodes[g].edges; e != 0; e = ck->edges[e].next) {
            uint32_t to = ck->edges[e].to;
            if (!ck->edges[e].go && st->co->suspends[to])
                raise_base(&st->ginfo[to], top);
        }
    }
    return held;
}

/* Each callee's base is above everything its callers use at once; the
 * program's count is the highest static base plus need. A spawned root
 * and its inlined calls run on their own stacks (co.c root_needs).
 * Count those statically only if a static call also reaches them.
 *
 * The ordinary functions a coroutine calls still run on static stacks,
 * and can run whenever main waits, wherever in its calls that is. They
 * begin above everything main can hold then. Two of them never overlap in
 * time, since neither waits. */
static void graph_bases(struct stacks* st) {
    struct checker* ck = st->ck;
    /* The entry parameter is already live when initializers call into
     * the graph. Their calls have no edge from main to protect its stack. */
    uint32_t entry = 0;
    if (ck->root && ck->defs[ck->root].kind == D_FN) {
        uint32_t arg = program_arg(ck, ck->root);
        entry = arg != TY_ERR && is_varsize(st, arg);
    }
    for (uint32_t i = 1; i < ck->gnode_count; i++) {
        /* Only ordinary initializer calls run on these static stacks. */
        int main = ck->gnodes[i].kind == G_FN && ck->gnodes[i].def == ck->root;
        st->ginfo[i].dynamic = st->co->root[i];
        st->ginfo[i].home = main || ck->gnodes[i].init_call || ck->gnodes[i].init_coro;
        st->ginfo[i].task = ck->gnodes[i].init_coro;
        st->ginfo[i].fixed = ck->gnodes[i].init_call || (main && !st->co->root[i]);
        if (main && st->co->root[i])
            entry = 0; /* even the first invocation has its own stacks */
    }
    graph_marks(st);
    for (uint32_t i = 1; i < ck->gnode_count; i++) {
        st->ginfo[i].base = st->globals + (ck->gnodes[i].init ? entry : 0);
    }
    uint32_t held_end = held_stacks(st);
    st->count = st->globals;
    st->count_at = 0;
    for (uint32_t i = st->order_count; i > 0; i--) {
        uint32_t      g = st->order[i - 1];
        struct ginfo* gi = &st->ginfo[g];
        if (gi->task && !gi->fixed)
            raise_base(gi, held_end);
        int      dynamic = gi->dynamic && !gi->fixed;
        uint32_t top = gi->base + (dynamic ? 0 : gi->need);
        for (uint32_t e = ck->gnodes[g].edges; e != 0; e = ck->edges[e].next) {
            struct ginfo* to = &st->ginfo[ck->edges[e].to];
            int           inlined = ck->edges[e].go || co_inlined(st->co, ck->edges[e].to);
            /* What starts or runs on a coroutine's stacks leaves the bases
             * that the same function has under main alone. */
            if (inlined && to->fixed && (ck->edges[e].go || dynamic))
                continue;
            raise_base(to, top);
            if (gi->task && !inlined)
                raise_base(to, held_end);
        }
        if (top > st->count) {
            st->count = top;
            st->count_at = g;
        }
    }
    if (st->count > STACKS_MAX) {
        uint32_t g = st->count_at;
        ck->def = ck->gnodes[g].kind == G_FN ? ck->gnodes[g].def : st->ginfo[g].bdef;
        ck->stmt = 0;
        check_error(ck, E_STACKS, "Stacks", "%u stacks, the limit is %u", st->count, STACKS_MAX);
        ck->def = 0;
    }
}

/* ---- the report -------------------------------------------------------------------- */

void report_name(struct stacks* st, struct out* out, uint32_t g) {
    struct checker*     ck = st->ck;
    const struct gnode* gn = &ck->gnodes[g];
    const struct ginfo* gi = &st->ginfo[g];
    char                buf[TYPE_STR_MAX];
    char                name[DEF_STR_MAX];
    if (gn->kind == G_BLOCK) {
        out_printf(out, "block %s:%u", def_str(ck, gi->bdef, name), gi->bstmt);
        if (gi->bord > 1) {
            out_printf(out, ".%u", gi->bord);
        }
        return;
    }
    const struct def* def = &ck->defs[gn->def];
    out_printf(out, "fn %s", def_str(ck, gn->def, name));
    for (uint32_t k = 0; k < def->nvars; k++) {
        out_printf(
            out,
            " %.*s=%s",
            tok_len(ck, def->vars[k]),
            tok_text(ck, def->vars[k]),
            type_str(ck, gn->bindings[k], buf));
    }
    for (uint32_t k = 0; k < gn->nblocks; k++) {
        const struct ginfo* bi = &st->ginfo[gn->blocks[k]];
        out_printf(out, " {%s:%u", def_str(ck, bi->bdef, name), bi->bstmt);
        if (bi->bord > 1) {
            out_printf(out, ".%u", bi->bord);
        }
        out_put(out, "}");
    }
}

/* One line per item: the count, each global on a stack, each
 * instance and block with its stacks and what is on them (lang.md 5).
 * Decision: an instance is named by its function, each type variable's
 * binding and the definition and statement each of its blocks is written
 * in; a block by that place; the items in the order the walk met them. */
static void report(struct stacks* st, struct out* out) {
    struct checker* ck = st->ck;
    out_printf(out, "stacks %u\n", st->count);
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (st->global_stack[d] != NO_STACK && !def_is_prelude(ck, d)) {
            char name[DEF_STR_MAX];
            out_printf(out, "global %s %u\n", def_str(ck, d, name), st->global_stack[d]);
        }
    }
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        const struct ginfo* gi = &st->ginfo[g];
        if (!gi->walked) {
            continue; /* a declaration, or a block never walked */
        }
        /* the prelude's are the same in every program */
        if (def_is_prelude(ck, ck->gnodes[g].kind == G_FN ? ck->gnodes[g].def : gi->bdef)) {
            continue;
        }
        report_name(st, out, g);
        if (gi->need == 0) {
            out_put(out, " none\n");
            continue;
        }
        out_printf(out, " %u..%u", gi->base, gi->base + gi->need - 1);
        for (uint32_t i = gi->items; i != 0; i = st->items[i].next) {
            const struct item* it = &st->items[i];
            uint64_t           slots = it->parts;
            if (it->stack != NO_STACK) {
                slots |= 1ull << it->stack;
            }
            while (slots) {
                uint32_t k = gi->base + (uint32_t)__builtin_ctzll(slots);
                slots &= slots - 1;
                if (it->tok) {
                    out_printf(out, " %.*s=%u", tok_len(ck, it->tok), tok_text(ck, it->tok), k);
                } else {
                    out_printf(out, " tmp=%u", k);
                }
            }
        }
        out_char(out, '\n');
    }
}

/* ---- the driver -------------------------------------------------------------------- */

/* The globals and persistent roots that can shrink, each its bit of a
 * summary (struct stacks, shrinkable), in the program's order. */
static void shrinkables(struct stacks* st) {
    struct checker* ck = st->ck;
    uint32_t        count = 0;
    memset(st->shrinkable, 0, sizeof(uint8_t) * ck->def_count);
    /* and of the definitions the checker made, which are the program's too
     * (lang/check.c type_instance): no global, so none shrinks */
    memset(st->shrinkable + ck->made_first, 0, sizeof(uint8_t) * (DEFS_MAX - ck->made_first));
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t          d = ck->prog[i];
        const struct def* def = &ck->defs[d];
        if ((def->kind != D_GLOBAL && def->kind != D_PERSIST) || def->state != DS_DONE
            || def->type == TY_ERR)
        {
            continue;
        }
        if (is_varsize(st, def->type) || tinfo_get(st, def->type, 0)->has_mapping) {
            st->shrinkable[d] = (uint8_t)(count < 64 ? count + 1 : 64);
            count++;
        }
    }
}

uint32_t stacks(struct stacks* st, struct checker* ck, const struct co* co, struct out* out) {
    uint32_t errors = ck->errors;
    st->ck = ck;
    st->co = co;
    memset(&st->placement, 0, sizeof st->placement);
    st->stored_tuple = 0;
    st->tuple_part = 0;
    memset(st->tinfo, 0, sizeof(struct tinfo) * ck->type_count);
    memset(st->ginfo, 0, sizeof(struct ginfo) * ck->gnode_count);
    memset(st->msg_seen, 0, sizeof(uint8_t) * ck->type_count);
    /* A reused compiler arena can hold marks for a different syntax tree. */
    size_t node_bytes = (ck->u->node_count + 7u) / 8u;
    memset(st->take, 0, node_bytes);
    memset(st->lend, 0, node_bytes);
    st->bind_stack = NO_STACK; /* lang/roots.c walk_let */
    st->pre_node = 0;
    st->item_count = 1; /* index 0 ends a list */
    st->hold_count = 1;
    st->msg_count = 0;
    st->shrink_count = 0;
    st->globals = 0;
    st->objects = 0;
    walk_defs(st);
    persist_keys(st);
    graph_order(st);
    shrinkables(st);
    for (uint32_t i = 0; i < st->order_count; i++) {
        uint32_t g = st->order[i];
        if (ck->gnodes[g].kind == G_FN) {
            walk_instance(st, g);
        }
    }
    /* after every instance, whose summaries a call in one reads */
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (ck->defs[d].kind == D_GLOBAL && ck->defs[d].state == DS_DONE) {
            walk_global(st, d);
        }
    }
    /* The entry argument arrives from another cell. Handles sent over it
     * need Bedrock placement too, just as for an argument of spawn cell. */
    if (ck->root && ck->defs[ck->root].kind == D_FN) {
        uint32_t param = ck->u->nodes[ck->defs[ck->root].node].a;
        if (param)
            place_export(st, param);
    }
    place_finish(st);
    graph_bases(st);
    if (ck->errors == errors && out != NULL) {
        report(st, out);
    }
    return ck->errors - errors;
}
