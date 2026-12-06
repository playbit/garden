/* lang/graph.c: the source graph (docs/source.md 4 and 6; the bytes are
 * docs/store.md, "The source graph"), over the tree of lib/kvt.c.
 *
 * Root 0 of the store is a tree of objects, each named by the SHA-256 of
 * its value, and of refs; root 1 is a plain map of sessions, and of the
 * app index of each ref (lang/index.c), which a ref's advance writes right
 * after the transaction of root 0 that moved it. An object is
 * hashed when it is read and refused when it is not its key's or not
 * exactly one of the layouts.
 *
 * Every operation reads its tree whole: the namespace objects from the
 * root down and their definitions become a model (lang/graph.h), the model
 * becomes the files of a unit in memory (lang/tree.c), numbered as
 * lang/dir.c numbers a directory's, and the compiler parses and resolves
 * the unit as it does src/. A write edits the model, or reads a directory
 * in its place, and the unit is parsed and resolved again; then every
 * definition is rendered in its full form and hashed, and the objects that
 * are not in the store are written, with the namespaces from them to the
 * root and the session's entry (docs/source.md 4, "A write is an import").
 * So the graph is at every moment the import of its own export.
 *
 * A read operation opens a reader on each root for its length; a write
 * keeps them and opens the one writer for its transactions.
 *
 * What the code of the graph beside this file needs of it, the layouts,
 * the objects, the model and a write's steps, is lang/graph_in.h's.
 *
 * Decisions: a namespace that has children and holds nothing has no file,
 * a directory alone, as src/tests is; every other namespace has a file,
 * an empty one when it holds nothing. A namespace with no file and no
 * child that has one, an empty directory, is not stored. An entry of the
 * Binary children carry a flat executable digest in place of a namespace hash.
 * A free comment's and a namespace comment's lines are stored as the
 * canonical file writes them (lang/fmt.c), so a file that is its own
 * canonical form exports as itself. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/graph_in.h"
#include "lang/mirror_format.h"
#include "lib/civil.h"

#define SESSION_HEAD    105u /* version, flags, base, root, other, the ref's length */
#define SESSION_MAX     (SESSION_HEAD + GRAPH_NAME_MAX)
#define SESSION_KEY_MAX (1u + GRAPH_NAME_MAX)
#define DIR_ENTRIES     (2u * NS_MAX + 1u) /* a namespace's children as a directory's entries */

const uint8_t graph_zero_hash[32] = { 0 };

/* ---- hashes as digits ------------------------------------------------------- */

void graph_hex(const uint8_t h[32], char out[65]) {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < 32; i++) {
        out[2 * i] = digits[h[i] >> 4];
        out[2 * i + 1] = digits[h[i] & 15];
    }
    out[64] = 0;
}

