/* lang/emit.c: the C emission of the Garden app language (docs/lang_plan.md
 * A4): the driver, the three output regions (types, declarations, code),
 * the C declaration of every type the program uses, the function
 * instances as C functions, the scopes and the frames. lang/cexpr.c and
 * lang/ccall.c write the bodies.
 *
 * The emitted file includes cell/sys.h and cell/cell.h, defines cell_main
 * and cell_stack_count, and uses nothing the runtime does not provide, the
 * C compiler's own calls included (memmove, cell/mem.c): the Makefile's
 * _build/lang-link.ok links every program of lang/test.sh with the runtime
 * to hold it to that. It has no undefined
 * behavior by construction: checked arithmetic with __builtin_*_overflow,
 * a checked divisor, every index bounds-checked, every value assigned
 * before it is read, no pointer arithmetic the checker has not bounded.
 * A failed check writes one line and takes the brk #0 path cell_assert
 * takes, so the fault record's ELR names the site.
 *
 * A variable-size value (lang/stacks.c: sized or growable) lives on a data
 * stack (docs/lang.md 3, docs/stacks.md) and is reached through a pointer
 * to its fixed prefix; lang/cstack.c builds, copies and grows them. A
 * program that uses concurrency (lang/co.c) gets the scheduler of
 * lang/crt.c, and each coroutine root is a state machine over a frame
 * (lang/cco.c): inside one, every variable declared here is a field of
 * that frame, and a root spawn coro starts reaches its data stacks through the
 * base its frame holds. A binding that holds a handle (lang/stacks.c
 * has_handle) owns it: its scope's exit drops what it still holds, with a
 * flag per binding that a move sets (lang.md 4, "Handles are
 * single-owner"), and a value holding handles drops through a generated
 * g_drop function per type.
 *
 * Names are deterministic: a type by its structure (g_opt_int,
 * g_fix4_byte, struct T_Item), an instance by its function and its number
 * among the function's instances (f_I2_fold), a local by its name and its
 * frame (v_x_3), a second one in a coroutine's frame by a counter too
 * (D1_v_x_3), a temporary by a per-function counter (t7). A name longer
 * than 32 bytes is in them by its short form (tok_cstr). A name can end
 * in anything, _2 as well, so what tells two of them apart is before it,
 * a capital that begins no function's name and no other field's. Nothing
 * is iterated in address order. Decisions where the plan leaves a choice
 * open are marked "Decision:". */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"
#include "lang/layout.h"

static const struct node* at(const struct emitter* em, uint32_t n) {
    return &em->ck->u->nodes[n];
}

static const struct type* ty(const struct emitter* em, uint32_t t) {
    return &em->ck->types[t];
}

/* ---- output ----------------------------------------------------------- */

#define LINE_MAX 2048u /* one emitted line: a few CX_MAX expressions and text */

static void buf_put(struct ebuf* b, const char* s, uint32_t n) {
    if (b->len + n > b->max) {
        b->overflow = 1;
        return;
    }
    memcpy(b->s + b->len, s, n);
    b->len += n;
}

static void buf_vprintf(struct ebuf* b, const char* fmt, va_list ap) {
    char tmp[LINE_MAX];
    int  n = vsnprintf(tmp, sizeof tmp, fmt, ap);
    if (n < 0 || (uint32_t)n >= sizeof tmp) {
        b->overflow = 1; /* a line is bounded by its expressions' CX_MAX */
        return;
    }
    buf_put(b, tmp, (uint32_t)n);
}

void ebuf_printf(struct ebuf* b, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    buf_vprintf(b, fmt, ap);
    va_end(ap);
}

void ebuf_put(struct ebuf* b, const char* s) {
    buf_put(b, s, (uint32_t)strlen(s));
}

void eput(struct emitter* em, const char* s) {
    buf_put(&em->code, s, (uint32_t)strlen(s));
}

void eprintf(struct emitter* em, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    buf_vprintf(&em->code, fmt, ap);
    va_end(ap);
}

void eline(struct emitter* em, const char* fmt, ...) {
    /* Keep generated C readable without spending the function buffer on
     * leading whitespace in deeply nested coroutine bodies. */
    for (uint32_t i = 0; i < em->indent && i < 8; i++) {
        buf_put(&em->code, "\t", 1);
    }
    va_list ap;
    va_start(ap, fmt);
    buf_vprintf(&em->code, fmt, ap);
    va_end(ap);
    buf_put(&em->code, "\n", 1);
}

void eopen(struct emitter* em) {
    eline(em, "{");
    em->indent++;
}

void eclose(struct emitter* em) {
    em->indent--;
    eline(em, "}");
}

/* ---- names and messages ------------------------------------------------ */

/* The number of the long name tok spells: its slot in the set of them,
 * which holds a token that spells it, 0 for none, as no name is token 0.
 * Decision: the slot rather than that token's index, which a change
 * anywhere before it in the source tree moves, so that a program's C
 * changes only with the program. */
static uint32_t long_name(struct emitter* em, uint32_t tok) {
    const char* s = tok_text(em->ck, tok);
    uint32_t    len = em->ck->u->toks[tok].len;
    uint32_t    h = 2166136261u;
    for (uint32_t i = 0; i < len; i++) {
        h = (h ^ (uint8_t)s[i]) * 16777619u;
    }
    /* Bound: the set never fills (LONG_NAMES_SLOTS), so a turn finds the name or an empty slot. */
    for (uint32_t i = 0; i < LONG_NAMES_SLOTS; i++) {
        uint32_t  k = (h + i) & (LONG_NAMES_SLOTS - 1);
        uint32_t* slot = &em->long_names[k];
        if (*slot == 0) {
            *slot = tok;
        }
        if (tok_eq(em->ck, *slot, tok)) {
            return k;
        }
    }
    return 0; /* unreachable */
}

const char* tok_cstr(struct emitter* em, uint32_t tok, char* buf) {
    const char* s = tok_text(em->ck, tok);
    uint32_t    len = em->ck->u->toks[tok].len;
    if (len <= CWORD_MAX) {
        memcpy(buf, s, len);
        buf[len] = 0;
    } else {
        snprintf(buf, CWORD_MAX + 1, "_%u_%.24s", long_name(em, tok), s);
    }
    return buf;
}

const char* def_cstr(struct emitter* em, uint32_t d, char* buf) {
    const struct def* def = &em->ck->defs[d];
    char              name[CWORD_MAX + 1];
    if (def->same == 0) {
        return tok_cstr(em, def->tok, buf);
    }
    snprintf(buf, CNAME_MAX, "%u_%s", def->same + 1, tok_cstr(em, def->tok, name));
    return buf;
}

/* A refusal is printed once per code, place and message, since a refused
 * type is met wherever a value of it is declared, passed or read. The
 * table is open-addressed and full means every later refusal prints. */
void refuse(struct emitter* em, int code, const char* kind, const char* fmt, ...) {
    char    msg[512];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof msg, fmt, ap);
    va_end(ap);
    uint32_t h = 2166136261u ^ (uint32_t)code ^ em->ck->def * 2654435761u ^ em->ck->stmt * 40503u;
    for (const char* c = msg; *c != 0; c++) {
        h = (h ^ (uint8_t)*c) * 16777619u;
    }
    h = h != 0 ? h : 1;
    for (uint32_t i = 0; i < REFUSALS_MAX; i++) {
        uint32_t* slot = &em->seen[(h + i) & (REFUSALS_MAX - 1)];
        if (*slot == h) {
            return;
        }
        if (*slot == 0) {
            *slot = h;
            break;
        }
    }
    check_error(em->ck, code, kind, "%s", msg);
}

void fail_line(struct emitter* em, const char* what) {
    uint32_t    d = em->ck->def;
    int         len = d != 0 ? tok_len(em->ck, em->ck->defs[d].tok) : 1;
    const char* name = d != 0 ? tok_text(em->ck, em->ck->defs[d].tok) : "?";
    eline(em, "G_FAIL(\"%.*s:%u %s\\n\");", len, name, em->ck->stmt, what);
}

/* ---- types ------------------------------------------------------------- */

static const char* const scalar_c[TY_CELL + 1] = {
    [TY_INT] = "int64_t",  [TY_BYTE] = "uint8_t", [TY_FLOAT] = "double", [TY_BOOL] = "uint8_t",
    [TY_I8] = "int8_t",    [TY_I16] = "int16_t",  [TY_I32] = "int32_t",  [TY_U16] = "uint16_t",
    [TY_U32] = "uint32_t", [TY_U64] = "uint64_t", [TY_F32] = "float",    [TY_CELL] = "int64_t",
};

static const char* const scalar_word[TY_CELL + 1] = {
    [TY_INT] = "int", [TY_BYTE] = "byte", [TY_FLOAT] = "float", [TY_BOOL] = "bool",
    [TY_I8] = "i8",   [TY_I16] = "i16",   [TY_I32] = "i32",     [TY_U16] = "u16",
    [TY_U32] = "u32", [TY_U64] = "u64",   [TY_F32] = "f32",     [TY_CELL] = "cell",
};

static void sappend(char* buf, uint32_t max, const char* fmt, ...) {
    uint32_t len = (uint32_t)strlen(buf);
    va_list  ap;
    va_start(ap, fmt);
    if (len < max) {
        vsnprintf(buf + len, max - len, fmt, ap);
    }
    va_end(ap);
}

/* The structural name of t inside a C name: a scalar's word, a definition's
 * name, a constructor word and its argument joined by "_", an arr or a
 * buffer with a count with it, a tuple with its arity and, before each
 * part, the part's length: "opt_ref_Item", "fix4_byte", "tup2_3_int_4_Item".
 * Prefix words of fixed arity, so the name is unique: a definition's, which
 * may hold "_" and any of those words, ends where the whole name does, or,
 * in a tuple, where the length says. Cut at max bytes (tname). Decision:
 * the names are the checker's kinds' (TY_VEC, TY_FIX and TY_BOUND,
 * lang/check.h), not the words that write them: "vec_" for a buffer,
 * "fix4_" for an arr 4 and "bound4_" for a buffer 4. A prog's T is in it
 * too, "opt_prog_arr_byte", though a prog is one C type whatever its T
 * (ctype): two types that hold a prog are two names. */
static void tname_in(struct emitter* em, uint32_t t, char* buf, uint32_t max, uint32_t depth) {
    const struct type* x = ty(em, t);
    char               tmp[CNAME_MAX];
    if (depth > PARSE_DEPTH_MAX) {
        return;
    }
    switch (x->kind) {
        case TY_UNIT:   sappend(buf, max, "unit"); return;
        case TY_REC:
        case TY_ENUM:   sappend(buf, max, "%s", def_cstr(em, x->a, tmp)); return;
        case TY_OPT:    sappend(buf, max, "opt_"); break;
        case TY_REF:    sappend(buf, max, "ref_"); break;
        case TY_OBJ:    sappend(buf, max, "obj_"); break;
        case TY_OPEN:   sappend(buf, max, "opened_"); break;
        case TY_LINK:   sappend(buf, max, "link_"); break;
        case TY_VIEW:   sappend(buf, max, "view_"); break;
        case TY_SLICE:  sappend(buf, max, "slice_"); break;
        case TY_ARR:    sappend(buf, max, "arr_"); break;
        case TY_VEC:    sappend(buf, max, "vec_"); break;
        case TY_PACKED: sappend(buf, max, "packed_"); break;
        case TY_FIX:    sappend(buf, max, "fix%u_", x->b); break;
        case TY_BOUND:  sappend(buf, max, "bound%u_", x->b); break;
        case TY_CAP:    /* the kind in the name: opt cap Memory and opt cap Any are two structs */
            sappend(
                buf,
                max,
                x->a == CAP_MEMORY      ? "capmem"
                : x->a == CAP_CHANNEL   ? "capchan"
                : x->a == CAP_DISPLAY   ? "capdisp"
                : x->a == CAP_INSTANCE  ? "capinstance"
                : x->a == CAP_MAILBOX   ? "capmailbox"
                : x->a == CAP_SPACE     ? "capspace"
                : x->a == CAP_CLIPBOARD ? "capclip"
                : x->a == CAP_INPUT
                    ? "capinput"
                    : "cap");
            return;
        case TY_WCHAN:   sappend(buf, max, "wchan_"); break;
        case TY_RCHAN:   sappend(buf, max, "rchan_"); break;
        case TY_TASK:    sappend(buf, max, "task_"); break;
        case TY_PROGRAM: sappend(buf, max, "capprog_"); break;
        case TY_PROG:    sappend(buf, max, "prog_"); break;
        case TY_TUPLE:   {
            char part[CX_MAX];
            sappend(buf, max, "tup%u", count_types(em->ck, x->a));
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b) {
                part[0] = 0;
                tname_in(em, ty(em, l)->a, part, sizeof part, depth + 1);
                sappend(buf, max, "_%u_%s", (uint32_t)strlen(part), part);
            }
            return;
        }
        default:
            sappend(buf, max, "%s", x->kind <= TY_CELL ? scalar_word[x->kind] : "none");
            return;
    }
    tname_in(em, x->a, buf, max, depth + 1);
}

/* A structural name longer than TNAME_MAX, one tname_in cut among them, is
 * "t7" instead, 7 the type's id, which no structural name spells. */
const char* tname(struct emitter* em, uint32_t t, char* buf) {
    buf[0] = 0;
    tname_in(em, t, buf, CX_MAX, 0);
    if (strlen(buf) > TNAME_MAX) {
        snprintf(buf, CX_MAX, "t%u", t);
    }
    return buf;
}

int varsize(struct emitter* em, uint32_t t) {
    return t != TY_ERR && is_varsize(em->st, t);
}

/* The later-step types, refused where a value of one would be declared,
 * with the step that brings them (lang.md 5). */
int type_refused(struct emitter* em, uint32_t t) {
    const struct type* x = ty(em, t);
    switch (x->kind) {
        case TY_CELL:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:
        case TY_PROG:   return 0;
        case TY_OPT:
        case TY_REF:
        case TY_LINK:
        case TY_VIEW:
        case TY_SLICE:
        case TY_FIX:
        case TY_ARR:
        case TY_VEC:
        case TY_BOUND:
        case TY_PACKED: return type_refused(em, x->a);
        case TY_TUPLE:
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b) {
                if (type_refused(em, ty(em, l)->a)) {
                    return 1;
                }
            }
            return 0;
        default: return 0;
    }
}

