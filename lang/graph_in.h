/* lang/graph_in.h: what lang/graph.c gives the code of the graph beside it,
 * the merge of docs/source.md 5 among it: the keys and the layouts of
 * docs/store.md, "The source graph", the objects read and written, the
 * refs and the sessions, the model a write edits, and a write's steps.
 * lang/graph.h stays the embedder's interface. The end of this file is what the merge
 * gives lang/graph.c back.
 *
 * Every function's name has the prefix graph_, since lang is one link of
 * every C file under lang/. A function that says what is wrong says it on
 * g->err and returns 0 (or the status, where it says so), as in
 * lang/graph.c. */
#ifndef LANG_GRAPH_IN_H
#define LANG_GRAPH_IN_H

#include "lang/graph.h"

/* The first byte of a user key: an object and a ref in root 0, a session,
 * a conflict and an app index in root 1. */
#define KEY_OBJECT   0x6Fu /* o */
#define KEY_REF      0x72u /* r */
#define KEY_APPS     0x61u /* a, in root 1: a ref's app index, its header and its entries */
#define KEY_CONFLICT 0x63u /* c, in root 1: a merge session's conflict */
#define KEY_SESSION  0x73u /* s */
/* The tags of a namespace object's entries and children. */
#define TAG_DEF    0x64u /* d */
#define TAG_FREE   0x63u /* c */
#define TAG_NS     0x6Eu /* n */
#define TAG_BINARY 0x69u /* i, of its earlier name, image (docs/store.md) */

enum object_kind { KIND_DEF = 1, KIND_NS = 2, KIND_COMMIT = 3, KIND_GROUP = 4, KIND_MEMBER = 5 };

#define NS_HEAD     16u /* comment, entries, children, zero */
#define COMMIT_HEAD 56u /* root, clock, parents, author, zero, message, generation */
#define REF_KEY_MAX (1u + 8u + GRAPH_NAME_MAX)
/* A namespace's path, "tests.clicker", with room for the "/" and ".g" of
 * its file's. */
#define PATH_BYTES (NS_DEPTH_MAX * (NAME_MAX_BYTES + 1u) + 3u)

extern const uint8_t graph_zero_hash[32];

/* ---- bytes: the integers of the layouts, little-endian ---------------------- */

static inline uint32_t get32(const uint8_t* b) {
    return (uint32_t)b[0] | (uint32_t)b[1] << 8 | (uint32_t)b[2] << 16 | (uint32_t)b[3] << 24;
}

static inline uint64_t get64(const uint8_t* b) {
    return (uint64_t)get32(b) | (uint64_t)get32(b + 4) << 32;
}

static inline void put32(uint8_t* b, uint32_t v) {
    for (uint32_t i = 0; i < 4; i++) {
        b[i] = (uint8_t)(v >> (8 * i));
    }
}

static inline void put64(uint8_t* b, uint64_t v) {
    put32(b, (uint32_t)v);
    put32(b + 4, (uint32_t)(v >> 32));
}

/* A session's or a ref's name: 1 to 64 bytes of a-z, 0-9 and "-". */
int graph_handle_word(const char* s);
/* A hash as 64 lowercase hexadecimal digits. */
void graph_hex(const uint8_t h[32], char out[65]);
/* 64 lowercase hexadecimal digits and nothing else: 1 and the hash. */
int graph_unhex(const char* s, uint8_t h[32]);
/* The hash on g->out, and as g->last. */
void graph_print_hash(struct graph* g, const uint8_t h[32]);

/* ---- objects ------------------------------------------------------------------ */

/* The object hash names in the tree txn reads: its bytes after the kind
 * byte, valid while txn is open and, for the writer, until its next write.
 * Kind zero accepts any verified object. 1, or 0 with a diagnostic. */
int graph_object_get(
    struct graph*   g,
    int64_t         txn,
    const uint8_t   hash[32],
    uint8_t         kind,
    const uint8_t** bytes,
    uint32_t*       len);
/* The object kind and the len bytes at value + 1, whose kind byte value[0]
 * the caller wrote, into the store under their hash, which is set: put
 * when absent, by the writer, which is open. 1, or 0 said. */
int graph_object_put(struct graph* g, uint8_t* value, uint32_t len, uint8_t hash[32]);
/* The definition object hash names, in root 0's reader: its full form,
 * which ends its line. 1, or 0 said. */
int graph_def_get(struct graph* g, const uint8_t hash[32], const uint8_t** text, uint32_t* len);

/* A stored member view is valid for the reader's transaction. Each reference
 * is its full name, terminated by zero, then its source hash (zero in-group). */
