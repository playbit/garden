/* lang/cmsg.c: messages and bytes as C (docs/lang.md 2 "The ABI, generated",
 * 3 "Messages are flat"; docs/lang_plan.md A6c). A value is its own
 * serialized form (lang.md 1), so the forms here move values between a
 * program and bytes it shares with another party: the payload of a message
 * on a Channel of Bedrock, or a Memory object mapped by capability.
 *
 *  - endpoint T: the cell's boot channel typed, as a wchan T and an rchan T
 *    of one record of the generated runtime (lang/crtbedrock.c g_boot_open). T is
 *    a message type that crosses cells: a flat value, including a record
 *    with a slice tail, its handles at the descriptor's offsets, or an arr
 *    of fixed-size elements with no
 *    handle. Decision: an arr crosses as its elements alone, its length the
 *    message's size, since Bedrock carries the size and a C peer's payload has
 *    no length word: a C peer's message is an arr byte, and a glang peer's
 *    a rec or enum (lang.md 2, "Two programs").
 *  - The message table: per message type its size, or its element's size
 *    for an arr, and its descriptor, the handles in it (lang.md 3,
 *    "Messages are flat"): where each lies, what it is and, for a channel's
 *    handle, the message type of that channel. The runtime moves a
 *    message's capabilities by it, out and in (lang/crtbedrock.c). Decision:
 *    the offsets are the C compiler's (__builtin_offsetof on the emitted
 *    types), so that the table cannot disagree with the layout.
 *  - decode T bytes: the bytes verified before they are a value (lang.md 3):
 *    the size, every tag, every length, every link, by a function generated
 *    per type, which the runtime also runs on every message a recv takes
 *    (g_msg_ok, through the type's tag), each on a copy no other cell
 *    writes. A malformed one is None and counted. T has a fixed layout,
 *    optionally followed by its live slice elements, and holds no handle.
 *  - A link in checked bytes lands where the value the check began at, its
 *    root (the message, or for an arr the element the link lands in), has
 *    a value of the link's type that the check reads as one, and will have
 *    while the value lives: never a byte inside a part, inside an enum's
 *    variant, past a counted buffer's length. Decision: the root's layout is walked
 *    in C, by a function per container and target type (g_at), with
 *    __builtin_offsetof and sizeof, as the descriptor's offsets are, and
 *    the check of a type that holds a link is emitted once per root
 *    (g_okr), since only the root says where a link may land; a type that
 *    holds none has one check for every root (g_ok). Decision: g_at and
 *    g_okr are named by the type ids of the target and the root, which no
 *    two types share, where names could not be told apart: a rec may be
 *    named Item_in_X.
 *  - A value that holds a link is checked the same where it leaves the
 *    cell, by send, a select's send case, spawn, encode and store
 *    (out_check), which end the cell where its reader's check would
 *    refuse it.
 *  - encode v: a flat value's bytes as an arr byte, the inverse of decode,
 *    which is how a program sends a C struct on a channel of bytes.
 *  - sendraw ch bytes gift: MSG_SEND of a view with a READ clone of the
 *    gift, a Memory capability, as its one handle, since a clone never has
 *    WRITE (docs/mailbox.md 5); or with a channel's sending handle, moved
 *    as a typed message moves one, which is how a message of a C peer's
 *    protocol brings the place its answer goes to.
 *  - store bytes off v and load T bytes off: typed access into bytes at a
 *    checked offset, for a protocol over a mapped object (the scene ring,
 *    cell/scene.h). Decision: a store is a release, a dmb ish before the
 *    copy, so that a reader who sees the stored value sees every write
 *    before it; a load is one copy of a number, since a record read from
 *    bytes is decoded.
 *  - std.atomic.load, store, add, swap and cas (src/std/atomic.g): an
 *    integer in bytes that another cell shares, read or written in one
 *    sequentially consistent step at an offset checked for bounds, and at
 *    an address, the view's start plus the offset, checked for alignment
 *    to its size, which the processor requires (Decision: one
 *    order, Go's, since a program that needs a weaker one has not been
 *    written); std.atomic.fence orders the accesses around it the same
 *    way.
 *  - sha256 bytes: the content address (lib/sha256.c), which names a
 *    resource (docs/m4.md 3).
 *
 * Decisions where the plan leaves a choice open are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"

static const struct node* at(const struct emitter* em, uint32_t n) {
    return &em->ck->u->nodes[n];
}

static const struct type* ty(const struct emitter* em, uint32_t t) {
    return &em->ck->types[t];
}

static uint32_t ntype(const struct emitter* em, uint32_t n) {
    return em->ck->ntype[n];
}

/* ---- message types ---------------------------------------------------------- */

uint32_t msg_tag(struct emitter* em, uint32_t t) {
    struct stacks* st = em->st;
    if (t == TY_ERR) {
        return 0;
    }
    for (uint32_t i = 0; i < st->msg_count; i++) {
        if (st->msgs[i].type == t) {
            return i + 1;
        }
    }
    msg_check(st, t); /* every channel's type was checked: a type met here first is a bug */
    return st->msg_count != 0 && st->msgs[st->msg_count - 1].type == t ? st->msg_count : 0;
}

/* Why a value of t, a message, does not cross cells, with the type inside it
 * that says so in *bad: 0 it crosses; 3 *bad stays in its cell, a task,
 * whose coroutine is this cell's, or a capability whose kind the type does
 * not say; 4 *bad is a variable-size message, whose bytes have no check
 * yet. A channel's handle crosses when its values do, since the channel
 * follows it (lang/crtbedrock.c). Kept per type in em->cross (1 while it is
 * being computed: a type that carries a channel of itself crosses if the
 * rest of it does), except an answer that leaned on a type still open,
 * which is asked again, so that what is reported does not turn on which
 * type of a cycle was met first. */
static uint8_t cross_why(struct emitter* em, uint32_t t, uint32_t* bad);

static uint8_t cross_fields(struct emitter* em, uint32_t fields, uint32_t* bad) {
    for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
        uint8_t why = cross_why(em, field_type(em->ck, p), bad);
        if (why != 0) {
            return why;
        }
    }
    return 0;
}

/* The same for a part of a fixed-size message: its handles. */
static uint8_t cross_part(struct emitter* em, uint32_t t, uint32_t* bad) {
    const struct type* x = ty(em, t);
    if (!has_handle(em->st, t)) {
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
        case TY_CELL:  return 0;
        case TY_WCHAN:
        case TY_RCHAN: return cross_why(em, x->a, bad);
        case TY_REC:   return cross_fields(em, at(em, at(em, em->ck->defs[x->a].node)->a)->a, bad);
        case TY_ENUM:  {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                uint8_t why = cross_fields(em, at(em, v)->a, bad);
                if (why != 0) {
                    return why;
                }
            }
            return 0;
        }
        case TY_TUPLE:
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b) {
                uint8_t why = cross_why(em, ty(em, l)->a, bad);
                if (why != 0) {
                    return why;
                }
            }
            return 0;
        default: return cross_why(em, x->a, bad);
    }
}

static uint8_t cross_why(struct emitter* em, uint32_t t, uint32_t* bad) {
    const struct type* x = ty(em, t);
    if (t == TY_ERR || em->cross[t] == 2) {
        return 0;
    }
    if (em->cross[t] == 1) {
        em->cross_open = 1; /* the answer for whoever asked depends on t's, still open */
        return 0;
    }
    if (em->cross[t] != 0) {
        *bad = em->cross_bad[t];
        return em->cross[t];
    }
    em->cross[t] = 1;
    em->cross_depth++;
    uint8_t why = 0;
    if (x->kind == TY_ARR && !varsize(em, x->a) && !has_handle(em->st, x->a)) {
        why = 0; /* its elements alone are the message */
    } else if (is_resized(em->st, t)) {
        *bad = t;
        why = 4;
    } else {
        why = cross_part(em, t, bad);
    }
    em->cross_depth--;
    if (why == 0 && em->cross_open && em->cross_depth != 0) {
        em->cross[t] = 0; /* it crosses if a type still open does: not kept */
    } else {
        em->cross[t] = why != 0 ? why : 2;
        em->cross_bad[t] = why != 0 ? *bad : 0;
    }
    if (em->cross_depth == 0) {
        em->cross_open = 0;
    }
    return why;
}

