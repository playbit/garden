/* lang/sys.c: the sys surface of the Garden app language, one function per
 * op of cell/sys.h (docs/lang.md section 2, "The ABI, generated"), and the
 * language's own builtins beside it: the words that are calls rather than
 * syntax. A table from name to signature; the checker resolves a name here
 * after the program's own definitions. Every number stays in cell/sys.h:
 * the emitter (A4) names the ops, this file only types them. */
#include <string.h>
#include "lang/check.h"

/* The signature is written as in lang.md's table, without the names: the
 * parameter types separated by commas, then "->" and the result. T and U
 * are type variables. The ones that a signature cannot say are special. */
static const struct builtin builtins[] = {
    /* the sys surface */
    { "write", "str", SB_NONE },
    { "exit", "int", SB_NONE },
    { "clock", "-> int", SB_NONE },
    { "walltime", "-> int", SB_NONE },
    { "randombytes", "wchan arr byte, view byte -> bool", SB_NONE },
    { "nop", "-> int", SB_NONE }, /* Decision: the slot's result, 0, so that a program can read
                                     it, which makes the call synchronous (lang/ccall.c) */
    { "ticks", "-> int", SB_NONE },
    { "hz", "-> int", SB_NONE },
    /* Decision: opt, None for any refusal of sv's: another cell's use of sv's
     * pool, or the size of an object another cell sent, must not end this
     * one; try is the fatal form (lang.md 4, "Failure is explicit") */
    { "memcreate", "int -> opt cap Memory", SB_NONE },
    { "memsize", "cap Memory -> int", SB_NONE },
    { "map", "cap Memory -> opt view byte", SB_NONE },
    { "drop", "", SB_DROP }, /* the early drop of a cap, wchan, rchan or task (lang.md 4) */
    { "trunc", "float -> int", SB_NONE }, /* Decision: the one numeric conversion, the integer part
                                             toward zero, since the prelude's float printer needs
                                             it; out of range ends the cell */
    { "sendraw", "cap Channel, str, opt cap Any -> bool", SB_NONE },
    /* the Display (cell/sys.h DISPLAY_INFO, DISPLAY_MAP, DISPLAY_PRESENT;
     * docs/m4.md 2). Decision: opt, None for sv's refusal, as map's: a
     * capability that arrived is the sender's word, and a present before
     * the last is on screen is the program's pacing to meet */
    { "displayinfo", "", SB_DISPLAYINFO }, /* displayinfo T d -> opt T: sys_display_info */
    { "displaymap", "cap Display, int -> opt view byte", SB_NONE },
    { "displaypresent", "cap Display, int -> opt int", SB_NONE }, /* the frame's number */
    { "clipboardopen", "ref cap Clipboard -> opt wchan arr byte, opt rchan arr byte", SB_NONE },
    { "frames", "", SB_FRAMES }, /* frames T -> rchan T: the cell's FRAME events, typed */
    { "inputs", "", SB_INPUTS }, /* inputs T -> rchan T: the cell's INPUT events, typed */
    /* bytes (lang.md 2, "The ABI, generated"; docs/lang_plan.md A6c) */
    { "encode", "T -> arr byte", SB_NONE },    /* a flat value's bytes: the inverse of decode */
    { "store", "view byte, int, T", SB_NONE }, /* store bytes off v: v's bytes at off, checked */
    { "load", "", SB_LOAD },                   /* load T bytes off -> T: a number at off */
    { "recordmount", "cap Space -> int", SB_NONE },
    { "recordstage", "int -> int", SB_NONE },
    { "recordwrite", "int, str -> int", SB_NONE },
    { "recordread", "str, int, view byte -> int", SB_NONE },
    { "recordhash", "str, int, int -> int, arr 32 byte", SB_NONE },
    { "recordfinish", "str -> int", SB_NONE },
    { "recordpublish", "str -> int", SB_NONE },
    { "sha256", "str -> arr 32 byte", SB_NONE }, /* lib/sha256.c: the content address */
    /* conversions (lang.md 2): a scalar's name is the checked conversion to it */
    { "int", "", SB_CONV },
    { "byte", "", SB_CONV },
    { "float", "", SB_CONV },
    { "i8", "", SB_CONV },
    { "i16", "", SB_CONV },
    { "i32", "", SB_CONV },
    { "u16", "", SB_CONV },
    { "u32", "", SB_CONV },
    { "u64", "", SB_CONV },
    { "f32", "", SB_CONV },
    /* channels (lang.md 4) */
    { "send", "wchan T, T -> bool", SB_NONE },
    { "recv", "rchan T -> opt T", SB_NONE },
    { "clone", "", SB_CLONE },       /* clone h -> the same type: a second holder of a
                                        wchan or rchan; of a Memory capability, one that
                                        reads */
    { "channel", "", SB_CHANNEL },   /* channel T, channel T n -> wchan T, rchan T */
    { "endpoint", "", SB_ENDPOINT }, /* endpoint T -> wchan T, rchan T: the boot channel, typed */
    { "sleep", "", SB_SLEEP },       /* sleep n: refused until sv has a timer op (lang.md 4) */
    /* values (lang.md 2 and 3) */
    { "print", "", SB_PRINT }, /* the one variadic builtin, a statement */
    { "push", "", SB_PUSH },   /* push xs v -> ref T, xs a buffer T or buffer n T */
    { "trim", "", SB_TRIM },   /* trim xs: gives the pages above its top back */
    { "newobj", "", SB_NEWOBJ },
    { "openobj", "", SB_OPENOBJ },
    { "moveobj", "", SB_MOVEOBJ },
    { "objref", "", SB_OBJREF },
    { "commit", "", SB_COMMIT }, /* commit a b: the roots named written back, durable */
    { "decode", "", SB_DECODE }, /* decode T bytes -> opt T */
    { "buffer", "", SB_EMPTY },  /* a type written as a value is its empty value */
    { "arr", "", SB_EMPTY },     /* arr n T, its zero value; arr T has none */
    /* programs (docs/source.md 8, 11) */
    { "prog", "", SB_PROG }, /* prog f -> prog T: f's code hash, T its boot endpoint's type */
};