static void type_decl(struct emitter* em, uint32_t t);

/* The last field of a field list, 0 for none. */
static uint32_t last_field(struct emitter* em, uint32_t fields) {
    uint32_t last = 0;
    for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
        last = p;
    }
    return last;
}

/* The size function of a variable-size rec, enum or packed enum: the
 * offset of its one variable-size part, which lang/stacks.c made the last
 * field, plus that part's size; a packed value is the enum's layout cut at
 * the end of the live variant (Decision: so that a packed value is read
 * through the enum's struct, as a value of the enum is, and converted from
 * one by a copy of this many bytes). A fixed-size variant of a variable-
 * size enum is the whole struct, every byte of which a construction
 * writes. */
static void size_fn_def(struct emitter* em, uint32_t t, uint32_t e) {
    const struct node* body = at(em, at(em, em->ck->defs[ty(em, e)->a].node)->a);
    int                packed = t != e;
    char               name[40];
    char               tn[CX_MAX];
    char               fn[CX_MAX];
    char               vn[40];
    def_cstr(em, ty(em, e)->a, name);
    ebuf_printf(
        &em->types,
        "static inline __attribute__((unused)) int64_t g_size_%s(const struct T_%s* p) {\n",
        tname(em, t, tn),
        name);
    if (body->kind == N_REC) {
        uint32_t last = last_field(em, body->a);
        ebuf_printf(
            &em->types,
            "    return (int64_t)__builtin_offsetof(struct T_%s, f_%s) + g_size_%s(&p->f_%s);\n}\n",
            name,
            tok_cstr(em, at(em, last)->tok, fn),
            tname(em, field_type(em->ck, last), tn),
            fn);
        return;
    }
    ebuf_printf(&em->types, "    switch (p->tag) {\n");
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
        unsigned long long tag = variant_tag(em->ck->u, v);
        uint32_t           last = last_field(em, at(em, v)->a);
        tok_cstr(em, at(em, v)->tok, vn);
        if (last == 0) {
            if (packed) {
                ebuf_printf(&em->types, "    case %lluu: return sizeof p->tag;\n", tag);
            }
            continue;
        }
        uint32_t lt = field_type(em->ck, last);
        tok_cstr(em, at(em, last)->tok, fn);
        if (varsize(em, lt)) {
            ebuf_printf(
                &em->types,
                "    case %lluu: return (int64_t)__builtin_offsetof(struct T_%s, u.%s.f_%s) + "
                "g_size_%s(&p->u.%s.f_%s);\n",
                tag,
                name,
                vn,
                fn,
                tname(em, lt, tn),
                vn,
                fn);
        } else if (packed) {
            ebuf_printf(
                &em->types,
                "    case %lluu: return (int64_t)__builtin_offsetof(struct T_%s, u) + "
                "(int64_t)sizeof(p->u.%s);\n",
                tag,
                name,
                vn);
        }
    }
    ebuf_printf(&em->types, "    default: return (int64_t)sizeof(struct T_%s);\n    }\n}\n", name);
}

/* The front end's layout of a rec a constant may be of (lang/layout.c),
 * held to the C compiler's: its size, its alignment and each field's
 * offset, asserted where the struct is declared, so that every program
 * compiled with such a rec checks the layout a constant is folded in.
 * Static assertions emit no code. */
static void layout_asserts(struct emitter* em, uint32_t t, uint32_t fields, const char* name) {
    struct rec_layout l;
    if (!rec_layout(em->ck, t, &l)) {
        return;
    }
    ebuf_printf(
        &em->types,
        "_Static_assert(sizeof(struct T_%s) == %u && _Alignof(struct T_%s) == %u, "
        "\"lang/layout.c: %s\");\n",
        name,
        l.size,
        name,
        l.align,
        name);
    uint32_t i = 0;
    for (uint32_t p = fields; p != 0; p = at(em, p)->next, i++) {
        char fname[40];
        ebuf_printf(
            &em->types,
            "_Static_assert(__builtin_offsetof(struct T_%s, f_%s) == %u, \"lang/layout.c: %s\");\n",
            name,
            tok_cstr(em, at(em, p)->tok, fname),
            l.offset[i],
            name);
    }
}

/* What a copy of a holder does with one part p of type t of the value at
 * s, the copy d (lang/stacks.c is_holder): a slice's elements kept behind
 * d's top, a holder's slices the same, anything else nothing, since the
 * bytes were copied. */
static void hkeep_part(
    struct emitter* em, uint32_t t, const char* d, const char* s, const char* indent) {
    char cb[CX_MAX];
    char tn[CX_MAX];
    if (ty(em, t)->kind == TY_SLICE) {
        ebuf_printf(
            &em->types,
            "%sg_slice_keep(&%s, &%s, (int64_t)sizeof(%s), tail);\n",
            indent,
            d,
            s,
            ctype(em, ty(em, t)->a, cb));
    } else if (is_holder(em->st, t)) {
        ebuf_printf(&em->types, "%sg_hkeep_%s(&%s, &%s, tail);\n", indent, tname(em, t, tn), d, s);
    }
}

/* A holder's functions (lang.md 3, "Slices"; lang/emit.c slice_decl):
 * g_hkeep_T, after the bytes of a rec or an arr n T at s were copied to d,
 * puts each slice's elements behind d's top; g_hcopy_T copies the value
 * at s to d, the record or the buffer and the live elements alone, which
 * is every copy of a holder, a let, a push, an assignment, an argument
 * and a result. A buffer's copy starts its second part over, since d is
 * a whole new buffer; any other holder's goes behind d's top, which its
 * maker set (held_init), or which an outer holder has. g_pack_T walks the
 * same live fields into a compact wire tail with a SYS_MSG_MAX bound. */
static void holder_fns(struct emitter* em, uint32_t t) {
    const struct type* x = ty(em, t);
    char               tn[CX_MAX];
    char               cb[CX_MAX];
    char               ec[CX_MAX];
    char               d[CX_MAX];
    char               s[CX_MAX];
    if (!is_holder(em->st, t)) {
        return;
    }
    tname(em, t, tn);
    ctype(em, t, cb);
    if (x->kind == TY_VEC) {
        ctype(em, x->a, ec);
        ebuf_printf(
            &em->types,
            "static __attribute__((unused)) void g_hcopy_%s(%s* d, const %s* s) {\n"
            "    if (d == s) {\n"
            "        return;\n"
            "    }\n"
            "    g_held_init(d, (uint64_t)(uintptr_t)d - 8 + G_HELD_SPLIT);\n"
            "    struct g_wire_tail* tail = 0;\n"
            "    if ((uint64_t)s->len > g_rows_room(d) / sizeof(%s)) G_FAIL(\"buffer past its "
            "region\\n\");\n"
            "    d->len = s->len;\n"
            "    memcpy(d + 1, s + 1, (size_t)s->len * sizeof(%s));\n"
            "    for (int64_t i = 0; i < s->len; i++) {\n",
            tn,
            cb,
            cb,
            ec,
            ec);
        snprintf(d, sizeof d, "((%s*)(d + 1))[i]", ec);
        snprintf(s, sizeof s, "((const %s*)(s + 1))[i]", ec);
        hkeep_part(em, x->a, d, s, "        ");
        ebuf_printf(&em->types, "    }\n}\n");
        return;
    }
    ebuf_printf(
        &em->types,
        "static __attribute__((unused)) void g_hkeep_%s(%s* d, const %s* s, struct g_wire_tail* "
        "tail) {\n",
        tn,
        cb,
        cb);
    if (x->kind == TY_FIX) {
        ebuf_printf(&em->types, "    for (uint32_t i = 0; i < %uu; i++) {\n", x->b);
        hkeep_part(em, x->a, "d->a[i]", "s->a[i]", "        ");
        ebuf_printf(&em->types, "    }\n");
    } else if (x->kind == TY_OPT) {
        ebuf_put(&em->types, "    if (s->tag) {\n");
        hkeep_part(em, x->a, "d->v", "s->v", "        ");
        ebuf_put(&em->types, "    }\n");
    } else {
        uint32_t fields = at(em, at(em, em->ck->defs[x->a].node)->a)->a;
        for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
            char fname[40];
            tok_cstr(em, at(em, p)->tok, fname);
            snprintf(d, sizeof d, "d->f_%s", fname);
            snprintf(s, sizeof s, "s->f_%s", fname);
            hkeep_part(em, field_type(em->ck, p), d, s, "    ");
        }
    }
    ebuf_printf(
        &em->types,
        "}\n"
        "static __attribute__((unused)) void g_hcopy_%s(void* dst, const void* src) {\n"
        "    %s* d = dst;\n"
        "    const %s* s = src;\n"
        "    if (d == s) {\n"
        "        return;\n"
        "    }\n"
        "    memcpy(d, s, sizeof *d);\n"
        "    g_hkeep_%s(d, s, 0);\n"
        "}\n",
        tn,
        cb,
        cb,
        tn);
    if (slice_message(em->st, t)) {
        ebuf_printf(
            &em->types,
            "static __attribute__((unused)) int64_t g_pack_%s(void* dst, const %s* src) {\n"
            "    if (sizeof *src > SYS_MSG_MAX) return -1;\n"
            "    struct g_wire_tail tail = { dst, sizeof *src };\n"
            "    memcpy(dst, src, sizeof *src);\n"
            "    g_hkeep_%s(dst, src, &tail);\n"
            "    return (int64_t)tail.used;\n"
            "}\n",
            tn,
            cb,
            tn);
    }
}

/* A rec as a struct of its fields in declaration order, an enum as a byte
 * tag, or a tag of the type it names, and a union of its variants' fields
 * (lang.md 3, "What the compiler settles"): C's natural alignment
 * reproduces the layout of lang/stacks.c.
 * Decision: a variant without fields has no union member, an enum whose
 * variants have none has no union, and a rec without fields gets one
 * padding byte, since C11 has no empty struct. A variable-size field is
 * the last and is its fixed prefix here: an arr or buffer its length, with
 * the elements following the struct in memory. */
static void type_decl_def(struct emitter* em, uint32_t t) {
    const struct type* x = ty(em, t);
    const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
    char               name[40];
    char               cb[CX_MAX];
    def_cstr(em, x->a, name);
    /* The field types first, so their declarations come before this one. */
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
        uint32_t fields = body->kind == N_REC ? v : at(em, v)->a;
        for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
            ctype(em, field_type(em->ck, p), cb);
        }
        if (body->kind == N_REC) {
            break;
        }
    }
    ebuf_printf(&em->types, "struct T_%s {\n", name);
    if (body->kind == N_REC) {
        if (body->a == 0) {
            ebuf_printf(&em->types, "    uint8_t pad;\n");
        }
        for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
            char fname[40];
            ebuf_printf(
                &em->types,
                "    %s f_%s;\n",
                ctype(em, field_type(em->ck, p), cb),
                tok_cstr(em, at(em, p)->tok, fname));
        }
        ebuf_printf(&em->types, "};\n");
        layout_asserts(em, t, body->a, name);
        if (is_resized(em->st, t)) {
            size_fn_def(em, t, t);
        }
        holder_fns(em, t);
        return;
    }
    ebuf_printf(
        &em->types, "    %s tag;\n", body->b ? ctype(em, type_enum_tag(em->ck, t), cb) : "uint8_t");
    int any = 0;
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
        any |= at(em, v)->a != 0;
    }
    if (any) {
        ebuf_printf(&em->types, "    union {\n");
        for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
            if (at(em, v)->a == 0) {
                continue;
            }
            ebuf_printf(&em->types, "        struct {");
            for (uint32_t p = at(em, v)->a; p != 0; p = at(em, p)->next) {
                char fname[40];
                ebuf_printf(
                    &em->types,
                    " %s f_%s;",
                    ctype(em, field_type(em->ck, p), cb),
                    tok_cstr(em, at(em, p)->tok, fname));
            }
            ebuf_printf(&em->types, " } %s;\n", tok_cstr(em, at(em, v)->tok, name));
        }
        ebuf_printf(&em->types, "    } u;\n");
    }
    ebuf_printf(&em->types, "};\n");
    if (varsize(em, t)) {
        size_fn_def(em, t, t);
    }
}

/* The declaration of t, once, after those of the types it holds. */
static void type_decl(struct emitter* em, uint32_t t) {
    const struct type* x = ty(em, t);
    char               name[CX_MAX];
    char               cb[CX_MAX];
    if (em->tdone[t]) {
        return;
    }
    em->tdone[t] = 1;
    tname(em, t, name);
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: type_decl_def(em, t); return;
        case TY_OPT:
            /* an opt of a value: a byte tag and the value (lang.md 3) */
            ebuf_printf(
                &em->types,
                "typedef struct { uint8_t tag; %s v; } g_%s;\n",
                ctype(em, x->a, cb),
                name);
            if (is_holder(em->st, t)) {
                holder_fns(em, t);
            } else if (varsize(em, t)) {
                char en[CX_MAX];
                ebuf_printf(
                    &em->types,
                    "static inline __attribute__((unused)) int64_t g_size_%s(const g_%s* p) {\n"
                    "    return (int64_t)__builtin_offsetof(g_%s, v) + g_size_%s(&p->v);\n}\n",
                    name,
                    name,
                    name,
                    tname(em, x->a, en));
            }
            return;
        case TY_ARR:
        case TY_VEC:
            /* the length, then the elements following in memory (lang.md 3) */
            ebuf_printf(
                &em->types,
                "typedef struct { int64_t len; } g_%s;\n"
                "static inline __attribute__((unused)) int64_t g_size_%s(const g_%s* p) {\n"
                "    return 8 + p->len * (int64_t)sizeof(%s);\n}\n",
                name,
                name,
                name,
                ctype(em, x->a, cb));
            holder_fns(em, t);
            return;
        case TY_BOUND:
            /* the length and the capacity inline: fixed-size (lang.md 2) */
            ebuf_printf(
                &em->types,
                "typedef struct { int64_t len; %s b[%u]; } g_%s;\n",
                ctype(em, x->a, cb),
                x->b,
                name);
            return;
        case TY_PACKED:
            ctype(em, x->a, cb);
            size_fn_def(em, t, x->a);
            return;
        case TY_VIEW:
            ebuf_printf(
                &em->types,
                "typedef struct { %s* data; int64_t len; } g_%s;\n",
                ctype(em, x->a, cb),
                name);
            return;
        case TY_FIX:
            ebuf_printf(
                &em->types,
                "typedef struct { %s a[%u]; } g_%s;\n",
                ctype(em, x->a, cb),
                x->b,
                name);
            holder_fns(em, t);
            return;
        case TY_TUPLE: {
            uint32_t i = 0;
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b) {
                ctype(em, ty(em, l)->a, cb);
            }
            ebuf_printf(&em->types, "typedef struct {");
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b, i++) {
                ebuf_printf(&em->types, " %s r%u;", ctype_val(em, ty(em, l)->a, cb), i);
            }
            ebuf_printf(&em->types, " } g_%s;\n", name);
            return;
        }
        default: return;
    }
}