int msg_bedrock_ok(struct emitter* em, uint32_t t, char* elem, int report) {
    const struct type* x = ty(em, t);
    char               cb[CX_MAX];
    char               buf[TYPE_STR_MAX];
    char               sb[TYPE_STR_MAX];
    uint32_t           bad = 0;
    elem[0] = 0;
    if (t == TY_ERR) {
        return 0;
    }
    uint8_t why = cross_why(em, t, &bad);
    if (why == 3 && report && bad == t) {
        refuse(em, E_SCHEMA, "Schema", "%s stays in its cell", type_str(em->ck, t, buf));
    } else if (why == 3 && report) {
        refuse(
            em,
            E_SCHEMA,
            "Schema",
            "%s holds %s, which stays in its cell",
            type_str(em->ck, t, buf),
            type_str(em->ck, bad, sb));
    } else if (why == 4 && report) {
        refuse(
            em,
            E_ACTOR,
            "Actor",
            "a variable-size message across cells, %s",
            type_str(em->ck, bad, buf));
    }
    if (why != 0) {
        return 0;
    }
    if (x->kind == TY_ARR) {
        snprintf(elem, CX_MAX, "(int64_t)sizeof(%s)", ctype(em, x->a, cb));
    }
    return 1;
}

/* Whether a value of t has anything to verify beyond its size: a tag,
 * length, slice or link anywhere in it. Bounded by the type depth. */
static int needs_ok(struct emitter* em, uint32_t t, uint32_t depth) {
    const struct type* x = ty(em, t);
    if (depth > TINFO_DEPTH_MAX) {
        return 0;
    }
    switch (x->kind) {
        case TY_SLICE:
        case TY_BOOL:
        case TY_ENUM:
        case TY_LINK:
        case TY_BOUND: return 1;
        case TY_OPT:   return ty(em, x->a)->kind == TY_LINK || !type_is_reference(em->ck, x->a);
        case TY_FIX:   return needs_ok(em, x->a, depth + 1);
        case TY_REC:   {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
                if (needs_ok(em, field_type(em->ck, p), depth + 1)) {
                    return 1;
                }
            }
            return 0;
        }
        default: return 0;
    }
}

/* Whether a value of c is a value of u or holds one that a link may land
 * on: in a field of a rec, an element of a counted arr or buffer, the value of an
 * opt, each always a value of its type while the value is. Decision: not
 * in a field of an enum's variant, whose bytes are another variant's
 * fields once the tag changes, so that a link there would be read as
 * another type; the language makes none, since an arm binds a copy. An
 * enum value itself is a target like any other. Bounded by the type
 * depth. */
static int holds(struct emitter* em, uint32_t c, uint32_t u, uint32_t depth) {
    const struct type* x = ty(em, c);
    if (c == u) {
        return 1;
    }
    if (depth > TINFO_DEPTH_MAX) {
        return 0;
    }
    switch (x->kind) {
        case TY_OPT:
            return ty(em, x->a)->kind != TY_LINK && !type_is_reference(em->ck, x->a)
                && holds(em, x->a, u, depth + 1);
        case TY_FIX:
        case TY_BOUND: return holds(em, x->a, u, depth + 1);
        case TY_REC:   {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
                if (holds(em, field_type(em->ck, p), u, depth + 1)) {
                    return 1;
                }
            }
            return 0;
        }
        default: return 0;
    }
}

/* g_at<u>_<tname c>, u the target's type id. */
static const char* at_name(struct emitter* em, uint32_t c, uint32_t u, char* buf) {
    char cn[CX_MAX];
    snprintf(buf, CX_MAX, "g_at%u_%s", u, tname(em, c, cn));
    return buf;
}

/* Whether the g_at function of c and u was emitted; if not, it is
 * counted as emitted now. A full table is a refusal. */
static int at_seen(struct emitter* em, uint32_t c, uint32_t u) {
    for (uint32_t i = 0; i < em->at_count; i++) {
        if (em->ats[i][0] == c && em->ats[i][1] == u) {
            return 1;
        }
    }
    if (em->at_count == ATFNS_MAX) {
        refuse(em, 4, "Limit", "more than %u pairs of a type and a link's target", ATFNS_MAX);
        return 1;
    }
    em->ats[em->at_count][0] = c;
    em->ats[em->at_count][1] = u;
    em->at_count++;
    return 0;
}

/* The return of a function that looks for a value of u in a part of type
 * pt at the byte expression p_, a_ bytes into it: one begins there when
 * the part is a u and a_ is 0, else where the part's g_at finds one. */
static void at_part(
    struct emitter* em,
    struct ebuf*    b,
    const char*     indent,
    uint32_t        pt,
    uint32_t        u,
    const char*     p_,
    const char*     a_) {
    char fn[CX_MAX];
    if (pt == u) {
        ebuf_printf(b, "%sreturn %s == 0;\n", indent, a_);
        return;
    }
    ebuf_printf(b, "%sreturn %s(%s, %s);\n", indent, at_name(em, pt, u, fn), p_, a_);
}

/* The fields of a rec, ct its C type, that hold a u: for each, the part
 * that covers a when it is that field. */
static void at_fields(
    struct emitter* em, struct ebuf* b, const char* ct, uint32_t fields, uint32_t u) {
    char fn[40];
    char cb[CX_MAX];
    for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
        uint32_t ft = field_type(em->ck, p);
        if (!holds(em, ft, u, 0)) {
            continue;
        }
        ebuf_printf(
            b,
            "    o = (int64_t)__builtin_offsetof(%s, f_%s);\n"
            "    if (a >= o && a < o + (int64_t)sizeof(%s)) {\n",
            ct,
            tok_cstr(em, at(em, p)->tok, fn),
            ctype(em, ft, cb));
        at_part(em, b, "        ", ft, u, "p + o", "a - o");
        ebuf_printf(b, "    }\n");
    }
}

/* The body of the g_at function of c and u: the part of c that covers a,
 * when that part is live, and in it a u. */
static void at_body(struct emitter* em, struct ebuf* b, uint32_t c, uint32_t u) {
    const struct type* x = ty(em, c);
    char               ct[CX_MAX];
    char               eb[CX_MAX];
    char               p_[CX_MAX];
    char               a_[CX_MAX];
    ctype(em, c, ct);
    switch (x->kind) {
        case TY_REC:
            ebuf_printf(b, "    int64_t o;\n");
            at_fields(em, b, ct, at(em, at(em, em->ck->defs[x->a].node)->a)->a, u);
            ebuf_printf(b, "    return 0;\n");
            return;
        case TY_OPT:
            ebuf_printf(
                b,
                "    int64_t o = (int64_t)__builtin_offsetof(%s, v);\n"
                "    if (p[0] != 1 || a < o || a >= o + (int64_t)sizeof(%s)) {\n"
                "        return 0;\n"
                "    }\n",
                ct,
                ctype(em, x->a, eb));
            at_part(em, b, "    ", x->a, u, "p + o", "a - o");
            return;
        case TY_FIX:
            ctype(em, x->a, eb);
            ebuf_printf(
                b,
                "    int64_t i = a / (int64_t)sizeof(%s);\n"
                "    if (i >= %u) {\n"
                "        return 0;\n"
                "    }\n",
                eb,
                x->b);
            snprintf(p_, sizeof p_, "p + i * (int64_t)sizeof(%s)", eb);
            snprintf(a_, sizeof a_, "a - i * (int64_t)sizeof(%s)", eb);
            at_part(em, b, "    ", x->a, u, p_, a_);
            return;
        case TY_BOUND:
            ctype(em, x->a, eb);
            ebuf_printf(
                b,
                "    int64_t len;\n"
                "    memcpy(&len, p, 8);\n"
                "    int64_t o = (int64_t)__builtin_offsetof(%s, b);\n"
                "    if (a < o) {\n"
                "        return 0;\n"
                "    }\n"
                "    int64_t i = (a - o) / (int64_t)sizeof(%s);\n"
                "    if (i >= len || i >= %u) {\n"
                "        return 0;\n"
                "    }\n",
                ct,
                eb,
                x->b);
            snprintf(p_, sizeof p_, "p + o + i * (int64_t)sizeof(%s)", eb);
            snprintf(a_, sizeof a_, "a - o - i * (int64_t)sizeof(%s)", eb);
            at_part(em, b, "    ", x->a, u, p_, a_);
            return;
        default: ebuf_printf(b, "    return 0;\n"); return;
    }
}

