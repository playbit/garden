/* N0. Test-only exchange between the current checker and the G compiler.
 * Emit typed operands in evaluation order, then their operation. If and for
 * delimit nested statements so the G reader needs no recursive traversal.
 * IDs and source sites are relative to the function. Runtime and ABI
 * fixtures use line numbers. Programs count top-level statements, as
 * the ordinary app diagnostics do. Nothing depends on the order
 * of files, names or types in the checker. */
#include "lang/out.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/run.h"
#include "cell/sys.h"
#include "lang/num.h"
#include "lib/schema.h"

program_validator native_validate;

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
    DROP,
    CALL,
    INTEXT,
    FIELD,
    WRITE,
    EXIT,
    SUB,
    MUL,
    DIV,
    REM,
    STRING,
    CHUNK,
    BUILTIN,
    NAME,
    BITAND,
    BITOR,
    BITXOR,
    SHL,
    SHR,
    NOT,
    NEG,
    LOOP,
    LOOP_COND,
    END_LOOP,
    BREAK,
    CONTINUE,
    TYPE,
    PART,
    INIT_FIELD,
    MAKE,
    ZERO,
    SET_FIELD,
    SLICE,
    COPY = 59,
    PUSH,
    TRIM,
    ADDR,
    DEREF,
    STORE_REF,
    FIELD_ADDR,
    INDEX_ADDR,
    NULL_REF,
    PRESENT,
    LINK_LOAD,
    LINK_STORE,
    GLOBAL,
    GET_GLOBAL,
    SET_GLOBAL,
    INIT_GLOBAL,
    GLOBAL_ADDR,
    COMMIT,
    BEGIN_MAKE,
    END_MAKE,
    BEGIN_PUSH,
    END_PUSH,
    MESSAGE_SCHEMA,
    VARIANT_TAG = 82,
    ASSETS = 86,
    PROGRAM = 87,
    SPACES = 88,
    SPAWN = 95,
    SPAWN_CELL,
    ROOT_START,
    SPAWN_PROG,
    INLINE_SCOPE,
    LEAVE_INLINE,
    END_INLINE,
    TUPLE_COPY,
    STACK_IDLE,
    SPAWN_PREPARED
};
enum intrinsic {
    PUT = 1,
    PANIC,
    ASSERT,
    HZ,
    TICKS,
    CLOCK_READ,
    NOP,
    PUSH_NOP,
    FLUSH,
    PRINT_BEGIN,
    PRINT_ARG,
    PRINT_END,
    PUSH_WRITE,
    TRY,
    WAIT_UNTIL,
    WALLTIME = 16,
    RANDOM_BYTES,
    ERASE_BYTES,
    BLIT,
    HASH_BYTES,
    AES_BYTES,
    GHASH_MUL,
    READ_BYTES,
    WRITE_BYTES,
    ATOMIC_LOAD,
    ATOMIC_STORE,
    ATOMIC_ADD,
    ATOMIC_SWAP,
    ATOMIC_CAS,
    ATOMIC_FENCE,
    MEM_CREATE,
    MEM_SIZE,
    MEM_READ,
    MEM_WRITE,
    MEM_MAP,
    MEM_VIEW,
    MEM_SLICE,
    MEM_CLONE,
    MEM_DROP,
    TRY_CREATE,
    TRY_MAP,
    ENCODE = 48,
    DECODE,
    YIELD_TASK = 64,
    WAIT_TASK,
    CHANNEL_PAIR,
    SEND_WORD,
    RECV_WORD,
    TRY_SEND,
    TRY_RECV,
    WAIT_CELL,
    GET_BLOB = 73,
    WIRE_CHANNEL = 74,
    SELECT_START = 80,
    SELECT_RECV,
    SELECT_SEND,
    SELECT_UNTIL,
    SELECT_WAIT,
    SELECT_SENT,
    SELECT_RECEIVED,
    SELECT_TYPED,
    SEND_RECORD = 90,
    RECV_RECORD,
    SPLIT_MAILBOX,
    RECV_FLAT,
    RECV_TYPED,
    SEND_PACKED,
    SEND_BYTES,
    RECV_BYTES,
    SEND_RAW,
    LEND,
    WAIT_LOAN,
    SELECT_RECORD,
    CHECK_LINKS,
    FIXED_CHANNEL = 110,
    ARRAY_CHANNEL = 111,
    PACKED_CHANNEL = 112,
    RECV_PACKED,
    SEND_SIZED = 114,
    RECV_SIZED,
    SIZED_CHANNEL,
    SELECT_CELL = 117,
    SELECT_END,
    SELECT_CAP,
    SELECT_SIZED,
    POST_RECORD = 121,
    SELECT_ARRAY,
    SELECT_EXPECT,
    RECORD_MOUNT = 125,
    RECORD_STAGE,
    RECORD_EDIT,
    RECORD_EDIT_READ,
    RECORD_ADOPT,
    RECORD_WRITE,
    RECORD_READ,
    RECORD_HASH,
    RECORD_HASH_STEP,
    RECORD_FINISH,
    RECORD_PUBLISH,
    RECORD_RETRY,
    RECORD_DROP,
    RECORD_GRANT,
    RECORD_MAP,
    MAIL_OFFER,
    DISPLAY_INFO,
    DISPLAY_MAP,
    DISPLAY_PRESENT,
    DISPLAY_FRAMES,
    INPUT_EVENTS,
    INPUT_CARET,
    SEND_ARRAY = 147,
    RECV_ARRAY,
    REPLICA_LIMITS = 150,
    REPLICA_RETIRE,
    REPLICA_OPEN,
    REPLICA_FLUSH,
    REPLICA_READ,
    REPLICA_WRITE,
    REPLICA_PUBLISH,
    REPLICA_USAGE,
    REPLICA_ROOT,
    MAIL_VALID = 160,
    RECV_PACKET,
    MAIL_PREFETCH,
    MAIL_SUBMIT,
    MAIL_MANY,
    MAIL_SHARE,
    INPUT_WRITE,
    INSTANCE_INSPECT,
    INSTANCE_IDENTITY,
    INSTANCE_STOP,
    INSTANCE_SPACES,
    INSTANCE_OPEN_BOOT,
    INSTANCE_START,
    CLIPBOARD_OPEN = 190,
    OBJ_NEW = 173,
    OBJ_OPEN,
    OBJ_MOVE,
    OBJ_REF,
    KVTS_RESET,
    KVTS_INSERT,
    KVTS_BEGIN,
    KVTS_NEXT,
    KVTS_SELECTED,
    KVTS_PULL,
    KVTS_SNAPSHOT,
    KVTS_FEED,
    KVTS_CANCEL = 192,
    REPLICA_ADAPT,
    REPLICA_IDENTIFY,
    REPLICA_RESTRICT,
    REPLICA_SELECTED,
    REPLICA_UNWATCH,
    INSTANCE_CHANGES,
    SPACE_READ,
    SPACE_WRITE,
    CACHE_READ,
    CACHE_ASSETS,
    INSTANCE_START_PROGRAM
};
enum kind {
    UNIT,
    INT,
    BYTE,
    BOOL,
    STR,
    VIEW,
    I32,
    PAIR,
    I8,
    I16,
    U16,
    U32,
    U64,
    F32,
    F64,
    CAP,
    AGGREGATE = 16,
    UNSUPPORTED = 1536
};

/* Only this host ABI fixture binds a checked G function to a C symbol.
 * Its body remains available to the control compiler. */
static const char* const functions[] = {
    "abi.main", "abi.mixed", "abi.foreign", "abi.sum", "abi.discard", "abi.rotate"
};
enum { FUNCTIONS = sizeof functions / sizeof functions[0], IMPORT = 3 };

/* Match sys.compiler.input.MAX for the private checked stream. */
enum { RECORDS = 6 * 65536, LOCALS = 1024, CALLEES = 4096, GLOBALS = 1024 };
/* A block captures the slot map where it is written. It never escapes
 * its enclosing call, and captures IDs, not copies of mutable locals. */
struct closure {
    uint32_t        graph, signature, depth, statement;
    const uint32_t* local;
    bool            outermost;
};
/* A non-local return unwinds intermediate inlined calls too. Captured
 * slots belong to their defining frame and must only be dropped there. */
struct inline_frame {
    const struct inline_frame* parent;
    const uint32_t*            local;
    uint32_t                   depth, floor;
};
struct tuple_extent {
    uint32_t type, size, alignment, height;
};
struct writer {
    const struct inline_frame* caller;
    struct checker*            ck;
    uint8_t*                   bytes;
    uint32_t                   count;
    uint32_t                   start;
    uint32_t                   result;
    uint32_t                   instance;
    uint32_t                   destination[LOCALS + 1];
    bool                       offer[LOCALS + 1];
    enum kind                  declared[LOCALS + 1];
    uint32_t                   ids;
    uint32_t                   depth;
    uint32_t*                  local;
    struct closure             blocks[LOCALS + 1];
    uint32_t                   inline_depth;
    bool                       return_from;
    uint32_t                   inline_result;
    uint32_t                   inline_floor;
    uint32_t                   held[LOCALS + 1];
    uint32_t                   loop_mark;
    uint32_t                   prepared[LOCALS], nprepared, loop_prepared, inline_prepared;
    bool                       app;
    bool                       program;
    bool                       source_print;
    uint32_t                   top;
    uint32_t                   statement;
    uint32_t                   unsupported;
    uint32_t                   nentry;
    uint32_t                   entry[CALLEES];
    uint32_t                   nglobals;
    uint32_t                   globals[GLOBALS];
    uint32_t                   graph[CALLEES];
    uint32_t                   base, places; /* of this body's values, and how many it names */
    uint32_t                   ntypes;
    uint32_t                   types[UNSUPPORTED];
    uint32_t                   ntuples;
    struct tuple_extent        tuples[UNSUPPORTED];
    struct stacks*             st;
    uint64_t                   direction;
    uint32_t                   last_child;
    bool                       child[CALLEES];
    struct emitter*            em;
    struct hasher*             hs;
    uint8_t (*blobs)[32];
    uint32_t       blob_count;
    const uint8_t* named;
};

static enum kind kind(struct checker* ck, uint32_t t) {
    switch (ck->types[t].kind) {
        case TY_UNIT:
        case TY_NEVER: return UNIT;
        case TY_INT:   return INT;
        case TY_BYTE:  return BYTE;
        case TY_BOOL:  return BOOL;
        case TY_SLICE: return ck->types[t].a == TY_BYTE ? STR : UNSUPPORTED;
        case TY_VIEW:  return ck->types[t].a == TY_BYTE ? VIEW : UNSUPPORTED;
        case TY_I32:   return I32;
        case TY_I8:    return I8;
        case TY_I16:   return I16;
        case TY_U16:   return U16;
        case TY_U32:   return U32;
        case TY_U64:   return U64;
        case TY_F32:   return F32;
        case TY_FLOAT: return F64;
        case TY_REC:   {
            const struct node* nodes = ck->u->nodes;
            uint32_t           d = ck->defs[ck->types[t].a].node;
            uint32_t           x = nodes[nodes[d].a].a, y = nodes[x].next;
            if (x && y && !nodes[y].next && tok_is(ck, nodes[x].tok, "x")
                && tok_is(ck, nodes[y].tok, "y") && field_type(ck, x) == TY_INT
                && field_type(ck, y) == TY_INT)
                return PAIR;
            return UNSUPPORTED;
        }
        default: return UNSUPPORTED;
    }
}

static uint32_t fields(struct checker* ck, uint32_t t) {
    const struct node* nodes = ck->u->nodes;
    if (ck->types[t].kind != TY_REC && ck->types[t].kind != TY_ENUM)
        return 0;
    uint32_t def = ck->defs[ck->types[t].a].node;
    return nodes[nodes[def].a].a;
}

static uint32_t ordinal(struct checker* ck, uint32_t t, uint32_t tok, uint32_t* declared) {
    uint32_t i = 1;
    for (uint32_t p = fields(ck, t); p; p = ck->u->nodes[p].next, i++)
        if (tok_eq(ck, ck->u->nodes[p].tok, tok)) {
            if (declared)
                *declared = field_type(ck, p);
            return i;
        }
    return 0;
}

/* Every variant starts at the same payload offset. Number its fields
 * after the tag and the preceding variants' fields. */
static uint32_t variant(struct checker* ck, uint32_t t, uint32_t tok, uint32_t* first) {
    if (ck->types[t].kind == TY_PACKED)
        t = ck->types[t].a;
    uint32_t d = def_in_type(ck, t, names_lookup(ck, tok));
    if (!d || ck->defs[d].kind != D_VARIANT)
        return 0;
    *first = 2;
    for (uint32_t v = fields(ck, t); v; v = ck->u->nodes[v].next) {
        if (v == ck->defs[d].node)
            return v;
        *first += count_list(ck, ck->u->nodes[v].a);
    }
    return 0;
}

static uint32_t enum_tag(struct checker* ck, uint32_t t) {
    uint32_t tag = type_enum_tag(ck, t);
    return tag ? tag : TY_BYTE;
}

static bool nullable(struct checker* ck, uint32_t t) {
    if (ck->types[t].kind != TY_OPT)
        return false;
    uint8_t k = ck->types[ck->types[t].a].kind;
    return k == TY_REF || k == TY_VIEW;
}

static bool link_type(struct checker* ck, uint32_t t) {
    if (ck->types[t].kind == TY_OPT)
        t = ck->types[t].a;
    return ck->types[t].kind == TY_LINK;
}

/* Fixed local messages own their bytes and no capabilities. */
static bool fixed_message(struct writer* w, uint32_t t) {
    const struct tinfo* i = tinfo_get(w->st, t, 0);
    return i->shape == SH_FIXED && !i->has_ref && !i->has_handle && !i->has_slice && i->size
        && i->size <= SYS_MSG_MAX;
}

/* Intern only the aggregates used by the checked operations. References
 * to another descriptor may point forwards, even for nested records. */
static enum kind wire_type(struct writer* w, uint32_t t) {
    struct checker* ck = w->ck;
    if (!w->program)
        return kind(ck, t);
    if (nullable(ck, t))
        t = ck->types[t].a;
    if (link_type(ck, t))
        return I32;
    /* The checker retains the program's argument type. Its value is
     * precisely the code digest in an array of 32 bytes. */
    if (ck->types[t].kind == TY_PROG)
        t = type_new(ck, TY_FIX, TY_BYTE, 32);
    if (ck->types[t].kind == TY_OBJ)
        t = type_new(ck, TY_FIX, TY_U64, 2);
    if (ck->types[t].kind == TY_CELL || ck->types[t].kind == TY_OPEN
        || ck->types[t].kind == TY_PROGRAM)
        return CAP;
    if (ck->types[t].kind == TY_TASK) {
        uint32_t           result = ck->types[t].a;
        const struct type* item = &ck->types[result];
        if (item->kind == TY_TUPLE && tinfo_get(w->st, result, 0)->tuple_parts) {
            unsigned words = 0;
            for (uint32_t l = item->a; l; l = ck->types[l].b) {
                uint32_t f = ck->types[l].a;
                unsigned k = ck->types[f].kind;
                if (++words > 8
                    || (k != TY_INT && k != TY_CAP && k != TY_WCHAN && k != TY_RCHAN && k != TY_VEC
                        && k != TY_ARR))
                    return UNSUPPORTED;
            }
            return CAP;
        }
        if (item->kind == TY_REC || item->kind == TY_ENUM || item->kind == TY_OPT) {
            const struct tinfo* info = tinfo_get(w->st, result, 0);
            if (info->shape == SH_FIXED && !info->has_handle && !info->has_ref && !info->has_slice
                && info->size)
                return CAP;
            if (item->kind == TY_ENUM)
                return UNSUPPORTED;
            if (item->kind == TY_OPT && ck->types[item->a].kind == TY_ARR && !info->has_handle
                && !info->has_ref && !info->has_slice)
                return CAP;
            if (slice_message(w->st, result) && !has_handle(w->st, result))
                return CAP;
            /* The checked layout supplies each tag and handle position. */
            return info->shape == SH_FIXED && info->has_handle && !info->has_ref && !info->has_slice
                        && info->size
                     ? CAP
                     : UNSUPPORTED;
        }
        return result == TY_UNIT || result == TY_INT || result == TY_BOOL || item->kind == TY_CELL
                    || item->kind == TY_PROGRAM || item->kind == TY_ARR
                    || (item->kind == TY_OPT && item->a == TY_INT)
                 ? CAP
                 : UNSUPPORTED;
    }
    if (ck->types[t].kind == TY_WCHAN || ck->types[t].kind == TY_RCHAN)
        return CAP;
    if (ck->types[t].kind == TY_CAP)
        return ck->types[t].a == CAP_MEMORY || ck->types[t].a == CAP_SPACE
                    || ck->types[t].a == CAP_MAILBOX || ck->types[t].a == CAP_ANY
                    || ck->types[t].a == CAP_DISPLAY || ck->types[t].a == CAP_INPUT
                    || ck->types[t].a == CAP_INSTANCE || ck->types[t].a == CAP_CLIPBOARD
                 ? CAP
                 : UNSUPPORTED;
    /* Passing opt cap Memory to opt cap Any preserves tag and payload. */
    if (ck->types[t].kind == TY_OPT && ck->types[ck->types[t].a].kind == TY_CAP
        && ck->types[ck->types[t].a].a == CAP_ANY)
        t = type_new(ck, TY_OPT, type_new(ck, TY_CAP, CAP_MEMORY, 0), 0);
    switch (ck->types[t].kind) {
        case TY_REC:
        case TY_ENUM:
        case TY_PACKED:
        case TY_TUPLE:
        case TY_OPT:
        case TY_FIX:
        case TY_ARR:
        case TY_BOUND:
        case TY_VEC:
        case TY_REF:
        case TY_VIEW:   break;
        case TY_SLICE:
            if (ck->types[t].a == TY_BYTE)
                return STR;
            break;
        default: return kind(ck, t);
    }
    for (uint32_t i = AGGREGATE; i < w->ntypes; i++)
        if (w->types[i] == t)
            return i;
    if (w->ntypes == UNSUPPORTED)
        return UNSUPPORTED;
    w->types[w->ntypes] = t;
    return w->ntypes++;
}

static uint32_t base_type(struct writer* w, uint32_t node) {
    if (!w->program)
        return 0;
    enum kind base = wire_type(w, type_through(w->ck, w->ck->ntype[node]));
    return base == STR ? 0 : base;
}

static void put16(uint8_t* p, uint16_t v) {
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
}

static void put32(uint8_t* p, uint32_t v) {
    for (unsigned i = 0; i < 4; i++)
        p[i] = (uint8_t)(v >> (8 * i));
}

static bool put(
    struct writer* w, uint32_t line, enum op op, enum kind type, uint32_t id, uint64_t value) {
    if (line > UINT16_MAX || id > UINT16_MAX || w->count == RECORDS || type >= UNSUPPORTED
        || (!w->program && type > (w->app ? PAIR : VIEW)))
        return false;
    uint8_t* p = w->bytes + 8 + 16 * w->count++;
    put16(p, (uint16_t)op);
    put16(p + 2, (uint16_t)line);
    put16(p + 4, (uint16_t)id);
    put16(p + 6, (uint16_t)type);
    put32(p + 8, (uint32_t)value);
    put32(p + 12, (uint32_t)(value >> 32));
    return true;
}

static uint16_t checked16(const uint8_t* p) {
    return p[0] | ((uint16_t)p[1] << 8);
}

/* Expanding many callbacks into one body can exhaust SSA blocks
 * even when each callback by itself is small. Keep sizeable unit
 * scopes as separate functions in large bodies. They may only read
 * outside scalars: a write, address or nonlocal return needs the
 * original frame. Keep INLINE_SCOPE itself so a local return has
 * exactly the same target, and use the original diagnostic name. */
static bool outline(struct writer* w) {
    uint8_t* records = w->bytes + 8;
    uint32_t original = w->count, next = w->nentry;
    uint32_t out = 0, stop = 0, last = 0, name = 0, words = 0, places = 0;
    bool     large = false;
    for (uint32_t i = 0; i < original; i++) {
        uint8_t* p = records + i * 16;
        if (*p == FN) {
            last = 0;
            name = out + 1;
            words = 1 + (checked16(p + 16 + 4) + 7) / 8;
            stop = i + 1;
            while (stop < original && records[stop * 16] != END_FN)
                stop++;
            /* A scrub fn stays whole. A body split off has places of its
             * own under the same numbers, since it holds no value outside. */
            places = checked16(p + 8);
            large = stop - i > 4096 && !(places & 1);
        }
        if (*p == PARAM || *p == LET || *p == FOR)
            last = checked16(p + 4);
        if (large && *p == INLINE_SCOPE && checked16(p + 6) == UNIT) {
            uint16_t ids[8], types[8];
            uint32_t args = 0, depth = 1, end = i + 1, highest = last;
            for (; end < stop && depth; end++) {
                uint8_t* q = records + 16 * end;
                uint32_t id = checked16(q + 4);
                if (*q == INLINE_SCOPE)
                    depth++;
                if (*q == END_INLINE)
                    depth--;
                if (*q == LET || *q == FOR)
                    highest = id;
                if (*q == RETURN || ((*q == SET || *q == ADDR) && id <= last))
                    break;
                if (*q != LOCAL || id > last)
                    continue;
                uint16_t ty = checked16(q + 6);
                if (ty >= AGGREGATE || ty == CAP || ty == STR || ty == PAIR)
                    break;
                uint32_t a = 0;
                while (a < args && ids[a] != id)
                    a++;
                if (a == args) {
                    if (args == 8)
                        break;
                    ids[a] = id;
                    types[args++] = ty;
                }
            }
            if (!depth && end - i >= 96) {
                uint32_t line = checked16(p + 2);
                if (next == CALLEES || w->count + words + args + end - i + 3 > RECORDS
                    || !put(w, line, FN, UNIT, ++next, places))
                    return false;
                memcpy(records + 16 * w->count, records + 16 * name, 16 * words);
                w->count += words;
                for (uint32_t a = 0; a < args; a++)
                    if (!put(w, line, PARAM, types[a], a + 1, 0))
                        return false;
                for (uint32_t j = i; j < end; j++) {
                    uint8_t* dst = records + 16 * w->count++;
                    memcpy(dst, records + 16 * j, 16);
                    if (*dst == LOCAL && checked16(dst + 4) <= last)
                        for (uint32_t a = 0; a < args; a++)
                            if (ids[a] == checked16(dst + 4)) {
                                put16(dst + 4, a + 1);
                                break;
                            }
                }
                if (!put(w, line, RETURN, UNIT, 0, 0) || !put(w, line, END_FN, UNIT, 0, 0))
                    return false;
                uint32_t saved = w->count;
                w->count = out;
                for (uint32_t a = 0; a < args; a++)
                    if (!put(w, line, LOCAL, types[a], ids[a], 0))
                        return false;
                if (!put(w, line, CALL, UNIT, next, args))
                    return false;
                out = w->count;
                w->count = saved;
                last = highest;
                i = end - 1;
                continue;
            }
        }
        if (out != i)
            memcpy(records + 16 * out, p, 16);
        out++;
    }
    if (out != original)
        memmove(records + 16 * out, records + 16 * original, 16 * (w->count - original));
    w->count -= original - out;
    return true;
}

static bool record(
    struct writer*     w,
    const struct node* e,
    enum op            op,
    enum kind          type,
    uint32_t           id,
    uint64_t           value) {
    const struct unit* u = w->ck->u;
    uint32_t           line =
        w->program ? w->statement : 1 + lex_lines(u->src, w->start, u->toks[e->tok].off);
    return put(w, line, op, type, id, value);
}

/* The checker leaves size zero for resized values. The private
 * descriptor needs the full prefix up to the length of the final
 * array or buffer, including any intervening records and tags. */
static bool prefix_bytes(struct writer* w, uint32_t t, uint64_t* offset) {
    struct checker* ck = w->ck;
    for (uint32_t depth = 0; depth <= TINFO_DEPTH_MAX; depth++) {
        const struct type* ty = &ck->types[t];
        if (ty->kind == TY_ARR || ty->kind == TY_VEC || ty->kind == TY_PACKED
            || ty->kind == TY_ENUM)
            return *offset <= UINT32_MAX;
        if (ty->kind == TY_OPT) {
            *offset += 8;
            t = ty->a;
            continue;
        }
        if (ty->kind != TY_REC)
            return false;
        for (uint32_t p = fields(ck, t); p; p = ck->u->nodes[p].next) {
            t = field_type(ck, p);
            const struct tinfo* info = tinfo_get(w->st, t, 0);
            if (info->shape >= SH_SIZED) {
                uint32_t a =
                    ck->types[t].kind == TY_PACKED ? tinfo_get(w->st, ck->types[t].a, 0)->align : 8;
                if (!a)
                    a = 8;
                *offset = (*offset + a - 1) & -(uint64_t)a;
                break;
            }
            *offset = ((*offset + info->align - 1) & -(uint64_t)info->align) + info->size;
        }
    }
    return false;
}

static bool part(struct writer* w, uint32_t field, uint32_t* id, uint64_t* offset) {
    const struct tinfo* fi = tinfo_get(w->st, field, 0);
    /* A resized field is last. Its tail starts on a word boundary. */
    uint32_t align = fi->shape >= SH_SIZED ? 8 : fi->align;
    if (w->ck->types[field].kind == TY_PACKED) {
        uint32_t a = tinfo_get(w->st, w->ck->types[field].a, 0)->align;
        if (a)
            align = a;
    }
    if (!align)
        return false;
    *offset = (*offset + align - 1) & -(uint64_t)align;
    if (!put(w, align, PART, wire_type(w, field), ++*id, *offset))
        return false;
    if (fi->shape >= SH_SIZED)
        return prefix_bytes(w, field, offset);
    *offset += fi->size;
    return true;
}

static bool tuple_payload(const struct checker* ck, uint32_t t) {
    while (ck->types[t].kind == TY_OPT)
        t = ck->types[t].a;
    return ck->types[t].kind == TY_TUPLE;
}

/* A tuple header stores sized results by pointer, including under an
 * option. tinfo's tuple shape describes escape, not a byte layout. */
static bool tuple_layout(
    struct writer* w, uint32_t t, unsigned depth, bool emit, struct tuple_extent* out) {
    if (depth >= PARSE_DEPTH_MAX)
        return false;
    struct checker*    ck = w->ck;
    const struct type* ty = &ck->types[t];
    *out = (struct tuple_extent){ .type = t, .alignment = 1 };
    if (!tuple_payload(ck, t)) {
        const struct tinfo* info = tinfo_get(w->st, t, 0);
        if (info->shape == SH_FIXED) {
            out->size = info->size;
            out->alignment = info->align;
            return out->alignment != 0;
        }
        bool optional = ty->kind == TY_OPT && ck->types[ty->a].kind == TY_ARR;
        if ((!optional && ty->kind != TY_ARR && ty->kind != TY_VEC) || info->has_handle
            || info->has_slice)
            return false;
        out->size = out->alignment = 8;
        return true;
    }
    /* Two fields can name the same tuple at every level. Measure each
     * type once, without interning wire IDs ahead of emission. */
    if (!emit) {
        for (uint32_t i = 0; i < w->ntuples; i++) {
            if (w->tuples[i].type == t) {
                *out = w->tuples[i];
                return depth + out->height < PARSE_DEPTH_MAX;
            }
        }
    }
    uint64_t size = 0;
    bool     opt = ty->kind == TY_OPT;
    uint32_t index = 0;
    uint32_t l = ty->a;
    while (opt ? index < 2 : l != 0) {
        uint32_t f = opt ? (index ? ty->a : TY_BOOL) : ck->types[l].a;
        if (!opt)
            l = ck->types[l].b;
        struct tuple_extent field;
        if (!tuple_layout(w, f, depth + 1, false, &field))
            return false;
        uint32_t a = field.alignment;
        size = (size + a - 1) & -(uint64_t)a;
        index++;
        if (emit && !put(w, a, PART, wire_type(w, f), index, size))
            return false;
        size += field.size;
        if (size > UINT32_MAX)
            return false;
        if (a > out->alignment)
            out->alignment = a;
        if (field.height >= out->height)
            out->height = field.height + 1;
    }
    size = (size + out->alignment - 1) & -(uint64_t)out->alignment;
    if (size > UINT32_MAX)
        return false;
    out->size = (uint32_t)size;
    if (!emit) {
        if (w->ntuples == UNSUPPORTED)
            return false;
        w->tuples[w->ntuples++] = *out;
    }
    return true;
}

/* TYPE carries the checked byte size and shape. Each PART has the
 * field's type, natural alignment, ordinal and byte offset, or the
 * element's type, alignment and array count. */