/* A slice (lang.md 3, "Slices"): 16 bytes, the last of them its head. A
 * head below 16 is the short form, that many elements in the bytes before
 * it, the rest zero, so that sixteen zero bytes are the empty slice and
 * the zero value. G_SLICE_KEPT is the long form a holder keeps, its first 8
 * bytes the offset from the slice's own address to its elements, written
 * once behind the holder (lang/cstack.c); G_SLICE_LENT is the form of a
 * local, a parameter, a temporary and a result, a borrow, its first 8
 * bytes the elements' address; G_SLICE_HASH is kept free for an array
 * named by its hash (docs/blobs.md). A long form's other 7 bytes are its
 * count. Decision: the head last, so that the short form's elements begin
 * at the slice's own address, aligned as a field of 8 bytes is; the type
 * may alias anything, since a short form's bytes are read as its
 * elements' type. g_slice_lend makes a borrow of n elements at p, and
 * g_slice_range a borrow of n elements inside s, each esize bytes: a
 * short one's are copied, so that a borrow never points into the 16
 * bytes of a local, which die with it.
 *
 * A holder, a value that keeps slices (lang/stacks.c is_holder), lies on a
 * data stack 8 bytes past its base, and those 8 bytes hold
 * the top of its elements: past the value for a rec or an arr n T, from
 * the stack's second half, G_HELD_SPLIT, for a buffer, whose own elements
 * fill the first. Every holder is the outermost value on its stack or
 * lies inside the one that is, so the stack its address is in finds the
 * top (g_held_top). g_slice_put stores n elements at data into the slice
 * at f: in its 16 bytes when they fit 15, else written behind the top,
 * which moves past them, the slice the offset to them. Nothing is
 * written over: what a slice held before stays, dead, so a borrow taken
 * of it reads what it read. g_slice_borrow is a stored slice as a borrow,
 * and g_slice_keep the slice s of one holder put into d of another, its
 * elements written behind d's top: what a copy of a holder does with each
 * of its slices, so that the copy holds the live elements alone. */
static void slice_decl(struct emitter* em) {
    if (em->slice_decl) {
        return;
    }
    em->slice_decl = 1;
    for (uint32_t i = 0; i < em->ck->prog_count; i++) {
        const struct def* d = &em->ck->defs[em->ck->prog[i]];
        if (d->kind != D_PERSIST || !is_resized(em->st, d->type) || !is_holder(em->st, d->type))
            continue;
        ebuf_put(
            &em->types,
            "#define G_SLICE_OBJECTS 1\n"
            "static uintptr_t g_obj_slice_alloc(const void* field, uint64_t bytes);\n"
            "static uint64_t g_obj_rows_room(const void* p);\n");
        break;
    }
    ebuf_put(
        &em->types,
        "struct __attribute__((may_alias)) g_slice {\n"
        "    uint64_t lo;\n"
        "    uint64_t hi;\n"
        "};\n"
        "#define G_SLICE_KEPT  0x40u\n"
        "#define G_SLICE_LENT  0x80u\n"
        "#define G_SLICE_HASH  0xC0u\n"
        "#define G_SLICE_COUNT 0x00FFFFFFFFFFFFFFull\n"
        "static inline __attribute__((unused)) uint32_t g_slice_head(const struct g_slice* s) {\n"
        "    return (uint32_t)(s->hi >> 56);\n"
        "}\n"
        "static inline __attribute__((unused)) int64_t g_slice_len(const struct g_slice* s) {\n"
        "    uint32_t h = g_slice_head(s);\n"
        "    return h < 16 ? (int64_t)h : (int64_t)(s->hi & G_SLICE_COUNT);\n"
        "}\n"
        "static inline __attribute__((unused)) const void* g_slice_data(const struct g_slice* s) "
        "{\n"
        "    return g_slice_head(s) < 16 ? (const void*)s : (const void*)(uintptr_t)s->lo;\n"
        "}\n"
        "static inline __attribute__((unused)) struct g_slice g_slice_lend(const void* p, int64_t "
        "n) {\n"
        "    struct g_slice s;\n"
        "    s.lo = (uint64_t)(uintptr_t)p;\n"
        "    s.hi = (uint64_t)n | (uint64_t)G_SLICE_LENT << 56;\n"
        "    return s;\n"
        "}\n"
        "static inline __attribute__((unused)) struct g_slice g_slice_range(\n"
        "    const struct g_slice* s, const void* p, int64_t n, int64_t esize) {\n"
        "    if (g_slice_head(s) >= 16) {\n"
        "        return g_slice_lend(p, n);\n"
        "    }\n"
        "    struct g_slice r;\n"
        "    r.lo = 0;\n"
        "    r.hi = 0;\n"
        "    memcpy(&r, p, (size_t)(n * esize));\n"
        "    r.hi |= (uint64_t)n << 56;\n"
        "    return r;\n"
        "}\n"
        "#define G_HELD(k, size) ((void*)((uint8_t*)g_held(k, size) + 8))\n"
        "#define G_HELD_SPLIT (SYS_DATA_STACK_SIZE / 2)\n"
        "static inline __attribute__((unused)) void g_held_init(void* p, uint64_t top) {\n"
        "#ifdef G_SLICE_OBJECTS\n"
        "    if ((uintptr_t)p >= SYS_SPACE_VA) return; /* object allocations survive replacement "
        "and trim */\n"
        "#endif\n"
        "    ((uint64_t*)p)[-1] = (top + 7) & ~(uint64_t)7;\n"
        "}\n"
        "static inline __attribute__((unused)) uint64_t g_rows_room(const void* p) {\n"
        "#ifdef G_SLICE_OBJECTS\n"
        "    if ((uintptr_t)p >= SYS_SPACE_VA) return g_obj_rows_room(p);\n"
        "#endif\n"
        "    (void)p;\n"
        "    return G_HELD_SPLIT - 16;\n"
        "}\n"
        "static inline __attribute__((unused)) uint64_t* g_held_top(const void* p) {\n"
        "    uint64_t a = (uint64_t)(uintptr_t)p;\n"
        "    uint64_t off = a - SYS_DATA_STACK_VA;\n"
        "    if (a < SYS_DATA_STACK_VA || off / SYS_DATA_STACK_STRIDE >= SYS_DATA_STACKS_MAX\n"
        "        || off % SYS_DATA_STACK_STRIDE >= SYS_DATA_STACK_SIZE) {\n"
        "        G_FAIL(\"a slice's holder on no data stack\\n\");\n"
        "    }\n"
        "    return (uint64_t*)(uintptr_t)(a - off % SYS_DATA_STACK_STRIDE);\n"
        "}\n"
        "static __attribute__((unused)) void g_slice_put(\n"
        "    struct g_slice* f, const void* data, int64_t n, int64_t esize) {\n"
        "    uint64_t bytes = (uint64_t)n * (uint64_t)esize;\n"
        "    if (bytes <= 15) {\n"
        "        struct g_slice s;\n"
        "        s.lo = 0;\n"
        "        s.hi = 0;\n"
        "        memcpy(&s, data, (size_t)bytes);\n"
        "        s.hi |= (uint64_t)n << 56;\n"
        "        *f = s;\n"
        "        return;\n"
        "    }\n"
        "    uint64_t at;\n"
        "#ifdef G_SLICE_OBJECTS\n"
        "    if ((uintptr_t)f >= SYS_SPACE_VA) at = g_obj_slice_alloc(f, bytes);\n"
        "    else\n"
        "#endif\n"
        "    {\n"
        "        uint64_t* top = g_held_top(f);\n"
        "        at = *top;\n"
        "        if (bytes > (uintptr_t)top + SYS_DATA_STACK_SIZE - at)\n"
        "            G_FAIL(\"slices past their stack\\n\");\n"
        "        *top = (at + bytes + 7) & ~(uint64_t)7;\n"
        "    }\n"
        "    memcpy((void*)(uintptr_t)at, data, (size_t)bytes);\n"
        "    f->lo = at - (uint64_t)(uintptr_t)f;\n"
        "    f->hi = (uint64_t)n | (uint64_t)G_SLICE_KEPT << 56;\n"
        "}\n"
        "static inline __attribute__((unused)) struct g_slice g_slice_borrow(const struct g_slice* "
        "f) {\n"
        "    if (g_slice_head(f) != G_SLICE_KEPT) {\n"
        "        return *f;\n"
        "    }\n"
        "    return g_slice_lend((const uint8_t*)f + (int64_t)f->lo, (int64_t)(f->hi & "
        "G_SLICE_COUNT));\n"
        "}\n"
        "/* Validate this header before forming a pointer to its elements. tail walks\n"
        " * live extents in field order, starting just past the fixed record. */\n"
        "static inline __attribute__((unused)) const uint8_t* g_slice_wire(\n"
        "    const struct g_slice* s, const uint8_t* base, int64_t n, int64_t* tail, size_t esize) "
        "{\n"
        "    const uint8_t* p = (const uint8_t*)s;\n"
        "    uint32_t form = g_slice_head(s);\n"
        "    uint64_t count = (uint64_t)g_slice_len(s);\n"
        "    if (form < 16) {\n"
        "        if (count > 15 / esize) return 0;\n"
        "        for (size_t i = count * esize; i < 15; i++) if (p[i] != 0) return 0;\n"
        "        return p;\n"
        "    }\n"
        "    int64_t at = (*tail + 7) & ~(int64_t)7;\n"
        "    if (form != G_SLICE_KEPT || count <= 15 / esize || at > n\n"
        "        || s->lo != (uint64_t)(at - (p - base))\n"
        "        || count > (uint64_t)(n - at) / esize) return 0;\n"
        "    for (int64_t i = *tail; i < at; i++) if (base[i] != 0) return 0;\n"
        "    *tail = at + (int64_t)(count * esize);\n"
        "    return base + at;\n"
        "}\n"
        "struct g_wire_tail { uint8_t* base; uint64_t used; };\n"
        "static inline __attribute__((unused)) void g_slice_keep(\n"
        "    struct g_slice* d, const struct g_slice* s, int64_t esize, struct g_wire_tail* tail) "
        "{\n"
        "    if (g_slice_head(s) != G_SLICE_KEPT) {\n"
        "        *d = *s;\n"
        "        return;\n"
        "    }\n"
        "    struct g_slice b = g_slice_borrow(s);\n"
        "    if (!tail) {\n"
        "        g_slice_put(d, g_slice_data(&b), g_slice_len(&b), esize);\n"
        "        return;\n"
        "    }\n"
        "    uint64_t at = (tail->used + 7) & ~(uint64_t)7;\n"
        "    uint64_t n = (uint64_t)g_slice_len(&b);\n"
        "    if (at > SYS_MSG_MAX || n > (SYS_MSG_MAX - at) / (uint64_t)esize) {\n"
        "        /* Preserve the header for move cleanup. Channel admission refuses this size. */\n"
        "        tail->used = SYS_MSG_MAX + 1;\n"
        "        return;\n"
        "    }\n"
        "    memset(tail->base + tail->used, 0, (size_t)(at - tail->used));\n"
        "    memcpy(tail->base + at, g_slice_data(&b), (size_t)n * (size_t)esize);\n"
        "    d->lo = (uintptr_t)(tail->base + at) - (uintptr_t)d;\n"
        "    tail->used = at + n * (uint64_t)esize;\n"
        "}\n");
}

/* The C type of t. An opt of a reference or a view is the reference or
 * view itself, with a null pointer for None (lang.md 3). Decision: bool is
 * uint8_t holding 0 or 1, a capability is its int64_t handle, a counted arr is a
 * struct around the array so that it is copied and returned by value, a
 * link and an opt link are the int32_t offset with 0 for None, a packed
 * enum is the enum's struct; a wchan and an rchan are the int64_t index of their
 * channel in the cell's table and a task the int64_t of its frame's index
 * and generation (lang/crt.c), handles like a capability's, 0 for none; a
 * prog is struct g_prog, the 32 bytes of a code hash. */
const char* ctype(struct emitter* em, uint32_t t, char* buf) {
    const struct type* x = ty(em, t);
    char               name[CX_MAX];
    buf[0] = 0;
    switch (x->kind) {
        case TY_UNIT:
        case TY_NEVER:   strcpy(buf, "void"); return buf;
        case TY_PROGRAM:
        case TY_CAP:
        case TY_WCHAN:
        case TY_RCHAN:
        case TY_TASK:    strcpy(buf, "int64_t"); return buf;
        case TY_OBJ:     strcpy(buf, "struct cell_obj_id"); return buf;
        case TY_OPEN:    strcpy(buf, "int64_t"); return buf;
        case TY_LINK:    strcpy(buf, "int32_t"); return buf;
        case TY_PROG:
            /* a program's code hash, 32 bytes as an arr 32 byte's, one C type
             * whatever the program speaks, which no code depends on */
            if (!em->prog_decl) {
                em->prog_decl = 1;
                ebuf_printf(&em->types, "struct g_prog {\n    uint8_t a[32];\n};\n");
            }
            strcpy(buf, "struct g_prog");
            return buf;
        case TY_SLICE:
            /* Holder copies and wire checks use sizeof the element. */
            ctype(em, x->a, buf);
            slice_decl(em);
            strcpy(buf, "struct g_slice");
            return buf;
        case TY_REF:
            ctype(em, x->a, buf);
            strcat(buf, "*");
            return buf;
        case TY_OPT:
            if (ref_payload(em, x->a) || ty(em, x->a)->kind == TY_LINK) {
                return ctype(em, x->a, buf);
            }
            break;
        case TY_REC:
        case TY_ENUM:
            type_decl(em, t);
            snprintf(buf, CX_MAX, "struct T_%s", def_cstr(em, x->a, name));
            return buf;
        case TY_PACKED: type_decl(em, t); return ctype(em, x->a, buf);
        case TY_VIEW:
        case TY_FIX:
        case TY_ARR:
        case TY_VEC:
        case TY_BOUND:
        case TY_TUPLE:  break;
        default:
            if (x->kind <= TY_CELL && scalar_c[x->kind] != NULL) {
                strcpy(buf, scalar_c[x->kind]);
            } else {
                type_refused(em, t);
                strcpy(buf, "int64_t");
            }
            return buf;
    }
    if (type_refused(em, t)) {
        strcpy(buf, "int64_t");
        return buf;
    }
    type_decl(em, t);
    snprintf(buf, CX_MAX, "g_%s", tname(em, t, name));
    return buf;
}