/* g_at<u>_<c>(p, a): whether a value of u that the check reads as one
 * begins a bytes into the value of c at p, c not a u and 0 <= a < sizeof
 * c: in the part that covers a, if that part is live (an opt's value when
 * it has one, an element of a counted buffer below its length), down to a part
 * that is a u and begins at a. The offsets and sizes are C's, as the
 * descriptor's are. Emitted once per pair into the declarations, after the
 * functions of the parts it descends into. */
static const char* at_fn(struct emitter* em, uint32_t c, uint32_t u, char* buf) {
    const struct type* x = ty(em, c);
    char               inner[CX_MAX];
    at_name(em, c, u, buf);
    if (at_seen(em, c, u)) {
        return buf;
    }
    /* the inner functions first */
    switch (x->kind) {
        case TY_REC: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
                uint32_t ft = field_type(em->ck, p);
                if (ft != u && holds(em, ft, u, 0)) {
                    at_fn(em, ft, u, inner);
                }
            }
            break;
        }
        case TY_OPT:
        case TY_FIX:
        case TY_BOUND:
            if (x->a != u) {
                at_fn(em, x->a, u, inner);
            }
            break;
        default: break;
    }
    struct ebuf* b = &em->decls;
    char         us[TYPE_STR_MAX];
    char         cs[TYPE_STR_MAX];
    ebuf_printf(
        b,
        "/* where a value of %s begins in one of %s */\n"
        "static int %s(const uint8_t* p, int64_t a) {\n"
        "    (void)p;\n",
        type_str(em->ck, u, us),
        type_str(em->ck, c, cs),
        buf);
    at_body(em, b, c, u);
    ebuf_printf(b, "}\n");
    return buf;
}

/* The g_at function a link to u needs under root: the root's own, or for
 * an arr its element's, unless that is a u or holds none. */
static void at_root_fn(struct emitter* em, uint32_t u, uint32_t root) {
    uint32_t rc = ty(em, root)->kind == TY_ARR ? ty(em, root)->a : root;
    char     fn[CX_MAX];
    if (rc != u && holds(em, rc, u, 0)) {
        at_fn(em, rc, u, fn);
    }
}

static const char* ok_fn(struct emitter* em, uint32_t t, uint32_t root, char* buf);

/* One field or element at the byte expression at, checked by its type's
 * function when it has one. */
static void ok_part(
    struct emitter* em,
    struct ebuf*    b,
    const char*     indent,
    uint32_t        t,
    const char*     at_,
    uint32_t        root) {
    char fn[CX_MAX];
    if (!needs_ok(em, t, 0)) {
        return;
    }
    ok_fn(em, t, root, fn);
    ebuf_printf(
        b,
        "%sif (!%s(%s, base, n%s)) {\n%s    return 0;\n%s}\n",
        indent,
        fn,
        at_,
        tinfo_get(em->st, t, 0)->has_slice ? ", tail" : "",
        indent,
        indent);
}

/* A link to u lands where root, the value the check began at, has a value
 * of u that the check reads as one: off is from the field's own address, 0
 * is None for an opt link and no value for a bare one, which has no None,
 * and a must lie inside the n bytes at base, where the root's layout has a
 * u begin at it (g_at), or for an arr root the layout of the element that
 * covers a. Whatever begins there was checked as a u, its links too, and
 * is aligned for a u wherever the root's copy is aligned for the root. */
static void ok_link(struct emitter* em, struct ebuf* b, uint32_t u, uint32_t root, int opt) {
    const struct type* r = ty(em, root);
    uint32_t           rc = r->kind == TY_ARR ? r->a : root;
    char               cb[CX_MAX];
    char               p_[CX_MAX];
    char               a_[CX_MAX];
    ebuf_printf(
        b,
        "    int32_t off;\n"
        "    memcpy(&off, p, 4);\n"
        "    if (off == 0) {\n"
        "        return %d;\n"
        "    }\n"
        "    int64_t a = (int64_t)(p - base) + off;\n"
        "    if (a < 0 || a >= n) {\n"
        "        return 0;\n"
        "    }\n",
        opt ? 1 : 0);
    if (!holds(em, rc, u, 0)) {
        ebuf_printf(b, "    return 0; /* the root holds no value of the link's type */\n");
        return;
    }
    if (r->kind != TY_ARR) {
        at_part(em, b, "    ", rc, u, "base", "a");
        return;
    }
    ctype(em, rc, cb);
    ebuf_printf(b, "    int64_t i = a / (int64_t)sizeof(%s);\n", cb);
    snprintf(p_, sizeof p_, "base + i * (int64_t)sizeof(%s)", cb);
    snprintf(a_, sizeof a_, "a - i * (int64_t)sizeof(%s)", cb);
    at_part(em, b, "    ", rc, u, p_, a_);
}

static void ok_body(struct emitter* em, struct ebuf* b, uint32_t t, uint32_t root) {
    const struct type* x = ty(em, t);
    char               cb[CX_MAX];
    char               name[40];
    char               vn[40];
    char               fn[40];
    char               at_[CX_MAX];
    switch (x->kind) {
        case TY_SLICE: {
            ctype(em, x->a, cb);
            ebuf_printf(
                b,
                "    const struct g_slice* s = (const struct g_slice*)(const void*)p;\n"
                "    const uint8_t* data = g_slice_wire(s, base, n, tail, sizeof(%s));\n",
                cb);
            if (!needs_ok(em, x->a, 0)) {
                ebuf_put(b, "    return data != 0;\n");
                return;
            }
            ebuf_put(
                b,
                "    if (!data) return 0;\n"
                "    for (int64_t i = 0; i < g_slice_len(s); i++) {\n");
            snprintf(at_, sizeof at_, "data + i * sizeof(%s)", cb);
            ok_part(em, b, "        ", x->a, at_, root);
            ebuf_put(b, "    }\n");
            ebuf_put(b, "    return 1;\n");
            return;
        }
        case TY_BOOL: ebuf_printf(b, "    return p[0] <= 1;\n"); return;
        case TY_LINK: ok_link(em, b, x->a, root, 0); return;
        case TY_OPT:
            if (ty(em, x->a)->kind == TY_LINK) {
                ok_link(em, b, ty(em, x->a)->a, root, 1);
                return;
            }
            ebuf_printf(b, "    if (p[0] > 1) {\n        return 0;\n    }\n");
            if (needs_ok(em, x->a, 0)) {
                snprintf(at_, sizeof at_, "p + __builtin_offsetof(%s, v)", ctype(em, t, cb));
                ebuf_printf(b, "    if (p[0] != 0) {\n");
                ok_part(em, b, "        ", x->a, at_, root);
                ebuf_printf(b, "    }\n");
            }
            ebuf_printf(b, "    return 1;\n");
            return;
        case TY_FIX:
            ebuf_printf(b, "    for (uint32_t i = 0; i < %uu; i++) {\n", x->b);
            snprintf(at_, sizeof at_, "p + i * sizeof(%s)", ctype(em, x->a, cb));
            ok_part(em, b, "        ", x->a, at_, root);
            ebuf_printf(b, "    }\n    return 1;\n");
            return;
        case TY_BOUND:
            ebuf_printf(
                b,
                "    int64_t len;\n"
                "    memcpy(&len, p, 8);\n"
                "    if (len < 0 || len > %u) {\n"
                "        return 0;\n"
                "    }\n",
                x->b);
            if (needs_ok(em, x->a, 0)) {
                char bt[CX_MAX];
                ctype(em, t, bt);
                ebuf_printf(b, "    for (int64_t i = 0; i < len; i++) {\n");
                snprintf(
                    at_,
                    sizeof at_,
                    "p + __builtin_offsetof(%s, b) + i * sizeof(%s)",
                    bt,
                    ctype(em, x->a, cb));
                ok_part(em, b, "        ", x->a, at_, root);
                ebuf_printf(b, "    }\n");
            }
            ebuf_printf(b, "    return 1;\n");
            return;
        case TY_REC: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            def_cstr(em, x->a, name);
            for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
                snprintf(
                    at_,
                    sizeof at_,
                    "p + __builtin_offsetof(struct T_%s, f_%s)",
                    name,
                    tok_cstr(em, at(em, p)->tok, fn));
                ok_part(em, b, "    ", field_type(em->ck, p), at_, root);
            }
            ebuf_printf(b, "    return 1;\n");
            return;
        }
        case TY_ENUM: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            def_cstr(em, x->a, name);
            if (body->b) {
                ebuf_printf(
                    b,
                    "    %s tag;\n    memcpy(&tag, p, sizeof tag);\n    switch (tag) {\n",
                    ctype(em, type_enum_tag(em->ck, t), cb));
            } else {
                ebuf_put(b, "    switch (p[0]) {\n");
            }
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                ebuf_printf(b, "    case %lluu:\n", (unsigned long long)variant_tag(em->ck->u, v));
                tok_cstr(em, at(em, v)->tok, vn);
                for (uint32_t p = at(em, v)->a; p != 0; p = at(em, p)->next) {
                    snprintf(
                        at_,
                        sizeof at_,
                        "p + __builtin_offsetof(struct T_%s, u.%s.f_%s)",
                        name,
                        vn,
                        tok_cstr(em, at(em, p)->tok, fn));
                    ok_part(em, b, "        ", field_type(em->ck, p), at_, root);
                }
                ebuf_put(b, "        return 1;\n");
            }
            ebuf_put(b, "    default: return 0;\n    }\n");
            return;
        }
        default: ebuf_printf(b, "    return 1;\n"); return;
    }
}