static int hex_digit(char c) {
    return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

/* 64 lowercase hexadecimal digits and nothing else: 1 and the hash. */
int graph_unhex(const char* s, uint8_t h[32]) {
    if (strlen(s) != 64) {
        return 0;
    }
    for (uint32_t i = 0; i < 32; i++) {
        int a = hex_digit(s[2 * i]);
        int b = hex_digit(s[2 * i + 1]);
        if (a < 0 || b < 0) {
            return 0;
        }
        h[i] = (uint8_t)(a << 4 | b);
    }
    return 1;
}

void graph_print_hash(struct graph* g, const uint8_t h[32]) {
    char s[65];
    memcpy(g->last, h, 32);
    graph_hex(h, s);
    out_printf(g->out, "%s\n", s);
}

/* ---- names ---------------------------------------------------------------- */

static int is_lower(uint8_t c) {
    return c >= 'a' && c <= 'z';
}

static int is_upper(uint8_t c) {
    return c >= 'A' && c <= 'Z';
}

static int is_digit(uint8_t c) {
    return c >= '0' && c <= '9';
}

/* A namespace's name, as lang/tree.c has it: [a-z][a-z0-9_]*, at most
 * NAME_MAX_BYTES. */
static int ns_word(const uint8_t* s, uint32_t len) {
    if (len == 0 || len > NAME_MAX_BYTES || !is_lower(s[0])) {
        return 0;
    }
    for (uint32_t i = 1; i < len; i++) {
        if (!is_lower(s[i]) && !is_digit(s[i]) && s[i] != '_') {
            return 0;
        }
    }
    return 1;
}

/* A definition's name: the lexer's lower or upper word, at most
 * NAME_MAX_BYTES. */
static int def_word(const uint8_t* s, uint32_t len) {
    if (len == 0 || len > NAME_MAX_BYTES || (!is_lower(s[0]) && !is_upper(s[0]))) {
        return 0;
    }
    for (uint32_t i = 1; i < len; i++) {
        if (!is_lower(s[i]) && !is_upper(s[i]) && !is_digit(s[i]) && s[i] != '_') {
            return 0;
        }
    }
    return 1;
}

int graph_full_word(const uint8_t* name, uint32_t len) {
    uint32_t       depth = 0;
    const uint8_t* dot;
    while ((dot = memchr(name, '.', len)) != NULL) {
        uint32_t part = (uint32_t)(dot - name);
        if (++depth > NS_DEPTH_MAX || !ns_word(name, part)) {
            return 0;
        }
        name = dot + 1;
        len -= part + 1;
    }
    return def_word(name, len);
}

int graph_handle_word(const char* s) {
    size_t len = strlen(s);
    if (len == 0 || len > GRAPH_NAME_MAX) {
        return 0;
    }
    for (size_t i = 0; i < len; i++) {
        uint8_t c = (uint8_t)s[i];
        if (!is_lower(c) && !is_digit(c) && c != '-') {
            return 0;
        }
    }
    return 1;
}

/* Lines as a file has them: each "--", the rest of the line and a line feed. */
static int lines_ok(const uint8_t* s, uint32_t len) {
    uint32_t i = 0;
    /* Bound: each turn consumes a line. */
    while (i < len) {
        if (len - i < 3 || s[i] != '-' || s[i + 1] != '-') {
            return 0;
        }
        uint32_t j = i + 2;
        while (j < len && s[j] != '\n') {
            j++;
        }
        if (j == len) {
            return 0;
        }
        i = j + 1;
    }
    return 1;
}

/* Whether lines that lines_ok holds say nothing: each a bare "--", which
 * a file writes for a namespace with no comment and which is no comment. */
static int lines_empty(const uint8_t* s, uint32_t len) {
    uint32_t col = 0; /* in the line: 0 and 1 are its "--" */
    for (uint32_t i = 0; i < len; i++) {
        uint8_t c = s[i];
        if (c == '\n') {
            col = 0;
            continue;
        }
        if (col >= 2 && c != ' ' && c != '\t' && c != '\r') {
            return 0;
        }
        col++;
    }
    return 1;
}

/* ---- the store: objects ------------------------------------------------- */

static void object_key(uint8_t key[33], const uint8_t hash[32]) {
    key[0] = KEY_OBJECT;
    memcpy(key + 1, hash, 32);
}

static const char* kind_name(uint8_t kind) {
    switch (kind) {
        case KIND_DEF:    return "text";
        case KIND_NS:     return "namespace";
        case KIND_COMMIT: return "commit";
        case KIND_GROUP:  return "source group";
        case KIND_MEMBER: return "source member";
        default:          return "object";
    }
}

/* The object hash names in the tree txn reads: its bytes after the kind
 * byte, valid while txn is open and, for the writer, until its next write.
 * 1, or 0 said: absent, not its key's, or not of the kind. */
int graph_object_get(
    struct graph*   g,
    int64_t         txn,
    const uint8_t   hash[32],
    uint8_t         kind,
    const uint8_t** bytes,
    uint32_t*       len) {
    uint8_t          key[33];
    uint8_t          h[32];
    char             s[65];
    struct kvt_entry e;
    object_key(key, hash);
    graph_hex(hash, s);
    if (kvt_get(&g->t, txn, key, sizeof key, &e) < 0) {
        out_printf(g->err, "lang: the store has no object %s\n", s);
        return 0;
    }
    sha256(e.value, e.value_len, h);
    if (e.value_len == 0 || memcmp(h, hash, 32) != 0) {
        out_printf(g->err, "lang: the object under %s is not its key's\n", s);
        return 0;
    }
    if (kind != 0 && e.value[0] != kind) {
        out_printf(g->err, "lang: the object %s is not a %s\n", s, kind_name(kind));
        return 0;
    }
    *bytes = e.value + 1;
    *len = e.value_len - 1;
    return 1;
}

/* The object kind and the len bytes at value + 1, whose kind byte value[0]
 * the caller wrote, into the store under their hash, which is set: put
 * when absent. 1, or 0 said. */
int graph_object_put(struct graph* g, uint8_t* value, uint32_t len, uint8_t hash[32]) {
    uint8_t          key[33];
    struct kvt_entry e;
    if (len > GRAPH_OBJECT_MAX) {
        out_printf(
            g->err,
            "lang: a %s of %u bytes, more than an object holds\n",
            kind_name(value[0]),
            len);
        return 0;
    }
    sha256(value, (uint64_t)len + 1, hash);
    object_key(key, hash);
    if (kvt_get(&g->t, KV_WRITER, key, sizeof key, &e) >= 0) {
        return 1;
    }
    int64_t r = kvt_put(&g->t, KV_WRITER, key, sizeof key, value, len + 1);
    if (r < 0) {
        out_printf(g->err, "lang: the store refused an object (%lld)\n", (long long)r);
        return 0;
    }
    g->puts++;
    return 1;
}

/* ---- the store: the namespace object -------------------------------------- */

/* The item at off of the len bytes at b, an entry or a child: 1, or 0
 * when it is not one. */
int graph_item_at(const uint8_t* b, uint32_t len, uint32_t off, int child, struct ns_item* it) {
    memset(it, 0, sizeof *it);
    if (off >= len) {
        return 0;
    }
    it->tag = b[off];
    if (!child && it->tag == TAG_FREE) {
        if (len - off < 5) {
            return 0;
        }
        it->text_len = get32(b + off + 1);
        if (it->text_len < 3 || it->text_len > len - off - 5) {
            return 0;
        }
        it->text = b + off + 5;
        it->size = 5 + it->text_len;
        return lines_ok(it->text, it->text_len);
    }
    if (child ? it->tag != TAG_NS && it->tag != TAG_BINARY : it->tag != TAG_DEF) {
        return 0;
    }
    if (len - off < 2) {
        return 0;
    }
    it->name_len = b[off + 1];
    if (it->name_len == 0 || it->name_len > len - off - 2 || len - off - 2 - it->name_len < 32) {
        return 0;
    }
    it->name = b + off + 2;
    it->hash = it->name + it->name_len;
    it->size = 2 + it->name_len + 32;
    return child ? ns_word(it->name, it->name_len) : def_word(it->name, it->name_len);
}

int graph_name_order(const void* a, const void* b) {
    const struct name_ref* x = a;
    const struct name_ref* y = b;
    uint32_t               n = x->len < y->len ? x->len : y->len;
    int                    c = memcmp(x->s, y->s, n);
    return c != 0 ? c : x->len < y->len ? -1 : x->len > y->len ? 1 : 0;
}

/* The len bytes at b as a namespace object, every part checked: no count
 * out of range, no name of no bytes, the children in the order of their
 * names, no two names alike among the definitions and the children, no
 * byte after its end. 1, or 0 said. */
int graph_ns_parse(
    struct graph* g, const uint8_t* b, uint32_t len, struct ns_object* o, const char* what) {
    static struct name_ref names[NS_ENTRIES_MAX + NS_MAX];
    uint32_t               count = 0;
    struct ns_item         it;
    memset(o, 0, sizeof *o);
    o->b = b;
    o->len = len;
    if (len < NS_HEAD || get32(b + 12) != 0) {
        goto bad;
    }
    o->comment_len = get32(b);
    o->entries = get32(b + 4);
    o->children = get32(b + 8);
    if (o->comment_len > len - NS_HEAD || !lines_ok(b + NS_HEAD, o->comment_len)
        || (o->comment_len != 0 && lines_empty(b + NS_HEAD, o->comment_len))
        || o->entries > NS_ENTRIES_MAX || o->children > NS_MAX)
    {
        goto bad;
    }
    uint32_t off = NS_HEAD + o->comment_len;
    o->entries_off = off;
    for (uint32_t i = 0; i < o->entries; i++) {
        if (!graph_item_at(b, len, off, 0, &it)) {
            goto bad;
        }
        if (it.tag == TAG_DEF) {
            names[count++] = (struct name_ref){ it.name, it.name_len };
        }
        off += it.size;
    }
    o->children_off = off;
    struct name_ref prev = { NULL, 0 };
    for (uint32_t i = 0; i < o->children; i++) {
        if (!graph_item_at(b, len, off, 1, &it)) {
            goto bad;
        }
        struct name_ref here = { it.name, it.name_len };
        if (i > 0 && graph_name_order(&prev, &here) >= 0) {
            goto bad;
        }
        prev = here;
        names[count++] = here;
        off += it.size;
    }
    if (off != len) {
        goto bad;
    }
    qsort(names, count, sizeof names[0], graph_name_order);
    for (uint32_t i = 1; i < count; i++) {
        if (graph_name_order(&names[i - 1], &names[i]) == 0) {
            goto bad;
        }
    }
    return 1;
bad:
    out_printf(g->err, "lang: the namespace object %s is not one\n", what);
    return 0;
}

/* ---- the store: the commit object ------------------------------------------ */

int graph_commit_get(struct graph* g, int64_t txn, const uint8_t hash[32], struct commit* c) {
    const uint8_t* b = NULL;
    uint32_t       len = 0;
    char           s[65];
    if (!graph_object_get(g, txn, hash, KIND_COMMIT, &b, &len)) {
        return 0;
    }
    memset(c, 0, sizeof *c);
    if (len >= COMMIT_HEAD) {
        c->root = b;
        c->clock = get64(b + 32);
        c->generation = get64(b + 48);
        c->parents = b[40];
        c->author_len = b[41];
        c->message_len = get32(b + 44);
        c->parent = b + COMMIT_HEAD;
        c->author = c->parent + 32 * c->parents;
        c->message = c->author + c->author_len;
        if (c->parents <= 2 && b[42] == 0 && b[43] == 0 && c->message_len <= GRAPH_MESSAGE_MAX
            && len == COMMIT_HEAD + 32 * c->parents + c->author_len + c->message_len
            && (c->parents < 2 || memcmp(c->parent, c->parent + 32, 32) < 0)
            && (c->parents == 0 ? c->generation == 1 : c->generation >= 2))
        {
            return 1;
        }
    }
    graph_hex(hash, s);
    out_printf(g->err, "lang: the commit object %s is not one\n", s);
    return 0;
}

int graph_commit_put(
    struct graph*  g,
    const uint8_t  root[32],
    const uint8_t* parents,
    uint32_t       count,
    uint64_t       clock,
    const char*    author,
    const char*    message,
    uint8_t        hash[32]) {
    size_t   author_len = strlen(author);
    size_t   message_len = strlen(message);
    uint64_t generation = 0;
    uint8_t* b = g->obj + 1;
    if (count > 2 || (count == 2 && memcmp(parents, parents + 32, 32) == 0)
        || author_len > GRAPH_AUTHOR_MAX || message_len > GRAPH_MESSAGE_MAX)
    {
        out_put(
            g->err, "lang: internal: a commit of no two parents alike, an author and a message\n");
        return 0;
    }
    for (uint32_t i = 0; i < count; i++) {
        struct commit p;
        if (!graph_commit_get(g, KV_WRITER, parents + 32 * i, &p)) {
            return 0;
        }
        generation = p.generation > generation ? p.generation : generation;
    }
    g->obj[0] = KIND_COMMIT;
    memset(b, 0, COMMIT_HEAD);
    memcpy(b, root, 32);
    put64(b + 32, clock);
    b[40] = (uint8_t)count;
    b[41] = (uint8_t)author_len;
    put32(b + 44, (uint32_t)message_len);
    put64(b + 48, generation + 1);
    uint32_t len = COMMIT_HEAD;
    /* the parents in hash order, the lower first */
    int swap = count == 2 && memcmp(parents, parents + 32, 32) > 0;
    for (uint32_t i = 0; i < count; i++) {
        memcpy(b + len, parents + 32 * (swap ? 1 - i : i), 32);
        len += 32;
    }
    memcpy(b + len, author, author_len);
    len += (uint32_t)author_len;
    memcpy(b + len, message, message_len);
    len += (uint32_t)message_len;
    return graph_object_put(g, g->obj, len, hash);
}

/* ---- the store: refs and sessions ------------------------------------------- */

uint64_t graph_replica_id(struct graph* g) {
    struct kvt_info info;
    if (kvt_info(&g->t, g->r0, &info) != 0) {
        return 0; /* graph_valid saw to it that root 0 is a tree */
    }
    return info.meta.replica_id;
}

/* The key of the replica's ref of the name into key, REF_KEY_MAX bytes:
 * its length. */
static uint32_t ref_key(uint8_t* key, uint64_t replica, const char* name) {
    uint32_t len = (uint32_t)strlen(name);
    key[0] = KEY_REF;
    for (uint32_t i = 0; i < 8; i++) {
        key[1 + i] = (uint8_t)(replica >> (56 - 8 * i));
    }
    memcpy(key + 9, name, len);
    return 9 + len;
}

/* This Garden's ref of the name in the tree txn reads: 1 and its commit, 0
 * for none, -1 said for a value that is not a hash. */
int graph_ref_get(struct graph* g, int64_t txn, const char* name, uint8_t hash[32]) {
    uint8_t          key[REF_KEY_MAX];
    struct kvt_entry e;
    uint32_t         len = ref_key(key, graph_replica_id(g), name);
    if (kvt_get(&g->t, txn, key, len, &e) < 0) {
        return 0;
    }
    if (e.value_len != 32) {
        out_printf(g->err, "lang: the ref %s does not hold a commit's hash\n", name);
        return -1;
    }
    memcpy(hash, e.value, 32);
    return 1;
}

int graph_ref_move(struct graph* g, int64_t w, const char* ref, const uint8_t commit[32]) {
    uint8_t  key[REF_KEY_MAX];
    uint32_t len = ref_key(key, graph_replica_id(g), ref);
    if (kvt_put(&g->t, w, key, len, commit, 32) < 0) {
        out_printf(g->err, "lang: the store refused the ref %s\n", ref);
        return 0;
    }
    return 1;
}

/* Whether any Garden's ref has the name. */
static int ref_named(struct graph* g, const char* name) {
    struct kvt_cursor c;
    uint8_t           start = KEY_REF;
    size_t            len = strlen(name);
    /* Bound: the refs of the store, the keys from "r" on. */
    for (int64_t r = kvt_seek(&g->t, g->r0, &c, &start, 1); r == 0 && c.key[0] == KEY_REF;
         r = kvt_next(&g->t, &c))
    {
        if (c.key_len == 9 + len && memcmp(c.key + 9, name, len) == 0) {
            return 1;
        }
    }
    return 0;
}

/* A session entry's bytes as a session: 1, or 0 said. */
static int session_parse(
    struct graph* g, const uint8_t* b, uint32_t len, const char* name, struct session* s) {
    memset(s, 0, sizeof *s);
    if (len >= SESSION_HEAD && get32(b) == 2 && get32(b + 4) == 0 && b[104] >= 1
        && b[104] <= GRAPH_NAME_MAX && len == SESSION_HEAD + b[104])
    {
        memcpy(s->ref, b + SESSION_HEAD, b[104]);
        if (graph_handle_word(s->ref)) {
            snprintf(s->name, sizeof s->name, "%s", name);
            memcpy(s->base, b + 8, 32);
            memcpy(s->root, b + 40, 32);
            memcpy(s->other, b + 72, 32);
            return 1;
        }
    }
    out_printf(g->err, "lang: the entry of the session %s is not one\n", name);
    return 0;
}

static uint32_t session_key(uint8_t* key, const char* name) {
    uint32_t len = (uint32_t)strlen(name);
    key[0] = KEY_SESSION;
    memcpy(key + 1, name, len);
    return 1 + len;
}

/* The session of the name: 1, 0 for none, -1 said. */
int graph_session_get(struct graph* g, const char* name, struct session* s) {
    uint8_t        key[SESSION_KEY_MAX];
    const uint8_t* v = NULL;
    if (!graph_handle_word(name)) {
        return 0;
    }
    int64_t len = kv_get(g->s, g->r1, key, session_key(key, name), &v);
    if (len < 0) {
        return 0;
    }
    return session_parse(g, v, (uint32_t)len, name, s) ? 1 : -1;
}

/* The session's entry written, in a transaction of its own on root 1. */
int graph_session_put(struct graph* g, const struct session* s) {
    uint8_t  key[SESSION_KEY_MAX];
    uint8_t  v[SESSION_MAX];
    uint32_t ref_len = (uint32_t)strlen(s->ref);
    memset(v, 0, SESSION_HEAD);
    put32(v, 2);
    memcpy(v + 8, s->base, 32);
    memcpy(v + 40, s->root, 32);
    memcpy(v + 72, s->other, 32);
    v[104] = (uint8_t)ref_len;
    memcpy(v + SESSION_HEAD, s->ref, ref_len);
    int64_t w = kv_begin_write(g->s, 1);
    if (w < 0) {
        out_printf(g->err, "lang: the store has no writer for its sessions (%lld)\n", (long long)w);
        return 0;
    }
    int64_t r = kv_put(g->s, w, key, session_key(key, s->name), v, SESSION_HEAD + ref_len);
    if (r >= 0 && g->save_assets && !g->save_assets(g, w, s))
        r = -1;
    if (r < 0 || kv_commit(g->s, w) < 0) {
        out_printf(
            g->err, "lang: the store refused the session %s (%lld)\n", s->name, (long long)r);
        if (r < 0) {
            kv_abort(g->s, w);
        }
        return 0;
    }
    g->changed = 1;
    return 1;
}

/* Calls fn on every session, in the order of their names: the count, or
 * -1 said. */
static int64_t sessions_each(struct graph* g, void (*fn)(struct graph*, const struct session*)) {
    struct kv_cursor c;
    uint8_t          start = KEY_SESSION;
    int64_t          count = 0;
    /* Bound: the entries of root 1 from "s" on, at most GRAPH_SESSIONS_MAX. */
    for (int64_t r = kv_seek(g->s, g->r1, &c, &start, 1); r == 0 && c.key[0] == KEY_SESSION;
         r = kv_next(g->s, &c))
    {
        char           name[GRAPH_NAME_MAX + 1];
        struct session s;
        if (c.key_len < 2 || c.key_len > SESSION_KEY_MAX) {
            out_put(g->err, "lang: the store holds a session entry of no name\n");
            return -1;
        }
        memcpy(name, c.key + 1, c.key_len - 1);
        name[c.key_len - 1] = 0;
        if (!graph_handle_word(name) || !session_parse(g, c.value, c.value_len, name, &s)) {
            out_printf(g->err, "lang: the store holds a session entry that is not one\n");
            return -1;
        }
        if (fn != NULL) {
            fn(g, &s);
        }
        count++;
    }
    return count;
}

/* ---- where an operation reads ------------------------------------------------ */

/* A session's name, a ref's name or 64 digits of a commit: 1, or 0 said. */
int graph_where_get(struct graph* g, const char* name, struct where* w) {
    struct commit c;
    memset(w, 0, sizeof *w);
    if (graph_unhex(name, w->commit)) {
        w->kind = W_COMMIT;
    } else {
        int s = graph_session_get(g, name, &w->s);
        if (s < 0) {
            return 0;
        }
        if (s > 0) {
            w->kind = W_SESSION;
            memcpy(w->commit, w->s.base, 32);
            memcpy(w->root, w->s.root, 32);
            return 1;
        }
        int r = graph_handle_word(name) ? graph_ref_get(g, g->r0, name, w->commit) : 0;
        if (r < 0) {
            return 0;
        }
        if (r == 0) {
            out_put3(g->err, "lang: no session, ref or commit is named ", name, "\n");
            return 0;
        }
        w->kind = W_REF;
    }
    if (!graph_commit_get(g, g->r0, w->commit, &c)) {
        return 0;
    }
    memcpy(w->root, c.root, 32);
    return 1;
}

int graph_session_named(struct graph* g, const char* name, struct session* s) {
    int r = graph_session_get(g, name, s);
    if (r == 0) {
        out_put3(g->err, "lang: no session is named ", name, "\n");
    }
    return r > 0;
}

/* ---- the model ------------------------------------------------------------------ */

/* The len bytes at s into the model's pool: their offset, or UINT32_MAX
 * said. */
uint32_t graph_pool_add(struct graph* g, struct graph_model* m, const void* s, uint32_t len) {
    if (len > GRAPH_TEXT_MAX - m->text_len) {
        out_printf(g->err, "lang: the tree's texts are more than %u bytes\n", GRAPH_TEXT_MAX);
        return UINT32_MAX;
    }
    uint32_t off = m->text_len;
    memcpy(m->text + off, s, len);
    m->text_len += len;
    return off;
}

void graph_model_clear(struct graph_model* m) {
    memset(&m->ns[0], 0, 2 * sizeof m->ns[0]);
    m->ns_count = 2; /* 0 is none, 1 the root */
    m->e_count = 1;
    m->bound_defs = m->legacy_defs = 0;
    m->text_len = 0;
}

/* A new namespace of the model under parent: its index, or 0 said. */
uint32_t graph_model_ns_new(
    struct graph* g, struct graph_model* m, uint32_t parent, const void* name, uint32_t len) {
    if (m->ns_count == NS_MAX + 1) {
        out_printf(g->err, "lang: more than %u namespaces\n", NS_MAX);
        return 0;
    }
    uint32_t         off = graph_pool_add(g, m, name, len);
    struct graph_ns* n = &m->ns[m->ns_count];
    if (off == UINT32_MAX) {
        return 0;
    }
    memset(n, 0, sizeof *n);
    n->parent = parent;
    n->name = off;
    n->name_len = (uint8_t)len;
    return m->ns_count++;
}

/* A new entry, its name and text copied into the pool: its index, or 0
 * said. It is in no namespace's list yet. */
uint32_t graph_model_entry_new(
    struct graph*       g,
    struct graph_model* m,
    uint8_t             kind,
    const void*         name,
    uint32_t            name_len,
    const void*         text,
    uint32_t            len) {
    if (m->e_count == GRAPH_ENTRIES_MAX) {
        out_printf(g->err, "lang: more than %u entries in the tree\n", GRAPH_ENTRIES_MAX);
        return 0;
    }
    uint32_t noff = graph_pool_add(g, m, name, name_len);
    uint32_t toff = noff == UINT32_MAX ? UINT32_MAX : graph_pool_add(g, m, text, len);
    if (toff == UINT32_MAX) {
        return 0;
    }
    struct graph_entry* e = &m->e[m->e_count];
    memset(e, 0, sizeof *e);
    e->kind = kind;
    e->name = noff;
    e->name_len = (uint8_t)name_len;
    e->text = toff;
    e->len = len;
    return m->e_count++;
}

/* Entry e into namespace n's list after entry after, or at its head for 0. */
static void model_insert(struct graph_model* m, uint32_t n, uint32_t after, uint32_t e) {
    struct graph_ns* ns = &m->ns[n];
    if (after == 0) {
        m->e[e].next = ns->first;
        ns->first = e;
    } else {
        m->e[e].next = m->e[after].next;
        m->e[after].next = e;
    }
    if (ns->last == after) {
        ns->last = e;
    }
    ns->count++;
}

void graph_model_append(struct graph_model* m, uint32_t n, uint32_t e) {
    model_insert(m, n, m->ns[n].last, e);
}

/* Entry e out of namespace n's list. */
static void model_unlink(struct graph_model* m, uint32_t n, uint32_t e) {
    struct graph_ns* ns = &m->ns[n];
    uint32_t         prev = 0;
    /* Bound: the namespace's entries. */
    for (uint32_t x = ns->first; x != 0; prev = x, x = m->e[x].next) {
        if (x != e) {
            continue;
        }
        if (prev == 0) {
            ns->first = m->e[x].next;
        } else {
            m->e[prev].next = m->e[x].next;
        }
        if (ns->last == e) {
            ns->last = prev;
        }
        m->e[e].next = 0;
        ns->count--;
        return;
    }
}

/* The definition of namespace n named so: its entry and, in *prev, the one
 * before it; 0 for none. */
static uint32_t model_find(
    const struct graph_model* m, uint32_t n, const char* name, uint32_t len, uint32_t* prev) {
    uint32_t before = 0;
    for (uint32_t x = m->ns[n].first; x != 0; before = x, x = m->e[x].next) {
        const struct graph_entry* e = &m->e[x];
        if (e->kind == GE_DEF && e->name_len == len && memcmp(m->text + e->name, name, len) == 0) {
            if (prev != NULL) {
                *prev = before;
            }
            return x;
        }
    }
    return 0;
}

static uint32_t model_child(const struct graph_model* m, uint32_t n, const char* s, uint32_t len) {
    for (uint32_t c = 2; c < m->ns_count; c++) {
        const struct graph_ns* ns = &m->ns[c];
        if (ns->parent == n && !ns->gone && ns->name_len == len
            && memcmp(m->text + ns->name, s, len) == 0)
        {
            return c;
        }
    }
    return 0;
}

/* The namespace of the full name path, "" the root's; with create, made
 * where it is not. 0, said, for one that is none or no name of one. */
static uint32_t model_ns_path(struct graph* g, const char* path, int create) {
    struct graph_model* m = g->m;
    uint32_t            n = 1;
    const char*         s = path;
    /* Bound: each turn consumes a word and its dot. */
    while (*s != 0) {
        const char* dot = strchr(s, '.');
        uint32_t    len = dot != NULL ? (uint32_t)(dot - s) : (uint32_t)strlen(s);
        uint32_t    c = model_child(m, n, s, len);
        if (c == 0 && create && ns_word((const uint8_t*)s, len)) {
            c = graph_model_ns_new(g, m, n, s, len);
        }
        if (c == 0) {
            out_put3(g->err, "lang: no namespace is named ", path, "\n");
            return 0;
        }
        if (m->ns[c].is_binary) {
            out_put3(g->err, "lang: binary leaf is not a namespace: ", path, "\n");
            return 0;
        }
        n = c;
        s = dot != NULL ? dot + 1 : s + len;
        if (dot != NULL && *s == 0) {
            out_put3(g->err, "lang: no namespace is named ", path, "\n");
            return 0;
        }
    }
    return n;
}

/* The namespace of the full name path, "" the root's, or 0 for none. */
static uint32_t ns_at(const struct graph_model* m, const char* path) {
    uint32_t    n = 1;
    const char* s = path;
    /* Bound: each turn consumes a word and its dot. */
    while (*s != 0 && n != 0) {
        const char* dot = strchr(s, '.');
        uint32_t    len = dot != NULL ? (uint32_t)(dot - s) : (uint32_t)strlen(s);
        if (dot != NULL && dot[1] == 0)
            return 0;
        n = model_child(m, n, s, len);
        s = dot != NULL ? dot + 1 : s + len;
    }
    return n;
}

/* A full name split at its last dot: the namespace's path into ns, the
 * name into *name. 0, said, when either part does not fit. */
static int split_name(struct graph* g, const char* full, char ns[PATH_BYTES], const char** name) {
    const char* dot = strrchr(full, '.');
    size_t      len = dot != NULL ? (size_t)(dot - full) : 0;
    if (len >= PATH_BYTES) {
        out_put3(g->err, "lang: ", full, " is no definition's name\n");
        return 0;
    }
    memcpy(ns, full, len);
    ns[len] = 0;
    *name = dot != NULL ? dot + 1 : full;
    return 1;
}

/* A member of a shared closure, placed by its verified logical name.
 * graph_read_loaded checks the parsed text and recomputes its bindings. */
int graph_model_member(
    struct graph* g, const char* full, const uint8_t hash[32], const uint8_t* text, uint32_t len) {
    char        ns[PATH_BYTES];
    const char* name;
    if (!split_name(g, full, ns, &name))
        return 0;
    uint32_t n = model_ns_path(g, ns, 1);
    if (!n)
        return 0;
    uint32_t e = graph_model_entry_new(g, g->m, GE_DEF, name, (uint32_t)strlen(name), text, len);
    if (!e)
        return 0;
    memcpy(g->m->e[e].source, hash, 32);
    graph_model_append(g->m, n, e);
    g->m->bound_defs++;
    return 1;
}

static int has_dir(const struct graph_model* m, uint32_t n) {
    for (uint32_t c = 2; c < m->ns_count; c++) {
        if (m->ns[c].parent == n && !m->ns[c].gone) {
            return 1;
        }
    }
    return 0;
}

static int has_file(const struct graph_model* m, uint32_t n) {
    return m->ns[n].comment_len != 0 || m->ns[n].count != 0 || !has_dir(m, n);
}

/* ---- the model from the store -------------------------------------------------- */

int graph_def_get(struct graph* g, const uint8_t hash[32], const uint8_t** text, uint32_t* len) {
    if (!graph_object_get(g, g->r0, hash, KIND_DEF, text, len)) {
        return 0;
    }
    if (*len == 0 || (*text)[*len - 1] != '\n') {
        char s[65];
        graph_hex(hash, s);
        out_printf(g->err, "lang: the definition object %s does not end its line\n", s);
        return 0;
    }
    return 1;
}

/* One namespace object into namespace n of the model: its comment, its
 * entries with their definitions' texts, its children made and their
 * hashes in queue. 1, or 0 said. */
static int model_ns_load(struct graph* g, uint32_t n, uint8_t (*queue)[32]) {
    struct graph_model* m = g->m;
    const uint8_t*      b = NULL;
    uint32_t            len = 0;
    struct ns_object    o;
    struct ns_item      it;
    char                s[65];
    graph_hex(queue[n], s);
    if (!graph_object_get(g, g->r0, queue[n], KIND_NS, &b, &len)
        || !graph_ns_parse(g, b, len, &o, s))
    {
        return 0;
    }
    m->ns[n].comment = graph_pool_add(g, m, b + NS_HEAD, o.comment_len);
    m->ns[n].comment_len = o.comment_len;
    if (m->ns[n].comment == UINT32_MAX) {
        return 0;
    }
    uint32_t off = o.entries_off;
    for (uint32_t i = 0; i < o.entries; i++, off += it.size) {
        const uint8_t* text = NULL;
        uint32_t       text_len = 0;
        graph_item_at(b, len, off, 0, &it);
        uint8_t              kind = it.tag == TAG_DEF ? GE_DEF : GE_FREE;
        struct source_member member;
        if (kind == GE_DEF) {
            if (!graph_source_member(g, it.hash, &member)
                || !graph_def_get(g, member.text, &text, &text_len))
            {
                return 0;
            }
        } else {
            text = it.text;
            text_len = it.text_len;
        }
        uint32_t e = graph_model_entry_new(g, m, kind, it.name, it.name_len, text, text_len);
        if (e == 0) {
            return 0;
        }
        if (kind == GE_DEF) {
            memcpy(m->e[e].source, it.hash, 32);
            if (member.name != NULL) {
                m->bound_defs++;
            } else {
                m->legacy_defs++;
            }
        }
        graph_model_append(m, n, e);
    }
    for (uint32_t i = 0; i < o.children; i++, off += it.size) {
        graph_item_at(b, len, off, 1, &it);
        uint32_t c = graph_model_ns_new(g, m, n, it.name, it.name_len);
        if (!c)
            return 0;
        if (it.tag == TAG_BINARY) {
            m->ns[c].is_binary = 1;
            memcpy(m->ns[c].digest, it.hash, 32);
            continue;
        }
        memcpy(queue[c], it.hash, 32);
    }
    return 1;
}

int graph_model_load(struct graph* g, uint32_t n, const uint8_t hash[32]) {
    static uint8_t queue[NS_MAX + 1][32];
    uint32_t       first = g->m->ns_count; /* the namespaces under n are made from here */
    memcpy(queue[n], hash, 32);
    if (!model_ns_load(g, n, queue)) {
        return 0;
    }
    /* Bound: each namespace made under n once; graph_model_ns_new stops at
     * NS_MAX. */
    for (uint32_t c = first; c < g->m->ns_count; c++) {
        if (!g->m->ns[c].is_binary && !model_ns_load(g, c, queue)) {
            return 0;
        }
    }
    return 1;
}

/* The tree of the root namespace object root into g->m, emptied. 1, or 0
 * said. */
static int model_load(struct graph* g, const uint8_t root[32]) {
    graph_model_clear(g->m);
    return graph_model_load(g, 1, root);
}

/* ---- the unit from the model ------------------------------------------------- */

struct dir_entry {
    char     name[NAME_MAX_BYTES + sizeof ".binary.g"];
    uint32_t ns; /* the model's */
    uint8_t  file;
};

static int dir_order(const void* a, const void* b) {
    return strcmp(((const struct dir_entry*)a)->name, ((const struct dir_entry*)b)->name);
}

static int text_add(char* at, uint32_t room, uint32_t* len, const char* s, uint32_t n) {
    if (n > room - *len) {
        return 0;
    }
    memcpy(at + *len, s, n);
    *len += n;
    return 1;
}

/* The file of model namespace n into the unit as namespace in, named
 * path: its comment, or the mark that it has none before a heading, then
 * its entries with an empty line between two, so that a free comment is
 * one and a definition's comment stays its. 1, or 0 said. */
static int unit_file(struct graph* g, uint32_t n, uint32_t in, const char* path) {
    struct graph_model* m = g->m;
    struct graph_ns*    ns = &m->ns[n];
    uint32_t            room = 0;
    uint32_t            len = 0;
    char*               at = tree_room(&g->u, &room);
    int                 ok = at != NULL;
    if (ok && ns->comment_len != 0) {
        ok = text_add(at, room, &len, m->text + ns->comment, ns->comment_len)
          && text_add(at, room, &len, "\n", 1);
    } else if (ok && ns->first != 0 && m->e[ns->first].kind == GE_FREE) {
        ok = text_add(at, room, &len, "--\n\n", 4);
    }
    uint32_t entries_off = len;
    /* Bound: the namespace's entries. */
    for (uint32_t e = ns->first; ok && e != 0; e = m->e[e].next) {
        ok = text_add(at, room, &len, m->text + m->e[e].text, m->e[e].len)
          && (m->e[e].next == 0 || text_add(at, room, &len, "\n", 1));
    }
    if (at != NULL && !ok) {
        out_printf(
            g->err, "lang: the tree's text, as full forms, is more than %u bytes\n", SRC_MAX);
    }
    struct file* f = ok ? tree_file(&g->u, in, path, len) : NULL;
    if (f == NULL) {
        return 0;
    }
    /* Stored full forms have no directives. Their ordinary identifier "use"
     * keeps its spelling and identity, including in mixed old and edited files. */
    uint32_t tok = f->tok_first;
    uint32_t start = f->src_off + entries_off;
    for (uint32_t e = ns->first; e; e = m->e[e].next) {
        uint32_t end = start + m->e[e].len;
        while (g->u.toks[tok].kind != T_EOF && g->u.toks[tok].off < end) {
            if (!m->e[e].written && g->u.toks[tok].kind == T_USE)
                g->u.toks[tok].kind = T_LOWER;
            tok++;
        }
        start = end + 1;
    }
    ns->file = (uint32_t)(f - g->u.files) + 1;
    return 1;
}

/* The entries of model namespace mn as a directory's: each child's
 * directory when it has children, its file when it has one, and the
 * root's own file. Sorted as lang/dir.c sorts a directory. */
static uint32_t dir_list(const struct graph_model* m, uint32_t mn, int root, struct dir_entry* d) {
    uint32_t count = 0;
    if (root && has_file(m, mn)) {
        snprintf(d[count].name, sizeof d[count].name, "prelude.g");
        d[count].ns = mn;
        d[count++].file = 1;
    }
    for (uint32_t c = 2; c < m->ns_count; c++) {
        const struct graph_ns* ns = &m->ns[c];
        if (ns->parent != mn || ns->gone) {
            continue;
        }
        if (ns->is_binary) {
            snprintf(
                d[count].name,
                sizeof d[count].name,
                "%.*s.binary.g",
                ns->name_len,
                m->text + ns->name);
            d[count].ns = c;
            d[count++].file = 2;
            continue;
        }
        if (has_dir(m, c)) {
            snprintf(d[count].name, sizeof d[count].name, "%.*s", ns->name_len, m->text + ns->name);
            d[count].ns = c;
            d[count++].file = 0;
        }
        if (has_file(m, c)) {
            snprintf(
                d[count].name, sizeof d[count].name, "%.*s.g", ns->name_len, m->text + ns->name);
            d[count].ns = c;
            d[count++].file = 1;
        }
    }
    qsort(d, count, sizeof d[0], dir_order);
    return count;
}

/* The unit of the model, in g->u: the namespaces numbered breadth first
 * and each namespace's children in the order of their directory entries'
 * bytes, as lang/dir.c reads the export, so that the definitions are
 * numbered alike. 1, or 0 said. */
static int unit_make(struct graph* g) {
    static struct dir_entry d[DIR_ENTRIES];
    static uint32_t         model_of[NS_MAX];
    struct graph_model*     m = g->m;
    struct unit*            u = &g->u;
    run_unit(u, g->unit_mem, 1, g->err);
    tree_begin(u);
    for (uint32_t n = 1; n < m->ns_count; n++) {
        m->ns[n].file = 0;
    }
    model_of[NS_ROOT] = 1;
    /* Bound: each namespace of the unit once; tree_ns stops at NS_MAX. */
    for (uint32_t un = NS_ROOT; un < u->ns_count; un++) {
        uint32_t mn = model_of[un];
        char     dir[PATH_BYTES];
        if (un != NS_ROOT && !has_dir(m, mn)) {
            continue;
        }
        ns_str(u, un, dir, sizeof dir);
        for (char* c = dir; *c != 0; c++) {
            *c = *c == '.' ? '/' : *c;
        }
        uint32_t count = dir_list(m, mn, un == NS_ROOT, d);
        for (uint32_t i = 0; i < count; i++) {
            char     path[2 * PATH_BYTES];
            uint32_t len = (uint32_t)strlen(d[i].name);
            snprintf(path, sizeof path, "%s%s%s", dir, dir[0] != 0 ? "/" : "", d[i].name);
            if (d[i].file == 2) {
                uint32_t b = tree_ns(u, un, d[i].name, len - 9, path);
                if (!b)
                    return 0;
                model_of[b] = d[i].ns;
                u->nss[b].is_binary = 1;
                memcpy(u->nss[b].digest, m->ns[d[i].ns].digest, 32);
                continue;
            }
            uint32_t in =
                d[i].ns == mn ? un : tree_ns(u, un, d[i].name, d[i].file ? len - 2 : len, path);
            if (in == 0) {
                return 0;
            }
            model_of[in] = d[i].ns;
            if (!d[i].file) {
                u->nss[in].dir = 1;
            } else if (!unit_file(g, d[i].ns, in, path)) {
                return 0;
            }
        }
    }
    return 1;
}

/* Whether the parsed unit's files hold the model's entries: a definition
 * object that is two definitions, or another's, is refused here. 1, or 0
 * said. */
static int unit_matches(struct graph* g) {
    const struct graph_model* m = g->m;
    const struct unit*        u = &g->u;
    for (uint32_t n = 1; n < m->ns_count; n++) {
        const struct graph_ns* ns = &m->ns[n];
        if (ns->gone || ns->file == 0) {
            continue;
        }
        const struct file* f = &u->files[ns->file - 1];
        uint32_t           e = f->entries;
        int                ok = f->tail == 0;
        if (ns->comment_len != 0 || (ns->first != 0 && m->e[ns->first].kind == GE_FREE)) {
            ok = ok && e != 0 && u->nodes[e].kind == N_FREE;
            e = ok ? u->nodes[e].next : 0;
        }
        /* Bound: the namespace's entries, beside the file's. */
        for (uint32_t x = ns->first; ok && x != 0; x = m->e[x].next) {
            const struct graph_entry* me = &m->e[x];
            if (e == 0) {
                ok = 0;
                break;
            }
            const struct tok* t = &u->toks[u->nodes[e].tok];
            ok = me->kind == GE_FREE
                   ? u->nodes[e].kind == N_FREE
                   : u->nodes[e].kind != N_FREE && t->len == me->name_len
                         && memcmp(u->src + t->off, m->text + me->name, t->len) == 0;
            e = u->nodes[e].next;
        }
        if (!ok || e != 0) {
            out_printf(
                g->err,
                "lang: %s does not read back as its namespace's entries\n",
                u->paths + f->path);
            return 0;
        }
    }
    return 1;
}

/* ---- the model from a unit --------------------------------------------------- */

/* The namespace comment and the entries of the unit's file f into model
 * namespace n, each definition rendered in form. 1, or 0 said. */
static int model_file(
    struct graph* g, struct graph_model* m, uint32_t n, uint32_t f, enum fmt_form form) {
    struct unit* u = &g->u;
    uint32_t     e = u->files[f].entries;
    if (u->files[f].tail != 0) {
        out_printf(
            g->err,
            "lang: internal: %s has comments after its entries\n",
            u->paths + u->files[f].path);
        return 0;
    }
    if (e != 0 && u->nodes[e].kind == N_FREE) {
        /* the namespace's comment, or the mark that it has none */
        if (!fmt_free_empty(u, e)) {
            fmt_start(u);
            fmt_free(u, e);
            m->ns[n].comment = graph_pool_add(g, m, u->out, u->out_len);
            m->ns[n].comment_len = u->out_len;
            if (m->ns[n].comment == UINT32_MAX) {
                return 0;
            }
        }
        e = u->nodes[e].next;
    }
    /* Bound: the file's entries. */
    for (; e != 0; e = u->nodes[e].next) {
        const struct tok* t = &u->toks[u->nodes[e].tok];
        int               free = u->nodes[e].kind == N_FREE;
        if (free) {
            fmt_start(u);
            fmt_free(u, e);
        } else {
            fmt_one(u, e, form);
        }
        if (u->out_overflow) {
            out_printf(g->err, "lang: a definition's rendering is more than %u bytes\n", OUT_MAX);
            return 0;
        }
        uint32_t x = graph_model_entry_new(
            g, m, free ? GE_FREE : GE_DEF, u->src + t->off, free ? 0 : t->len, u->out, u->out_len);
        if (x == 0) {
            return 0;
        }
        graph_model_append(m, n, x);
    }
    return 1;
}

static void files_of(struct graph* g) {
    memset(g->file_of, 0, sizeof g->file_of);
    for (uint32_t f = 0; f < g->u.file_count; f++) {
        g->file_of[g->u.files[f].ns] = f + 1;
    }
}

/* The parsed unit as model m, with the same namespace indices and each
 * definition rendered in form. */
static int model_from_unit(struct graph* g, struct graph_model* m, enum fmt_form form) {
    struct unit* u = &g->u;
    graph_model_clear(m);
    files_of(g);
    for (uint32_t n = NS_ROOT + 1; n < u->ns_count; n++) {
        const char* name = u->paths + u->nss[n].name;
        if (graph_model_ns_new(g, m, u->nss[n].parent, name, (uint32_t)strlen(name)) != n) {
            return 0;
        }
        m->ns[n].is_binary = u->nss[n].is_binary;
        memcpy(m->ns[n].digest, u->nss[n].digest, 32);
    }
    for (uint32_t n = NS_ROOT; n < u->ns_count; n++) {
        if (g->file_of[n] != 0 && !model_file(g, m, n, g->file_of[n] - 1, form)) {
            return 0;
        }
    }
    return 1;
}

/* ---- the tree's objects ----------------------------------------------------- */

static int obj_add(struct graph* g, uint32_t* len, const void* s, uint32_t n) {
    if (n > GRAPH_OBJECT_MAX - *len) {
        return 0;
    }
    memcpy(g->obj + 1 + *len, s, n);
    *len += n;
    return 1;
}

/* The entries of file f, after its comment, into the object being
 * assembled. */
static int ns_entries(struct graph* g, uint32_t f, uint32_t* len, uint32_t* count) {
    struct unit* u = &g->u;
    uint32_t     e = u->files[f].entries;
    if (e != 0 && u->nodes[e].kind == N_FREE) {
        e = u->nodes[e].next; /* the comment, or the mark */
    }
    /* Bound: the file's entries, at most NS_ENTRIES_MAX (lang/parse.c). */
    for (; e != 0; e = u->nodes[e].next, (*count)++) {
        uint8_t head[5];
        if (u->nodes[e].kind == N_FREE) {
            fmt_start(u);
            fmt_free(u, e);
            head[0] = TAG_FREE;
            put32(head + 1, u->out_len);
            if (!obj_add(g, len, head, 5) || !obj_add(g, len, u->out, u->out_len)) {
                return 0;
            }
            continue;
        }
        const struct tok* t = &u->toks[u->nodes[e].tok];
        uint32_t          d = names_entry(g->ck, u->files[f].ns, u->src + t->off, t->len);
        head[0] = TAG_DEF;
        head[1] = (uint8_t)t->len;
        if (!obj_add(g, len, head, 2) || !obj_add(g, len, u->src + t->off, t->len)) {
            return 0;
        }
        if (d == 0 || !obj_add(g, len, graph_source_id(g, d), 32)) {
            return 0;
        }
    }
    return 1;
}

struct child_ref {
    const char* name;
    uint32_t    ns;
};

static int child_order(const void* a, const void* b) {
    return strcmp(((const struct child_ref*)a)->name, ((const struct child_ref*)b)->name);
}

/* Namespace n's object, from its file and its children's objects: its
 * hash in g->ns_hash[n]. 1, or 0 said. */
static int ns_store(struct graph* g, uint32_t n) {
    static struct child_ref c[NS_MAX];
    struct unit*            u = &g->u;
    uint32_t                len = NS_HEAD;
    uint32_t                entries = 0;
    uint32_t                children = 0;
    memset(g->obj, 0, 1 + NS_HEAD);
    g->obj[0] = KIND_NS;
    uint32_t f = g->file_of[n];
    if (f != 0) {
        uint32_t e = u->files[f - 1].entries;
        if (e != 0 && u->nodes[e].kind == N_FREE && !fmt_free_empty(u, e)) {
            fmt_start(u);
            fmt_free(u, e);
            put32(g->obj + 1, u->out_len);
            if (!obj_add(g, &len, u->out, u->out_len)) {
                goto big;
            }
        }
        if (!ns_entries(g, f - 1, &len, &entries)) {
            goto big;
        }
    }
    for (uint32_t x = n + 1; x < u->ns_count; x++) {
        if (u->nss[x].parent == n) {
            c[children++] = (struct child_ref){ u->paths + u->nss[x].name, x };
        }
    }
    qsort(c, children, sizeof c[0], child_order);
    for (uint32_t i = 0; i < children; i++) {
        uint8_t head[2] = {
            u->nss[c[i].ns].is_binary ? TAG_BINARY : TAG_NS, (uint8_t)strlen(c[i].name)
        };
        if (!obj_add(g, &len, head, 2) || !obj_add(g, &len, c[i].name, head[1])
            || !obj_add(g, &len, g->ns_hash[c[i].ns], 32))
        {
            goto big;
        }
    }
    put32(g->obj + 1 + 4, entries);
    put32(g->obj + 1 + 8, children);
    return graph_object_put(g, g->obj, len, g->ns_hash[n]);
big:
    if (!u->out_overflow) {
        char name[PATH_BYTES];
        out_printf(
            g->err,
            "lang: the namespace %s is more than an object holds\n",
            ns_str(u, n, name, sizeof name));
    }
    return 0;
}

/* Store the resolved definitions and their namespaces, children before parents. */
int graph_tree_store(struct graph* g, enum source_format format, uint8_t root[32]) {
    struct unit* u = &g->u;
    if (!graph_source_store(g, format, 1)) {
        return 0;
    }
    files_of(g);
    for (uint32_t n = u->ns_count; n-- > NS_ROOT;) {
        if (u->nss[n].is_binary)
            memcpy(g->ns_hash[n], u->nss[n].digest, 32);
        else if (!ns_store(g, n)) {
            return 0;
        }
    }
    memcpy(root, g->ns_hash[NS_ROOT], 32);
    /* Expanded references may take more text or tokens than the edited
     * input. Admit only a canonical tree the next operation can read. */
    if (!model_from_unit(g, g->m, FMT_STORED))
        return 0;
    if (u->asset_count)
        return graph_edit_read(g, 1) == 0 && graph_mirror_valid(g, 0);
    return unit_make(g) && parse(u) == 0;
}

/* ---- reading a tree ------------------------------------------------------------ */

/* Make a fresh checker for the stored tree, including its name table. */
static int stored_unit(struct graph* g) {
    if (!unit_make(g) || parse(&g->u) != 0 || !unit_matches(g) || check_begin(g->ck, &g->u) != 0) {
        out_put(g->err, "lang: invalid stored source tree\n");
        return 0;
    }
    return 1;
}

int graph_read_loaded(struct graph* g, int resolve) {
    if (!stored_unit(g)) {
        return 2;
    }
    if (!g->m->bound_defs) {
        if (resolve) {
            resolve_all(g->ck, NULL, NULL);
        }
        return 0;
    }
    if (g->m->legacy_defs) {
        out_put(g->err, "lang: the tree mixes text-only and bound definitions\n");
        return 2;
    }
    if (!graph_source_resolve(g) || !graph_source_store(g, SOURCE_BOUND, 0)) {
        return 2;
    }
    /* A namespace promises these exact bindings. Reject a well-hashed object
     * placed under a name or beside a dependency different from its own. */
    for (uint32_t n = 1; n < g->m->ns_count; n++) {
        const struct graph_ns* ns = &g->m->ns[n];
        for (uint32_t i = ns->first; i != 0; i = g->m->e[i].next) {
            const struct graph_entry* e = &g->m->e[i];
            if (e->kind != GE_DEF) {
                continue;
            }
            uint32_t d = names_entry(
                g->ck, g->u.files[ns->file - 1].ns, g->m->text + e->name, e->name_len);
            if (!d || memcmp(graph_source_id(g, d), e->source, 32)) {
                out_put(g->err, "lang: stored source references disagree with the namespace\n");
                return 2;
            }
        }
    }
    /* A check or build starts with its own reachable definitions. */
    return resolve || stored_unit(g) ? 0 : 2;
}

int graph_tree_read(struct graph* g, const uint8_t root[32], int resolve) {
    g->trees_read++;
    return model_load(g, root) ? graph_read_loaded(g, resolve) : 2;
}

/* The edited model read as a tree: refused, with nothing changed, when its
 * text does not parse or its names are not a table, which the parser and
 * the checker said; then, with resolve, resolved for the renderers. 0, or
 * the status. */
int graph_edit_read(struct graph* g, int resolve) {
    if (!unit_make(g)) {
        return 2;
    }
    if (parse(&g->u) != 0) {
        return 1;
    }
    if (!unit_matches(g)) {
        return 2;
    }
    if (check_begin(g->ck, &g->u) != 0) {
        return 1;
    }
    if (resolve && !graph_source_resolve(g)) {
        return g->ck->errors ? 1 : 2;
    }
    return 0;
}

/* The mirror reads every nonhidden directory as a G namespace and
 * distinguishes resource leaves from source files by their exact suffix. */
static int mirror_asset_path(const char* path) {
    const char* part = path;
    const char* slash;
    uint32_t    depth = 0;
    while ((slash = strchr(part, '/')) != NULL) {
        uint32_t len = (uint32_t)(slash - part);
        if (++depth > NS_DEPTH_MAX || !ns_word((const uint8_t*)part, len)
            || (depth == 1 && len == 7 && memcmp(part, "prelude", 7) == 0))
            return 0;
        part = slash + 1;
    }
    size_t len = strlen(part);
    return len != 0 && part[0] != '.' && !(len >= 2 && strcmp(part + len - 2, ".g") == 0);
}

/* Host discovery counts every directory before tree_finish removes those
 * holding only raw files. Use that same budget, including shared prefixes.
 * The scratch namespaces and their names end with this check. */
static int mirror_directories(struct unit* u, char paths[][ASSET_PATH_MAX + 1]) {
    uint32_t namespaces = u->ns_count;
    uint32_t names = u->paths_len;
    uint32_t ns = NS_ROOT;
    for (uint32_t i = 0; ns && i < u->asset_count; i++) {
        ns = NS_ROOT;
        const char* part = paths[i];
        const char* slash;
        while ((slash = strchr(part, '/')) != NULL) {
            ns = tree_ns(u, ns, part, (uint32_t)(slash - part), paths[i]);
            if (!ns)
                break;
            part = slash + 1;
        }
    }
    tree_trim(u, namespaces, names);
    return ns != 0;
}

/* A mirror import frames one complete file, including its UTF-8 path and
 * zero padding. Bindings can advertise lengths much larger than the stream. */
static int mirror_charge(uint64_t* total, size_t path, uint64_t bytes) {
    if (bytes > SOURCE_IMPORT_MAX)
        return 0;
    *total += sizeof(struct source_file) + ((path + bytes + 7) & ~UINT64_C(7));
    return *total <= SOURCE_IMPORT_MAX;
}

/* PATH_BYTES fits a full namespace. Reserve its mirror suffix separately. */
static void binary_path(
    const struct unit* u, uint32_t n, char path[PATH_BYTES + sizeof ".binary.g"]) {
    ns_str(u, n, path, PATH_BYTES);
    for (char* c = path; *c; c++)
        if (*c == '.')
            *c = '/';
    strcat(path, ".binary.g");
}

/* A resource and a namespace can both need a directory of the same name.
 * Only leaves must be distinct from all directories. Two declarations for
 * the same leaf may coexist when they select the same bytes. */
int graph_mirror_valid(struct graph* g, int exporting) {
    struct unit* u = &g->u;
    /* No rendering is live. Decode each declaration once into its own slot. */
    _Static_assert(RESOURCES_MAX * (ASSET_PATH_MAX + 1u) <= OUT_MAX, "asset path scratch");
    char (*paths)[ASSET_PATH_MAX + 1] = (void*)u->out;
    uint64_t bytes = 0;
    for (uint32_t f = 0; f < u->file_count; f++) {
        for (uint32_t n = u->files[f].entries; n; n = u->nodes[n].next) {
            const struct node* def = &u->nodes[n];
            if (def->kind == N_RESOURCE
                && (!asset_path(u, def, paths[def->b]) || !mirror_asset_path(paths[def->b])))
            {
                out_put(g->err, "source: unsupported mirror asset path\n");
                return 0;
            }
        }
    }
    for (uint32_t i = 0; i < u->asset_count; i++) {
        const char* path = paths[i];
        size_t      len = strlen(path);
        int         seen = 0;
        /* Canonical G files all end in .g, which a resource leaf cannot. */
        for (uint32_t f = 0; f < u->file_count; f++) {
            const char* file = u->paths + u->files[f].path;
            if (strncmp(file, path, len) == 0 && file[len] == '/') {
                out_printf(g->err, "source: mirror file %s is also a directory\n", path);
                return 0;
            }
        }
        for (uint32_t j = 0; j < u->asset_count; j++) {
            if (strncmp(paths[j], path, len) != 0)
                continue;
            if (paths[j][len] == '/') {
                out_printf(g->err, "source: mirror file %s is also a directory\n", path);
                return 0;
            }
            const struct asset_binding *a = &u->assets[i], *b = &u->assets[j];
            if (paths[j][len] != 0)
                continue;
            if (exporting && (a->length != b->length || memcmp(a->digest, b->digest, 32))) {
                out_printf(g->err, "source: mirror file %s has conflicting revisions\n", path);
                return 0;
            }
            if (j < i)
                seen = 1;
        }
        if (!seen && !mirror_charge(&bytes, len, u->assets[i].length))
            goto large;
    }
    for (uint32_t n = NS_ROOT + 1; n < u->ns_count; n++) {
        if (!u->nss[n].is_binary)
            continue;
        char file[PATH_BYTES + sizeof ".binary.g"];
        binary_path(u, n, file);
        for (uint32_t i = 0; i < u->asset_count; i++) {
            size_t len = strlen(paths[i]);
            if (!strncmp(file, paths[i], len) && file[len] == '/') {
                out_printf(g->err, "source: mirror file %s is also a directory\n", paths[i]);
                return 0;
            }
        }
        if (!mirror_charge(&bytes, strlen(file), 65))
            goto large;
    }
    if (!mirror_directories(u, paths))
        return 0;
    /* The paths scratch is free. Render the same resolved text as export:
     * a short declaration grew its digest and length during binding. */
    for (uint32_t f = 0; f < u->file_count; f++) {
        fmt_file(u, f, FMT_SHORT);
        if (u->out_overflow
            || !mirror_charge(&bytes, strlen(u->paths + u->files[f].path), u->out_len))
            goto large;
    }
    return 1;
large:
    out_printf(
        g->err,
        "source: canonical resource mirror exceeds the %u-byte import limit\n",
        SOURCE_IMPORT_MAX);
    return 0;
}

/* A commit or fast-forward must admit the actual export of an older tree.
 * Restore the fresh checker so run_tree can report unresolved names. */
int graph_tree_for_commit(struct graph* g, const uint8_t root[32]) {
    int status = graph_tree_read(g, root, 0);
    if (status)
        return status;
    if (!g->u.asset_count) {
        uint32_t n = NS_ROOT + 1;
        while (n < g->u.ns_count && !g->u.nss[n].is_binary)
            n++;
        if (n == g->u.ns_count)
            return 0;
    }
    resolve_all(g->ck, NULL, NULL);
    return !g->ck->errors && graph_mirror_valid(g, 0) && check_begin(g->ck, &g->u) == 0 ? 0 : 2;
}

/* Authoring starts from the physical file named by each declaration. Only
 * freshly supplied text is rebound; stored definitions retain their bytes. */
static int bind_assets(struct graph* g, const struct session* s, const char* edited_ns) {
    struct unit* u = &g->u;
    for (uint32_t f = 0; f < u->file_count; f++) {
        for (uint32_t n = u->files[f].entries; n; n = u->nodes[n].next) {
            const struct node* def = &u->nodes[n];
            if (def->kind != N_RESOURCE)
                continue;
            char path[ASSET_PATH_MAX + 1];
            if (!asset_path(u, def, path) || !mirror_asset_path(path)) {
                out_put(g->err, "source: unsupported mirror asset path\n");
                return 0;
            }
            char        ns[DEF_STR_MAX], name[DEF_STR_MAX];
            const char* prefix = edited_ns ? edited_ns : ns_str(u, u->files[f].ns, ns, sizeof ns);
            const struct tok* t = &u->toks[def->tok];
            int               size = snprintf(
                name,
                sizeof name,
                "%s%s%.*s",
                prefix,
                *prefix ? "." : "",
                (int)t->len,
                u->src + t->off);
            if (size < 0 || (size_t)size >= sizeof name || !g->bind_asset
                || !g->bind_asset(s->ref, s->name, name, path, &u->assets[def->b]))
            {
                out_put(g->err, "source: cannot bind asset under the working-tree grant\n");
                return 0;
            }
        }
    }
    return 1;
}

/* The objects of the unit, parsed and resolved, into the store, those it
 * holds already left as they are, and the session's root moved to them:
 * the root printed. A tree whose objects are all there is the session's
 * own, or one it had, and costs no transaction. */
int graph_session_store(struct graph* g, struct session* s, int base_changed) {
    uint8_t root[32];
    int64_t w = kvt_begin_write(&g->t, 0, g->now_ms);
    if (w < 0) {
        out_printf(g->err, "lang: the store has no writer (%lld)\n", (long long)w);
        return 2;
    }
    g->puts = 0;
    if (!graph_tree_store(g, SOURCE_BOUND, root)) {
        kvt_abort(&g->t, w);
        return 2;
    }
    if (g->puts == 0) {
        kvt_abort(&g->t, w);
    } else if (kvt_commit(&g->t, w) < 0) {
        out_put(g->err, "lang: the store refused the tree's commit\n");
        return 2;
    } else {
        g->changed = 1;
    }
    if (g->stage_assets)
        return g->stage_assets(g, s, root);
    if (base_changed || g->save_assets || memcmp(root, s->root, 32) != 0) {
        memcpy(s->root, root, 32);
        if (!graph_session_put(g, s)) {
            return 2;
        }
    }
    graph_print_hash(g, s->root);
    return 0;
}

/* ---- the operations -------------------------------------------------------------- */

/* The work memory, aligned as malloc aligns: the unit, the checker and
 * after it the passes, the model, the two object buffers and the app
 * index (struct apps), which a pass may run beside, each part
 * rounded to 16 bytes. The passes are the compiler's, for the tree's
 * check (a commit, a merge, check) and a hash, and they hold too the
 * merge's tables (graph_merge_bytes) and the text a put or a replace-all
 * brings (g->text), neither live while a pass runs: a put or a replace-all
 * runs none, and a merge runs one only after its walk and its tree
 * merge, and then only with no conflict to keep, so that nothing reads
 * its tables after it. */
struct work_layout {
    size_t ck, source, m, def, obj, apps, cache, end;
};

static struct work_layout work_layout(void) {
    size_t passes = run_pass_bytes(RUN_BUILD);
    if (run_pass_bytes(RUN_HASH) > passes) {
        passes = run_pass_bytes(RUN_HASH);
    }
    /* A source walk may run beside an edit or merge. Compiler passes run
     * after that walk, and a merge resolves the tree again before storing it.
     * The recursive-member read cache lives for the full transaction. */
    size_t editing = graph_merge_bytes();
    if (sizeof(struct graph_model) > editing)
        editing = sizeof(struct graph_model);
    struct work_layout l;
    l.ck = run_unit_bytes();
    size_t after = l.ck + sizeof(struct checker);
    l.source = (after + editing + 15) & ~(size_t)15;
    size_t source_end = l.source + graph_source_bytes();
    l.m = ((after + passes > source_end ? after + passes : source_end) + 15) & ~(size_t)15;
    size_t object = (GRAPH_OBJECT_MAX + 1 + 15) & ~(size_t)15;
    l.def = l.m + ((sizeof(struct graph_model) + 15) & ~(size_t)15);
    l.obj = l.def + object;
    l.apps = l.obj + object;
    l.cache = l.apps + ((sizeof(struct apps) + 15) & ~(size_t)15);
    l.end = l.cache + graph_source_cache_bytes();
    return l;
}

size_t graph_work_bytes(void) {
    return work_layout().end;
}

uint8_t* graph_emit_buffer(struct graph* g, size_t bytes) {
    struct work_layout l = work_layout();
    return bytes <= l.apps - l.m ? (uint8_t*)g->unit_mem + l.m : NULL;
}

void graph_attach(
    struct graph* g, struct kv* s, char* work, uint64_t now_ms, struct out* out, struct out* err) {
    struct work_layout l = work_layout();
    memset(g, 0, sizeof *g);
    g->s = s;
    g->out = out;
    g->err = err;
    g->now_ms = now_ms;
    g->r0 = -1;
    g->r1 = -1;
    kvt_attach(&g->t, s);
    g->unit_mem = work;
    g->ck = (struct checker*)(void*)(work + l.ck);
    g->passes = (char*)(g->ck + 1);
    g->m = (struct graph_model*)(void*)(work + l.m);
    g->text = (struct graph_model*)(void*)g->passes;
    g->source = (struct source_work*)(void*)(work + l.source);
    g->source_cache = (struct source_cache*)(void*)(work + l.cache);
    g->def = (uint8_t*)work + l.def;
    g->obj = (uint8_t*)work + l.obj;
    g->apps = (struct apps*)(void*)(work + l.apps); /* after the rest, outside the passes */
}

int graph_make(struct graph* g, const uint8_t hash_key[32], uint64_t replica_id) {
    int64_t f = kv_fork(g->s, 0);
    if (f != 1) {
        out_printf(g->err, "lang: the new store has no root 1 (%lld)\n", (long long)f);
        return 2;
    }
    int64_t r = kvt_init(&g->t, 0, hash_key, replica_id, KVT_BRANCH_FACTOR);
    if (r != 0) {
        out_printf(g->err, "lang: the new store's root 0 is no tree (%lld)\n", (long long)r);
        return 2;
    }
    g->changed = 1;
    return 0;
}

int graph_valid(struct graph* g) {
    struct kvt_info info;
    int64_t         r0 = kv_begin_read(g->s, 0);
    int64_t         r1 = kv_begin_read(g->s, 1);
    int             ok = r0 >= 0 && r1 >= 0 && kvt_info(&g->t, r0, &info) == 0
                      && kvt_info(&g->t, r1, &info) != 0;
    if (r0 >= 0) {
        kv_end_read(g->s, r0);
    }
    if (r1 >= 0) {
        kv_end_read(g->s, r1);
    }
    if (!ok) {
        out_put(
            g->err,
            "lang: the store is not a source graph's: no tree in root 0, or no plain map in "
            "root 1\n");
        return 2;
    }
    return 0;
}

/* The readers of an operation, opened and closed around it. */
static int readers_begin(struct graph* g) {
    graph_source_begin(g);
    g->r0 = kv_begin_read(g->s, 0);
    g->r1 = kv_begin_read(g->s, 1);
    if (g->r0 < 0 || g->r1 < 0) {
        out_put(g->err, "lang: the store has no reader free\n");
        return 0;
    }
    return 1;
}

/* Every operation but show, find, list and hash begins here, which drops
 * the tree they keep in the work memory; they open their readers with
 * readers_begin. */
int graph_begin(struct graph* g) {
    g->read_kept = false;
    return readers_begin(g);
}

int graph_end(struct graph* g, int status) {
    if (g->r0 >= 0) {
        kv_end_read(g->s, g->r0);
    }
    if (g->r1 >= 0) {
        kv_end_read(g->s, g->r1);
    }
    g->r0 = -1;
    g->r1 = -1;
    return status;
}

/* ---- open, sessions, abort --------------------------------------------------- */

static uint32_t    session_count;
static const char* session_clash;
static int         session_clashes;

static void session_seen(struct graph* g, const struct session* s) {
    (void)g;
    session_count++;
    if (session_clash != NULL && strcmp(s->ref, session_clash) == 0) {
        session_clashes = 1;
    }
}

/* The empty namespace written when absent: an empty tree's root. */
static int empty_root(struct graph* g, uint8_t root[32]) {
    memset(g->obj, 0, 1 + NS_HEAD);
    g->obj[0] = KIND_NS;
    sha256(g->obj, 1 + NS_HEAD, root);
    uint8_t          key[33];
    struct kvt_entry e;
    object_key(key, root);
    if (kvt_get(&g->t, g->r0, key, sizeof key, &e) >= 0) {
        return 1;
    }
    int64_t w = kvt_begin_write(&g->t, 0, g->now_ms);
    if (w < 0 || !graph_object_put(g, g->obj, NS_HEAD, root) || kvt_commit(&g->t, w) < 0) {
        if (w >= 0) {
            kvt_abort(&g->t, w);
        }
        out_put(g->err, "lang: the store refused the empty namespace\n");
        return 0;
    }
    g->changed = 1;
    return 1;
}

/* Whether a new session of the name can be opened on the ref: the ref's
 * name at most GRAPH_REF_MAX bytes, both names words, neither a commit's
 * digits, the session's no session's or ref's and no session's ref, and
 * fewer than GRAPH_SESSIONS_MAX open. 1, or 0 said. */
int graph_session_free(struct graph* g, const char* ref, const char* session) {
    struct session s;
    uint8_t        hash[32];
    if (strlen(ref) > GRAPH_REF_MAX) {
        out_printf(
            g->err,
            "lang: a ref's name is 1 to %u bytes, so that merge- and it name a session\n",
            GRAPH_REF_MAX);
        return 0;
    }
    if (!graph_handle_word(ref) || !graph_handle_word(session) || graph_unhex(session, hash)
        || graph_unhex(ref, hash))
    {
        out_printf(
            g->err,
            "lang: a session's and a ref's name is 1 to %u bytes of a-z, 0-9 and -, and not a "
            "commit's digits\n",
            GRAPH_NAME_MAX);
        return 0;
    }
    session_count = 0;
    session_clash = session;
    session_clashes = 0;
    if (sessions_each(g, session_seen) < 0) {
        return 0;
    }
    int named = graph_session_get(g, session, &s);
    if (named != 0 || session_clashes || ref_named(g, session) || graph_session_get(g, ref, &s) != 0
        || strcmp(ref, session) == 0)
    {
        out_printf(g->err, "lang: %s or %s is a session's or a ref's name already\n", session, ref);
        return 0;
    }
    if (session_count >= GRAPH_SESSIONS_MAX) {
        out_printf(g->err, "lang: %u sessions are open\n", GRAPH_SESSIONS_MAX);
        return 0;
    }
    return 1;
}

int graph_open(struct graph* g, const char* ref, const char* session) {
    struct session s;
    struct commit  c;
    if (!graph_begin(g) || !graph_session_free(g, ref, session)) {
        return graph_end(g, 2);
    }
    memset(&s, 0, sizeof s);
    snprintf(s.name, sizeof s.name, "%s", session);
    snprintf(s.ref, sizeof s.ref, "%s", ref);
    int r = graph_ref_get(g, g->r0, ref, s.base);
    if (r < 0) {
        return graph_end(g, 2);
    }
    if (r > 0) {
        if (!graph_commit_get(g, g->r0, s.base, &c)) {
            return graph_end(g, 2);
        }
        memcpy(s.root, c.root, 32);
    } else if (!empty_root(g, s.root)) {
        return graph_end(g, 2);
    }
    if (!graph_session_put(g, &s)) {
        return graph_end(g, 2);
    }
    graph_print_hash(g, s.root);
    return graph_end(g, 0);
}

/* A session as a line: its name, its ref and its base, and a merge
 * session's other commit after them. */
static void session_print(struct graph* g, const struct session* s) {
    char base[65];
    char other[66] = "";
    graph_hex(s->base, base);
    if (memcmp(s->other, graph_zero_hash, 32) != 0) {
        other[0] = ' ';
        graph_hex(s->other, other + 1);
    }
    out_printf(
        g->out,
        "%s %s %s%s\n",
        s->name,
        s->ref,
        memcmp(s->base, graph_zero_hash, 32) == 0 ? "none" : base,
        other);
}

int graph_sessions(struct graph* g) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, sessions_each(g, session_print) < 0 ? 2 : 0);
}

