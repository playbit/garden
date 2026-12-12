/* lang/graph.h: the source graph (docs/source.md 4 and 6; its bytes are
 * docs/store.md, "The source graph"): definitions, namespaces and commits
 * as objects named by their content in root 0 of a key-value store, a
 * tree (lib/kvt.c), with the refs beside them, and the sessions in root 1,
 * a plain map. A tree is read whole into the compiler as a unit of files
 * in memory, and every write is that tree edited and read again
 * (docs/source.md 4, "A write is an import"). Show, find, list and hash
 * take the tree an earlier one of them read when they read the same root
 * and no operation began with graph_begin since.
 *
 * The embedder gives the store, open, the work memory, the time, the two
 * sinks the graph says things through (lang/out.h) and, for a new store,
 * the hash key and the replica id; the graph reads no file system and
 * never exits the process. A directory is read and written by the
 * embedder's functions (lang/mirror.c on the Mac). Each operation says
 * what it answers on the sink out and what is wrong on the sink err, and
 * returns a status as lang's commands do: 0, 1 for a diagnostic of the
 * language, 2 for anything else; and 3 for a merge that is done and waits
 * for a person, its conflicts in a session, which the embedder keeps as it
 * keeps what 0 leaves. */
#ifndef LANG_GRAPH_H
#define LANG_GRAPH_H

#include "lang/run.h"
#include "lib/kvt.h"

/* docs/source.md 4, the limits. */
#define GRAPH_SESSIONS_MAX 16u
#define GRAPH_NAME_MAX     64u /* a session's or a ref's name */
#define GRAPH_REF_MAX      58u /* a ref's: "merge-" and it is a session's name (graph_meet) */
#define GRAPH_AUTHOR_MAX   255u
#define GRAPH_MESSAGE_MAX  65536u
#define GRAPH_LOG_MAX      65536u
#define GRAPH_OBJECT_MAX   (KVT_VALUE_MAX - 1u) /* an object's bytes after its kind byte */

/* The model a write edits: a tree's namespaces and their entries in their
 * order, the texts in one pool. The texts of a tree read from the store
 * are full forms; a text a put brings is as its author wrote it, and the
 * parser reads both. Entries for the unit's definitions and free
 * comments. SRC_MAX of short entries could be more than this, so
 * graph_model_entry_new refuses past it. */
#define GRAPH_ENTRIES_MAX (1u << 17)
/* One stored tree, the replacement text of an edit and their names. */
#define GRAPH_TEXT_MAX (3u * SRC_MAX)

enum graph_entry_kind { GE_DEF = 1, GE_FREE = 2 };

struct graph_entry {
    uint8_t  kind;
    uint8_t  name_len; /* a definition's */
    uint8_t  written;  /* new edit text may contain projection directives */
    uint32_t name;     /* offsets into the pool */
    uint32_t text;
    uint8_t  source[32]; /* identity from the stored namespace */
    uint32_t len;
    uint32_t next; /* the namespace's next entry, 0 for none */
};

struct graph_ns {
    uint8_t  is_binary, digest[32];
    uint32_t parent; /* 0 for the root, which is 1 */
    uint32_t name;   /* in the pool */
    uint8_t  name_len;
    uint8_t  gone; /* deleted */
    uint32_t comment;
    uint32_t comment_len;
    uint32_t first; /* its entries */
    uint32_t last;
    uint32_t count;
    uint32_t file; /* its file in the unit, plus one; 0 for none */
};

struct graph_model {
    struct graph_ns    ns[NS_MAX + 1]; /* 0 is none, 1 the root */
    uint32_t           ns_count;
    struct graph_entry e[GRAPH_ENTRIES_MAX];
    uint32_t           e_count;                 /* 0 is none */
    uint32_t           bound_defs, legacy_defs; /* stored identities in the loaded tree */
    char               text[GRAPH_TEXT_MAX];
    uint32_t           text_len;
};

/* Reads a tree into the unit, which tree_begin has readied: 1, or 0 when
 * it said what is wrong. */
typedef int (*graph_loader)(struct unit* u, void* arg);
/* Takes a file of an export: its path under the tree's root,
 * "tests/clicker.g", and its bytes. 0, or nonzero when it said what is
 * wrong. */
typedef int (*graph_file_fn)(void* arg, const char* path, const char* bytes, uint32_t len);