const char* ctype_val(struct emitter* em, uint32_t t, char* buf) {
    ctype(em, t, buf);
    if (varsize(em, t)) {
        strcat(buf, "*");
    }
    return buf;
}

/* ---- variables, temporaries and labels ------------------------------------ */

/* The slot of name, len bytes, in the set of the frame's field names: the
 * one that holds it, or the empty one it goes in. A slot holds the offset
 * of a name in the frame's text plus one, 0 for none; the name there ends
 * at its line's ';', which no C name holds. The set stands for a search
 * of the text, which took seconds once a frame had 20,000 fields
 * (docs/measurements/lang-frame-fields.md). */
static uint32_t* field_slot(struct emitter* em, const char* name, uint32_t len) {
    uint32_t h = 2166136261u;
    for (uint32_t i = 0; i < len; i++) {
        h = (h ^ (uint8_t)name[i]) * 16777619u;
    }
    /* Bound: the set never fills (FRAME_FIELDS_SLOTS), so a turn finds an empty slot. */
    for (uint32_t i = 0; i < FRAME_FIELDS_SLOTS; i++) {
        uint32_t* slot = &em->co_fields[(h + i) & (FRAME_FIELDS_SLOTS - 1)];
        if (*slot == 0) {
            return slot;
        }
        const char* s = em->frame.s + *slot - 1;
        if (strncmp(s, name, len) == 0 && s[len] == ';') {
            return slot;
        }
    }
    return NULL; /* unreachable */
}

void frame_field(struct emitter* em, const char* ct, const char* name) {
    uint32_t len = (uint32_t)strlen(name);
    uint32_t before = em->frame.len;
    ebuf_printf(&em->frame, "    %s %s;\n", ct, name);
    if (em->frame.len == before) {
        return; /* past EMIT_FRAME_MAX, which fails the program (emit) */
    }
    uint32_t* slot = field_slot(em, name, len);
    if (slot != NULL && *slot == 0) {
        *slot = em->frame.len - 2 - len + 1; /* the name, before ";\n" */
    }
}

/* Decision: inside a coroutine root every variable is a field of the frame
 * rather than a C local, the ones that no suspension point separates from
 * their uses included, so that resuming by a jump into the body (lang/cco.c)
 * passes no declaration whose value is read after it; the frame is larger
 * by the temporaries, and nothing is analyzed. */
const char* cvar(
    struct emitter* em, const char* ct, const char* name, const char* init, char* out) {
    if (em->co_root == 0) {
        snprintf(out, CX_MAX, "%s", name);
        if (init != NULL) {
            eline(em, "%s %s = %s;", ct, name, init);
        } else {
            eline(em, "%s %s;", ct, name);
        }
        return out;
    }
    /* one field per declaration: a name two sibling scopes declare, which
     * C locals kept apart, gets a prefix the second time */
    char      uname[CX_MAX];
    uint32_t* slot = field_slot(em, name, (uint32_t)strlen(name));
    if (slot != NULL && *slot != 0) {
        snprintf(uname, sizeof uname, "D%u_%s", ++em->co_dups, name);
        name = uname;
    }
    frame_field(em, ct, name);
    snprintf(out, CX_MAX, "fr->%s", name);
    if (init != NULL) {
        eline(em, "%s = %s;", out, init);
    }
    return out;
}

const char* temp_new(struct emitter* em, uint32_t t, char* buf) {
    char cb[CX_MAX];
    char name[40];
    snprintf(name, sizeof name, "t%u", ++em->temps);
    return cvar(em, ctype_val(em, t, cb), name, NULL, buf);
}

const char* temp_init(struct emitter* em, uint32_t t, const char* init, char* buf) {
    char cb[CX_MAX];
    char name[40];
    snprintf(name, sizeof name, "t%u", ++em->temps);
    return cvar(em, ctype_val(em, t, cb), name, init, buf);
}

const char* temp_c(struct emitter* em, const char* ct, const char* init, char* buf) {
    char name[40];
    snprintf(name, sizeof name, "t%u", ++em->temps);
    return cvar(em, ct, name, init, buf);
}

void for_head(
    struct emitter* em, const char* name, const char* init, const char* limit, char* out) {
    if (em->co_root == 0) {
        snprintf(out, CX_MAX, "%s", name);
        eline(em, "for (int64_t %s = %s; %s < %s; %s++) {", name, init, name, limit, name);
        return;
    }
    cvar(em, "int64_t", name, NULL, out);
    eline(em, "for (%s = %s; %s < %s; %s++) {", out, init, out, limit, out);
}

uint32_t label_new(struct emitter* em) {
    return ++em->labels;
}

/* ---- scopes and frames ------------------------------------------------- */

uint32_t scope_mark(struct emitter* em) {
    return em->bind_count;
}

void scope_release(struct emitter* em, uint32_t mark) {
    em->bind_count = mark;
}

/* ---- data stacks --------------------------------------------------------- */

void level_push(struct emitter* em, int statement) {
    if (em->level_count + 1 == LEVELS_MAX) {
        check_error(em->ck, 4, "Limit", "scopes nest deeper than %u", LEVELS_MAX);
        return;
    }
    struct level* l = &em->levels[++em->level_count];
    *l = (struct level){ .at = em->code.len, .statement = em->statement, .scope = em->scope };
    if (statement) {
        em->statement = em->level_count;
    } else {
        em->scope = em->level_count;
    }
}

const char* level_var(struct emitter* em, uint32_t level, char* out) {
    struct level* l = &em->levels[level];
    if (level == 0) {
        check_error(em->ck, E_STACKS, "Stacks", "a value outside every statement"); /* a bug */
    }
    if (l->var == 0) {
        /* In a coroutine's frame one field serves every level at a depth:
         * they are never open at once, and each clears it as it opens. */
        l->var = em->co_root ? level : ++em->temps;
    }
    if (l->root) {
        snprintf(out, CX_MAX, "co->slots");
    } else {
        snprintf(out, CX_MAX, "%sm%u", em->co_root ? "fr->" : "", l->var);
    }
    return out;
}

/* The declaration goes where the level opened. Every level still open
 * opened at or before that place, so none of their places move. */
void level_pop(struct emitter* em) {
    struct level* l = &em->levels[em->level_count];
    if (em->level_count == 0) {
        return;
    }
    if (l->var != 0 && !l->root) {
        char     name[24], line[64];
        uint32_t n;
        snprintf(name, sizeof name, "m%u", l->var);
        if (em->co_root) {
            uint32_t* slot = field_slot(em, name, (uint32_t)strlen(name));
            if (slot != NULL && *slot == 0) {
                frame_field(em, "uint64_t", name);
            }
            n = (uint32_t)snprintf(line, sizeof line, "fr->%s = 0;\n", name);
        } else {
            n = (uint32_t)snprintf(line, sizeof line, "uint64_t %s = 0;\n", name);
        }
        struct ebuf* b = &em->code;
        if (b->len + n > b->max) {
            b->overflow = 1;
        } else {
            memmove(b->s + l->at + n, b->s + l->at, b->len - l->at);
            memcpy(b->s + l->at, line, n);
            b->len += n;
        }
    }
    em->statement = l->statement;
    em->scope = l->scope;
    em->level_count--;
}

void slot_claim(struct emitter* em, int scope, const char* own, char* out) {
    char var[CX_MAX], where[DEF_STR_MAX + 32];
    if (own == NULL) {
        own = level_var(em, scope ? em->scope : em->statement, var);
    }
    uint32_t tok = em->ck->defs[em->ck->def].tok;
    snprintf(
        where,
        sizeof where,
        "%.*s:%u",
        (int)tok_len(em->ck, tok),
        tok_text(em->ck, tok),
        em->ck->stmt);
    snprintf(out, CX_MAX, "g_slot(&%s, \"%s\")", own, where);
}

int result_slots(struct emitter* em, uint32_t t) {
    return t != TY_ERR && (varsize(em, t) || tinfo_get(em->st, t, 0)->tuple_parts != 0);
}

void slots_keep(struct emitter* em, uint32_t t, const char* value, const char* keep) {
    char part[CX_MAX], shorter[CX_MAX];
    if (varsize(em, t)) {
        eline(em, "%s |= g_slot_bit(%s);", keep, value);
        return;
    }
    if (!tinfo_get(em->st, t, 0)->tuple_parts) {
        return;
    }
    value = tuple_path(em, t, value, shorter);
    if (ty(em, t)->kind == TY_OPT) {
        snprintf(part, sizeof part, "%s.v", value);
        slots_keep(em, ty(em, t)->a, part, keep);
        return;
    }
    uint32_t i = 0;
    for (uint32_t l = ty(em, t)->a; l; l = ty(em, l)->b, i++) {
        snprintf(part, sizeof part, "%s.r%u", value, i);
        slots_keep(em, ty(em, l)->a, part, keep);
    }
}

/* The masks of the levels above stop, or-ed, empty when nothing in them
 * has claimed a stack. A level that nothing has claimed into yet cannot
 * hold one here: a loop's body opens its own levels each turn. */
static int levels_own(struct emitter* em, uint32_t stop, char* out, uint32_t max) {
    char var[CX_MAX];
    out[0] = 0;
    for (uint32_t i = stop + 1; i <= em->level_count; i++) {
        if (em->levels[i].var != 0) {
            sappend(out, max, "%s%s", out[0] ? " | " : "", level_var(em, i, var));
        }
    }
    return out[0] != 0;
}

#define OWN_MAX (LINE_MAX - 256u)

void levels_leave(struct emitter* em, uint32_t stop, const char* keep, uint32_t to) {
    char own[OWN_MAX], to_var[CX_MAX];
    if (!levels_own(em, stop, own, sizeof own)) {
        return;
    }
    if (keep == NULL) {
        eline(em, "g_give(%s);", own);
        return;
    }
    eline(em, "%s &= %s;", keep, own);
    eline(em, "%s |= %s;", level_var(em, to, to_var), keep);
    eline(em, "g_give((%s) & ~%s);", own, keep);
}

void frame_leave(struct emitter* em, const struct eframe* fr, const char* dest) {
    char own[OWN_MAX], keep[CX_MAX];
    int  slots = result_slots(em, fr->result);
    int  any = levels_own(em, fr->level, own, sizeof own);
    if (fr->kind == EF_FN && em->co_root) {
        /* what the coroutine's end sorts out, once for every return */
        if (any && strcmp(own, "co->slots") != 0) {
            eline(em, "co->slots = %s;", own);
        }
        return;
    }
    if (!slots) {
        levels_leave(em, fr->level, NULL, 0);
        return;
    }
    if (any && varsize(em, fr->result)) {
        int fn = fr->kind == EF_FN;
        eline(
            em,
            "%s %s g_hand(%s, %s);",
            fn ? "g_kept" : level_var(em, fr->caller, keep),
            fn ? "=" : "|=",
            own,
            dest);
        return;
    }
    if (any) {
        temp_c(em, "uint64_t", "0", keep);
        slots_keep(em, fr->result, dest, keep);
    }
    if (fr->kind != EF_FN) {
        levels_leave(em, fr->level, any ? keep : NULL, fr->caller);
        return;
    }
    if (!any) {
        eline(em, "g_kept = 0;");
        return;
    }
    eline(em, "g_kept = %s & (%s);", keep, own);
    eline(em, "g_give((%s) & ~%s);", own, keep);
}

static struct ebind* bind_new(
    struct emitter* em, uint8_t kind, uint32_t tok, const char* word, uint32_t type) {
    if (em->bind_count == EBINDS_MAX) {
        check_error(em->ck, 4, "Limit", "more than %u bindings", EBINDS_MAX);
        return &em->binds[0];
    }
    struct ebind* b = &em->binds[em->bind_count++];
    memset(b, 0, sizeof *b);
    b->kind = kind;
    b->tok = tok;
    b->word = word;
    b->type = type;
    b->frame = frame_top(em)->id;
    return b;
}

/* A local owns the handles its value holds (lang.md 4), unless it is a
 * reference, which aliases a value owned elsewhere. */
struct ebind* bind_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, const char* cname) {
    struct ebind* b = bind_new(em, EB_LOCAL, tok, word, type);
    snprintf(b->cname, sizeof b->cname, "%s", cname);
    b->owns = type != TY_ERR && !type_is_reference(em->ck, type) && has_handle(em->st, type);
    return b;
}

void flag_declare(struct emitter* em, uint32_t b) {
    struct ebind* eb = &em->binds[b];
    char          name[CX_MAX];
    char          base[40];
    if (!eb->owns || eb->mflag[0] != 0) {
        return;
    }
    if (em->ck->u->toks[eb->tok].kind == T_BLANK) {
        snprintf(base, sizeof base, "_%u", b);
    } else if (eb->word == NULL) {
        tok_cstr(em, eb->tok, base);
    } else {
        snprintf(base, sizeof base, "%s", eb->word);
    }
    snprintf(name, sizeof name, "m_%s_%u", base, frame_top(em)->id);
    cvar(em, "uint8_t", name, "0", eb->mflag);
}

struct ebind* bind_block(struct emitter* em, uint32_t tok, uint32_t type, uint32_t block) {
    struct ebind* b = bind_new(em, EB_BLOCK, tok, NULL, type);
    b->node = block;
    return b;
}

/* Only the innermost option can use a null pointer for None.
 * A surrounding option needs its own tag, even for Some None. */
int ref_payload(const struct emitter* em, uint32_t t) {
    return ty(em, t)->kind == TY_REF || ty(em, t)->kind == TY_VIEW;
}

