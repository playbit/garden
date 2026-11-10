/* lang/cmsg.c: messages and bytes as C (docs/lang.md 2 "The ABI, generated",
 * 3 "Messages are flat"; docs/lang_plan.md A6c). A value is its own
 * serialized form (lang.md 1), so the forms here move values between a
 * program and bytes it shares with another party: the payload of a message
 * on a Channel of sv, or a Memory object mapped by capability.
 *
 *  - endpoint T: the cell's boot channel typed, as a wchan T and an rchan T
 *    of one record of the generated runtime (lang/crtsv.c g_boot_open). T is
 *    a message type that crosses cells: fixed-size and flat, its handles
 *    at the descriptor's offsets, or an arr of fixed-size elements with no
 *    handle. Decision: an arr crosses as its elements alone, its length the
 *    message's size, since sv carries the size and a C peer's payload has
 *    no length word: a C peer's message is an arr byte, and a glang peer's
 *    a rec or enum (lang.md 2, "Two programs").
 *  - The message table: per message type its size, or its element's size
 *    for an arr, and its descriptor, the handles in it (lang.md 3,
 *    "Messages are flat"): where each lies, what it is and, for a channel's
 *    handle, the message type of that channel. The runtime moves a
 *    message's capabilities by it, out and in (lang/crtsv.c). Decision:
 *    the offsets are the C compiler's (__builtin_offsetof on the emitted
 *    types), so that the table cannot disagree with the layout.
 *  - decode T bytes: the bytes verified before they are a value (lang.md 3):
 *    the size, every tag, every length, every link, by a function generated
 *    per type, which the runtime also runs on every message a recv takes
 *    (g_msg_ok, through the type's tag). A malformed one is None and
 *    counted. Decision: T is fixed-size and holds no handle, which bytes
 *    cannot carry; a variable-size T comes with the program that needs it.
 *  - encode v: a flat value's bytes as an arr byte, the inverse of decode,
 *    which is how a program sends a C struct on a channel of bytes.
 *  - sendraw ch bytes gift: MSG_SEND of a view with a READ clone of the
 *    gift, a Memory capability, as its one handle, since a clone never has
 *    WRITE (docs/mailbox.md 5); a channel's handle goes in a typed message.
 *  - store bytes off v and load T bytes off: typed access into bytes at a
 *    checked offset, for a protocol over a mapped object (the scene ring,
 *    cell/scene.h). Decision: a store is a release, a dmb ish before the
 *    copy, so that a reader who sees the stored value sees every write
 *    before it; a load is one copy of a number, since a record read from
 *    bytes is decoded.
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
 * follows it (lang/crtsv.c). Kept per type in em->cross (1 while it is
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
            if (x->a == CAP_MEMORY) {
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
    } else if (varsize(em, t)) {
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

int msg_sv_ok(struct emitter* em, uint32_t t, char* elem, int report) {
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

/* Whether a value of t has anything to verify beyond its size: a tag, a
 * length or a link anywhere in it. Bounded by the type depth. */