int graph_abort(struct graph* g, const char* session) {
    struct session s;
    uint8_t        key[SESSION_KEY_MAX];
    if (!graph_begin(g) || !graph_session_named(g, session, &s)) {
        return graph_end(g, 2);
    }
    int64_t w = kv_begin_write(g->s, 1);
    if (w < 0 || kv_del(g->s, w, key, session_key(key, session)) < 0
        || !graph_conflicts_delete(g, w, session) || (g->save_assets && !g->save_assets(g, w, &s))
        || kv_commit(g->s, w) < 0)
    {
        if (w >= 0) {
            kv_abort(g->s, w);
        }
        out_printf(g->err, "lang: the store refused the abort of %s\n", session);
        return graph_end(g, 2);
    }
    g->changed = 1;
    return graph_end(g, 0);
}

/* ---- the writes ---------------------------------------------------------------- */

/* A text a put or a replace-all brings, parsed alone as a file of the root
 * namespace into g->text, each definition as its author wrote it: 0, or
 * 1 having said why it does not parse, 2 for anything else. */
static int text_read(
    struct graph* g, const char* session, const char* path, const char* text, uint32_t len) {
    struct unit* u = &g->u;
    uint32_t     room = 0;
    run_unit(u, g->unit_mem, 0, g->err);
    tree_begin(u);
    char* at = tree_room(u, &room);
    if (at == NULL || len > room) {
        out_printf(g->err, "lang: the text is more than %u bytes\n", EDIT_BYTES_MAX);
        return 2;
    }
    memcpy(at, text, len);
    if (tree_file(u, NS_ROOT, "the text", len) == NULL) {
        return 2;
    }
    if (parse(u) != 0) {
        return 1;
    }
    if (u->asset_count) {
        struct session s;
        if (!graph_session_named(g, session, &s) || !bind_assets(g, &s, path))
            return 2;
    }
    return model_from_unit(g, g->text, FMT_WRITTEN) ? 0 : 2;
}