void bind_narrow(struct emitter* em, uint32_t b, uint32_t type) {
    const struct ebind* base = &em->binds[b];
    struct ebind*       n = bind_new(em, EB_NARROW, base->tok, base->word, type);
    /* Keep the original owner for consume, but project one more level
     * from the current expression after each successful test. */
    n->node = base->kind == EB_NARROW ? base->node : b;
    if (ref_payload(em, type))
        snprintf(n->cname, CX_MAX, "%s", base->cname);
    else
        option_part(em, base->type, base->cname, n->cname);
}

/* Whether a binding made in frame id is visible from the current frame:
 * the frame itself, or a lexical ancestor of a block's frame. */
static int frame_sees(const struct emitter* em, uint32_t id) {
    uint32_t f = em->frame_count - 1;
    /* Bound: every turn moves to an older frame. */
    while (1) {
        const struct eframe* fr = &em->frames[f];
        if (fr->id == id) {
            return 1;
        }
        if (fr->kind != EF_BLOCK) {
            return 0;
        }
        f = fr->lexical;
    }
}

uint32_t bind_find(struct emitter* em, uint32_t tok) {
    if (em->ck->u->toks[tok].qual) {
        return 0; /* scene.put: never a local */
    }
    for (uint32_t i = em->bind_count; i > 1; i--) {
        const struct ebind* b = &em->binds[i - 1];
        if (!frame_sees(em, b->frame)) {
            continue;
        }
        if (b->word != NULL ? tok_is(em->ck, tok, b->word) : tok_eq(em->ck, b->tok, tok)) {
            return i - 1;
        }
    }
    return 0;
}

struct eframe* frame_push(struct emitter* em, uint8_t kind, uint32_t lexical) {
    if (em->frame_count == EFRAMES_MAX) {
        check_error(em->ck, 4, "Limit", "inlined calls nest deeper than %u", EFRAMES_MAX);
        return &em->frames[em->frame_count - 1];
    }
    struct eframe* fr = &em->frames[em->frame_count++];
    memset(fr, 0, sizeof *fr);
    fr->kind = kind;
    fr->id = ++em->frame_ids;
    fr->lexical = lexical;
    fr->def = em->ck->def;
    fr->mark = em->bind_count;
    fr->caller = em->statement;
    fr->level = em->level_count;
    return fr;
}

void frame_pop(struct emitter* em) {
    em->frame_count--;
    em->ck->def = em->frames[em->frame_count - 1].def;
}

struct eframe* frame_top(struct emitter* em) {
    return &em->frames[em->frame_count - 1];
}

const char* local_name(struct emitter* em, uint32_t tok, const char* word, char* buf) {
    char name[40];
    if (em->ck->u->toks[tok].kind == T_BLANK) {
        snprintf(name, sizeof name, "_%u", em->bind_count);
    } else if (word == NULL) {
        tok_cstr(em, tok, name);
    } else {
        snprintf(name, sizeof name, "%s", word);
    }
    snprintf(buf, CX_MAX, "v_%s_%u", name, frame_top(em)->id);
    return buf;
}

int stack_expr(struct emitter* em, uint32_t node, char* out) {
    return item_expr(em, stack_item(em->st, frame_top(em)->gnode, node), out);
}

int item_expr(struct emitter* em, uint32_t item, char* out) {
    if (item == 0) {
        return 0;
    }
    slot_claim(em, 0, NULL, out);
    return 1;
}

/* ---- instances ----------------------------------------------------------- */

const char* inst_name(struct emitter* em, uint32_t g, char* buf) {
    uint32_t d = em->ck->gnodes[g].def;
    char     name[CNAME_MAX];
    def_cstr(em, d, name);
    if (em->inst_total[d] == 1) {
        snprintf(buf, CX_MAX, "f_%s", name);
    } else {
        snprintf(buf, CX_MAX, "f_I%u_%s", em->inst_no[g], name);
    }
    return buf;
}

const char* inst_need(struct emitter* em, uint32_t g, char* buf) {
    if (em->gstate[g] == 0) {
        em->gstate[g] = 1;
        em->work[em->work_tail++] = g; /* bounded by GNODES_MAX: each once */
    }
    return inst_name(em, g, buf);
}

uint32_t inst_of_def(struct emitter* em, uint32_t d) {
    uint32_t none[FN_VARS_MAX] = { 0 };
    return instance_get(em->ck, d, none, NULL, 0);
}

/* Numbers each function's instances in the order the checker made them. */
static void inst_number(struct emitter* em) {
    struct checker* ck = em->ck;
    memset(em->inst_total, 0, sizeof(uint32_t) * ck->def_count);
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        if (ck->gnodes[g].kind == G_FN) {
            em->inst_no[g] = ++em->inst_total[ck->gnodes[g].def];
        }
    }
}

/* The signature of an instance as a C function: "static R f(T a, U* b)".
 * The fixed-size parameters are bound as locals of the frame; a
 * variable-size one arrives as a pointer to the caller's value, which
 * fn_params_bind binds. */
static void fn_signature(struct emitter* em, uint32_t g, char* sig, uint32_t max) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    const struct node*  fn = at(em, ck->defs[gn->def].node);
    uint32_t            s = ck->defs[gn->def].type;
    uint32_t            result = type_subst(ck, type_results(ck, ty(em, s)->b), gn->bindings);
    char                cb[CX_MAX];
    char                name[CX_MAX];
    sig[0] = 0;
    type_refused(em, result);
    sappend(sig, max, "static %s %s(", ctype_val(em, result, cb), inst_name(em, g, name));
    uint32_t l = ty(em, s)->a;
    if (l == 0) {
        sappend(sig, max, "void");
    }
    for (uint32_t p = fn->a; p != 0; p = at(em, p)->next, l = ty(em, l)->b) {
        uint32_t t = type_subst(ck, ty(em, l)->a, gn->bindings);
        type_refused(em, t);
        if (varsize(em, t)) {
            char pn[40];
            tok_cstr(em, at(em, p)->tok, pn);
            sappend(
                sig,
                max,
                "%s%s* p_%s_%u",
                p == fn->a ? "" : ", ",
                ctype(em, t, cb),
                pn,
                frame_top(em)->id);
            continue;
        }
        local_name(em, at(em, p)->tok, NULL, name);
        bind_local(em, at(em, p)->tok, NULL, t, name);
        sappend(sig, max, "%s%s %s", p == fn->a ? "" : ", ", ctype(em, t, cb), name);
    }
    sappend(sig, max, ")");
}

/* The variable-size parameters of the instance of the current frame, each
 * bound to the pointer the caller passed. */
static void fn_params_bind(struct emitter* em, uint32_t g) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    const struct node*  fn = at(em, ck->defs[gn->def].node);
    uint32_t            l = ty(em, ck->defs[gn->def].type)->a;
    char                pn[40];
    char                src[CX_MAX];
    for (uint32_t p = fn->a; p != 0; p = at(em, p)->next, l = ty(em, l)->b) {
        uint32_t t = type_subst(ck, ty(em, l)->a, gn->bindings);
        if (varsize(em, t)) {
            snprintf(
                src, sizeof src, "p_%s_%u", tok_cstr(em, at(em, p)->tok, pn), frame_top(em)->id);
            param_bind(em, at(em, p)->tok, NULL, t, p, src);
        }
    }
}

/* A scrubbed function's ordinary C entry owns only its arguments. The
 * assembly boundary calls its body by address, so no optimizer can lift
 * the body's native temporaries into its caller. The bool result is in w0. */
static void scrub_entry(struct emitter* em, uint32_t g, uint32_t mark, const char* sig) {
    char cb[CX_MAX];
    eline(em, "struct g_scrub_args_%u {", g);
    for (uint32_t i = mark; i < em->bind_count; i++) {
        const struct ebind* b = &em->binds[i];
        eline(em, "    %s %s;", ctype_val(em, b->type, cb), b->cname);
    }
    eline(em, "};");
    eline(em, "static uint8_t g_scrub_body_%u(void*);", g);
    eline(em, "%s {", sig);
    eline(em, "    struct g_scrub_args_%u args = {", g);
    for (uint32_t i = mark; i < em->bind_count; i++)
        eline(em, "        %s,", em->binds[i].cname);
    eline(em, "    };");
    eline(em, "    uint8_t result = cell_scrub_call(g_scrub_body_%u, &args);", g);
    eline(em, "    cell_erase(&args, sizeof args);");
    eline(em, "    return result;");
    eline(em, "}");
    eline(em, "static uint8_t g_scrub_body_%u(void* arg) {", g);
    eline(em, "    struct g_scrub_args_%u* args = arg;", g);
    for (uint32_t i = mark; i < em->bind_count; i++) {
        const struct ebind* b = &em->binds[i];
        eline(em, "    %s %s = args->%s;", ctype_val(em, b->type, cb), b->cname, b->cname);
    }
}

bool build_function(struct emitter* em, uint32_t d) {
    struct checker* ck = em->ck;
    if (!(at(em, ck->defs[d].node)->flags & NF_RAW))
        return true;
    uint32_t tok = ck->defs[d].tok;
    refuse(em, E_RAW, "Raw", "raw fn %.*s (A9)", (int)tok_len(ck, tok), tok_text(ck, tok));
    return false;
}

/* One instance as a C function: its prototype into the declarations, its
 * body into the code. A generic instance has its types refreshed on the
 * nodes first, as the stacks pass does. An instance that suspends is never
 * one: it is inlined at its call sites and, when spawn coro starts it, a coroutine
 * root (lang/cco.c). */
static void emit_function(struct emitter* em, uint32_t g) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    const struct node*  fn = at(em, ck->defs[d].node);
    char                sig[FN_PARAMS_MAX * CX_MAX];
    int                 len = tok_len(ck, ck->defs[d].tok);
    const char*         name = tok_text(ck, ck->defs[d].tok);
    ck->def = d;
    ck->stmt = 0;
    if (!build_function(em, d))
        return;
    if (em->co->suspends[g]) {
        check_error(
            ck, 8, "Type", "%.*s suspends and is emitted as a function", len, name); /* a bug */
        return;
    }
    if (ck->defs[d].nvars != 0 || ck->gnodes[g].nblocks) {
        check_instance(ck, g);
        ck->def = d;
        ck->stmt = 0;
    }
    em->temps = 0;
    em->labels = 0;
    em->loops = 0;
    em->level_count = em->statement = em->scope = 0;
    uint32_t       mark = scope_mark(em);
    struct eframe* fr = frame_push(em, EF_FN, 0);
    fr->gnode = g;
    fr->def = d;
    uint32_t s = ck->defs[d].type;
    fr->result = type_subst(ck, type_results(ck, ty(em, s)->b), gn->bindings);
    fn_signature(em, g, sig, sizeof sig);
    ebuf_printf(&em->decls, "%s;\n", sig);
    eline(em, "");
    if (fn->flags & NF_SCRUB)
        scrub_entry(em, g, mark, sig);
    else
        eline(em, "%s {", sig);
    em->indent++;
    level_push(em, 0);
    level_push(em, 1);
    for (uint32_t b = mark; b < em->bind_count; b++) {
        eline(em, "(void)%s;", em->binds[b].cname);
        flag_declare(em, b);
    }
    fn_params_bind(em, g);
    if (fr->result == TY_UNIT) {
        emit_body(em, g, NULL);
        handle_drops(em, mark); /* the parameters still held */
        frame_leave(em, fr, NULL);
    } else {
        /* the body's value through a temporary; a return inside returns */
        char res[CX_MAX];
        temp_new(em, fr->result, res);
        emit_body(em, g, res);
        handle_drops(em, mark);
        frame_leave(em, fr, res);
        eline(em, "return %s;", res);
    }
    level_pop(em);
    level_pop(em);
    em->indent--;
    eline(em, "}");
    frame_pop(em);
    scope_release(em, mark);
    em->gstate[g] = 2;
}

/* ---- definitions --------------------------------------------------------- */

/* Whether n is a call of a builtin that writes a type as its empty value,
 * arr N T, buffer N T or buffer T, and no local or definition of that name:
 * the test vemit_call makes (lang/cstack.c). */
static int empty_call(struct emitter* em, uint32_t n) {
    const struct node* e = at(em, n);
    if (e->kind != N_CALL) {
        return 0;
    }
    uint32_t tok = at(em, e->a)->tok;
    if (bind_find(em, tok) != 0 || names_lookup(em->ck, tok) != 0) {
        return 0;
    }
    uint32_t s = sys_lookup(tok_text(em->ck, tok), (uint32_t)tok_len(em->ck, tok));
    return s != 0 && sys_at(s)->special == SB_EMPTY;
}

bool build_global(struct emitter* em, const struct node* g) {
    if (g->c != 0) {
        refuse(
            em,
            E_RAW,
            "Raw",
            "%s on a global (A9)",
            at(em, g->c)->kind == N_ALIGN ? "align" : "section");
        return false;
    }
    if (type_refused(em, em->ck->defs[em->ck->def].type)) {
        return false;
    }
    return true;
}

/* Every variable-size global as a pointer to the base of its own stack
 * (lang/stacks.c), empty before the first initializer runs, since that one
 * may read or write any of them, itself or through a function. */
static void place_globals(struct emitter* em) {
    struct checker* ck = em->ck;
    char            cb[CX_MAX];
    char            name[40];
    char            dst[CX_MAX];
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t          d = ck->prog[i];
        const struct def* def = &ck->defs[d];
        if (def->kind != D_GLOBAL || !varsize(em, def->type)) {
            continue;
        }
        def_cstr(em, d, name);
        snprintf(dst, sizeof dst, "gv_%s", name);
        ebuf_printf(
            &em->decls, "static %s* %s __attribute__((unused));\n", ctype(em, def->type, cb), dst);
        if (is_holder(em->st, def->type)) {
            eline(em, "%s = (%s*)((uint8_t*)g_home(%u) + 8);", dst, cb, em->st->global_stack[d]);
            held_init(em, def->type, dst);
        } else {
            eline(em, "%s = (%s*)g_home(%u);", dst, cb, em->st->global_stack[d]);
        }
        vzero(em, def->type, dst);
    }
}

/* Every global as static data, zero at start and initialized at the top of
 * cell_main in the program's order (Decision: an initializer is any
 * expression, so it runs before main rather than being a C constant).
 * The persistent roots are lang/croot.c's. A global with an align or a
 * section is a later step's. */