static int needs_ok(struct emitter* em, uint32_t t, uint32_t depth) {
    const struct type* x = ty(em, t);
    if (depth > TINFO_DEPTH_MAX) {
        return 0;
    }
    switch (x->kind) {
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

static const char* ok_fn(struct emitter* em, uint32_t t, char* buf);

/* One field or element at the byte expression at, checked by its type's
 * function when it has one. */
static void ok_part(
    struct emitter* em, struct ebuf* b, const char* indent, uint32_t t, const char* at_) {
    char fn[CX_MAX];
    if (!needs_ok(em, t, 0)) {
        return;
    }
    ok_fn(em, t, fn);
    ebuf_printf(
        b, "%sif (!%s(%s, base, n)) {\n%s    return 0;\n%s}\n", indent, fn, at_, indent, indent);
}

/* A link's target lies inside the value: off is from the field's own
 * address, and the target's bytes are within the n at base. */
static void ok_link(struct emitter* em, struct ebuf* b, uint32_t target) {
    char cb[CX_MAX];
    ebuf_printf(
        b,
        "    int32_t off;\n"
        "    memcpy(&off, p, 4);\n"
        "    if (off == 0) {\n"
        "        return 1;\n"
        "    }\n"
        "    int64_t at = (int64_t)(p - base) + off;\n"
        "    return at >= 0 && at + (int64_t)sizeof(%s) <= n;\n",
        ctype(em, target, cb));
}

static void ok_body(struct emitter* em, struct ebuf* b, uint32_t t) {
    const struct type* x = ty(em, t);
    char               cb[CX_MAX];
    char               name[40];
    char               vn[40];
    char               fn[40];
    char               at_[CX_MAX];
    switch (x->kind) {
        case TY_BOOL: ebuf_printf(b, "    return p[0] <= 1;\n"); return;
        case TY_LINK: ok_link(em, b, x->a); return;
        case TY_OPT:
            if (ty(em, x->a)->kind == TY_LINK) {
                ok_link(em, b, ty(em, x->a)->a);
                return;
            }
            ebuf_printf(b, "    if (p[0] > 1) {\n        return 0;\n    }\n");
            if (needs_ok(em, x->a, 0)) {
                snprintf(at_, sizeof at_, "p + __builtin_offsetof(%s, v)", ctype(em, t, cb));
                ebuf_printf(b, "    if (p[0] != 0) {\n");
                ok_part(em, b, "        ", x->a, at_);
                ebuf_printf(b, "    }\n");
            }
            ebuf_printf(b, "    return 1;\n");
            return;
        case TY_FIX:
            ebuf_printf(b, "    for (uint32_t i = 0; i < %uu; i++) {\n", x->b);
            snprintf(at_, sizeof at_, "p + i * sizeof(%s)", ctype(em, x->a, cb));
            ok_part(em, b, "        ", x->a, at_);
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
                ok_part(em, b, "        ", x->a, at_);
                ebuf_printf(b, "    }\n");
            }
            ebuf_printf(b, "    return 1;\n");
            return;
        case TY_REC: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            tok_cstr(em, em->ck->defs[x->a].tok, name);
            for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
                snprintf(
                    at_,
                    sizeof at_,
                    "p + __builtin_offsetof(struct T_%s, f_%s)",
                    name,
                    tok_cstr(em, at(em, p)->tok, fn));
                ok_part(em, b, "    ", field_type(em->ck, p), at_);
            }
            ebuf_printf(b, "    return 1;\n");
            return;
        }
        case TY_ENUM: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            uint32_t           count = 0;
            uint32_t           i = 0;
            tok_cstr(em, em->ck->defs[x->a].tok, name);
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                count++;
            }
            ebuf_printf(
                b,
                "    if (p[0] >= %uu) {\n        return 0;\n    }\n    switch (p[0]) {\n",
                count);
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next, i++) {
                int any = 0;
                for (uint32_t p = at(em, v)->a; p != 0; p = at(em, p)->next) {
                    any |= needs_ok(em, field_type(em->ck, p), 0);
                }
                if (!any) {
                    continue;
                }
                ebuf_printf(b, "    case %u:\n", i);
                tok_cstr(em, at(em, v)->tok, vn);
                for (uint32_t p = at(em, v)->a; p != 0; p = at(em, p)->next) {
                    snprintf(
                        at_,
                        sizeof at_,
                        "p + __builtin_offsetof(struct T_%s, u.%s.f_%s)",
                        name,
                        vn,
                        tok_cstr(em, at(em, p)->tok, fn));
                    ok_part(em, b, "        ", field_type(em->ck, p), at_);
                }
                ebuf_printf(b, "        break;\n");
            }
            ebuf_printf(b, "    default: break;\n    }\n    return 1;\n");
            return;
        }
        default: ebuf_printf(b, "    return 1;\n"); return;
    }
}

/* g_ok_<tname>(p, base, n): whether the bytes at p, inside the n at base,
 * are a value of t. Emitted once per type into the declarations, after
 * the functions of the types it holds. */
