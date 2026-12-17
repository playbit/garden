/* N0. Test-only exchange between the current checker and the G compiler.
 * Emit typed operands in evaluation order, then their operation. If and for
 * delimit nested statements so the G reader needs no recursive traversal.
 * IDs and lines are relative to the function. Nothing depends on the order
 * of files, names or types in the checker. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/run.h"

enum op {
    FN = 1,
    PARAM,
    END_FN,
    LITERAL,
    LOCAL,
    LEN,
    LOAD,
    STORE,
    ADD,
    EQ = 11,
    NE,
    LT,
    LE,
    GT,
    GE,
    IF,
    ELSE,
    END_IF,
    FOR,
    END_FOR,
    RETURN,
    LET,
    SET,
    DROP
};
enum kind { UNIT, INT, BYTE, BOOL, STR, VIEW, UNSUPPORTED };

enum { RECORDS = 1024, LOCALS = 32 };
struct writer {
    struct checker* ck;
    uint8_t         bytes[8 + RECORDS * 16];
    uint32_t        count;
    uint32_t        start;
    uint32_t        ids;
    uint32_t        depth;
    uint32_t        local[SCOPE_MAX + 1];
};

static enum kind kind(const struct checker* ck, uint32_t t) {
    switch (ck->types[t].kind) {
        case TY_UNIT:
        case TY_NEVER: return UNIT;
        case TY_INT:   return INT;
        case TY_BYTE:  return BYTE;
        case TY_BOOL:  return BOOL;
        case TY_SLICE: return ck->types[t].a == TY_BYTE ? STR : UNSUPPORTED;
        case TY_VIEW:  return ck->types[t].a == TY_BYTE ? VIEW : UNSUPPORTED;
        default:       return UNSUPPORTED;
    }
}

static void put32(uint8_t* p, uint32_t v) {
    for (unsigned i = 0; i < 4; i++)
        p[i] = (uint8_t)(v >> (8 * i));
}

static bool record(
    struct writer*     w,
    const struct node* e,
    enum op            op,
    enum kind          type,
    uint32_t           id,
    uint64_t           value) {
    const struct unit* u = w->ck->u;
    uint32_t           line = 1 + lex_lines(u->src, w->start, u->toks[e->tok].off);
    if (line > UINT16_MAX || w->count == RECORDS || type == UNSUPPORTED)
        return false;
    uint8_t* p = w->bytes + 8 + 16 * w->count++;
    p[0] = (uint8_t)op;
    p[1] = (uint8_t)type;
    p[2] = (uint8_t)line;
    p[3] = (uint8_t)(line >> 8);
    put32(p + 4, id);
    put32(p + 8, (uint32_t)value);
    put32(p + 12, (uint32_t)(value >> 32));
    return true;
}

/* The resolver numbers a reference by its stack position. Assign permanent
 * numbers even to bindings whose positions are later reused. */
static bool record_binding(struct writer* w, const struct node* e, enum op op, enum kind type) {
    if (w->ids == LOCALS || w->depth == SCOPE_MAX)
        return false;
    w->local[++w->depth] = ++w->ids;
    return record(w, e, op, type, w->ids, 0);
}

static bool local(struct writer* w, const struct node* e, enum op op, enum kind type) {
    uint32_t slot = w->ck->u->tok_local[e->tok];
    return slot && slot <= w->depth && w->local[slot] && record(w, e, op, type, w->local[slot], 0);
}

static bool expression(struct writer* w, uint32_t n);

static bool body(struct writer* w, uint32_t n, bool discard) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    if (!expression(w, n))
        return false;
    return !discard || kind(ck, ck->ntype[n]) == UNIT || record(w, e, DROP, UNIT, 0, 0);
}

static bool binary(struct writer* w, const struct node* e, enum kind type) {
    uint8_t k = w->ck->u->toks[e->tok].kind;
    if (!expression(w, e->a))
        return false;
    if (k == T_ANDAND || k == T_OROR) {
        bool and = k == T_ANDAND;
        return record(w, e, IF, BOOL, 0, 0)
            && (and ? expression(w, e->b) : record(w, e, LITERAL, BOOL, 0, 1))
            && record(w, e, ELSE, UNIT, 0, 0)
            && (and ? record(w, e, LITERAL, BOOL, 0, 0) : expression(w, e->b))
            && record(w, e, END_IF, UNIT, 0, 0);
    }
    enum op op;
    switch (k) {
        case T_PLUS:
            if (type != INT)
                return false;
            op = ADD;
            break;
        case T_EQEQ: op = EQ; break;
        case T_NE:   op = NE; break;
        case T_LT:   op = LT; break;
        case T_LE:   op = LE; break;
        case T_GT:   op = GT; break;
        case T_GE:   op = GE; break;
        default:     return false;
    }
    return expression(w, e->b) && record(w, e, op, type, 0, 0);
}