static void emit_globals(struct emitter* em) {
    struct checker* ck = em->ck;
    char            cb[CX_MAX];
    char            name[40];
    char            v[CX_MAX];
    place_globals(em);
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t           d = ck->prog[i];
        const struct def*  def = &ck->defs[d];
        const struct node* g = at(em, def->node);
        ck->def = d;
        ck->stmt = 0;
        if (def->kind != D_GLOBAL) {
            continue;
        }
        if (!build_global(em, g))
            continue;
        def_cstr(em, d, name);
        if (def->needs_init) {
            ebuf_printf(&em->decls, "static uint8_t g_ready_%s;\n", name);
        }
        if (varsize(em, def->type)) {
            char dst[CX_MAX];
            snprintf(dst, sizeof dst, "gv_%s", name);
            if (g->b != 0) {
                ck->stmt = 1;
                level_push(em, 1);
                vemit(em, g->b, dst, def->type);
                levels_leave(em, em->level_count - 1, NULL, 0);
                level_pop(em);
            }
            if (def->needs_init) {
                eline(em, "g_ready_%s = 1;", name);
            }
            continue;
        }
        /* Decision: every global is declared unused for C, since a program
         * may define one it never reads: the prelude's print buffer in a
         * program that never prints, and in a text every definition is a
         * root of the program, read or not (lang/run.c). */
        ebuf_printf(
            &em->decls,
            "static %s gv_%s __attribute__((unused));\n",
            ctype(em, def->type, cb),
            name);
        /* Decision: a global whose initializer is the empty value of its
         * own type, "arr N T" or "buffer N T", is cleared in place where the
         * initializer runs, not built in a temporary and copied: the
         * temporary is a C local of its whole size on the native stack,
         * 11 MiB for sys.compositor's nodes, past the stack's 1 MiB and
         * into the page pool, where the guard below the native stack ends
         * the cell (cell/sys.h, SYS_BOOT_BLOCK_IPA). In place, since a
         * function an earlier global's initializer called may have written
         * it; and only of its own type, since a coercion (to an opt of it)
         * builds another value. */
        if (g->b != 0 && empty_call(em, g->b) && ck->ntype[g->b] == def->type) {
            eline(em, "memset(&gv_%s, 0, sizeof gv_%s);", name, name);
            continue;
        }
        if (g->b != 0) {
            ck->stmt = 1;
            xemit(em, g->b, v);
            coerce(em, v, ck->ntype[g->b], def->type, v);
            eline(em, "gv_%s = %s;", name, v);
        }
        if (def->needs_init) {
            eline(em, "g_ready_%s = 1;", name);
        }
    }
    ck->def = 0;
}

/* The prologue: what every emitted file defines for itself. G_FAIL writes
 * one line and takes the brk #0 path cell_assert takes; the handler never
 * returns, so the unreachable after it is true. */
static void emit_prologue(struct emitter* em) {
    ebuf_printf(
        &em->types,
        "/* %s, emitted by lang build (docs/lang_plan.md A4 to A7). Do not edit. */\n",
        em->path);
    ebuf_put(
        &em->types,
        "#include \"cell/sys.h\"\n"
        "#include \"cell/cell.h\"\n"
        "#include \"cell/obj.h\"\n"
        "#include \"lib/aes.h\"\n"
        "#include \"lib/sha256.h\"\n"
        "\n"
        "#define G_FAIL(msg) \\\n"
        "    do { \\\n"
        "        g_write(msg, sizeof msg - 1); \\\n"
        "        __asm__ volatile(\"brk #0\"); \\\n"
        "        __builtin_unreachable(); \\\n"
        "    } while (0)\n"
        "\n"
        "static void g_write_ram(const void* p, int64_t n) {\n"
        "    if (n < 0) {\n"
        "        __asm__ volatile(\"brk #0\");\n"
        "        __builtin_unreachable();\n"
        "    }\n"
        "    const uint8_t* b = (const uint8_t*)p;\n"
        "    do {\n"
        "        int64_t k = n < (int64_t)SYS_WRITE_MAX ? n : (int64_t)SYS_WRITE_MAX;\n"
        "        int64_t r = hcall(SYS_OP_WRITE, (uint64_t)(uintptr_t)b, (uint64_t)k, 0, 0, 0, "
        "0);\n"
        "        if (r != k) {\n"
        "            __asm__ volatile(\"brk #0\");\n"
        "            __builtin_unreachable();\n"
        "        }\n"
        "        b += k;\n"
        "        n -= k;\n"
        "    } while (n > 0);\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) void g_write_push(const void* p, int64_t n) {\n"
        "    if (n < 0) {\n"
        "        __asm__ volatile(\"brk #0\");\n"
        "        __builtin_unreachable();\n"
        "    }\n"
        "    const uint8_t* b = (const uint8_t*)p;\n"
        "    do {\n"
        "        int64_t k = n < (int64_t)SYS_WRITE_MAX ? n : (int64_t)SYS_WRITE_MAX;\n"
        "        hcall_push(SYS_OP_WRITE, (uint64_t)(uintptr_t)b, (uint64_t)k, 0, 0, 0, 0);\n"
        "        b += k;\n"
        "        n -= k;\n"
        "    } while (n > 0);\n"
        "}\n"
        "\n"
        "/* Bytes on a data stack or in a persistent root's object are at an address\n"
        " * Bedrock does not know (docs/stacks.md 1: a stack maps RAM a second time; an\n"
        " * object is in the high half), so they go through RAM, a page at a time.\n"
        " * Decision: the copy is the price of writing from a stack; a literal and an\n"
        " * arr with a count are in RAM's first GiB, where Bedrock takes an op's buffer\n"
        " * from (cell/sys.h, SYS_BOOT_END), and go straight. */\n"
        "static _Alignas(8) uint8_t g_bounce[SYS_PAGE_SIZE];\n"
        "static inline __attribute__((unused)) void g_write(const void* p, int64_t n) {\n"
        "    uint64_t a = (uint64_t)(uintptr_t)p;\n"
        "    if (a >= SYS_CELL_RAM_IPA && a < SYS_BOOT_END) {\n"
        "        g_write_ram(p, n);\n"
        "        return;\n"
        "    }\n"
        "    const uint8_t* b = (const uint8_t*)p;\n"
        "    while (n > 0) {\n"
        "        int64_t k = n < (int64_t)SYS_PAGE_SIZE ? n : (int64_t)SYS_PAGE_SIZE;\n"
        "        memcpy(g_bounce, b, (size_t)k);\n"
        "        g_write_ram(g_bounce, k);\n"
        "        b += k;\n"
        "        n -= k;\n"
        "    }\n"
        "}\n"
        "\n");
    ebuf_put(
        &em->types,
        "/* The boot info, for endpoint and the entry (lang.md 2, 4); the messages\n"
        " * decode or a recv found malformed, dropped and counted (lang.md 4). */\n"
        "static const struct sys_boot_info* g_boot __attribute__((unused));\n"
        "static uint64_t                    g_malformed __attribute__((unused));\n"
        "\n"
        "/* The handles of one message between a value's fields and Bedrock (lang/crtbedrock.c):\n"
        " * on the way out the capability each field gives, where the field is, what\n"
        " * it is (G_K_*) and whether the capability is a clone made for the message;\n"
        " * on the way in the event's capabilities, how many were taken and how\n"
        " * many are channels. */\n"
        "struct g_xfer {\n"
        "    struct sys_attachment caps[SYS_MSG_CAPS];\n"
        "    int64_t* field[SYS_MSG_CAPS];\n"
        "    uint8_t  kind[SYS_MSG_CAPS];\n"
        "    uint8_t  made[SYS_MSG_CAPS];\n"
        "    uint32_t n;\n"
        "    uint32_t i;\n"
        "    uint32_t recs;\n"
        "    uint32_t entry_kinds;\n"
        "};\n"
        "\n");
    ebuf_printf(
        &em->types,
        "#define G_GLOBAL_STACKS %u /* the globals' stacks, each its own for good */\n",
        em->st->globals);
    ebuf_put(
        &em->types,
        "/* The data stacks (docs/lang.md 3, docs/stacks.md): stack k's base, where\n"
        " * the one value on it lives; a value copied onto a place, which is the\n"
        " * same place or a disjoint one; a link read and stored as the offset from\n"
        " * its own field, which a link to the field itself cannot be, since 0 is\n"
        " * None; and trim, which gives a value's stack back above end, and of a\n"
        " * persistent root's object nothing, since Bedrock has no op that shrinks a\n"
        " * space. */\n"
        "static inline __attribute__((unused)) void* g_home(uint32_t k) {\n"
        "    return (void*)(uintptr_t)(SYS_DATA_STACK_VA + (uint64_t)k * SYS_DATA_STACK_STRIDE);\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) void* g_stack(uint32_t k, uint64_t size) {\n"
        "    return cell_stack_stale >> k & 1 ? cell_stack_activate(k, size) : g_home(k);\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) void* g_held(uint32_t k, uint64_t size) {\n"
        "    return cell_stack_stale >> k & 1 ? cell_stack_held(k, size) : g_home(k);\n"
        "}\n"
        "\n"
        "/* The lowest free data stack, for a value about to be made; own is the\n"
        " * mask of the scope or the statement that gives it back. A call here and\n"
        " * in g_give takes a nanosecond, and inline they grow a program by a tenth. */\n"
        "static __attribute__((noreturn, noinline, unused)) void g_slots_out(const char* at);\n"
        "static __attribute__((noinline, unused)) uint32_t g_slot(\n"
        "    uint64_t* own, const char* at) {\n"
        "    uint64_t free = ~cell_stack_used;\n"
        "    if (__builtin_expect(free == 0, 0)) {\n"
        "        g_slots_out(at);\n"
        "    }\n"
        "    uint64_t bit = free & -free;\n"
        "    cell_stack_used |= bit;\n"
        "    *own |= bit;\n"
        "    return (uint32_t)__builtin_ctzll(free);\n"
        "}\n"
        "\n"
        "static __attribute__((noinline, unused)) void g_give(uint64_t slots) {\n"
        "    cell_stack_used &= ~slots;\n"
        "    if (__builtin_expect((slots & cell_stack_stale) != 0, 0)) cell_stack_offer_free();\n"
        "}\n"
        "\n"
        "static void g_slots_out(const char* at) {\n"
        "    static const char what[] = \" all 64 data stacks hold a value\\n\";\n"
        "    uint64_t n = 0;\n"
        "    while (at[n] != 0) n++;\n"
        "    cell_write(at, n);\n"
        "    cell_write(what, sizeof what - 1);\n"
        "    __asm__ volatile(\"brk #0\");\n"
        "    __builtin_unreachable();\n"
        "}\n"
        "\n"
        "/* The data stack p is in, as a bit, 0 for memory of any other kind. */\n"
        "static inline __attribute__((unused)) uint64_t g_slot_bit(const void* p) {\n"
        "    uint64_t k = ((uint64_t)(uintptr_t)p - SYS_DATA_STACK_VA) / SYS_DATA_STACK_STRIDE;\n"
        "    return k < SYS_DATA_STACKS_MAX ? UINT64_C(1) << k : 0;\n"
        "}\n"
        "\n"
        "/* Gives slots back except the one that the result p is on, if that is one of them. */\n"
        "static __attribute__((noinline, unused)) uint64_t g_hand(uint64_t slots, const void* p) "
        "{\n"
        "    uint64_t keep = slots & g_slot_bit(p);\n"
        "    g_give(slots & ~keep);\n"
        "    return keep;\n"
        "}\n"
        "\n"
        "/* The stacks of the result a function just returned: its caller's now. */\n"
        "static uint64_t g_kept __attribute__((unused));\n"
        "\n"
        "static inline __attribute__((unused)) void g_claim_push(void* slot, size_t size) {\n"
        "    uintptr_t at = (uintptr_t)slot, end = at + size;\n"
        "    if ((at - 1) / SYS_PAGE_SIZE != (end - 1) / SYS_PAGE_SIZE)\n"
        "        cell_stack_claim((const void*)end);\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) void g_copy(void* dst, const void* src, int64_t n) "
        "{\n"
        "    if (dst != src) {\n"
        "        if (n > (int64_t)CELL_STACK_WARM) cell_stack_claim((const uint8_t*)dst + n);\n"
        "        memcpy(dst, src, (size_t)n);\n"
        "    }\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) void* g_link_get(const int32_t* f) {\n"
        "    if (*f == 0) {\n"
        "        return (void*)0;\n"
        "    }\n"
        "    return (void*)(uintptr_t)((uint64_t)(uintptr_t)f + (uint64_t)(int64_t)*f);\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) void g_link_put(int32_t* f, const void* target) {\n"
        "    int64_t off = target == (const void*)0\n"
        "        ? 0\n"
        "        : (int64_t)(uintptr_t)target - (int64_t)(uintptr_t)f;\n"
        "    if (target != (const void*)0 && off == 0) {\n"
        "        G_FAIL(\"link to its own field\\n\");\n"
        "    }\n"
        "    if (off != (int64_t)(int32_t)off) {\n"
        "        G_FAIL(\"link out of range\\n\");\n"
        "    }\n"
        "    *f = (int32_t)off;\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) void g_trim(const void* end) {\n"
        "    uint64_t a = (uint64_t)(uintptr_t)end;\n"
        "    uint64_t off = a - SYS_DATA_STACK_VA;\n"
        "    if (a >= SYS_SPACE_VA) {\n"
        "        return; /* a persistent root's object: emptied, its blocks kept (lang.md 3) */\n"
        "    }\n"
        "    uint32_t k = (uint32_t)(off / SYS_DATA_STACK_STRIDE);\n"
        "    if (a < SYS_DATA_STACK_VA || k >= cell_stack_count\n"
        "        || off % SYS_DATA_STACK_STRIDE > SYS_DATA_STACK_SIZE) {\n"
        "        G_FAIL(\"trim: not on a data stack\\n\");\n"
        "    }\n"
        "    cell_stack_trim(k, off % SYS_DATA_STACK_STRIDE);\n"
        "}\n"
        "\n");
    /* The start goes on in cell_main, which rings CELL_READY before the entry
     * runs (cell/cell.h): the roots and the initializers are the start. */
    ebuf_put(&em->decls, "const uint32_t cell_starts_itself = 1;\n");
    /* Every stack is declared: any value can claim any that is free, and
     * the handler refuses a touch of an undeclared one (docs/stacks.md 4). */
    ebuf_put(&em->decls, "const uint32_t cell_stack_count = SYS_DATA_STACKS_MAX;\n");
    if (em->co->conc) {
        ebuf_put(
            &em->decls,
            "struct g_co; /* a coroutine's frame: lang/crt.c, below */\n"
            "static int32_t g_enter(uint64_t entry); /* a spawned cell's root: lang/crtbedrock.c "
            "*/\n"
            "static void g_events_start(void);      /* boot and event channels before entry */\n");
    }
}

