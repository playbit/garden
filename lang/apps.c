/* lang/apps.c: the apps of a tree (docs/source.md 11): every constant of
 * the root namespace's App, a rec, held to the app index's limits by the
 * tree's check and folded into the value of its entry in the index
 * (docs/store.md, "The source graph"), and entries read back and listed.
 * This is the compiler's side of the index; where the entries are kept,
 * and when they are written, is lang/index.c's.
 *
 * An entry: its version 1, a zero byte, the full name's length (2 bytes),
 * the record's size (4), the schema (32), the record, the full name. The
 * schema is the code hash of the App the record was folded with, so that a
 * reader decodes exactly the entries of the App it knows: a code hash is
 * structural, and two Apps of one code hash have fields of the same types
 * in the same order, one layout, whatever the fields' names and a prog's
 * T. The record is the constant's folded value as encode lays out the rec
 * (lang/layout.c), a prog as its program's code hash. All integers are
 * little-endian. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/layout.h"
#include "lang/run.h"
#include "lib/kv.h"

/* The App this reader decodes, src/prelude.g's: its code hash, the second
 * hash `lang hash src App` prints, which lang/test.sh holds this to, so
 * that a change to App in src/ without its reader fails make; and its
 * layout, as encode gives it: name, a buffer 64 byte, at 0 (a length of 8
 * bytes, then the bytes), about, a buffer 256 byte, at 72, main, a prog,
 * at 336, 368 bytes. */
static const char APP_SCHEMA[] = "47052f10959f4e51466b4d0083da53b7b5f2aad0d939cf215daa610db3397b84";
#define APP_SIZE      368u
#define APP_NAME_MAX  64u
#define APP_ABOUT_AT  72u
#define APP_ABOUT_MAX 256u
#define APP_MAIN_AT   336u

static uint32_t get32(const uint8_t* b) {
    return (uint32_t)b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16 | (uint32_t)b[3] << 24;
}

static uint64_t get64(const uint8_t* b) {
    return (uint64_t)get32(b) | (uint64_t)get32(b + 4) << 32;
}

static void put_le(uint8_t* b, uint32_t v, uint32_t size) {
    for (uint32_t i = 0; i < size; i++) {
        b[i] = (uint8_t)(v >> (8 * i));
    }
}

static void hex(const uint8_t h[32], char out[65]) {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < 32; i++) {
        out[2 * i] = digits[h[i] >> 4];
        out[2 * i + 1] = digits[h[i] & 15];
    }
    out[64] = 0;
}

/* ---- the check and the fold ---------------------------------------------- */

/* The type of the apps: the root namespace's App when it is a rec, its
 * definition; 0 for an App that is a named type or an enum, or none, a
 * tree with no apps (docs/source.md 11: an app is a record). */
static uint32_t app_def(struct checker* ck) {
    uint32_t app = names_find(ck, NS_ROOT, "App", 3);
    if (app == 0 || ck->defs[app].kind != D_TYPE) {
        return 0;
    }
    const struct node* body = &ck->u->nodes[ck->u->nodes[ck->defs[app].node].a];
    return body->kind == N_REC ? app : 0;
}

/* Whether the definition d is an app: a constant of the rec app. */
static int is_app(const struct checker* ck, uint32_t d, uint32_t app) {
    const struct def* def = &ck->defs[d];
    return def->kind == D_CONST && def->type != 0 && ck->types[def->type].kind == TY_REC
        && ck->types[def->type].a == app;
}

/* The tree's first app in the order of the definitions, its App's
 * definition in *app: 0 for a tree with none. */
static uint32_t first_app(struct checker* ck, uint32_t* app) {
    *app = app_def(ck);
    /* Bound: one turn per definition of the unit. */
    for (uint32_t d = 1; *app != 0 && d < ck->def_count; d++) {
        if (is_app(ck, d, *app)) {
            return d;
        }
    }
    return 0;
}