#define BUILTIN_COUNT (sizeof builtins / sizeof builtins[0])

uint32_t sys_lookup(const char* s, uint32_t len) {
    for (uint32_t i = 0; i < BUILTIN_COUNT; i++) {
        if (strlen(builtins[i].name) == len && memcmp(builtins[i].name, s, len) == 0) {
            return i + 1;
        }
    }
    return 0;
}

const struct builtin* sys_at(uint32_t i) {
    return &builtins[i - 1];
}

/* ---- the signature strings -------------------------------------------- */

/* The next word of a signature: letters, or "->", or ","; empty at the end. */
static uint32_t sig_word(const char** s, const char** word) {
    while (**s == ' ') {
        (*s)++;
    }
    *word = *s;
    while (**s != 0 && **s != ' ' && **s != ',') {
        (*s)++;
    }
    uint32_t len = (uint32_t)(*s - *word);
    if (len == 0 && **s == ',') {
        (*s)++;
        return 1; /* the comma itself */
    }
    return len;
}

static int word_is(const char* word, uint32_t len, const char* what) {
    return strlen(what) == len && memcmp(word, what, len) == 0;
}

/* One type of a signature, a prefix word and its argument. Bounded by the
 * length of the string. */
static uint32_t sig_type(struct checker* ck, const char** s) {
    static const char* const scalars[] = {
        "int", "byte", "float", "bool", "i8", "i16", "i32", "u16", "u32", "u64", "f32", "cell"
    };
    static const struct {
        const char* word;
        uint8_t     kind;
    } cons[] = {
        { "view", TY_VIEW },   { "arr", TY_ARR },   { "buffer", TY_VEC }, { "slice", TY_SLICE },
        { "ref", TY_REF },     { "opt", TY_OPT },   { "link", TY_LINK },  { "wchan", TY_WCHAN },
        { "rchan", TY_RCHAN }, { "task", TY_TASK },
    };
    const char* word;
    uint32_t    len = sig_word(s, &word);
    const char* after = *s;
    const char* digits;
    uint32_t    count_len = sig_word(&after, &digits);
    if (word_is(word, len, "arr") && count_len > 0 && digits[0] >= '0' && digits[0] <= '9') {
        uint32_t count = 0; /* arr n T */
        for (uint32_t i = 0; i < count_len; i++) {
            count = count * 10 + (uint32_t)(digits[i] - '0');
        }
        *s = after;
        return type_new(ck, TY_FIX, sig_type(ck, s), count);
    }
    for (uint32_t i = 0; i < sizeof scalars / sizeof scalars[0]; i++) {
        if (word_is(word, len, scalars[i])) {
            return TY_INT + i;
        }
    }
    if (word_is(word, len, "str")) {
        return type_new(ck, TY_SLICE, TY_BYTE, 0);
    }
    for (uint32_t i = 0; i < sizeof cons / sizeof cons[0]; i++) {
        if (word_is(word, len, cons[i].word)) {
            return type_new(ck, cons[i].kind, sig_type(ck, s), 0);
        }
    }
    if (word_is(word, len, "cap")) {
        len = sig_word(s, &word);
        uint32_t kind =
            word_is(word, len, "Memory")      ? CAP_MEMORY
            : word_is(word, len, "Channel")   ? CAP_CHANNEL
            : word_is(word, len, "Space")     ? CAP_SPACE
            : word_is(word, len, "Clipboard") ? CAP_CLIPBOARD
            : word_is(word, len, "Display")   ? CAP_DISPLAY
            : word_is(word, len, "Input")
                ? CAP_INPUT
                : CAP_ANY;
        return type_new(ck, TY_CAP, kind, 0);
    }
    if (word_is(word, len, "T")) {
        return type_new(ck, TY_VAR, 0, 0);
    }
    if (word_is(word, len, "U")) {
        return type_new(ck, TY_VAR, 1, 0);
    }
    return TY_ERR; /* a typo in this file; the table is checked by the tests */
}

/* The signature types of the builtins, into ck->sys_sig. */
void sys_init(struct checker* ck) {
    for (uint32_t i = 0; i < BUILTIN_COUNT; i++) {
        const char* s = builtins[i].sig;
        uint32_t    items[FN_PARAMS_MAX];
        uint32_t    count = 0;
        uint32_t    params = 0;
        ck->sys_sig[i] = 0;
        if (builtins[i].special != SB_NONE) {
            continue;
        }
        /* Bound: every turn consumes a word. */
        while (*s != 0) {
            const char* word;
            const char* at = s;
            uint32_t    len = sig_word(&at, &word);
            if (len == 0) {
                break;
            }
            if (word_is(word, len, ",")) {
                s = at;
                continue;
            }
            if (word_is(word, len, "->")) {
                params = type_list(ck, items, count);
                count = 0;
                s = at;
                continue;
            }
            items[count++] = sig_type(ck, &s);
        }
        if (strstr(builtins[i].sig, "->") != NULL) {
            ck->sys_sig[i] = type_new(ck, TY_FN, params, type_list(ck, items, count));
        } else {
            ck->sys_sig[i] = type_new(ck, TY_FN, type_list(ck, items, count), 0);
        }
    }
}