struct share_assets;
enum share_pin { SHARE_INSTALLED = 1, SHARE_PUBLISHED = 2, SHARE_ON_DEMAND = 4 };
enum share_result { SHARE_OK, SHARE_MISSING, SHARE_ERROR };
struct graph {
    void (*grow)(uintptr_t end); /* back work up to the exclusive end, or NULL */
    /* Sharing moves the blobs of a closure, or checks this instance has them
     * before a local installation (lang/share.c). */
    int (*hold_assets)(const struct share_assets*);
    int (*transfer_assets)(const struct share_assets*, enum share_pin);
    enum share_result (*verify_local_assets)(const struct share_assets*, int retain);
    struct kv*           s;   /* the embedder's, open */
    struct out*          out; /* the embedder's: what an operation answers */
    struct out*          err; /* and what is wrong, the compiler's diagnostics among it */
    struct kvt           t;
    uint64_t             now_ms;   /* the embedder's time, for a write's clock */
    int                  changed;  /* an operation committed a transaction */
    uint32_t             puts;     /* objects a write put that the store did not hold */
    uint8_t              last[32]; /* the hash the last operation printed: a root, a commit */
    int64_t              r0;       /* the operation's readers of root 0 and root 1 */
    int64_t              r1;
    struct unit          u;
    char*                unit_mem;
    struct checker*      ck;
    char*                passes;
    struct source_cache* source_cache; /* recursive members decoded during the read transaction */
    struct source_work*  source;       /* direct definition references and the component walk */
    struct graph_model*  m;            /* the tree */
    struct graph_model*  text; /* a put's or replace-all's text, in the passes; neither runs one */
    uint8_t*             def; /* a definition object being written: its kind byte, then its bytes */
    uint8_t*             obj; /* a namespace or commit object being assembled, the same */
    struct apps*         apps; /* the apps a ref's advance folds, outside the passes, or read */
    uint32_t             file_of[NS_MAX];     /* each namespace's file in the unit, plus one */
    uint8_t              ns_hash[NS_MAX][32]; /* each namespace's object, as stored */
    /* The root whose tree the model holds while read_kept, as a read of
     * the root that said nothing left it; the unit and the checker hold it
     * too, resolved, while read_resolved also: show, find and list read
     * that, and hash makes the unit and the checker again for its check,
     * in passes that may overwrite the source work. graph_begin drops it,
     * and every operation that writes them begins with it. A root names
     * its contents, so the tree is the one a read of the root would make. */
    bool     read_kept;
    bool     read_resolved;
    uint8_t  read_root[32];
    uint32_t trees_read; /* by graph_tree_read, counted for the model test */
};

/* With grow, back graph_work_start() before graph_attach. The callback
 * backs the requested prefix in place or stops the cell. Without it, supply
 * graph_work_bytes() from the start. */
size_t graph_work_start(void);
size_t graph_work_bytes(void);
/* Readies g on the store s, open and writable, with work as
 * above, aligned as malloc aligns, and the sinks out and err. The work is
 * g's alone: between operations it holds the tree show, find, list or hash
 * read. */
void graph_attach(
    struct graph* g, struct kv* s, char* work, uint64_t now_ms, struct out* out, struct out* err);
/* An empty store made the source graph's: root 1 forked from root 0, then
 * root 0 a tree of the hash key and the replica id. 0, or 2 said. */
int graph_make(struct graph* g, const uint8_t hash_key[32], uint64_t replica_id);
/* Whether the store is a graph's: 0, or 2 said. */
int graph_valid(struct graph* g);

/* The operations of docs/source.md 6. where is a session's name, a ref's
 * name or 64 hexadecimal digits of a commit. */
int graph_open(struct graph* g, const char* ref, const char* session);
int graph_resume(struct graph* g, const char* ref, const char* session);
int graph_sessions(struct graph* g);
int graph_abort(struct graph* g, const char* session);
/* A put changes the definitions of the text that exist where they stand
 * and adds the rest, deleting nothing. A replace-all makes the namespace
 * the text and, after the session's root, names the definitions it
 * deleted on a line "deleted: a, b", none when it deleted none. */
int graph_put(
    struct graph* g,
    const char*   session,
    const char*   ns,
    const char*   text,
    uint32_t      len,
    const char*   after);
int graph_replace_all(
    struct graph* g, const char* session, const char* ns, const char* text, uint32_t len);