/* Whether the text's definitions are named alike, two of them. */
static int text_twice(struct graph* g, const struct graph_model* t) {
    for (uint32_t a = t->ns[1].first; a != 0; a = t->e[a].next) {
        for (uint32_t b = t->e[a].next; b != 0; b = t->e[b].next) {
            if (t->e[a].kind == GE_DEF && t->e[b].kind == GE_DEF
                && t->e[a].name_len == t->e[b].name_len
                && memcmp(t->text + t->e[a].name, t->text + t->e[b].name, t->e[a].name_len) == 0)
            {
                out_printf(
                    g->err,
                    "lang: the text defines %.*s twice\n",
                    t->e[a].name_len,
                    t->text + t->e[a].name);
                return 1;
            }
        }
    }
    return 0;
}

/* Entry x of the text, copied into the tree's model: its index, or 0. */
static uint32_t text_copy(struct graph* g, uint32_t x) {
    const struct graph_entry* e = &g->text->e[x];
    uint32_t                  copy = graph_model_entry_new(
        g, g->m, e->kind, g->text->text + e->name, e->name_len, g->text->text + e->text, e->len);
    if (copy)
        g->m->e[copy].written = 1;
    return copy;
}

/* The session and its tree into g->m: 0, or the status said. */
static int session_tree(struct graph* g, const char* session, struct session* s) {
    if (!graph_session_named(g, session, s) || !model_load(g, s->root)) {
        return 2;
    }
    /* Earlier writers accepted full forms larger than a unit. An edit can
     * shorten such a session before the parser sees it. */
    return g->m->bound_defs ? graph_read_loaded(g, 1) : 0;
}