static const char* ok_fn(struct emitter* em, uint32_t t, char* buf) {
    const struct type* x = ty(em, t);
    char               tn[CX_MAX];
    char               inner[CX_MAX];
    snprintf(buf, CX_MAX, "g_ok_%s", tname(em, t, tn));
    if (em->okfn[t]) {
        return buf;
    }
    em->okfn[t] = 1;
    /* the inner functions first */
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                uint32_t fields = body->kind == N_REC ? v : at(em, v)->a;
                for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
                    if (needs_ok(em, field_type(em->ck, p), 0)) {
                        ok_fn(em, field_type(em->ck, p), inner);
                    }
                }
                if (body->kind == N_REC) {
                    break;
                }
            }
            break;
        }
        case TY_OPT:
        case TY_FIX:
        case TY_BOUND:
            if (ty(em, x->a)->kind != TY_LINK && needs_ok(em, x->a, 0)) {
                ok_fn(em, x->a, inner);
            }
            break;
        default: break;
    }
    struct ebuf* b = &em->decls;
    ebuf_printf(
        b,
        "static int %s(const uint8_t* p, const uint8_t* base, int64_t n) {\n"
        "    (void)base;\n"
        "    (void)n;\n",
        buf);
    ok_body(em, b, t);
    ebuf_printf(b, "}\n");
    return buf;
}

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
        ok_fn(em, x->kind == TY_ARR ? x->a : t, ok);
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