/* The blob slots (lang.md 2, "Blobs"): the manifest the image carries, an id
 * a slot, and the slices lent before any global's initializer, each where
 * the runtime found the slot's bytes (cell/cell.h, cell_blobs). A slot in
 * the store has no bytes until a use of it, g_blob, maps them, so that a
 * cell pays for the store blobs it uses alone (cell_blob_map). */
static void emit_assets(struct emitter* em) {
    uint32_t count = em->blob_count;
    if (!count)
        return;
    em->has_assets = 1;
    slice_decl(em);
    ebuf_printf(
        &em->decls,
        "static const struct { struct sys_asset_slot slots[%u]; struct sys_asset_footer footer; } "
        "g_manifest __attribute__((used,section(\".garden.assets\"))) = {{\n",
        count);
    for (uint32_t i = 0; i < count; i++) {
        char id[161];
        hash_literal(em->blobs[i], id);
        ebuf_printf(&em->decls, "{{%s}},\n", id);
    }
    ebuf_printf(&em->decls, "},{SYS_ASSET_MAGIC,%u,0}};\n", count);
    ebuf_printf(
        &em->decls,
        "static const uint8_t* g_blob_bytes[%u];\nstatic uint64_t g_blob_length[%u];\n"
        "static struct g_slice g_blobs[%u];\n"
        "static __attribute__((noinline, cold)) struct g_slice* g_blob_map(uint32_t i) {\n"
        "    cell_blob_map(i, &g_blob_bytes[i], &g_blob_length[i]);\n"
        "    g_blobs[i] = g_slice_lend(g_blob_bytes[i], (int64_t)g_blob_length[i]);\n"
        "    return &g_blobs[i];\n"
        "}\n"
        "static inline __attribute__((unused)) struct g_slice* g_blob(uint32_t i) {\n"
        "    return __builtin_expect(g_blob_bytes[i] != 0, 1) ? &g_blobs[i] : g_blob_map(i);\n"
        "}\n",
        count,
        count,
        count);
    eline(
        em, "cell_blobs(boot->assets, g_manifest.slots, %u, g_blob_bytes, g_blob_length);", count);
    eline(em, "for (uint32_t i = 0; i < %u; i++) {", count);
    em->indent++;
    eline(em, "g_blobs[i] = g_slice_lend(g_blob_bytes[i], (int64_t)g_blob_length[i]);");
    eclose(em);
}

/* The trailer and the entry check agree on which direct native peer fits. */
static const char* native_peer(struct emitter* em, uint32_t arg) {
    const struct type* t = ty(em, arg);
    if (t->kind == TY_RCHAN)
        return "SYS_RIGHT_RECV";
    if (t->kind == TY_WCHAN)
        return "SYS_RIGHT_SEND";
    if (t->kind == TY_CAP && t->a == CAP_MAILBOX)
        return "SYS_RIGHT_SEND | SYS_RIGHT_RECV";
    return NULL;
}

/* Import into the entry frame before any initializer can poll. */
static void emit_argument(struct emitter* em, uint32_t arg, uint32_t g) {
    char elem[CX_MAX], rn[CX_MAX];
    if (!msg_bedrock_ok(em, arg, elem, 1))
        return;
    if (varsize(em, arg)) {
        char key[CX_MAX], ptr[CX_MAX], p[CX_MAX], cb[CX_MAX];
        slot_claim(em, 0, "g_cos[slot].slots", key);
        stack_ptr(em, arg, key, ptr);
        eline(em, "if (!boot->entry) {");
        em->indent++;
        ctype(em, arg, cb);
        strcat(cb, "*");
        temp_c(em, cb, ptr, p);
        held_init(em, arg, p);
        eline(em, "g_cos[slot].u->fr_%s.p0 = %s;", root_name(em, g, rn), p);
        eline(em, "g_argument(%u, %s, 0);", argument_tag(em, arg), p);
        eclose(em);
        return;
    }
    const char* peer = native_peer(em, arg);
    eline(
        em,
        "if (!boot->entry) g_argument(%u, &g_cos[slot].u->fr_%s.p0, %s);",
        argument_tag(em, arg),
        root_name(em, g, rn),
        peer ? peer : "0");
}

/* cell_main: the persistent roots read, the globals' initializers, then
 * CELL_READY, which ends the cell's start (cell/cell.h, cell_starts_itself),
 * then main. If main returns, the runtime exits the cell with 0. In a
 * program that uses concurrency main is the first coroutine, tag 1, and
 * the scheduler runs until it returns (lang.md 4, "The scheduler"); a cell
 * spawn started runs the root its entry names instead, with its own copy of
 * the globals (lang.md 4, "Cells"), and reads every root from its own
 * table when its spawn named it (g_entry_named, lang/crtbedrock.c), none when
 * not, since it has no table. Both imports precede globals and CELL_READY. */
static uint32_t emit_main(struct emitter* em, uint32_t d) {
    char name[CX_MAX];
    em->temps = 0;
    em->labels = 0;
    em->loops = 0;
    em->level_count = em->statement = em->scope = 0;
    struct eframe* fr = frame_push(em, EF_FN, 0);
    fr->result = TY_UNIT;
    eline(em, "void cell_main(const struct sys_boot_info* boot) {");
    em->indent++;
    level_push(em, 0);
    level_push(em, 1);
    eline(
        em,
        "cell_stack_used = %s;",
        em->st->globals < STACKS_MAX ? "((uint64_t)1 << G_GLOBAL_STACKS) - 1" : "~(uint64_t)0");
    eline(em, "g_boot = boot;");
    emit_assets(em);
    uint32_t roots = emit_roots(em);
    if (roots == UINT32_MAX) {
        return UINT32_MAX;
    }
    if (roots && em->ck->raw_store) {
        refuse(
            em,
            E_PERSISTENT,
            "Persistent",
            "private records and persistent roots need separate stores");
        return UINT32_MAX;
    }
    if (em->ck->storage_count == 1 && (roots || em->ck->raw_store || em->has_assets)) {
        ebuf_printf(
            &em->decls,
            "_Static_assert(SYS_BINARY_ASSETS == 2 && SYS_BINARY_ONE_WRITER == 1, \"image "
            "flags\");\n"
            "__asm__(\".globl cell_binary_flags\\n.set cell_binary_flags, %u\\n\");\n",
            (roots || em->ck->raw_store ? 1u : 0u) | (em->has_assets ? 2u : 0u));
    }
    if (roots != 0 && em->co->conc) {
        em->entry_named = 1;
        ebuf_put(
            &em->decls,
            "static int g_entry_named(uint64_t entry); /* its cell has a table: lang/crtbedrock.c "
            "*/\n");
        eline(em, "if (boot->entry == 0 || g_entry_named(boot->entry)) {");
        em->indent++;
        eline(em, "g_roots_load();");
        eclose(em);
    } else if (roots != 0) {
        eline(em, "g_roots_load();");
    }
    /* A function spawn has no boot endpoint (boot_cap == 0), but needs
     * its event channels too. Open them before any global initializer. */
    if (em->co->conc)
        eline(em, "g_events_start();");
    uint32_t params = ty(em, em->ck->defs[d].type)->a;
    uint32_t g = inst_of_def(em, d);
    if (em->co->conc) {
        uint32_t tag = root_tag(em, g);
        eline(em, "int32_t slot = boot->entry ? g_enter(boot->entry) : g_co_new(%u);", tag);
    }
    if (params) {
        em->ck->def = d;
        em->ck->stmt = 0;
        emit_argument(em, ty(em, params)->a, g);
        em->ck->def = 0;
    } else
        eline(
            em,
            "if (boot->boot_cap && cell_cap_drop(boot->boot_cap) < 0) G_FAIL(\"drop boot\\n\");");
    emit_globals(em);
    eline(em, "cell_ready();");
    if (em->co->conc)
        eline(em, "g_sched(slot);");
    else {
        eline(em, "%s();", inst_need(em, g, name));
    }
    levels_leave(em, fr->level, NULL, 0);
    level_pop(em);
    level_pop(em);
    em->indent--;
    eline(em, "}");
    frame_pop(em);
    return 0;
}

void hash_literal(const uint8_t hash[32], char out[161]) {
    for (uint32_t i = 0; i < 32; i++)
        snprintf(out + i * 5, 6, "0x%02x,", hash[i]);
}

/* The wrappers are the only C ABI surface. Lend read-only slices rather
 * than copying (a copy can itself call memcpy). The target attribute is
 * Clang's per-function equivalent of -mgeneral-regs-only on AArch64. */
static void runtime_entries(struct emitter* em, const uint32_t runtime[3]) {
    char names[3][CX_MAX];
    for (uint32_t i = 0; i < 3; i++)
        inst_need(em, inst_of_def(em, runtime[i]), names[i]);
    ebuf_put(
        &em->types,
        "#include \"cell/cell.h\"\n"
        "#define G_FAIL(msg) __builtin_trap()\n"
        "#pragma clang attribute push(__attribute__((target(\"no-neon,no-fp\"))), "
        "apply_to=function)\n"
        "#pragma clang section text=\".garden.runtime\"\n");
    ebuf_printf(
        &em->code,
        /* Do not name the entries after the primitives. An implicit
         * call (e.g. zeroing a local array) would recurse. Give those
         * symbols a separate section: any live reference keeps it and
         * fails the standalone link in guest.ld.S. */
        "__asm__(\".pushsection .text\\n.globl memcmp, memcpy, memset\\n\"\n"
        "        \"memcmp:\\nmemcpy:\\nmemset:\\nbrk #0\\n.popsection\");\n"
        "int _start(const void* x, const void* y, size_t n) {\n"
        "    return (int)%s(g_slice_lend(x,n),g_slice_lend(y,n));\n}\n"
        "void* rt_copy(void* dst, const void* src, size_t n) {\n"
        "    %s((g_view_byte){dst,n},g_slice_lend(src,n)); return dst;\n}\n"
        "void* rt_set(void* dst, int value, size_t n) {\n"
        "    %s((g_view_byte){dst,n},(uint8_t)value); return dst;\n}\n",
        names[0],
        names[1],
        names[2]);
    ebuf_put(
        &em->code,
        "struct __attribute__((packed)) export { char name[7]; uintptr_t address; };\n"
        "const struct __attribute__((packed)) { char tag[sizeof SYS_RUNTIME_TAG]; uint32_t isa; "
        "struct export e[3]; }\n"
        "    descriptor __attribute__((used,section(\".garden.descriptor\"))) = {\n"
        "    SYS_RUNTIME_TAG, CELL_ISA, {{\"memcmp\",(uintptr_t)_start},\n"
        "    {\"memcpy\",(uintptr_t)rt_copy},{\"memset\",(uintptr_t)rt_set}}};\n");
}

bool build_entry(struct checker* ck) {
    uint32_t d = ck->root;
    if (d == 0) {
        ck->def = 0;
        check_unresolved(ck, true, "fn main");
        return false;
    }
    if (ck->defs[d].kind != D_FN || program_arg(ck, d) == TY_ERR) {
        ck->def = d;
        ck->stmt = 0;
        check_error(
            ck,
            8,
            "Type",
            "a program needs a body, no result and at most one transferable argument");
        return false;
    }
    return true;
}

uint32_t emit(
    struct emitter* em,
    struct checker* ck,
    struct stacks*  st,
    struct co*      co,
    struct hasher*  hs,
    const char*     path,
    const uint32_t  runtime[3],
    struct out*     out) {
    uint32_t errors = ck->errors;
    char*    mem = (char*)(em + 1);
    memset(em, 0, sizeof *em);
    em->ck = ck;
    em->st = st;
    em->co = co;
    em->hs = hs;
    em->path = path;
    em->types.s = mem;
    em->types.max = EMIT_TYPES_MAX;
    em->decls.s = mem + EMIT_TYPES_MAX;
    em->decls.max = EMIT_DECLS_MAX;
    em->code.s = mem + EMIT_TYPES_MAX + EMIT_DECLS_MAX;
    em->code.max = EMIT_CODE_MAX;
    em->frame.s = mem + EMIT_TYPES_MAX + EMIT_DECLS_MAX + EMIT_CODE_MAX;
    em->frame.max = EMIT_FRAME_MAX;
    em->bind_count = 1; /* index 0 is none */
    em->frame_count = 1;
    memset(&em->frames[0], 0, sizeof em->frames[0]);
    inst_number(em);
    /* The blob slots, before any use of a blob constant is written. */
    em->blob_count = blob_slots(ck, em->blobs);
    if (em->blob_count > BLOBS_MAX) {
        em->blob_count = 0;
        ck->def = 0;
        check_error(ck, 4, "Limit", "more than %u blobs in a program", BLOBS_MAX);
        return ck->errors - errors;
    }
    /* The program's root: the function named on the command line, or the
     * main of a text (lang/run.c). */
    uint32_t d = ck->root;
    if (runtime) {
        runtime_entries(em, runtime);
    } else {
        if (!build_entry(ck))
            return ck->errors - errors;
        emit_prologue(em);
        roots_named(em);
        if (emit_main(em, d) == UINT32_MAX) {
            return UINT32_MAX;
        }
    }
    /* Bound: each instance is queued once as a function, once as a root. */
    while (em->work_head < em->work_tail || em->rwork_head < em->rwork_tail) {
        if (em->work_head < em->work_tail) {
            emit_function(em, em->work[em->work_head++]);
        } else {
            emit_coroutine(em, em->rwork[em->rwork_head++]);
        }
    }
    if (runtime)
        ebuf_put(&em->code, "#pragma clang attribute pop\n");
    else
        emit_namespaces(em);
    if (em->co->conc) {
        emit_runtime(em);
    }
    if (ck->errors != errors) {
        return ck->errors - errors;
    }
    if (em->types.overflow || em->decls.overflow || em->code.overflow || em->frame.overflow) {
        out_printf(
            ck->u->err,
            "lang: the C of %s does not fit %u bytes\n",
            path,
            EMIT_TYPES_MAX + EMIT_DECLS_MAX + EMIT_CODE_MAX);
        return UINT32_MAX;
    }
    int     catalog = !runtime && !ck->whole_text;
    uint8_t boot[32];
    if (!runtime && !ck->whole_text && !ck->executable
        && hash_code(hs, ck, d, ck->program_hash[d]) != HASH_OK)
        return UINT32_MAX;
    if (catalog) {
        uint32_t t = type_plain(ck, program_arg(ck, d));
        if (hash_boot_type(hs, ck, t, boot) != HASH_OK)
            return UINT32_MAX;
    }
    if (!out)
        return 0;
    out_bytes(out, em->types.s, em->types.len);
    out_char(out, '\n');
    out_bytes(out, em->decls.s, em->decls.len);
    out_bytes(out, em->code.s, em->code.len);
    if (!catalog)
        return 0;
    char        code[161], type[161], full[DEF_STR_MAX];
    uint32_t    arg = program_arg(ck, d);
    const char* peer = native_peer(em, arg);
    hash_literal(ck->program_hash[d], code);
    hash_literal(boot, type);
    def_str(ck, d, full);
    char*       end = strrchr(full, '.');
    const char* word = "";
    if (end) {
        *end = 0;
        const char* parent = strrchr(full, '.');
        word = parent ? parent + 1 : full;
        if (strlen(word) > SPAWN_WORD_MAX)
            word = "";
    }
    out_printf(
        out,
        "\nstatic const struct sys_program g_program "
        "__attribute__((used, section(\".garden.program\"))) = "
        "{SYS_PROGRAM_MAGIC, {{%s},{%s}}, %u, %s, \"%s\"};\n",
        code,
        type,
        em->named[inst_of_def(em, d)] || ck->storage_count > 1,
        arg == TY_UNIT ? "0"
        : peer         ? peer
                       : "SYS_PROGRAM_VALUE",
        word);
    return 0;
}