static bool layout(struct writer* w) {
    struct checker* ck = w->ck;
    for (uint32_t i = AGGREGATE; i < w->ntypes; i++) {
        uint32_t            t = w->types[i];
        const struct type*  ty = &ck->types[t];
        const struct tinfo* info = tinfo_get(w->st, t, 0);
        uint32_t            id;
        switch (ty->kind) {
            case TY_OPT:    id = info->shape == SH_FIXED && info->has_handle ? 13 : 1; break;
            case TY_TUPLE:
            case TY_REC:    id = 1; break;
            case TY_PACKED:
            case TY_ENUM:   id = 9; break;
            case TY_FIX:    id = 2; break;
            case TY_ARR:    id = 3; break;
            case TY_BOUND:  id = 4; break;
            case TY_VEC:    id = 5; break;
            case TY_VIEW:   id = 6; break;
            case TY_SLICE:  id = 7; break;
            case TY_REF:    id = 8; break;
            default:        return false;
        }
        /* Even a tuple with no data stacks needs its real byte layout
         * under every option tag. tuple_parts counts only the stacks. */
        if (tuple_payload(ck, t)) {
            struct tuple_extent tuple;
            if (info->tuple_parts)
                id = ty->kind == TY_OPT ? 12 : 11;
            else if (ty->kind == TY_TUPLE)
                for (uint32_t l = ty->a; l; l = ck->types[l].b)
                    if (ck->types[ck->types[l].a].kind == TY_SLICE)
                        id = 10;
            if (!tuple_layout(w, t, 0, false, &tuple) || !put(w, 1, TYPE, i, id, tuple.size)
                || !tuple_layout(w, t, 0, true, &tuple))
                return false;
            continue;
        }
        if (info->has_handle && ty->kind != TY_OPT && ty->kind != TY_REC && ty->kind != TY_FIX
            && ty->kind != TY_VEC && ty->kind != TY_BOUND)
            return false;
        uint32_t header = w->count;
        if ((info->shape != SH_FIXED && ty->kind != TY_VEC && ty->kind != TY_ARR
             && ty->kind != TY_REC && ty->kind != TY_OPT && id != 9
             && !(info->shape == SH_HELD && ty->kind == TY_FIX))
            || !put(
                w,
                info->shape + 1,
                TYPE,
                i,
                id,
                ty->kind == TY_PACKED ? wire_type(w, ty->a) : info->size))
            return false;
        uint32_t j = 0;
        uint64_t offset = 0;
        if (id == 9) {
            uint32_t root = ty->kind == TY_PACKED ? ty->a : t;
            uint32_t align = tinfo_get(w->st, root, 0)->align;
            if (!part(w, enum_tag(ck, root), &j, &offset))
                return false;
            for (uint32_t v = fields(ck, root); v; v = ck->u->nodes[v].next) {
                if (info->shape >= SH_SIZED
                    && !put(
                        w,
                        count_list(ck, ck->u->nodes[v].a) + 1,
                        VARIANT_TAG,
                        i,
                        j + 1,
                        variant_tag(ck->u, v)))
                    return false;
                offset = align ? align : 8;
                for (uint32_t p = ck->u->nodes[v].a; p; p = ck->u->nodes[p].next)
                    if (!part(w, field_type(ck, p), &j, &offset))
                        return false;
            }
        } else if (ty->kind == TY_OPT) {
            if (nullable(ck, t) || !part(w, TY_BOOL, &j, &offset) || !part(w, ty->a, &j, &offset))
                return false;
            if (info->shape >= SH_SIZED)
                put32(w->bytes + 8 + 16 * header + 8, (uint32_t)offset);
        } else if (ty->kind == TY_REC) {
            for (uint32_t p = fields(ck, t); p; p = ck->u->nodes[p].next)
                if (!part(w, field_type(ck, p), &j, &offset))
                    return false;
            if (info->shape >= SH_SIZED) {
                if (offset > UINT32_MAX)
                    return false;
                put32(w->bytes + 8 + 16 * header + 8, (uint32_t)offset);
            }
        } else {
            const struct tinfo* elem = tinfo_get(w->st, ty->a, 0);
            if (ty->kind != TY_REF
                && (elem->shape > SH_HELD
                    || (elem->has_slice && ty->kind != TY_VEC && ty->kind != TY_FIX
                        && ty->kind != TY_VIEW)))
                return false;
            uint32_t align = elem->align ? elem->align : 8;
            if (ty->kind == TY_REF && tuple_payload(ck, ty->a)) {
                struct tuple_extent tuple;
                if (!tuple_layout(w, ty->a, 0, false, &tuple))
                    return false;
                align = tuple.alignment;
            }
            if (!put(w, align, PART, wire_type(w, ty->a), 1, ty->b))
                return false;
        }
    }
    return !ck->errors;
}

/* A nonzero destination is a place plus one. The globals have the first
 * places. A function numbers its own from there, and an inlined call
 * numbers above its caller, as in src/sys/compiler/ssa/source.g. */
static uint32_t item_slot(struct writer* w, uint32_t i) {
    if (!i || w->st->items[i].stack == NO_STACK)
        return 0;
    uint32_t place = w->base + w->st->items[i].stack + 1;
    if (w->places < place)
        w->places = place;
    return w->st->globals + place;
}

/* A send's own stack is where C packs the message. Native G packs in the
 * runtime. */
static uint32_t destination(struct writer* w, uint32_t n) {
    if (!w->program || (w->ck->u->nodes[n].kind == N_CALL && w->ck->ntype[n] == TY_BOOL))
        return 0;
    return item_slot(w, stack_item(w->st, w->instance, n));
}

/* The slot of the copy a caller makes of its argument n, or 0. */
static uint32_t copy_slot(struct writer* w, uint32_t n) {
    return w->program ? item_slot(w, copy_item(w->st, w->instance, n)) : 0;
}

/* lang/roots.c colors tuple leaves separately. Its bit set is in
 * encounter order from the lowest slot to the highest. */
static uint64_t tuple_slots(struct writer* w, uint32_t n, bool binding) {
    const struct ginfo* info = &w->st->ginfo[w->instance];
    for (uint32_t i = info->items; i; i = w->st->items[i].next) {
        const struct item* it = &w->st->items[i];
        if (it->node == n && it->parts && (it->tok != 0) == binding) {
            uint32_t base = w->st->globals + w->base;
            if (base >= 64 || (base && it->parts >> (64 - base)))
                return 0;
            uint32_t end = w->base + 64 - (uint32_t)__builtin_clzll(it->parts);
            if (w->places < end)
                w->places = end;
            return it->parts << base;
        }
    }
    return 0;
}

static bool tuple_home(struct writer* w, uint32_t n, uint32_t t, bool binding) {
    if (!w->program || !tinfo_get(w->st, t, 0)->tuple_parts)
        return true;
    uint64_t slots = tuple_slots(w, n, binding);
    return slots && record(w, &w->ck->u->nodes[n], TUPLE_COPY, wire_type(w, t), 0, slots);
}

/* A scalar handle is itself the value to retire, zero after a move.
 * For an aggregate, keep the live flag separately: the operand just
 * passed to the new owner may still point at the same bytes. */
static bool retain(struct writer* w, const struct node* e, uint32_t id) {
    enum kind t = w->declared[id];
    if (t == CAP) {
        w->held[id] = id;
        return true;
    }
    if (!w->program || t < AGGREGATE || t == UNSUPPORTED || !has_handle(w->st, w->types[t]))
        return true;
    bool fresh = !w->held[id];
    if (fresh) {
        if (w->ids == LOCALS)
            return false;
        w->held[id] = ++w->ids;
    }
    return record(w, e, LITERAL, BOOL, 0, 1)
        && record(w, e, fresh ? LET : SET, BOOL, w->held[id], 0);
}

/* Use the roots pass's move target through try and Some, including
 * the binding narrowed by a branch. Borrowing builtins never consume. */
static bool transfer(struct writer* w, uint32_t n) {
    /* In-place choices borrow their selected arm. Its binding still
     * owns the value and must release it when its scope ends. */
    if (!w->program || !n || !has_handle(w->st, w->ck->ntype[n]) || is_lent(w->st, n))
        return true;
    uint32_t m = consumed_name(w->st, n);
    if (!m)
        return true;
    const struct node* e = &w->ck->u->nodes[m];
    uint32_t           slot = w->ck->u->tok_local[e->tok];
    if (!slot || slot > w->depth || !w->held[w->local[slot]])
        return false;
    uint32_t  id = w->local[slot];
    enum kind type = w->declared[id] == CAP ? CAP : BOOL;
    return record(w, e, LITERAL, type, 0, 0) && record(w, e, SET, type, w->held[id], 0);
}

/* Read a live owner's fields in declaration order. Recursion is
 * bounded by the checker's type depth: references do not own. */
static bool release_value(struct writer* w, const struct node* e, uint32_t id, enum kind t) {
    if (t == CAP)
        return record(w, e, LOCAL, CAP, id, 0) && record(w, e, BUILTIN, UNIT, MEM_DROP, 1);
    if (t < AGGREGATE || t == UNSUPPORTED)
        return false;
    struct checker* ck = w->ck;
    uint32_t        type = w->types[t];
    if (ck->types[type].kind == TY_FIX || ck->types[type].kind == TY_VEC
        || ck->types[type].kind == TY_BOUND)
    {
        enum kind child = wire_type(w, ck->types[type].a);
        if (w->ids + 2 > LOCALS)
            return false;
        uint32_t index = ++w->ids;
        uint32_t item = ++w->ids;
        return record(w, e, LITERAL, INT, 0, 0) && record(w, e, LOCAL, t, id, 0)
            && record(w, e, LEN, INT, 0, t) && record(w, e, FOR, INT, index, 0)
            && record(w, e, LOCAL, INT, index, 0) && record(w, e, LOCAL, t, id, 0)
            && record(w, e, LOAD, child, 0, t) && record(w, e, LET, child, item, 0)
            && release_value(w, e, item, child) && record(w, e, END_FOR, UNIT, 0, 0);
    }
    bool opt = ck->types[type].kind == TY_OPT;
    bool tuple = ck->types[type].kind == TY_TUPLE;
    if (!opt && !tuple && ck->types[type].kind != TY_REC)
        return false;
    if (opt
        && (!record(w, e, LOCAL, t, id, 0) || !record(w, e, FIELD, BOOL, 1, t)
            || !record(w, e, IF, UNIT, 0, 0)))
        return false;
    uint32_t field = opt ? 2 : 1;
    uint32_t p = opt ? 1 : tuple ? ck->types[type].a : fields(ck, type);
    for (; p; field++) {
        uint32_t ft = opt ? ck->types[type].a : tuple ? ck->types[p].a : field_type(ck, p);
        p = opt ? 0 : tuple ? ck->types[p].b : ck->u->nodes[p].next;
        if (!has_handle(w->st, ft))
            continue;
        enum kind member = wire_type(w, ft);
        if (!record(w, e, LOCAL, t, id, 0) || !record(w, e, FIELD, member, field, t))
            return false;
        if (member == CAP) {
            if (!record(w, e, BUILTIN, UNIT, MEM_DROP, 1))
                return false;
        } else {
            if (w->ids == LOCALS || !record(w, e, LET, member, ++w->ids, 0)
                || !release_value(w, e, w->ids, member))
                return false;
        }
    }
    return !opt || (record(w, e, ELSE, UNIT, 0, 0) && record(w, e, END_IF, UNIT, 0, 0));
}

/* A fixed aggregate is still an address on the operand stack. Its
 * backing can be a local Memory mapping or an opened child object.
 * Capture its value before the first drop can unmap that storage. */
static bool release_binding(struct writer* w, const struct node* e, uint32_t id, uint32_t* result) {
    if (!w->held[id])
        return true;
    if (result && *result && w->program) {
        enum kind t = wire_type(w, *result);
        if (t >= AGGREGATE && t != UNSUPPORTED) {
            const struct tinfo* info = tinfo_get(w->st, *result, 0);
            if (info->shape == SH_FIXED && !info->has_handle && !info->has_ref && !info->has_slice
                && !info->any_link && !record(w, e, COPY, t, 0, t))
                return false;
        }
        *result = 0;
    }
    if (w->declared[id] == CAP)
        return release_value(w, e, id, CAP);
    return record(w, e, LOCAL, BOOL, w->held[id], 0) && record(w, e, IF, UNIT, 0, 0)
        && release_value(w, e, id, w->declared[id]) && record(w, e, ELSE, UNIT, 0, 0)
        && record(w, e, END_IF, UNIT, 0, 0);
}

static bool release(struct writer* w, const struct node* e, uint32_t mark, uint32_t result) {
    for (uint32_t k = w->depth; k > mark; k--) {
        if (!release_binding(w, e, w->local[k], &result))
            return false;
    }
    return true;
}

/* A later operand can return, break or continue before the runtime
 * receives the prepared offers. Retire their moved values on that edge. */
static bool release_prepared(struct writer* w, const struct node* e, uint32_t mark) {
    for (uint32_t i = w->nprepared; i > mark; --i) {
        uint32_t id = w->prepared[i - 1];
        if (!release_value(w, e, id, w->declared[id]))
            return false;
    }
    return true;
}

static bool release_all(struct writer* w, const struct node* e) {
    if (!release_prepared(w, e, 0))
        return false;
    uint32_t result = w->result;
    for (uint32_t k = w->depth; k > w->inline_floor; k--)
        if (!release_binding(w, e, w->local[k], &result))
            return false;
    for (const struct inline_frame* f = w->caller; f; f = f->parent)
        for (uint32_t k = f->depth; k > f->floor; k--)
            if (!release_binding(w, e, f->local[k], &result))
                return false;
    return true;
}

/* The resolver numbers a reference by its stack position. Assign permanent
 * numbers even to bindings whose positions are later reused. */
static bool record_binding(struct writer* w, const struct node* e, enum op op, enum kind type) {
    const struct node* nodes = w->ck->u->nodes;
    uint32_t           n = e->kind == N_LET ? e->a : (uint32_t)(e - nodes);
    /* The resolver reserves an implicit it position at a nameless call
     * argument, even if it is a value block. Respect those positions. */
    uint32_t rank = 0;
    for (uint32_t h = nodes[n].d; h && rank < LOCALS; h = nodes[h].d)
        rank++;
    if (w->ids == LOCALS || rank == LOCALS || rank < w->depth)
        return false;
    while (w->depth < rank)
        w->local[++w->depth] = 0;
    w->local[++w->depth] = ++w->ids;
    uint32_t dest = op == PARAM || op == LET ? destination(w, n) : 0;
    w->destination[w->ids] = dest;
    w->declared[w->ids] = type;
    if (dest && e->kind == N_LET && nodes[e->b].kind == N_CALL) {
        uint32_t t = w->ck->ntype[e->b], b = builtin_of(w->ck, e->b);
        if (b && sys_at(b)->special == SB_EMPTY && w->ck->types[t].kind == TY_VEC) {
            uint32_t           i = stack_item(w->st, w->instance, n);
            const struct item* item = &w->st->items[i];
            w->offer[w->ids] = i && !item->holds && !(w->st->stored_tuple && item->tuple_source);
        }
    }
    return record(w, e, op, type, w->ids, op == PARAM ? dest : 0)
        && (op != LET || retain(w, e, w->ids));
}

static bool local(struct writer* w, const struct node* e, enum op op, enum kind type) {
    uint32_t slot = w->ck->u->tok_local[e->tok];
    if (!slot || slot > w->depth || !w->local[slot])
        return false;
    uint32_t  id = w->local[slot];
    enum kind decl = w->declared[id];
    if (op == LOCAL && decl != type && decl >= AGGREGATE && decl != UNSUPPORTED
        && w->ck->types[w->types[decl]].kind == TY_OPT)
    {
        if (!record(w, e, LOCAL, decl, id, 0))
            return false;
        while (decl != type) {
            if (decl < AGGREGATE || decl == UNSUPPORTED
                || w->ck->types[w->types[decl]].kind != TY_OPT)
                return false;
            enum kind inner = wire_type(w, w->ck->types[w->types[decl]].a);
            if (inner == UNSUPPORTED || !record(w, e, FIELD, inner, 2, decl))
                return false;
            decl = inner;
        }
        return true;
    }
    return record(w, e, op, type, id, 0);
}

static bool expression(struct writer* w, uint32_t n);
static bool value(struct writer* w, uint32_t n, uint32_t want, bool snapshot);
static bool place_value(struct writer* w, uint32_t n, uint32_t dest);

/* Separate places from their values. Take the address of a scalar local
 * by ID so the SSA reader can reserve a home before visiting that binding.
 * For a field or element keep the base address until the last projection.
 * As in xindex_at, the index is evaluated before the base. */
static bool read_base(struct writer* w, uint32_t n) {
    struct checker* ck = w->ck;
    uint32_t        t = ck->ntype[n];
    if (!expression(w, n))
        return false;
    /* A borrowed fixed block or choice has its own statement temporary.
     * A direct name still borrows the original array. */
    if (w->program && (ck->types[t].kind == TY_FIX || ck->types[t].kind == TY_BOUND)
        && !is_varsize(w->st, t))
    {
        const struct node* e = &ck->u->nodes[n];
        /* As in body, an implicit array-to-slice return lends the
         * original storage. A callee temporary would die on return. */
        if (e->kind == N_BLOCK && !w->inline_depth && n == w->top
            && type_is_reference(ck, w->result))
            return true;
        if (e->kind == N_BLOCK || e->kind == N_IF || e->kind == N_IFLET || e->kind == N_MATCH
            || e->kind == N_SELECT)
        {
            enum kind type = wire_type(w, t);
            return record(w, e, COPY, type, 0, type);
        }
    }
    if (!w->program || ck->types[t].kind != TY_REF)
        return true;
    return record(w, &ck->u->nodes[n], DEREF, wire_type(w, ck->types[t].a), 0, wire_type(w, t));
}

static uint32_t global_id(struct writer* w, uint32_t tok) {
    uint32_t d = names_lookup(w->ck, tok);
    for (uint32_t i = 0; i < w->nglobals; i++)
        if (w->globals[i] == d)
            return i + 1;
    return 0;
}

static uint32_t global_slot(struct writer* w, uint32_t id) {
    uint32_t slot = w->st->global_stack[w->globals[id - 1]];
    return slot == NO_STACK ? 0 : slot + 1;
}

static bool address(struct writer* w, uint32_t n, uint32_t ref) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    enum kind          t = wire_type(w, ref);
    if (ck->ntype[n] == ref)
        return expression(w, n);
    switch (e->kind) {
        case N_NAME: {
            uint32_t slot = ck->u->tok_local[e->tok];
            if (!slot) {
                uint32_t id = global_id(w, e->tok);
                return id && record(w, e, GLOBAL_ADDR, t, id, wire_type(w, ck->ntype[n]));
            }
            return slot <= w->depth && w->local[slot]
                && record(w, e, ADDR, t, w->local[slot], wire_type(w, ck->ntype[n]));
        }
        case N_FIELD: {
            uint32_t id = ordinal(ck, type_through(ck, ck->ntype[e->a]), e->tok, NULL);
            return id && read_base(w, e->a) && record(w, e, FIELD_ADDR, t, id, base_type(w, e->a));
        }
        case N_INDEX:
            return expression(w, e->b) && read_base(w, e->a)
                && record(w, e, INDEX_ADDR, t, 0, base_type(w, e->a));
        default: return false;
    }
}

static uint32_t temporary(struct writer* w, uint32_t n);
static bool     checked_try(struct writer* w, const struct node* e, enum kind type, bool keep_tag);

/* A unit scope carries no storage out. Offer only private buffers
 * with no borrow hold or outstanding stored-tuple source. */
static bool leave(struct writer* w, uint32_t n, uint32_t mark) {
    if (w->ck->ntype[n] == TY_UNIT)
        for (uint32_t k = mark + 1; k <= w->depth; k++) {
            uint32_t id = w->local[k];
            if (w->offer[id]
                && !record(w, &w->ck->u->nodes[n], STACK_IDLE, UNIT, 0, w->destination[id]))
                return false;
        }
    w->depth = mark;
    return true;
}

static bool block(struct writer* w, uint32_t n, uint32_t result, uint32_t dest, bool callback);
static bool conditional(struct writer* w, uint32_t n, uint32_t result, uint32_t dest);
static bool match(struct writer* w, const struct node* e, uint32_t result, uint32_t dest);

/* Project fixed results once, then borrow each component the return
 * signature expects as a view or slice (e.g. ref arr byte -> str). */
static bool convert_tuple(struct writer* w, uint32_t n, uint32_t want) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    uint32_t           t = ck->ntype[n];
    if (ck->types[t].kind != TY_TUPLE)
        return false;
    /* Pass the signature down to each comma expression, as emit_stmts,
     * emit_if and emit_match do. Projecting a copied array here would
     * lend the temporary instead of the original place. */
    if (e->kind == N_BLOCK)
        return block(w, n, want, 0, false);
    if (e->kind == N_IF || e->kind == N_IFLET)
        return conditional(w, n, want, 0);
    if (e->kind == N_MATCH)
        return match(w, e, want, 0);
    uint32_t tmp = temporary(w, n);
    uint32_t from = ck->types[t].a;
    uint32_t to = ck->types[want].a;
    uint32_t count = 0;
    if (!tmp)
        return false;
    while (from && to) {
        uint32_t  a = ck->types[from].a;
        uint32_t  b = ck->types[to].a;
        enum kind source = wire_type(w, a);
        enum kind dest = wire_type(w, b);
        count++;
        if (!record(w, e, LOCAL, wire_type(w, t), tmp, 0)
            || !record(w, e, FIELD, source, count, wire_type(w, t)))
            return false;
        if (source != dest) {
            if (ck->types[b].kind != TY_VIEW && ck->types[b].kind != TY_SLICE)
                return false;
            if (ck->types[a].kind == TY_REF) {
                enum kind elem = wire_type(w, ck->types[a].a);
                if (!record(w, e, DEREF, elem, 0, source))
                    return false;
                source = elem;
            }
            if (!record(w, e, SLICE, dest, 1, source == STR ? 0 : source))
                return false;
        }
        if (!record(w, e, INIT_FIELD, dest, count, 0))
            return false;
        from = ck->types[from].b;
        to = ck->types[to].b;
    }
    return !from && !to && record(w, e, MAKE, wire_type(w, want), count, 0);
}

static bool some(struct writer* w, uint32_t n, uint32_t t) {
    const struct node* e = &w->ck->u->nodes[n];
    if (nullable(w->ck, t))
        return expression(w, n);
    enum kind inner = wire_type(w, w->ck->types[t].a);
    /* Some (try x) can forward the checked option to its destination.
     * A variable tail has no fixed-size MAKE and no spare stack here. */
    if (is_varsize(w->st, t) && e->kind == N_PREFIX && w->ck->u->toks[e->tok].kind == T_TRY
        && w->ck->ntype[e->a] == t)
        return checked_try(w, e, inner, true);
    return record(w, e, LITERAL, BOOL, 0, 1) && record(w, e, INIT_FIELD, BOOL, 1, 0)
        && value(w, n, w->ck->types[t].a, false) && record(w, e, INIT_FIELD, inner, 2, 0)
        && record(w, e, MAKE, wire_type(w, t), 2, 0);
}

/* Implicit lending at a call does not copy the borrowed place. A fixed
 * record or array passed by value must instead be captured before a
 * later argument can change it through a reference. */
static bool value(struct writer* w, uint32_t n, uint32_t want, bool snapshot) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    if (!w->program)
        return expression(w, n);
    if (e->kind == N_MULTI && ck->types[want].kind == TY_TUPLE) {
        uint32_t count = 0;
        uint32_t list = ck->types[want].a;
        for (uint32_t p = e->a; p; p = ck->u->nodes[p].next) {
            uint32_t ft = ck->types[list].a;
            if (!list || !value(w, p, ft, ck->u->nodes[p].next != 0)
                || (!type_borrows(ck, ft) && !transfer(w, p))
                || !record(w, e, INIT_FIELD, wire_type(w, ft), ++count, 0))
                return false;
            list = ck->types[list].b;
        }
        return !list && record(w, e, MAKE, wire_type(w, want), count, 0);
    }
    if (nullable(ck, want))
        want = ck->types[want].a;
    if (ck->ntype[n] != want && ck->ntype[n] != TY_NEVER && want != TY_UNIT
        && wire_type(w, ck->ntype[n]) != wire_type(w, want))
    {
        switch (ck->types[want].kind) {
            case TY_TUPLE: return convert_tuple(w, n, want);
            case TY_OPT:   return some(w, n, want);
            case TY_REF:   return address(w, n, want);
            case TY_VIEW:
            case TY_SLICE:
                return read_base(w, n)
                    && record(w, e, SLICE, wire_type(w, want), 1, base_type(w, n));
            default: return false;
        }
    }
    if (!expression(w, n))
        return false;
    if (!snapshot || is_varsize(w->st, want) || link_type(ck, want)
        || (ck->types[want].kind != TY_REC && ck->types[want].kind != TY_FIX
            && ck->types[want].kind != TY_BOUND && ck->types[want].kind != TY_ENUM
            && ck->types[want].kind != TY_OPT && ck->types[want].kind != TY_PROG))
        return true;
    enum kind t = wire_type(w, want);
    return record(w, e, COPY, t, 0, t);
}

/* A text occupies a header plus one CHUNK per eight bytes. The last
 * chunk's unused high bytes are zero, and an empty string has none. */
static bool text(
    struct writer*     w,
    const struct node* e,
    enum op            op,
    enum kind          type,
    const uint8_t*     bytes,
    uint32_t           len) {
    /* A source string may exceed the 16-bit ID range. */
    if (!record(w, e, op, type, op == STRING ? 0 : len, op == STRING ? len : 0))
        return false;
    for (uint32_t i = 0; i < len; i += 8) {
        uint64_t word = 0;
        for (unsigned j = 0; j < 8 && i + j < len; j++)
            word |= (uint64_t)bytes[i + j] << (j * 8);
        if (!record(w, e, CHUNK, STR, 0, word))
            return false;
    }
    return true;
}

/* Print of literal arguments has the same immutable backing and batching
 * behavior as one write. Literal constants are resolved by the checker. */
static bool string_literal(struct writer* w, const struct node* e, uint32_t n, bool join) {
    static uint8_t bytes[RECORDS * 8];
    uint32_t       len = 0;
    do {
        uint32_t str = str_node(w->ck, n);
        if (!str)
            return false;
        uint32_t count = str_decode(w->ck, str, bytes + len, sizeof bytes - len);
        if (count > sizeof bytes - len)
            return false;
        len += count;
        n = w->ck->u->nodes[n].next;
    } while (join && n);
    return text(w, e, STRING, STR, bytes, len);
}

/* Evaluate in the order written even for a named construction. Omitted
 * fields have their type's zero value. */
static bool construct(struct writer* w, uint32_t n, enum kind type) {
    struct checker*    ck = w->ck;
    uint32_t           t = ck->ntype[n];
    const struct node* nodes = ck->u->nodes;
    uint32_t           count = 0;
    uint32_t           first = 1;
    uint32_t           head = fields(ck, t);
    if (ck->types[t].kind == TY_ENUM) {
        uint32_t  v = variant(ck, t, nodes[n].tok, &first);
        enum kind tag = wire_type(w, enum_tag(ck, t));
        if (!v || !record(w, &nodes[n], LITERAL, tag, 0, variant_tag(ck->u, v))
            || !record(w, &nodes[n], INIT_FIELD, tag, 1, 0))
            return false;
        count++;
        head = nodes[v].a;
    } else if (ck->types[t].kind != TY_REC)
        return false;
    uint32_t f = head, id = first;
    for (uint32_t p = nodes[n].kind == N_CONS ? nodes[n].a : 0; p; p = nodes[p].next) {
        bool     named = nodes[p].kind == N_NAMED;
        uint32_t arg = named ? nodes[p].a : p;
        if (named) {
            id = first;
            for (f = head; f && !tok_eq(ck, nodes[f].tok, nodes[p].tok); f = nodes[f].next)
                id++;
        }
        if (!f)
            return false;
        uint32_t ft = field_type(ck, f);
        /* A non-null link must be built at its final address. */
        if (link_type(ck, ft) && !(nodes[arg].kind == N_NAME && tok_is(ck, nodes[arg].tok, "None")))
            return false;
        if (!value(w, arg, ft, nodes[p].next != 0)
            || !record(w, &nodes[p], INIT_FIELD, wire_type(w, ft), id, 0))
            return false;
        f = nodes[f].next;
        id++;
        count++;
    }
    /* A later field can borrow an earlier capability while this
     * construction is still evaluating its operands. */
    for (uint32_t p = nodes[n].kind == N_CONS ? nodes[n].a : 0; p; p = nodes[p].next)
        if (!transfer(w, nodes[p].kind == N_NAMED ? nodes[p].a : p))
            return false;
    return record(w, &nodes[n], MAKE, type, count, 0);
}

static bool body(struct writer* w, uint32_t n, bool discard);
static bool codec(struct writer*, const struct node*, enum kind, uint32_t, bool);
static bool stack_record(
    struct writer* w, uint32_t n, uint32_t slot, uint32_t member, bool push, uint32_t place);

/* A resized field is built at its enclosing record's tail. Empty
 * arrays and absent options are already clear. A copy of a borrowed
 * range goes straight into the tail, without a new stack. */