/* The edited model as the session's tree. */
static int write_model(struct graph* g, struct session* s) {
    int status = graph_edit_read(g, 1);
    return status != 0 ? status : graph_session_store(g, s, 0);
}

/* After a put of the text t, or a replace-all (t NULL), into namespace path:
 * the conflicts it names cleared. 0, or 2 said. */
static int cleared(
    struct graph*             g,
    const struct session*     s,
    const char*               path,
    const struct graph_model* t,
    int                       scope) {
    static struct name_ref names[NS_ENTRIES_MAX];
    uint32_t               count = 0;
    /* Bound: the text's entries, at most NS_ENTRIES_MAX (lang/parse.c). */
    for (uint32_t x = t != NULL ? t->ns[1].first : 0; x != 0 && count < NS_ENTRIES_MAX;
         x = t->e[x].next)
    {
        if (t->e[x].kind == GE_DEF) {
            names[count++] =
                (struct name_ref){ (const uint8_t*)t->text + t->e[x].name, t->e[x].name_len };
        }
    }
    return graph_conflicts_clear(g, s, path, names, count, scope) ? 0 : 2;
}

static int put(
    struct graph* g,
    const char*   session,
    const char*   path,
    const char*   text,
    uint32_t      len,
    const char*   after) {
    struct session s;
    int            status = text_read(g, session, path, text, len);
    if (status != 0 || text_twice(g, g->text)) {
        return status != 0 ? status : 1;
    }
    struct graph_model* t = g->text;
    if (t->ns[1].comment_len != 0) {
        /* the text's top comment: a heading, as every free comment of a put */
        uint32_t x = graph_model_entry_new(
            g, t, GE_FREE, "", 0, t->text + t->ns[1].comment, t->ns[1].comment_len);
        if (x == 0) {
            return 2;
        }
        model_insert(t, 1, 0, x);
    }
    if ((status = session_tree(g, session, &s)) != 0) {
        return status;
    }
    uint32_t n = model_ns_path(g, path, 1);
    if (n == 0) {
        return 2;
    }
    uint32_t at = g->m->ns[n].last;
    if (after != NULL && (at = model_find(g->m, n, after, (uint32_t)strlen(after), NULL)) == 0) {
        out_put3(
            g->err, "lang: ", path[0] != 0 ? path : "the root namespace", " has no definition ");
        out_put(g->err, after);
        out_char(g->err, '\n');
        return 2;
    }
    /* Bound: the text's entries. A definition that exists is replaced
     * where it stands; what is new goes after at, together. */
    for (uint32_t x = t->ns[1].first; x != 0; x = t->e[x].next) {
        uint32_t prev = 0;
        uint32_t old =
            t->e[x].kind == GE_DEF
                ? model_find(g->m, n, t->text + t->e[x].name, t->e[x].name_len, &prev)
                : 0;
        uint32_t e = text_copy(g, x);
        if (e == 0) {
            return 2;
        }
        if (old != 0) {
            model_unlink(g->m, n, old);
            model_insert(g->m, n, prev, e);
            at = at == old ? e : at;
        } else {
            model_insert(g->m, n, at, e);
            at = e;
        }
    }
    if ((status = write_model(g, &s)) != 0) {
        return status;
    }
    return cleared(g, &s, path, t, CLEAR_NAMES);
}