struct source_member {
    const char*    name;
    const uint8_t* text;
    const uint8_t* edges;
    uint32_t       count;
};
int graph_group_read(const uint8_t* p, uint32_t len, uint32_t count, struct source_member* members);
int graph_model_member(
    struct graph* g, const char* full, const uint8_t hash[32], const uint8_t* text, uint32_t len);
int    graph_read_loaded(struct graph* g, int resolve);
int    graph_source_member(struct graph* g, const uint8_t hash[32], struct source_member* member);
size_t graph_source_bytes(void);
size_t graph_source_cache_bytes(void);
void   graph_source_begin(struct graph* g);
int    graph_source_resolve(struct graph* g);
enum source_format { SOURCE_TEXT_ONLY, SOURCE_BOUND };
int            graph_source_store(struct graph* g, enum source_format format, int write);
const uint8_t* graph_source_id(struct graph* g, uint32_t d);
int            graph_full_word(const uint8_t* name, uint32_t len);

/* An entry or a child of a namespace object, at off: its tag, its name or
 * text, its hash, and the bytes it takes. */
struct ns_item {
    uint8_t        tag;
    const uint8_t* name;
    uint32_t       name_len;
    const uint8_t* text; /* a free comment's lines */
    uint32_t       text_len;
    const uint8_t* hash;
    uint32_t       size;
};

/* The item at off of the len bytes at b, an entry or, with child, a child:
 * 1, or 0 when it is not one. */
int graph_item_at(const uint8_t* b, uint32_t len, uint32_t off, int child, struct ns_item* it);

struct name_ref {
    const uint8_t* s;
    uint32_t       len;
};

/* Two struct name_ref in the order of their bytes, for qsort: the order
 * of a namespace object's children. */
int graph_name_order(const void* a, const void* b);

/* A namespace object parsed: the offsets of its parts. */
struct ns_object {
    const uint8_t* b;
    uint32_t       len;
    uint32_t       comment_len; /* its lines at b + NS_HEAD */
    uint32_t       entries;
    uint32_t       children;
    uint32_t       entries_off;
    uint32_t       children_off;
};

/* The len bytes at b as a namespace object, every part checked; what names
 * it in a message. 1, or 0 said. */
int graph_ns_parse(
    struct graph* g, const uint8_t* b, uint32_t len, struct ns_object* o, const char* what);

struct commit {
    const uint8_t* root;
    uint64_t       clock;
    uint64_t       generation; /* 1 with no parent, else 1 + the largest of the parents' */
    uint32_t       parents;
    const uint8_t* parent; /* 32 bytes each, the lower first */
    const uint8_t* author;
    uint32_t       author_len;
    const uint8_t* message;
    uint32_t       message_len;
};

/* The commit object hash names in the tree txn reads, every field checked:
 * 1, or 0 said. Its pointers are graph_object_get's. */
int graph_commit_get(struct graph* g, int64_t txn, const uint8_t hash[32], struct commit* c);
/* A commit object into the store by the writer, which is open: root, the
 * count parents at parents (0 to 2 of 32 bytes, in any order, not two
 * alike), the clock, the author and the message. Its generation is 1 +
 * the largest of the parents', which the writer reads. Its hash in hash:
 * 1, or 0 said. */
int graph_commit_put(
    struct graph*  g,
    const uint8_t  root[32],
    const uint8_t* parents,
    uint32_t       count,
    uint64_t       clock,
    const char*    author,
    const char*    message,
    uint8_t        hash[32]);

/* ---- refs and sessions ------------------------------------------------------------ */

/* This Garden's replica id, which its refs' keys carry. */
uint64_t graph_replica_id(struct graph* g);
/* This Garden's ref of the name in the tree txn reads: 1 and its commit, 0
 * for none, -1 said for a value that is not a hash. */
int graph_ref_get(struct graph* g, int64_t txn, const char* name, uint8_t hash[32]);
/* This Garden's ref of the name moved to commit by the writer of root 0,
 * w, which is open: the one place a ref advances, by a commit, a
 * fast-forward or an automatic merge commit. 1, or 0 said. */
int graph_ref_move(struct graph* g, int64_t w, const char* ref, const uint8_t commit[32]);

struct session {
    char    name[GRAPH_NAME_MAX + 1];
    char    ref[GRAPH_NAME_MAX + 1];
    uint8_t base[32]; /* zero for none; a merge session's, the ref's head it merges into */
    uint8_t root[32];
    uint8_t
        other[32]; /* the commit a merge session merges in; zero for a session that is not one */
};

/* Whether a new session of the name can be opened on the ref (lang/graph.c):
 * 1, or 0 said. */