static bool stack_field(struct writer* w, uint32_t n, uint32_t t, enum kind parent, uint32_t id) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    const struct node* e = &nodes[n];
    enum kind          type = wire_type(w, t);
    if (e->kind == N_BLOCK) {
        uint32_t mark = w->depth;
        for (uint32_t p = e->b; p; p = nodes[p].next)
            if (!(nodes[p].next ? body(w, p, true) : stack_field(w, p, t, parent, id)))
                return false;
        if (!release(w, e, mark, 0))
            return false;
        w->depth = mark;
        return true;
    }
    if (ck->types[t].kind == TY_OPT) {
        if (e->kind == N_NAME && tok_is(ck, e->tok, "None"))
            return true;
        bool some = e->kind == N_CALL && tok_is(ck, nodes[e->a].tok, "Some");
        if (some || t != ck->ntype[n])
            return record(w, e, BEGIN_MAKE, type, 0, id) && record(w, e, LITERAL, BOOL, 0, 1)
                && record(w, e, INIT_FIELD, BOOL, 1, type)
                && stack_field(w, some ? e->b : n, ck->types[t].a, type, 2)
                && record(w, e, END_MAKE, type, 0, 0);
    }
    if (ck->types[t].kind == TY_PACKED && ck->ntype[n] == ck->types[t].a)
        return expression(w, n) && record(w, e, INIT_FIELD, wire_type(w, ck->ntype[n]), id, parent);
    if ((e->kind == N_CONS && (ck->types[t].kind == TY_REC || ck->types[t].kind == TY_ENUM))
        || (ck->types[t].kind == TY_ENUM && e->kind == N_NAME && !ck->u->tok_local[e->tok]
            && ck->defs[names_lookup(ck, e->tok)].kind == D_VARIANT))
        return stack_record(w, n, 0, id, false, 0);
    uint32_t b = e->kind == N_CALL ? builtin_of(ck, n) : 0;
    if (b && sys_at(b)->special == SB_EMPTY)
        return true;
    if (b && !strcmp(sys_at(b)->name, "encode") && !destination(w, n))
        return codec(w, e, type, 0, false) && record(w, e, INIT_FIELD, type, id, parent);
    if (e->kind == N_PREFIX && ck->u->toks[e->tok].kind == T_COPY && ck->types[t].kind == TY_ARR) {
        uint32_t src = ck->ntype[e->a];
        if (ck->types[src].kind == TY_SLICE || ck->types[src].kind == TY_VIEW)
            return expression(w, e->a) && record(w, e, INIT_FIELD, wire_type(w, src), id, parent);
    }
    return value(w, n, t, false) && transfer(w, n) && record(w, e, INIT_FIELD, type, id, parent);
}

/* A stack record owns its slices or its variable tail. Evaluate fixed
 * arguments before building the record, as cons_values does, then
 * write fields in source order, building nested records in place.
 * A push has already selected its destination in the parent buffer. */
static bool stack_record(
    struct writer* w, uint32_t n, uint32_t slot, uint32_t member, bool push, uint32_t place) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           t = ck->ntype[n];
    enum kind          type = wire_type(w, t);
    uint32_t           saved[LOCALS], count = 0;
    for (uint32_t pass = 0; pass < 2; pass++) {
        /* Evaluate fixed operands before resolving a reference or
         * indexed assignment place, as for other assignments. */
        if (pass && place) {
            if (slot) {
                uint32_t owner = w->local[ck->u->tok_local[nodes[place].tok]];
                if (!release_binding(w, &nodes[n], owner, NULL))
                    return false;
            } else if (!address(w, place, type_new(ck, TY_REF, t, 0)))
                return false;
        }
        if (pass && !push && !record(w, &nodes[n], BEGIN_MAKE, type, slot, member))
            return false;
        uint32_t first = 1;
        uint32_t head = fields(ck, t);
        if (ck->types[t].kind == TY_ENUM) {
            uint32_t v = variant(ck, t, nodes[n].tok, &first);
            if (!v)
                return false;
            head = nodes[v].a;
            enum kind tag = wire_type(w, enum_tag(ck, t));
            if (pass
                && (!record(w, &nodes[n], LITERAL, tag, 0, variant_tag(ck->u, v))
                    || !record(w, &nodes[n], INIT_FIELD, tag, 1, type)))
                return false;
        }
        uint32_t f = head, id = first, i = 0;
        for (uint32_t p = nodes[n].kind == N_CONS ? nodes[n].a : 0; p; p = nodes[p].next) {
            bool     named = nodes[p].kind == N_NAMED;
            uint32_t arg = named ? nodes[p].a : p;
            if (named) {
                id = first;
                for (f = head; f && !tok_eq(ck, nodes[f].tok, nodes[p].tok); f = nodes[f].next)
                    id++;
            }
            if (!f)
                return false;
            uint32_t  ft = field_type(ck, f);
            enum kind field = wire_type(w, ft);
            if (!is_varsize(w->st, ft)) {
                if (!pass) {
                    if (link_type(ck, ft) || !value(w, arg, ft, nodes[p].next != 0)
                        || w->ids == LOCALS)
                        return false;
                    saved[count++] = ++w->ids;
                    if (!record(w, &nodes[arg], LET, field, w->ids, 0))
                        return false;
                } else if (
                    i >= count || !record(w, &nodes[arg], LOCAL, field, saved[i++], 0)
                    || !record(w, &nodes[arg], INIT_FIELD, field, id, type) || !transfer(w, arg))
                    return false;
            } else if (pass && !stack_field(w, arg, ft, type, id))
                return false;
            id++;
            f = nodes[f].next;
        }
    }
    return push || record(w, &nodes[n], END_MAKE, type, 0, 0);
}

static bool codec(
    struct writer* w, const struct node* e, enum kind type, uint32_t dest, bool decode) {
    struct checker*     ck = w->ck;
    const struct node*  nodes = ck->u->nodes;
    uint32_t            a = e->b;
    uint32_t            t = decode ? ck->types[ck->ntype[e - nodes]].a : ck->ntype[a];
    const struct tinfo* info = tinfo_get(w->st, t, 0);
    bool                held = slice_message(w->st, t);
    if (info->has_handle || ((info->has_ref || info->has_slice) && !held)
        || (decode && info->shape != SH_FIXED && !held)
        || (info->shape >= SH_SIZED && info->any_link))
        return false;
    uint8_t  schema[SCHEMA_BYTES_MAX];
    uint32_t len = shape_write(ck, t, schema);
    /* Ordinary persistent schemas only admit u32 explicit tags.
     * For a transient enum with numeric payloads the only validity
     * condition is membership in this exact tag set. */
    if (!len && ck->types[t].kind == TY_ENUM && info->shape == SH_FIXED) {
        schema[0] = 0xff;
        schema[1] = (uint8_t)tinfo_get(w->st, enum_tag(ck, t), 0)->size;
        len = 2;
        for (uint32_t v = fields(ck, t); v; v = nodes[v].next) {
            for (uint32_t p = nodes[v].a; p; p = nodes[p].next)
                if (!type_is_numeric(type_scalar(ck, field_type(ck, p))))
                    return false;
            if (len > sizeof schema - 8)
                return false;
            uint64_t tag = variant_tag(ck->u, v);
            for (int i = 0; i < 8; i++)
                schema[len++] = (uint8_t)(tag >> (8 * i));
        }
    }
    enum kind payload = wire_type(w, t);
    if (!len || payload == UNSUPPORTED)
        return false;
    if (decode) {
        while (nodes[a].next)
            a = nodes[a].next;
        if (!value(w, a, type_new(ck, TY_SLICE, TY_BYTE, 0), false))
            return false;
    } else if (!expression(w, a))
        return false;
    return text(w, e, MESSAGE_SCHEMA, STR, schema, len)
        && record(w, e, BUILTIN, type, decode ? DECODE : ENCODE, dest * 65536u + payload);
}

static bool     record_roles(struct writer*, uint32_t, uint32_t*, bool*, bool);
static uint32_t message_schema(struct writer*, uint32_t, uint8_t*);

/* A stale relative link is a sender-side fault. Check the entire
 * value, including live buffer lengths, before any transfer. Spawn
 * also supplies the checked schema to the child's entry. */
static bool outgoing(struct writer* w, const struct node* e, uint32_t t, int64_t target) {
    if (target <= 1 && !tinfo_get(w->st, t, 0)->any_link)
        return true;
    uint8_t  schema[SCHEMA_BYTES_MAX];
    uint32_t len;
    if (target > 1 && !fixed_message(w, t)) {
        uint32_t roles = 0;
        bool     checked = false;
        if (!record_roles(w, t, &roles, &checked, false))
            return false;
        for (uint32_t k = roles; k; k >>= 2)
            if ((k & 3) == 3)
                return false;
        len = message_schema(w, t, schema);
        target += (int64_t)roles * 65536;
    } else
        len = shape_write(w->ck, t, schema);
    enum kind ty = wire_type(w, t);
    /* A waiting send must retain the checked snapshot, even when
     * the source is global and a different coroutine can mutate it. */
    return len && (target > 1 || fixed_message(w, t))
        && (target > 0 || record(w, e, COPY, ty, 0, ty))
        && text(w, e, MESSAGE_SCHEMA, STR, schema, len)
        && record(w, e, BUILTIN, ty, CHECK_LINKS, target);
}

/* Match lang/cmsg.c's order. The offset and each value are
 * captured before taking a view of the bytes, since evaluating
 * the offset or a value can grow the buffer. */
static bool byte_access(struct writer* w, const struct node* e, enum intrinsic op, enum kind type) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           bytes = e->b;
    if (op == READ_BYTES || op == ATOMIC_LOAD) {
        /* Skip the type words, keeping the final two arguments. */
        while (nodes[nodes[bytes].next].next)
            bytes = nodes[bytes].next;
        return expression(w, nodes[bytes].next)
            && value(w, bytes, type_new(ck, TY_SLICE, TY_BYTE, 0), false)
            && record(w, e, BUILTIN, type, op, 2);
    }
    uint32_t            off = nodes[bytes].next;
    uint32_t            arg = nodes[off].next;
    uint32_t            t = ck->ntype[arg];
    const struct tinfo* info = tinfo_get(w->st, t, 0);
    if (info->shape != SH_FIXED || info->has_slice || info->has_ref || info->has_handle)
        return false;
    if (!expression(w, off) || !value(w, arg, t, true) || !outgoing(w, e, t, 1))
        return false;
    if (op == ATOMIC_CAS && !expression(w, nodes[arg].next))
        return false;
    uint32_t imm = op == ATOMIC_ADD || op == ATOMIC_SWAP ? 3 : wire_type(w, t);
    return value(w, bytes, type_new(ck, TY_VIEW, TY_BYTE, 0), false)
        && record(w, e, BUILTIN, type, op, imm);
}

/* Wire capability fields are zero words. Write the shape for the
 * surrounding data, preserving optional tags and using those words
 * in place of handles. No schema or payload can mint a handle. */
static uint32_t message_schema(struct writer* w, uint32_t type, uint8_t* bytes) {
    struct checker*    ck = w->ck;
    uint8_t            checks[SCHEMA_BYTES_MAX] = { 0 };
    uint32_t           used = 0;
    uint8_t            child[SCHEMA_BYTES_MAX];
    const struct node* nodes = ck->u->nodes;
    struct {
        uint32_t next, start, count, offset;
    } path[SCHEMA_DEPTH_MAX] = { { .next = fields(ck, type) } };
    uint32_t n = 3, depth = 1;
    while (depth) {
        uint32_t d = depth - 1, f = path[d].next;
        if (!f) {
            uint32_t at = path[d].start;
            bytes[at] = SCHEMA_REC;
            bytes[at + 1] = (uint8_t)path[d].count;
            bytes[at + 2] = (uint8_t)(path[d].count >> 8);
            --depth;
            continue;
        }
        path[d].next = nodes[f].next;
        ++path[d].count;
        const struct tok* name = &ck->u->toks[nodes[f].tok];
        if (!name->len || name->len > 255 || n + 1 + name->len > SCHEMA_BYTES_MAX)
            return 0;
        bytes[n++] = (uint8_t)name->len;
        memcpy(bytes + n, ck->u->src + name->off, name->len);
        n += name->len;
        uint32_t            t = field_type(ck, f);
        const struct tinfo* info = tinfo_get(w->st, t, 0);
        uint32_t            align = info->shape == SH_SIZED ? 8 : info->align;
        if (!align)
            return 0;
        uint32_t off = (path[d].offset + align - 1) & -align;
        path[d].offset = off + info->size;
        bool     opt = ck->types[t].kind == TY_OPT;
        uint32_t kind = ck->types[opt ? ck->types[t].a : t].kind;
        /* A transient byte enum has no persistent schema kind. Keep
         * its offset and exact tag set before the ordinary schema. */
        if (!opt && kind == TY_ENUM && enum_tag(ck, t) == TY_BYTE) {
            if (off >= SYS_MSG_MAX || used + 35 > sizeof checks)
                return 0;
            checks[used] = 0xfe;
            put16(checks + used + 1, (uint16_t)off);
            for (uint32_t v = fields(ck, t); v; v = nodes[v].next) {
                uint64_t tag = variant_tag(ck->u, v);
                if (tag > 255 || nodes[v].a)
                    return 0;
                checks[used + 3 + tag / 8] |= 1u << (tag % 8);
            }
            used += 35;
            t = TY_BYTE;
        }
        if (kind == TY_WCHAN || kind == TY_RCHAN || kind == TY_CAP || kind == TY_CELL
            || kind == TY_PROGRAM)
            t = opt ? type_new(ck, TY_OPT, TY_U64, 0) : TY_U64;
        uint32_t len = shape_write(ck, t, child);
        if (!len && ck->types[t].kind == TY_REC) {
            if (depth == SCHEMA_DEPTH_MAX || n + 3 > SCHEMA_BYTES_MAX)
                return 0;
            path[depth].next = fields(ck, t);
            path[depth].start = n;
            path[depth].offset = off;
            path[depth].count = 0;
            n += 3;
            ++depth;
            continue;
        }
        if (!len || n + len > SCHEMA_BYTES_MAX)
            return 0;
        memcpy(bytes + n, child, len);
        n += len;
    }
    if (used) {
        if (n + used > SCHEMA_BYTES_MAX)
            return 0;
        memmove(bytes + used, bytes, n);
        memcpy(bytes, checks, used);
    }
    return n + used;
}

static bool record_roles(
    struct writer* w, uint32_t type, uint32_t* shape, bool* checked, bool entry) {
    struct checker* ck = w->ck;
    uint32_t        count = 0, depth = 1;
    uint32_t        next[TINFO_DEPTH_MAX] = { fields(ck, type) };
    while (depth) {
        uint32_t f = next[depth - 1];
        if (!f) {
            --depth;
            continue;
        }
        next[depth - 1] = ck->u->nodes[f].next;
        uint32_t t = field_type(ck, f);
        if (ck->types[t].kind == TY_REC && has_handle(w->st, t)) {
            if (depth == TINFO_DEPTH_MAX)
                return false;
            next[depth++] = fields(ck, t);
            continue;
        }
        const struct type* field = &ck->types[t];
        if (field->kind == TY_OPT)
            field = &ck->types[field->a];
        uint32_t role =
            field->kind == TY_WCHAN   ? 1
            : field->kind == TY_RCHAN ? 2
            : field->kind == TY_CELL || field->kind == TY_PROGRAM
                    || (field->kind == TY_CAP
                        && (field->a == CAP_MEMORY || field->a == CAP_SPACE
                            || field->a == CAP_MAILBOX || field->a == CAP_DISPLAY
                            || field->a == CAP_INPUT || field->a == CAP_INSTANCE
                            || field->a == CAP_CLIPBOARD))
                ? 3
                : 0;
        if (role) {
            if (entry && role == 3 && field->kind != TY_PROGRAM
                && (field->kind != TY_CAP || field->a != CAP_MEMORY))
                return false;
            if (count == 10) /* two words of five optional field descriptors */
                return false;
            /* Ten two-bit transfer roles, then a Program bit per declared
             * entry field. Absent optionals still occupy their position. */
            if (entry && field->kind == TY_PROGRAM)
                *shape |= 1u << (20 + count);
            *shape |= role << (2 * count++);
        } else if (has_handle(w->st, t))
            return false;
        else if (!tinfo_get(w->st, t, 0)->plain)
            *checked = true;
    }
    return true;
}

/* Packet is the typed view of one duplex delivery, not a 4024-byte
 * message. Its three fields are filled directly by the receiver. */
static bool packet_message(struct checker* ck, uint32_t type) {
    if (ck->types[type].kind != TY_REC || ck->types[type].a != names_full(ck, "std.mailbox.Packet"))
        return false;
    uint32_t memory = type_new(ck, TY_CAP, CAP_MEMORY, 0);
    uint32_t expected[] = {
        TY_INT, type_new(ck, TY_OPT, memory, 0), type_new(ck, TY_FIX, TY_BYTE, SYS_MSG_MAX)
    };
    const char* names[] = { "size", "gift", "bytes" };
    uint32_t    f = fields(ck, type);
    for (uint32_t i = 0; i < 3; ++i) {
        if (!f || !tok_is(ck, ck->u->nodes[f].tok, names[i]) || field_type(ck, f) != expected[i])
            return false;
        f = ck->u->nodes[f].next;
    }
    return !f;
}

/* Fixed records can carry single handles and optional handles.
 * Their two-bit roles are in declaration order. No shape information
 * from the message selects a position to import into. */
/* A variable tail with owned fields needs the wire codec so transfer
 * and refusal handle every attachment exactly as for packed slices. */
static bool packed_message(struct writer* w, uint32_t t) {
    const struct tinfo* info = tinfo_get(w->st, t, 0);
    if (!info->has_handle || info->shape != SH_SIZED || info->has_ref || info->has_slice
        || info->any_link || w->ck->types[t].kind != TY_REC)
        return slice_message(w->st, t);
    for (uint32_t f = fields(w->ck, t); f; f = w->ck->u->nodes[f].next) {
        uint32_t child = field_type(w->ck, f);
        if (w->ck->types[child].kind == TY_ARR)
            return fixed_message(w, w->ck->types[child].a);
        if (w->ck->types[child].kind != TY_WCHAN && w->ck->types[child].kind != TY_RCHAN
            && !fixed_message(w, child))
            return false;
    }
    return false;
}

/* The roles of a message's attachments and its type. What a select
 * expects also says whether a schema precedes the operation, or that
 * the type is a mailbox's packet. */
enum form { BARE, CHECKED, PACKET };
static int64_t message_meta(enum intrinsic op, int64_t roles, enum form form, enum kind type) {
    if (op == SELECT_EXPECT)
        roles = roles * 65536 + form;
    return roles * 65536 + type;
}

static bool record_message(
    struct writer* w, const struct node* e, uint32_t type, enum kind result, enum intrinsic op) {
    bool                send = op != RECV_RECORD && op != SELECT_EXPECT;
    struct checker*     ck = w->ck;
    const struct tinfo* info = tinfo_get(w->st, type, 0);
    bool                packed = send && packed_message(w, type);
    if (!send && info->size > SYS_MSG_MAX && packet_message(ck, type))
        return record(
            w,
            e,
            BUILTIN,
            result,
            op == RECV_RECORD ? RECV_PACKET : op,
            message_meta(op, 0, PACKET, wire_type(w, type)));
    /* A fixed record larger than a message can travel only over
     * a private channel. It never uses the wire codec or attachments. */
    if (info->size > SYS_MSG_MAX && info->size <= CO_CHANNEL_BYTES_MAX - 8
        && info->shape == SH_FIXED && !info->any_link && !info->has_slice && !info->has_ref
        && !info->has_handle && op != SELECT_RECORD)
        return record(w, e, BUILTIN, result, op, wire_type(w, type));
    if (info->size > SYS_MSG_MAX || (info->any_link && !fixed_message(w, type))
        || (!packed && (info->shape != SH_FIXED || info->has_ref || info->has_slice)))
        return false;
    enum kind ty = wire_type(w, type);
    uint8_t   schema[SCHEMA_BYTES_MAX];
    unsigned  k = ck->types[type].kind;
    if (k == TY_WCHAN || k == TY_RCHAN || k == TY_CELL || k == TY_PROGRAM
        || type_lendable(&ck->types[type]))
    {
        uint32_t role = k == TY_WCHAN ? 1 : k == TY_RCHAN ? 2 : 3;
        return record(w, e, BUILTIN, result, op, message_meta(op, role, BARE, CAP));
    }
    /* The optional tag occupies the first word. Set the presence
     * bit on the one opaque handle in the following word. */
    if (k == TY_OPT
        && (ck->types[ck->types[type].a].kind == TY_WCHAN
            || ck->types[ck->types[type].a].kind == TY_RCHAN))
    {
        uint32_t role = ck->types[ck->types[type].a].kind == TY_WCHAN ? 5 : 6;
        return record(w, e, BUILTIN, result, op, message_meta(op, role, BARE, ty));
    }
    if (k == TY_OPT
        && (ck->types[ck->types[type].a].kind == TY_PROGRAM
            || (ck->types[ck->types[type].a].kind == TY_CAP
                && ck->types[ck->types[type].a].a == CAP_MEMORY)))
        return record(w, e, BUILTIN, result, op, message_meta(op, 7, BARE, ty));
    if (fixed_message(w, type)) {
        if (send)
            return (op == SELECT_RECORD || outgoing(w, e, type, 0))
                && record(w, e, BUILTIN, result, op, ty);
        uint32_t len = shape_write(ck, type, schema);
        return len && text(w, e, MESSAGE_SCHEMA, STR, schema, len)
            && record(
                   w,
                   e,
                   BUILTIN,
                   result,
                   op == RECV_RECORD ? RECV_FLAT : op,
                   message_meta(op, 0, CHECKED, ty));
    }
    if (ck->types[type].kind != TY_REC)
        return false;
    uint32_t shape = 0;
    bool     checked = false;
    if (!record_roles(w, type, &shape, &checked, false))
        return false;
    if (packed && op != SELECT_RECORD)
        op = SEND_PACKED;
    if (!send && checked) {
        uint32_t len = message_schema(w, type, schema);
        if (!len || !text(w, e, MESSAGE_SCHEMA, STR, schema, len))
            return false;
        if (op == RECV_RECORD)
            op = RECV_TYPED;
    }
    return record(w, e, BUILTIN, result, op, message_meta(op, shape, checked ? CHECKED : BARE, ty));
}

static bool byte_message(struct checker* ck, uint32_t t) {
    return ck->types[t].kind == TY_ARR && ck->types[t].a == TY_BYTE;
}

/* Records and variants ending in an array carry their live
 * extent, including the final array's length word. A bare arr byte
 * instead uses the packet size as its length. */
static bool sized_message(struct writer* w, uint32_t type) {
    const struct tinfo* info = tinfo_get(w->st, type, 0);
    uint32_t            kind = w->ck->types[type].kind;
    if (kind == TY_OPT)
        return byte_message(w->ck, w->ck->types[type].a);
    /* A local buffer has a zero-byte prefix followed by the same
     * length and payload as a sized record's trailing array. */
    if (kind == TY_VEC)
        return info->shape == SH_GROW && !info->any_link && fixed_message(w, w->ck->types[type].a);
    if ((kind != TY_REC && kind != TY_ENUM) || info->shape != SH_SIZED || info->has_handle
        || info->has_ref || info->has_slice || info->any_link)
        return false;
    for (uint32_t f = fields(w->ck, type); f; f = w->ck->u->nodes[f].next) {
        uint32_t p = kind == TY_REC ? f : w->ck->u->nodes[f].a;
        for (; p; p = kind == TY_REC ? 0 : w->ck->u->nodes[p].next) {
            uint32_t t = field_type(w->ck, p);
            if (w->ck->types[t].kind != TY_ARR && !fixed_message(w, t))
                return false;
        }
    }
    return true;
}

static bool array_message(
    struct writer*     w,
    const struct node* e,
    uint32_t           elem,
    enum kind          result,
    bool               send,
    uint32_t           dest) {
    if ((!send && !dest) || !fixed_message(w, w->ck->types[elem].a))
        return false;
    uint8_t  schema[SCHEMA_BYTES_MAX];
    uint32_t len = shape_write(w->ck, elem, schema);
    return len && text(w, e, MESSAGE_SCHEMA, STR, schema, len)
        && record(
               w,
               e,
               BUILTIN,
               result,
               send ? SEND_ARRAY : RECV_ARRAY,
               dest * 65536u + wire_type(w, elem));
}

static bool receive_packed(
    struct writer* w, const struct node* e, uint32_t elem, enum kind result, uint32_t dest) {
    if (!dest)
        return false;
    uint8_t  schema[SCHEMA_BYTES_MAX];
    uint32_t roles = 0;
    bool     checked = false;
    if (has_handle(w->st, elem) && !record_roles(w, elem, &roles, &checked, false))
        return false;
    uint32_t len = roles ? message_schema(w, elem, schema) : shape_write(w->ck, elem, schema);
    int64_t  descriptor = ((int64_t)roles * 65536 + dest) * 65536 + wire_type(w, elem);
    return len && schema[0] != 0xfe && text(w, e, MESSAGE_SCHEMA, STR, schema, len)
        && record(w, e, BUILTIN, result, RECV_PACKED, descriptor);
}

/* Describes what the arm just offered will receive, so that the
 * select can reject a malformed message before it chooses the arm. */
static bool expect_message(struct writer* w, const struct node* e, uint32_t elem) {
    uint8_t   schema[SCHEMA_BYTES_MAX];
    uint32_t  roles = 0, len;
    bool      checked = false, array = w->ck->types[elem].kind == TY_ARR;
    enum kind ty = wire_type(w, elem);
    if (byte_message(w->ck, elem))
        return record(w, e, BUILTIN, UNIT, SELECT_EXPECT, ty);
    if (!array && sized_message(w, elem))
        return true;
    if (!array && !packed_message(w, elem))
        return record_message(w, e, elem, UNIT, SELECT_EXPECT);
    if (!array && has_handle(w->st, elem) && !record_roles(w, elem, &roles, &checked, false))
        return false;
    len = roles ? message_schema(w, elem, schema) : shape_write(w->ck, elem, schema);
    return len && text(w, e, MESSAGE_SCHEMA, STR, schema, len)
        && record(
               w, e, BUILTIN, UNIT, SELECT_EXPECT, message_meta(SELECT_EXPECT, roles, CHECKED, ty));
}

static bool receive_sized(
    struct writer* w, const struct node* e, uint32_t elem, enum kind result, uint32_t dest) {
    return dest && record(w, e, BUILTIN, result, RECV_SIZED, dest * 65536u + wire_type(w, elem));
}

/* A value entry uses the first message. The upper bits describe
 * the same attachment slots as a channel receive. First-message
 * imports also check the direction supplied by Bedrock. */
static bool value_argument(struct writer* w, uint32_t type, uint64_t* direction) {
    uint32_t           shape = 0;
    const struct type* item = &w->ck->types[type];
    if (item->kind == TY_PROGRAM)
        shape = (1u << 20) | 3;
    else if (item->kind == TY_OPT && w->ck->types[item->a].kind == TY_PROGRAM)
        shape = (1u << 20) | 7;
    else if (!byte_message(w->ck, type)) {
        const struct tinfo* info = tinfo_get(w->st, type, 0);
        bool                checked = false;
        if (w->ck->types[type].kind != TY_REC || info->shape > SH_HELD || !info->size
            || info->size > SYS_MSG_MAX || info->any_link
            || (info->has_ref && !slice_message(w->st, type))
            || !record_roles(w, type, &shape, &checked, true))
            return false;
    }
    *direction = 4 + 16ull * shape;
    return true;
}

/* Evaluate the gift before taking a view of the bytes: the gift's
 * expression may grow or trim the source buffer. Only an explicitly
 * supplied clone or a writer leaves the caller's handle table. */
static bool send_raw(struct writer* w, const struct node* e) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           msg = nodes[e->b].next, gift = nodes[msg].next;
    uint32_t           val = gift;
    if (nodes[val].kind == N_CALL && tok_is(ck, nodes[nodes[val].a].tok, "Some"))
        val = nodes[val].b;
    uint32_t call = nodes[val].kind == N_CALL ? builtin_of(ck, val) : 0;
    uint32_t t = ck->ntype[gift];
    uint32_t how = ck->types[t].kind == TY_WCHAN ? 2 : call && sys_at(call)->special == SB_CLONE;
    if (ck->types[ck->ntype[e->b]].kind != TY_WCHAN)
        return false;
    if (ck->types[t].kind == TY_CAP && ck->types[t].a == CAP_MEMORY)
        t = type_new(ck, TY_OPT, t, 0);
    if (how != 2 && (ck->types[t].kind != TY_OPT || ck->types[ck->types[t].a].kind != TY_CAP))
        return false;
    return expression(w, e->b) && value(w, gift, t, true) && transfer(w, gift)
        && value(w, msg, type_new(ck, TY_SLICE, TY_BYTE, 0), false)
        && record(w, e, BUILTIN, BOOL, SEND_RAW, how * 65536u + wire_type(w, t));
}

static uint32_t callee(struct writer* w, uint32_t d, uint32_t g) {
    uint32_t i = 0;
    while (i < w->nentry && (w->entry[i] != d || w->graph[i] != g))
        i++;
    if (i == w->nentry) {
        if (!w->program || i == CALLEES)
            return 0;
        w->graph[i] = g;
        w->entry[w->nentry++] = d;
    }
    return i + 1;
}

/* An explicit call to a prelude printer shares its buffer with print.
 * Use the actual G definitions for both. The checked arguments are
 * already stacked in evaluation order. Save them, then format left to
 * right, widening the same scalar classes as lang/ccall.c xprint. */