int graph_put(
    struct graph* g,
    const char*   session,
    const char*   ns,
    const char*   text,
    uint32_t      len,
    const char*   after) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, put(g, session, ns, text, len, after));
}

/* The definitions of the namespace that the text t does not define, which
 * a replace-all deletes, as the line "deleted: a, b\n" in t's pool, since
 * the write reads the tree into g->m again: its offset, and its length in
 * *len, 0 for none; UINT32_MAX said. */
static uint32_t deleted_line(
    struct graph* g, const struct graph_ns* ns, struct graph_model* t, uint32_t* len) {
    const struct graph_model* m = g->m;
    uint32_t                  start = t->text_len;
    /* Bound: the namespace's entries, at most NS_ENTRIES_MAX (lang/parse.c). */
    for (uint32_t x = ns->first; x != 0; x = m->e[x].next) {
        const struct graph_entry* e = &m->e[x];
        if (e->kind != GE_DEF || model_find(t, 1, m->text + e->name, e->name_len, NULL) != 0) {
            continue;
        }
        const char* sep = t->text_len == start ? "deleted: " : ", ";
        if (graph_pool_add(g, t, sep, (uint32_t)strlen(sep)) == UINT32_MAX
            || graph_pool_add(g, t, m->text + e->name, e->name_len) == UINT32_MAX)
        {
            return UINT32_MAX;
        }
    }
    if (t->text_len != start && graph_pool_add(g, t, "\n", 1) == UINT32_MAX) {
        return UINT32_MAX;
    }
    *len = t->text_len - start;
    return start;
}

static int replace_all(
    struct graph* g, const char* session, const char* path, const char* text, uint32_t len) {
    struct session s;
    int            status = text_read(g, session, path, text, len);
    if (status != 0) {
        return status;
    }
    if ((status = session_tree(g, session, &s)) != 0) {
        return status;
    }
    uint32_t n = model_ns_path(g, path, 1);
    if (n == 0) {
        return 2;
    }
    struct graph_ns*    ns = &g->m->ns[n];
    struct graph_model* t = g->text;
    uint32_t            said_len = 0;
    uint32_t            said = deleted_line(g, ns, t, &said_len);
    if (said == UINT32_MAX) {
        return 2;
    }
    ns->first = ns->last = 0;
    ns->count = 0;
    ns->comment = graph_pool_add(g, g->m, t->text + t->ns[1].comment, t->ns[1].comment_len);
    ns->comment_len = t->ns[1].comment_len;
    if (ns->comment == UINT32_MAX) {
        return 2;
    }
    for (uint32_t x = t->ns[1].first; x != 0; x = t->e[x].next) {
        uint32_t e = text_copy(g, x);
        if (e == 0) {
            return 2;
        }
        graph_model_append(g->m, n, e);
    }
    if ((status = write_model(g, &s)) != 0 || (status = cleared(g, &s, path, NULL, CLEAR_NS)) != 0)
    {
        return status;
    }
    if (said_len != 0) {
        out_bytes(g->out, t->text + said, said_len);
    }
    return 0;
}

int graph_replace_all(
    struct graph* g, const char* session, const char* ns, const char* text, uint32_t len) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, replace_all(g, session, ns, text, len));
}

static int delete(struct graph* g, const char* session, const char* name) {
    struct session s;
    char           path[PATH_BYTES];
    const char*    last = NULL;
    int            status = session_tree(g, session, &s);
    if (status != 0) {
        return status;
    }
    if (!split_name(g, name, path, &last)) {
        return 2;
    }
    uint32_t        n = ns_at(g->m, path);
    uint32_t        e = n != 0 ? model_find(g->m, n, last, (uint32_t)strlen(last), NULL) : 0;
    struct name_ref one = { (const uint8_t*)last, (uint32_t)strlen(last) };
    if (e == 0 && graph_conflict_held(g, &s, SUBJECT_DEF, path, one.s, one.len)) {
        /* a conflicted name the merge session does not hold: kept so */
        if (!graph_conflicts_clear(g, &s, path, &one, 1, CLEAR_NAMES)) {
            return 2;
        }
        graph_print_hash(g, s.root);
        return 0;
    }
    if (e != 0) {
        model_unlink(g->m, n, e);
        if ((status = write_model(g, &s)) != 0) {
            return status;
        }
        return graph_conflicts_clear(g, &s, path, &one, 1, CLEAR_NAMES) ? 0 : 2;
    }
    uint32_t c = n != 0 ? model_child(g->m, n, last, (uint32_t)strlen(last)) : 0;
    if (c == 0
        && (graph_conflict_held(g, &s, SUBJECT_COMMENT, path, one.s, one.len)
            || graph_conflict_held(g, &s, SUBJECT_BINARY, path, one.s, one.len)))
    {
        /* a namespace the merge session does not hold, whose comment is a
         * conflict: kept gone, with what conflicted in it */
        if (!graph_conflicts_clear(g, &s, name, NULL, 0, CLEAR_NS)) {
            return 2;
        }
        graph_print_hash(g, s.root);
        return 0;
    }
    if (c == 0) {
        out_put3(g->err, "lang: no definition or namespace is named ", name, "\n");
        return 2;
    }
    if (g->m->ns[c].count != 0 || has_dir(g->m, c)) {
        out_printf(g->err, "lang: the namespace %s holds something\n", name);
        return 2;
    }
    g->m->ns[c].gone = 1;
    if ((status = write_model(g, &s)) != 0) {
        return status;
    }
    return graph_conflicts_clear(g, &s, name, NULL, 0, CLEAR_NS) ? 0 : 2;
}

int graph_delete(struct graph* g, const char* session, const char* name) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, delete(g, session, name));
}

static int place(struct graph* g, const char* session, const char* name, const char* after) {
    struct session s;
    char           path[PATH_BYTES];
    const char*    last = NULL;
    int            status = session_tree(g, session, &s);
    if (status != 0) {
        return status;
    }
    if (!split_name(g, name, path, &last)) {
        return 2;
    }
    uint32_t n = model_ns_path(g, path, 0);
    uint32_t e = n != 0 ? model_find(g->m, n, last, (uint32_t)strlen(last), NULL) : 0;
    uint32_t at = 0;
    if (e == 0) {
        out_put3(g->err, "lang: no definition is named ", name, "\n");
        return 2;
    }
    if (after != NULL) {
        at = model_find(g->m, n, after, (uint32_t)strlen(after), NULL);
        if (at == 0 || at == e) {
            out_printf(
                g->err,
                "lang: %s has no other definition ",
                path[0] != 0 ? path : "the root namespace");
            out_put(g->err, after);
            out_char(g->err, '\n');
            return 2;
        }
    }
    model_unlink(g->m, n, e);
    model_insert(g->m, n, at, e);
    return write_model(g, &s);
}

int graph_place(struct graph* g, const char* session, const char* name, const char* after) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, place(g, session, name, after));
}

/* Render against the old bindings, then change the one parent link that
 * carries the subtree's entries, comments and binary leaves. */
static int move_namespace(
    struct graph*   g,
    struct session* s,
    uint32_t        ns,
    const char*     from,
    const char*     to,
    const char*     parent,
    const char*     name) {
    size_t   from_len = strlen(from);
    uint32_t len = (uint32_t)strlen(name);
    if (!ns_word((const uint8_t*)name, len)) {
        out_printf(g->err, "lang: invalid namespace name %s\n", to);
        return 2;
    }
    if (ns_full(&g->u, to) || names_full(g->ck, to)) {
        out_printf(g->err, "lang: the destination %s is occupied\n", to);
        return 2;
    }
    if (!strncmp(to, from, from_len) && to[from_len] == '.') {
        out_printf(g->err, "lang: cannot move %s into its own subtree\n", from);
        return 2;
    }
    g->u.move_ns = ns;
    g->u.move_path = to;
    if (!model_from_unit(g, g->m, FMT_STORED))
        return 2;
    uint32_t dst = model_ns_path(g, parent, 1);
    if (!dst)
        return 2;
    struct graph_ns* moved = &g->m->ns[ns];
    moved->name = graph_pool_add(g, g->m, name, len);
    if (moved->name == UINT32_MAX)
        return 2;
    moved->name_len = (uint8_t)len;
    moved->parent = dst;
    int status = write_model(g, s);
    if (status)
        return status;
    return graph_conflicts_clear(g, s, from, NULL, 0, CLEAR_SUBTREE) ? 0 : 2;
}

/* A move: the session's tree read and resolved, every definition
 * rendered in its full form with the references to from named to, the
 * definition itself named so, into another namespace at its end. */