/* Decision: the limits of the app index are the tree's check's, said in
 * its step 1, so that what the check passes an advance takes
 * (docs/source.md 6) and a merged tree past one is a merge session, as
 * any merged tree that does not check is. They are counted without a
 * hash: an entry's size is its head, the record's size, the layout's,
 * and the full name. Said once each: the 4,097th app, and the app whose
 * entry takes the entries past APPS_BYTES_MAX; an entry past the store's
 * value is said at its own constant and is not in the bytes, since the
 * index never holds it, but is an app of the count, so that a tree of
 * 4,097 apps one of which is too large is told both. */
uint32_t apps_check(struct checker* ck) {
    char              name[DEF_STR_MAX];
    struct rec_layout l;
    uint32_t          app;
    uint32_t          first = first_app(ck, &app);
    uint32_t          errors = ck->errors;
    uint32_t          count = 0;
    uint64_t          used = 0;
    if (first == 0) {
        return 0;
    }
    int covered = rec_layout(ck, ck->defs[first].type, &l);
    /* Bound: one turn per definition of the unit. */
    for (uint32_t d = first; d < ck->def_count; d++) {
        if (!is_app(ck, d, app)) {
            continue;
        }
        ck->def = d;
        ck->stmt = 0;
        uint64_t len = covered ? APP_HEAD + (uint64_t)l.size + strlen(def_str(ck, d, name)) : 0;
        if (!covered) {
            check_error(
                ck,
                4,
                "Limit",
                "its app entry is more than %u bytes, past the %u a value of the store holds",
                UINT32_MAX,
                KV_VALUE_MAX);
        } else if (len > KV_VALUE_MAX) {
            check_error(
                ck,
                4,
                "Limit",
                "its app entry is %llu bytes, past the %u a value of the store holds",
                (unsigned long long)len,
                KV_VALUE_MAX);
        } else if (used <= APPS_BYTES_MAX && (used += len) > APPS_BYTES_MAX) {
            check_error(ck, 4, "Limit", "more than %u bytes of app entries", APPS_BYTES_MAX);
        }
        if (++count == APPS_MAX + 1) {
            check_error(ck, 4, "Limit", "more than %u apps", APPS_MAX);
        }
    }
    ck->def = 0;
    return ck->errors - errors;
}

/* The constant d, an app, folded into a's next entry, its record of the
 * layout l, the schema the App's code hash: 0, or 2 said for a fold that
 * failed. The limits are apps_check's, which passed: past one here is a
 * fault of the compiler's. */
static int fold_one(
    struct checker*          ck,
    struct hasher*           h,
    struct apps*             a,
    uint32_t                 d,
    const struct rec_layout* l,
    const uint8_t            schema[32]) {
    char name[DEF_STR_MAX];
    def_str(ck, d, name);
    uint32_t name_len = (uint32_t)strlen(name);
    uint64_t len = APP_HEAD + (uint64_t)l->size + name_len;
    if (a->count == APPS_MAX || len > KV_VALUE_MAX || a->used + len > APPS_BYTES_MAX) {
        out_printf(
            ck->u->err,
            "lang: internal: the app %s passes a limit the tree's check passed\n",
            name);
        return 2;
    }
    uint8_t* at = a->bytes + a->used;
    at[0] = 1;
    at[1] = 0;
    put_le(at + 2, name_len, 2);
    put_le(at + 4, l->size, 4);
    memcpy(at + 8, schema, 32);
    if (const_bytes(h, ck, d, at + APP_HEAD, l->size) != l->size) {
        return 2; /* said */
    }
    memcpy(at + APP_HEAD + l->size, name, name_len);
    struct app_slot* s = &a->slot[a->count++];
    memset(s, 0, sizeof *s);
    s->v = at;
    s->len = (uint32_t)len;
    a->used += s->len;
    return 0;
}