/* g_ok_<tname>(p, base, n): whether the bytes at p, inside the n at base,
 * are a value of t. Emitted once per type into the declarations, after the
 * functions of the types it holds; a type that holds a link once per root,
 * g_okr<root>_<tname>, root the root's type id, since only the root's
 * layout says where a link may land. Every function of one root is
 * emitted by its g_check, before the next root's, so that the last root a
 * type's was emitted for is the one that tells whether it is there. */
static const char* ok_fn(struct emitter* em, uint32_t t, uint32_t root, char* buf) {
    const struct type* x = ty(em, t);
    char               tn[CX_MAX];
    char               ts[TYPE_STR_MAX];
    char               rs[TYPE_STR_MAX];
    char               inner[CX_MAX];
    int                in_root = has_link(em->st, t);
    if (in_root) {
        snprintf(buf, CX_MAX, "g_okr%u_%s", root, tname(em, t, tn));
        if (em->okin[t] == root) {
            return buf;
        }
        em->okin[t] = root;
    } else {
        snprintf(buf, CX_MAX, "g_ok_%s", tname(em, t, tn));
        if (em->okfn[t]) {
            return buf;
        }
        em->okfn[t] = 1;
    }
    /* the inner functions first */
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                uint32_t fields = body->kind == N_REC ? v : at(em, v)->a;
                for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
                    if (needs_ok(em, field_type(em->ck, p), 0)) {
                        ok_fn(em, field_type(em->ck, p), root, inner);
                    }
                }
                if (body->kind == N_REC) {
                    break;
                }
            }
            break;
        }
        case TY_LINK: at_root_fn(em, x->a, root); break;
        case TY_OPT:
            if (ty(em, x->a)->kind == TY_LINK) {
                at_root_fn(em, ty(em, x->a)->a, root); /* checked in the opt's own body */
            } else if (needs_ok(em, x->a, 0)) {
                ok_fn(em, x->a, root, inner);
            }
            break;
        case TY_SLICE:
        case TY_FIX:
        case TY_BOUND:
            if (needs_ok(em, x->a, 0)) {
                ok_fn(em, x->a, root, inner);
            }
            break;
        default: break;
    }
    struct ebuf* b = &em->decls;
    if (in_root) {
        ebuf_printf(
            b, "/* %s in the root %s */\n", type_str(em->ck, t, ts), type_str(em->ck, root, rs));
    }
    ebuf_printf(
        b,
        "static int %s(const uint8_t* p, const uint8_t* base, int64_t n%s) {\n"
        "    (void)base;\n"
        "    (void)n;\n",
        buf,
        tinfo_get(em->st, t, 0)->has_slice ? ", int64_t* tail" : "");
    ok_body(em, b, t, root);
    ebuf_printf(b, "}\n");
    return buf;
}

/* g_check_<tname>(p, n): whether the n bytes at p are a value of t, a
 * message type, the root of every check under it. */
const char* check_fn(struct emitter* em, uint32_t t, char* buf) {
    const struct type* x = ty(em, t);
    char               tn[CX_MAX];
    char               cb[CX_MAX];
    char               ok[CX_MAX];
    snprintf(buf, CX_MAX, "g_check_%s", tname(em, t, tn));
    if (em->checkfn[t]) {
        return buf;
    }
    em->checkfn[t] = 1;
    /* the element's or the value's own check first, so that its definition
     * precedes this one in the declarations */
    ok[0] = 0;
    if (x->kind == TY_ARR ? needs_ok(em, x->a, 0) : needs_ok(em, t, 0)) {
        ok_fn(em, x->kind == TY_ARR ? x->a : t, t, ok);
    }
    struct ebuf* b = &em->decls;
    if (x->kind == TY_ARR) {
        /* the elements alone: the length is the message's size */
        ctype(em, x->a, cb);
        ebuf_printf(
            b,
            "static int %s(const uint8_t* p, int64_t n) {\n"
            "    if (n < 0 || n %% (int64_t)sizeof(%s) != 0) {\n"
            "        return 0;\n"
            "    }\n",
            buf,
            cb);
        if (ok[0] != 0) {
            ebuf_printf(
                b,
                "    for (int64_t i = 0; i < n / (int64_t)sizeof(%s); i++) {\n"
                "        if (!%s(p + i * sizeof(%s), p, n)) {\n"
                "            return 0;\n"
                "        }\n"
                "    }\n",
                cb,
                ok,
                cb);
        }
        ebuf_printf(b, "    (void)p;\n    return 1;\n}\n");
        return buf;
    }
    ctype(em, t, cb);
    if (x->kind == TY_SLICE || tinfo_get(em->st, t, 0)->shape == SH_HELD) {
        ebuf_printf(
            b,
            "static int g_value_%s(const uint8_t* p, int64_t n) {\n"
            "    int64_t tail = sizeof(%s);\n"
            "    return n >= tail && %s(p, p, n, &tail) && tail == n;\n"
            "}\n"
            "static __attribute__((unused)) int %s(const uint8_t* p, int64_t n) {\n"
            "    return n <= SYS_MSG_MAX && g_value_%s(p, n);\n"
            "}\n",
            tn,
            cb,
            ok,
            buf,
            tn);
        return buf;
    }
    ebuf_printf(
        b,
        "static int %s(const uint8_t* p, int64_t n) {\n"
        "    if (n != (int64_t)sizeof(%s)) {\n"
        "        return 0;\n"
        "    }\n",
        buf,
        cb);
    if (ok[0] != 0) {
        ebuf_printf(b, "    return %s(p, p, n);\n}\n", ok);
    } else {
        ebuf_printf(b, "    (void)p;\n    return 1;\n}\n");
    }
    return buf;
}

/* A value of t leaving the cell (send, select, spawn, encode, store), at the
 * address p, a pointer to its C type, checked as the check of whoever
 * reads it will check it, and the cell ended with what where that check
 * would refuse it, as commit does a root (lang/croot.c): a reader drops a
 * malformed message and counts it, so the sender would never hear of its
 * mistake. Decision: only where t crosses cells and holds a link, the one
 * part of a value the program made that the check can find wrong, since
 * its tags, lengths and opts are the language's own, while a link may
 * land on what is no value now, an element past a counted buffer's length or the
 * value of an opt that became None; and on every channel, so that a
 * program that leaves a link dangling fails the same between coroutines
 * as across cells. An arr's check takes its elements alone. */
void out_check(struct emitter* em, uint32_t t, const char* p, const char* what) {
    const struct type* x = ty(em, t);
    char               elem[CX_MAX];
    char               fn[CX_MAX];
    char               cb[CX_MAX];
    if (t == TY_ERR || !has_link(em->st, x->kind == TY_ARR ? x->a : t)
        || !msg_bedrock_ok(em, t, elem, 0))
    {
        return;
    }
    check_fn(em, t, fn);
    if (x->kind == TY_ARR) {
        eline(
            em,
            "if (!%s((const uint8_t*)(%s + 1), (%s)->len * (int64_t)sizeof(%s))) {",
            fn,
            p,
            p,
            ctype(em, x->a, cb));
    } else {
        eline(em, "if (!%s((const uint8_t*)(%s), (int64_t)sizeof *(%s))) {", fn, p, p);
    }
    em->indent++;
    emit_fail(em, what);
    eclose(em);
}