static int move(struct graph* g, const char* session, const char* from, const char* to) {
    static struct fmt_rename r[1 + VARIANTS_MAX];
    static char              full[VARIANTS_MAX][2 * PATH_BYTES];
    struct session           s;
    char                     from_ns[PATH_BYTES];
    char                     to_ns[PATH_BYTES];
    const char*              from_name = NULL;
    const char*              to_name = NULL;
    if (!graph_session_named(g, session, &s)) {
        return 2;
    }
    int status = graph_tree_read(g, s.root, 1);
    if (status != 0) {
        return status;
    }
    if (!split_name(g, from, from_ns, &from_name) || !split_name(g, to, to_ns, &to_name)) {
        return 2;
    }
    if (!*from || !*to) {
        out_put(g->err, "lang: cannot move from or to the root namespace\n");
        return 2;
    }
    if (!graph_full_word((const uint8_t*)to, (uint32_t)strlen(to))) {
        out_printf(g->err, "lang: invalid destination name %s\n", to);
        return 2;
    }
    uint32_t subtree = ns_full(&g->u, from);
    if (subtree && !g->u.nss[subtree].is_binary)
        return move_namespace(g, &s, subtree, from, to, to_ns, to_name);
    uint32_t d = names_full(g->ck, from);
    if (d == 0 || g->ck->defs[d].kind == D_VARIANT) {
        out_put3(g->err, "lang: no definition or namespace is named ", from, "\n");
        return 2;
    }
    struct unit* u = &g->u;
    uint32_t     count = 0;
    uint32_t     ns = g->ck->defs[d].ns;
    r[count++] = (struct fmt_rename){ ns, from_name, to };
    const struct node* body = &u->nodes[u->nodes[g->ck->defs[d].node].a];
    if (u->nodes[g->ck->defs[d].node].kind == N_TYPE && body->kind == N_ENUM
        && strcmp(from_ns, to_ns) != 0)
    {
        /* its constructors are names of its namespace, and move with it */
        for (uint32_t v = body->a; v != 0 && count <= VARIANTS_MAX; v = u->nodes[v].next) {
            const struct tok* t = &u->toks[u->nodes[v].tok];
            snprintf(
                full[count - 1],
                sizeof full[0],
                "%s%s%.*s",
                to_ns,
                to_ns[0] != 0 ? "." : "",
                (int)t->len,
                u->src + t->off);
            r[count] = (struct fmt_rename){
                ns, full[count - 1] + strlen(full[count - 1]) - t->len, full[count - 1]
            };
            count++;
        }
    }
    u->renames = r;
    u->rename_count = count;
    u->rename_node = g->ck->defs[d].node;
    u->rename_name = to_name;
    if (!model_from_unit(g, g->m, FMT_STORED)) {
        return 2;
    }
    uint32_t prev = 0;
    uint32_t e = model_find(g->m, ns, from_name, (uint32_t)strlen(from_name), &prev);
    uint32_t dst = model_ns_path(g, to_ns, 1);
    if (e == 0 || dst == 0) {
        return 2;
    }
    struct graph_entry* me = &g->m->e[e];
    me->name = graph_pool_add(g, g->m, to_name, (uint32_t)strlen(to_name));
    me->name_len = (uint8_t)strlen(to_name);
    if (me->name == UINT32_MAX) {
        return 2;
    }
    if (dst != ns) {
        model_unlink(g->m, ns, e);
        graph_model_append(g->m, dst, e);
    }
    if ((status = write_model(g, &s)) != 0) {
        return status;
    }
    struct name_ref one = { (const uint8_t*)from_name, (uint32_t)strlen(from_name) };
    return graph_conflicts_clear(g, &s, from_ns, &one, 1, CLEAR_NAMES) ? 0 : 2;
}

int graph_move(struct graph* g, const char* session, const char* from, const char* to) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, move(g, session, from, to));
}

static int import(
    struct graph* g, const char* session, const uint8_t* base, graph_loader load, void* arg) {
    struct session s;
    if (!graph_session_named(g, session, &s)) {
        return 2;
    }
    int base_changed =
        base != NULL && memcmp(s.base, graph_zero_hash, 32) != 0 && memcmp(base, s.base, 32) != 0;
    if (base_changed) {
        /* a directory exported from another commit: an unedited session
         * moves to it, so that its next commit is the merge */
        struct commit was;
        struct commit to;
        if (!graph_commit_get(g, g->r0, s.base, &was) || !graph_commit_get(g, g->r0, base, &to)) {
            return 2;
        }
        int private_dirty = g->private_edits ? g->private_edits(g, &s, NULL) : 0;
        if (private_dirty < 0)
            return 2;
        if (private_dirty || memcmp(s.other, graph_zero_hash, 32) != 0
            || memcmp(was.root, s.root, 32) != 0)
        {
            char a[65];
            char b[65];
            graph_hex(base, a);
            graph_hex(s.base, b);
            out_printf(
                g->err,
                "lang: the directory is of %s and the session of %s, which has edits: commit "
                "or abort it first\n",
                a,
                b);
            return 2;
        }
        /* The new base and root are one session update after the import succeeds. */
        memcpy(s.base, base, 32);
    }
    run_unit(&g->u, g->unit_mem, 1, g->err);
    tree_begin(&g->u);
    if (!load(&g->u, arg)) {
        return 2;
    }
    if (parse(&g->u) != 0 || check_begin(g->ck, &g->u) != 0) {
        return 1;
    }
    if (!graph_source_resolve(g)) {
        return g->ck->errors ? 1 : 2;
    }
    if (!bind_assets(g, &s, NULL))
        return 2;
    /* The staged editor publication clears import conflicts alongside its receipt. */
    if (g->stage_assets)
        return graph_session_store(g, &s, base_changed);
    int status = graph_session_store(g, &s, base_changed);
    if (status != 0) {
        return status;
    }
    return graph_conflicts_clear(g, &s, "", NULL, 0, CLEAR_ALL) ? 0 : 2;
}

int graph_import(
    struct graph* g, const char* session, const uint8_t* base, graph_loader load, void* arg) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, import(g, session, base, load, arg));
}

/* ---- commit -------------------------------------------------------------------- */

static int commit(
    struct graph*  g,
    const char*    session,
    const char*    message,
    const char*    author,
    const uint8_t* expected_root) {
    struct session s;
    struct commit  base;
    uint8_t        head[32];
    uint8_t        hash[32];
    size_t         message_len = strlen(message);
    size_t         author_len = strlen(author);
    if (message_len > GRAPH_MESSAGE_MAX || author_len > GRAPH_AUTHOR_MAX) {
        out_printf(
            g->err,
            "lang: a message is at most %u bytes and an author %u\n",
            GRAPH_MESSAGE_MAX,
            GRAPH_AUTHOR_MAX);
        return 2;
    }
    if (!graph_session_named(g, session, &s)) {
        return 2;
    }
    if (expected_root != NULL && memcmp(s.root, expected_root, 32) != 0) {
        out_printf(
            g->err, "lang: the session %s changed after import; retry the import\n", session);
        return 2;
    }
    int      has_base = memcmp(s.base, graph_zero_hash, 32) != 0;
    int      merging = memcmp(s.other, graph_zero_hash, 32) != 0;
    uint32_t conflicts = 0;
    uint8_t  parents[64];
    int      r = graph_ref_get(g, g->r0, s.ref, head);
    if (r < 0 || !graph_conflicts_count(g, s.name, &conflicts)) {
        return 2;
    }
    if (conflicts != 0) {
        out_printf(
            g->err,
            "lang: the session %s holds %u conflicts: a write that names each clears it\n",
            s.name,
            conflicts);
        return 2;
    }
    if (r == 0) {
        memset(head, 0, 32);
    }
    int moved = memcmp(head, s.base, 32) != 0;
    int private_dirty = g->private_edits ? g->private_edits(g, &s, NULL) : 0;
    if (private_dirty < 0)
        return 2;
    struct commit latest;
    if (moved && has_base && private_dirty
        && (!graph_commit_get(g, g->r0, head, &latest) || g->private_edits(g, &s, latest.root) < 0))
        return 2;
    /* a merge session's root may be its base's: it kept that side whole */
    if (has_base && !merging) {
        if (!graph_commit_get(g, g->r0, s.base, &base)) {
            return 2;
        }
        if (memcmp(base.root, s.root, 32) == 0) {
            /* A different FileRef can bind the same bytes. Checkpoint the
             * session's private changes without inventing a public commit. */
            if (private_dirty && g->save_assets) {
                if (moved) {
                    memcpy(s.base, head, 32);
                    memcpy(s.root, latest.root, 32);
                }
                if (!graph_session_put(g, &s))
                    return 2;
                graph_print_hash(g, s.base);
                return 0;
            }
            out_put(g->err, "lang: nothing to commit: the session's root is its base's\n");
            return 2;
        }
    }
    memcpy(parents, s.base, 32);
    memcpy(parents + 32 * has_base, s.other, 32);
    /* the ref moved on from the session's base: the commit is written
     * beside it and merged into it, the session its merge session if the
     * merge is not clean, and the merge folds the apps of what it moves
     * the ref to; otherwise the check folds them, for the ref's index */
    int status = graph_tree_for_commit(g, s.root);
    if (status != 0) {
        return status;
    }
    if ((status = run_tree(g->ck, g->passes, NULL, moved ? NULL : g->apps)) != 0) {
        return status;
    }
    int64_t w = kvt_begin_write(&g->t, 0, g->now_ms);
    if (w < 0) {
        out_printf(g->err, "lang: the store has no writer (%lld)\n", (long long)w);
        return 2;
    }
    uint32_t count = (uint32_t)has_base + (uint32_t)merging;
    if (!graph_commit_put(g, s.root, parents, count, g->t.w.clock, author, message, hash)
        || (!moved && !graph_ref_move(g, w, s.ref, hash)) || kvt_commit(&g->t, w) < 0)
    {
        kvt_abort(&g->t, w);
        out_put(g->err, "lang: the store refused the commit\n");
        return 2;
    }
    g->changed = 1;
    if (moved) {
        /* the readers again, which see the commit */
        graph_end(g, 0);
        if (!graph_begin(g)) {
            return 2;
        }
        return graph_merge_into(g, s.ref, head, hash, 1, &s, 0);
    }
    if (!graph_index_put(g, s.ref, hash, g->apps)) {
        return 2;
    }
    memcpy(s.base, hash, 32);
    memset(s.other, 0, 32);
    if (!graph_session_put(g, &s)) {
        return 2;
    }
    graph_print_hash(g, hash);
    return 0;
}

/* ---- merge ----------------------------------------------------------------------- */

int graph_merge(struct graph* g, const char* ref, const char* where, const char* session) {
    struct where   w;
    struct session s;
    uint8_t        head[32];
    uint8_t        hash[32];
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    if (!graph_handle_word(ref) || strlen(ref) > GRAPH_REF_MAX || graph_unhex(ref, hash)) {
        out_put3(g->err, "lang: ", ref, " is no ref's name\n");
        return graph_end(g, 2);
    }
    /* a ref is never named as a session is, which every read would find
     * first (open holds a new session's name to the same) */
    int named = graph_session_get(g, ref, &s);
    if (named != 0) {
        if (named > 0) {
            out_printf(g->err, "lang: %s is a session's name, and no ref's\n", ref);
        }
        return graph_end(g, 2);
    }
    if (!graph_where_get(g, where, &w)) {
        return graph_end(g, 2);
    }
    if (w.kind == W_SESSION) {
        out_printf(
            g->err, "lang: %s is a session, whose work has no commit: commit it first\n", where);
        return graph_end(g, 2);
    }
    int r = graph_ref_get(g, g->r0, ref, head);
    if (r < 0) {
        return graph_end(g, 2);
    }
    if (r == 0) {
        memset(head, 0, 32);
    }
    memset(&s, 0, sizeof s);
    if (session != NULL) {
        if (!graph_session_free(g, ref, session)) {
            return graph_end(g, 2);
        }
        snprintf(s.name, sizeof s.name, "%s", session);
        snprintf(s.ref, sizeof s.ref, "%s", ref);
    }
    return graph_end(
        g, graph_merge_into(g, ref, head, w.commit, 0, session != NULL ? &s : NULL, 1));
}

int graph_commit_if_root(
    struct graph*  g,
    const char*    session,
    const char*    message,
    const char*    author,
    const uint8_t* expected_root) {
    if (!graph_begin(g)) {
        return graph_end(g, 2);
    }
    return graph_end(g, commit(g, session, message, author, expected_root));
}

int graph_commit(struct graph* g, const char* session, const char* message, const char* author) {
    return graph_commit_if_root(g, session, message, author, NULL);
}

/* ---- reading ------------------------------------------------------------------- */

/* The tree at where read: 0, or the status said. */
static int where_tree(struct graph* g, const char* where, int resolve, struct where* w) {
    if (!graph_where_get(g, where, w)) {
        return 2;
    }
    return graph_tree_read(g, w->root, resolve);
}

/* The readers of show, find, list and hash, and the tree at where read:
 * resolved for show, find and list, and unresolved for hash, whose check
 * starts with its own reachable definitions. The tree the operation before
 * read is kept when it read the same root: show, find and list take the
 * unit and the checker it left resolved; else the unit and the checker are
 * made again from the model it left, and resolved as graph_read_loaded
 * resolves them, without the source references its checks record. The
 * stored tree's checks passed in that read and are not run again. A where
 * that has moved to another root is read again. A tree read with
 * diagnostics is not kept, so that each read says them. 0, or the status
 * said. */
static int read_begin(struct graph* g, const char* where, int resolve) {
    struct where w;
    if (!readers_begin(g) || !graph_where_get(g, where, &w)) {
        return 2;
    }
    bool kept = g->read_kept && memcmp(g->read_root, w.root, 32) == 0;
    if (kept && resolve && g->read_resolved) {
        g->u.err = g->err; /* the unit keeps the sink it was read with */
        return 0;
    }
    g->read_kept = false;
    int status = 0;
    if (!kept) {
        status = graph_tree_read(g, w.root, resolve);
    } else if (!stored_unit(g)) {
        status = 2;
    } else if (resolve) {
        resolve_all(g->ck, NULL, NULL);
    }
    if (status == 0 && g->ck->errors == 0) {
        memcpy(g->read_root, w.root, 32);
        g->read_kept = true;
        g->read_resolved = resolve;
    }
    return status;
}

static int write_out(struct graph* g) {
    if (g->u.out_overflow) {
        out_printf(g->err, "lang: the rendering does not fit %u bytes\n", OUT_MAX);
        return 2;
    }
    out_bytes(g->out, g->u.out, g->u.out_len);
    return 0;
}

int graph_show(struct graph* g, const char* where, const char* name, uint32_t columns) {
    int status = read_begin(g, where, 1);
    if (status == 0) {
        status = read_show(g->ck, name, columns);
    }
    return graph_end(g, status != 0 ? status : write_out(g));
}

int graph_find(struct graph* g, const char* where, const char* name) {
    int status = read_begin(g, where, 1);
    if (status == 0) {
        status = read_find(g->ck, name);
    }
    return graph_end(g, status != 0 ? status : write_out(g));
}

