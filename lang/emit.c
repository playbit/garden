/* lang/emit.c: the C emission of the Garden app language (docs/lang_plan.md
 * A4): the driver, the three output regions (types, declarations, code),
 * the C declaration of every type the program uses, the function
 * instances as C functions, the scopes and the frames. lang/cexpr.c and
 * lang/ccall.c write the bodies.
 *
 * The emitted file includes cell/sys.h and cell/cell.h, defines cell_main
 * and uses nothing the runtime does not provide: hcall, hcall_push,
 * hcall_flush, cell_ticks, cell_ticks_per_second, memset, memcpy. It has
 * no undefined behavior by construction: checked arithmetic with
 * __builtin_*_overflow, a checked divisor, every index bounds-checked,
 * every value assigned before it is read, no pointer arithmetic the
 * checker has not bounded. A failed check writes one line and takes the
 * brk #0 path cell_assert takes, so the fault record's ELR names the site.
 *
 * Names are deterministic: a type by its structure (g_opt_int,
 * g_fix4_byte, struct T_Item), an instance by its function and its number
 * among the function's instances (f_fold_2), a local by its name and its
 * frame (v_x_3), a temporary by a per-function counter (t7). Nothing is
 * iterated in address order. Decisions where the plan leaves a choice
 * open are marked "Decision:". */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"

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