int graph_session_free(struct graph* g, const char* ref, const char* session);
/* The session of the name: 1, 0 for none, -1 said. */
int graph_session_get(struct graph* g, const char* name, struct session* s);
/* graph_session_get in its own read transaction, preserving the kept tree. */
int graph_session_snapshot(struct graph* g, const char* name, struct session* s);
/* graph_session_get, with "no session is named" said for none: 1, or 0. */
int graph_session_named(struct graph* g, const char* name, struct session* s);
/* The session's entry written, in a transaction of its own on root 1. 1,
 * or 0 said. */
int graph_session_put(struct graph* g, const struct session* s);

/* ---- where an operation reads ------------------------------------------------------- */

enum where_kind { W_SESSION, W_REF, W_COMMIT };

struct where {
    enum where_kind kind;
    uint8_t         commit[32]; /* a session's base; zero for none */
    uint8_t         root[32];
    struct session  s;
};

/* A session's name, a ref's name or 64 digits of a commit: 1, or 0 said. */
int graph_where_get(struct graph* g, const char* name, struct where* w);

/* The readers of an operation, opened by graph_begin, 1 or 0 said, and
 * closed by graph_end, which returns status. Every operation of
 * lang/graph.h is one graph_begin and one graph_end, but show, find, list
 * and hash, which open their readers without dropping the kept tree
 * (struct graph, read_kept). */
int graph_begin(struct graph* g);
int graph_end(struct graph* g, int status);

/* ---- the model ---------------------------------------------------------------------- */

/* The len bytes at s into the model's pool: their offset, or UINT32_MAX
 * said. */
uint32_t graph_pool_add(struct graph* g, struct graph_model* m, const void* s, uint32_t len);
/* The model emptied: the root alone, holding nothing. */
void graph_model_clear(struct graph_model* m);
/* A new namespace of the model under parent, holding nothing: its index,
 * or 0 said. */
uint32_t graph_model_ns_new(
    struct graph* g, struct graph_model* m, uint32_t parent, const void* name, uint32_t len);
/* A new entry, its name and text copied into the pool: its index, or 0
 * said. It is in no namespace's list yet. */
uint32_t graph_model_entry_new(
    struct graph*       g,
    struct graph_model* m,
    uint8_t             kind,
    const void*         name,
    uint32_t            name_len,
    const void*         text,
    uint32_t            len);
/* Entry e at the end of namespace n's list. */
void graph_model_append(struct graph_model* m, uint32_t n, uint32_t e);
/* The tree of the namespace object hash into namespace n of g->m, which
 * holds nothing: its comment, its entries and the namespaces under it,
 * made. n is 1 after graph_model_clear for a whole tree, or a namespace
 * graph_model_ns_new made for one subtree of a larger model. 1, or 0
 * said. */
int graph_model_load(struct graph* g, uint32_t n, const uint8_t hash[32]);

/* ---- a write's steps ------------------------------------------------------------------- */

/* The tree of root into g->m and the unit, parsed and its names entered:
 * what every operation that reads does first. With resolve, resolved for
 * the renderers. 0, or the status said. */
int graph_tree_read(struct graph* g, const uint8_t root[32], int resolve);
/* Whether the resolved canonical unit can be published or exported as one mirror. */
int graph_mirror_valid(struct graph* g);
/* A tree ready for a commit check, with its mirror limits validated. */
int graph_tree_for_commit(struct graph* g, const uint8_t root[32]);
/* After graph_tree_read, a read-only build needs just the unit, checker and
 * passes. It may overwrite the model and object buffers until graph_end. */
uint8_t* graph_emit_buffer(struct graph* g, size_t bytes);
/* g->m, edited, read as a tree: refused, with nothing changed, when its
 * text does not parse or its names are not a table, which the parser and
 * the checker said; then, with resolve, resolved for the renderers, which
 * a check that follows does not want (resolve_all resolves without
 * reporting). 0, or the status. */
int graph_edit_read(struct graph* g, int resolve);
/* The parsed and resolved unit's objects, from its definitions to its
 * root, whose hash is set. The writer is open. 1, or 0 said. */
int graph_tree_store(struct graph* g, enum source_format format, uint8_t root[32]);
int graph_session_store(struct graph* g, struct session* s, int base_changed);
int graph_merge_edit(struct graph* g, const uint8_t roots[3][32]);
/* ---- the app index: lang/index.c ----------------------------------------------------- */

/* The app index of the ref made the apps a, which the tree's check of
 * commit folded, commit being the ref's head now: in one transaction of
 * root 1, the ref's range read, the entries a does not hold deleted, those
 * new or changed put, and the header put with the count and the commit;
 * nothing else in root 1 touched. Called right after the transaction of
 * root 0 that moved the ref, so that a ref advances with its index. Sorts
 * a by key. 1, or 0 said. */