int graph_list(struct graph* g, const char* where, const char* path) {
    static uint8_t hashes[NS_ENTRIES_MAX][32];
    int            status = read_begin(g, where, 1);
    if (status != 0) {
        return graph_end(g, status);
    }
    struct unit* u = &g->u;
    uint32_t     n = model_ns_path(g, path != NULL ? path : "", 0);
    if (n == 0) {
        return graph_end(g, 2);
    }
    /* the model's namespace is the unit's of the same file, or of none */
    uint32_t un = NS_ROOT;
    if (n != 1) {
        un = 0;
        for (uint32_t i = NS_ROOT + 1; i < u->ns_count; i++) {
            char name[PATH_BYTES];
            if (strcmp(ns_str(u, i, name, sizeof name), path) == 0) {
                un = i;
            }
        }
    }
    uint32_t count = 0;
    for (uint32_t i = g->m->ns[n].first; i != 0; i = g->m->e[i].next) {
        const struct graph_entry* e = &g->m->e[i];
        if (e->kind == GE_DEF) {
            memcpy(hashes[count++], e->source, 32);
        }
    }
    fmt_list(u, un, &hashes[0][0]);
    return graph_end(g, write_out(g));
}

int graph_check(struct graph* g, const char* where) {
    struct where w;
    int          status = graph_begin(g) ? where_tree(g, where, 0, &w) : 2;
    if (status == 0) {
        status = run_tree(g->ck, g->passes, g->out, NULL);
    }
    return graph_end(g, status);
}

int graph_hash(struct graph* g, const char* where, const char* name) {
    int status = read_begin(g, where, 0);
    if (status == 0) {
        uint32_t leaf = ns_at(g->m, name);
        if (leaf && g->m->ns[leaf].is_binary) {
            char hash[65];
            graph_hex(g->m->ns[leaf].digest, hash);
            out_printf(g->out, "%s %s %s\n", hash, hash, name);
            return graph_end(g, 0);
        }
        char           path[PATH_BYTES];
        const char*    bare;
        uint32_t       n = split_name(g, name, path, &bare) ? ns_at(g->m, path) : 0;
        uint32_t       e = n ? model_find(g->m, n, bare, (uint32_t)strlen(bare), NULL) : 0;
        const uint8_t* stored = e ? g->m->e[e].source : NULL;
        status = run_hash(g->ck, g->passes, name, stored, g->out);
    }
    return graph_end(g, status);
}

int graph_tree(struct graph* g, const char* where, uint8_t root[32]) {
    struct where w;
    int          status = graph_begin(g) && graph_where_get(g, where, &w) ? 0 : 2;
    if (status == 0) {
        memcpy(root, w.root, 32);
        status = graph_tree_read(g, w.root, 1);
    }
    return graph_end(g, status);
}

int graph_export(
    struct graph*          g,
    const char*            where,
    enum graph_export_kind kind,
    graph_file_fn          file,
    void*                  arg,
    uint8_t                base[32],
    uint8_t                tree[32]) {
    struct where w;
    int          status = graph_begin(g) ? where_tree(g, where, 1, &w) : 2;
    if (status != 0) {
        return graph_end(g, status);
    }
    if (kind == GRAPH_EXPORT_MIRROR) {
        if (g->u.asset_count && !g->bind_asset) {
            out_put(
                g->err, "lang: export resources through the instance's source filesystem grant\n");
            return graph_end(g, 2);
        }
        if (!graph_mirror_valid(g, 1))
            return graph_end(g, 2);
    }
    if (tree)
        memcpy(tree, w.root, 32);
    memcpy(base, w.commit, 32);
    struct unit* u = &g->u;
    for (uint32_t f = 0; f < u->file_count; f++) {
        fmt_file(u, f, FMT_SHORT);
        if (u->out_overflow) {
            out_printf(
                g->err,
                "lang: the rendering of %s does not fit %u bytes\n",
                u->paths + u->files[f].path,
                OUT_MAX);
            return graph_end(g, 2);
        }
        if (file(arg, u->paths + u->files[f].path, u->out, u->out_len) != 0) {
            return graph_end(g, 2);
        }
    }
    for (uint32_t n = NS_ROOT + 1; n < u->ns_count; n++) {
        if (!u->nss[n].is_binary)
            continue;
        char path[PATH_BYTES + sizeof ".binary.g"], digest[66];
        binary_path(u, n, path);
        graph_hex(u->nss[n].digest, digest);
        digest[64] = '\n';
        if (file(arg, path, digest, 65))
            return graph_end(g, 2);
    }
    return graph_end(g, 0);
}

/* ---- log ------------------------------------------------------------------------ */

/* The clock's physical part as a date and time in UTC (lib/civil.h). */
static void clock_str(uint64_t clock, char* out, size_t max) {
    uint64_t     ms = (clock >> 16) + KVT_EPOCH_MS;
    uint64_t     in_day = ms % 86400000u;
    struct civil c = civil_from_days((int64_t)(ms / 86400000u));
    snprintf(
        out,
        max,
        "%04lld-%02u-%02uT%02u:%02u:%02uZ",
        (long long)c.year,
        c.month,
        c.day,
        (unsigned)(in_day / 3600000u),
        (unsigned)(in_day / 60000u % 60u),
        (unsigned)(in_day / 1000u % 60u));
}

int graph_log(struct graph* g, const char* where) {
    struct where w;
    if (!graph_begin(g) || !graph_where_get(g, where, &w)) {
        return graph_end(g, 2);
    }
    uint8_t at[32];
    memcpy(at, w.commit, 32);
    /* Bound: GRAPH_LOG_MAX commits, the first parent each. */
    for (uint32_t i = 0; i < GRAPH_LOG_MAX && memcmp(at, graph_zero_hash, 32) != 0; i++) {
        struct commit c;
        char          s[65];
        char          date[32];
        if (!graph_commit_get(g, g->r0, at, &c)) {
            return graph_end(g, 2);
        }
        uint32_t line = 0; /* the message's first line, to a NUL as "%.*s" wrote it */
        while (line < c.message_len && c.message[line] != '\n' && c.message[line] != 0) {
            line++;
        }
        graph_hex(at, s);
        if (c.clock == 0) {
            snprintf(date, sizeof date, "merge"); /* an automatic merge has no time */
        } else {
            clock_str(c.clock, date, sizeof date);
        }
        out_printf(
            g->out,
            "%s %s %.*s%s",
            s,
            date,
            (int)c.author_len,
            (const char*)c.author,
            c.author_len != 0 ? ": " : "");
        out_bytes(g->out, (const char*)c.message, line); /* up to GRAPH_MESSAGE_MAX bytes */
        out_char(g->out, '\n');
        if (c.parents == 0) {
            memset(at, 0, 32);
        } else {
            memcpy(at, c.parent, 32);
        }
    }
    return graph_end(g, 0);
}

/* ---- diff ----------------------------------------------------------------------- */

/* A namespace's definitions from its object: name and hash, in order. */
struct def_list {
    uint32_t       count;
    const uint8_t* name[NS_ENTRIES_MAX];
    uint8_t        len[NS_ENTRIES_MAX];
    const uint8_t* hash[NS_ENTRIES_MAX];
};

static void def_list(const struct ns_object* o, struct def_list* l) {
    struct ns_item it;
    uint32_t       off = o->entries_off;
    l->count = 0;
    for (uint32_t i = 0; i < o->entries; i++, off += it.size) {
        graph_item_at(o->b, o->len, off, 0, &it);
        if (it.tag == TAG_DEF) {
            l->name[l->count] = it.name;
            l->len[l->count] = (uint8_t)it.name_len;
            l->hash[l->count++] = it.hash;
        }
    }
}

static int def_index(const struct def_list* l, const uint8_t* name, uint32_t len) {
    for (uint32_t i = 0; i < l->count; i++) {
        if (l->len[i] == len && memcmp(l->name[i], name, len) == 0) {
            return (int)i;
        }
    }
    return -1;
}

static void diff_line(
    struct graph* g, char mark, const char* path, const uint8_t* name, uint32_t len) {
    out_printf(
        g->out, "%c %s%s%.*s\n", mark, path, path[0] != 0 ? "." : "", (int)len, (const char*)name);
}

struct diff_pair {
    uint8_t a[32]; /* zero for none */
    uint8_t b[32];
    char    path[PATH_BYTES];
};

/* Compare namespace order and comments separately from definition bindings. */
static int same_layout(const struct ns_object* a, const struct ns_object* b) {
    if (a->comment_len != b->comment_len || a->entries != b->entries
        || memcmp(a->b + NS_HEAD, b->b + NS_HEAD, a->comment_len))
    {
        return 0;
    }
    uint32_t ao = a->entries_off, bo = b->entries_off;
    for (uint32_t i = 0; i < a->entries; i++) {
        struct ns_item x, y;
        graph_item_at(a->b, a->len, ao, 0, &x);
        graph_item_at(b->b, b->len, bo, 0, &y);
        if (x.tag != y.tag || x.size != y.size
            || memcmp(a->b + ao, b->b + bo, x.size - (x.tag == TAG_DEF ? 32 : 0)))
        {
            return 0;
        }
        ao += x.size;
        bo += y.size;
    }
    return 1;
}

/* The definitions and namespaces of one pair of namespace objects that
 * differ, the pairs of children that differ pushed. */
static int diff_ns(struct graph* g, struct diff_pair* p, struct diff_pair* stack, uint32_t* top) {
    static struct def_list la;
    static struct def_list lb;
    struct ns_object       oa;
    struct ns_object       ob;
    const uint8_t*         b = NULL;
    uint32_t               len = 0;
    int                    has_a = memcmp(p->a, graph_zero_hash, 32) != 0;
    int                    has_b = memcmp(p->b, graph_zero_hash, 32) != 0;
    static const uint8_t   empty[NS_HEAD];
    if (has_a ? !graph_object_get(g, g->r0, p->a, KIND_NS, &b, &len)
                    || !graph_ns_parse(g, b, len, &oa, p->path)
              : !graph_ns_parse(g, empty, NS_HEAD, &oa, p->path))
    {
        return 0;
    }
    if (has_b ? !graph_object_get(g, g->r0, p->b, KIND_NS, &b, &len)
                    || !graph_ns_parse(g, b, len, &ob, p->path)
              : !graph_ns_parse(g, empty, NS_HEAD, &ob, p->path))
    {
        return 0;
    }
    def_list(&oa, &la);
    def_list(&ob, &lb);
    int names = 0; /* a definition differs */
    for (uint32_t i = 0; i < la.count; i++) {
        int j = def_index(&lb, la.name[i], la.len[i]);
        if (j < 0 || memcmp(la.hash[i], lb.hash[j], 32) != 0) {
            if (j >= 0) {
                struct source_member a, b;
                if (!graph_source_member(g, la.hash[i], &a)
                    || !graph_source_member(g, lb.hash[j], &b))
                {
                    return 0;
                }
                if (!memcmp(a.text, b.text, 32)) {
                    continue;
                }
            }
            diff_line(g, j < 0 ? '-' : '~', p->path, la.name[i], la.len[i]);
            names = 1;
        }
    }
    for (uint32_t j = 0; j < lb.count; j++) {
        if (def_index(&la, lb.name[j], lb.len[j]) < 0) {
            diff_line(g, '+', p->path, lb.name[j], lb.len[j]);
            names = 1;
        }
    }
    /* the comment, the free comments and the order: what is left of the
     * namespace when its definitions agree */
    if (has_a && has_b && !names && !same_layout(&oa, &ob)) {
        out_printf(g->out, "~ namespace %s\n", p->path[0] != 0 ? p->path : "(the root)");
    }
    /* the children, both lists in the order of their names */
    struct ns_item ia;
    struct ns_item ib;
    uint32_t       i = 0;
    uint32_t       j = 0;
    uint32_t       offa = oa.children_off;
    uint32_t       offb = ob.children_off;
    /* Bound: the two lists' children, one or two consumed a turn. */
    while (i < oa.children || j < ob.children) {
        int c = 0;
        if (i < oa.children) {
            graph_item_at(oa.b, oa.len, offa, 1, &ia);
        }
        if (j < ob.children) {
            graph_item_at(ob.b, ob.len, offb, 1, &ib);
        }
        if (i == oa.children) {
            c = 1;
        } else if (j == ob.children) {
            c = -1;
        } else {
            struct name_ref x = { ia.name, ia.name_len };
            struct name_ref y = { ib.name, ib.name_len };
            c = graph_name_order(&x, &y);
        }
        if (*top == 2 * NS_MAX) {
            out_put(g->err, "lang: the diff has more namespaces than it can follow\n");
            return 0;
        }
        struct diff_pair* q = &stack[*top];
        memset(q, 0, sizeof *q);
        const struct ns_item* it = c <= 0 ? &ia : &ib;
        snprintf(
            q->path,
            sizeof q->path,
            "%s%s%.*s",
            p->path,
            p->path[0] != 0 ? "." : "",
            (int)it->name_len,
            (const char*)it->name);
        if (c <= 0) {
            memcpy(q->a, ia.hash, 32);
            offa += ia.size;
            i++;
        }
        if (c >= 0) {
            memcpy(q->b, ib.hash, 32);
            offb += ib.size;
            j++;
        }
        if ((c <= 0 && ia.tag == TAG_BINARY) || (c >= 0 && ib.tag == TAG_BINARY)) {
            if (c != 0 || ia.tag != ib.tag || memcmp(q->a, q->b, 32) != 0) {
                out_printf(g->out, "%c %s\n", c < 0 ? '-' : c > 0 ? '+' : '~', q->path);
            }
            continue;
        }
        if (memcmp(q->a, q->b, 32) != 0) {
            (*top)++;
        }
    }
    return 1;
}

int graph_diff(struct graph* g, const char* a, const char* b) {
    static struct diff_pair stack[2 * NS_MAX + 1];
    struct where            wa;
    struct where            wb;
    if (!graph_begin(g) || !graph_where_get(g, a, &wa) || !graph_where_get(g, b, &wb)) {
        return graph_end(g, 2);
    }
    /* A diff compares edited texts only after checking the bindings on
     * both sides. Binary children are compared directly by the walk. */
    const uint8_t* roots[2] = { wa.root, wb.root };
    for (uint32_t i = 0; i < 2; i++) {
        if (i && !memcmp(roots[0], roots[1], 32)) {
            break;
        }
        graph_model_clear(g->m);
        if (!graph_model_load(g, 1, roots[i]) || (g->m->bound_defs && graph_read_loaded(g, 1) != 0))
        {
            return graph_end(g, 2);
        }
    }
    uint32_t top = 1;
    memset(&stack[0], 0, sizeof stack[0]);
    memcpy(stack[0].a, wa.root, 32);
    memcpy(stack[0].b, wb.root, 32);
    if (memcmp(wa.root, wb.root, 32) == 0) {
        return graph_end(g, 0);
    }
    /* Bound: a pair for each namespace that differs, and a tree holds at
     * most NS_MAX, as model_load holds it to. A namespace object is named
     * by its content and can be the child of many, so a store that is not
     * one lang wrote could make the walk's pairs grow without the trees'
     * namespaces doing so: they are counted. */
    uint32_t visited = 0;
    while (top > 0) {
        if (++visited > 2 * NS_MAX) {
            out_printf(g->err, "lang: the two trees have more than %u namespaces\n", NS_MAX);
            return graph_end(g, 2);
        }
        struct diff_pair p = stack[--top];
        if (!diff_ns(g, &p, stack, &top)) {
            return graph_end(g, 2);
        }
    }
    return graph_end(g, 0);
}