/* The handles of t, a part of the message type whose C type is ct, at the
 * member path, as descriptor entries into the declarations; the count is
 * returned. A handle counts where lang/stacks.c's desc_walk let it: in a
 * rec before any variable-size field, a fix, an opt of a handle. opt is the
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
                if (varsize(em, ft)) {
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

/* The message table (lang/crt.c, lang/crtsv.c): g_caps, every type's
 * descriptor entries; g_msgs, by tag, a type's size or its element's and
 * where its entries are; g_msg_ok, the type's check by tag. A type that
 * crosses no Channel of sv is all zero and never ok. */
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
        if (msg_sv_ok(em, t, elem, 0) && elem[0] == 0) {
            (void)caps_walk(em, ctype(em, t, cb), t, "", NULL, 0); /* its channels' types met */
        }
    }
    b->len = mark; /* nothing of that walk is kept: the table is written below */
    for (uint32_t i = 0; i < st->msg_count; i++) {
        if (msg_sv_ok(em, st->msgs[i].type, elem, 0)) {
            check_fn(em, st->msgs[i].type, fn); /* the checks' definitions, before the table */
        }
    }
    ebuf_put(
        b,
        "\n/* The message types (lang.md 3). g_caps: the handles of each, in order: the\n"
        " * bytes from the value's start to the handle, to the tag of the opt it is\n"
        " * in plus one (0: not in one), the message type of a channel's values, and\n"
        " * what the handle is. */\n"
        "enum { G_K_W = 1, G_K_R, G_K_CAP }; /* a wchan, an rchan, a Memory or Cell capability */\n"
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
        if (msg_sv_ok(em, t, elem, 0) && elem[0] == 0) {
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
        " * Channel of sv is 0 and never ok. */\n"
        "struct g_msgt {\n"
        "    int64_t  size;\n"
        "    int64_t  elem;\n"
        "    uint32_t caps;\n"
        "    uint32_t ncaps;\n"
        "};\n"
        "\n"
        "static const struct g_msgt g_msgs[] = {\n"
        "    { 0, 0, 0, 0 },\n");
    for (uint32_t i = 0; i < st->msg_count; i++) {
        uint32_t t = st->msgs[i].type;
        type_str(em->ck, t, tn);
        if (!msg_sv_ok(em, t, elem, 0)) {
            ebuf_printf(b, "    { 0, 0, 0, 0 }, /* %u: %s */\n", i + 1, tn);
        } else if (elem[0] != 0) {
            ebuf_printf(b, "    { 0, %s, 0, 0 }, /* %u: %s */\n", elem, i + 1, tn);
        } else {
            ebuf_printf(
                b,
                "    { (int64_t)sizeof(%s), 0, %u, %u }, /* %u: %s */\n",
                ctype(em, t, cb),
                first[i],
                count[i],
                i + 1,
                tn);
        }
    }
    ebuf_put(
        b,
        "};\n"
        "\n"
        "static int g_msg_ok(uint32_t tag, const uint8_t* p, int64_t n) {\n"
        "    switch (tag) {\n");
    for (uint32_t i = 0; i < st->msg_count; i++) {
        if (msg_sv_ok(em, st->msgs[i].type, elem, 0)) {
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

/* The view byte of an argument: a view, or a fix, bound, arr or vec of bytes. */
static void view_arg(struct emitter* em, uint32_t a, char* out) {
    uint32_t view = type_new(em->ck, TY_VIEW, TY_BYTE, 0);
    char     v[CX_MAX];
    xemit(em, a, v);
    coerce(em, v, ntype(em, a), view, out);
}

/* endpoint T: the boot channel's record as both handles (lang.md 4: a wchan
 * T to the peer, an rchan T from it). A cell with no boot channel ends with
 * a message, as memcreate's failure does. */
void xendpoint(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    char     elem[CX_MAX];
    char     h[CX_MAX];
    char     init[64];
    strcpy(out, "0");
    if (t == TY_ERR || ty(em, t)->kind != TY_TUPLE) {
        return;
    }
    uint32_t msg = ty(em, ty(em, ty(em, t)->a)->a)->a; /* the wchan's element */
    if (!msg_sv_ok(em, msg, elem, 1)) {
        return;
    }
    /* Decision: the boot channel has one message type in a program, so that
     * its record can be made before main runs, with that type's check
     * (lang/crtsv.c g_boot_start): what the peer sent before the program's
     * first use of the endpoint is kept, not met by a record of no type. */
    if (em->boot_tag == 0) {
        em->boot_tag = msg_tag(em, msg);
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

/* decode T bytes -> opt T: Some of the value when the bytes are one. */
void xdecode(struct emitter* em, uint32_t n, char* out) {
    uint32_t t = ntype(em, n);
    uint32_t a = at(em, n)->b;
    char     v[CX_MAX];
    char     fn[CX_MAX];
    char     buf[TYPE_STR_MAX];
    strcpy(out, "0");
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
    if (varsize(em, elem)) {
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
    temp_new(em, t, out);
    eline(em, "memset(&%s, 0, sizeof %s);", out, out);
    eline(em, "if (%s(%s.data, %s.len)) {", fn, v, v);
    em->indent++;
    eline(em, "memcpy(&%s.v, %s.data, sizeof %s.v);", out, v, out);
    eline(em, "%s.tag = 1;", out);
    em->indent--;
    eline(em, "} else {");
    em->indent++;
    eline(em, "g_malformed++;");
    eclose(em);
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
    if (varsize(em, t)) {
        snprintf(src, sizeof src, "%s", v);
        size_expr(em, t, v, sz);
    } else {
        char tmp[CX_MAX];
        temp_init(em, t, v, tmp);
        snprintf(src, sizeof src, "&%s", tmp);
        snprintf(sz, sizeof sz, "(int64_t)sizeof %s", tmp);
    }
    eline(em, "%s->len = %s;", dst, sz);
    eline(em, "memcpy(%s + 1, %s, (size_t)%s->len);", dst, src, dst);
}

/* sendraw ch bytes gift -> bool: the bytes and a READ clone of the gift, a
 * Memory capability (lang/call.c check_gift), on the channel; the binding
 * the gift came from is dead after (lang.md 4), its handle and mapping the
 * giver's still. */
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
    xemit(em, ch, c);
    view_arg(em, msg, v);
    xemit(em, gift, g);
    coerce(em, g, ntype(em, gift), any, g);
    snprintf(
        init,
        sizeof init,
        "g_sendraw(%s, (const void*)%s.data, %s.len, %s.tag ? %s.v : 0)",
        c,
        v,
        v,
        g,
        g);
    temp_c(em, "int", init, r);
    consume(em, gift);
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
 * is a release, see the head). */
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
    view_arg(em, b, v);
    xemit(em, off, o);
    xemit(em, val, x);
    temp_init(em, t, x, tmp);
    snprintf(size, sizeof size, "sizeof %s", tmp);
    bytes_check(em, v, o, size, "store out of bounds");
    eline(em, "__asm__ volatile(\"dmb ish\" ::: \"memory\");");
    eline(em, "memcpy(%s.data + %s, &%s, sizeof %s);", v, o, tmp, tmp);
}

/* load T bytes off -> T: the number at off. */
void xload(struct emitter* em, uint32_t n, char* out) {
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
    view_arg(em, b, v);
    xemit(em, a, o);
    temp_new(em, t, out);
    snprintf(size, sizeof size, "sizeof %s", out);
    bytes_check(em, v, o, size, "load out of bounds");
    eline(em, "memcpy(&%s, %s.data + %s, sizeof %s);", out, v, o, out);
}

/* sha256 bytes -> fix 32 byte: lib/sha256.c, linked into every app. */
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