static bool prelude_print(struct writer* w, const struct node* e) {
    struct checker* ck = w->ck;
    const char*     printers[PRINT_ARGS_MAX];
    uint32_t        count = 0;
    enum kind       kinds[PRINT_ARGS_MAX];
    for (uint32_t a = e->b; a; a = ck->u->nodes[a].next) {
        if (count == PRINT_ARGS_MAX)
            return false;
        uint32_t t = type_through(ck, ck->ntype[a]);
        printers[count] = print_fn(type_scalar(ck, t));
        kinds[count] = printers[count] ? wire_type(w, t) : STR;
        count++;
    }
    if (count > LOCALS - w->ids)
        return false;
    for (uint32_t i = count; i; i--)
        if (!record(w, e, LET, kinds[i - 1], ++w->ids, 0))
            return false;
    for (uint32_t i = 0; i <= count; i++) {
        const char* fn = i == count ? "printflush" : printers[i];
        if (!fn)
            fn = "printbytes";
        uint32_t d = names_find(ck, NS_ROOT, fn, (uint32_t)strlen(fn));
        if (!d || ck->defs[d].kind != D_FN)
            return false;
        uint32_t id = callee(w, d, inst_of_def(w->em, d));
        if (!id)
            return false;
        if (i < count) {
            uint32_t  param = ck->types[ck->defs[d].type].a;
            enum kind want = wire_type(w, ck->types[param].a);
            if (!record(w, e, LOCAL, kinds[i], w->ids - i, 0)
                || (want != kinds[i] && !record(w, e, INTEXT, want, 0, kinds[i])))
                return false;
        }
        if (!record(w, e, CALL, UNIT, id, i < count))
            return false;
    }
    return true;
}

/* The root number is local to the transaction. Only the 16-byte id
 * lives in the field, and only its child stores the payload bytes. */
static uint32_t owner(struct writer* w, uint32_t n) {
    return global_id(w, w->ck->u->nodes[place_root(w->st, n)].tok);
}

static bool child(struct writer* w, const struct node* e, uint32_t op, enum kind result) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           a = e->b, b = nodes[a].next;
    if (op == SB_OBJREF)
        return expression(w, a) && record(w, e, BUILTIN, result, OBJ_REF, 1);
    uint32_t root = owner(w, a);
    if (!root || !expression(w, a))
        return false;
    if (op == SB_MOVEOBJ)
        return expression(w, b)
            && record(w, e, BUILTIN, UNIT, OBJ_MOVE, root * 65536u + owner(w, b));
    uint32_t            t = ck->types[ck->ntype[a]].a;
    const struct tinfo* info = tinfo_get(w->st, t, 0);
    /* Fixed payloads must have no invalid bit representations.
     * Growing payloads use the normal schema walk in cell/obj.c. */
    if ((!info->plain && info->shape == SH_FIXED) || info->any_link || info->has_slice)
        return false;
    enum kind ty = wire_type(w, t);
    if (op == SB_NEWOBJ) {
        if (info->shape >= SH_SIZED && ck->ntype[b] != t) {
            uint32_t slot = destination(w, e - nodes);
            if (!slot || ck->types[t].kind != TY_OPT || ck->types[t].a != ck->ntype[b]
                || !record(w, e, BEGIN_MAKE, ty, slot, 0) || !record(w, e, LITERAL, BOOL, 0, 1)
                || !record(w, e, INIT_FIELD, BOOL, 1, ty) || !stack_field(w, b, ck->ntype[b], ty, 2)
                || !record(w, e, END_MAKE, ty, 0, 0))
                return false;
        } else if (!value(w, b, t, false))
            return false;
    }
    uint8_t  schema[SCHEMA_BYTES_MAX];
    uint32_t n = shape_write(ck, t, schema);
    return n && ty != UNSUPPORTED && text(w, e, MESSAGE_SCHEMA, STR, schema, n)
        && record(w, e, BUILTIN, result, op == SB_NEWOBJ ? OBJ_NEW : OBJ_OPEN, root * 65536u + ty);
}

static uint32_t divergent_argument(struct checker* ck, const struct node* call) {
    for (uint32_t a = call->b; a; a = ck->u->nodes[a].next)
        if (ck->ntype[a] == TY_NEVER)
            return a;
    return 0;
}

/* Eager arguments run left to right. Stop before the call, preserving
 * earlier effects. Refuse a temporary owner that would need cleanup.
 * Only the checked stack needs a result. SSA has no live path here. */
static bool interrupted(
    struct writer*     w,
    const struct node* e,
    uint32_t           end,
    enum kind          result,
    uint32_t           signature,
    uint32_t           g) {
    struct checker* ck = w->ck;
    uint32_t        list = ck->types[signature].a;
    for (uint32_t a = e->b; a != end; a = ck->u->nodes[a].next) {
        if (!list)
            return false;
        uint32_t formal = ck->types[list].a;
        if (g)
            formal = type_subst(ck, formal, ck->gnodes[g].bindings);
        list = ck->types[list].b;
        if ((!type_borrows(ck, formal) && has_handle(w->st, ck->ntype[a])) || !body(w, a, true))
            return false;
    }
    if (!expression(w, end))
        return false;
    if (result == UNIT)
        return true;
    if (result == STR || result == VIEW || result == UNSUPPORTED)
        return false;
    if (result >= AGGREGATE) {
        uint32_t t = w->types[result];
        if (type_is_reference(ck, t) || is_varsize(w->st, t))
            return false;
    }
    return record(w, e, result >= AGGREGATE ? ZERO : LITERAL, result, 0, 0);
}

static bool builtin(struct writer* w, const struct node* e, uint32_t b, enum kind type) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    const char*        name = sys_at(b)->name;
    if (sys_at(b)->special == SB_DISPLAYINFO || sys_at(b)->special == SB_FRAMES
        || sys_at(b)->special == SB_INPUTS)
    {
        uint32_t            t = ck->types[ck->ntype[e - nodes]].a;
        const struct tinfo* info = tinfo_get(w->st, t, 0);
        if (!fixed_message(w, t) || ck->types[t].kind != TY_REC)
            return false;
        if (sys_at(b)->special == SB_DISPLAYINFO) {
            uint32_t d = e->b;
            while (nodes[d].next)
                d = nodes[d].next;
            return info->plain && info->size == sizeof(struct sys_display_info) && expression(w, d)
                && record(w, e, BUILTIN, type, DISPLAY_INFO, 1);
        }
        bool frames = sys_at(b)->special == SB_FRAMES;
        return info->size == (frames ? 3 * sizeof(uint64_t) : sizeof(struct sys_input))
            && record(w, e, BUILTIN, type, frames ? DISPLAY_FRAMES : INPUT_EVENTS, wire_type(w, t));
    }
    if (sys_at(b)->special == SB_NEWOBJ || sys_at(b)->special == SB_OPENOBJ
        || sys_at(b)->special == SB_MOVEOBJ || sys_at(b)->special == SB_OBJREF)
        return child(w, e, sys_at(b)->special, type);
    if (!strcmp(name, "std.input.write"))
        return read_base(w, e->b)
            && value(w, nodes[e->b].next, type_new(ck, TY_SLICE, TY_BYTE, 0), false)
            && record(w, e, BUILTIN, type, INPUT_WRITE, 2);
    if (!strcmp(name, "std.instance.open_boot")) {
        uint32_t program = start_arg(ck, e->b);
        uint32_t header = nodes[e->b].next;
        uint8_t  hash[32];
        if (hash_boot_type(w->hs, ck, type_plain(ck, ck->types[program].a), hash) != HASH_OK
            || !read_base(w, e->b) || !value(w, header, type_new(ck, TY_SLICE, TY_BYTE, 0), false))
            return false;
        return read_base(w, nodes[header].next) && text(w, e, STRING, STR, hash, sizeof hash)
            && record(w, e, BUILTIN, type, INSTANCE_OPEN_BOOT, 4);
    }
    bool prepared = !strcmp(name, "std.instance.start_program");
    if (prepared || !strcmp(name, "std.instance.start") || !strcmp(name, "std.instance.start0")) {
        uint32_t end = divergent_argument(ck, e);
        if (end)
            return interrupted(w, e, end, type, ck->sys_sig[b - 1], 0);
        bool     empty = !strcmp(name, "std.instance.start0");
        uint32_t t = empty ? TY_UNIT : start_arg(ck, e->b);
        uint32_t shape = 0;
        uint8_t  hash[32];
        if (hash_boot_type(w->hs, ck, type_plain(ck, t), hash) != HASH_OK)
            return false;
        if (!empty) {
            const struct type*  arg = &ck->types[t];
            const struct tinfo* info = tinfo_get(w->st, t, 0);
            bool                checked = false;
            if (arg->kind == TY_WCHAN || arg->kind == TY_RCHAN)
                shape = arg->kind == TY_WCHAN ? 1 : 2;
            else if (arg->kind != TY_ARR || arg->a != TY_BYTE) {
                if (arg->kind != TY_REC || info->any_link
                    || ((info->shape != SH_FIXED || info->has_ref) && !slice_message(w->st, t))
                    || !info->size || info->size > SYS_MSG_MAX || info->align != 8
                    || !record_roles(w, t, &shape, &checked, false))
                    return false;
            }
        }
        uint32_t label = nodes[e->b].next;
        if (!read_base(w, e->b) || !value(w, label, type_new(ck, TY_SLICE, TY_BYTE, 0), false))
            return false;
        for (uint32_t p = nodes[label].next; p; p = nodes[p].next)
            if (!read_base(w, p))
                return false;
        return text(w, e, STRING, STR, hash, sizeof hash)
            && record(
                   w,
                   e,
                   BUILTIN,
                   type,
                   prepared ? INSTANCE_START_PROGRAM : INSTANCE_START,
                   empty ? 0 : (int64_t)shape * 65536 + wire_type(w, t));
    }
    if (!strcmp(name, "std.instance.stop")) {
        uint32_t index = nodes[e->b].next;
        return read_base(w, e->b) && expression(w, index) && expression(w, nodes[index].next)
            && record(w, e, BUILTIN, type, INSTANCE_STOP, 3);
    }
    if (!strcmp(name, "std.instance.spaces"))
        return read_base(w, e->b)
            && value(w, nodes[e->b].next, type_new(ck, TY_SLICE, TY_BYTE, 0), false)
            && record(w, e, BUILTIN, type, INSTANCE_SPACES, 2);
    if (!strcmp(name, "std.space.read") || !strcmp(name, "std.space.write")) {
        bool     read = !strcmp(name, "std.space.read");
        uint32_t block = nodes[e->b].next;
        uint32_t bytes = type_new(ck, read ? TY_VIEW : TY_SLICE, TY_BYTE, 0);
        return read_base(w, e->b) && expression(w, block)
            && value(w, nodes[block].next, bytes, false)
            && record(w, e, BUILTIN, type, read ? SPACE_READ : SPACE_WRITE, 3);
    }
    if (!strcmp(name, "std.binary_cache.read"))
        return expression(w, e->b) && record(w, e, BUILTIN, type, CACHE_READ, 1);
    if (!strcmp(name, "std.binary_cache.assets")) {
        for (uint32_t p = e->b; p; p = nodes[p].next)
            if (!read_base(w, p))
                return false;
        return record(w, e, BUILTIN, type, CACHE_ASSETS, 4);
    }
    if (!strcmp(name, "std.instance.identity"))
        return record(w, e, BUILTIN, type, INSTANCE_IDENTITY, 0);
    if (!strcmp(name, "std.instance.inspect")) {
        uint32_t op = nodes[e->b].next, which = nodes[op].next;
        uint32_t offset = nodes[which].next, dst = nodes[offset].next;
        return read_base(w, e->b) && expression(w, op) && expression(w, which)
            && expression(w, offset) && value(w, dst, type_new(ck, TY_VIEW, TY_BYTE, 0), false)
            && record(w, e, BUILTIN, type, INSTANCE_INSPECT, 5);
    }
    if (!strcmp(name, "std.input.caret")) {
        for (uint32_t p = e->b; p; p = nodes[p].next)
            if (!expression(w, p))
                return false;
        return record(w, e, BUILTIN, type, INPUT_CARET, 7);
    }
    if (!strcmp(name, "std.display.map") || !strcmp(name, "std.display.present")) {
        enum intrinsic op = !strcmp(name, "std.display.map") ? DISPLAY_MAP : DISPLAY_PRESENT;
        return expression(w, e->b) && expression(w, nodes[e->b].next)
            && record(w, e, BUILTIN, type, op, 2);
    }
    if (sys_at(b)->special == SB_DECODE)
        return codec(w, e, type, 0, true);
    if (sys_at(b)->special == SB_BEDROCK)
        return type == UNIT; /* Staging declaration checked before body export. */
    if (sys_at(b)->special == SB_PROG || sys_at(b)->special == SB_BINARY) {
        uint32_t d = names_lookup(ck, nodes[e->b].tok);
        return d && text(w, e, STRING, type, ck->program_hash[d], 32);
    }
    if (sys_at(b)->special == SB_SOURCEOF)
        return text(w, e, STRING, type, (const uint8_t*)&ck->cfields[e->c], 32);
    if (!strcmp(name, "std.mailbox.offer")) {
        uint32_t header = nodes[e->b].next;
        return read_base(w, e->b) && value(w, header, type_new(ck, TY_SLICE, TY_BYTE, 0), false)
            && record(w, e, BUILTIN, type, MAIL_OFFER, 2);
    }
    if (!strcmp(name, "std.mailbox.prefetch"))
        return read_base(w, e->b) && expression(w, nodes[e->b].next)
            && record(w, e, BUILTIN, type, MAIL_PREFETCH, 2);
    if (!strcmp(name, "std.mailbox.submit") || !strcmp(name, "std.mailbox.submit_many")
        || !strcmp(name, "std.mailbox.share"))
    {
        uint32_t bytes = nodes[e->b].next, next = nodes[bytes].next;
        if (!read_base(w, e->b) || !value(w, bytes, type_new(ck, TY_SLICE, TY_BYTE, 0), false))
            return false;
        if (!next)
            return record(w, e, BUILTIN, type, MAIL_SUBMIT, 2);
        if (!strcmp(name, "std.mailbox.share"))
            return read_base(w, next) && record(w, e, BUILTIN, type, MAIL_SHARE, 3);
        return expression(w, next)
            && value(w, nodes[next].next, type_new(ck, TY_VIEW, TY_INT, 0), false)
            && record(w, e, BUILTIN, type, MAIL_MANY, 4);
    }
    if (!strcmp(name, "std.mailbox.valid"))
        return read_base(w, e->b) && record(w, e, BUILTIN, type, MAIL_VALID, 1);
    if (!strcmp(name, "std.mailbox.packets")) {
        uint32_t def = names_full(ck, "std.mailbox.Packet");
        if (!def || !packet_message(ck, type_of_def(ck, def)))
            return false;
        return expression(w, e->b) && transfer(w, e->b)
            && record(w, e, BUILTIN, type, SPLIT_MAILBOX, 1);
    }
    if (!strcmp(name, "std.clipboard.device.open")) {
        if (ck->ntype[e->b] == TY_NEVER)
            return interrupted(w, e, e->b, type, ck->sys_sig[b - 1], 0);
        return expression(w, e->b)
            && record(w, e, BUILTIN, type, CLIPBOARD_OPEN, wire_type(w, ck->ntype[e->b]));
    }
    if (sys_at(b)->special == SB_SPLIT) {
        uint32_t port = e->b;
        while (nodes[port].next)
            port = nodes[port].next;
        return expression(w, port) && transfer(w, port)
            && record(w, e, BUILTIN, type, SPLIT_MAILBOX, 1);
    }
    if (sys_at(b)->special == SB_CHANNEL) {
        uint32_t            depth = channel_depth(ck, e - nodes);
        uint32_t            t = ck->ntype[e - nodes];
        uint32_t            tx = ck->types[ck->types[t].a].a;
        bool                shared = !place_private(w->st, e - nodes) && depth <= SYS_CHANNEL_DEPTH;
        uint32_t            elem = ck->types[tx].a;
        unsigned            k = ck->types[elem].kind;
        const struct tinfo* layout = tinfo_get(w->st, elem, 0);
        if (layout->shape == SH_SIZED && packed_message(w, elem)) {
            if (depth > SYS_CHANNEL_DEPTH || layout->size > SYS_MSG_MAX - 8)
                return false;
            shared = true;
        }
        if (layout->shape == SH_FIXED && layout->size > SYS_MSG_MAX)
            shared = false;
        /* Loan checks require real handles, even between coroutines in
         * one cell. An unexported pair still has no outside waiter. */
        if (!shared && depth <= SYS_CHANNEL_DEPTH) {
            uint32_t base = k == TY_OPT ? ck->types[elem].a : elem;
            if (type_lendable(&ck->types[base]) || ck->types[base].kind == TY_PROGRAM)
                shared = true;
            if (k == TY_REC && has_handle(w->st, elem)) {
                uint32_t shape = 0;
                bool     checked = false;
                if (!record_roles(w, elem, &shape, &checked, false))
                    return false;
                for (; shape; shape >>= 2)
                    if ((shape & 3) == 3)
                        shared = true;
            }
        }
        if (!shared
            && (ck->types[elem].kind == TY_WCHAN || ck->types[elem].kind == TY_RCHAN
                || ck->types[elem].kind == TY_CELL || ck->types[elem].kind == TY_PROGRAM
                || type_lendable(&ck->types[elem])))
            return depth <= CO_CHANNEL_BYTES_MAX / 8 && record(w, e, LITERAL, INT, 0, depth)
                && record(w, e, BUILTIN, type, CHANNEL_PAIR, 1);
        if (!shared && elem != TY_INT) {
            if (slice_message(w->st, elem) && !has_handle(w->st, elem))
                return record(w, e, LITERAL, INT, 0, depth)
                    && record(w, e, BUILTIN, type, PACKED_CHANNEL, wire_type(w, elem));
            if (sized_message(w, elem))
                return depth <= CO_CHANNEL_BYTES_MAX / CO_CHANNEL_VBYTES
                    && record(w, e, LITERAL, INT, 0, depth)
                    && record(w, e, BUILTIN, type, SIZED_CHANNEL, wire_type(w, elem));
            if (ck->types[elem].kind == TY_ARR
                && (depth <= SYS_CHANNEL_DEPTH || ck->types[elem].a == TY_BYTE)
                && fixed_message(w, ck->types[elem].a))
                return record(w, e, LITERAL, INT, 0, depth)
                    && record(w, e, BUILTIN, type, ARRAY_CHANNEL, wire_type(w, elem));
            if (k == TY_REC && has_handle(w->st, elem)) {
                uint32_t            shape = 0;
                bool                checked = false;
                const struct tinfo* info = tinfo_get(w->st, elem, 0);
                if (info->shape != SH_FIXED || info->size > SYS_MSG_MAX || info->has_slice
                    || info->has_ref || !record_roles(w, elem, &shape, &checked, false))
                    return false;
                return record(w, e, LITERAL, INT, 0, depth)
                    && record(
                           w,
                           e,
                           BUILTIN,
                           type,
                           FIXED_CHANNEL,
                           shape * 65536ll + wire_type(w, elem));
            }
            if (k == TY_OPT
                && (ck->types[ck->types[elem].a].kind == TY_WCHAN
                    || ck->types[ck->types[elem].a].kind == TY_RCHAN
                    || ck->types[ck->types[elem].a].kind == TY_PROGRAM))
            {
                uint32_t base = ck->types[ck->types[elem].a].kind;
                uint32_t role = base == TY_WCHAN ? 5 : base == TY_RCHAN ? 6 : 7;
                return record(w, e, LITERAL, INT, 0, depth)
                    && record(
                           w, e, BUILTIN, type, FIXED_CHANNEL, role * 65536ll + wire_type(w, elem));
            }
            const struct tinfo* info = tinfo_get(w->st, elem, 0);
            if (info->shape != SH_FIXED || info->has_ref || info->has_handle || info->has_slice
                || !info->size || info->size > CO_CHANNEL_BYTES_MAX - 8)
                return false;
            return record(w, e, LITERAL, INT, 0, depth)
                && record(w, e, BUILTIN, type, FIXED_CHANNEL, wire_type(w, elem));
        }
        return depth <= CO_CHANNEL_BYTES_MAX / 8 && record(w, e, LITERAL, INT, 0, depth)
            && record(w, e, BUILTIN, type, shared ? WIRE_CHANNEL : CHANNEL_PAIR, 1);
    }
    if (!strcmp(name, "yield"))
        return record(w, e, BUILTIN, UNIT, YIELD_TASK, 0);
    if (!strcmp(name, "sendraw"))
        return send_raw(w, e);
    if (!strcmp(name, "std.mailbox.post")) {
        uint32_t t = ck->ntype[e->b], elem = ck->types[t].a;
        uint32_t value = nodes[e->b].next;
        return ck->types[t].kind == TY_WCHAN && !packed_message(w, elem) && expression(w, e->b)
            && expression(w, value) && transfer(w, value)
            && record_message(w, e, elem, type, POST_RECORD);
    }
    if (!strcmp(name, "send") || !strcmp(name, "recv")) {
        uint32_t t = ck->ntype[e->b];
        bool     send = !strcmp(name, "send");
        uint32_t value = nodes[e->b].next, elem = ck->types[t].a;
        if (ck->types[t].kind != (send ? TY_WCHAN : TY_RCHAN) || !expression(w, e->b)
            || (send && (!expression(w, value) || !transfer(w, value))))
            return false;
        if (elem == TY_INT)
            return record(w, e, BUILTIN, type, send ? SEND_WORD : RECV_WORD, send ? 2 : 1);
        if (byte_message(ck, elem)) {
            uint32_t dest = send ? wire_type(w, elem) : destination(w, e - nodes);
            return dest && record(w, e, BUILTIN, type, send ? SEND_BYTES : RECV_BYTES, dest);
        }
        if (ck->types[elem].kind == TY_ARR)
            return array_message(w, e, elem, type, send, send ? 0 : destination(w, e - nodes));
        if (sized_message(w, elem))
            return send ? record(w, e, BUILTIN, type, SEND_SIZED, wire_type(w, elem))
                        : receive_sized(w, e, elem, type, destination(w, e - nodes));
        if (!send && packed_message(w, elem))
            return receive_packed(w, e, elem, type, destination(w, e - nodes));
        return record_message(w, e, elem, type, send ? SEND_RECORD : RECV_RECORD);
    }
    if (sys_at(b)->special == SB_COMMIT) {
        uint32_t left = count_list(ck, e->b);
        if (!left)
            return false;
        for (uint32_t p = e->b; p; p = nodes[p].next) {
            uint32_t id = global_id(w, nodes[p].tok);
            if (!id || ck->defs[w->globals[id - 1]].kind != D_PERSIST
                || !record(w, e, COMMIT, UNIT, id, --left))
                return false;
        }
        return true;
    }
    if (sys_at(b)->special == SB_EMPTY)
        return type >= AGGREGATE && type != UNSUPPORTED
            && tinfo_get(w->st, w->types[type], 0)->shape == SH_FIXED
            && record(w, e, ZERO, type, 0, 0);
    if (sys_at(b)->special == SB_PUSH) {
        /* A nested push or trim in the value must complete before the
         * destination's end is read or its capacity checked. */
        uint32_t xs = e->b;
        uint32_t base = type_through(ck, ck->ntype[xs]);
        uint32_t arg = nodes[xs].next;
        uint32_t elem = ck->types[base].a;
        if (is_varsize(w->st, elem)) {
            bool      literal = nodes[arg].kind == N_CONS;
            enum kind member = wire_type(w, elem);
            if (!read_base(w, xs) || !record(w, e, BEGIN_PUSH, member, 0, base_type(w, xs)))
                return false;
            if (literal && ck->types[elem].kind == TY_OPT) {
                if (!record(w, e, LITERAL, BOOL, 0, 1) || !record(w, e, INIT_FIELD, BOOL, 1, member)
                    || !stack_record(w, arg, 0, 2, false, 0))
                    return false;
            } else if (!(literal ? stack_record(w, arg, 0, 0, true, 0)
                                 : value(w, arg, elem, false)))
                return false;
            return transfer(w, arg) && record(w, e, END_PUSH, type, !literal, base_type(w, xs));
        }
        return value(w, arg, elem, nodes[xs].kind != N_NAME) && transfer(w, arg) && read_base(w, xs)
            && record(w, e, PUSH, type, 0, base_type(w, xs));
    }
    if (sys_at(b)->special == SB_TRIM) {
        enum kind base = base_type(w, e->b);
        uint32_t  t = type_through(ck, ck->ntype[e->b]);
        if (has_handle(w->st, t)) {
            if (ck->types[t].kind == TY_BOUND) {
                /* A fixed buffer binding copies the length along with
                 * the elements. Evaluate its address once, release
                 * the snapshot, then clear the original length. */
                uint32_t ref = type_new(ck, TY_REF, t, 0);
                if (!address(w, e->b, ref) || w->ids + 2 > LOCALS)
                    return false;
                enum kind ptr = wire_type(w, ref);
                uint32_t  place = ++w->ids;
                uint32_t  tmp = ++w->ids;
                return record(w, e, LET, ptr, place, 0) && record(w, e, LOCAL, ptr, place, 0)
                    && record(w, e, DEREF, base, 0, ptr) && record(w, e, LET, base, tmp, 0)
                    && release_value(w, e, tmp, base) && record(w, e, LOCAL, ptr, place, 0)
                    && record(w, e, DEREF, base, 0, ptr) && record(w, e, TRIM, UNIT, 0, base);
            }
            uint32_t tmp = temporary(w, e->b);
            if (!tmp || !release_value(w, e, tmp, base) || !record(w, e, LOCAL, base, tmp, 0))
                return false;
        } else if (!read_base(w, e->b))
            return false;
        return record(w, e, TRIM, UNIT, 0, base);
    }
    if (sys_at(b)->special == SB_PRINT && print_is_literal(ck, e->b))
        return string_literal(w, e, e->b, true) && record(w, e, BUILTIN, UNIT, PUT, 1);
    if (!strcmp(name, "map")) {
        uint32_t h = e->b;
        while (nodes[h].next)
            h = nodes[h].next;
        enum intrinsic op =
            h == e->b ? MEM_MAP
            : ck->types[ck->ntype[e - nodes]].kind == TY_SLICE
                ? MEM_SLICE
                : MEM_VIEW;
        return expression(w, h) && record(w, e, BUILTIN, type, op, 1);
    }
    if (sys_at(b)->special == SB_LEND)
        return type == CAP && expression(w, e->b) && record(w, e, BUILTIN, CAP, LEND, 1);
    if (sys_at(b)->special == SB_DROP || sys_at(b)->special == SB_CLONE) {
        bool      drop = sys_at(b)->special == SB_DROP;
        enum kind arg = wire_type(w, ck->ntype[e->b]);
        if (drop && arg != CAP) {
            uint32_t tmp = temporary(w, e->b);
            return tmp && transfer(w, e->b) && release_value(w, e, tmp, arg);
        }
        return arg == CAP && expression(w, e->b)
            && record(w, e, BUILTIN, type, drop ? MEM_DROP : MEM_CLONE, 1)
            && (!drop || transfer(w, e->b));
    }
    static const char* const intrinsics[] = {
        [REPLICA_LIMITS] = "std.replica.limits",
        [REPLICA_RETIRE] = "std.replica.retire",
        [REPLICA_OPEN] = "std.replica.open",
        [REPLICA_FLUSH] = "std.replica.flush",
        [REPLICA_READ] = "std.replica.read",
        [REPLICA_WRITE] = "std.replica.write",
        [REPLICA_PUBLISH] = "std.replica.publish",
        [REPLICA_USAGE] = "std.replica.usage",
        [REPLICA_ROOT] = "std.replica.root",
        [KVTS_RESET] = "std.kvts.reset",
        [KVTS_INSERT] = "std.kvts.insert",
        [KVTS_BEGIN] = "std.kvts.begin",
        [KVTS_NEXT] = "std.kvts.next",
        [KVTS_SELECTED] = "std.kvts.selected",
        [KVTS_PULL] = "std.kvts.pull",
        [KVTS_SNAPSHOT] = "std.kvts.snapshot",
        [KVTS_FEED] = "std.kvts.feed",
        [KVTS_CANCEL] = "std.kvts.cancel",
        [REPLICA_ADAPT] = "std.replica.adapt",
        [REPLICA_IDENTIFY] = "std.replica.identify",
        [REPLICA_RESTRICT] = "std.replica.restrict",
        [REPLICA_SELECTED] = "std.replica.selected",
        [REPLICA_UNWATCH] = "std.replica.unwatch",
        [INSTANCE_CHANGES] = "std.instance.changes",
        [RECORD_MOUNT] = "recordmount",
        [RECORD_STAGE] = "recordstage",
        [RECORD_EDIT] = "recordedit",
        [RECORD_EDIT_READ] = "recordeditread",
        [RECORD_ADOPT] = "recordadopt",
        [RECORD_WRITE] = "recordwrite",
        [RECORD_READ] = "recordread",
        [RECORD_HASH] = "recordhash",
        [RECORD_HASH_STEP] = "recordhashstep",
        [RECORD_FINISH] = "recordfinish",
        [RECORD_PUBLISH] = "recordpublish",
        [RECORD_RETRY] = "recordretry",
        [RECORD_DROP] = "recorddrop",
        [RECORD_GRANT] = "recordgrant",
        [RECORD_MAP] = "recordmap",

        [MEM_CREATE] = "memcreate",
        [MEM_SIZE] = "memsize",
        [MEM_READ] = "memread",
        [MEM_WRITE] = "memwrite",
        [WALLTIME] = "walltime",
        [RANDOM_BYTES] = "randombytes",
        [ERASE_BYTES] = "erasebytes",
        [BLIT] = "std.blit",
        [HASH_BYTES] = "sha256",
        [AES_BYTES] = "std.crypto.aes",
        [GHASH_MUL] = "std.crypto.ghashmul",
        [READ_BYTES] = "load",
        [WRITE_BYTES] = "store",
        [ATOMIC_LOAD] = "std.atomic.load",
        [ATOMIC_STORE] = "std.atomic.store",
        [ATOMIC_ADD] = "std.atomic.add",
        [ATOMIC_SWAP] = "std.atomic.swap",
        [ATOMIC_CAS] = "std.atomic.cas",
        [ATOMIC_FENCE] = "std.atomic.fence"
    };
    for (enum intrinsic op = WALLTIME; op <= INSTANCE_CHANGES; op++) {
        if (!intrinsics[op] || strcmp(name, intrinsics[op]))
            continue;
        if (op == REPLICA_ADAPT && replica_control(w->em) == TY_ERR)
            return false;
        if (op >= READ_BYTES && op <= ATOMIC_CAS)
            return byte_access(w, e, op, type);
        uint32_t sig = ck->sys_sig[b - 1];
        if ((op == RANDOM_BYTES || op == ERASE_BYTES) && ck->ntype[e->b] == TY_NEVER)
            return interrupted(w, e, e->b, type, sig, 0);
        /* Record and replica primitives consume the grant even on refusal.
         * A name is given up after the call, another argument in its place. */
        bool     takes = op == RECORD_MOUNT || op == RECORD_MAP || op == REPLICA_ADAPT
                      || op == REPLICA_IDENTIFY || op == REPLICA_RESTRICT;
        bool     named = e->b && nodes[e->b].kind == N_NAME;
        uint32_t params = ck->types[sig].a;
        for (uint32_t p = e->b; p; p = nodes[p].next) {
            if (!params || !value(w, p, ck->types[params].a, nodes[p].next != 0))
                return false;
            if (takes && !named && p == e->b && !transfer(w, p))
                return false;
            params = ck->types[params].b;
        }
        return !params && record(w, e, BUILTIN, type, op, count_list(ck, e->b))
            && (!takes || !named || transfer(w, e->b));
    }
    uint32_t count = count_list(ck, e->b);
    bool     print = sys_at(b)->special == SB_PRINT;
    bool     write = !strcmp(name, "write");
    bool     quit = !strcmp(name, "exit");
    if (print || write || quit) {
        uint32_t end = divergent_argument(ck, e);
        if (end) {
            /* No output begins until every argument has completed. */
            for (uint32_t a = e->b; a != end; a = nodes[a].next)
                if (!body(w, a, true))
                    return false;
            return expression(w, end);
        }
    }
    for (uint32_t arg = e->b; arg; arg = nodes[arg].next) {
        uint32_t t = type_through(ck, ck->ntype[arg]);
        if (write || (print && !print_fn(type_scalar(ck, t)))) {
            if (!value(w, arg, type_new(ck, TY_SLICE, TY_BYTE, 0), false))
                return false;
        } else if (!(print ? read_base(w, arg) : expression(w, arg)))
            return false;
    }
    if (quit)
        return record(w, e, EXIT, UNIT, 0, 0);
    if (sys_at(b)->special == SB_CONV) {
        if (ck->types[ck->ntype[e->b]].kind == TY_ENUM
            || ck->types[ck->ntype[e->b]].kind == TY_PACKED)
            return record(w, e, FIELD, type, 1, base_type(w, e->b));
        enum kind source = wire_type(w, ck->ntype[e->b]);
        return source != UNSUPPORTED && record(w, e, INTEXT, type, 0, source);
    }
    /* As in lang/ccall.c xprint, evaluate every argument before formatting
     * the first one. A later argument may itself print or fail. */
    if (print && w->source_print)
        return prelude_print(w, e);
    if (print) {
        if (!record(w, e, BUILTIN, UNIT, PRINT_BEGIN, count))
            return false;
        for (uint32_t arg = e->b; arg; arg = nodes[arg].next) {
            uint32_t  t = type_through(ck, ck->ntype[arg]);
            enum kind k = print_fn(type_scalar(ck, t)) ? wire_type(w, t) : STR;
            if (k == UNSUPPORTED || !record(w, e, BUILTIN, UNIT, PRINT_ARG, k))
                return false;
        }
        return record(w, e, BUILTIN, UNIT, PRINT_END, 0);
    }
    enum intrinsic op;
    if (write)
        op = PUT;
    else if (!strcmp(name, "cpuHz"))
        op = HZ;
    else if (!strcmp(name, "cpuTicks"))
        op = TICKS;
    else if (!strcmp(name, "monotime"))
        op = CLOCK_READ;
    else if (!strcmp(name, "nop"))
        op = NOP;
    else
        return false;
    return record(w, e, BUILTIN, type, op, count);
}