int apps_fold(struct checker* ck, struct hasher* h, struct apps* a) {
    struct rec_layout l;
    uint8_t           schema[32];
    uint32_t          app;
    uint32_t          first = first_app(ck, &app);
    a->count = 0;
    a->used = 0;
    if (first == 0) {
        return 0;
    }
    check_structural(ck);
    if (!rec_layout(ck, ck->defs[first].type, &l)) {
        out_put(ck->u->err, "lang: internal: an App the tree's check passed has no layout\n");
        return 2;
    }
    if (hash_code(h, ck, app, schema) != HASH_OK) {
        out_put(ck->u->err, "lang: App has no code hash\n");
        return 2;
    }
    /* Bound: one turn per definition of the unit. */
    for (uint32_t d = first; d < ck->def_count; d++) {
        if (is_app(ck, d, app) && fold_one(ck, h, a, d, &l, schema) != 0) {
            return 2;
        }
    }
    return 0;
}

/* ---- reading -------------------------------------------------------------- */

int apps_entry(const uint8_t* v, uint32_t len, struct app_entry* e) {
    if (len < APP_HEAD || v[0] != 1 || v[1] != 0) {
        return 0;
    }
    e->name_len = (uint32_t)v[2] | (uint32_t)v[3] << 8;
    e->size = get32(v + 4);
    e->schema = v + 8;
    e->record = v + APP_HEAD;
    e->name = v + APP_HEAD + (e->size <= len - APP_HEAD ? e->size : 0);
    return e->size <= len - APP_HEAD && len - APP_HEAD - e->size == e->name_len && e->name_len >= 1
        && e->name_len < DEF_STR_MAX;
}

static int by_name(const void* x, const void* y) {
    const struct app_slot* a = x;
    const struct app_slot* b = y;
    uint32_t               n = a->name_len < b->name_len ? a->name_len : b->name_len;
    int                    c = memcmp(a->name, b->name, n);
    return c != 0 ? c : (a->name_len > b->name_len) - (a->name_len < b->name_len);
}

/* Bytes of a name or an about as they are, but a control byte, which
 * would break the line, written \x and two digits.
 * Decision: the list is lines, one an app, and a string's escapes may put
 * a line feed into a buffer n byte; nothing else is changed. */
static void put_text(struct out* out, const uint8_t* s, uint64_t len) {
    for (uint64_t i = 0; i < len; i++) {
        if (s[i] < 0x20 || s[i] == 0x7F) {
            out_printf(out, "\\x%02x", s[i]);
        } else {
            out_char(out, (char)s[i]);
        }
    }
}

int apps_print(struct apps* a, struct out* out, struct out* err) {
    struct app_entry e;
    /* Bound, both loops: the apps. */
    for (uint32_t i = 0; i < a->count; i++) {
        if (!apps_entry(a->slot[i].v, a->slot[i].len, &e)) {
            out_put(err, "lang: the app index holds an entry that is not one of version 1\n");
            return 2;
        }
        a->slot[i].name = e.name;
        a->slot[i].name_len = e.name_len;
    }
    qsort(a->slot, a->count, sizeof a->slot[0], by_name);
    for (uint32_t i = 0; i < a->count; i++) {
        char schema[65];
        apps_entry(a->slot[i].v, a->slot[i].len, &e);
        hex(e.schema, schema);
        if (e.size != APP_SIZE || strcmp(schema, APP_SCHEMA) != 0) {
            put_text(out, e.name, e.name_len);
            out_printf(out, " - schema %s\n", schema);
            continue;
        }
        uint64_t name_len = get64(e.record);
        uint64_t about_len = get64(e.record + APP_ABOUT_AT);
        if (name_len > APP_NAME_MAX || about_len > APP_ABOUT_MAX) {
            out_put(err, "lang: the app ");
            put_text(err, e.name, e.name_len);
            out_put(err, " holds a name or an about longer than its bound\n");
            return 2;
        }
        char prog[65];
        hex(e.record + APP_MAIN_AT, prog);
        put_text(out, e.name, e.name_len);
        out_printf(out, " %s ", prog);
        put_text(out, e.record + 8, name_len);
        out_put(out, " -- ");
        put_text(out, e.record + APP_ABOUT_AT + 8, about_len);
        out_char(out, '\n');
    }
    return 0;
}