static void buf_printf(struct ebuf* b, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    buf_vprintf(b, fmt, ap);
    va_end(ap);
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
    for (uint32_t i = 0; i < em->indent; i++) {
        buf_put(&em->code, "    ", 4);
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

const char* tok_cstr(struct emitter* em, uint32_t tok, char* buf) {
    int n = tok_len(em->ck, tok);
    memcpy(buf, tok_text(em->ck, tok), (size_t)n);
    buf[n] = 0;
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
    char name[40];
    if (em->ck->def != 0) {
        tok_cstr(em, em->ck->defs[em->ck->def].tok, name);
    } else {
        strcpy(name, "?");
    }
    eline(em, "G_FAIL(\"%s:%u %s\\n\");", name, em->ck->stmt, what);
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
 * name, a constructor word and its argument joined by "_", a fix with its
 * count, a tuple with its arity: "opt_ref_Item", "fix4_byte",
 * "tup2_int_int". Prefix words of fixed arity, so the name is unique. */
static void tname(struct emitter* em, uint32_t t, char* buf, uint32_t max, uint32_t depth) {
    const struct type* x = ty(em, t);
    char               tmp[40];
    if (depth > PARSE_DEPTH_MAX) {
        return;
    }
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM:  sappend(buf, max, "%s", tok_cstr(em, em->ck->defs[x->a].tok, tmp)); return;
        case TY_OPT:   sappend(buf, max, "opt_"); break;
        case TY_REF:   sappend(buf, max, "ref_"); break;
        case TY_VIEW:  sappend(buf, max, "view_"); break;
        case TY_FIX:   sappend(buf, max, "fix%u_", x->b); break;
        case TY_CAP:   sappend(buf, max, "cap"); return;
        case TY_TUPLE: {
            sappend(buf, max, "tup%u", count_types(em->ck, x->a));
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b) {
                sappend(buf, max, "_");
                tname(em, ty(em, l)->a, buf, max, depth + 1);
            }
            return;
        }
        default:
            sappend(buf, max, "%s", x->kind <= TY_CELL ? scalar_word[x->kind] : "none");
            return;
    }
    tname(em, x->a, buf, max, depth + 1);
}

/* The growable and later-step types, refused where a value of one would be
 * declared, with the step that brings them (lang.md 5). */
int type_refused(struct emitter* em, uint32_t t) {
    const struct type* x = ty(em, t);
    char               buf[TYPE_STR_MAX];
    switch (x->kind) {
        case TY_VEC:
        case TY_ARR:
        case TY_BOUND:
        case TY_PACKED:
        case TY_LINK:
            refuse(em, E_GROWABLE, "Growable", "%s (A5)", type_str(em->ck, t, buf));
            return 1;
        case TY_CHAN:
        case TY_TASK:
            refuse(em, E_COROUTINE, "Coroutine", "%s (A6)", type_str(em->ck, t, buf));
            return 1;
        case TY_CELL: refuse(em, E_ACTOR, "Actor", "cell (A7)"); return 1;
        case TY_OPT:
        case TY_REF:
        case TY_VIEW:
        case TY_FIX:  return type_refused(em, x->a);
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

/* A rec as a struct of its fields in declaration order, an enum as a byte
 * tag and a union of its variants' fields (lang.md 3, "What the compiler
 * settles"): C's natural alignment reproduces the layout of lang/stacks.c.
 * Decision: a variant without fields has no union member, an enum whose
 * variants have none has no union, and a rec without fields gets one
 * padding byte, since C11 has no empty struct. */
static void type_decl_def(struct emitter* em, uint32_t t) {
    const struct type* x = ty(em, t);
    const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
    char               name[40];
    char               cb[CX_MAX];
    tok_cstr(em, em->ck->defs[x->a].tok, name);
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
    buf_printf(&em->types, "struct T_%s {\n", name);
    if (body->kind == N_REC) {
        if (body->a == 0) {
            buf_printf(&em->types, "    uint8_t pad;\n");
        }
        for (uint32_t p = body->a; p != 0; p = at(em, p)->next) {
            char fname[40];
            buf_printf(
                &em->types,
                "    %s f_%s;\n",
                ctype(em, field_type(em->ck, p), cb),
                tok_cstr(em, at(em, p)->tok, fname));
        }
        buf_printf(&em->types, "};\n");
        return;
    }
    buf_printf(&em->types, "    uint8_t tag;\n");
    int any = 0;
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
        any |= at(em, v)->a != 0;
    }
    if (any) {
        buf_printf(&em->types, "    union {\n");
        for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
            if (at(em, v)->a == 0) {
                continue;
            }
            buf_printf(&em->types, "        struct {");
            for (uint32_t p = at(em, v)->a; p != 0; p = at(em, p)->next) {
                char fname[40];
                buf_printf(
                    &em->types,
                    " %s f_%s;",
                    ctype(em, field_type(em->ck, p), cb),
                    tok_cstr(em, at(em, p)->tok, fname));
            }
            buf_printf(&em->types, " } %s;\n", tok_cstr(em, at(em, v)->tok, name));
        }
        buf_printf(&em->types, "    } u;\n");
    }
    buf_printf(&em->types, "};\n");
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
    name[0] = 0;
    tname(em, t, name, sizeof name, 0);
    switch (x->kind) {
        case TY_REC:
        case TY_ENUM: type_decl_def(em, t); return;
        case TY_OPT:
            /* an opt of a value: a byte tag and the value (lang.md 3) */
            buf_printf(
                &em->types,
                "typedef struct { uint8_t tag; %s v; } g_%s;\n",
                ctype(em, x->a, cb),
                name);
            return;
        case TY_VIEW:
            buf_printf(
                &em->types,
                "typedef struct { %s* data; int64_t len; } g_%s;\n",
                ctype(em, x->a, cb),
                name);
            return;
        case TY_FIX:
            buf_printf(
                &em->types,
                "typedef struct { %s a[%u]; } g_%s;\n",
                ctype(em, x->a, cb),
                x->b,
                name);
            return;
        case TY_TUPLE: {
            uint32_t i = 0;
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b) {
                ctype(em, ty(em, l)->a, cb);
            }
            buf_printf(&em->types, "typedef struct {");
            for (uint32_t l = x->a; l != 0; l = ty(em, l)->b, i++) {
                buf_printf(&em->types, " %s r%u;", ctype(em, ty(em, l)->a, cb), i);
            }
            buf_printf(&em->types, " } g_%s;\n", name);
            return;
        }
        default: return;
    }
}

/* The C type of t. An opt of a reference or a view is the reference or
 * view itself, with a null pointer for None (lang.md 3). Decision: bool is
 * uint8_t holding 0 or 1, a capability is its int64_t handle, a fix is a
 * struct around the array so that it is copied and returned by value. */