static bool branch_value(struct writer* w, uint32_t n, uint32_t t);
static bool condition(struct writer* w, uint32_t n);

/* Like lang/ccall.c xinline and xblock_call, expand the concrete instance
 * where called. A callback's parameters follow its captured slots. An
 * ordinary function's parameters start at one in a fresh scope. */
static bool inline_call(struct writer* w, uint32_t n, uint32_t g, const struct closure* captured) {
    struct checker*     ck = w->ck;
    const struct node*  nodes = ck->u->nodes;
    const struct gnode* gn = &ck->gnodes[g];
    uint32_t            source = captured ? gn->def : ck->defs[gn->def].node;
    uint32_t            sig = captured ? captured->signature : ck->defs[gn->def].type;
    if (w->inline_depth == PARSE_DEPTH_MAX || (!captured && nodes[source].flags))
        return false;
    uint32_t slots[LOCALS + 1] = { 0 };
    uint32_t depth = captured ? captured->depth : 0;
    if (captured)
        memcpy(slots, captured->local, (depth + 1) * sizeof *slots);
    uint32_t list = ck->types[sig].a, nb = 0;
    /* walk_block reserves a position even in a nullary callback. A
     * nested block's parameters follow that position. */
    if (captured && !list && !nodes[source].a) {
        if (depth == LOCALS)
            return false;
        depth++;
    }
    uint32_t params[FN_PARAMS_MAX], types[FN_PARAMS_MAX], positions[FN_PARAMS_MAX];
    uint32_t copies[FN_PARAMS_MAX];
    uint32_t count = 0, p = nodes[source].a;
    for (uint32_t a = nodes[n].b; a; a = nodes[a].next, p = nodes[p].next) {
        if (!list || depth == LOCALS)
            return false;
        uint32_t t = ck->types[list].a;
        bool     block = ck->types[t].kind == TY_FN;
        if (!captured)
            t = type_subst(ck, t, gn->bindings);
        list = ck->types[list].b;
        depth++;
        if (block) {
            if (nb == gn->nblocks || w->ids == LOCALS)
                return false;
            slots[depth] = ++w->ids;
            w->blocks[w->ids] = (struct closure){
                .graph = gn->blocks[nb++],
                .signature = t,
                .depth = w->depth,
                .local = w->local,
                .statement = w->statement,
                .outermost = !w->inline_depth || w->return_from
            };
            continue;
        }
        if (count == FN_PARAMS_MAX || !value(w, a, t, true)
            || (!type_borrows(ck, t) && !transfer(w, a)))
            return false;
        params[count] = p ? p : source; /* the implicit it */
        types[count] = t;
        copies[count] = copy_slot(w, a);
        positions[count++] = depth;
    }
    if (list || nb != gn->nblocks)
        return false;
    uint32_t  saved = w->instance, saved_top = w->top, statement = w->statement;
    uint32_t* local = w->local;
    uint32_t  mark = w->depth;
    bool      nonlocal = w->return_from;
    if (!captured)
        check_instance(ck, g);
    uint32_t base = w->base;
    w->base += w->st->ginfo[saved].need;
    w->instance = g;
    struct inline_frame frame = { w->caller, w->local, w->depth, w->inline_floor };
    w->caller = &frame;
    w->inline_depth++;
    w->top = captured ? 0 : nodes[source].c;
    w->statement = captured ? captured->statement : 1;
    w->return_from = captured && captured->outermost;
    w->local = slots;
    w->depth = depth;
    uint32_t result = type_results(ck, ck->types[sig].b);
    if (!captured)
        result = type_subst(ck, result, gn->bindings);
    uint32_t code = captured ? source : nodes[source].c;
    uint32_t outer_result = w->inline_result;
    uint32_t floor = w->inline_floor;
    uint32_t prepared = w->inline_prepared;
    w->inline_prepared = w->nprepared;
    w->inline_result = result;
    /* Captured slots remain owned by their lexical frame. Parameters
     * belong to this invocation and leave with its local bindings. */
    w->inline_floor = captured ? captured->depth : 0;
    /* The first argument was pushed first. All have run, so copy what
     * the call could change or the callee writes (lang/roots.c
     * arg_copied). Only a function
     * that is also started has stacks for its parameters. */
    while (count) {
        count--;
        uint32_t param = params[count];
        uint32_t dest = destination(w, param);
        if (!dest)
            dest = copies[count];
        enum kind type = wire_type(w, types[count]);
        if (w->ids == LOCALS || (dest && !record(w, &nodes[param], COPY, type, dest, type)))
            return false;
        slots[positions[count]] = ++w->ids;
        w->declared[w->ids] = type;
        w->destination[w->ids] = dest;
        if (!record(w, &nodes[param], LET, type, w->ids, 0)
            || (!type_borrows(ck, types[count]) && !retain(w, &nodes[param], w->ids)))
            return false;
    }
    if (!record(w, &nodes[n], INLINE_SCOPE, wire_type(w, result), 0, 0)
        || !(
            nodes[code].kind == N_BLOCK
                ? block(w, code, result, 0, true)
                : branch_value(w, code, result))
        || (ck->ntype[code] != TY_NEVER && !release(w, &nodes[n], w->inline_floor, result))
        || !record(w, &nodes[n], END_INLINE, UNIT, 0, 0))
        return false;
    w->inline_result = outer_result;
    w->inline_floor = floor;
    w->inline_prepared = prepared;
    w->instance = saved;
    w->base = base;
    w->caller = frame.parent;
    w->inline_depth--;
    w->top = saved_top;
    w->statement = statement;
    w->return_from = nonlocal;
    w->local = local;
    w->depth = mark;
    /* A nested call can instantiate the same generic definition again
     * with different argument types. Restore its caller's typed nodes. */
    while (saved && ck->gnodes[saved].kind == G_BLOCK)
        saved = ck->gnodes[saved].lexical;
    if (saved && ck->gnodes[saved].nblocks)
        check_instance(ck, saved);
    return true;
}

/* Once every operand has run, copy the arguments the call could change or its
 * callee writes (lang/roots.c arg_copied). They lie on the value stack as the types of
 * their parameters, so set the later ones aside to reach each. */
static bool copy_arguments(
    struct writer* w, const uint32_t* args, const enum kind* types, uint32_t count) {
    const struct node* nodes = w->ck->u->nodes;
    uint32_t           ids[FN_PARAMS_MAX], first = 0;
    while (first < count && !copy_slot(w, args[first]))
        first++;
    for (uint32_t i = count; i > first; i--) {
        uint32_t  a = args[i - 1], dest = copy_slot(w, a);
        enum kind type = types[i - 1];
        if (w->ids == LOCALS || (dest && !record(w, &nodes[a], COPY, type, dest, type)))
            return false;
        ids[i - 1] = ++w->ids;
        w->declared[w->ids] = type;
        w->destination[w->ids] = dest;
        if (!record(w, &nodes[a], LET, type, w->ids, 0))
            return false;
    }
    for (uint32_t i = first; i < count; i++) {
        if (!record(w, &nodes[args[i]], LOCAL, types[i], ids[i], 0))
            return false;
    }
    return true;
}

static bool direct(
    struct writer*     w,
    const struct node* e,
    uint32_t           d,
    uint32_t           g,
    enum kind          type,
    enum op            op,
    uint64_t           shape) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           id = callee(w, d, g);
    if (!id)
        return false;
    if (op == SPAWN_CELL) {
        w->child[id - 1] = true;
        if (w->last_child < id)
            w->last_child = id;
    }
    uint32_t  list = ck->types[ck->defs[d].type].a;
    uint32_t  args[FN_PARAMS_MAX], count = 0;
    enum kind types[FN_PARAMS_MAX];
    uint64_t  kinds = shape;
    for (uint32_t arg = e->b; arg; arg = nodes[arg].next, kinds >>= 4) {
        if (!list || count == FN_PARAMS_MAX)
            return false;
        uint32_t pt = ck->types[list].a;
        if (g)
            pt = type_subst(ck, pt, ck->gnodes[g].bindings);
        /* Even the last value argument needs a private copy. The
         * callee can write through another argument, a global, or
         * a view of its own parameter. A borrow still aliases. */
        bool capture = op == CALL || nodes[arg].next != 0;
        if (!value(w, arg, pt, capture) || (!type_borrows(ck, pt) && !transfer(w, arg))
            || (op == SPAWN_CELL && (kinds & 15) == 15 && !outgoing(w, e, pt, id)))
            return false;
        args[count] = arg;
        types[count++] = wire_type(w, pt);
        list = ck->types[list].b;
    }
    return !list && copy_arguments(w, args, types, count)
        && record(w, e, op, type, id, count + 16 * shape);
}

/* The target may be a dynamic prog value. Supply the expected
 * structural hash independently. The name and optional bindings have
 * their fixed ABI widths, including NUL. Only Bedrock maps these names
 * to the target program's published namespace numbers. */
static bool spawn_program(struct writer* w, uint32_t n) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    const struct node* e = &nodes[n];
    uint32_t           call = e->a, head = nodes[call].a, word = spawn_name_node(ck, n);
    uint32_t           end = word ? nodes[word].next : nodes[call].b;
    uint32_t           arg = ck->types[ck->ntype[head]].a;
    const struct type* ty = &ck->types[arg];
    uint64_t           direction = 0;
    enum kind          kind = UNIT;
    if (ty->kind == TY_WCHAN || ty->kind == TY_RCHAN)
        direction = ty->kind == TY_WCHAN ? 1 : 2;
    else if (arg != TY_UNIT) {
        if (!value_argument(w, arg, &direction))
            return false;
        kind = wire_type(w, arg);
    }
    if (!!end != !!direction)
        return false;
    uint8_t metadata[32 + SYS_SPAWN_WORD_MAX + SYS_NAMESPACE_SLOTS * SYS_NAMESPACE_NAME] = { 0 };
    if (hash_boot_type(w->hs, ck, arg, metadata) != HASH_OK)
        return false;
    if (word) {
        uint32_t tok = nodes[word].tok, len = tok_len(ck, tok);
        if (len < 2 || len - 2 >= SYS_SPAWN_WORD_MAX)
            return false;
        memcpy(metadata + 32, tok_text(ck, tok) + 1, len - 2);
    }
    uint32_t size = 32 + SYS_SPAWN_WORD_MAX;
    for (uint32_t p = e->b; p; p = nodes[p].next) {
        uint32_t tok = nodes[p].tok, len = tok_len(ck, tok);
        if (len >= SYS_NAMESPACE_NAME || size + SYS_NAMESPACE_NAME > sizeof metadata)
            return false;
        memcpy(metadata + size, tok_text(ck, tok), len);
        size += SYS_NAMESPACE_NAME;
    }
    bool prepared = ck->types[ck->ntype[head]].kind == TY_PROGRAM;
    return expression(w, head) && text(w, e, STRING, STR, metadata, size)
        && (!end || (value(w, end, arg, false) && transfer(w, end)))
        && record(
               w,
               e,
               prepared ? SPAWN_PREPARED : SPAWN_PROG,
               wire_type(w, ck->ntype[n]),
               kind,
               direction);
}

/* The low nibble holds the argument count. Each following nibble
 * describes one checked boot argument, in declaration order.
 * A spawned function starts at a checked entry ordinal,
 * never a function address supplied in a message. */
static bool spawn_task(struct writer* w, uint32_t n) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    uint32_t           g = ck->ninst[n];
    if (!g || ck->gnodes[g].nblocks)
        return false;
    struct node call = ck->u->nodes[e->a];
    if (call.kind != N_CALL && call.kind != N_NAME)
        return false;
    bool     cell = (e->flags & NF_SPAWN_KIND) == NF_SPAWN_CELL;
    uint64_t shape = 0;
    uint32_t shift = 0;
    if (cell) {
        if (g == w->graph[0])
            return false;
        if (w->named[g]) {
            char word[SYS_SPAWN_WORD_MAX] = { 0 };
            if (roots_spawn_word(w->em, n, g, word) != 1
                || !text(w, e, STRING, STR, (const uint8_t*)word, sizeof word))
                return false;
            uint32_t given = spawn_name_node(ck, n);
            if (given)
                call.b = ck->u->nodes[given].next;
            shape = UINT64_C(1) << 32; /* name after eight argument kinds */
        }
    } else if ((e->flags & NF_SPAWN_KIND) != NF_SPAWN_CORO)
        return false;
    if (!cell) {
        uint32_t end = divergent_argument(ck, &call);
        if (end)
            return interrupted(w, &call, end, CAP, ck->defs[ck->gnodes[g].def].type, g);
    }
    const struct node* fn = &call;
    uint32_t           result = ck->types[ck->ntype[n]].a;
    bool               hidden =
        !cell
        && (ck->types[result].kind == TY_REC || ck->types[result].kind == TY_OPT
            || ck->types[result].kind == TY_TUPLE || ck->types[result].kind == TY_ENUM);
    uint32_t slots = count_list(ck, fn->b);
    bool     aggregate = false;
    if (slots > (hidden ? 7u : 8u))
        return false;
    for (uint32_t a = fn->b; a; a = ck->u->nodes[a].next, shift += 4) {
        uint32_t t = ck->ntype[a];
        if (wire_type(w, t) == INT)
            continue;
        if (!cell) {
            enum kind arg = wire_type(w, t);
            if (arg == STR && ck->u->nodes[a].kind == N_STR) {
                if (++slots > (hidden ? 7u : 8u))
                    return false;
                continue;
            }
            if (arg >= AGGREGATE && arg != UNSUPPORTED) {
                const struct tinfo* info = tinfo_get(w->st, t, 0);
                if (info->shape == SH_FIXED && !info->has_root && !info->has_slice && info->size)
                    continue;
                if (info->shape == SH_SIZED && ck->types[t].kind == TY_REC && !info->has_ref
                    && !info->has_slice && !info->any_link)
                    continue;
            }
            if (arg != CAP && arg != BOOL && arg != BYTE && arg != I32 && !(arg >= I8 && arg <= U64)
                && ck->types[t].kind != TY_ARR)
                return false;
            continue;
        }
        /* Capability nibbles match Bedrock's first event. */
        const struct type* item = &ck->types[t];
        uint64_t           kind;
        if (item->kind == TY_WCHAN)
            kind = SYS_ENTRY_WRITER;
        else if (item->kind == TY_RCHAN)
            kind = SYS_ENTRY_READER;
        else if (item->kind == TY_CAP && item->a == CAP_MEMORY)
            kind = SYS_OBJ_MEMORY;
        else if (item->kind == TY_CAP && item->a == CAP_SPACE)
            kind = SYS_OBJ_SPACE;
        else if (item->kind == TY_CAP && item->a == CAP_MAILBOX)
            kind = SYS_OBJ_CHANNEL;
        else if (item->kind == TY_CELL)
            kind = SYS_OBJ_CELL;
        else if (item->kind == TY_PROGRAM)
            kind = SYS_OBJ_PROGRAM;
        else if (wire_type(w, t) == U32)
            kind = 12;
        else if (wire_type(w, t) == BYTE)
            kind = 11; /* byte, distinct from SYS_OBJ_PROGRAM */
        else if (wire_type(w, t) == BOOL)
            kind = 14;
        else if (
            !aggregate && (item->kind == TY_REC || (item->kind == TY_FIX && item->a == TY_BYTE)))
        {
            const struct tinfo* info = tinfo_get(w->st, t, 0);
            if (info->shape != SH_FIXED || info->has_ref || info->has_slice
                || info->size > SYS_MSG_MAX - (slots - 1) * 8)
                return false;
            aggregate = true;
            kind = 15;
        } else
            return false;
        shape |= kind << shift;
    }
    return direct(
        w, fn, ck->gnodes[g].def, g, wire_type(w, ck->ntype[n]), cell ? SPAWN_CELL : SPAWN, shape);
}

static bool placed_result(struct writer* w, uint32_t t) {
    struct checker* ck = w->ck;
    return slice_message(w->st, t)
        || (ck->types[t].kind == TY_OPT && ck->types[ck->types[t].a].kind == TY_ARR);
}

static bool wait_task(struct writer* w, const struct node* e, uint32_t arg, enum kind type) {
    const struct type* task = &w->ck->types[w->ck->ntype[arg]];
    if (type_lendable(task))
        return type == UNIT && expression(w, arg) && record(w, e, BUILTIN, UNIT, WAIT_LOAN, 1);
    if (task->kind == TY_CELL)
        return expression(w, arg) && record(w, e, BUILTIN, type, WAIT_CELL, 1);
    if (task->kind == TY_TASK && placed_result(w, task->a)) {
        uint32_t dest = destination(w, e - w->ck->u->nodes);
        return dest && expression(w, arg)
            && record(w, e, BUILTIN, type, WAIT_TASK, dest * 65536u + wire_type(w, task->a));
    }
    if (task->kind == TY_TASK && w->ck->types[task->a].kind == TY_TUPLE) {
        uint64_t slots = tuple_slots(w, arg, false);
        return slots && expression(w, arg) && record(w, e, BUILTIN, type, WAIT_TASK, slots);
    }
    return task->kind == TY_TASK && wire_type(w, w->ck->ntype[arg]) == CAP
        && w->ck->types[task->a].kind != TY_ARR && expression(w, arg)
        && record(w, e, BUILTIN, type, WAIT_TASK, 1);
}

static bool call(struct writer* w, uint32_t n, enum kind type) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    const struct node* e = &nodes[n];
    uint32_t           b = builtin_of(ck, n);
    if (b && w->program)
        return builtin(w, e, b, type);
    if (b) {
        const char* name = sys_at(b)->name;
        if (!e->b || nodes[e->b].next)
            return false;
        if (!strcmp(name, "write") && nodes[e->b].kind == N_STR) {
            uint8_t  bytes[8];
            uint32_t count = str_decode(ck, e->b, bytes, sizeof bytes);
            if (!count || count > sizeof bytes)
                return false;
            uint64_t value = 0;
            for (uint32_t i = 0; i < count; i++)
                value |= (uint64_t)bytes[i] << (8 * i);
            return record(w, e, WRITE, UNIT, count, value);
        }
        if (!strcmp(name, "exit"))
            return expression(w, e->b) && record(w, e, EXIT, UNIT, 0, 0);
        enum kind source = wire_type(w, ck->ntype[e->b]);
        return !strcmp(name, "int") && (source == I32 || source == BYTE) && expression(w, e->b)
            && record(w, e, INTEXT, INT, 0, source);
    }
    if (w->program && tok_is(ck, nodes[e->a].tok, "Some") && !ck->u->toks[nodes[e->a].tok].qual)
        return some(w, e->b, ck->ntype[n]);
    uint32_t slot = ck->u->tok_local[nodes[e->a].tok];
    if (slot && w->program) {
        if (slot > w->depth || !w->local[slot])
            return false;
        const struct closure* captured = &w->blocks[w->local[slot]];
        return captured->graph && inline_call(w, n, captured->graph, captured);
    }
    uint32_t d = names_lookup(ck, nodes[e->a].tok);
    if (!d || ck->defs[d].kind != D_FN || !ck->defs[d].in_prog)
        return false;
    /* Discover the direct-call graph from the root. The checker includes
     * implicit printer functions too. Those are handled by BUILTIN. */
    uint32_t g = w->program ? ck->ninst[n] : 0;
    if (w->program && (!g || ck->gnodes[g].kind != G_FN))
        return false;
    if (g && ck->gnodes[g].nblocks)
        return inline_call(w, n, g, NULL);
    if (w->program) {
        uint32_t end = divergent_argument(ck, e);
        if (end)
            return interrupted(w, e, end, type, ck->defs[d].type, g);
    }
    return direct(w, e, d, g, type, CALL, 0);
}

static bool body(struct writer* w, uint32_t n, bool discard) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    /* A fixed-size push evaluates the element before the buffer.
     * If it never returns there is no address or reference to discard. */
    if (w->program && discard && e->kind == N_CALL) {
        uint32_t b = builtin_of(ck, n);
        if (b && sys_at(b)->special == SB_PUSH) {
            uint32_t arg = ck->u->nodes[e->b].next;
            uint32_t base = type_through(ck, ck->ntype[e->b]);
            if (ck->ntype[arg] == TY_NEVER && !is_varsize(w->st, ck->types[base].a))
                return expression(w, arg);
        }
    }
    /* A discarded integer block may end in a batched nop, which
     * leaves no result for a DROP outside the block. Likewise a
     * discarded final push need not produce its reference. */
    if (discard && e->kind == N_BLOCK
        && (ck->ntype[n] == TY_INT || (w->program && ck->types[ck->ntype[n]].kind == TY_REF)))
        return block(w, n, TY_UNIT, 0, false);
    if (!expression(w, n))
        return false;
    return !discard || wire_type(w, ck->ntype[n]) == UNIT || record(w, e, DROP, UNIT, 0, 0);
}

static bool binary(struct writer* w, const struct node* e, enum kind type) {
    uint8_t k = w->ck->u->toks[e->tok].kind;
    if (!expression(w, e->a))
        return false;
    if (w->program && type_is_tag_only(w->ck, w->ck->ntype[e->a])) {
        enum kind tag = wire_type(w, type_enum_tag(w->ck, w->ck->ntype[e->a]));
        return (k == T_EQEQ || k == T_NE) && record(w, e, FIELD, tag, 1, base_type(w, e->a))
            && expression(w, e->b) && record(w, e, FIELD, tag, 1, base_type(w, e->b))
            && record(w, e, k == T_EQEQ ? EQ : NE, BOOL, 0, 0);
    }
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
            if (!w->program && type != INT)
                return false;
            op = ADD;
            break;
        case T_MINUS:   op = SUB; break;
        case T_STAR:    op = MUL; break;
        case T_SLASH:   op = DIV; break;
        case T_PERCENT: op = REM; break;
        case T_AMP:     op = BITAND; break;
        case T_BAR:     op = BITOR; break;
        case T_CARET:   op = BITXOR; break;
        case T_SHL:     op = SHL; break;
        case T_SHR:     op = SHR; break;
        case T_EQEQ:    op = EQ; break;
        case T_NE:      op = NE; break;
        case T_LT:      op = LT; break;
        case T_LE:      op = LE; break;
        case T_GT:      op = GT; break;
        case T_GE:      op = GE; break;
        default:        return false;
    }
    if (op >= SUB && !w->program)
        return false;
    return expression(w, e->b) && record(w, e, op, type, 0, 0);
}

/* lang/ccall.c run_emit: push adjacent calls whose result is ignored.
 * Only immutable literal data can be queued until the doorbell. */
static enum intrinsic pushable(struct writer* w, uint32_t n, bool keep_last) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    if (!w->program || e->kind != N_CALL || (keep_last && !e->next))
        return 0;
    uint32_t b = builtin_of(ck, n);
    if (!b)
        return 0;
    const char* name = sys_at(b)->name;
    if (!strcmp(name, "nop"))
        return PUSH_NOP;
    if ((!strcmp(name, "write") && str_literal_tok(ck, e->b))
        || (!strcmp(name, "print") && print_is_literal(ck, e->b)))
        return PUSH_WRITE;
    return 0;
}

static bool block(struct writer* w, uint32_t n, uint32_t result, uint32_t dest, bool callback) {
    const struct node* nodes = w->ck->u->nodes;
    uint32_t           mark = w->depth;
    uint32_t           i = 0;
    uint32_t           returns = 0;
    bool               discard = result == TY_UNIT;
    /* Inline callbacks carry their result here, even when the checker
     * checked the statements directly and left the block untyped. */
    bool keep_last = !discard && (result || w->ck->ntype[n] == TY_INT);
    if (discard)
        result = 0;
    for (uint32_t s = nodes[n].b; s; s = nodes[s].next) {
        i++;
        if (n == w->top)
            w->statement = i;
        /* An early local return in a one-armed if makes the remaining
         * statements its else arm. This gives both paths the callback's
         * result type, including any implicit conversions. */
        if (callback && !w->inline_depth && result && nodes[s].kind == N_IF && !nodes[s].c
            && nodes[s].next)
        {
            uint32_t yes = nodes[s].b;
            bool     nested = nodes[yes].kind == N_BLOCK;
            uint32_t tail = nested ? nodes[yes].b : yes;
            while (nodes[tail].next)
                tail = nodes[tail].next;
            if (nodes[tail].kind == N_RETURN && !nodes[tail].b) {
                if (!condition(w, nodes[s].a)
                    || !record(w, &nodes[s], IF, wire_type(w, result), 0, 0)
                    || !(
                        nested ? block(w, yes, result, 0, true)
                               : (!nodes[yes].a || branch_value(w, nodes[yes].a, result)))
                    || !record(w, &nodes[s], ELSE, UNIT, 0, 0))
                    return false;
                returns++;
                continue;
            }
        }
        if (pushable(w, s, keep_last) && pushable(w, nodes[s].next, keep_last)) {
            for (;;) {
                enum intrinsic push = pushable(w, s, keep_last);
                if (push == PUSH_WRITE && !string_literal(w, &nodes[s], nodes[s].b, true))
                    return false;
                if (!record(w, &nodes[s], BUILTIN, UNIT, push, push == PUSH_WRITE))
                    return false;
                if (!pushable(w, nodes[s].next, keep_last))
                    break;
                s = nodes[s].next;
                i++;
            }
            if (!record(w, &nodes[s], BUILTIN, UNIT, FLUSH, 0))
                return false;
        } else if (dest && !nodes[s].next) {
            if (!place_value(w, s, dest) || !transfer(w, s))
                return false;
        } else if (result && !nodes[s].next) {
            if (callback && !w->inline_depth && nodes[s].kind == N_RETURN && !nodes[s].b) {
                if (nodes[s].a && !branch_value(w, nodes[s].a, result))
                    return false;
            } else if (!branch_value(w, s, result))
                return false;
        } else if (
            !body(w, s, discard || nodes[s].next != 0)
            || (!discard && !nodes[s].next && !transfer(w, s)))
        {
            return false;
        }
    }
    for (uint32_t i = 0; i < returns; i++)
        if (!record(w, &nodes[n], END_IF, UNIT, 0, 0))
            return false;
    /* An implicit array-to-slice return lends the caller's storage.
     * The body still has the array type until value forms the slice. */
    uint32_t outgoing = result ? result : w->ck->ntype[n];
    if (!w->inline_depth && n == w->top && type_is_reference(w->ck, w->result))
        outgoing = 0;
    if (w->ck->ntype[n] != TY_NEVER && !release(w, &nodes[n], mark, dest || discard ? 0 : outgoing))
        return false;
    return leave(w, n, mark);
}