int graph_delete(struct graph* g, const char* session, const char* name);
int graph_move(struct graph* g, const char* session, const char* from, const char* to);
int graph_place(struct graph* g, const char* session, const char* name, const char* after);
/* The session's tree becomes what load reads. base, when not NULL, is the
 * commit the tree was exported from, which must be the session's base
 * unless the session has none. */
int graph_import(
    struct graph* g, const char* session, const uint8_t* base, graph_loader load, void* arg);
int graph_commit(struct graph* g, const char* session, const char* message, const char* author);
/* Commit only if the session still holds the imported tree, when expected_root is supplied. */
int graph_commit_if_root(
    struct graph*  g,
    const char*    session,
    const char*    message,
    const char*    author,
    const uint8_t* expected_root);
/* The commit at where, a ref or a commit's digits, merged into the ref
 * (docs/source.md 5): session, when not NULL, names the merge session to
 * make if the merge is not clean. 0, 3 when it made one, or the status. */
int graph_merge(struct graph* g, const char* ref, const char* where, const char* session);
/* The refs meeting, when the replicator has filled the store with another
 * Garden's entries (docs/source.md 5): each ref another replica holds is
 * merged into this replica's ref of its name as merge does, nothing to do,
 * a fast-forward, which is how a ref this replica has not is made, or the
 * automatic commit, which both Gardens make alike; a merge that is not
 * clean makes the merge session merge-<ref> when a session is free, and is
 * left for the next meet when none is. A ref whose merge-<ref> holds a merge
 * waits for the person resolving it; a merge-<ref> that holds no merge and
 * no work, which its commit left, is dropped before the next merge. 0, 3
 * when a merge session was made, or 2 when a ref's merge failed, said: a
 * commit the store does not hold yet among them, which the next meet takes
 * again. */
int graph_meet(struct graph* g);
/* A merge session's conflicts on g->out, a line each in the order of
 * their names: the kind, "comment" for a namespace's, the full name, and
 * base, ours and theirs as 64 digits or "none". */
int graph_conflicts(struct graph* g, const char* session);
int graph_show(struct graph* g, const char* where, const char* name, uint32_t columns);
int graph_namespace(struct graph* g, const char* where, const char* path);
int graph_list(struct graph* g, const char* where, const char* ns);
int graph_find(struct graph* g, const char* where, const char* name);
int graph_check(struct graph* g, const char* where);
int graph_hash(struct graph* g, const char* where, const char* name);
int graph_log(struct graph* g, const char* where);
/* A NULL left side means the empty tree of a draft with no base commit. */
int graph_diff(struct graph* g, const char* a, const char* b);
/* The apps at the ref's head on out, a line each in the order of their
 * full names (lang/apps.c, apps_print), from the ref's app index, which a
 * scan of the head's tree writes first when it is not current
 * (docs/source.md 11; lang/index.c). */
int graph_apps(struct graph* g, const char* ref);
/* MIRROR is a tree an import can take back (lang/mirror_format.h); SOURCE
 * is any tree, for a build. */
enum graph_export_kind { GRAPH_EXPORT_MIRROR, GRAPH_EXPORT_SOURCE };
/* Every namespace's file of the tree at where through file, and in base
 * the commit it is: a commit's own hash, a session's base, zero for none. */
int graph_export(
    struct graph*          g,
    const char*            where,
    enum graph_export_kind kind,
    graph_file_fn          file,
    void*                  arg,
    uint8_t                base[32]);

/* For the model test: the root namespace's hash at where, and the tree
 * read into g->m, its entries in their order. 0, or 2 said. */
int graph_tree(struct graph* g, const char* where, uint8_t root[32]);
/* For the model test: the ref's app index as bytes, each entry of its
 * range in the order of the keys as the key's length (2 bytes), the key,
 * the value's length (4) and the value; as root 1 holds it (scan 0), or
 * as a scan of the ref's head would write it (scan 1). At most max bytes
 * at out, their count in len. 0, or 2 said. */
int graph_index_image(
    struct graph* g, const char* ref, int scan, uint8_t* out, uint32_t max, uint32_t* len);
/* For the model test: the header of the ref's app index deleted, so that
 * apps finds the index not current. 0, or 2 said. */
int graph_index_drop(struct graph* g, const char* ref);

#endif