int graph_index_put(struct graph* g, const char* ref, const uint8_t commit[32], struct apps* a);

/* ---- the merge: lang/merge.c ------------------------------------------------------- */

/* The bytes of the merge's tables, which lie in the graph's passes. */
size_t graph_merge_bytes(void);

/* How the commit merged in, o, stands to the ref's head, h. */
enum merge_relation {
    MERGE_NOTHING = 1, /* o is h, or below it: nothing to do */
    MERGE_FORWARD,     /* h is below o: a fast-forward */
    MERGE_APART,       /* neither: a three-way merge from base */
};

/* The walk of docs/source.md 5 from h and o down to their nearest common
 * ancestors, in the order of generation: 1, the relation in *rel and, for
 * MERGE_APART, in base the lowest hash among the nearest common ancestors,
 * zero for none; 0 said when the walk passes GRAPH_LOG_MAX commits or
 * reads a commit whose generation is not its parents'. */
int graph_merge_base(
    struct graph* g, const uint8_t h[32], const uint8_t o[32], int* rel, uint8_t base[32]);

/* What a conflict is: its kind, and its subject. */
#define CONFLICT_BOTH    1u /* both heads changed it, differently */
#define CONFLICT_DELETED 2u /* one changed it and the other deleted it */
#define CONFLICT_REBOUND 3u /* the merged tree reads it otherwise than the text the merge took */
#define SUBJECT_DEF      1u /* a definition */
#define SUBJECT_COMMENT  2u /* a namespace's comment */
#define SUBJECT_BINARY   3u /* a binary leaf, resolved by mirror import or deletion */

/* The trees of the root namespaces roots[0], the base's (zero for the empty
 * namespace), roots[1], the head's of the lower commit hash, and roots[2],
 * the higher's, merged into g->m, read as a tree and resolved, with the
 * conflicts listed: a conflicted name holds the text of roots[ours], 1 or
 * 2. 0; or the status said, 1 for a merged tree that does not parse or
 * whose names are not a table, which no session can hold. */
int graph_merge_tree(struct graph* g, const uint8_t roots[3][32], int ours);

/* The merge of the commit o into the ref, whose head is head (zero for
 * none), with the outcomes of docs/source.md 5: nothing to do; the
 * fast-forward, once o's tree checks; the automatic commit of a clean
 * merge that checks, the ref moved to it; else the merge session s, with
 * base the head, other o, the merged root and the conflicts, which hold
 * o's side when ours_o is set and the head's otherwise. s is NULL for none,
 * which refuses a merge that is not clean; fresh for a session the merge
 * makes, which it writes only for a merge session; else a session on the
 * ref that a clean outcome moves on. Prints the commit, or the session's
 * root and its conflicts. 0, 3 for a merge session, or the status said. */
int graph_merge_into(
    struct graph*   g,
    const char*     ref,
    const uint8_t   head[32],
    const uint8_t   o[32],
    int             ours_o,
    struct session* s,
    int             fresh);

/* The session's conflict entries, all of them, deleted by the writer of
 * root 1, which is open. 1, or 0 said. */
int graph_conflicts_delete(struct graph* g, int64_t w, const char* session);
/* How many conflicts the session holds, in root 1's reader. 1, or 0 said. */
int graph_conflicts_count(struct graph* g, const char* session, uint32_t* count);

/* What a write clears of a merge session's conflicts: the definitions it
 * names, everything in a namespace (a replace-all, a namespace's delete), or
 * everything (an import). */
enum { CLEAR_NAMES = 1, CLEAR_NS, CLEAR_SUBTREE, CLEAR_ALL };

/* Whether the merge session s holds a conflict of the subject, the
 * definition or the namespace's comment, whose full name is the name in
 * namespace path, in root 1's reader. */
int graph_conflict_held(
    struct graph*         g,
    const struct session* s,
    uint8_t               subject,
    const char*           path,
    const uint8_t*        name,
    uint32_t              len);
/* The conflicts of the merge session s that a write naming them clears,
 * in one transaction of root 1: for CLEAR_NAMES the definitions of the
 * count names in namespace path, for CLEAR_NS the comment of namespace
 * path and the definitions in it, not the namespaces under it, for
 * CLEAR_SUBTREE also the descendants, and CLEAR_ALL every one.
 * A session that is not a merge session has none. 1, or 0 said. */
int graph_conflicts_clear(
    struct graph*          g,
    const struct session*  s,
    const char*            path,
    const struct name_ref* names,
    uint32_t               count,
    int                    scope);

#endif
