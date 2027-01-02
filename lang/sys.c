/* lang/sys.c: the sys surface of the Garden app language, one function per
 * op of cell/sys.h (docs/lang.md section 2, "The ABI, generated"), and the
 * language's own builtins beside it: the words that are calls rather than
 * syntax. A table from name to signature; the checker resolves a name here
 * after the program's own definitions. The prelude and standard device namespaces
 * declare builtins with signatures for a reader of the source.
 * Every number stays in cell/sys.h: the emitter (A4) names the ops, this
 * file only types them. */
#include <string.h>
#include "lang/check.h"

/* The signature lists value parameter types separated by commas, then "->"
 * and the results. T and U are type variables. sys_init checks declarations
 * against these signatures. Special forms can also take type arguments. */
static const struct builtin builtins[] = {
    /* the sys surface */
    { "write", "str", SB_NONE },
    { "exit", "int", SB_NONE },
    { "monotime", "-> MonoTime", SB_NONE },
    { "walltime", "-> int", SB_NONE },
    { "randombytes", "view byte -> bool", SB_NONE },
    { "nop", "-> int", SB_NONE }, /* Decision: the slot's result, 0, so that a program can read
                                     it, which makes the call synchronous (lang/ccall.c) */
    { "cpuTicks", "-> int", SB_NONE },
    { "cpuHz", "-> int", SB_NONE },
    /* Decision: opt, None for any refusal of Bedrock's: another cell's use of Bedrock's
     * pool, or the size of an object another cell sent, must not end this
     * one; try is the fatal form (lang.md 4, "Failure is explicit") */
    { "memcreate", "int -> opt cap Memory", SB_NONE },
    { "memread", "cap Memory, int, view byte -> bool", SB_NONE },
    { "memwrite", "cap Memory, int, str -> bool", SB_NONE },
    { "memsize", "cap Memory -> int", SB_NONE },
    { "map", "cap Memory -> opt view byte", SB_NONE },
    { "drop", "", SB_DROP }, /* the early drop of a cap, wchan, rchan or task (lang.md 4) */
    { "sendraw", "cap Channel, str, opt cap Any -> bool", SB_NONE },
    /* the Display (cell/sys.h DISPLAY_INFO, DISPLAY_MAP, DISPLAY_PRESENT;
     * docs/m4.md 2). Decision: opt, None for Bedrock's refusal, as map's: a
     * capability that arrived is the sender's word, and a present before
     * the last is on screen is the program's pacing to meet */
    { "std.display.info",
      "cap Display -> opt T",
      SB_DISPLAYINFO }, /* std.display.info T d -> opt T: sys_display_info */
    { "std.display.map", "cap Display, int -> opt view byte", SB_NONE },
    { "std.display.present", "cap Display, int -> opt int", SB_NONE }, /* the frame's number */
    { "std.mailbox.post", "wchan T, T -> bool", SB_NONE },
    { "std.mailbox.packets", "cap Mailbox -> wchan arr byte, rchan Packet", SB_NONE },
    { "std.mailbox.split", "cap Mailbox -> wchan T, rchan T", SB_SPLIT },
    { "std.mailbox.valid", "ref rchan T -> bool", SB_NONE },
    { "std.mailbox.offer", "ref wchan arr byte, str -> int, opt cap Mailbox", SB_NONE },
    { "std.mailbox.prefetch", "ref rchan arr byte, int -> bool", SB_NONE },
    { "std.mailbox.submit", "ref wchan arr byte, str -> int", SB_NONE },
    { "std.mailbox.share", "ref wchan T, str, ref cap Memory -> int", SB_NONE },
    { "std.mailbox.submit_many", "ref wchan arr byte, str, int, view int -> bool", SB_NONE },
    { "std.clipboard.device.open",
      "ref cap Clipboard -> opt wchan arr byte, opt rchan arr byte",
      SB_NONE },
    { "std.display.frames",
      "-> rchan T",
      SB_FRAMES }, /* frames T -> rchan T: the cell's FRAME events, typed */
    { "std.instance.spaces",
      "ref cap Instance, str -> int, opt cap Space, opt cap Space",
      SB_NONE },
    { "std.instance.open_boot", "ref cap Instance, str, ref opt cap prog T -> int", SB_NONE },
    { "std.instance.start_program",
      "ref cap Instance, str, ref cap prog T, int, ref opt cap Space, ref opt cap Space, "
      "ref opt T -> int, u64, opt cell",
      SB_NONE },
    { "std.instance.start0",
      "ref cap Instance, str, ref cap Memory, int, ref opt cap Memory, int, ref opt cap Space, ref "
      "opt cap Space -> int, u64, opt cell",
      SB_NONE },
    { "std.instance.group0",
      "ref cap Instance, str, ref cap Memory, int, ref opt cap Memory, int, ref opt cap Space, ref "
      "opt cap Space -> int, u64, opt cell",
      SB_NONE },
    { "std.instance.finish", "ref cell -> opt Completion", SB_NONE },
    { "std.instance.start",
      "ref cap Instance, str, ref cap Memory, int, ref opt cap Memory, int, ref opt cap Space, ref "
      "opt cap Space, "
      "ref opt T -> int, u64, opt cell",
      SB_NONE },
    { "std.instance.stop", "ref cap Instance, int, u64 -> int", SB_NONE },
    { "std.instance.inspect", "ref cap Instance, u32, u64, u64, view byte -> int", SB_NONE },
    { "std.input.write", "ref cap Input, str -> int", SB_NONE },
    { "std.input.caret", "cap Input, u32, u32, f32, f32, f32, f32 -> bool", SB_NONE },
    { "std.input.events",
      "-> rchan T",
      SB_INPUTS }, /* inputs T -> rchan T: the cell's INPUT events, typed */
    /* bytes (lang.md 2, "The ABI, generated"; docs/lang_plan.md A6c) */
    { "encode", "T -> arr byte", SB_NONE }, /* a flat value's bytes: the inverse of decode */
    { "std.blit", "view byte, str", SB_NONE },
    { "store", "view byte, int, T", SB_NONE }, /* store bytes off v: v's bytes at off, checked */
    { "load", "", SB_LOAD },                   /* load T bytes off -> T: a number at off */
    /* atomics on shared bytes (lang.md 2, "Atomics"; src/std/atomic.g):
     * sequentially consistent, an integer at an aligned address, checked */
    { "std.atomic.load", "str, int -> T", SB_LOAD }, /* std.atomic.load T bytes off */
    { "std.atomic.store", "view byte, int, T", SB_NONE },
    { "std.atomic.add", "view byte, int, T -> T", SB_NONE },  /* the old value */
    { "std.atomic.swap", "view byte, int, T -> T", SB_NONE }, /* the old value */
    { "std.atomic.cas", "view byte, int, T, T -> bool", SB_NONE },
    { "std.atomic.fence", "", SB_NONE },
    { "std.binary_cache.assets", "ref cap Memory, int, ref opt cap Memory, int -> int", SB_NONE },
    { "std.binary_cache.read", "arr 32 byte -> int, opt cap Memory", SB_NONE },
    { "std.space.write", "ref cap Space, int, str -> int", SB_NONE },
    { "std.space.read", "ref cap Space, int, view byte -> int", SB_NONE },
    { "std.kvts.reset", "str -> int", SB_NONE },
    { "std.kvts.insert", "str -> int", SB_NONE },
    { "std.kvts.begin", "bool -> int", SB_NONE },
    { "std.instance.identity", "-> arr 16 byte", SB_NONE },
    { "std.replica.adapt", "rchan ReplicaBoot -> rchan ReplicaBoot", SB_NONE },
    { "std.replica.identify", "cap Space -> opt arr 16 byte", SB_NONE },
    { "std.replica.restrict", "cap Space -> opt cap Space", SB_NONE },
    { "std.replica.selected", "ref cap Space, view byte -> int", SB_NONE },
    { "std.replica.unwatch", "->", SB_NONE },
    { "std.kvts.selected", "ref cap Space, str, bool -> int", SB_NONE },
    { "std.kvts.cancel", "->", SB_NONE },
    { "std.replica.root", "str, view byte -> int, u64", SB_NONE },
    { "std.instance.changes", "-> rchan bool", SB_NONE },
    { "std.kvts.pull", "str -> int", SB_NONE },
    { "std.kvts.snapshot", "str, bool -> int", SB_NONE },
    { "std.kvts.feed", "str -> int", SB_NONE },
    { "std.kvts.next", "view byte -> int, int", SB_NONE },
    { "std.replica.open", "str, view byte, bool -> int", SB_NONE },
    { "std.replica.publish", "ref wchan arr byte, u64, str -> int", SB_NONE },
    { "std.replica.limits", "str -> int", SB_NONE },
    { "std.replica.flush", "-> int", SB_NONE },
    { "std.replica.retire", "str -> int", SB_NONE },
    { "std.replica.read", "str, view byte -> int", SB_NONE },
    { "std.replica.write", "str, str -> int", SB_NONE },
    { "std.replica.usage", "str -> int, int", SB_NONE },
    { "recordmount", "cap Space -> int", SB_NONE },
    { "yield", "", SB_NONE },
    { "recordstage", "int -> int", SB_NONE },
    { "recordedit", "int, int, str -> int", SB_NONE },
    { "recordeditread", "int, int, view byte -> int", SB_NONE },
    { "recordadopt", "int, int -> int", SB_NONE },
    { "recordwrite", "int, str -> int", SB_NONE },
    { "recordread", "str, int, view byte -> int", SB_NONE },
    { "recordhash", "str, int, int -> int, arr 32 byte", SB_NONE },
    { "recordhashstep", "int, str, int, int, view byte -> int", SB_NONE },
    { "recordfinish", "str -> int", SB_NONE },
    { "recordpublish", "str -> int", SB_NONE },
    { "recordretry", "int -> int", SB_NONE },
    { "recorddrop", "str -> int", SB_NONE },
    { "recordgrant", "str -> int, opt cap Space", SB_NONE },
    { "recordmap", "cap Space, int -> int, str", SB_NONE },
    { "std.crypto.ghashmul", "u64, u64, u64, u64 -> arr 2 u64", SB_NONE },
    { "std.crypto.aes", "str, str -> arr 16 byte", SB_NONE },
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
    { "lend", "", SB_LEND },
    { "clone", "", SB_CLONE },     /* clone h -> the same type: a second holder of a
                                      wchan or rchan; of a Memory capability, one that
                                      reads */
    { "channel", "", SB_CHANNEL }, /* channel T, channel T n -> wchan T, rchan T */
    /* values (lang.md 2 and 3) */
    { "print", "", SB_PRINT }, /* the one variadic builtin, a statement */
    { "push", "", SB_PUSH },   /* push xs v -> ref T, xs a buffer T or buffer n T */
    { "trim", "", SB_TRIM },   /* trim xs: gives the pages above its top back */
    { "newobj", "", SB_NEWOBJ },
    { "openobj", "", SB_OPENOBJ },
    { "moveobj", "", SB_MOVEOBJ },
    { "objref", "", SB_OBJREF },
    { "commit", "", SB_COMMIT }, /* commit a b: the roots named written back, durable */
    { "erasebytes", "view byte", SB_ERASEBYTES },
    { "decode", "", SB_DECODE }, /* decode T bytes -> opt T */
    { "buffer", "", SB_EMPTY },  /* a type written as a value is its empty value */
    { "arr", "", SB_EMPTY },     /* arr n T, its zero value; arr T has none */
    /* programs (docs/source.md 8, 11) */
    { "bedrock", "", SB_BEDROCK },
    { "binary", "", SB_BINARY },
    { "prog", "", SB_PROG }, /* prog f -> prog T or prog0, according to f's parameter */
    { "sourceof", "", SB_SOURCEOF },
};