/* ---- handles: drops and moves (lang.md 4, "Handles are single-owner") ------- */

static const char* drop_fn(struct emitter* em, uint32_t t, char* buf);

/* One line dropping the value at lv, of type t, into the buffer b at the
 * indentation of a generated function's body: a bare handle by the
 * runtime's function, a value holding handles by its g_drop function. */
static void drop_line_into(
    struct emitter* em, struct ebuf* b, const char* indent, uint32_t t, const char* lv) {
    char fn[CX_MAX];
    drop_fn(em, t, fn);
    if (fn[0] == 0) {
        return;
    }
    if (type_is_handle(em->ck, t)) {
        ebuf_printf(b, "%s%s(%s);\n", indent, fn, lv);
    } else {
        ebuf_printf(b, "%s%s(&%s);\n", indent, fn, lv);
    }
}

/* The fields of a rec or a variant, each dropped. */
static void drop_fields(
    struct emitter* em, struct ebuf* b, const char* indent, uint32_t fields, const char* prefix) {
    char name[40];
    char lv[CX_MAX];
    for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
        uint32_t ft = field_type(em->ck, p);
        if (!has_handle(em->st, ft)) {
            continue;
        }
        snprintf(lv, sizeof lv, "%sf_%s", prefix, tok_cstr(em, at(em, p)->tok, name));
        drop_line_into(em, b, indent, ft, lv);
    }
}

/* The body of g_drop_T for a rec or an enum: the fields, or a switch on
 * the tag with each variant's. */
static void drop_fn_def_body(struct emitter* em, struct ebuf* b, uint32_t e) {
    const struct node* body = at(em, at(em, em->ck->defs[ty(em, e)->a].node)->a);
    char               prefix[CX_MAX];
    char               vn[40];
    if (body->kind == N_REC) {
        drop_fields(em, b, "    ", body->a, "p->");
        return;
    }
    ebuf_printf(b, "    switch (p->tag) {\n");
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
        unsigned long long tag = variant_tag(em->ck->u, v);
        int                any = 0;
        for (uint32_t p = at(em, v)->a; p != 0; p = at(em, p)->next) {
            any |= has_handle(em->st, field_type(em->ck, p));
        }
        if (!any) {
            continue;
        }
        ebuf_printf(b, "    case %lluu:\n", tag);
        snprintf(prefix, sizeof prefix, "p->u.%s.", tok_cstr(em, at(em, v)->tok, vn));
        drop_fields(em, b, "        ", at(em, v)->a, prefix);
        ebuf_printf(b, "        break;\n");
    }
    ebuf_printf(b, "    default: break;\n    }\n");
}

/* A buffered channel whose values hold handles, when its last receiver
 * drops: the values no one will take are dropped in place first (lang.md
 * 4: close by count). A task whose result holds handles, dropped unawaited
 * when it is done: the result is dropped. The runtime's own functions
 * cannot, since they do not know the type. */
static void drop_fn_def_handle(struct emitter* em, struct ebuf* b, uint32_t t, const char* name) {
    uint32_t elem = ty(em, t)->a;
    char     cb[CX_MAX];
    char     efn[CX_MAX];
    ctype(em, elem, cb);
    drop_fn(em, elem, efn);
    /* a value that is itself a handle drops by value, any other by address */
    int bare = type_is_handle(em->ck, elem);
    if (ty(em, t)->kind == TY_RCHAN) {
        ebuf_printf(
            b,
            "static void %s(int64_t h) {\n"
            "    if (h != 0 && g_rchan_last(h)) {\n"
            "        for (void* p = g_chan_peek(h); p != (void*)0; p = g_chan_peek(h)) {\n"
            "            %s(%s(%s*)p);\n"
            "            g_chan_pop(h);\n"
            "        }\n"
            "    }\n"
            "    g_rchan_drop(h);\n"
            "}\n",
            name,
            efn,
            bare ? "*" : "",
            cb);
        return;
    }
    ebuf_printf(
        b,
        "static void %s(int64_t h) {\n"
        "    void* p = g_task_result(h);\n"
        "    if (p != (void*)0) {\n"
        "        %s(%s);\n"
        "    }\n"
        "    g_task_drop(h);\n"
        "}\n",
        name,
        efn,
        bare ? "*(int64_t*)p"
        : varsize(em, elem)
            ? "*(void**)p"
            : "p");
}

/* g_drop_<tname>(p): every handle inside the value at p dropped, emitted
 * once per type into the declarations, after the functions of the types it
 * holds. The name into buf; "" for a type with no handles or one refused. */
static const char* drop_fn(struct emitter* em, uint32_t t, char* buf) {
    const struct type* x = ty(em, t);
    char               tn[CX_MAX];
    char               cb[CX_MAX];
    char               efn[CX_MAX];
    buf[0] = 0;
    if (t == TY_ERR || !has_handle(em->st, t)) {
        return buf;
    }
    need_drop_protos(em);
    switch (x->kind) {
        case TY_OPEN:    strcpy(buf, "cell_obj_drop"); return buf;
        case TY_WCHAN:   strcpy(buf, "g_wchan_drop"); return buf;
        case TY_CELL:    strcpy(buf, em->co->conc ? "g_cell_drop" : "g_cap_drop"); return buf;
        case TY_PROGRAM:
        case TY_CAP:
            if (em->co->loans && type_lendable(x)) {
                strcpy(buf, "g_loan_drop");
                return buf;
            }
            strcpy(buf, "g_cap_drop");
            return buf;
        case TY_RCHAN:
        case TY_TASK:
            if (!has_handle(em->st, x->a)) {
                strcpy(buf, x->kind == TY_RCHAN ? "g_rchan_drop" : "g_task_drop");
                return buf;
            }
            break;
        case TY_PACKED: return drop_fn(em, x->a, buf); /* the enum's struct */
        default:        break;
    }
    snprintf(buf, CX_MAX, "g_drop_%s", tname(em, t, tn));
    struct ebuf* b = &em->decls;
    if (em->dropfn[t]) {
        /* A message may carry a reader of its own type. Declare the
         * enclosing drop before the inner one that calls it. */
        if (em->dropfn[t] == 1) {
            if (x->kind == TY_RCHAN || x->kind == TY_TASK)
                ebuf_printf(b, "static void %s(int64_t h);\n", buf);
            else
                ebuf_printf(b, "static void %s(%s* p);\n", buf, ctype(em, t, cb));
            em->dropfn[t] = 2;
        }
        return buf;
    }
    em->dropfn[t] = 1;
    ctype(em, t, cb);
    if (x->kind == TY_RCHAN || x->kind == TY_TASK) {
        drop_fn_def_handle(em, b, t, buf);
        em->dropfn[t] = 2;
        return buf;
    }
    /* the inner functions first */
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                uint32_t fields = body->kind == N_REC ? v : at(em, v)->a;
                for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
                    drop_fn(em, field_type(em->ck, p), efn);
                }
                if (body->kind == N_REC) {
                    break;
                }
            }
            break;
        }
        case TY_TUPLE:
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b) {
                drop_fn(em, ty(em, l)->a, efn);
            }
            break;
        default: drop_fn(em, x->a, efn); break;
    }
    em->dropfn[t] = 2;
    ebuf_printf(b, "static void %s(%s* p) {\n", buf, cb);
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: drop_fn_def_body(em, b, t); break;
        case TY_OPT:
            ebuf_printf(b, "    if (p->tag) {\n");
            drop_line_into(em, b, "        ", x->a, "p->v");
            ebuf_printf(b, "    }\n");
            break;
        case TY_FIX:
            ebuf_printf(b, "    for (uint32_t i = 0; i < %uu; i++) {\n", x->b);
            drop_line_into(em, b, "        ", x->a, "p->a[i]");
            ebuf_printf(b, "    }\n");
            break;
        case TY_BOUND:
            ebuf_printf(b, "    for (int64_t i = 0; i < p->len; i++) {\n");
            drop_line_into(em, b, "        ", x->a, "p->b[i]");
            ebuf_printf(b, "    }\n");
            break;
        case TY_ARR:
        case TY_VEC: {
            char ecb[CX_MAX];
            char lv[CX_MAX];
            ctype(em, x->a, ecb);
            snprintf(lv, sizeof lv, "((%s*)(p + 1))[i]", ecb);
            ebuf_printf(b, "    for (int64_t i = 0; i < p->len; i++) {\n");
            drop_line_into(em, b, "        ", x->a, lv);
            ebuf_printf(b, "    }\n");
            break;
        }
        case TY_TUPLE: {
            uint32_t i = 0;
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b, i++) {
                char lv[CX_MAX];
                snprintf(lv, sizeof lv, varsize(em, ty(em, l)->a) ? "(*p->r%u)" : "p->r%u", i);
                drop_line_into(em, b, "    ", ty(em, l)->a, lv);
            }
            break;
        }
        default: break;
    }
    ebuf_printf(b, "}\n");
    return buf;
}

/* The runtime's functions the drops call are defined after every root
 * (lang/crt.c), so their prototypes come first; g_cap_drop is the
 * program's own, since a Memory capability needs no scheduler. Emitted
 * once, when the first drop needs them. */
void need_drop_protos(struct emitter* em) {
    if (em->rt_protos) {
        return;
    }
    em->rt_protos = 1;
    if (em->co->loans)
        ebuf_put(&em->decls, "static void g_loan_drop(int64_t h);\n");
    if (em->co->conc) {
        ebuf_put(
            &em->decls,
            "static __attribute__((unused)) void g_cell_drop(int64_t h);\n"
            "static void  g_wchan_drop(int64_t h);\n"
            "static void  g_rchan_drop(int64_t h);\n"
            "static int   g_rchan_last(int64_t h);\n"
            "static void* g_chan_peek(int64_t h);\n"
            "static void  g_chan_pop(int64_t h);\n"
            "static void  g_task_drop(int64_t h);\n"
            "static void* g_task_result(int64_t h);\n");
    }
    ebuf_put(
        &em->decls,
        "/* A Memory capability's drop: the slot retired in Bedrock, its mappings gone\n"
        " * (cell/sys.h, CAP_DROP); a cell's: the cell it names ends, if it still\n"
        " * runs (docs/mailbox.md 6); 0 is no handle, nor a negative one, the\n"
        " * place of a capability Bedrock refused the cell (cell/sys.h, SYS_EVENT_MESSAGE). */\n"
        "static __attribute__((unused)) void g_cap_drop(int64_t h) {\n"
        "    if (h > 0 && hcall(SYS_OP_CAP_DROP, (uint64_t)h, 0, 0, 0, 0, 0) != 0) {\n"
        "        G_FAIL(\"drop failed\\n\");\n"
        "    }\n"
        "}\n");
}

void handle_drop(struct emitter* em, uint32_t t, const char* expr, int ptr) {
    char fn[CX_MAX];
    drop_fn(em, t, fn);
    if (fn[0] == 0) {
        return;
    }
    if (type_is_handle(em->ck, t)) {
        eline(em, "%s(%s);", fn, expr);
    } else {
        eline(em, "%s(%s%s);", fn, ptr ? "" : "&", expr);
    }
}

void handle_drops(struct emitter* em, uint32_t from) {
    for (uint32_t b = em->bind_count; b > from; b--) {
        const struct ebind* eb = &em->binds[b - 1];
        if (!eb->owns) {
            continue;
        }
        if (eb->mflag[0] != 0) {
            eline(em, "if (!%s) {", eb->mflag);
            em->indent++;
        }
        handle_drop(em, eb->type, eb->cname, varsize(em, eb->type));
        if (eb->mflag[0] != 0) {
            eclose(em);
        }
    }
}

void consume(struct emitter* em, uint32_t n) {
    uint32_t m = consumed_name(em->st, n);
    if (!m)
        return;
    uint32_t b = bind_find(em, at(em, m)->tok);
    if (b != 0 && em->binds[b].kind == EB_NARROW) {
        b = em->binds[b].node;
    }
    if (b == 0 || em->binds[b].kind != EB_LOCAL || !em->binds[b].owns) {
        return;
    }
    if (em->binds[b].mflag[0] == 0) {
        check_error(
            em->ck, 8, "Type", "a handle moved out of a binding without a flag"); /* a bug */
        return;
    }
    eline(em, "%s = 1;", em->binds[b].mflag);
}