/* The handles of t, a part of the message type whose C type is ct, at the
 * member path, as descriptor entries into the declarations; the count is
 * returned. A handle counts where lang/stacks.c's desc_walk let it: in a
 * rec before any variable-size field, a counted arr, an opt of a handle. opt is the
 * path of the tag of the opt the handle is in, or NULL. */
static uint32_t caps_walk(
    struct emitter* em,
    const char*     ct,
    uint32_t        t,
    const char*     path,
    const char*     opt,
    uint32_t        depth) {
    const struct type* x = ty(em, t);
    struct ebuf*       b = &em->decls;
    char               sub[CX_MAX];
    char               tag[CX_MAX];
    char               name[40];
    uint32_t           count = 0;
    if (depth > TINFO_DEPTH_MAX || !has_handle(em->st, t)) {
        return 0;
    }
    switch (x->kind) {
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_CELL:
        case TY_CAP:   {
            const char* kind =
                x->kind == TY_WCHAN ? "G_K_W"
                : x->kind == TY_RCHAN
                    ? "G_K_R"
                    : "G_K_CAP";
            if (x->kind == TY_CELL) {
                kind = "G_K_CELL";
            } else if (x->kind == TY_CAP && x->a == CAP_MAILBOX) {
                em->mailbox_grants = true;
                kind = "G_K_MAILBOX";
            }
            uint32_t elem = x->kind == TY_WCHAN || x->kind == TY_RCHAN ? msg_tag(em, x->a) : 0;
            ebuf_put(b, "    { ");
            if (path[0] == 0) {
                ebuf_put(b, "0, ");
            } else {
                ebuf_printf(b, "(uint32_t)__builtin_offsetof(%s, %s), ", ct, path);
            }
            if (opt == NULL) {
                ebuf_put(b, "0, ");
            } else {
                ebuf_printf(b, "(uint32_t)__builtin_offsetof(%s, %s) + 1, ", ct, opt);
            }
            ebuf_printf(b, "%u, %s },\n", elem, kind);
            return 1;
        }
        case TY_OPT:
            if (!type_is_handle(em->ck, x->a)) {
                return 0; /* refused by lang/stacks.c: no fixed offset */
            }
            snprintf(sub, sizeof sub, "%s%sv", path, path[0] != 0 ? "." : "");
            snprintf(tag, sizeof tag, "%s%stag", path, path[0] != 0 ? "." : "");
            return caps_walk(em, ct, x->a, sub, tag, depth + 1);
        case TY_FIX:
            for (uint32_t i = 0; i < x->b; i++) {
                snprintf(sub, sizeof sub, "%s%sa[%u]", path, path[0] != 0 ? "." : "", i);
                count += caps_walk(em, ct, x->a, sub, NULL, depth + 1);
            }
            return count;
        case TY_REC: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
                uint32_t ft = field_type(em->ck, p);
                if (is_resized(em->st, ft)) {
                    break; /* the last field: no handle at a fixed offset from here */
                }
                snprintf(
                    sub,
                    sizeof sub,
                    "%s%sf_%s",
                    path,
                    path[0] != 0 ? "." : "",
                    tok_cstr(em, at(em, p)->tok, name));
                count += caps_walk(em, ct, ft, sub, NULL, depth + 1);
            }
            return count;
        }
        default: return 0;
    }
}

/* The message table (lang/crt.c, lang/crtbedrock.c): g_caps, every type's
 * descriptor entries; g_msgs, by tag, a type's size or its element's and
 * where its entries are; g_msg_ok, the type's check by tag. A type that
 * crosses no Channel of Bedrock has zero sizes and never passes g_msg_ok. */
void emit_msg_table(struct emitter* em) {
    struct stacks*  st = em->st;
    struct ebuf*    b = &em->decls;
    char            elem[CX_MAX];
    char            cb[CX_MAX];
    char            fn[CX_MAX];
    char            tn[TYPE_STR_MAX];
    static uint32_t first[MSGS_MAX]; /* each type's first entry and its count */
    static uint32_t count[MSGS_MAX];
    uint32_t        total = 0;
    /* msg_tag may add a type while a descriptor is walked (a channel's
     * element met here first), so the walk runs once before anything is
     * written, with the count read each turn. */
    uint32_t mark = b->len;
    for (uint32_t i = 0; i < st->msg_count; i++) {
        uint32_t t = st->msgs[i].type;
        if (msg_bedrock_ok(em, t, elem, 0) && elem[0] == 0) {
            (void)caps_walk(em, ctype(em, t, cb), t, "", NULL, 0); /* its channels' types met */
        }
    }
    b->len = mark; /* nothing of that walk is kept: the table is written below */
    for (uint32_t i = 0; i < st->msg_count; i++) {
        if (msg_bedrock_ok(em, st->msgs[i].type, elem, 0)) {
            check_fn(em, st->msgs[i].type, fn); /* the checks' definitions, before the table */
        }
    }
    ebuf_put(
        b,
        "\n/* The message types (lang.md 3). g_caps: the handles of each, in order: the\n"
        " * bytes from the value's start to the handle, to the tag of the opt it is\n"
        " * in plus one (0: not in one), the message type of a channel's values, and\n"
        " * what the handle is. */\n"
        "enum { G_K_W = 1, G_K_R, G_K_CAP, G_K_MAILBOX, G_K_CELL };\n"
        "\n"
        "struct g_capd {\n"
        "    uint32_t off;\n"
        "    uint32_t opt;\n"
        "    uint32_t tag;\n"
        "    uint8_t  kind;\n"
        "};\n"
        "\n"
        "static const struct g_capd g_caps[] __attribute__((unused)) = {\n"
        "    { 0, 0, 0, 0 },\n");
    total = 1;
    for (uint32_t i = 0; i < st->msg_count; i++) {
        uint32_t t = st->msgs[i].type;
        first[i] = total;
        count[i] = 0;
        if (msg_bedrock_ok(em, t, elem, 0) && elem[0] == 0) {
            count[i] = caps_walk(em, ctype(em, t, cb), t, "", NULL, 0);
            total += count[i];
        }
    }
    ebuf_put(
        b,
        "};\n"
        "\n"
        "/* g_msgs, by tag: a fixed size, or an element size for an arr whose length\n"
        " * is the message's; the type's entries in g_caps. A type that crosses no\n"
        " * Channel of Bedrock has zero sizes and never passes g_msg_ok. */\n"
        "struct g_msgt {\n"
        "    int64_t  size;\n"
        "    int64_t  elem;\n"
        "    uint32_t caps;\n"
        "    uint32_t ncaps;\n"
        "    void (*take)(void*, const void*); /* a slice record copied into a G holder */\n"
        "};\n"
        "\n"
        "static const struct g_msgt g_msgs[] = {\n"
        "    { 0, 0, 0, 0, 0 },\n");
    for (uint32_t i = 0; i < st->msg_count; i++) {
        uint32_t t = st->msgs[i].type;
        char     take[CX_MAX + 16] = "0";
        if (slice_message(st, t)) {
            ctype(em, t, cb); /* the holder's copy, even for a local-only channel */
            snprintf(take, sizeof take, "g_hcopy_%s", tname(em, t, fn));
        }
        type_str(em->ck, t, tn);
        if (!msg_bedrock_ok(em, t, elem, 0)) {
            ebuf_printf(b, "    { 0, 0, 0, 0, %s }, /* %u: %s */\n", take, i + 1, tn);
        } else if (elem[0] != 0) {
            ebuf_printf(b, "    { 0, %s, 0, 0, 0 }, /* %u: %s */\n", elem, i + 1, tn);
        } else {
            ebuf_printf(
                b,
                "    { (int64_t)sizeof(%s), 0, %u, %u, %s }, /* %u: %s */\n",
                ctype(em, t, cb),
                first[i],
                count[i],
                take,
                i + 1,
                tn);
        }
    }
    ebuf_put(
        b,
        "};\n"
        "\n"
        "static inline void g_msg_take(uint32_t tag, void* dst, const void* src, int64_t n) {\n"
        "    if (g_msgs[tag].take) g_msgs[tag].take(dst, src);\n"
        "    else memcpy(dst, src, (size_t)n);\n"
        "}\n\n"
        "static int g_msg_ok(uint32_t tag, const uint8_t* p, int64_t n) {\n"
        "    switch (tag) {\n");
    for (uint32_t i = 0; i < st->msg_count; i++) {
        if (msg_bedrock_ok(em, st->msgs[i].type, elem, 0)) {
            check_fn(em, st->msgs[i].type, fn);
            ebuf_printf(b, "    case %u: return %s(p, n);\n", i + 1, fn);
        }
    }
    ebuf_put(
        b,
        "    default: (void)p; (void)n; return 0;\n"
        "    }\n"
        "}\n\n");
}