/* For a sized iterable remember the starting upper bound, but read
 * each element at its turn. A trim can end the loop early. Keep an
 * address into a fixed array rather than copying the whole array. */
static bool read_iterable(
    struct writer* w, const struct node* e, enum kind t, uint32_t base, enum kind ptr) {
    if (!base)
        return read_base(w, e->a);
    if (ptr == UNIT)
        return record(w, e, LOCAL, t, base, 0);
    return record(w, e, LOCAL, ptr, base, 0) && record(w, e, DEREF, t, 0, ptr);
}

static bool iterate(struct writer* w, const struct node* e) {
    struct checker*    ck = w->ck;
    const struct node* iterable = &ck->u->nodes[e->a];
    uint32_t           t = type_through(ck, ck->ntype[e->a]);
    if (!type_is_sized(ck, t) || w->ids + 2 > LOCALS)
        return false;
    uint32_t elem = ck->types[t].a;
    uint32_t base = 0;
    uint32_t slot = ck->u->tok_local[iterable->tok];
    if (iterable->kind == N_NAME && slot && slot <= w->depth && ck->ntype[e->a] == t
        && ck->types[t].kind != TY_VIEW)
        base = w->local[slot];
    /* A bounded buffer embedded in a record is mutable in place. Hold
     * the address once, then read the current length and item at every
     * turn, as for a local buffer. */
    enum kind ptr = UNIT;
    if (!base && ck->types[t].kind == TY_BOUND
        && (iterable->kind == N_NAME || iterable->kind == N_FIELD || iterable->kind == N_INDEX))
    {
        uint32_t ref = type_new(ck, TY_REF, t, 0);
        ptr = wire_type(w, ref);
        if (!address(w, e->a, ref) || w->ids + 2 > LOCALS)
            return false;
        base = ++w->ids;
        if (!record(w, e, LET, ptr, base, 0))
            return false;
    }
    /* A named global slice can change address and length in the loop.
     * Leave base zero to reload the descriptor at each use. */
    uint32_t def =
        !base && iterable->kind == N_NAME && ck->types[t].kind == TY_SLICE
            ? names_lookup(ck, iterable->tok)
            : 0;
    if (!base && (!def || ck->defs[def].kind != D_GLOBAL)) {
        /* LET owns a counted value below. Only a borrow needs a
         * separate temporary for the result of a choice or block. */
        bool counted = ck->types[ck->ntype[e->a]].kind == TY_BOUND;
        if (!(counted ? expression(w, e->a) : read_base(w, e->a)))
            return false;
        if (ck->types[t].kind == TY_FIX) {
            uint32_t view = type_new(ck, TY_VIEW, elem, 0);
            if (!record(w, e, SLICE, wire_type(w, view), 1, wire_type(w, t)))
                return false;
            t = view;
        }
        if (w->ids + 2 > LOCALS)
            return false;
        base = ++w->ids;
        if (!record(w, e, LET, wire_type(w, t), base, 0))
            return false;
    }
    enum kind type = wire_type(w, t);
    uint32_t  index = ++w->ids;
    uint32_t  imm = type == STR ? 0 : type;
    if (!record(w, e, LITERAL, INT, 0, 0) || !read_iterable(w, e, type, base, ptr)
        || !record(w, e, LEN, INT, 0, imm) || !record(w, e, FOR, INT, index, 0))
        return false;
    if (ck->types[t].kind != TY_VIEW && ck->types[t].kind != TY_FIX
        && (!record(w, e, LOCAL, INT, index, 0) || !read_iterable(w, e, type, base, ptr)
            || !record(w, e, LEN, INT, 0, imm) || !record(w, e, GE, BOOL, 0, 0)
            || !record(w, e, IF, UNIT, 0, 0) || !record(w, e, BREAK, UNIT, 0, 0)
            || !record(w, e, ELSE, UNIT, 0, 0) || !record(w, e, END_IF, UNIT, 0, 0)))
        return false;
    uint32_t dest = destination(w, (uint32_t)(e - ck->u->nodes));
    return record(w, e, LOCAL, INT, index, 0) && read_iterable(w, e, type, base, ptr)
        && record(w, e, LOAD, wire_type(w, elem), 0, imm)
        && (!dest || record(w, e, COPY, wire_type(w, elem), dest, wire_type(w, elem)))
        && record_binding(w, e, LET, wire_type(w, elem));
}

static bool branch_value(struct writer* w, uint32_t n, uint32_t t) {
    return wire_type(w, t) == UNIT ? body(w, n, true) : value(w, n, t, false) && transfer(w, n);
}

/* An arm can supply the payload of an implicit Some. Materialize
 * its tag and copy its variable tail in the selected destination,
 * just as for an explicit constructor. A return needs no destination. */
static bool arm_value(struct writer* w, uint32_t n, uint32_t want, uint32_t dest) {
    struct checker* ck = w->ck;
    uint32_t        t = ck->ntype[n];
    if (!dest || t == TY_NEVER)
        return branch_value(w, n, want);
    if (ck->types[want].kind == TY_OPT && ck->types[want].a == t) {
        const struct node* e = &ck->u->nodes[n];
        enum kind          type = wire_type(w, want);
        return record(w, e, BEGIN_MAKE, type, dest, 0) && record(w, e, LITERAL, BOOL, 0, 1)
            && record(w, e, INIT_FIELD, BOOL, 1, type) && stack_field(w, n, t, type, 2)
            && record(w, e, END_MAKE, type, 0, 0);
    }
    return place_value(w, n, dest);
}

/* An ignored NOP in a loop of NOPs is pushed for each iteration. A
 * single flush follows the loop. Reading the NOP forces a sync call. */
static bool loop(struct writer* w, const struct node* e) {
    const struct node* nodes = w->ck->u->nodes;
    uint32_t           mark = w->depth;
    uint32_t           block = e->kind == N_LOOP ? e->a : e->b;
    bool               receive =
        e->kind == N_FOR && w->program && w->ck->types[w->ck->ntype[e->a]].kind == TY_RCHAN;
    bool counted = e->kind == N_FOR && !receive;
    /* Counted bounds are evaluated before FOR. A jump in a bound
     * still targets the enclosing loop and uses its cleanup mark. */
    if (counted) {
        const struct node* range = &nodes[e->a];
        if (range->kind != N_RANGE) {
            if (!w->program || !iterate(w, e))
                return false;
        } else if (
            !expression(w, range->a) || !expression(w, range->b) || !record_binding(w, e, FOR, INT))
            return false;
    }
    /* A while condition may itself break or continue. Its cleanup
     * starts at the loop, leaving enclosing owners and borrows live. */
    uint32_t saved = w->loop_mark;
    uint32_t prepared = w->loop_prepared;
    w->loop_prepared = w->nprepared;
    w->loop_mark = mark;
    if (receive) {
        uint32_t  elem = w->ck->types[w->ck->ntype[e->a]].a;
        uint32_t  opt = type_new(w->ck, TY_OPT, elem, 0);
        enum kind t = wire_type(w, opt), item = wire_type(w, elem);
        if (w->ids + 2 > LOCALS)
            return false;
        uint32_t tmp = ++w->ids;
        if (!record(w, e, LOOP, UNIT, 0, 0) || !expression(w, e->a)
            || !(
                elem == TY_INT ? record(w, e, BUILTIN, t, RECV_WORD, 1)
                : byte_message(w->ck, elem)
                    ? (destination(w, e - nodes)
                       && record(w, e, BUILTIN, t, RECV_BYTES, destination(w, e - nodes)))
                : w->ck->types[elem].kind == TY_ARR
                    ? array_message(w, e, elem, t, false, destination(w, e - nodes))
                : packed_message(w, elem) ? receive_packed(w, e, elem, t, destination(w, e - nodes))
                : sized_message(w, elem)
                    ? receive_sized(w, e, elem, t, destination(w, e - nodes))
                    : record_message(w, e, elem, t, RECV_RECORD))
            || !record(w, e, LET, t, tmp, 0) || !record(w, e, LOCAL, t, tmp, 0)
            || !record(w, e, FIELD, BOOL, 1, t) || !record(w, e, LOOP_COND, UNIT, 0, 0)
            || !record(w, e, LOCAL, t, tmp, 0) || !record(w, e, FIELD, item, 2, t)
            || !record_binding(w, e, LET, item))
            return false;
    } else if (
        !counted
        && (!w->program || !record(w, e, LOOP, UNIT, 0, 0)
            || !(e->kind == N_LOOP ? record(w, e, LITERAL, BOOL, 0, 1) : expression(w, e->a))
            || !record(w, e, LOOP_COND, UNIT, 0, 0)))
    {
        return false;
    }
    uint32_t first = nodes[block].b;
    bool     pushed = first != 0;
    for (uint32_t s = first; pushed && s; s = nodes[s].next)
        pushed = pushable(w, s, false) == PUSH_NOP;
    if (pushed) {
        for (uint32_t s = first; s; s = nodes[s].next)
            if (!record(w, &nodes[s], BUILTIN, UNIT, PUSH_NOP, 0))
                return false;
    } else if (!body(w, block, true)) {
        return false;
    }
    if (receive && w->ck->ntype[block] != TY_NEVER && !release(w, e, mark, 0))
        return false;
    if (!leave(w, block, mark))
        return false;
    w->loop_mark = saved;
    w->loop_prepared = prepared;
    return record(w, e, counted ? END_FOR : END_LOOP, UNIT, 0, 0)
        && (!pushed || record(w, e, BUILTIN, UNIT, FLUSH, 0));
}

/* Save the scrutinee once. Its temporary has an ID, but no position in
 * the resolver's scope. This also keeps a match inside a loop from
 * redirecting its break and continue. */
static uint32_t temporary(struct writer* w, uint32_t n) {
    uint32_t t = type_through(w->ck, w->ck->ntype[n]);
    if (!read_base(w, n) || w->ids == LOCALS)
        return 0;
    uint32_t id = ++w->ids;
    return record(w, &w->ck->u->nodes[n], LET, wire_type(w, t), id, 0) ? id : 0;
}

static bool present(struct writer* w, const struct node* e, uint32_t t) {
    return nullable(w->ck, t)
             ? record(w, e, PRESENT, BOOL, 0, wire_type(w, t))
             : record(w, e, FIELD, BOOL, 1, wire_type(w, t));
}

static bool condition(struct writer* w, uint32_t n) {
    uint32_t t = w->ck->ntype[n];
    return expression(w, n)
        && (w->ck->types[t].kind != TY_OPT || present(w, &w->ck->u->nodes[n], t));
}

static bool checked_try(struct writer* w, const struct node* e, enum kind type, bool keep_tag) {
    uint32_t    t = w->ck->ntype[e->a];
    uint32_t    b = w->ck->u->nodes[e->a].kind == N_CALL ? builtin_of(w->ck, e->a) : 0;
    const char* name = b ? sys_at(b)->name : "";
    if (t == TY_BOOL)
        return expression(w, e->a)
            && record(w, e, BUILTIN, UNIT, !strcmp(name, "send") ? TRY_SEND : TRY, 1);
    if (w->ck->types[t].kind != TY_OPT)
        return false;
    enum intrinsic op =
        !strcmp(name, "recv")        ? TRY_RECV
        : !strcmp(name, "memcreate") ? TRY_CREATE
        : !strcmp(name, "map")
            ? TRY_MAP
            : TRY;
    uint32_t  tmp = temporary(w, e->a);
    enum kind v = wire_type(w, t);
    return tmp && record(w, e, LOCAL, v, tmp, 0) && present(w, e, t)
        && record(w, e, BUILTIN, UNIT, op, 1) && record(w, e, LOCAL, v, tmp, 0)
        && (keep_tag || nullable(w->ck, t) || record(w, e, FIELD, type, 2, v));
}

static bool arm_test(struct writer* w, const struct node* a, uint32_t t, uint32_t id) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    enum kind          type = wire_type(w, t);
    uint32_t           depth = 0;
    for (uint32_t h = a->c; h; h = nodes[h].next) {
        if (!record(w, a, LOCAL, type, id, 0))
            return false;
        if (ck->types[t].kind == TY_ENUM || ck->types[t].kind == TY_PACKED) {
            uint32_t  first;
            uint32_t  v = variant(ck, t, nodes[h].tok, &first);
            enum kind tag = wire_type(w, enum_tag(ck, t));
            if (!v || !record(w, a, FIELD, tag, 1, type)
                || !record(w, a, LITERAL, tag, 0, variant_tag(ck->u, v)))
                return false;
        } else if (ck->types[t].kind == TY_OPT) {
            if (!present(w, a, t)
                || !record(w, a, LITERAL, BOOL, 0, tok_is(ck, nodes[h].tok, "Some")))
                return false;
        } else if (!expression(w, h))
            return false;
        if (!record(w, a, EQ, BOOL, 0, 0))
            return false;
        if (nodes[h].next) {
            if (!record(w, a, IF, BOOL, 0, 0) || !record(w, a, LITERAL, BOOL, 0, 1)
                || !record(w, a, ELSE, UNIT, 0, 0))
                return false;
            depth++;
        }
    }
    for (uint32_t i = 0; i < depth; i++)
        if (!record(w, a, END_IF, UNIT, 0, 0))
            return false;
    return true;
}

static bool bind_part(
    struct writer*     w,
    const struct node* e,
    uint32_t           t,
    uint32_t           tmp,
    uint32_t           ordinal,
    uint32_t           field) {
    enum kind type = wire_type(w, t);
    enum kind part = wire_type(w, field);
    uint32_t  dest = is_varsize(w->st, field) ? destination(w, (uint32_t)(e - w->ck->u->nodes)) : 0;
    return record(w, e, LOCAL, type, tmp, 0)
        && (nullable(w->ck, t) || record(w, e, FIELD, part, ordinal, type))
        && (!dest || record(w, e, COPY, part, dest, part))
        && tuple_home(w, (uint32_t)(e - w->ck->u->nodes), field, true)
        && record_binding(w, e, LET, part);
}

static bool match(struct writer* w, const struct node* e, uint32_t result, uint32_t dest) {
    enum kind          type = wire_type(w, result);
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           t = type_through(ck, ck->ntype[e->a]);
    uint32_t           tmp = temporary(w, e->a);
    if (!tmp || !e->b)
        return false;
    /* A long statement match does not need a result phi. Close each
     * group of eight arms before entering the next, preserving the
     * first-match rule with a local flag rather than deep nesting. */
    uint32_t pending = 0;
    bool     group = false;
    if (result == TY_UNIT && count_list(ck, e->b) > 16) {
        if (w->ids == LOCALS)
            return false;
        pending = ++w->ids;
        if (!record(w, e, LITERAL, BOOL, 0, 1) || !record(w, e, LET, BOOL, pending, 0))
            return false;
    }
    uint32_t depth = 0;
    for (uint32_t p = e->b; p; p = nodes[p].next) {
        const struct node* a = &nodes[p];
        if (pending && depth == 8) {
            for (uint32_t i = 0; i < depth; i++)
                if (!record(w, e, END_IF, UNIT, 0, 0))
                    return false;
            if (group && (!record(w, e, ELSE, UNIT, 0, 0) || !record(w, e, END_IF, UNIT, 0, 0)))
                return false;
            if (!record(w, e, LOCAL, BOOL, pending, 0) || !record(w, e, IF, UNIT, 0, 0))
                return false;
            group = true;
            depth = 0;
        }
        /* The checker requires exhaustiveness. In this subset every tag
         * comes from a checked constructor, so the last arm is total. */
        if (a->next) {
            if (!arm_test(w, a, t, tmp) || !record(w, a, IF, type, 0, 0))
                return false;
            depth++;
            if (pending
                && (!record(w, e, LITERAL, BOOL, 0, 0) || !record(w, e, SET, BOOL, pending, 0)))
                return false;
        }
        uint32_t mark = w->depth;
        if (a->a && ck->types[t].kind == TY_OPT) {
            if (!transfer(w, e->a) || !bind_part(w, &nodes[a->a], t, tmp, 2, ck->types[t].a))
                return false;
        } else if (a->a) {
            uint32_t first;
            uint32_t v = variant(ck, t, a->tok, &first);
            if (!v)
                return false;
            uint32_t f = nodes[v].a;
            for (uint32_t b = a->a; b; b = nodes[b].next) {
                if (!f || !bind_part(w, &nodes[b], t, tmp, first++, field_type(ck, f)))
                    return false;
                f = nodes[f].next;
            }
        }
        if (!arm_value(w, a->b, result, dest)
            || (ck->ntype[a->b] != TY_NEVER && !release(w, e, mark, dest ? 0 : result))
            || !leave(w, a->b, mark))
            return false;
        if (a->next && !record(w, a, ELSE, UNIT, 0, 0))
            return false;
    }
    for (uint32_t i = 0; i < depth; i++)
        if (!record(w, e, END_IF, UNIT, 0, 0))
            return false;
    if (group && (!record(w, e, ELSE, UNIT, 0, 0) || !record(w, e, END_IF, UNIT, 0, 0)))
        return false;
    return true;
}

/* All operands, including the expressions for any send values, must
 * finish before registration. They may suspend, or run another select
 * themselves. A missing optional endpoint skips its send expression. */
static bool choice(struct writer* w, const struct node* e, enum kind type, uint32_t dest) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    const struct node* first = &nodes[e->a];
    /* A lone deadline in a program without any spawned coroutines
     * can sleep directly. Otherwise waiting must run the scheduler. */
    if (!w->st->co->has_go && !first->next && first->a && tok_is(ck, first->tok, "until")
        && wire_type(w, ck->ntype[first->a]) == INT)
        return expression(w, first->a) && record(w, e, BUILTIN, UNIT, WAIT_UNTIL, 1)
            && arm_value(w, first->c, ck->ntype[e - nodes], dest);
    bool      fallback = false;
    uint32_t  count = 0;
    uint32_t  received[FN_PARAMS_MAX] = { 0 };
    uint32_t  heads[FN_PARAMS_MAX];
    uint32_t  offers[FN_PARAMS_MAX];
    uint8_t   ends[FN_PARAMS_MAX] = { 0 };
    enum kind chunks[FN_PARAMS_MAX] = { 0 };
    uint32_t  payloads[FN_PARAMS_MAX] = { 0 };
    uint32_t  prepared = w->nprepared;
    for (uint32_t c = e->a; c; c = nodes[c].next) {
        const struct node* a = &nodes[c];
        if (!a->a) {
            fallback = true;
            continue;
        }
        if (count == FN_PARAMS_MAX)
            return false;
        uint32_t t = ck->ntype[a->a];
        bool     opt = ck->types[t].kind == TY_OPT;
        uint32_t inner = opt ? ck->types[t].a : t;
        if (inner == TY_NEVER) {
            bool ok = expression(w, a->a);
            w->nprepared = prepared;
            return ok;
        }
        if (tok_is(ck, a->tok, "until")) {
            if (wire_type(w, inner) != INT)
                return false;
        } else if (tok_is(ck, a->tok, "await")) {
            if (ck->types[inner].kind != TY_CELL)
                return false;
        } else if (ck->types[inner].kind != (a->b ? TY_WCHAN : TY_RCHAN))
            return false;
        else if (!a->b && ck->types[inner].a != TY_INT) {
            if (!a->d)
                return false;
            received[count] = ck->types[inner].a;
        } else if (ck->types[inner].a != TY_INT) {
            /* Evaluate every enabled operand before registration. */
            unsigned k = ck->types[ck->types[inner].a].kind;
            if (k == TY_WCHAN || k == TY_RCHAN)
                ends[count] = k == TY_WCHAN ? 1 : 2;
            else if (
                k == TY_PROGRAM
                || (k == TY_CAP && ck->types[ck->types[inner].a].a == CAP_MEMORY
                    && !is_lent(w->st, a->b)))
                ends[count] = 3;
            else if (k == TY_ARR && fixed_message(w, ck->types[ck->types[inner].a].a))
                chunks[count] = wire_type(w, ck->types[inner].a);
            else if (
                k == TY_REC || k == TY_BOOL || k == TY_U32 || k == TY_ENUM || k == TY_FIX
                || k == TY_OPT || sized_message(w, ck->types[inner].a))
                payloads[count] = ck->types[inner].a;
            else
                return false;
        }
        uint32_t tmp = temporary(w, a->a);
        if (!tmp)
            return false;
        heads[count] = tmp;
        if (a->b) {
            enum kind elem = wire_type(w, ck->types[inner].a);
            uint32_t  item = ck->types[inner].a;
            bool      dynamic = is_varsize(w->st, item);
            uint32_t  home = dynamic ? destination(w, c) : 0;
            uint32_t  slot = home ? home : dynamic ? destination(w, a->b) : 0;
            if (opt && dynamic && !slot)
                return false;
            if (opt
                && !(
                    record(w, a, LOCAL, wire_type(w, t), tmp, 0) && present(w, a, t)
                    && record(w, a, IF, elem, 0, 0)))
                return false;
            if (dynamic && ck->types[item].kind == TY_OPT && ck->ntype[a->b] == ck->types[item].a) {
                if (!slot || !record(w, a, BEGIN_MAKE, elem, slot, 0)
                    || !record(w, a, LITERAL, BOOL, 0, 1)
                    || !record(w, a, INIT_FIELD, BOOL, 1, elem)
                    || !stack_field(w, a->b, ck->types[item].a, elem, 2)
                    || !record(w, a, END_MAKE, elem, 0, 0))
                    return false;
            } else if (
                !value(w, a->b, item, ck->ntype[a->b] != TY_NEVER)
                || (home && !record(w, a, COPY, elem, home, elem)) || !transfer(w, a->b)
                || (payloads[count] && !outgoing(w, a, payloads[count], -1)))
                return false;
            if (opt
                && !(
                    record(w, a, ELSE, UNIT, 0, 0)
                    && (elem >= AGGREGATE ? record(w, a, ZERO, elem, slot, 0)
                                          : record(w, a, LITERAL, elem, 0, 0))
                    && record(w, a, END_IF, UNIT, 0, 0)))
                return false;
            if (w->ids == LOCALS)
                return false;
            offers[count] = ++w->ids;
            if (has_handle(w->st, item)) {
                w->declared[w->ids] = elem;
                w->prepared[w->nprepared++] = w->ids;
            }
            if (!record(w, a, LET, elem, offers[count], 0))
                return false;
        }
        count++;
    }
    w->nprepared = prepared;
    if (!record(w, e, LITERAL, INT, 0, count) || !record(w, e, LITERAL, BOOL, 0, fallback)
        || !record(w, e, BUILTIN, UNIT, SELECT_START, 2))
        return false;
    count = 0;
    for (uint32_t c = e->a; c; c = nodes[c].next) {
        const struct node* a = &nodes[c];
        if (!a->a)
            continue;
        bool      until = tok_is(ck, a->tok, "until");
        uint32_t  t = ck->ntype[a->a];
        enum kind ty = wire_type(w, t);
        bool      opt = ck->types[t].kind == TY_OPT;
        uint32_t  tmp = heads[count];
        if (until
            && !(
                opt ? record(w, a, LOCAL, ty, tmp, 0) && present(w, a, t)
                    : record(w, a, LITERAL, BOOL, 0, 1)))
            return false;
        if (opt && !until) {
            if (!record(w, a, LOCAL, ty, tmp, 0) || !present(w, a, t)
                || !record(w, a, IF, CAP, 0, 0) || !record(w, a, LOCAL, ty, tmp, 0)
                || !record(w, a, FIELD, CAP, 2, ty) || !record(w, a, ELSE, UNIT, 0, 0)
                || !record(w, a, LITERAL, CAP, 0, 0) || !record(w, a, END_IF, UNIT, 0, 0))
                return false;
        } else if (!record(w, a, LOCAL, ty, tmp, 0) || (opt && !record(w, a, FIELD, INT, 2, ty)))
            return false;
        uint32_t payload = payloads[count];
        if (payload) {
            enum kind elem = wire_type(w, payload);
            if (!record(w, a, LOCAL, elem, offers[count], 0))
                return false;
            if (sized_message(w, payload)) {
                if (!record(w, a, BUILTIN, UNIT, SELECT_SIZED, elem))
                    return false;
            } else if (!record_message(w, a, payload, UNIT, SELECT_RECORD))
                return false;
            count++;
            continue;
        }
        if (a->b
            && !record(
                w,
                a,
                LOCAL,
                chunks[count] ? chunks[count]
                : ends[count] ? CAP
                              : INT,
                offers[count],
                0))
            return false;
        enum intrinsic op =
            until                         ? SELECT_UNTIL
            : tok_is(ck, a->tok, "await") ? SELECT_CELL
            : ends[count]                 ? SELECT_END
            : a->b                        ? SELECT_SEND
                                          : SELECT_RECV;
        if (received[count])
            op = wire_type(w, received[count]) == CAP ? SELECT_CAP : SELECT_TYPED;
        uint32_t meta = ends[count] ? ends[count] : until || a->b ? 2 : 1;
        if (op == SELECT_TYPED
            && (sized_message(w, received[count]) || byte_message(ck, received[count])))
        {
            uint32_t dest = destination(w, a->d);
            if (!dest)
                return false;
            meta += dest;
        }
        if (chunks[count]) {
            uint8_t  schema[SCHEMA_BYTES_MAX];
            uint32_t len = shape_write(ck, w->types[chunks[count]], schema);
            if (!len || !text(w, a, MESSAGE_SCHEMA, STR, schema, len))
                return false;
            op = SELECT_ARRAY;
            meta = chunks[count];
        }
        if (!record(w, a, BUILTIN, UNIT, op, meta)
            || (received[count] && !expect_message(w, a, received[count])))
            return false;
        count++;
    }
    if (w->ids == LOCALS)
        return false;
    uint32_t pick = ++w->ids;
    if (!record(w, e, BUILTIN, INT, SELECT_WAIT, 0) || !record(w, e, LET, INT, pick, 0))
        return false;
    uint32_t ordinal = 0, depth = 0;
    for (uint32_t c = e->a; c; c = nodes[c].next) {
        const struct node* a = &nodes[c];
        uint32_t           id = a->a ? ++ordinal : 0;
        if (a->next) {
            if (!record(w, a, LOCAL, INT, pick, 0) || !record(w, a, LITERAL, INT, 0, id)
                || !record(w, a, EQ, BOOL, 0, 0) || !record(w, a, IF, type, 0, 0))
                return false;
            depth++;
        }
        uint32_t mark = w->depth;
        if (a->d) {
            enum kind result = wire_type(w, ck->ntype[a->d]);
            if (id && received[id - 1]) {
                uint32_t  t = ck->ntype[a->a], elem = received[id - 1];
                enum kind ty = wire_type(w, t);
                if (!record(w, a, LOCAL, ty, heads[id - 1], 0)
                    || (ck->types[t].kind == TY_OPT && !record(w, a, FIELD, CAP, 2, ty)))
                    return false;
                if (byte_message(ck, elem)) {
                    uint32_t dest = destination(w, a->d);
                    if (!dest || !record(w, a, BUILTIN, result, RECV_BYTES, dest))
                        return false;
                } else if (ck->types[elem].kind == TY_ARR) {
                    if (!array_message(w, a, elem, result, false, destination(w, a->d)))
                        return false;
                } else if (sized_message(w, elem)) {
                    if (!receive_sized(w, a, elem, result, destination(w, a->d)))
                        return false;
                } else if (packed_message(w, elem)) {
                    if (!receive_packed(w, a, elem, result, destination(w, a->d)))
                        return false;
                } else if (!record_message(w, a, elem, result, RECV_RECORD))
                    return false;
            } else if (!record(w, a, BUILTIN, result, a->b ? SELECT_SENT : SELECT_RECEIVED, 0))
                return false;
            if (!record_binding(w, &nodes[a->d], LET, result))
                return false;
        }
        if (!arm_value(w, a->c, ck->ntype[e - nodes], dest)
            || (ck->ntype[a->c] != TY_NEVER
                && !release(w, a, mark, dest ? 0 : ck->ntype[e - nodes]))
            || !leave(w, a->c, mark))
            return false;
        if (a->next && !record(w, a, ELSE, UNIT, 0, 0))
            return false;
    }
    for (uint32_t i = 0; i < depth; i++)
        if (!record(w, e, END_IF, UNIT, 0, 0))
            return false;
    return true;
}