#define BUILTIN_COUNT (sizeof builtins / sizeof builtins[0])

uint32_t sys_lookup(const char* s, uint32_t len) {
    if (len == 0) {
        return 0; /* no builtin's name is empty */
    }
    for (uint32_t i = 0; i < BUILTIN_COUNT; i++) {
        const char* name = builtins[i].name;
        /* the first byte rules out most names before strlen counts them */
        if (name[0] == s[0] && strlen(name) == len && memcmp(name, s, len) == 0) {
            return i + 1;
        }
    }
    return 0;
}

const struct builtin* sys_at(uint32_t i) {
    return &builtins[i - 1];
}

uint32_t sys_declarable(const char* s, uint32_t len) {
    uint32_t i = sys_lookup(s, len);
    return i != 0 && builtins[i - 1].special == SB_NONE ? i : 0;
}

const char* sys_named(uint32_t i) {
    return strstr(builtins[i - 1].sig, "MonoTime") != NULL ? "MonoTime" : NULL;
}

uint32_t sys_monotime(struct checker* ck) {
    uint32_t sig = ck->sys_sig[sys_lookup("monotime", 8) - 1];
    return sig == TY_ERR ? TY_ERR : type_results(ck, ck->types[sig].b);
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

/* MonoTime in a signature: the prelude's type of that name, a point stored
 * as an int (src/prelude.g), so that monotime gives a reading of the clock
 * and no span (lang.md 2, "Points"). A tree whose root has no such type, a
 * test's, gets the int it is stored as. One that names something else
 * MonoTime has no monotime: TY_ERR, said. */
static uint32_t sig_monotime(struct checker* ck) {
    uint32_t d = names_find(ck, NS_ROOT, "MonoTime", 8);
    if (d == 0) {
        return TY_INT;
    }
    uint32_t t = TY_ERR;
    if (type_def_named(ck, d)) {
        resolve_quiet(ck, d);
        check_def(ck, d);
        t = type_of_def(ck, d);
    }
    if (t == TY_ERR || ck->types[t].kind != TY_INT || ck->defs[d].span == 0) {
        ck->def = d;
        check_error(ck, 8, "Type", "MonoTime is the point of an int the builtin monotime gives");
        ck->def = 0;
        return TY_ERR;
    }
    return t;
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
    if (word_is(word, len, "ReplicaBoot")) {
        uint32_t d = names_full(ck, "std.replica.Boot");
        return d && ck->defs[d].kind == D_TYPE ? type_of_def(ck, d) : TY_ERR;
    }
    if (word_is(word, len, "Completion")) {
        uint32_t d = names_full(ck, "std.instance.Completion");
        return d && ck->defs[d].kind == D_TYPE ? type_of_def(ck, d) : TY_ERR;
    }
    if (word_is(word, len, "Packet")) {
        uint32_t d = names_full(ck, "std.mailbox.Packet");
        return d && ck->defs[d].kind == D_TYPE ? type_of_def(ck, d) : TY_ERR;
    }
    if (word_is(word, len, "MonoTime")) {
        return sig_monotime(ck);
    }
    for (uint32_t i = 0; i < sizeof cons / sizeof cons[0]; i++) {
        if (word_is(word, len, cons[i].word)) {
            return type_new(ck, cons[i].kind, sig_type(ck, s), 0);
        }
    }
    if (word_is(word, len, "cap")) {
        len = sig_word(s, &word);
        if (word_is(word, len, "prog"))
            return type_new(ck, TY_PROGRAM, sig_type(ck, s), 0);
        uint32_t kind =
            word_is(word, len, "Memory")      ? CAP_MEMORY
            : word_is(word, len, "Channel")   ? CAP_CHANNEL
            : word_is(word, len, "Instance")  ? CAP_INSTANCE
            : word_is(word, len, "Mailbox")   ? CAP_MAILBOX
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

/* The signature type of builtin i from its string, or TY_ERR. */
static uint32_t sig_parse(struct checker* ck, uint32_t i) {
    const char* s = builtins[i].sig;
    uint32_t    items[FN_PARAMS_MAX];
    uint32_t    count = 0;
    uint32_t    params = 0;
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
        return type_new(ck, TY_FN, params, type_list(ck, items, count));
    }
    return type_new(ck, TY_FN, type_list(ck, items, count), 0);
}

/* ---- the declarations ------------------------------------------------- */

/* Check the declaration's signature against the intrinsic's, named types included. */
void sys_check_decl(struct checker* ck, uint32_t i, uint32_t d, uint32_t said) {
    char     x[TYPE_STR_MAX];
    char     y[TYPE_STR_MAX];
    uint32_t sig = ck->sys_sig[i];
    /* A namespaced builtin can depend on a type missing from the tree.
     * Do not accept a substitute signature for a reachable declaration. */
    if (sig == TY_ERR && said != TY_ERR && ck->defs[d].builtin) {
        ck->def = d;
        check_error(
            ck, 8, "Type", "cannot resolve the signature of the builtin %s", builtins[i].name);
        ck->def = 0;
        return;
    }
    if (said == TY_ERR || sig == TY_ERR || said == sig) {
        return; /* said, or the same */
    }
    ck->def = d;
    check_error(
        ck,
        8,
        "Type",
        "the builtin %s is %s, declared %s",
        builtins[i].name,
        type_str(ck, sig, y), /* as this tree has it: an int where it has no MonoTime */
        type_str(ck, said, x));
    ck->def = 0;
}

/* The signature types of the builtins, into ck->sys_sig, from the table:
 * the emitted C and the runtime are written for exactly these
 * (lang/ccall.c), whatever a tree's prelude says. Then the prelude's
 * declarations (lang/names.c declare) are held to them, so that what a
 * reader finds declared is what the compiler does: a declaration that says
 * another signature is refused, and a prelude that declares one builtin
 * declares every one that has a signature. A tree whose root declares
 * none, a test's, has the builtins all the same.
 * Decision: at the start of a check (lang/check.c check) and not when the
 * names are built, so that what only reads or edits a tree, a session's
 * put, takes a prelude between two edits: one declaration put before the
 * next, or MonoTime before its Duration (docs/source.md 6, "A put may
 * leave a session that does not check"). */
void sys_init(struct checker* ck) {
    _Static_assert(BUILTIN_COUNT <= SYS_MAX, "the builtins fit the checker's tables");
    uint32_t first = 0;
    for (uint32_t i = 0; i < BUILTIN_COUNT; i++) {
        ck->sys_sig[i] = 0;
        if (!builtins[i].sig[0] && builtins[i].special != SB_NONE) {
            continue;
        }
        ck->sys_sig[i] = sig_parse(ck, i);
        uint32_t d = ck->sys_decl[i];
        if (d && !ck->defs[d].builtin) {
            resolve_quiet(ck, d);
            sys_check_decl(ck, i, d, fn_sig(ck, d));
            if (!first)
                first = d;
        }
    }
    for (uint32_t i = 0; first != 0 && i < BUILTIN_COUNT; i++) {
        if (builtins[i].special == SB_NONE && !strchr(builtins[i].name, '.')
            && ck->sys_decl[i] == 0)
        {
            ck->def = first;
            check_error(ck, 32, "Undefined", "the prelude declares no %s", builtins[i].name);
            ck->def = 0;
        }
    }
}