/* ---- the forms --------------------------------------------------------------- */

/* The view byte of an argument: a view, or an arr or buffer of bytes. */
static void view_arg(struct emitter* em, uint32_t a, char* out) {
    uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
    xas(em, a, view, out);
}

/* endpoint T: the boot channel's record as both handles (lang.md 4: a wchan
 * T to the peer, an rchan T from it). A cell with no boot channel ends with
 * a message. */
void xendpoint(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    char     elem[CX_MAX];
    char     h[CX_MAX];
    char     init[64];
    strcpy(out, "0");
    if (t == TY_ERR)
        return;
    int      envelope = ty(em, t)->kind == TY_OPT;
    uint32_t msg = envelope ? ty(em, ty(em, t)->a)->a : ty(em, ty(em, ty(em, t)->a)->a)->a;
    if (!msg_bedrock_ok(em, msg, elem, 1))
        return;
    /* Each protocol is registered before main, so a message received before its
     * first use is retained with the right type. Bedrock selects which
     * protocol this start actually carries. */
    uint32_t tag = msg_tag(em, msg);
    if (envelope) {
        if (em->envelope_tag && em->envelope_tag != tag) {
            refuse(em, 8, "Type", "the grant envelope has two message types in this program");
            return;
        }
        em->envelope_tag = tag;
        temp_new(em, t, out);
        eline(em, "%s.tag = g_envelope_chan != 0;", out);
        eline(em, "%s.v = g_envelope_chan;", out);
        return;
    }
    if (em->boot_tag == 0) {
        em->boot_tag = tag;
        em->boot_type = msg;
    } else if (em->boot_type != msg) {
        char want[TYPE_STR_MAX];
        char got[TYPE_STR_MAX];
        refuse(
            em,
            8,
            "Type",
            "endpoint %s: the boot channel's messages are %s in this program",
            type_str(em->ck, msg, got),
            type_str(em->ck, em->boot_type, want));
        return;
    }
    eline(em, "if (g_boot_chan == 0) {");
    em->indent++;
    emit_fail(em, "endpoint: the cell has no boot channel");
    eclose(em);
    snprintf(init, sizeof init, "g_boot_chan");
    temp_c(em, "int64_t", init, h);
    temp_new(em, t, out);
    eline(em, "%s.r0 = %s;", out, h);
    eline(em, "%s.r1 = %s;", out, h);
}

/* decode T bytes -> opt T: Some of the value when the bytes are one.
 * Decision: the bytes are copied into the value first and the copy is
 * checked, so that what was checked is what the program gets, whoever
 * else may write the bytes: a mapped object is shared with the cell that
 * holds it with WRITE, which can change a tag between a check of the
 * bytes and a copy of them. A size that is not the type's is no value and
 * copies nothing. */