/* Folded floating constants and units carry binary64 bits. The checked
 * input instead carries the expression's own width, including signed zero. */
static uint64_t floating_bits(enum kind type, double v) {
    if (type == F32) {
        float    f = (float)v;
        uint32_t bits;
        memcpy(&bits, &f, sizeof bits);
        return bits;
    }
    uint64_t bits;
    memcpy(&bits, &v, sizeof bits);
    return bits;
}

static uint64_t folded_bits(enum kind type, uint64_t bits) {
    if (type != F32)
        return bits;
    double f;
    memcpy(&f, &bits, sizeof bits);
    return floating_bits(type, f);
}

/* Only the outermost node of a signed literal carries its checked type.
 * Apply the sign once, including for the minimum integer and negative zero. */
static bool number_or_unary(struct writer* w, const struct node* e, enum kind type) {
    const struct unit* u = w->ck->u;
    const struct node* v = e;
    bool               neg = false;
    while (v->kind == N_UNARY && u->toks[v->tok].kind == T_MINUS) {
        neg = !neg;
        v = &u->nodes[v->a];
    }
    if (v->a || (v->kind != N_INT && v->kind != N_DEC))
        return w->program && e->kind == N_UNARY && expression(w, e->a)
            && record(w, e, u->toks[e->tok].kind == T_MINUS ? NEG : NOT, type, 0, 0);
    double f;
    if (v->kind == N_INT) {
        uint64_t n;
        if (!tok_u64(u, v->tok, &n))
            return false;
        if (type != F32 && type != F64)
            return record(w, e, LITERAL, type, 0, neg ? 0 - n : n);
        f = (double)n;
    } else if (type == F32 || type == F64) {
        const struct tok* tok = &u->toks[v->tok];
        const char*       src = u->src + tok->off;
        f = type == F32 ? num_parse32(src, tok->len) : num_parse(src, tok->len);
    } else
        return false;
    return record(w, e, LITERAL, type, 0, floating_bits(type, neg ? -f : f));
}

/* Taking an optional handle out of a field or element must detach
 * the value before clearing the original place. Evaluate that place
 * just once and keep its address over the copy and clear. */
static bool take_part(struct writer* w, uint32_t n, enum kind type) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    uint32_t           t = ck->ntype[n];
    uint32_t           ref = type_new(ck, TY_REF, t, 0);
    if (is_varsize(w->st, t) || !address(w, n, ref) || w->ids == LOCALS)
        return false;
    enum kind pointer = wire_type(w, ref);
    uint32_t  place = ++w->ids;
    return record(w, e, LET, pointer, place, 0) && record(w, e, LOCAL, pointer, place, 0)
        && record(w, e, DEREF, type, 0, pointer) && record(w, e, COPY, type, 0, type)
        && record(w, e, ZERO, type, 0, 0) && record(w, e, LOCAL, pointer, place, 0)
        && record(w, e, STORE_REF, UNIT, 0, pointer);
}

/* The roots pass assigns an aside stack when evaluating a new value
 * could consult the old global. Only after the right hand side has
 * completed can we check the destination and retire its old handles. */
static bool assign_owner(struct writer* w, uint32_t n) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    const struct node* a = &ck->u->nodes[e->a];
    bool               through = ck->types[ck->ntype[e->a]].kind == TY_REF;
    uint32_t           t = type_through(ck, ck->ntype[e->a]);
    enum kind          type = wire_type(w, t);
    uint32_t           aside = destination(w, n);
    if (ck->types[t].kind == TY_VEC && ck->u->nodes[e->b].kind == N_CALL) {
        uint32_t b = builtin_of(ck, e->b);
        if (b && sys_at(b)->special == SB_EMPTY) {
            uint32_t slot = ck->u->tok_local[a->tok];
            if (!through && a->kind == N_NAME && slot) {
                if (slot > w->depth)
                    return false;
                uint32_t id = w->local[slot];
                return w->held[id] && release_binding(w, e, id, NULL) && local(w, a, LOCAL, type)
                    && record(w, e, TRIM, UNIT, 1, type) && retain(w, e, id);
            }
            uint32_t old = temporary(w, e->a);
            return old && release_value(w, e, old, type) && record(w, e, LOCAL, type, old, 0)
                && record(w, e, TRIM, UNIT, 1, type);
        }
    }
    if (is_varsize(w->st, t) && !aside) {
        uint32_t name = ck->u->tok_local[a->tok];
        if (through || a->kind != N_NAME || !name || name > w->depth
            || ck->u->nodes[e->b].kind != N_CONS || ck->ntype[e->b] != t)
            return false;
        uint32_t owner = w->local[name];
        uint32_t home = w->destination[owner];
        return home && w->held[owner] && stack_record(w, e->b, home, 0, false, e->a)
            && local(w, a, SET, type) && retain(w, e, owner);
    }
    if (!(aside ? place_value(w, e->b, aside) : value(w, e->b, t, true)) || !transfer(w, e->b))
        return false;
    uint32_t slot = ck->u->tok_local[a->tok];
    if (!through && a->kind == N_NAME && slot) {
        if (slot > w->depth)
            return false;
        uint32_t id = w->local[slot];
        return w->held[id] && release_binding(w, e, id, NULL) && local(w, a, SET, type)
            && retain(w, e, id);
    }
    uint32_t old;
    if (!through && a->kind == N_NAME) {
        uint32_t global = global_id(w, a->tok);
        if (!global || w->ids == LOCALS)
            return false;
        uint32_t dest = global_slot(w, global);
        old = ++w->ids;
        return record(w, e, GET_GLOBAL, type, global, 0) && record(w, e, LET, type, old, 0)
            && release_value(w, e, old, type) && (!dest || record(w, e, COPY, type, dest, type))
            && record(w, e, SET_GLOBAL, type, global, 0);
    }
    uint32_t ref = type_new(ck, TY_REF, t, 0);
    if (!address(w, e->a, ref) || w->ids + 2 > LOCALS)
        return false;
    enum kind pointer = wire_type(w, ref);
    uint32_t  place = ++w->ids;
    old = ++w->ids;
    return record(w, e, LET, pointer, place, 0) && record(w, e, LOCAL, pointer, place, 0)
        && record(w, e, DEREF, type, 0, pointer) && record(w, e, LET, type, old, 0)
        && release_value(w, e, old, type) && record(w, e, LOCAL, pointer, place, 0)
        && record(w, e, STORE_REF, UNIT, 0, pointer);
}

/* A tuple of variable-size parts may be split directly into names.
 * Evaluate left to right, then copy each to its checked binding
 * slot while the statement still owns its temporaries. */
static bool emit_expression(struct writer* w, uint32_t n);

static bool split_tuple(struct writer* w, const struct node* e, uint32_t tuple) {
    struct checker*    ck = w->ck;
    const struct node* nodes = ck->u->nodes;
    uint32_t           src = e->b;
    bool               await = nodes[src].kind == N_AWAIT;
    uint32_t           values[LOCALS], count = 0;
    uint32_t           list = ck->types[tuple].a;
    for (uint32_t a = nodes[src].a; a; a = nodes[a].next) {
        if (!list || count == LOCALS)
            return false;
        uint32_t t = ck->types[list].a;
        if (has_handle(w->st, t))
            return false;
        if (await) {
            /* Each array is awaited into the checker's temporary for
             * that operand. All waiters finish before names are bound. */
            const struct type* task = &ck->types[ck->ntype[a]];
            uint32_t           dst = destination(w, a);
            if (!dst || task->kind != TY_TASK || ck->types[task->a].kind != TY_ARR
                || !emit_expression(w, a)
                || !record(w, e, BUILTIN, wire_type(w, t), WAIT_TASK, dst))
                return false;
        } else if (!value(w, a, t, false))
            return false;
        if (w->ids == LOCALS)
            return false;
        values[count++] = ++w->ids;
        if (!record(w, &nodes[a], LET, wire_type(w, t), w->ids, 0))
            return false;
        list = ck->types[list].b;
    }
    if (list)
        return false;
    list = ck->types[tuple].a;
    uint32_t i = 0;
    for (uint32_t p = e->a; p; p = nodes[p].next) {
        if (!list || i == count)
            return false;
        enum kind ty = wire_type(w, ck->types[list].a);
        uint32_t  slot = destination(w, p);
        if (!record(w, &nodes[p], LOCAL, ty, values[i++], 0)
            || (slot && !record(w, &nodes[p], COPY, ty, slot, ty))
            || !record_binding(w, &nodes[p], LET, ty))
            return false;
        list = ck->types[list].b;
    }
    return !list;
}

/* Recursion follows the parsed expression tree, bounded by PARSE_DEPTH_MAX. */
/* Build a holder directly at a referenced address. The checked
 * assignment has a separate temporary when its source may alias it. */
static bool store_holder(struct writer* w, uint32_t place, uint32_t value, uint32_t aside) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[value];
    uint32_t           t = ck->ntype[value];
    if (!aside && !destination(w, value)) {
        if (e->kind == N_CONS)
            return stack_record(w, value, 0, 0, false, place);
        if (e->kind == N_IF && e->c && ck->ntype[e->b] == t && ck->ntype[e->c] == t)
            return condition(w, e->a) && record(w, e, IF, UNIT, 0, 0)
                && store_holder(w, place, e->b, 0) && record(w, e, ELSE, UNIT, 0, 0)
                && store_holder(w, place, e->c, 0) && record(w, e, END_IF, UNIT, 0, 0);
    }
    uint32_t ref = type_new(ck, TY_REF, t, 0);
    return place_value(w, value, aside) && address(w, place, ref)
        && record(w, e, STORE_REF, UNIT, 0, wire_type(w, ref));
}

/* The if-let node owns the binding's placement. Carry the result
 * destination separately so both arms construct into the outer slot. */
static bool conditional(struct writer* w, uint32_t n, uint32_t result, uint32_t dest) {
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    enum kind          type = wire_type(w, result);
    uint32_t           mark = w->depth;
    if (e->kind == N_IFLET) {
        if (!w->program)
            return false;
        uint32_t t = ck->ntype[e->a];
        uint32_t tmp = temporary(w, e->a);
        if (!tmp || !record(w, e, LOCAL, wire_type(w, t), tmp, 0) || !present(w, e, t)
            || !record(w, e, IF, type, 0, 0) || !transfer(w, e->a)
            || !bind_part(w, e, t, tmp, 2, ck->types[t].a))
            return false;
    } else if (!condition(w, e->a) || !record(w, e, IF, type, 0, 0))
        return false;
    if (!(dest ? place_value(w, e->b, dest) : branch_value(w, e->b, result))
        || (ck->ntype[e->b] != TY_NEVER && !release(w, e, mark, dest ? 0 : result))
        || !leave(w, e->b, mark))
        return false;
    if (!record(w, e, ELSE, UNIT, 0, 0))
        return false;
    if (e->c
        && (!(dest ? place_value(w, e->c, dest) : branch_value(w, e->c, result))
            || (ck->ntype[e->c] != TY_NEVER && !release(w, e, mark, dest ? 0 : result))
            || !leave(w, e->c, mark)))
        return false;
    return record(w, e, END_IF, UNIT, 0, 0);
}

static bool emit_expression(struct writer* w, uint32_t n) {
    struct checker*    ck = w->ck;
    const struct unit* u = ck->u;
    const struct node* e = &u->nodes[n];
    const struct node* a = &u->nodes[e->a];
    enum kind          type = wire_type(w, ck->ntype[n]);
    if (w->program && (e->kind == N_FIELD || e->kind == N_INDEX) && is_taken(w->st, n)
        && ck->types[ck->ntype[n]].kind == TY_OPT && has_handle(w->st, ck->ntype[n]))
        return take_part(w, n, type);
    switch (e->kind) {
        case N_BLOCK: return block(w, n, 0, 0, false);
        case N_FOR:
        case N_LOOP:
        case N_WHILE: return loop(w, e);
        case N_BREAK:
        case N_CONTINUE:
            return w->program && release_prepared(w, e, w->loop_prepared)
                && release(w, e, w->loop_mark, 0)
                && record(w, e, e->kind == N_BREAK ? BREAK : CONTINUE, UNIT, 0, 0);
        case N_ASSERT:
        case N_PANIC:
            if (w->program && ck->ntype[e->a] == TY_NEVER)
                return expression(w, e->a);
            return w->program
                && (e->kind == N_ASSERT ? condition(w, e->a)
                                        : value(w, e->a, type_new(ck, TY_SLICE, TY_BYTE, 0), false))
                && record(w, e, BUILTIN, UNIT, e->kind == N_ASSERT ? ASSERT : PANIC, 1);
        case N_SELECT: return w->program && choice(w, e, type, 0);
        case N_MATCH:  return w->program && match(w, e, ck->ntype[n], 0);
        case N_IFLET:
        case N_IF:     return conditional(w, n, ck->ntype[n], 0);
        case N_RETURN:
            if (w->inline_depth && !e->b) {
                uint32_t t = w->inline_result;
                return (e->a ? branch_value(w, e->a, t) : t == TY_UNIT)
                    && release_prepared(w, e, w->inline_prepared)
                    && release(w, e, w->inline_floor, t)
                    && record(w, e, LEAVE_INLINE, wire_type(w, t), 0, 0);
            }
            if (w->inline_depth && !w->return_from)
                return false;
            return (!e->a || (value(w, e->a, w->result, false) && transfer(w, e->a)))
                && release_all(w, e)
                && record(w, e, RETURN, e->a ? wire_type(w, w->result) : UNIT, 0, 0);
        case N_AWAIT: {
            if (!w->program)
                return false;
            if (!a->next)
                return wait_task(w, e, e->a, type);
            if (ck->types[ck->ntype[n]].kind != TY_TUPLE)
                return false;
            uint32_t field = ck->types[ck->ntype[n]].a;
            uint32_t count = 0;
            for (uint32_t p = e->a; p; p = u->nodes[p].next) {
                if (!field || !wait_task(w, e, p, wire_type(w, ck->types[field].a))
                    || !record(w, e, INIT_FIELD, wire_type(w, ck->types[field].a), count + 1, 0))
                    return false;
                field = ck->types[field].b;
                count++;
            }
            return !field && record(w, e, MAKE, type, count, 0);
        }
        case N_MULTI:
            return w->program && ck->types[ck->ntype[n]].kind == TY_TUPLE
                && value(w, n, ck->ntype[n], false);
        case N_LET:
            if (a->next) {
                uint32_t tuple = ck->ntype[e->b];
                if (!w->program || ck->types[tuple].kind != TY_TUPLE)
                    return false;
                if (tinfo_get(w->st, tuple, 0)->tuple_parts
                    && (u->nodes[e->b].kind == N_MULTI
                        || (u->nodes[e->b].kind == N_AWAIT && u->nodes[u->nodes[e->b].a].next)))
                    return split_tuple(w, e, tuple);
                uint32_t tmp = temporary(w, e->b), index = 0;
                uint32_t l = ck->types[tuple].a;
                for (uint32_t p = e->a; p; p = u->nodes[p].next) {
                    if (!tmp || !l
                        || !bind_part(w, &u->nodes[p], tuple, tmp, ++index, ck->types[l].a))
                        return false;
                    l = ck->types[l].b;
                }
                return !l;
            }
            if (!place_value(w, e->b, destination(w, e->a)) || !transfer(w, e->b)
                || !tuple_home(w, e->a, ck->ntype[e->b], true))
                return false;
            if (u->toks[a->tok].kind == T_BLANK
                && !(w->program && has_handle(w->st, ck->ntype[e->b])))
            {
                /* The blank has a slot in the resolver but no emitted binding. */
                if (w->depth == LOCALS)
                    return false;
                w->local[++w->depth] = 0;
                return record(w, e, DROP, UNIT, 0, 0);
            }
            return record_binding(w, e, LET, wire_type(w, ck->ntype[e->b]));
        case N_ASSIGN:
            /* A fixed-size assignment evaluates the value before the
             * place. If it never returns, neither the address nor the
             * store is reached. A growable value may build in place. */
            if (w->program && ck->ntype[e->b] == TY_NEVER
                && !is_varsize(w->st, type_through(ck, ck->ntype[e->a])))
                return expression(w, e->b);
            if (w->program
                && (has_handle(w->st, ck->ntype[e->a])
                    || (a->kind == N_NAME && ck->types[ck->ntype[e->a]].kind == TY_REF
                        && !type_is_reference(ck, ck->ntype[e->b])
                        && has_handle(w->st, type_through(ck, ck->ntype[e->a])))))
                return assign_owner(w, n);
            if (w->program && (u->nodes[e->b].kind == N_CONS || u->nodes[e->b].kind == N_IF)
                && ck->ntype[e->b] == type_through(ck, ck->ntype[e->a])
                && (ck->types[ck->ntype[e->a]].kind == TY_REF || a->kind == N_INDEX
                    || a->kind == N_FIELD))
            {
                enum shape shape = tinfo_get(w->st, ck->ntype[e->b], 0)->shape;
                if (shape == SH_HELD
                    || (shape == SH_GROW && ck->types[ck->ntype[e->b]].kind == TY_REC))
                    return store_holder(w, e->a, e->b, destination(w, n));
            }
            /* A sized tail of a named record already owns its stack.
             * A direct try-receive borrows that stable destination. */
            if (w->program && a->kind == N_FIELD && u->nodes[a->a].kind == N_NAME
                && byte_message(ck, ck->ntype[e->a]) && !destination(w, n))
            {
                const struct node* rhs = &u->nodes[e->b];
                if (rhs->kind == N_PREFIX && u->toks[rhs->tok].kind == T_TRY
                    && u->nodes[rhs->a].kind == N_CALL)
                {
                    uint32_t b = builtin_of(ck, rhs->a);
                    if (b && !strcmp(sys_at(b)->name, "recv")) {
                        uint32_t ref = type_new(ck, TY_REF, ck->ntype[e->a], 0);
                        return expression(w, u->nodes[rhs->a].b) && address(w, e->a, ref)
                            && record(w, rhs, BUILTIN, wire_type(w, ck->ntype[e->a]), RECV_BYTES, 0)
                            && record(w, e, DROP, UNIT, 0, 0);
                    }
                }
            }
            /* Assigning an empty growable buffer keeps the place and
             * its mapped prefix. Only an explicit trim revokes pages. */
            if (w->program && ck->types[type_through(ck, ck->ntype[e->a])].kind == TY_VEC
                && u->nodes[e->b].kind == N_CALL)
            {
                uint32_t b = builtin_of(ck, e->b);
                if (b && sys_at(b)->special == SB_EMPTY)
                    return read_base(w, e->a) && record(w, e, TRIM, UNIT, 1, base_type(w, e->a));
            }
            if (w->program && a->kind == N_NAME && !u->tok_local[a->tok]) {
                uint32_t id = global_id(w, a->tok);
                if (!id)
                    return false;
                uint32_t t = ck->defs[w->globals[id - 1]].type;
                if (ck->defs[w->globals[id - 1]].kind == D_PERSIST && is_varsize(w->st, t)
                    && tinfo_get(w->st, t, 0)->shape >= SH_SIZED)
                {
                    /* Constructors write to the stable mapped address.
                     * The checker's aside takes precedence if the operand
                     * may read the previous value while constructing it. */
                    uint32_t dest = SYS_DATA_STACKS_MAX + id;
                    uint32_t aside = destination(w, n);
                    if (aside) {
                        if (!place_value(w, e->b, aside)
                            || !record(
                                w, e, COPY, wire_type(w, t), dest, wire_type(w, ck->ntype[e->b])))
                            return false;
                    } else if (ck->types[t].kind == TY_PACKED && ck->ntype[e->b] == ck->types[t].a)
                    {
                        if (!expression(w, e->b)
                            || !record(
                                w, e, COPY, wire_type(w, t), dest, wire_type(w, ck->ntype[e->b])))
                            return false;
                    } else if (!place_value(w, e->b, dest))
                        return false;
                    return record(w, e, DROP, UNIT, 0, 0);
                }
                uint32_t dest = ck->types[t].kind == TY_SLICE ? 0 : global_slot(w, id);
                return (dest ? place_value(w, e->b, dest) : value(w, e->b, t, false))
                    && record(w, e, SET_GLOBAL, wire_type(w, t), id, 0);
            }
            if (w->program && a->kind == N_NAME && u->tok_local[a->tok]
                && u->tok_local[a->tok] <= w->depth)
            {
                uint32_t           dest = w->destination[w->local[u->tok_local[a->tok]]];
                uint32_t           lhs = ck->ntype[e->a];
                const struct node* rhs = &u->nodes[e->b];
                /* Implicit Some after try can keep the checked optional in
                 * its destination. Test its tag before continuing. */
                if (dest && ck->types[lhs].kind == TY_OPT && rhs->kind == N_PREFIX
                    && u->toks[rhs->tok].kind == T_TRY && ck->ntype[rhs->a] == lhs)
                {
                    uint32_t  b = u->nodes[rhs->a].kind == N_CALL ? builtin_of(ck, rhs->a) : 0;
                    enum kind result = wire_type(w, lhs);
                    return place_value(w, rhs->a, dest) && local(w, a, SET, result)
                        && local(w, a, LOCAL, result) && present(w, e, lhs)
                        && record(
                               w,
                               rhs,
                               BUILTIN,
                               UNIT,
                               b && !strcmp(sys_at(b)->name, "recv") ? TRY_RECV : TRY,
                               1);
                }
                if (dest)
                    return place_value(w, e->b, dest)
                        && local(w, a, SET, wire_type(w, ck->ntype[e->a]));
            }
            if (w->program && a->kind == N_NAME && ck->types[ck->ntype[e->a]].kind == TY_REF
                && !type_is_reference(ck, ck->ntype[e->b]))
                return value(w, e->b, type_through(ck, ck->ntype[e->a]), false)
                    && expression(w, e->a)
                    && record(w, e, STORE_REF, UNIT, 0, wire_type(w, ck->ntype[e->a]));
            if (w->program && a->kind == N_FIELD) {
                uint32_t decl = 0;
                uint32_t id = ordinal(ck, type_through(ck, ck->ntype[a->a]), a->tok, &decl);
                const struct node* rhs = &u->nodes[e->b];
                /* Assign an explicitly copied slice directly to the sized
                 * tail. There is no temporary stack for this source. */
                if (id && ck->types[decl].kind == TY_ARR && rhs->kind == N_PREFIX
                    && u->toks[rhs->tok].kind == T_COPY && !destination(w, n))
                {
                    uint32_t src = ck->ntype[rhs->a];
                    if (ck->types[src].kind == TY_SLICE || ck->types[src].kind == TY_VIEW)
                        return expression(w, rhs->a) && read_base(w, a->a)
                            && record(w, a, SET_FIELD, wire_type(w, src), id, base_type(w, a->a));
                }
                bool     link = link_type(ck, decl);
                uint32_t t = link ? read_type(ck, decl) : decl;
                bool     none =
                    link && u->nodes[e->b].kind == N_NAME && tok_is(ck, u->nodes[e->b].tok, "None");
                return id
                    && (none ? record(w, e, NULL_REF, wire_type(w, t), 0, 0)
                             : value(w, e->b, t, true))
                    && read_base(w, a->a)
                    && record(w, a, link ? LINK_STORE : SET_FIELD, UNIT, id, base_type(w, a->a));
            }
            if (w->program && a->kind == N_INDEX) {
                uint32_t elem = ck->types[type_through(ck, ck->ntype[a->a])].a;
                if (link_type(ck, elem)) {
                    uint32_t t = read_type(ck, elem);
                    bool     none =
                        u->nodes[e->b].kind == N_NAME && tok_is(ck, u->nodes[e->b].tok, "None");
                    return (none ? record(w, e, NULL_REF, wire_type(w, t), 0, 0)
                                 : value(w, e->b, t, true))
                        && expression(w, a->b) && read_base(w, a->a)
                        && record(w, a, LINK_STORE, UNIT, 0, base_type(w, a->a));
                }
            }
            if (!value(w, e->b, ck->ntype[e->a], a->kind != N_NAME))
                return false;
            if (a->kind == N_NAME)
                return local(w, a, SET, wire_type(w, ck->ntype[e->a]));
            return a->kind == N_INDEX
                && (w->program ? expression(w, a->b) && read_base(w, a->a)
                               : expression(w, a->a) && expression(w, a->b))
                && record(w, a, STORE, UNIT, 0, base_type(w, a->a));
        case N_CONS: return w->program && !is_varsize(w->st, ck->ntype[n]) && construct(w, n, type);
        case N_CALL: return (w->app || w->program) && call(w, n, type);
        case N_FIELD:
            if (w->program && ck->types[type_through(ck, ck->ntype[e->a])].kind == TY_REC) {
                uint32_t decl = 0;
                uint32_t id = ordinal(ck, type_through(ck, ck->ntype[e->a]), e->tok, &decl);
                if (!id || !read_base(w, e->a))
                    return false;
                if (link_type(ck, decl))
                    return record(w, e, LINK_LOAD, type, id, base_type(w, e->a));
                enum kind raw = wire_type(w, decl);
                return record(w, e, FIELD, raw, id, base_type(w, e->a))
                    && (type == raw
                        || (ck->types[decl].kind == TY_OPT && record(w, e, FIELD, type, 2, raw)));
            }
            if (w->app && wire_type(w, ck->ntype[e->a]) == PAIR)
                return expression(w, e->a)
                    && record(w, e, FIELD, INT, tok_is(ck, e->tok, "x") ? 1 : 2, 0);
            return tok_is(ck, e->tok, "len") && read_base(w, e->a)
                && record(w, e, LEN, type, 0, base_type(w, e->a));
        case N_PREFIX:
            if (!w->program)
                return false;
            if (u->toks[e->tok].kind == T_SPAWN)
                return (e->flags & NF_SPAWN_KIND) == NF_SPAWN_PROG
                         ? spawn_program(w, n)
                         : spawn_task(w, n);
            if (u->toks[e->tok].kind == T_TRY)
                return checked_try(w, e, type, false);
            if (u->toks[e->tok].kind == T_REF)
                return address(w, e->a, ck->ntype[n]);
            if (u->toks[e->tok].kind != T_COPY || ck->types[ck->ntype[e->a]].kind != TY_REF)
                return false;
            return read_base(w, e->a);
        case N_INDEX:
            if (w->program && u->nodes[e->b].kind == N_RANGE) {
                const struct node* range = &u->nodes[e->b];
                return expression(w, range->a) && expression(w, range->b) && read_base(w, e->a)
                    && record(w, e, SLICE, type, 0, base_type(w, e->a));
            }
            return (w->program ? expression(w, e->b) && read_base(w, e->a)
                               : expression(w, e->a) && expression(w, e->b))
                && record(
                       w,
                       e,
                       w->program && link_type(ck, ck->types[type_through(ck, ck->ntype[e->a])].a)
                           ? LINK_LOAD
                           : LOAD,
                       type,
                       0,
                       base_type(w, e->a));
        case N_STR:  return w->program && string_literal(w, e, n, false);
        case N_NAME: {
            if (!w->program || u->tok_local[e->tok])
                return local(w, e, LOCAL, type);
            if (tok_is(ck, e->tok, "None") && !u->toks[e->tok].qual)
                return record(
                    w,
                    e,
                    nullable(ck, ck->ntype[n]) ? NULL_REF
                    : link_type(ck, ck->ntype[n])
                        ? LITERAL
                        : ZERO,
                    type,
                    0,
                    0);
            uint32_t d = names_lookup(ck, e->tok);
            if (d && (ck->defs[d].kind == D_GLOBAL || ck->defs[d].kind == D_PERSIST)) {
                uint32_t id = global_id(w, e->tok);
                return id && record(w, e, GET_GLOBAL, type, id, 0);
            }
            if (d && ck->defs[d].kind == D_VARIANT)
                return construct(w, n, type);
            if (!d || ck->defs[d].kind != D_CONST)
                return false;
            if (type == STR) {
                uint8_t id[32];
                if (!const_blob(ck, d, id))
                    return string_literal(w, e, n, false);
                for (uint32_t slot = 0; slot < w->blob_count; slot++)
                    if (!memcmp(w->blobs[slot], id, 32))
                        return record(w, e, BUILTIN, STR, GET_BLOB, slot);
                return false;
            }
            return (type == BOOL || type_is_numeric(type_scalar(ck, ck->ntype[n])))
                && record(w, e, LITERAL, type, 0, folded_bits(type, ck->defs[d].value));
        }
        case N_BINARY: return binary(w, e, type);
        case N_BOOL:   return record(w, e, LITERAL, type, 0, u->toks[e->tok].kind == T_TRUE);
        case N_UNARY:
        case N_DEC:
        case N_INT:
            if (w->program && e->kind != N_UNARY && e->a)
                return record(w, e, LITERAL, type, 0, folded_bits(type, unit_bits(ck, n)));
            return number_or_unary(w, e, type);
        default: return false;
    }
}

/* A newly made variable-size value is built directly in the binding's
 * slot. A call's result is borrowed only until another call can reuse
 * its callee's stack, so copy it before evaluating any further operand. */