/* Recursion follows the parsed expression tree, bounded by PARSE_DEPTH_MAX. */
static bool expression(struct writer* w, uint32_t n) {
    struct checker*    ck = w->ck;
    const struct unit* u = ck->u;
    const struct node* e = &u->nodes[n];
    const struct node* a = &u->nodes[e->a];
    enum kind          type = kind(ck, ck->ntype[n]);
    uint32_t           mark = w->depth;
    switch (e->kind) {
        case N_BLOCK:
            for (uint32_t s = e->b; s; s = u->nodes[s].next) {
                if (!body(w, s, u->nodes[s].next != 0))
                    return false;
            }
            w->depth = mark;
            return true;
        case N_FOR:
            if (a->kind != N_RANGE || !expression(w, a->a) || !expression(w, a->b)
                || !record_binding(w, e, FOR, INT) || !body(w, e->b, true))
                return false;
            w->depth = mark;
            return record(w, e, END_FOR, UNIT, 0, 0);
        case N_IF:
            if (!expression(w, e->a) || !record(w, e, IF, type, 0, 0)
                || !body(w, e->b, type == UNIT))
                return false;
            w->depth = mark;
            if (!record(w, e, ELSE, UNIT, 0, 0) || (e->c && !body(w, e->c, type == UNIT)))
                return false;
            w->depth = mark;
            return record(w, e, END_IF, UNIT, 0, 0);
        case N_RETURN:
            return (!e->a || expression(w, e->a))
                && record(w, e, RETURN, e->a ? kind(ck, ck->ntype[e->a]) : UNIT, 0, 0);
        case N_LET:
            if (a->next || !expression(w, e->b))
                return false;
            if (u->toks[a->tok].kind == T_BLANK) {
                /* The blank has a slot in the resolver but no emitted binding. */
                if (w->depth == SCOPE_MAX)
                    return false;
                w->local[++w->depth] = 0;
                return record(w, e, DROP, UNIT, 0, 0);
            }
            return record_binding(w, e, LET, kind(ck, ck->ntype[e->b]));
        case N_ASSIGN:
            /* As in lang/cexpr.c, evaluate the value before the place. */
            if (!expression(w, e->b))
                return false;
            if (a->kind == N_NAME)
                return local(w, a, SET, kind(ck, ck->ntype[e->a]));
            return a->kind == N_INDEX && expression(w, a->a) && expression(w, a->b)
                && record(w, a, STORE, UNIT, 0, 0);
        case N_FIELD:
            return tok_is(ck, e->tok, "len") && expression(w, e->a)
                && record(w, e, LEN, type, 0, 0);
        case N_INDEX:
            return expression(w, e->a) && expression(w, e->b) && record(w, e, LOAD, type, 0, 0);
        case N_NAME:   return local(w, e, LOCAL, type);
        case N_BINARY: return binary(w, e, type);
        case N_BOOL:   return record(w, e, LITERAL, type, 0, u->toks[e->tok].kind == T_TRUE);
        case N_UNARY:
        case N_INT:    {
            uint64_t           value;
            const struct node* num = e->kind == N_UNARY ? a : e;
            if (num->kind != N_INT || num->a || !tok_u64(u, num->tok, &value))
                return false;
            if (num != e) {
                if (u->toks[e->tok].kind != T_MINUS)
                    return false;
                value = 0 - value;
            }
            return record(w, e, LITERAL, type, 0, value);
        }
        default: return false;
    }
}

static bool function(struct writer* w, uint32_t d, uint32_t id) {
    struct checker*    ck = w->ck;
    const struct node* fn = &ck->u->nodes[ck->defs[d].node];
    const struct type* sig = &ck->types[ck->defs[d].type];
    enum kind          result = kind(ck, type_results(ck, sig->b));
    w->ids = w->depth = 0;
    w->start = ck->u->toks[fn->tok].off;
    if (fn->flags || !record(w, fn, FN, result, id, 0))
        return false;
    uint32_t list = sig->a;
    for (uint32_t p = fn->a; p; p = ck->u->nodes[p].next) {
        if (!record_binding(w, &ck->u->nodes[p], PARAM, kind(ck, ck->types[list].a)))
            return false;
        list = ck->types[list].b;
    }
    if (!body(w, fn->c, result == UNIT))
        return false;
    if (ck->ntype[fn->c] != TY_NEVER && !record(w, &ck->u->nodes[fn->c], RETURN, result, 0, 0))
        return false;
    return record(w, fn, END_FN, UNIT, 0, 0);
}

static void stream(void* arg, const char* bytes, uint32_t len) {
    fwrite(bytes, 1, len, arg);
}

static int export_runtime(struct checker* ck, char* passes, FILE* file, FILE* control) {
    uint32_t entries[3];
    int      status = check_runtime(ck, passes, entries);
    if (status)
        return status;
    struct writer w = { .ck = ck, .bytes = "N0G1" };
    for (uint32_t i = 0; i < 3; i++) {
        if (!function(&w, entries[i], i + 1)) {
            char name[DEF_STR_MAX];
            fprintf(
                stderr,
                "%s: unsupported native input or capacity exceeded after %u records\n",
                def_str(ck, entries[i], name),
                w.count);
            return 1;
        }
    }
    put32(w.bytes + 4, w.count);
    if (control) {
        struct out out = { stream, control };
        if (emit_checked_runtime(ck, passes, entries, &out) || ferror(control))
            return 1;
    }
    size_t size = 8 + 16 * w.count;
    return fwrite(w.bytes, 1, size, file) == size ? 0 : 2;
}

int main(int argc, char** argv) {
    if (argc != 3 && argc != 4) {
        fputs("usage: export src output [control.c]\n", stderr);
        return 2;
    }
    FILE*  output = fopen(argv[2], "wb");
    FILE*  control = argc == 4 ? fopen(argv[3], "wb") : NULL;
    size_t unit = run_unit_bytes();
    char*  arena = malloc(unit + sizeof(struct checker) + run_pass_bytes(RUN_BUILD));
    if (!output || (argc == 4 && !control) || !arena) {
        perror("export");
        return 2;
    }
    struct out  err = { stream, stderr };
    struct unit u;
    run_unit(&u, arena, 1, &err);
    struct checker* ck = (void*)(arena + unit);
    int             status = 1;
    if (tree_load(&u, argv[1], 0) && !parse(&u) && !check_begin(ck, &u))
        status = export_runtime(ck, (char*)(ck + 1), output, control);
    free(arena);
    if (control && fclose(control))
        status = 2;
    if (fclose(output))
        status = 2;
    return status;
}