const char* ctype(struct emitter* em, uint32_t t, char* buf) {
    const struct type* x = ty(em, t);
    char               name[CX_MAX];
    buf[0] = 0;
    switch (x->kind) {
        case TY_UNIT:
        case TY_NEVER: strcpy(buf, "void"); return buf;
        case TY_CAP:   strcpy(buf, "int64_t"); return buf;
        case TY_REF:
            ctype(em, x->a, buf);
            strcat(buf, "*");
            return buf;
        case TY_OPT:
            if (ty(em, x->a)->kind == TY_REF || ty(em, x->a)->kind == TY_VIEW) {
                return ctype(em, x->a, buf);
            }
            break;
        case TY_REC:
        case TY_ENUM:
            type_decl(em, t);
            snprintf(buf, CX_MAX, "struct T_%s", tok_cstr(em, em->ck->defs[x->a].tok, name));
            return buf;
        case TY_VIEW:
        case TY_FIX:
        case TY_TUPLE: break;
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
    name[0] = 0;
    tname(em, t, name, sizeof name, 0);
    snprintf(buf, CX_MAX, "g_%s", name);
    return buf;
}

/* ---- temporaries and labels ---------------------------------------------- */

const char* temp_new(struct emitter* em, uint32_t t, char* buf) {
    char cb[CX_MAX];
    snprintf(buf, CX_MAX, "t%u", ++em->temps);
    eline(em, "%s %s;", ctype(em, t, cb), buf);
    return buf;
}

const char* temp_init(struct emitter* em, uint32_t t, const char* init, char* buf) {
    char cb[CX_MAX];
    snprintf(buf, CX_MAX, "t%u", ++em->temps);
    eline(em, "%s %s = %s;", ctype(em, t, cb), buf, init);
    return buf;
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

struct ebind* bind_local(
    struct emitter* em, uint32_t tok, const char* word, uint32_t type, const char* cname) {
    struct ebind* b = bind_new(em, EB_LOCAL, tok, word, type);
    snprintf(b->cname, sizeof b->cname, "%s", cname);
    return b;
}

struct ebind* bind_block(struct emitter* em, uint32_t tok, uint32_t type, uint32_t block) {
    struct ebind* b = bind_new(em, EB_BLOCK, tok, NULL, type);
    b->node = block;
    return b;
}

void bind_narrow(struct emitter* em, uint32_t b, uint32_t type) {
    struct ebind* n = bind_new(em, EB_NARROW, em->binds[b].tok, em->binds[b].word, type);
    n->node = b;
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
    if (word == NULL) {
        tok_cstr(em, tok, name);
    } else {
        snprintf(name, sizeof name, "%s", word);
    }
    snprintf(buf, CX_MAX, "v_%s_%u", name, frame_top(em)->id);
    return buf;
}

/* ---- instances ----------------------------------------------------------- */

const char* inst_name(struct emitter* em, uint32_t g, char* buf) {
    uint32_t d = em->ck->gnodes[g].def;
    char     name[40];
    tok_cstr(em, em->ck->defs[d].tok, name);
    if (em->inst_total[d] == 1) {
        snprintf(buf, CX_MAX, "f_%s", name);
    } else {
        snprintf(buf, CX_MAX, "f_%s_%u", name, em->inst_no[g]);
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
 * The parameters are bound as locals of the frame. */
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
    sappend(sig, max, "static %s %s(", ctype(em, result, cb), inst_name(em, g, name));
    uint32_t l = ty(em, s)->a;
    if (l == 0) {
        sappend(sig, max, "void");
    }
    for (uint32_t p = fn->a; p != 0; p = at(em, p)->next, l = ty(em, l)->b) {
        uint32_t t = type_subst(ck, ty(em, l)->a, gn->bindings);
        type_refused(em, t);
        local_name(em, at(em, p)->tok, NULL, name);
        bind_local(em, at(em, p)->tok, NULL, t, name);
        sappend(sig, max, "%s%s %s", p == fn->a ? "" : ", ", ctype(em, t, cb), name);
    }
    sappend(sig, max, ")");
}

/* One instance as a C function: its prototype into the declarations, its
 * body into the code. A generic instance has its types refreshed on the
 * nodes first, as the stacks pass does. */
static void emit_function(struct emitter* em, uint32_t g) {
    struct checker*     ck = em->ck;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            d = gn->def;
    const struct node*  fn = at(em, ck->defs[d].node);
    char                sig[FN_PARAMS_MAX * CX_MAX];
    char                name[40];
    tok_cstr(em, ck->defs[d].tok, name);
    ck->def = d;
    ck->stmt = 0;
    if (fn->c == 0) {
        refuse(em, E_UNDEFINED, "Undefined", "%s has no body", name);
        return;
    }
    if (fn->flags & NF_RAW) {
        refuse(em, E_RAW, "Raw", "raw fn %s (A9)", name);
        return;
    }
    if (ck->defs[d].nvars != 0) {
        check_instance(ck, g);
        ck->def = d;
        ck->stmt = 0;
    }
    em->temps = 0;
    em->labels = 0;
    em->loops = 0;
    uint32_t       mark = scope_mark(em);
    struct eframe* fr = frame_push(em, EF_FN, 0);
    fr->gnode = g;
    fr->def = d;
    uint32_t s = ck->defs[d].type;
    fr->result = type_subst(ck, type_results(ck, ty(em, s)->b), gn->bindings);
    fn_signature(em, g, sig, sizeof sig);
    buf_printf(&em->decls, "%s;\n", sig);
    eline(em, "");
    eline(em, "%s {", sig);
    em->indent++;
    for (uint32_t b = mark; b < em->bind_count; b++) {
        eline(em, "(void)%s;", em->binds[b].cname);
    }
    if (fr->result == TY_UNIT) {
        emit_body(em, g, NULL);
    } else {
        /* the body's value through a temporary; a return inside returns */
        char res[CX_MAX];
        temp_new(em, fr->result, res);
        emit_body(em, g, res);
        eline(em, "return %s;", res);
    }
    em->indent--;
    eline(em, "}");
    frame_pop(em);
    scope_release(em, mark);
    em->gstate[g] = 2;
}

/* ---- definitions --------------------------------------------------------- */

static uint32_t find_main(struct emitter* em) {
    struct checker* ck = em->ck;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind == D_FN && tok_is(ck, ck->defs[d].tok, "main")) {
            return d;
        }
    }
    return 0;
}

/* Every global as static data, zero at start and initialized at the top of
 * cell_main in definition order (Decision: an initializer is any
 * expression, so it runs before main rather than being a C constant).
 * Persistent roots and placed globals are later steps'. */
static void emit_globals(struct emitter* em) {
    struct checker* ck = em->ck;
    char            cb[CX_MAX];
    char            name[40];
    char            v[CX_MAX];
    for (uint32_t d = 1; d < ck->def_count; d++) {
        const struct def*  def = &ck->defs[d];
        const struct node* g = at(em, def->node);
        ck->def = d;
        ck->stmt = 0;
        if (def->kind == D_PERSIST) {
            refuse(em, E_PERSISTENT, "Persistent", "persist %s (A8)", tok_cstr(em, def->tok, name));
            continue;
        }
        if (def->kind != D_GLOBAL) {
            continue;
        }
        if (g->c != 0) {
            refuse(
                em,
                E_RAW,
                "Raw",
                "%s on a global (A9)",
                at(em, g->c)->kind == N_ALIGN ? "align" : "section");
            continue;
        }
        if (type_refused(em, def->type)) {
            continue;
        }
        buf_printf(
            &em->decls,
            "static %s gv_%s;\n",
            ctype(em, def->type, cb),
            tok_cstr(em, def->tok, name));
        if (g->b != 0) {
            ck->stmt = 1;
            xemit(em, g->b, v);
            coerce(em, v, ck->ntype[g->b], def->type, v);
            eline(em, "gv_%s = %s;", name, v);
        }
    }
    ck->def = 0;
}

/* The prologue: what every emitted file defines for itself. G_FAIL writes
 * one line and takes the brk #0 path cell_assert takes; the handler never
 * returns, so the unreachable after it is true. */
static void emit_prologue(struct emitter* em) {
    buf_printf(
        &em->types,
        "/* %s, emitted by lang build (docs/lang_plan.md A4). Do not edit. */\n"
        "#include \"cell/sys.h\"\n"
        "#include \"cell/cell.h\"\n"
        "\n"
        "#define G_FAIL(msg) \\\n"
        "    do { \\\n"
        "        g_write(msg, sizeof msg - 1); \\\n"
        "        __asm__ volatile(\"brk #0\"); \\\n"
        "        __builtin_unreachable(); \\\n"
        "    } while (0)\n"
        "\n"
        "static inline __attribute__((unused)) void g_write(const void* p, int64_t n) {\n"
        "    int64_t r = hcall(SYS_OP_WRITE, (uint64_t)(uintptr_t)p, (uint64_t)n, 0, 0, 0, 0);\n"
        "    if (r != n) {\n"
        "        __asm__ volatile(\"brk #0\");\n"
        "        __builtin_unreachable();\n"
        "    }\n"
        "}\n"
        "\n"
        "static inline __attribute__((unused)) int64_t g_trunc(double x, const char* msg, int64_t "
        "n) {\n"
        "    if (!(x > -9223372036854775808.0 && x < 9223372036854775808.0)) {\n"
        "        g_write(msg, n);\n"
        "        __asm__ volatile(\"brk #0\");\n"
        "        __builtin_unreachable();\n"
        "    }\n"
        "    return (int64_t)x;\n"
        "}\n"
        "\n",
        em->path);
}

/* cell_main: the globals' initializers, then main. If main returns, the
 * runtime exits the cell with 0 (cell/cell.h). */
static void emit_main(struct emitter* em, uint32_t d) {
    char name[CX_MAX];
    em->temps = 0;
    em->labels = 0;
    em->loops = 0;
    struct eframe* fr = frame_push(em, EF_FN, 0);
    fr->result = TY_UNIT;
    eline(em, "void cell_main(const struct sys_boot_info* boot) {");
    em->indent++;
    eline(em, "(void)boot;");
    emit_globals(em);
    uint32_t g = inst_of_def(em, d);
    eline(em, "%s();", inst_need(em, g, name));
    em->indent--;
    eline(em, "}");
    frame_pop(em);
}

uint32_t emit(
    struct emitter* em, struct checker* ck, struct stacks* st, const char* path, FILE* out) {
    uint32_t errors = ck->errors;
    char*    mem = (char*)(em + 1);
    memset(em, 0, sizeof *em);
    em->ck = ck;
    em->st = st;
    em->path = path;
    em->types.s = mem;
    em->types.max = EMIT_TYPES_MAX;
    em->decls.s = mem + EMIT_TYPES_MAX;
    em->decls.max = EMIT_DECLS_MAX;
    em->code.s = mem + EMIT_TYPES_MAX + EMIT_DECLS_MAX;
    em->code.max = EMIT_CODE_MAX;
    em->bind_count = 1; /* index 0 is none */
    em->frame_count = 1;
    memset(&em->frames[0], 0, sizeof em->frames[0]);
    inst_number(em);
    uint32_t d = find_main(em);
    if (d == 0) {
        ck->def = 0;
        check_error(ck, 7, "Unresolved", "fn main");
        return ck->errors - errors;
    }
    const struct node* fn = at(em, ck->defs[d].node);
    if (fn->a != 0 || fn->b != 0 || fn->c == 0) {
        ck->def = d;
        ck->stmt = 0;
        check_error(ck, 8, "Type", "main takes no parameters, has no result and has a body");
        return ck->errors - errors;
    }
    emit_prologue(em);
    emit_main(em, d);
    /* Bound: each instance is queued once. */
    while (em->work_head < em->work_tail) {
        emit_function(em, em->work[em->work_head++]);
    }
    if (ck->errors != errors) {
        return ck->errors - errors;
    }
    if (em->types.overflow || em->decls.overflow || em->code.overflow) {
        fprintf(
            stderr,
            "lang: the C of %s does not fit %u bytes\n",
            path,
            EMIT_TYPES_MAX + EMIT_DECLS_MAX + EMIT_CODE_MAX);
        return UINT32_MAX;
    }
    if (fwrite(em->types.s, 1, em->types.len, out) != em->types.len || fwrite("\n", 1, 1, out) != 1
        || fwrite(em->decls.s, 1, em->decls.len, out) != em->decls.len
        || fwrite(em->code.s, 1, em->code.len, out) != em->code.len)
    {
        fputs("lang: cannot write the C\n", stderr);
        return UINT32_MAX;
    }
    return 0;
}