static bool place_value(struct writer* w, uint32_t n, uint32_t dest) {
    if (!dest)
        return expression(w, n);
    struct checker*    ck = w->ck;
    const struct node* e = &ck->u->nodes[n];
    enum kind          t = wire_type(w, ck->ntype[n]);
    /* A try await binding receives the array directly. Plain await
     * writes the optional tag and its array into the same stack. */
    const struct node* a =
        e->kind == N_PREFIX && ck->u->toks[e->tok].kind == T_TRY ? &ck->u->nodes[e->a] : e;
    if (a->kind == N_CALL) {
        uint32_t b = builtin_of(ck, a - ck->u->nodes);
        if (b && !strcmp(sys_at(b)->name, "recv")) {
            uint32_t elem = ck->types[ck->ntype[a->b]].a;
            if (byte_message(ck, elem))
                return expression(w, a->b) && record(w, e, BUILTIN, t, RECV_BYTES, dest);
            if (ck->types[elem].kind == TY_ARR)
                return expression(w, a->b) && array_message(w, e, elem, t, false, dest);
            if (packed_message(w, elem))
                return expression(w, a->b) && receive_packed(w, e, elem, t, dest);
            if (sized_message(w, elem))
                return expression(w, a->b) && receive_sized(w, e, elem, t, dest);
        }
    }
    if (a->kind == N_AWAIT && !ck->u->nodes[a->a].next && ck->types[ck->ntype[a->a]].kind == TY_TASK
        && placed_result(w, ck->types[ck->ntype[a->a]].a))
    {
        enum kind payload = wire_type(w, ck->types[ck->ntype[a->a]].a);
        return expression(w, a->a) && record(w, e, BUILTIN, t, WAIT_TASK, dest * 65536u + payload);
    }
    if (a->kind == N_AWAIT && !ck->u->nodes[a->a].next && ck->types[ck->ntype[a->a]].kind == TY_TASK
        && ck->types[ck->types[ck->ntype[a->a]].a].kind == TY_ARR)
        return expression(w, a->a) && record(w, e, BUILTIN, t, WAIT_TASK, dest);
    if ((e->kind == N_IF || e->kind == N_IFLET) && e->c && ck->ntype[e->b] == ck->ntype[n]
        && ck->ntype[e->c] == ck->ntype[n])
        return conditional(w, n, ck->ntype[n], dest);
    if (e->kind == N_SELECT)
        return choice(w, e, t, dest);
    if (e->kind == N_MATCH)
        return match(w, e, ck->ntype[n], dest);
    if (e->kind == N_BLOCK)
        return block(w, n, 0, dest, false);
    if (ck->types[ck->ntype[n]].kind == TY_OPT) {
        if (e->kind == N_NAME && tok_is(ck, e->tok, "None"))
            return record(w, e, ZERO, t, dest, 0);
        if (e->kind == N_CALL && tok_is(ck, ck->u->nodes[e->a].tok, "Some"))
            return record(w, e, BEGIN_MAKE, t, dest, 0) && record(w, e, LITERAL, BOOL, 0, 1)
                && record(w, e, INIT_FIELD, BOOL, 1, t)
                && stack_field(w, e->b, ck->types[ck->ntype[n]].a, t, 2)
                && record(w, e, END_MAKE, t, 0, 0);
    }
    if ((e->kind == N_CONS && ck->types[ck->ntype[n]].kind == TY_REC)
        || (ck->types[ck->ntype[n]].kind == TY_ENUM
            && (e->kind == N_CONS
                || (e->kind == N_NAME && !ck->u->tok_local[e->tok]
                    && ck->defs[names_lookup(ck, e->tok)].kind == D_VARIANT))))
        return stack_record(w, n, dest, 0, false, 0);
    if (e->kind == N_CALL) {
        uint32_t b = builtin_of(ck, n);
        /* A send of a holder reserves space for the packed message.
         * Its own result is scalar and has no destination. */
        if (b
            && (sys_at(b)->special == SB_NEWOBJ || !strcmp(sys_at(b)->name, "send")
                || !strcmp(sys_at(b)->name, "sendraw")))
            return emit_expression(w, n);
        if (b && (sys_at(b)->special == SB_DECODE || !strcmp(sys_at(b)->name, "encode")))
            return codec(w, e, t, dest, sys_at(b)->special == SB_DECODE);
        if (b && sys_at(b)->special == SB_EMPTY)
            return record(w, e, ZERO, t, dest, 0);
    }
    if (e->kind == N_PREFIX && ck->u->toks[e->tok].kind == T_COPY)
        return read_base(w, e->a) && record(w, e, COPY, t, dest, base_type(w, e->a));
    return emit_expression(w, n) && record(w, e, COPY, t, dest, t);
}

static bool expression(struct writer* w, uint32_t n) {
    /* At an if-let or for the node names a binding's stack, not
     * storage for the expression's result. */
    uint8_t  k = w->ck->u->nodes[n].kind;
    uint32_t dest = (k == N_IFLET || k == N_FOR || k == N_ASSIGN) ? 0 : destination(w, n);
    /* For a program start the variable slot belongs to the argument,
     * never to the fixed-size optional Cell result. */
    if (k == N_PREFIX && w->ck->u->toks[w->ck->u->nodes[n].tok].kind == T_SPAWN)
        dest = 0;
    bool ok = dest ? place_value(w, n, dest) : emit_expression(w, n);
    if (!ok && !w->unsupported)
        w->unsupported = w->ck->u->nodes[n].tok;
    return ok;
}

/* Implicit print edges are present even when no source name refers
 * to a printer. Only explicit uses outside the prelude need its global
 * buffer. Trees with custom printers and no buffer also use their G code. */
static bool uses_printers(struct checker* ck) {
    const struct unit* u = ck->u;
    if (names_find(ck, NS_ROOT, "printflush", 10) && !names_find(ck, NS_ROOT, "printbuf", 8))
        return true;
    for (uint32_t f = 0; f < u->file_count; f++) {
        if (u->files[f].ns == NS_ROOT && !(u->has_text && f == 0))
            continue;
        uint32_t end = f + 1 < u->file_count ? u->files[f + 1].tok_first : u->tok_count;
        for (uint32_t t = u->files[f].tok_first; t < end; t++) {
            uint32_t d = u->tok_def[t];
            if (d && d != UINT32_MAX && !u->tok_local[t] && def_is_prelude(ck, d)) {
                uint32_t name = ck->defs[d].tok;
                if (u->toks[name].len > 5 && !memcmp(tok_text(ck, name), "print", 5))
                    return true;
            }
        }
    }
    return false;
}

/* Globals keep the checker's initialization order, including
 * explicit empty initializers that overwrite an earlier write. */
static bool collect_globals(struct writer* w) {
    struct checker* ck = w->ck;
    uint32_t        reads = ck->gnodes[w->graph[0]].reads;
    for (uint32_t g = 1; g < ck->gnode_count; ++g)
        for (uint32_t e = ck->gnodes[g].spawns; e; e = ck->edges[e].next)
            reads |= ck->gnodes[ck->edges[e].to].reads;
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t          d = ck->prog[i];
        const struct def* def = &ck->defs[d];
        if ((def->kind != D_GLOBAL && def->kind != D_PERSIST)
            || (!w->source_print && def_is_prelude(ck, d)
                && (tok_is(ck, def->tok, "printlen") || tok_is(ck, def->tok, "printbuf"))))
            continue;
        if (def->kind == D_PERSIST) {
            /* roots_named has accumulated the entry's namespace reads,
             * including initializers. Unlike its own table, the cell
             * opens a bound table only when it reads that namespace. */
            uint32_t ns = ck->u->nodes[def->node].b;
            if (ns && !(reads & storage_mask(ck, ns)))
                continue;
        }
        if (w->nglobals == GLOBALS || wire_type(w, def->type) == UNSUPPORTED)
            return false;
        w->globals[w->nglobals++] = d;
    }
    return true;
}

static bool global_layout(struct writer* w) {
    struct checker* ck = w->ck;
    for (uint32_t i = 1; i <= w->nglobals; i++) {
        const struct def*  def = &ck->defs[w->globals[i - 1]];
        const struct node* e = &ck->u->nodes[def->node];
        uint32_t           tok = def->tok;
        if (def->kind == D_PERSIST) {
            /* A root keeps the full structural schema alongside
             * the key, which is relative to the program. */
            char    key[DEF_STR_MAX];
            uint8_t schema[SCHEMA_BYTES_MAX];
            root_key(ck, w->globals[i - 1], key);
            w->statement = 3;
            uint32_t length = shape_write(ck, def->type, schema);
            uint32_t mask = storage_mask(ck, e->b);
            if (!mask)
                return false;
            uint32_t location = global_slot(w, i) + 65536u * (uint32_t)__builtin_ctz(mask);
            if (!length || !record(w, e, GLOBAL, wire_type(w, def->type), i, location)
                || !text(w, e, NAME, STR, (const uint8_t*)key, (uint32_t)strlen(key))
                || !text(w, e, MESSAGE_SCHEMA, STR, schema, length))
                return false;
            /* The type and the full name, for a development start's warning. */
            char type[TYPE_STR_MAX];
            type_str(ck, def->type, type);
            def_str(ck, w->globals[i - 1], key);
            if (!text(w, e, NAME, STR, (const uint8_t*)type, (uint32_t)strlen(type))
                || !text(w, e, NAME, STR, (const uint8_t*)key, (uint32_t)strlen(key)))
                return false;
            continue;
        }
        w->statement = def->needs_init ? 2 : e->b ? 4 : 1;
        if (!record(w, e, GLOBAL, wire_type(w, def->type), i, global_slot(w, i)))
            return false;
        if ((def->needs_init || e->b)
            && !text(w, e, NAME, STR, (const uint8_t*)tok_text(ck, tok), tok_len(ck, tok)))
            return false;
    }
    return true;
}

static bool initialize_globals(struct writer* w) {
    struct checker* ck = w->ck;
    w->instance = 0;
    /* A variable-size global may be read or written before its initializer.
     * Place them all, empty, before evaluating any user expression. */
    for (uint32_t i = 1; i <= w->nglobals; i++) {
        const struct def* def = &ck->defs[w->globals[i - 1]];
        if (def->kind != D_GLOBAL)
            continue;
        uint32_t slot = global_slot(w, i);
        if (ck->types[def->type].kind != TY_VEC && (!slot || def->needs_init))
            continue;
        const struct node* e = &ck->u->nodes[def->node];
        enum kind          t = wire_type(w, def->type);
        if (!record(w, e, ZERO, t, slot, 0) || !record(w, e, INIT_GLOBAL, t, i, 0))
            return false;
    }
    for (uint32_t i = 1; i <= w->nglobals; i++) {
        const struct def*  def = &ck->defs[w->globals[i - 1]];
        const struct node* e = &ck->u->nodes[def->node];
        if (def->kind == D_PERSIST)
            continue;
        uint32_t  slot = global_slot(w, i);
        enum kind t = wire_type(w, def->type);
        if (!e->b && !def->needs_init)
            continue;
        if (e->b) {
            if (!(slot ? place_value(w, e->b, slot) : value(w, e->b, def->type, false)))
                return false;
        } else if (!record(w, e, ZERO, t, slot, 0))
            return false;
        if (!record(w, e, INIT_GLOBAL, t, i, 0))
            return false;
    }
    return true;
}

static bool function(struct writer* w, uint32_t d, uint32_t id) {
    struct checker*    ck = w->ck;
    const struct node* fn = &ck->u->nodes[ck->defs[d].node];
    const struct type* sig = &ck->types[ck->defs[d].type];
    uint32_t           g = w->graph[id - 1];
    w->base = 0;
    w->places = 0;
    w->instance = g;
    if (ck->defs[d].nvars) {
        if (!g)
            return false;
        check_instance(ck, g);
    }
    uint32_t* bindings = ck->gnodes[g].bindings;
    uint32_t  ret = type_results(ck, sig->b);
    w->result = g ? type_subst(ck, ret, bindings) : ret;
    enum kind result = wire_type(w, w->result);
    uint32_t  slots[LOCALS + 1] = { 0 };
    w->local = slots;
    w->ids = w->depth = 0;
    memset(w->offer, 0, sizeof w->offer);
    memset(w->held, 0, sizeof w->held);
    w->start = ck->u->toks[fn->tok].off;
    w->statement = 1;
    w->top = fn->c;
    bool scrub = w->program && fn->flags == NF_SCRUB;
    if (!fn->c || (fn->flags && !scrub) || !record(w, fn, FN, result, id, 0))
        return false;
    uint32_t head = w->count - 1;
    if (w->program) {
        uint32_t tok = ck->defs[d].tok;
        if (!text(w, fn, NAME, STR, (const uint8_t*)tok_text(ck, tok), tok_len(ck, tok)))
            return false;
    }
    uint32_t list = sig->a;
    for (uint32_t p = fn->a; p; p = ck->u->nodes[p].next) {
        uint32_t t = ck->types[list].a;
        if (!record_binding(
                w, &ck->u->nodes[p], PARAM, wire_type(w, g ? type_subst(ck, t, bindings) : t)))
            return false;
        list = ck->types[list].b;
    }
    for (uint32_t i = 1; i <= w->depth; i++)
        if (!retain(w, fn, w->local[i]))
            return false;
    if (w->program && id == 1) {
        if (!initialize_globals(w))
            return false;
        if (w->direction >= 4) {
            uint32_t arg = program_arg(ck, ck->root);
            if (!byte_message(ck, arg)) {
                uint8_t  schema[SCHEMA_BYTES_MAX];
                uint32_t len;
                if (ck->types[arg].kind == TY_PROGRAM)
                    len = shape_write(ck, TY_U64, schema);
                else if (ck->types[arg].kind == TY_OPT)
                    len = shape_write(ck, type_new(ck, TY_OPT, TY_U64, 0), schema);
                else
                    len = message_schema(w, arg, schema);
                if (!len || !text(w, fn, MESSAGE_SCHEMA, STR, schema, len))
                    return false;
            }
        }
        if (!record(w, fn, ROOT_START, UNIT, 0, w->direction))
            return false;
        w->instance = g;
    }
    uint32_t start = w->count;
    if (!(result == UNIT ? body(w, fn->c, true) : value(w, fn->c, w->result, false)))
        return false;
    if (ck->ntype[fn->c] != TY_NEVER && (!transfer(w, fn->c) || !release(w, fn, 0, w->result)))
        return false;
    if (w->app && id == IMPORT)
        w->count = start; /* Retain only the signature after checking the body. */
    else if (
        (ck->ntype[fn->c] != TY_NEVER
         || (w->program && result == UNIT && w->bytes[8 + (w->count - 1) * 16] != RETURN))
        && !record(w, &ck->u->nodes[fn->c], RETURN, result, 0, 0))
        return false;
    /* The places are known only once every inlined call is written. */
    if (w->program) {
        uint32_t places = w->st->globals + w->places;
        if (places > SYS_DATA_STACKS_MAX)
            return false;
        put32(w->bytes + 8 + 16 * head + 8, places * 2 + scrub);
    }
    return record(w, fn, END_FN, UNIT, 0, 0);
}

static int check_app(struct checker* ck, char* passes, uint32_t entries[FUNCTIONS]) {
    for (uint32_t i = 0; i < FUNCTIONS; i++) {
        uint32_t d = names_full(ck, functions[i]);
        if (!d || ck->defs[d].kind != D_FN || !ck->u->nodes[ck->defs[d].node].c) {
            out_printf(ck->u->err, "expected function %s\n", functions[i]);
            return 1;
        }
        entries[i] = d;
        program_add(ck, d);
    }
    ck->root = entries[0];
    struct stacks* st = (void*)passes;
    struct co*     co = (void*)(st + 1);
    if (program_reach(ck, passes) || check_program_types(ck) || co_mark(co, ck)
        || stacks(st, ck, co, NULL) || coroutines(co, ck, st, NULL))
        return 1;
    /* Check both directions against the exact test caller's ABI. */
    static const enum kind params[FUNCTIONS][11] = {
        { UNIT },
        { INT, INT, PAIR, INT, INT, INT, INT, INT, I32, BYTE },
        { INT, INT, PAIR, INT, INT, INT, INT, INT, I32, BYTE },
        { INT, INT },
        { INT, INT },
        { INT, INT, INT }
    };
    static const enum kind results[] = { UNIT, INT, INT, INT, UNIT, INT };
    for (uint32_t i = 0; i < FUNCTIONS; i++) {
        const struct def*  def = &ck->defs[entries[i]];
        const struct type* sig = &ck->types[def->type];
        uint32_t           list = sig->a;
        uint32_t           j = 0;
        while (list && params[i][j] && kind(ck, ck->types[list].a) == params[i][j]) {
            j++;
            list = ck->types[list].b;
        }
        if (def->nvars || list || params[i][j] || kind(ck, type_results(ck, sig->b)) != results[i])
        {
            out_printf(ck->u->err, "wrong ABI fixture signature for %s\n", functions[i]);
            return 1;
        }
    }
    return 0;
}

/* As in lang/croot.c emit_namespaces, the child tag indexes an access
 * row. Unnamed children without bindings have no storage rights. */
static bool spaces(struct writer* w) {
    struct checker*             ck = w->ck;
    const struct gnode*         main = &ck->gnodes[w->graph[0]];
    struct sys_namespace_header header = { ck->storage_count, w->last_child + 1 };
    struct sys_namespace_access root = { main->reads | 1u, main->writes | 1u };
    uint8_t                     spec[4096] = { 0 };
    uint32_t                    pos = sizeof header + header.entries * sizeof root;
    uint32_t                    len = pos + (ck->storage_count - 1) * SYS_NAMESPACE_NAME;
    if (ck->storage_count > SYS_NAMESPACE_SLOTS || len > sizeof spec)
        return false;
    memcpy(spec, &header, sizeof header);
    memcpy(spec + sizeof header, &root, sizeof root);
    for (uint32_t tag = 2; tag < header.entries; ++tag) {
        uint32_t g = w->graph[tag - 1];
        if (!w->child[tag - 1] || !w->named[g])
            continue;
        struct sys_namespace_access row = { ck->gnodes[g].reads | 1u, ck->gnodes[g].writes | 1u };
        memcpy(spec + sizeof header + tag * sizeof row, &row, sizeof row);
    }
    for (uint32_t i = 1; i < ck->storage_count; i++) {
        uint32_t tok = ck->storage_names[i];
        if (tok_len(ck, tok) >= SYS_NAMESPACE_NAME)
            return false;
        memcpy(spec + pos, tok_text(ck, tok), tok_len(ck, tok));
        pos += SYS_NAMESPACE_NAME;
    }
    return text(w, &ck->u->nodes[ck->defs[ck->root].node], SPACES, STR, spec, (len + 3) & ~3u);
}

/* Tree roots carry the same catalog key and default spawn word as
 * lang/emit.c. Whole-text fixtures have no catalog identity. Only a channel
 * or a Mailbox can import a raw peer (lang/emit.c, native_peer). */
static int catalog(struct writer* w, char* passes) {
    struct checker*    ck = w->ck;
    uint32_t           d = ck->root;
    struct sys_program info = {
        .magic = SYS_PROGRAM_MAGIC, .named = w->named[w->graph[0]] || ck->storage_count > 1
    };
    uint32_t           arg = program_arg(ck, d);
    const struct type* type = &ck->types[arg];
    if (type->kind == TY_WCHAN)
        info.direction = SYS_RIGHT_SEND;
    else if (type->kind == TY_RCHAN)
        info.direction = SYS_RIGHT_RECV;
    else if (type->kind == TY_CAP && type->a == CAP_MAILBOX)
        info.direction = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    else if (arg != TY_UNIT)
        info.direction = SYS_PROGRAM_VALUE;
    struct hasher* hs = (void*)(passes + run_pass_bytes(RUN_BUILD) - sizeof *hs);
    if ((!ck->executable && hash_code(hs, ck, d, ck->program_hash[d]) != HASH_OK)
        || hash_boot_type(hs, ck, type_plain(ck, arg), info.key.boot) != HASH_OK)
        return 2;
    memcpy(info.key.code, ck->program_hash[d], 32);
    char full[DEF_STR_MAX];
    def_str(ck, d, full);
    char* end = strrchr(full, '.');
    if (end) {
        *end = 0;
        char*       parent = strrchr(full, '.');
        const char* word = parent ? parent + 1 : full;
        if (strlen(word) < sizeof info.word)
            strcpy(info.word, word);
    }
    if (!text(w, &ck->u->nodes[ck->defs[d].node], PROGRAM, STR, (const uint8_t*)&info, sizeof info))
    {
        out_put(ck->u->err, "unsupported native input: program trailer capacity\n");
        return 1;
    }
    return 0;
}

int export_program(
    struct checker* ck,
    char*           passes,
    struct out*     file,
    struct out*     control,
    bool            app,
    bool            program,
    const char*     root) {
    /* Both drivers process one unit at a time. Keep the stream and
     * string decoder scratch off the guest worker's machine stack. */
    static uint8_t bytes[8 + RECORDS * 16];
    memcpy(bytes, "N0G2", 4);
    struct writer w = { .ck = ck, .bytes = bytes, .app = app, .program = program };
    int           status;
    if (program) {
        status = prepare_program(ck, passes, root);
        if (status)
            return status;
        struct stacks* st = (void*)passes;
        struct co*     co = (void*)(st + 1);
        if (native_validate((void*)(co + 1), ck, st, co))
            return 1;
        w.st = st;
        uint32_t arg = program_arg(ck, ck->root);
        if (ck->types[arg].kind == TY_WCHAN || ck->types[arg].kind == TY_RCHAN)
            w.direction = ck->types[arg].kind == TY_WCHAN ? 1 : 2;
        else if (ck->types[arg].kind == TY_CAP && ck->types[arg].a == CAP_MAILBOX)
            w.direction = 3;
        else if (arg != TY_UNIT && !value_argument(&w, arg, &w.direction)) {
            out_put(ck->u->err, "unsupported native input: unsupported entry argument\n");
            return 1;
        }
        w.hs = (void*)(passes + run_pass_bytes(RUN_BUILD) - sizeof *w.hs);
        struct emitter* em = (void*)(co + 1);
        w.blobs = em->blobs;
        w.blob_count = blob_slots(ck, w.blobs);
        if (w.blob_count > BLOBS_MAX) {
            ck->def = 0;
            check_error(ck, 4, "Limit", "more than %u blobs in a program", BLOBS_MAX);
            return 1;
        }
        w.named = em->named;
        w.em = em;
        w.ntypes = AGGREGATE;
        w.graph[0] = inst_of_def(em, ck->root);
        w.source_print = uses_printers(ck);
        if (!collect_globals(&w)) {
            out_put(ck->u->err, "unsupported native input: global layout or capacity\n");
            return 1;
        }
        w.entry[w.nentry++] = ck->root;
    } else {
        status = app ? check_app(ck, passes, w.entry) : check_runtime(ck, passes, w.entry);
        w.nentry = app ? FUNCTIONS : 3;
    }
    if (status)
        return status;
    for (uint32_t i = 0; i < w.nentry; i++) {
        if (!function(&w, w.entry[i], i + 1)) {
            char name[DEF_STR_MAX];
            if (program && w.unsupported) {
                const struct tok* t = &ck->u->toks[w.unsupported];
                out_printf(
                    ck->u->err,
                    "%s:%u: unsupported native input near %.*s after %u records\n",
                    def_str(ck, w.entry[i], name),
                    w.statement,
                    (int)(t->len > 40 ? 40 : t->len),
                    ck->u->src + t->off,
                    w.count);
                return 1;
            }
            out_printf(
                ck->u->err,
                "%s: unsupported native input or capacity exceeded after %u records\n",
                def_str(ck, w.entry[i], name),
                w.count);
            return 1;
        }
    }
    if (program && !outline(&w)) {
        out_put(ck->u->err, "unsupported native input: outlined function capacity\n");
        return 1;
    }
    uint32_t ops = w.count;
    if (program && (!layout(&w) || !global_layout(&w))) {
        out_put(ck->u->err, "unsupported native input: layout or capacity\n");
        return 1;
    }
    if (program && ck->storage_count > 1 && !spaces(&w)) {
        out_put(ck->u->err, "unsupported native input: namespace table\n");
        return 1;
    }
    if (program && !ck->whole_text) {
        status = catalog(&w, passes);
        if (status)
            return status;
    }
    if (w.blob_count
        && !text(
            &w,
            &ck->u->nodes[ck->defs[ck->root].node],
            ASSETS,
            STR,
            (const uint8_t*)w.blobs,
            32 * w.blob_count))
    {
        out_put(ck->u->err, "unsupported native input: blob manifest capacity\n");
        return 1;
    }
    put32(w.bytes + 4, w.count);
    if (control && emit_checked_runtime(ck, passes, w.entry, control))
        return 1;
    const char* body = (const char*)w.bytes + 8;
    out_bytes(file, (const char*)w.bytes, 8);
    out_bytes(file, body + 16 * ops, 16 * (w.count - ops));
    out_bytes(file, body, 16 * ops);
    return 0;
}

#ifndef NATIVE_GUEST
static void stream(void* arg, const char* bytes, uint32_t len) {
    fwrite(bytes, 1, len, arg);
}

/* apps/source.c records direct edges after the executable reach
 * pass. Emit one level here too. Compiling each dependency will
 * expose its own edges, not the reach of the original root. */
static void digest(const uint8_t bytes[32]) {
    for (unsigned i = 0; i < 32; i++)
        printf("%02x", bytes[i]);
}

static int dependencies(struct checker* ck, char* passes, const char* root) {
    int status = prepare_program(ck, passes, root);
    if (status)
        return status;
    struct stacks* st = (void*)passes;
    struct co*     co = (void*)(st + 1);
    if (native_validate((void*)(co + 1), ck, st, co))
        return 1;
    struct hasher* hs = (void*)passes;
    uint32_t       d = ck->root;
    uint8_t        boot[32];
    if ((!ck->executable && hash_code(hs, ck, d, ck->program_hash[d]) != HASH_OK)
        || hash_boot_type(hs, ck, type_plain(ck, program_arg(ck, d)), boot) != HASH_OK)
        return 2;
    digest(ck->program_hash[d]);
    putchar(' ');
    digest(boot);
    putchar('\n');
    _Static_assert(sizeof(struct hasher) >= DEFS_MAX * sizeof(uint32_t), "reuse the hasher");
    uint32_t* targets = (void*)hs;
    uint32_t  count = program_requirements(ck, targets, DEFS_MAX);
    for (uint32_t j = 0; j < count; j++) {
        uint32_t i = targets[j];
        char     name[DEF_STR_MAX];
        printf("%s ", ck->defs[i].binary ? "binary" : "prog");
        digest(ck->program_hash[i]);
        printf(" %s\n", def_str(ck, i, name));
    }
    return ferror(stdout) ? 2 : 0;
}

int main(int argc, char** argv) {
    bool deps = argc > 1 && !strcmp(argv[1], "--dependencies");
    bool check = argc > 1 && !strcmp(argv[1], "--check");
    bool app = argc > 1 && !strcmp(argv[1], "--app");
    bool program = argc > 1 && !strcmp(argv[1], "--program");
    if (app || program || check || deps) {
        argv++;
        argc--;
    }
    if (deps ? argc != 3 : check ? (argc != 2 && argc != 3) : (argc != 3 && (app || argc != 4))) {
        fputs(
            "usage: export src output [control.c] | export --app src output | export --program src "
            "root output | export --program file.g output | export --check dir-or-file [name] | "
            "export --dependencies src root\n",
            stderr);
        return 2;
    }
    const char* root = (program && argc == 4) || (check && argc == 3) ? argv[2] : NULL;
    FILE*       output = check || deps ? stdout : fopen(root ? argv[3] : argv[2], "wb");
    FILE*       control = !program && argc == 4 ? fopen(argv[3], "wb") : NULL;
    size_t      unit = run_unit_bytes();
    char*       arena = malloc(unit + sizeof(struct checker) + run_pass_bytes(RUN_BUILD));
    if (!output || (!program && argc == 4 && !control) || !arena) {
        perror("export");
        return 2;
    }
    struct out  err = { stream, stderr };
    struct unit u;
    run_unit(&u, arena, 1, &err);
    struct checker* ck = (void*)(arena + unit);
    int             status = 1;
    size_t          len = strlen(argv[1]);
    bool            single = len > 2 && !strcmp(argv[1] + len - 2, ".g");
    bool            loaded =
        (program || check) && single
            ? tree_text(&u, argv[1]) && tree_load(&u, "src", 1)
            : tree_load(&u, argv[1], 0);
    if (!loaded)
        status = 2;
    else if (!parse(&u)) {
        char*    passes = (void*)(ck + 1);
        uint32_t errors = check_begin(ck, &u);
        if (deps) {
            status = dependencies(ck, passes, argv[2]);
        } else if (check) {
            struct out report = { stream, stdout };
            if (single || root)
                status = run_program(ck, passes, root, 0, &report);
            else
                status = check_tree(ck, passes, &report, native_validate);
        } else if (!errors || program) {
            struct out file = { stream, output }, c = { stream, control };
            status = export_program(ck, passes, &file, control ? &c : NULL, app, program, root);
            if (ferror(output) || (control && ferror(control)))
                status = 2;
        }
    }
    free(arena);
    if (control && fclose(control))
        status = 2;
    if (fclose(output))
        status = 2;
    return status;
}
#endif