void xdecode(struct emitter* em, uint32_t n, char* out, const char* dst) {
    uint32_t t = ntype(em, n);
    uint32_t a = at(em, n)->b;
    char     v[CX_MAX];
    char     fn[CX_MAX];
    char     buf[TYPE_STR_MAX];
    if (out != NULL) {
        strcpy(out, "0");
    }
    if (t == TY_ERR || ty(em, t)->kind != TY_OPT) {
        return;
    }
    uint32_t elem = ty(em, t)->a;
    if (type_refused(em, elem)) {
        return;
    }
    if (has_handle(em->st, elem)) {
        refuse(
            em,
            E_SCHEMA,
            "Schema",
            "%s holds a handle, which bytes cannot carry",
            type_str(em->ck, elem, buf));
        return;
    }
    if (varsize(em, elem) && !slice_message(em->st, elem)) {
        refuse(
            em,
            E_ACTOR,
            "Actor",
            "decode of a variable-size type, %s",
            type_str(em->ck, elem, buf));
        return;
    }
    while (a != 0 && at(em, a)->next != 0) { /* the type's words, then the bytes */
        a = at(em, a)->next;
    }
    if (a == 0) {
        return;
    }
    view_arg(em, a, v);
    check_fn(em, elem, fn);
    if (dst != NULL) {
        char tn[CX_MAX];
        eline(em, "memset(%s, 0, sizeof *%s);", dst, dst);
        eline(em, "if (%s.len >= (int64_t)sizeof %s->v && %s.len <= SYS_MSG_MAX) {", v, dst, v);
        em->indent++;
        eline(em, "memcpy(g_bounce, %s.data, (size_t)%s.len);", v, v);
        eline(em, "if (%s(g_bounce, %s.len)) {", fn, v);
        em->indent++;
        eline(em, "g_hcopy_%s(&%s->v, g_bounce);", tname(em, elem, tn), dst);
        eline(em, "%s->tag = 1;", dst);
        eclose(em);
        eclose(em);
        eline(em, "g_malformed += !%s->tag;", dst);
        return;
    }
    temp_new(em, t, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    eline(em, "if (%s.len == (int64_t)sizeof %s.v) {", v, out);
    em->indent++;
    eline(em, "memcpy(&%s.v, %s.data, sizeof %s.v);", out, v, out);
    eclose(em);
    eline(em, "if (%s((const uint8_t*)&%s.v, %s.len)) {", fn, out, v);
    em->indent++;
    eline(em, "%s.tag = 1;", out);
    em->indent--;
    eline(em, "} else {");
    em->indent++;
    eline(em, "g_malformed++;");
    eclose(em);
}

/* The type a report or an event of Bedrock's is read as, as decode reads
 * bytes: fixed-size and flat, with no handle. 1, or 0 refused. */
static int sys_record_ok(struct emitter* em, uint32_t t, const char* what) {
    char buf[TYPE_STR_MAX];
    if (type_refused(em, t)) {
        return 0;
    }
    if (has_handle(em->st, t)) {
        refuse(
            em,
            E_SCHEMA,
            "Schema",
            "%s %s holds a handle, which Bedrock's bytes cannot carry",
            what,
            type_str(em->ck, t, buf));
        return 0;
    }
    if (varsize(em, t)) {
        refuse(
            em,
            E_SCHEMA,
            "Schema",
            "%s %s: a type of variable size, where Bedrock writes a fixed record",
            what,
            type_str(em->ck, t, buf));
        return 0;
    }
    return 1;
}

/* std.display.frames T and std.input.events T -> rchan T: the record the runtime feeds with the
 * cell's FRAME or INPUT events (cell/sys.h: a FRAME's payload is the frame,
 * when it was shown and the period, three uint64_t; an INPUT's a struct
 * sys_input), each verified as a T as a message is, which the C compiler
 * holds to the payload's size. Decision: one type a program for each kind,
 * as the boot channel's, so that the record is made before main runs
 * (lang/crtbedrock.c g_boot_start) and no event before the first use of the
 * word is lost; the record is the cell's for its life, so a second use
 * does not make another and the drops of its handles reach nothing. */
void xevents(struct emitter* em, uint32_t n, char* out) {
    uint32_t    t = ntype(em, n);
    int         input = sys_at(builtin_of(em->ck, n))->special == SB_INPUTS;
    const char* word = sys_at(builtin_of(em->ck, n))->name;
    uint32_t*   tag = input ? &em->inputs_tag : &em->frames_tag;
    uint32_t*   type = input ? &em->inputs_type : &em->frames_type;
    char        cb[CX_MAX];
    strcpy(out, "0");
    if (t == TY_ERR || ty(em, t)->kind != TY_RCHAN) {
        return;
    }
    uint32_t msg = ty(em, t)->a;
    if (!sys_record_ok(em, msg, word)) {
        return;
    }
    if (*tag == 0) {
        *tag = msg_tag(em, msg);
        *type = msg;
    } else if (*type != msg) {
        char want[TYPE_STR_MAX];
        char got[TYPE_STR_MAX];
        refuse(
            em,
            8,
            "Type",
            "%s %s: the %s events are %s in this program",
            word,
            type_str(em->ck, msg, got),
            input ? "input" : "frame",
            type_str(em->ck, *type, want));
        return;
    }
    if (input) {
        eline(
            em,
            "_Static_assert(sizeof(%s) == sizeof(struct sys_input), \"std.input.events T: T is not "
            "the size "
            "of struct sys_input\");",
            ctype(em, msg, cb));
    } else {
        eline(
            em,
            "_Static_assert(sizeof(%s) == 3 * sizeof(uint64_t), \"std.display.frames T: a frame "
            "event is three "
            "uint64_t (cell/sys.h SYS_EVENT_FRAME)\");",
            ctype(em, msg, cb));
    }
    temp_c(em, "int64_t", input ? "g_inputs_chan" : "g_frames_chan", out);
}

/* std.display.info T d -> opt T: DISPLAY_INFO's report, struct sys_display_info,
 * read as a T the way decode reads bytes, copied and then checked, which
 * the C compiler holds to the report's size; None when Bedrock refused, which a
 * Display that is the sender's word and none brings about. */
void xdisplayinfo(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    uint32_t a = at(em, n)->b;
    char     d[CX_MAX];
    char     fn[CX_MAX];
    char     cb[CX_MAX];
    char     info[CX_MAX];
    strcpy(out, "0");
    if (t == TY_ERR || ty(em, t)->kind != TY_OPT) {
        return;
    }
    uint32_t elem = ty(em, t)->a;
    if (!sys_record_ok(em, elem, "std.display.info")) {
        return;
    }
    while (a != 0 && at(em, a)->next != 0) { /* the type's words, then the Display */
        a = at(em, a)->next;
    }
    if (a == 0) {
        return;
    }
    xemit(em, a, d);
    check_fn(em, elem, fn);
    eline(
        em,
        "_Static_assert(sizeof(%s) == sizeof(struct sys_display_info), \"std.display.info T: T is "
        "not "
        "the size of struct sys_display_info\");",
        ctype(em, elem, cb));
    temp_c(em, "struct sys_display_info", NULL, info);
    temp_new(em, t, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    eline(em, "if (cell_display_info(%s, &%s) == 0) {", d, info);
    em->indent++;
    eline(em, "memcpy(&%s.v, &%s, sizeof %s.v);", out, info, out);
    eline(
        em,
        "%s.tag = (uint8_t)%s((const uint8_t*)&%s.v, (int64_t)sizeof %s.v);",
        out,
        fn,
        out,
        out);
    eclose(em);
}

/* Compact a holder into the sender's temporary or encode's byte array. */
void pack_message(
    struct emitter* em,
    uint32_t        t,
    const char*     dst,
    const char*     src,
    const char*     size,
    const char*     what) {
    char fn[CX_MAX], elem[CX_MAX];
    eline(em, "%s = g_pack_%s(%s, %s);", size, tname(em, t, fn), dst, src);
    if (has_link(em->st, t) && msg_bedrock_ok(em, t, elem, 0)) {
        eline(
            em,
            "if (%s <= SYS_MSG_MAX && !%s((const uint8_t*)(%s), %s)) {",
            size,
            check_fn(em, t, fn),
            dst,
            size);
        em->indent++;
        emit_fail(em, what);
        eclose(em);
    }
}

/* encode v: the value's bytes into the arr byte at dst, which lang/cstack.c
 * placed where the value goes. */
void xencode(struct emitter* em, uint32_t n, const char* dst) {
    uint32_t a = at(em, n)->b;
    char     v[CX_MAX];
    char     src[CX_MAX];
    char     sz[CX_MAX];
    if (a == 0) {
        return;
    }
    uint32_t t = ntype(em, a);
    if (t == TY_ERR || type_refused(em, t)) {
        return;
    }
    xemit(em, a, v);
    if (slice_message(em->st, t)) {
        snprintf(src, sizeof src, "(%s + 1)", dst);
        snprintf(sz, sizeof sz, "%s->len", dst);
        pack_message(
            em, t, src, v, sz, "encode: a link in the value lands on no value of its type");
        eline(em, "if (%s > SYS_MSG_MAX) {", sz);
        em->indent++;
        emit_fail(em, "message larger than SYS_MSG_MAX");
        eclose(em);
        return;
    }
    if (varsize(em, t)) {
        snprintf(src, sizeof src, "%s", v);
        size_expr(em, t, v, sz);
    } else {
        char tmp[CX_MAX];
        temp_init(em, t, v, tmp);
        snprintf(src, sizeof src, "&%s", tmp);
        snprintf(sz, sizeof sz, "(int64_t)sizeof %s", tmp);
    }
    out_check(em, t, src, "encode: a link in the value lands on no value of its type");
    eline(em, "%s->len = %s;", dst, sz);
    eline(em, "memcpy(%s + 1, %s, (size_t)%s->len);", dst, src, dst);
}

void xmemcopy(struct emitter* em, uint32_t n, char* out, const char* right) {
    uint32_t h = at(em, n)->b, off = at(em, h)->next, bytes = at(em, off)->next;
    char     handle[CX_MAX], offset[CX_MAX], v[CX_MAX];
    xoperand(em, h, may_run_list(em, off), handle);
    xoperand(em, off, may_run(em, bytes), offset);
    view_arg(em, bytes, v);
    temp_new(em, TY_BOOL, out);
    eline(em, "%s = cell_mem_copy(%s, %s, %s.data, %s.len, %s);", out, handle, offset, v, v, right);
}

/* Bedrock accepts only cell RAM as the target. G views may live in a mapped
 * stack, so the synchronous call fills the runtime's bounce buffer. */
void xrandombytes(struct emitter* em, uint32_t n, char* out) {
    char v[CX_MAX], init[CX_MAX * 2 + 64];
    view_arg(em, at(em, n)->b, v);
    snprintf(init, sizeof init, "g_randombytes(%s.data, %s.len)", v, v);
    temp_init(em, TY_BOOL, init, out);
}

void xerasebytes(struct emitter* em, uint32_t n) {
    char dst[CX_MAX];
    view_arg(em, at(em, n)->b, dst);
    eline(em, "cell_erase(%s.data, (size_t)%s.len);", dst, dst);
}

/* sendraw ch bytes gift -> bool: the bytes and the gift on the channel
 * (lang/call.c check_gift): a READ clone of a Memory capability, the
 * binding the gift came from dead after (lang.md 4), its handle and
 * mapping the giver's still; or a channel's sending handle, which moves
 * as a typed message's does and is dropped where nothing was sent, and
 * whose channel's values are ones that cross cells (msg_bedrock_ok). The
 * bytes are evaluated last, after the gift, so that their view is checked
 * against what the gift's evaluation left (lang.md 2, "The order of
 * evaluation"). */
void xsendraw(struct emitter* em, uint32_t n, char* out) {
    uint32_t ch = at(em, n)->b;
    uint32_t msg = ch != 0 ? at(em, ch)->next : 0;
    uint32_t gift = msg != 0 ? at(em, msg)->next : 0;
    uint32_t any = type_new(em->ck, TY_OPT, type_new(em->ck, TY_CAP, CAP_ANY, 0), 0);
    char     c[CX_MAX];
    char     v[CX_MAX];
    char     g[CX_MAX];
    char     r[CX_MAX];
    char     init[CX_MAX * 4 + 96];
    strcpy(out, "0");
    if (gift == 0) {
        return; /* reported by the checker */
    }
    /* A directly supplied clone has no mapping of its own. Keep the ordinary
     * evaluation order, then move that clone instead of retaining a second handle. */
    uint32_t value = gift;
    if (at(em, value)->kind == N_CALL && tok_is(em->ck, at(em, at(em, value)->a)->tok, "Some"))
        value = at(em, value)->b;
    uint32_t call = at(em, value)->kind == N_CALL ? builtin_of(em->ck, value) : 0;
    /* how the gift goes (lang/crtbedrock/send.c g_sendraw): 0 a Memory
     * capability's clone, 1 a clone the program made, 2 a channel's
     * sending handle */
    int how = call && sys_at(call)->special == SB_CLONE;
    if (ty(em, ntype(em, gift))->kind == TY_WCHAN) {
        how = 2;
        /* The handle leaves the cell, so its channel's values cross as a
         * typed message's handle's do (lang.md 5): refused here, where the
         * runtime would end the cell at the send (g_promote). */
        if (!msg_bedrock_ok(em, ntype(em, gift), v, 1)) {
            return;
        }
    }
    xoperand(em, ch, may_run_list(em, msg), c);
    xoperand(em, gift, may_run(em, msg), g);
    coerce(em, g, ntype(em, gift), any, g);
    consume(em, gift); /* moved before the bytes run, which may write its binding anew */
    view_arg(em, msg, v);
    snprintf(
        init,
        sizeof init,
        "g_sendraw(%s, (const void*)%s.data, %s.len, %s.tag ? %s.v : 0, %d)",
        c,
        v,
        v,
        g,
        g,
        how);
    temp_c(em, "int", init, r);
    snprintf(init, sizeof init, "(uint8_t)%s", r);
    temp_init(em, TY_BOOL, init, out);
}

/* The bounds of a typed access of size bytes at off into the view v. */
static void bytes_check(
    struct emitter* em, const char* v, const char* off, const char* size, const char* what) {
    eline(em, "if (!(%s >= 0 && %s <= %s.len - (int64_t)%s)) {", off, off, v, size);
    em->indent++;
    emit_fail(em, what);
    eclose(em);
}

/* store bytes off v: v's bytes at off, after a dmb ish (Decision: a store
 * is a release, see the head). The bytes are evaluated last, after the
 * offset and the value, so that their view is checked against what those
 * left (lang.md 2, "The order of evaluation"). */
void xstore(struct emitter* em, uint32_t n) {
    uint32_t b = at(em, n)->b;
    uint32_t off = b != 0 ? at(em, b)->next : 0;
    uint32_t val = off != 0 ? at(em, off)->next : 0;
    char     v[CX_MAX];
    char     o[CX_MAX];
    char     x[CX_MAX];
    char     tmp[CX_MAX];
    char     size[CX_MAX];
    if (val == 0) {
        return; /* reported by the checker */
    }
    uint32_t t = ntype(em, val);
    if (t == TY_ERR || type_refused(em, t) || varsize(em, t)) {
        return; /* a variable-size value was refused by lang/roots.c */
    }
    xoperand(em, off, may_run(em, val) || may_run(em, b), o);
    xemit(em, val, x);
    temp_init(em, t, x, tmp);
    view_arg(em, b, v);
    snprintf(size, sizeof size, "sizeof %s", tmp);
    bytes_check(em, v, o, size, "store out of bounds");
    snprintf(size, sizeof size, "&%s", tmp);
    out_check(em, t, size, "store: a link in the value lands on no value of its type");
    eline(em, "__asm__ volatile(\"dmb ish\" ::: \"memory\");");
    eline(em, "memcpy(%s.data + %s, &%s, sizeof %s);", v, o, tmp, tmp);
}

/* An atomic access of size bytes at off into the view v is aligned to its
 * size, which the processor requires of an atomic (lang.md 2, "Atomics"). */
static void aligned_check(
    struct emitter* em, const char* v, const char* off, const char* size, const char* what) {
    eline(em, "if (((uintptr_t)(%s.data + %s) & (%s - 1)) != 0) {", v, off, size);
    em->indent++;
    emit_fail(em, what);
    eclose(em);
}

/* load T bytes off -> T: the number at off. The bytes are evaluated after
 * the offset, so that their view is checked against what it left (lang.md
 * 2, "The order of evaluation"). std.atomic.load T bytes off is the same read,
 * aligned and sequentially consistent. */
void xload(struct emitter* em, uint32_t n, char* out) {
    int      atomic = strcmp(sys_at(builtin_of(em->ck, n))->name, "std.atomic.load") == 0;
    uint32_t t = ntype(em, n);
    uint32_t a = at(em, n)->b;
    uint32_t b = 0;
    char     v[CX_MAX];
    char     o[CX_MAX];
    char     size[CX_MAX];
    strcpy(out, "0");
    if (t == TY_ERR) {
        return;
    }
    while (a != 0 && at(em, a)->next != 0) { /* the type's words, then the bytes and the offset */
        b = a;
        a = at(em, a)->next;
    }
    if (b == 0) {
        return;
    }
    xoperand(em, a, may_run(em, b), o);
    view_arg(em, b, v);
    temp_new(em, t, out);
    snprintf(size, sizeof size, "sizeof %s", out);
    if (!atomic) {
        bytes_check(em, v, o, size, "load out of bounds");
        eline(em, "memcpy(&%s, %s.data + %s, sizeof %s);", out, v, o, out);
        return;
    }
    bytes_check(em, v, o, size, "std.atomic.load out of bounds");
    aligned_check(em, v, o, size, "std.atomic.load misaligned");
    eline(
        em,
        "%s = __atomic_load_n((const __typeof__(%s)*)(%s.data + %s), __ATOMIC_SEQ_CST);",
        out,
        out,
        v,
        o);
}

/* std.atomic.store bytes off v, add bytes off v -> T, swap bytes off v ->
 * T and cas bytes off old new -> bool: the integer at off,
 * written, added to or exchanged in one sequentially consistent step, the
 * add wrapping (lang.md 2, "Atomics"). add and swap give the value that was
 * there; cas writes new only where old is, and says whether it did. The
 * offset and the values are evaluated first and the bytes last, as a
 * store's. */
void xatomic(struct emitter* em, const char* name, uint32_t n, char* out) {
    int      cas = strcmp(name, "std.atomic.cas") == 0;
    uint32_t b = at(em, n)->b;
    uint32_t off = b != 0 ? at(em, b)->next : 0;
    uint32_t val = off != 0 ? at(em, off)->next : 0;
    uint32_t val2 = val != 0 && cas ? at(em, val)->next : 0;
    char     v[CX_MAX];
    char     o[CX_MAX];
    char     x[CX_MAX];
    char     x2[CX_MAX];
    char     a[CX_MAX];
    char     size[CX_MAX];
    char     what[64];
    char     init[CX_MAX * 4 + 96];
    strcpy(out, "0");
    if (val == 0 || (cas && val2 == 0)) {
        return; /* reported by the checker */
    }
    uint32_t t = ntype(em, val);
    if (t == TY_ERR) {
        return;
    }
    xoperand(em, off, may_run_list(em, val) || may_run(em, b), o);
    xemit(em, val, init);
    temp_init(em, t, init, x);
    if (cas) {
        xemit(em, val2, init);
        temp_init(em, t, init, x2);
    }
    view_arg(em, b, v);
    snprintf(size, sizeof size, "sizeof %s", x);
    snprintf(what, sizeof what, "%s out of bounds", name);
    bytes_check(em, v, o, size, what);
    snprintf(what, sizeof what, "%s misaligned", name);
    aligned_check(em, v, o, size, what);
    snprintf(a, sizeof a, "(__typeof__(%s)*)(%s.data + %s)", x, v, o);
    if (strcmp(name, "std.atomic.store") == 0) {
        eline(em, "__atomic_store_n(%s, %s, __ATOMIC_SEQ_CST);", a, x);
    } else if (cas) {
        snprintf(
            init,
            sizeof init,
            "(uint8_t)__atomic_compare_exchange_n(%s, &%s, %s, 0, __ATOMIC_SEQ_CST, "
            "__ATOMIC_SEQ_CST)",
            a,
            x,
            x2);
        temp_init(em, TY_BOOL, init, out);
    } else {
        const char* fn =
            strcmp(name, "std.atomic.add") == 0 ? "__atomic_fetch_add" : "__atomic_exchange_n";
        snprintf(init, sizeof init, "%s(%s, %s, __ATOMIC_SEQ_CST)", fn, a, x);
        temp_init(em, t, init, out);
    }
}

/* sha256 bytes -> arr 32 byte: lib/sha256.c, linked into every app. */
void xsha256(struct emitter* em, uint32_t n, char* out) {
    uint32_t a = at(em, n)->b;
    char     v[CX_MAX];
    strcpy(out, "0");
    if (a == 0) {
        return;
    }
    view_arg(em, a, v);
    temp_new(em, ntype(em, n), out);
    eline(em, "sha256(%s.data, (uint64_t)%s.len, %s.a);", v, v, out);
}
