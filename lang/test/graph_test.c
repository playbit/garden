/* lang/test/graph_test.c: the source graph's model test (docs/source_plan.md
 * L3c), built with the host clang under ASan and UBSan and run by
 * `gmake test-host`. A model of namespaces, each a comment and a
 * list of entries in their order, definitions with their full forms and
 * free comments, is the truth; random puts, replace-alls, deletes, moves,
 * places and commits go to the graph and to the model and must agree; a
 * replace-all names the definitions it deleted as the model drops them.
 *
 * After every write the session's tree is read back and must be the
 * model, its order included. Each tree round-trips through a directory.
 * Every changed tree commits. The separate check must agree with the
 * model about missing references and cycles. All earlier commits keep
 * their trees.
 *
 * A definition is "fn <name> -> int = <k> + @<full name> () ...;", maybe
 * with a comment; a put writes a reference into its own namespace as the
 * bare name, which the graph stores in full. References only go to
 * definitions made before, so a cycle needs a move onto a name that a
 * stale reference holds. Some definitions are programs, "fn <name> = exit
 * (<k> + @<full name> () ...);", and some are historical application records,
 * constants of the root namespace's App, which each tree holds from its
 * start and which no write takes away: "const <Name> @App = @App { name =
 * ..., about = ..., main = prog @<a program> };", or with main left out,
 * the zero program. A function's references go to functions, a program's
 * to functions, an app's to a program: a reference to another kind does
 * not check.
 *
 * The second phase (L4) branches two refs from the head by merges, writes
 * on each at random, and merges them: the model's merge, the name merge
 * and the note's list merge written again from PR 134's note, is the
 * truth for the merged tree and its conflicts, and a clean merge
 * must be one commit both ways. Then the directed cases of
 * acceptance 3 and the note's worked examples. The graph's own lines and
 * its refusals, its two sinks, go to stdout and stderr, which are
 * graphtest.log in the build's directory. What the test writes it writes
 * there: the directory GARDEN_BUILD names, which make sets to its
 * target's, or _build. */
#include <inttypes.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "lang/emit.h"
#include "lang/graph_in.h"
#include "lang/mirror.h"
#include "lang/mirror_format.h"
#include "lang/run.h"
#include "lang/share.h"

#define CAPACITY  64u /* blocks of each store: 128 MiB */
#define OPS       300u
#define SEEDS     6u
#define NS_N      5u /* the namespaces the test writes into */
#define DEFS_N    512u
#define ENTRIES_N 64u /* a namespace's */
#define REFS_N    3u
#define COMMITS_N 128u
#define SERIAL    (1u << 18)

/* The test's files, each in the build's directory (paths_set). */
static char DIR[256];     /* graphtest.dir: a session's export */
static char LOG[256];     /* graphtest.log */
static char PACK[256];    /* source-pack-v2.hex: the wire fixture as written */
static char PONG[2][256]; /* pong-old.c, pong-new.c: the offline builds */

static void paths_set(void) {
    const char* build = getenv("GARDEN_BUILD");
    if (build == NULL || build[0] == 0)
        build = "_build";
    int n = snprintf(PACK, sizeof PACK, "%s/source-pack-v2.hex", build); /* the longest */
    if (n < 0 || (size_t)n >= sizeof PACK) {
        dprintf(2, "graphtest: GARDEN_BUILD is too long a path\n");
        exit(1);
    }
    snprintf(DIR, sizeof DIR, "%s/graphtest.dir", build);
    snprintf(LOG, sizeof LOG, "%s/graphtest.log", build);
    snprintf(PONG[0], sizeof PONG[0], "%s/pong-old.c", build);
    snprintf(PONG[1], sizeof PONG[1], "%s/pong-new.c", build);
}

static const char* const ns_path[NS_N] = { "", "a", "a.b", "a_b", "c" };
static const int         ns_parent[NS_N] = { -1, 0, 1, 0, 0 };

/* What a definition is: a function, a program, an app, or the App; and
 * what a new one's name begins with. */
enum { K_FN, K_PROG, K_APP, K_TYPE };
static const char* const kind_prefix[] = { "f_N", "p", "A", "" };

struct mdef {
    int      live;
    int      kind;
    int      ns;
    int      comment;
    uint32_t id;
    uint32_t k;
    uint32_t refs;
    char     name[16];
    char     ref[REFS_N][32]; /* full names, as the full form writes them after the "@" */
};

struct mentry {
    int  def; /* the definition, or -1 for a free comment */
    char text[32];
};

struct mns {
    int           present;
    char          comment[32];
    uint32_t      count;
    struct mentry e[ENTRIES_N];
};

struct model {
    struct mdef d[DEFS_N];
    uint32_t    defs;
    struct mns  ns[NS_N];
};

struct snapshot {
    uint8_t hash[32];
    char*   serial;
};

static struct kv       kv_a;
static struct kv       kv_b;
static struct graph    ga;
static struct graph    gb;
static uint8_t*        buf_a;
static uint8_t*        buf_b;
static char*           work_a; /* ga's work memory, and gb's: each its own (graph_attach) */
static char*           work_b;
static char*           build_passes; /* for a build: the graph's have no room for the emitter */
static struct model    m;
static struct model    base; /* the model at the session's base */
static struct snapshot commits[COMMITS_N];
static uint32_t        commit_count;
static uint64_t        rng;
static uint64_t        seed_now;
static uint32_t        op_now;
static uint32_t        heading;
static uint64_t        now_ms = 1000000;
static int             err_fd;  /* the real stderr */
static struct out      log_out; /* the graph's sinks: stdout and stderr */
static struct out      log_err;
static char            text[8192];
static char            serial_a[SERIAL];
static char            serial_b[SERIAL];
static uint32_t        saved, broken, unchanged;
static uint32_t        kept_n, kept_moved;
static uint32_t        writes;        /* writes read back, exported and imported */
static const char*     sess = "work"; /* the session the writes go to */
static uint32_t        name_next;     /* a new definition's name: f and this, never used before */

int64_t kv_host_grow(struct kv* s) {
    (void)s;
    return 0;
}

_Noreturn void kv_host_fail(const char* what) {
    dprintf(
        err_fd, "graphtest: kv_host_fail: %s (seed %" PRIu64 ", op %u)\n", what, seed_now, op_now);
    abort();
}

/* A sink of the graph's on a stream. */
static void log_write(void* arg, const char* bytes, uint32_t len) {
    fwrite(bytes, 1, len, (FILE*)arg);
}

static void need(int ok, const char* fmt, ...) {
    if (ok) {
        return;
    }
    va_list ap;
    va_start(ap, fmt);
    dprintf(err_fd, "graphtest: FAILED: ");
    vdprintf(err_fd, fmt, ap);
    dprintf(
        err_fd, " (seed %" PRIu64 ", op %u; the graph's lines are in %s)\n", seed_now, op_now, LOG);
    va_end(ap);
    exit(1);
}

static uint64_t rnd(void) {
    rng ^= rng << 13;
    rng ^= rng >> 7;
    rng ^= rng << 17;
    return rng;
}

static uint32_t below(uint32_t n) {
    return n == 0 ? 0 : (uint32_t)(rnd() % n);
}

/* ---- the model ---------------------------------------------------------------- */

static void full_name(const struct mdef* d, char* out, size_t max) {
    snprintf(out, max, "%s%s%s", ns_path[d->ns], d->ns != 0 ? "." : "", d->name);
}

/* Reference i of d as written: in full, or into its own namespace as the
 * bare name, as a person writes it. */
static int ref_text(const struct mdef* d, uint32_t i, int short_form, char* out, size_t max) {
    const char* r = d->ref[i];
    const char* dot = strrchr(r, '.');
    size_t      len = dot != NULL ? (size_t)(dot - r) : 0;
    int own = short_form && strlen(ns_path[d->ns]) == len && memcmp(ns_path[d->ns], r, len) == 0;
    return snprintf(out, max, own ? "%s" : "@%s", own ? (dot != NULL ? dot + 1 : r) : r);
}

/* The definition's text: in full, or with a reference into its own
 * namespace as the bare name, as a person writes it. */
static int def_text(const struct mdef* d, int short_form, char* out, size_t max) {
    int n = snprintf(out, max, "%s", d->comment ? "-- note\n" : "");
    if (d->kind == K_TYPE) {
        return n
             + snprintf(
                   out + n,
                   max - (size_t)n,
                   "type %s = rec name buffer 64 byte, about buffer 256 byte, main prog0\n",
                   d->name);
    }
    if (d->kind == K_APP) {
        n += snprintf(
            out + n,
            max - (size_t)n,
            "const %s @App = @App { name = \"app %u\", about = \"about %u\"",
            d->name,
            d->k,
            d->k * 7);
        if (d->refs > 0) {
            n += snprintf(out + n, max - (size_t)n, ", main = prog ");
            n += ref_text(d, 0, short_form, out + n, max - (size_t)n);
        }
        return n + snprintf(out + n, max - (size_t)n, " }\n");
    }
    if (d->kind == K_PROG) {
        n += snprintf(
            out + n, max - (size_t)n, "fn %s = exit %s%u", d->name, d->refs ? "(" : "", d->k);
    } else {
        n += snprintf(out + n, max - (size_t)n, "fn %s -> int = %u", d->name, d->k);
    }
    for (uint32_t i = 0; i < d->refs; i++) {
        n += snprintf(out + n, max - (size_t)n, " + ");
        n += ref_text(d, i, short_form, out + n, max - (size_t)n);
        n += snprintf(out + n, max - (size_t)n, " ()");
    }
    n += snprintf(out + n, max - (size_t)n, "%s\n", d->kind == K_PROG && d->refs ? ")" : "");
    return n;
}

/* The kind a definition of the kind refers to: a function's and a
 * program's references call functions, an app's names a program. */
static int ref_kind(int kind) {
    return kind == K_APP ? K_PROG : K_FN;
}

static int def_find(const struct model* x, const char* full) {
    char name[64];
    for (uint32_t i = 0; i < x->defs; i++) {
        if (x->d[i].live) {
            full_name(&x->d[i], name, sizeof name);
            if (strcmp(name, full) == 0) {
                return (int)i;
            }
        }
    }
    return -1;
}

static int has_child(const struct model* x, int n) {
    for (uint32_t c = 1; c < NS_N; c++) {
        if (ns_parent[c] == n && x->ns[c].present) {
            return 1;
        }
    }
    return 0;
}

/* The namespace present, and the ones above it. */
static void make_ns(struct model* x, int n) {
    for (int k = n; k > 0; k = ns_parent[k]) {
        x->ns[k].present = 1;
    }
}

/* The model as text, its namespaces in the order of ns_path, which is the
 * order of their names. */
static void serial_model(const struct model* x, char* out) {
    int n = 0;
    for (uint32_t i = 0; i < NS_N; i++) {
        const struct mns* ns = &x->ns[i];
        if (!ns->present) {
            continue;
        }
        n += snprintf(out + n, SERIAL - (size_t)n, "N %s\nC %s", ns_path[i], ns->comment);
        for (uint32_t e = 0; e < ns->count; e++) {
            if (ns->e[e].def < 0) {
                n += snprintf(out + n, SERIAL - (size_t)n, "F %s", ns->e[e].text);
            } else {
                const struct mdef* d = &x->d[ns->e[e].def];
                n += snprintf(out + n, SERIAL - (size_t)n, "D %s\n", d->name);
                n += def_text(d, 0, out + n, SERIAL - (size_t)n);
            }
        }
    }
}

/* The graph's model, g->m, as the same text. */
static void serial_graph(const struct graph_model* gm, char* out) {
    int n = 0;
    for (uint32_t i = 0; i < NS_N; i++) {
        uint32_t found = 0;
        /* the namespace of the path, found by its words */
        for (uint32_t k = 1; k < gm->ns_count && found == 0; k++) {
            char     path[64];
            uint32_t chain[8];
            uint32_t depth = 0;
            for (uint32_t x = k; x > 1 && depth < 8; x = gm->ns[x].parent) {
                chain[depth++] = x;
            }
            int len = 0;
            path[0] = 0;
            for (uint32_t j = depth; j > 0; j--) {
                const struct graph_ns* ns = &gm->ns[chain[j - 1]];
                len += snprintf(
                    path + len,
                    sizeof path - (size_t)len,
                    "%s%.*s",
                    len ? "." : "",
                    ns->name_len,
                    gm->text + ns->name);
            }
            if (strcmp(path, ns_path[i]) == 0) {
                found = k;
            }
        }
        if (found == 0) {
            continue;
        }
        const struct graph_ns* ns = &gm->ns[found];
        n += snprintf(
            out + n,
            SERIAL - (size_t)n,
            "N %s\nC %.*s",
            ns_path[i],
            (int)ns->comment_len,
            gm->text + ns->comment);
        for (uint32_t e = ns->first; e != 0; e = gm->e[e].next) {
            const struct graph_entry* x = &gm->e[e];
            if (x->kind == GE_FREE) {
                n += snprintf(
                    out + n, SERIAL - (size_t)n, "F %.*s", (int)x->len, gm->text + x->text);
            } else {
                n += snprintf(
                    out + n,
                    SERIAL - (size_t)n,
                    "D %.*s\n%.*s",
                    x->name_len,
                    gm->text + x->name,
                    (int)x->len,
                    gm->text + x->text);
            }
        }
    }
    uint32_t count = 0;
    for (uint32_t k = 1; k < gm->ns_count; k++) {
        count += !gm->ns[k].gone;
    }
    n += snprintf(out + n, SERIAL - (size_t)n, "namespaces %u\n", count);
}

static void serial_count(const struct model* x, char* out) {
    uint32_t count = 0;
    for (uint32_t i = 0; i < NS_N; i++) {
        count += x->ns[i].present;
    }
    serial_model(x, out);
    size_t n = strlen(out);
    snprintf(out + n, SERIAL - n, "namespaces %u\n", count);
}

/* Whether the model's tree checks: every reference to a definition that
 * is there and of the kind it refers to, and no cycle of calls among
 * them. */
static int model_checks(const struct model* x) {
    static int to[DEFS_N][REFS_N];
    static int state[DEFS_N];
    for (uint32_t i = 0; i < x->defs; i++) {
        state[i] = 0;
        for (uint32_t r = 0; x->d[i].live && r < x->d[i].refs; r++) {
            to[i][r] = def_find(x, x->d[i].ref[r]);
            if (to[i][r] < 0 || x->d[to[i][r]].kind != ref_kind(x->d[i].kind)) {
                return 0;
            }
        }
    }
    /* A cycle: a definition reaches itself. Bound: at most DEFS_N steps a walk. */
    for (uint32_t i = 0; i < x->defs; i++) {
        if (!x->d[i].live) {
            continue;
        }
        static int stack[DEFS_N * REFS_N + 1];
        static int seen[DEFS_N];
        memset(seen, 0, sizeof seen);
        uint32_t top = 0;
        for (uint32_t r = 0; r < x->d[i].refs; r++) {
            stack[top++] = to[i][r];
        }
        while (top > 0) {
            int v = stack[--top];
            if (v == (int)i) {
                return 0;
            }
            if (seen[v]) {
                continue;
            }
            seen[v] = 1;
            for (uint32_t r = 0; r < x->d[v].refs; r++) {
                stack[top++] = to[v][r];
            }
        }
    }
    return 1;
}

/* ---- the graph ---------------------------------------------------------------- */

/* The graph's own work memory, which holds the tree its show, find and
 * list read between its operations. */
static char* work_of(const struct graph* g) {
    return g == &ga ? work_a : work_b;
}

static void store_new(struct kv* s, uint8_t* buf, struct graph* g, uint64_t replica) {
    uint8_t key[32];
    memset(buf, 0, (size_t)(s->blocks > 0 ? s->blocks : CAPACITY) * KV_BLOCK_SIZE);
    need(kv_open(s, buf, 1, CAPACITY, 1, 0) == 0, "a store opens");
    for (uint32_t i = 0; i < 32; i++) {
        key[i] = (uint8_t)rnd();
    }
    graph_attach(g, s, work_of(g), now_ms, &log_out, &log_err);
    need(graph_make(g, key, replica) == 0, "a store is made a graph's");
    need(graph_valid(g) == 0, "a new graph is valid");
}

/* The session's tree read back: the model, and the export imported into
 * an empty store for the same root. */
static void verify(void) {
    uint8_t root_a[32];
    uint8_t root_b[32];
    need(graph_tree(&ga, sess, root_a) == 0, "the session's tree reads back");
    serial_graph(ga.m, serial_a);
    serial_count(&m, serial_b);
    need(
        strcmp(serial_a, serial_b) == 0,
        "the tree is the model's:\n%s--- the model's:\n%s",
        serial_a,
        serial_b);
    need(mirror_export(&ga, sess, DIR, GRAPH_EXPORT_MIRROR) == 0, "the session exports");
    store_new(&kv_b, buf_b, &gb, 2);
    need(graph_open(&gb, "main", "t") == 0, "an empty store's session opens");
    need(mirror_import(&gb, "t", DIR) == 0, "the export imports");
    need(graph_tree(&gb, "t", root_b) == 0, "the import reads back");
    need(memcmp(root_a, root_b, 32) == 0, "the export imported is the same root");
}

/* Every commit so far read back, each its model's copy. */
static void verify_commits(void) {
    for (uint32_t i = 0; i < commit_count; i++) {
        char    where[65];
        uint8_t root[32];
        for (uint32_t k = 0; k < 32; k++) {
            snprintf(where + 2 * k, 3, "%02x", commits[i].hash[k]);
        }
        need(graph_tree(&ga, where, root) == 0, "commit %u reads back", i);
        serial_graph(ga.m, serial_a);
        need(strcmp(serial_a, commits[i].serial) == 0, "commit %u is its model's copy", i);
    }
}

static void root_now(uint8_t root[32]) {
    need(graph_tree(&ga, sess, root) == 0, "the session's tree reads back");
}

struct into {
    char*    at;
    uint32_t len;
};

/* A sink into a buffer of SERIAL bytes, kept NUL-terminated. */
static void into_write(void* arg, const char* bytes, uint32_t len) {
    struct into* i = arg;
    need(len < SERIAL - i->len, "the lines fit %u bytes", SERIAL);
    memcpy(i->at + i->len, bytes, len);
    i->len += len;
    i->at[i->len] = 0;
}

/* ---- the operations ------------------------------------------------------------ */

/* New references for d, to live definitions of the kind it refers to
 * among the first limit: up to REFS_N calls, or an app's one program or
 * none. */
static void refs_pick(struct mdef* d, uint32_t limit) {
    uint32_t most = d->kind == K_APP ? 1 : d->kind == K_TYPE ? 0 : REFS_N;
    d->refs = 0;
    for (uint32_t t = 0; t < 4 && d->refs < most && limit > 0; t++) {
        uint32_t j = below(limit);
        if (m.d[j].live && m.d[j].kind == ref_kind(d->kind) && (d->kind == K_APP || below(2) == 0))
        {
            full_name(&m.d[j], d->ref[d->refs++], sizeof d->ref[0]);
        }
    }
}

/* A new definition in namespace n, its references to live definitions
 * made before it: a function, a program now and then, an app. */
static int def_new(int n) {
    need(m.defs < DEFS_N, "the model has room");
    struct mdef* d = &m.d[m.defs];
    memset(d, 0, sizeof *d);
    d->live = 1;
    d->ns = n;
    d->id = m.defs;
    d->k = below(100);
    d->comment = below(3) == 0;
    uint32_t r = below(10);
    d->kind = r < 2 ? K_PROG : r < 4 ? K_APP : K_FN;
    snprintf(d->name, sizeof d->name, "%s%u", kind_prefix[d->kind], name_next++);
    refs_pick(d, m.defs);
    return (int)m.defs++;
}

/* A new body for an existing definition: other constants and references. */
static void def_redo(struct mdef* d) {
    d->k = below(100);
    d->comment = below(3) == 0;
    refs_pick(d, d->id);
}

static int entry_of(const struct mns* ns, int def) {
    for (uint32_t i = 0; i < ns->count; i++) {
        if (ns->e[i].def == def) {
            return (int)i;
        }
    }
    return -1;
}

static void entry_insert(struct mns* ns, uint32_t at, struct mentry e) {
    need(ns->count < ENTRIES_N, "a namespace has room");
    memmove(&ns->e[at + 1], &ns->e[at], (ns->count - at) * sizeof ns->e[0]);
    ns->e[at] = e;
    ns->count++;
}

static void entry_remove(struct mns* ns, uint32_t at) {
    memmove(&ns->e[at], &ns->e[at + 1], (ns->count - at - 1) * sizeof ns->e[0]);
    ns->count--;
}

static void expect(int status, int want, const char* what) {
    need(status == want, "%s: status %d, expected %d", what, status, want);
}

/* The App, the type of the apps, in the root namespace: put once, at a
 * run's start, and never deleted, moved or put again. */
static void app_type(void) {
    need(m.defs < DEFS_N, "the model has room");
    struct mdef* d = &m.d[m.defs];
    memset(d, 0, sizeof *d);
    d->live = 1;
    d->kind = K_TYPE;
    d->id = m.defs;
    snprintf(d->name, sizeof d->name, "App");
    int len = def_text(d, 1, text, sizeof text);
    entry_insert(&m.ns[0], m.ns[0].count, (struct mentry){ (int)m.defs++, "" });
    expect(graph_put(&ga, sess, "", text, (uint32_t)len, NULL), 0, "the App");
}

static void op_put(void) {
    int         n = (int)below(NS_N);
    struct mns* ns = &m.ns[n];
    int         after = -1; /* the entry the new ones go after */
    char        after_name[16] = "";
    if (ns->count > 0 && below(2) == 0) {
        uint32_t i = below(ns->count);
        if (ns->e[i].def >= 0) {
            after = (int)i;
            snprintf(after_name, sizeof after_name, "%s", m.d[ns->e[i].def].name);
        }
    }
    int      len = 0;
    uint32_t pos = after >= 0 ? (uint32_t)after + 1 : ns->count;
    text[0] = 0;
    uint32_t parts = 1 + below(3);
    for (uint32_t p = 0; p < parts && ns->count + parts < ENTRIES_N; p++) {
        int existing = -1;
        if (below(3) == 0 && ns->count > 0) {
            existing = ns->e[below(ns->count)].def;
        }
        if (existing >= 0 && m.d[existing].kind == K_TYPE) {
            existing = -1; /* the App stays as it is */
        }
        if (existing >= 0 && strstr(text, m.d[existing].name) == NULL) {
            def_redo(&m.d[existing]);
            len += def_text(&m.d[existing], 1, text + len, sizeof text - (size_t)len);
        } else if (below(4) == 0) {
            struct mentry e = { -1, "" };
            snprintf(e.text, sizeof e.text, "-- heading %u\n", heading++);
            len += snprintf(text + len, sizeof text - (size_t)len, "%s", e.text);
            entry_insert(ns, pos++, e);
        } else {
            int d = def_new(n);
            entry_insert(ns, pos++, (struct mentry){ d, "" });
            len += def_text(&m.d[d], 1, text + len, sizeof text - (size_t)len);
        }
        len += snprintf(text + len, sizeof text - (size_t)len, "\n");
        text[len] = 0;
    }
    make_ns(&m, n);
    expect(
        graph_put(&ga, sess, ns_path[n], text, (uint32_t)len, after >= 0 ? after_name : NULL),
        0,
        "a put");
    text[0] = 0;
}

/* A write of text into namespace path of the session, which ends with the
 * status want: what it says, the session's new root on a line, then
 * said_after, the rest; nothing for a write refused. */
static void write_says(
    int         all,
    const char* session,
    const char* path,
    const char* t,
    int         len,
    int         want,
    const char* said_after,
    const char* what) {
    static char said[SERIAL];
    struct into buf = { said, 0 };
    struct out  sink = { into_write, &buf };
    struct out* was = ga.out;
    said[0] = 0;
    ga.out = &sink;
    int status = all ? graph_replace_all(&ga, session, path, t, (uint32_t)len)
                     : graph_put(&ga, session, path, t, (uint32_t)len, NULL);
    ga.out = was;
    out_bytes(was, said, buf.len);
    expect(status, want, what);
    if (want != 0) {
        need(buf.len == 0, "%s, refused, said \"%s\", expected nothing", what, said);
        return;
    }
    need(
        buf.len >= 65 && said[64] == '\n' && strcmp(said + 65, said_after) == 0,
        "%s said \"%s\", expected the root and \"%s\"",
        what,
        said,
        said_after);
}

static void op_replace_all(void) {
    int         n = (int)below(NS_N);
    struct mns* ns = &m.ns[n];
    struct mns  old = *ns;
    struct mns  was = *ns; /* in its order, which the deleted line follows */
    char        deleted[ENTRIES_N * 20];
    int         len = 0;
    ns->count = 0;
    ns->comment[0] = 0;
    if (below(2) == 0) {
        snprintf(ns->comment, sizeof ns->comment, "-- namespace %u\n", heading++);
        len += snprintf(text + len, sizeof text - (size_t)len, "%s\n", ns->comment);
    }
    /* a shuffle of what it held, some of it dropped, and a heading */
    for (uint32_t i = 0; i < old.count; i++) {
        uint32_t      j = i + below(old.count - i);
        struct mentry t = old.e[i];
        old.e[i] = old.e[j];
        old.e[j] = t;
    }
    for (uint32_t i = 0; i < old.count; i++) {
        struct mentry e = old.e[i];
        if (e.def >= 0 && m.d[e.def].kind != K_TYPE && below(5) == 0) {
            m.d[e.def].live = 0;
            continue;
        }
        if (e.def < 0 && below(2) == 0) {
            continue;
        }
        if (e.def < 0 && ns->count == 0 && ns->comment[0] == 0) {
            len += snprintf(text + len, sizeof text - (size_t)len, "--\n\n"); /* the mark */
        }
        entry_insert(ns, ns->count, e);
        if (e.def >= 0) {
            /* in full: a reference to a definition that is gone has no short form */
            len += def_text(&m.d[e.def], 0, text + len, sizeof text - (size_t)len);
        } else {
            len += snprintf(text + len, sizeof text - (size_t)len, "%s", e.text);
        }
        len += snprintf(text + len, sizeof text - (size_t)len, "\n");
    }
    make_ns(&m, n);
    int said = 0;
    deleted[0] = 0;
    for (uint32_t i = 0; i < was.count; i++) {
        int d = was.e[i].def;
        if (d >= 0 && !m.d[d].live) {
            said += snprintf(
                deleted + said,
                sizeof deleted - (size_t)said,
                "%s%s",
                said == 0 ? "deleted: " : ", ",
                m.d[d].name);
        }
    }
    if (said != 0) {
        snprintf(deleted + said, sizeof deleted - (size_t)said, "\n");
    }
    write_says(1, sess, ns_path[n], text, len, 0, deleted, "a replace-all");
}

/* A live definition, not the App: its index, -1 for none. */
static int def_pick(void) {
    for (uint32_t t = 0; t < 8 && m.defs > 0; t++) {
        uint32_t i = below(m.defs);
        if (m.d[i].live && m.d[i].kind != K_TYPE) {
            return (int)i;
        }
    }
    return -1;
}

static void op_delete(void) {
    int d = def_pick();
    if (d < 0) {
        return;
    }
    char        full[64];
    struct mns* ns = &m.ns[m.d[d].ns];
    full_name(&m.d[d], full, sizeof full);
    entry_remove(ns, (uint32_t)entry_of(ns, d));
    m.d[d].live = 0;
    expect(graph_delete(&ga, sess, full), 0, "a delete");
}

static void op_delete_ns(void) {
    for (uint32_t n = 1; n < NS_N; n++) {
        if (m.ns[n].present && m.ns[n].count == 0 && m.ns[n].comment[0] == 0
            && !has_child(&m, (int)n))
        {
            m.ns[n].present = 0;
            expect(graph_delete(&ga, sess, ns_path[n]), 0, "a namespace's delete");
            return;
        }
    }
}

static void op_move(void) {
    int d = def_pick();
    if (d < 0) {
        return;
    }
    struct mdef* x = &m.d[d];
    char         from[64];
    char         to[64];
    int          dst = (int)below(NS_N);
    char         name[16];
    full_name(x, from, sizeof from);
    if (below(3) == 0) {
        dst = x->ns; /* a rename in place */
    }
    snprintf(name, sizeof name, x->kind == K_APP ? "R%u" : "r%u", (uint32_t)below(1000));
    snprintf(to, sizeof to, "%s%s%s", ns_path[dst], dst != 0 ? "." : "", name);
    if (def_find(&m, to) >= 0) {
        return;
    }
    for (uint32_t i = 0; i < m.defs; i++) {
        for (uint32_t r = 0; m.d[i].live && r < m.d[i].refs; r++) {
            if (strcmp(m.d[i].ref[r], from) == 0) {
                snprintf(m.d[i].ref[r], sizeof m.d[i].ref[r], "%s", to);
            }
        }
    }
    struct mns* src = &m.ns[x->ns];
    int         at = entry_of(src, d);
    snprintf(x->name, sizeof x->name, "%s", name);
    if (dst != x->ns) {
        entry_remove(src, (uint32_t)at);
        x->ns = dst;
        make_ns(&m, dst);
        entry_insert(&m.ns[dst], m.ns[dst].count, (struct mentry){ d, "" });
    }
    expect(graph_move(&ga, sess, from, to), 0, "a move");
}

static void op_place(void) {
    int d = def_pick();
    if (d < 0) {
        return;
    }
    struct mns* ns = &m.ns[m.d[d].ns];
    char        full[64];
    full_name(&m.d[d], full, sizeof full);
    uint32_t      at = (uint32_t)entry_of(ns, d);
    struct mentry e = ns->e[at];
    entry_remove(ns, at);
    if (ns->count > 0 && below(3) != 0) {
        uint32_t i = below(ns->count);
        if (ns->e[i].def >= 0) {
            entry_insert(ns, i + 1, e);
            expect(graph_place(&ga, sess, full, m.d[ns->e[i].def].name), 0, "a place after");
            return;
        }
    }
    entry_insert(ns, 0, e);
    expect(graph_place(&ga, sess, full, NULL), 0, "a place at the top");
}

/* Every definition of a namespace that refers to one that is not there
 * put again with references that are, to exercise repairs. */
static void op_mend(void) {
    for (uint32_t n = 0; n < NS_N; n++) {
        int len = 0;
        for (uint32_t e = 0; e < m.ns[n].count; e++) {
            int d = m.ns[n].e[e].def;
            int bad = 0;
            for (uint32_t r = 0; d >= 0 && r < m.d[d].refs; r++) {
                int to = def_find(&m, m.d[d].ref[r]);
                bad |= to < 0 || m.d[to].kind != ref_kind(m.d[d].kind);
            }
            if (bad) {
                def_redo(&m.d[d]);
                len += def_text(&m.d[d], 1, text + len, sizeof text - (size_t)len);
            }
        }
        if (len > 0) {
            expect(graph_put(&ga, sess, ns_path[n], text, (uint32_t)len, NULL), 0, "a mend");
            verify();
            writes++;
        }
    }
}

static void op_commit(void) {
    if (below(2) == 0) {
        op_mend();
    }
    char a[SERIAL];
    char b[SERIAL];
    serial_model(&m, a);
    serial_model(&base, b);
    int same = commit_count && !strcmp(a, b);
    expect(graph_commit(&ga, "work", "a commit", "graphtest"), same ? 2 : 0, "a commit");
    if (same) {
        unchanged++;
    } else {
        saved++;
        uint8_t root[32];
        need(commit_count < COMMITS_N, "room for the commit");
        need(graph_tree(&ga, "main", root) == 0, "the ref reads back");
        struct snapshot* s = &commits[commit_count++];
        s->serial = malloc(SERIAL);
        need(s->serial != NULL, "memory");
        serial_count(&m, s->serial);
        memcpy(s->hash, ga.last, 32); /* what the commit printed */
        base = m;
        verify_commits();
        int checks = model_checks(&m);
        expect(graph_check(&ga, "main"), checks ? 0 : 1, "check the saved tree");
        if (!checks)
            broken++;
    }
}

static void refusals(void) {
    uint8_t before[32];
    uint8_t after[32];
    root_now(before);
    expect(graph_put(&ga, "work", "a", "fn = ;\n", 7, NULL), 1, "a text that does not parse");
    const char* twice = "fn z1 -> int = 1\nfn z1 -> int = 2\n";
    expect(
        graph_put(&ga, "work", "a", twice, (uint32_t)strlen(twice), NULL),
        1,
        "a name twice in a text");
    if (m.ns[2].present) {
        const char* clash = "fn b -> int = 1\n";
        expect(
            graph_put(&ga, "work", "a", clash, (uint32_t)strlen(clash), NULL),
            1,
            "a definition named as a namespace");
    }
    expect(
        graph_put(&ga, "work", "a", "fn y -> int = 1\n", 16, "nothing"), 2, "a put after nothing");
    expect(graph_delete(&ga, "work", "nothing.here"), 2, "a delete of nothing");
    expect(graph_commit(&ga, "nobody", "x", ""), 2, "a commit of no session");
    expect(graph_open(&ga, "main", "work"), 2, "a session's name twice");
    expect(graph_open(&ga, "main", "main"), 2, "a session named as its ref");
    int a = def_pick();
    int b = def_pick();
    if (a >= 0 && b >= 0 && a != b && (m.d[a].kind == K_APP) == (m.d[b].kind == K_APP)) {
        char from[64];
        char to[64];
        full_name(&m.d[a], from, sizeof from);
        snprintf(
            to, sizeof to, "%s%s%s", ns_path[m.d[b].ns], m.d[b].ns != 0 ? "." : "", m.d[b].name);
        expect(graph_move(&ga, "work", from, to), 1, "a move onto a name there is");
    }
    root_now(after);
    need(memcmp(before, after, 32) == 0, "a refused write changes nothing");
}

/* ---- the kept tree ------------------------------------------------------------ */

/* Two sinks, each taking a read's out and err in one text. Reads in turn
 * use the other, so that a diagnostic a kept unit says on the sink of the
 * read before is missing from its own text. */
static struct into read_buf[2];
static struct out  read_sink[2] = { { into_write, &read_buf[0] }, { into_write, &read_buf[1] } };

enum read_op { READ_LIST, READ_SHOW, READ_FIND, READ_HASH };

/* What ga's list, show, find or hash of name at where says, into text
 * through sink k; and its status. */
static int read_lines(enum read_op op, const char* where, const char* name, int k, char* text) {
    struct out* was_out = ga.out;
    struct out* was_err = ga.err;
    read_buf[k] = (struct into){ text, 0 };
    text[0] = 0;
    ga.out = &read_sink[k];
    ga.err = &read_sink[k];
    int status =
        op == READ_LIST   ? graph_list(&ga, where, name)
        : op == READ_SHOW ? graph_show(&ga, where, name, 0)
        : op == READ_FIND
            ? graph_find(&ga, where, name, true)
            : graph_hash(&ga, where, name);
    ga.out = was_out;
    ga.err = was_err;
    return status;
}

/* read_lines, which must have read a tree whole reads times: 0 when it
 * takes the kept tree, 1 when it reads one (graph_tree_read). */
static int read_counted(
    enum read_op op, const char* where, const char* name, int k, char* text, uint32_t reads) {
    static const char* const ops[] = { "list", "show", "find", "hash" };
    uint32_t                 before = ga.trees_read;
    int                      status = read_lines(op, where, name, k, text);
    need(
        ga.trees_read - before == reads,
        "%s %s at %s read %u trees whole, not %u",
        ops[op],
        name,
        where,
        ga.trees_read - before,
        reads);
    return status;
}

/* A check of the tree at where, which reads the same root without
 * resolving it and checks it in the work memory: the tree kept there is
 * dropped. */
static void unkept(const char* where) {
    need(graph_check(&ga, where) <= 1, "%s checks or says why not", where);
    need(!ga.read_kept, "a check drops the kept tree");
}

/* Home's selection of a function: find, hash, show (src/sys/home/data.g,
 * wantnode). Find kept the session's tree, whose root is root, resolved; a
 * hash of name takes its model and reads no tree whole, and so do the two
 * hashes after it and the find and the show that each follow one of them,
 * which resolve the model again: the find of name needs every definition
 * resolved. Each says what it says after a check, which drops the tree. */
static void kept_hash(
    const char*   name,
    const uint8_t root[32],
    char*         hashed,
    char*         twice,
    char*         found,
    char*         shown,
    char*         fresh) {
    static const enum read_op after[2] = { READ_FIND, READ_SHOW };
    static const char* const  ops[2] = { "find", "show" };
    char*                     text[2] = { found, shown };
    int                       said[2];
    need(
        ga.read_kept && ga.read_resolved && memcmp(ga.read_root, root, 32) == 0,
        "find keeps %s's tree resolved",
        sess);
    int status = read_counted(READ_HASH, sess, name, 0, hashed, 0);
    for (int i = 0; i < 2; i++) {
        int again = read_counted(READ_HASH, sess, name, 1, twice, 0);
        need(
            ga.read_kept && !ga.read_resolved && memcmp(ga.read_root, root, 32) == 0,
            "hash %s keeps %s's model",
            name,
            sess);
        need(
            status == again && strcmp(hashed, twice) == 0,
            "hash %s, status %d and then %d from the kept model:\n%s---\n%s",
            name,
            status,
            again,
            hashed,
            twice);
        said[i] = read_counted(after[i], sess, name, 0, text[i], 0);
        need(
            ga.read_kept && ga.read_resolved && memcmp(ga.read_root, root, 32) == 0,
            "%s %s resolves %s's kept model",
            ops[i],
            name,
            sess);
    }
    unkept(sess);
    int again = read_counted(READ_HASH, sess, name, 1, fresh, 1);
    need(
        status == again && strcmp(hashed, fresh) == 0,
        "hash %s, status %d from the kept model:\n%s--- %d read again:\n%s",
        name,
        status,
        hashed,
        again,
        fresh);
    for (int i = 0; i < 2; i++) {
        unkept(sess);
        again = read_counted(after[i], sess, name, i, fresh, 1);
        need(
            said[i] == again && strcmp(text[i], fresh) == 0,
            "%s %s, status %d after a hash from the kept model:\n%s--- %d read again:\n%s",
            ops[i],
            name,
            said[i],
            text[i],
            again,
            fresh);
    }
    kept_n += 3;
}

/* Show, find, list and hash keep the tree they read (lang/graph.c,
 * read_begin). Every namespace of every commit and of the session is
 * listed one after another, each where's first list after another where's
 * tree, and then listed again after a check: the same lines and status,
 * the first read from the kept tree reading none whole and the second
 * one. Then the session, moved to a commit's root under the kept tree,
 * lists as the commit does. Then each of the session's definitions and a
 * name that is none are shown and found from the kept tree and after a
 * check, and hashed and shown as Home selects them (kept_hash). */
static void kept_reads(void) {
    static char    where[COMMITS_N + 1][65];
    static uint8_t roots[COMMITS_N + 1][32];
    static char    warm[NS_N][SERIAL];
    static char    fresh[SERIAL];
    int            warm_status[NS_N];
    uint32_t       count = 0;
    for (; count < commit_count; count++) {
        for (uint32_t k = 0; k < 32; k++) {
            snprintf(where[count] + 2 * k, 3, "%02x", commits[count].hash[k]);
        }
    }
    snprintf(where[count++], sizeof where[0], "%s", sess);
    for (uint32_t i = 0; i < count; i++) {
        need(graph_tree(&ga, where[i], roots[i]) == 0, "%s reads", where[i]);
    }
    for (uint32_t i = 0; i < count; i++) {
        for (uint32_t n = 0; n < NS_N; n++) {
            int same = n > 0 || (i > 0 && memcmp(roots[i - 1], roots[i], 32) == 0);
            warm_status[n] = read_counted(
                READ_LIST, where[i], ns_path[n], (int)(n % 2), warm[n], same ? 0 : 1);
            need(
                ga.read_kept && memcmp(ga.read_root, roots[i], 32) == 0,
                "%s: list %s keeps its tree",
                where[i],
                ns_path[n]);
        }
        for (uint32_t n = 0; n < NS_N; n++) {
            unkept(where[i]);
            int status = read_counted(
                READ_LIST, where[i], ns_path[n], (int)((n + 1) % 2), fresh, 1);
            need(
                status == warm_status[n] && strcmp(fresh, warm[n]) == 0,
                "list %s at %s, status %d from the kept tree:\n%s--- %d read again:\n%s",
                ns_path[n],
                where[i],
                warm_status[n],
                warm[n],
                status,
                fresh);
            kept_n++;
        }
    }
    /* A where that moves to another root with no operation of ga's
     * between, as only a write of the store can move it: the session's
     * entry put on a commit's root is listed as that commit is. */
    uint32_t other = 0;
    while (other + 1 < count && memcmp(roots[other], roots[count - 1], 32) == 0) {
        other++;
    }
    if (other + 1 < count) {
        struct session s;
        memset(&s, 0, sizeof s);
        need(graph_session_snapshot(&ga, sess, &s) == 1, "%s reads", sess);
        struct session moved = s;
        memcpy(moved.root, roots[other], 32);
        /* Reading a different commit's history, a ref or a session list
         * must not evict the tree the browser is displaying. */
        struct into buf = { fresh, 0 };
        struct out  sink = { into_write, &buf };
        struct out* saved = ga.out;
        ga.out = &sink;
        need(
            graph_log(&ga, where[other], true) == 0 && buf.len == 65
                && !memcmp(fresh, where[other], 64) && fresh[64] == '\n',
            "head returns the selected commit");
        buf.len = 0;
        need(
            graph_log(&ga, where[other], false) == 0 && buf.len > 65
                && !memcmp(fresh, where[other], 64) && fresh[64] == ' ',
            "history starts with that commit");
        buf.len = 0;
        need(graph_sessions(&ga) == 0, "sessions list");
        ga.out = saved;
        read_counted(READ_LIST, sess, "", 0, fresh, 0);
        need(ga.read_kept && memcmp(ga.read_root, roots[count - 1], 32) == 0, "%s is kept", sess);
        need(graph_session_put(&ga, &moved), "%s moves to %s's root", sess, where[other]);
        for (uint32_t n = 0; n < NS_N; n++) {
            warm_status[n] = read_counted(
                READ_LIST, sess, ns_path[n], (int)(n % 2), warm[n], n == 0 ? 1 : 0);
            need(
                ga.read_kept && memcmp(ga.read_root, roots[other], 32) == 0,
                "%s is read at the root it moved to",
                sess);
            unkept(where[other]);
            int status = read_counted(
                READ_LIST, where[other], ns_path[n], (int)((n + 1) % 2), fresh, 1);
            need(
                status == warm_status[n] && strcmp(fresh, warm[n]) == 0,
                "list %s of %s moved to %s, status %d:\n%s--- %d of %s:\n%s",
                ns_path[n],
                sess,
                where[other],
                warm_status[n],
                warm[n],
                status,
                where[other],
                fresh);
            kept_n++;
            kept_moved++;
        }
        need(graph_session_put(&ga, &s), "%s moves back", sess);
    }
    char name[64];
    for (uint32_t d = 0; d <= m.defs; d++) {
        if (d < m.defs && !m.d[d].live) {
            continue;
        }
        if (d < m.defs) {
            full_name(&m.d[d], name, sizeof name);
        } else {
            snprintf(name, sizeof name, "nothing.here");
        }
        for (enum read_op op = READ_SHOW; op <= READ_FIND; op++) {
            int hit = ga.read_kept && memcmp(ga.read_root, roots[count - 1], 32) == 0;
            int status = read_counted(op, sess, name, 0, warm[0], hit ? 0 : 1);
            need(
                ga.read_kept && memcmp(ga.read_root, roots[count - 1], 32) == 0,
                "%s keeps %s's tree",
                op == READ_SHOW ? "show" : "find",
                sess);
            unkept(sess);
            int again = read_counted(op, sess, name, 1, fresh, 1);
            need(
                ga.read_kept && memcmp(ga.read_root, roots[count - 1], 32) == 0,
                "%s keeps %s's tree it read",
                op == READ_SHOW ? "show" : "find",
                sess);
            need(
                status == again && strcmp(warm[0], fresh) == 0,
                "%s %s, status %d from the kept tree:\n%s--- %d read again:\n%s",
                op == READ_SHOW ? "show" : "find",
                name,
                status,
                warm[0],
                again,
                fresh);
            kept_n++;
        }
        kept_hash(name, roots[count - 1], warm[1], warm[2], warm[3], warm[4], fresh);
    }
}

static void run(uint64_t seed) {
    seed_now = seed;
    rng = seed * 0x9E3779B97F4A7C15ull + 1;
    memset(&m, 0, sizeof m);
    m.ns[0].present = 1;
    base = m;
    name_next = 0;
    for (uint32_t i = 0; i < commit_count; i++) {
        free(commits[i].serial);
    }
    commit_count = 0;
    store_new(&kv_a, buf_a, &ga, 1);
    need(graph_open(&ga, "main", "work") == 0, "the session opens");
    app_type();
    verify();
    for (op_now = 0; op_now < OPS; op_now++) {
        uint32_t r = below(100);
        now_ms += 1 + below(5);
        ga.now_ms = now_ms;
        if (r < 30) {
            op_put();
        } else if (r < 40) {
            op_replace_all();
        } else if (r < 52) {
            op_delete();
        } else if (r < 54) {
            op_delete_ns();
        } else if (r < 68) {
            op_move();
        } else if (r < 80) {
            op_place();
        } else {
            op_commit();
            continue;
        }
        verify();
        writes++;
        if (op_now % 40 == 39) {
            need(kvt_verify(&ga.t, 0) == 0, "the tree verifies");
            need(kv_compact(&kv_a) >= 0, "the store compacts");
        }
    }
    refusals();
    verify_commits();
    kept_reads();
}

/* ---- the second phase: merges (docs/source_plan.md L4) ------------------------ */

/* Rounds of two refs branched from the main ref's head by a merge into a
 * ref with no commit, a session of random writes on each committed, and
 * the two heads merged one way and the other. The model's merge is the
 * truth: names three-way by their full forms, a namespace's comment the
 * same, free comments by text and occurrence, and the order merged as a
 * list by the rule of PR 134's note, written again here from the note. A
 * clean merge is one commit both ways; any other is refused
 * without a session and is a merge session with one, whose tree is the
 * model's, whose conflicts are exactly the model's, and which commits once
 * each conflict is cleared by a write that names it. Then two sessions on
 * one of the refs commit in turn, so that the second commit finds its ref
 * moved and is merged in. */

#define ROUNDS    4u
#define SIDE_OPS  12u
#define WANT_MAX  256u
#define KEY_BYTES 48u
#define IDS_N     (3u * ENTRIES_N)

enum { TAKE_X = 1, TAKE_Y, THREE };

static struct model sx_m; /* the two sides, and the merge */
static struct model sy_m;
static struct model mm;
static char         want[WANT_MAX][80]; /* the conflicts, as "both a.f3" */
static uint32_t     want_n;
static char         got_lines[SERIAL];
static uint32_t     got_len;
static uint32_t     merges[3]; /* clean, resolved, moved ref */

static int under(int i, int n) {
    for (int k = i; k >= 0; k = ns_parent[k]) {
        if (k == n) {
            return 1;
        }
    }
    return 0;
}

/* Namespace n and every namespace under it as text: what its object's
 * hash names. */
static void subtree(const struct model* x, int n, char* out) {
    int len = 0;
    out[0] = 0;
    for (uint32_t i = 0; i < NS_N; i++) {
        const struct mns* ns = &x->ns[i];
        if (!under((int)i, n)) {
            continue;
        }
        len += snprintf(out + len, SERIAL - (size_t)len, "N%u %d\n", i, ns->present);
        if (!ns->present) {
            continue;
        }
        len += snprintf(out + len, SERIAL - (size_t)len, "C %s", ns->comment);
        for (uint32_t e = 0; e < ns->count; e++) {
            if (ns->e[e].def < 0) {
                len += snprintf(out + len, SERIAL - (size_t)len, "F %s", ns->e[e].text);
            } else {
                len += def_text(&x->d[ns->e[e].def], 0, out + len, SERIAL - (size_t)len);
            }
        }
    }
}

/* An entry's key: "D" and a definition's name, or "F", a free comment's
 * text and its occurrence of that text before it in the namespace. */
static void entry_key(
    const struct model* x, const struct mns* ns, uint32_t e, char out[KEY_BYTES]) {
    if (ns->e[e].def >= 0) {
        snprintf(out, KEY_BYTES, "D%s", x->d[ns->e[e].def].name);
        return;
    }
    uint32_t occ = 0;
    for (uint32_t i = 0; i < e; i++) {
        occ += ns->e[i].def < 0 && strcmp(ns->e[i].text, ns->e[e].text) == 0;
    }
    snprintf(out, KEY_BYTES, "F%s#%u", ns->e[e].text, occ);
}

struct okey {
    char key[KEY_BYTES];
    int  side[3]; /* the entry's index on the base, x and y, -1 for none */
};

static struct okey keys[IDS_N];
static uint32_t    key_n;

static uint32_t key_id(const char* k) {
    for (uint32_t i = 0; i < key_n; i++) {
        if (strcmp(keys[i].key, k) == 0) {
            return i;
        }
    }
    need(key_n < IDS_N, "room for the keys");
    snprintf(keys[key_n].key, KEY_BYTES, "%s", k);
    keys[key_n].side[0] = keys[key_n].side[1] = keys[key_n].side[2] = -1;
    return key_n++;
}

/* The note's list merge, from the note: lists of ids in their orders,
 * lo and hi the heads by commit hash. */
static uint32_t list_merge(
    const uint32_t* b,
    uint32_t        nb,
    const uint32_t* lo,
    uint32_t        nl,
    const uint32_t* hi,
    uint32_t        nh,
    const int*      kept,
    uint32_t*       out) {
    static int      pos[IDS_N];
    static int      moved[2][IDS_N];
    static int      held[2][IDS_N];
    static int      skel[IDS_N];
    const uint32_t* side[2] = { lo, hi };
    uint32_t        n[2] = { nl, nh };
    for (uint32_t i = 0; i < key_n; i++) {
        pos[i] = -1;
        moved[0][i] = moved[1][i] = held[0][i] = held[1][i] = skel[i] = 0;
    }
    for (uint32_t i = 0; i < nb; i++) {
        pos[b[i]] = (int)i;
    }
    for (int s = 0; s < 2; s++) {
        uint32_t seq[ENTRIES_N];
        int      dp[ENTRIES_N];
        int      pred[ENTRIES_N];
        int      on[ENTRIES_N];
        uint32_t k = 0;
        for (uint32_t i = 0; i < n[s]; i++) {
            held[s][side[s][i]] = 1;
            if (pos[side[s][i]] >= 0) {
                seq[k++] = side[s][i];
            }
        }
        int best = -1;
        for (uint32_t i = 0; i < k; i++) {
            dp[i] = 1;
            pred[i] = -1;
            on[i] = 0;
            for (uint32_t j = 0; j < i; j++) {
                if (pos[seq[j]] < pos[seq[i]] && dp[j] + 1 > dp[i]) {
                    dp[i] = dp[j] + 1;
                    pred[i] = (int)j;
                }
            }
            if (best < 0 || dp[i] > dp[best]) {
                best = (int)i;
            }
        }
        for (int i = best; i >= 0; i = pred[i]) {
            on[i] = 1;
        }
        for (uint32_t i = 0; i < k; i++) {
            moved[s][seq[i]] = !on[i];
        }
    }
    uint32_t skeleton[ENTRIES_N];
    uint32_t sn = 0;
    for (uint32_t i = 0; i < nb; i++) {
        if (kept[b[i]] && !moved[0][b[i]] && !moved[1][b[i]]) {
            skel[b[i]] = (int)++sn;
            skeleton[sn - 1] = b[i];
        }
    }
    uint32_t count = 0;
    for (uint32_t g = 0; g <= sn; g++) {
        if (g > 0) {
            out[count++] = skeleton[g - 1];
        }
        for (int s = 0; s < 2; s++) {
            uint32_t gap = 0;
            for (uint32_t i = 0; i < n[s]; i++) {
                uint32_t x = side[s][i];
                if (skel[x]) {
                    gap = (uint32_t)skel[x];
                    continue;
                }
                int placer = pos[x] >= 0 ? (moved[0][x] ? 0 : 1) : (held[0][x] ? 0 : 1);
                if (kept[x] && placer == s && gap == g) {
                    out[count++] = x;
                }
            }
        }
    }
    return count;
}

static void want_add(const char* kind, int comment, const char* name) {
    need(want_n < WANT_MAX, "room for the conflicts");
    snprintf(
        want[want_n++],
        sizeof want[0],
        "%s%s %s",
        kind,
        comment ? " comment" : "",
        name[0] != 0 ? name : "(the root)");
}

/* Three texts merged: 0 x's, 1 y's, -1 a conflict. */
static int three(const char* b, const char* x, const char* y) {
    if (strcmp(x, y) == 0 || strcmp(b, y) == 0) {
        return 0;
    }
    return strcmp(b, x) == 0 ? 1 : -1;
}

/* Namespace i of side src into the merge, its definitions copied. */
static void take_ns(const struct model* src, int i) {
    mm.ns[i] = src->ns[i];
    for (uint32_t e = 0; e < mm.ns[i].count; e++) {
        int d = mm.ns[i].e[e].def;
        if (d >= 0) {
            need(mm.defs < DEFS_N, "room in the merge");
            mm.d[mm.defs] = src->d[d];
            mm.d[mm.defs].id = mm.defs;
            mm.ns[i].e[e].def = (int)mm.defs++;
        }
    }
}

/* The three-way merge of namespace i: comment, definitions, free comments
 * and their order, ours x or y; lo_x when x's head has the lower hash. */
static void three_ns(const struct model* bm, int i, int ours_x, int lo_x) {
    const struct model* side[3] = { bm, &sx_m, &sy_m };
    const struct mns*   ns[3] = { &bm->ns[i], &sx_m.ns[i], &sy_m.ns[i] };
    struct mns*         out = &mm.ns[i];
    static char         text[3][256];
    memset(out, 0, sizeof *out);
    int c = three(ns[0]->comment, ns[1]->comment, ns[2]->comment);
    if (c < 0) {
        want_add(
            ns[1]->comment[0] == 0 || ns[2]->comment[0] == 0 ? "deleted" : "both", 1, ns_path[i]);
        c = ours_x ? 0 : 1;
    }
    snprintf(out->comment, sizeof out->comment, "%s", ns[1 + c]->comment);
    key_n = 0;
    uint32_t list[3][ENTRIES_N];
    for (int k = 0; k < 3; k++) {
        for (uint32_t e = 0; e < ns[k]->count; e++) {
            char key[KEY_BYTES];
            entry_key(side[k], ns[k], e, key);
            uint32_t id = key_id(key);
            keys[id].side[k] = (int)e;
            list[k][e] = id;
        }
    }
    int      kept[IDS_N];
    int      from[IDS_N]; /* the side whose entry it is */
    uint32_t order[IDS_N];
    for (uint32_t id = 0; id < key_n; id++) {
        const struct okey* k = &keys[id];
        from[id] = k->side[1] >= 0 ? 1 : k->side[2] >= 0 ? 2 : 0;
        if (k->key[0] == 'F') {
            kept[id] = k->side[0] >= 0 ? k->side[1] >= 0 && k->side[2] >= 0
                                       : k->side[1] >= 0 || k->side[2] >= 0;
            continue;
        }
        for (int s = 0; s < 3; s++) {
            text[s][0] = 0;
            if (k->side[s] >= 0) {
                def_text(&side[s]->d[ns[s]->e[k->side[s]].def], 0, text[s], sizeof text[s]);
            }
        }
        int r = three(text[0], text[1], text[2]);
        if (r < 0) {
            char full[64];
            snprintf(full, sizeof full, "%s%s%s", ns_path[i], i != 0 ? "." : "", k->key + 1);
            want_add(text[1][0] == 0 || text[2][0] == 0 ? "deleted" : "both", 0, full);
            r = ours_x ? 0 : 1;
        }
        kept[id] = k->side[1 + r] >= 0;
        from[id] = 1 + r;
    }
    const uint32_t* lo = lo_x ? list[1] : list[2];
    const uint32_t* hi = lo_x ? list[2] : list[1];
    uint32_t        n = list_merge(
        list[0],
        ns[0]->count,
        lo,
        lo_x ? ns[1]->count : ns[2]->count,
        hi,
        lo_x ? ns[2]->count : ns[1]->count,
        kept,
        order);
    for (uint32_t j = 0; j < n; j++) {
        const struct okey* k = &keys[order[j]];
        int                s = from[order[j]];
        struct mentry      e = ns[s]->e[k->side[s]];
        if (e.def >= 0) {
            need(mm.defs < DEFS_N, "room in the merge");
            mm.d[mm.defs] = side[s]->d[e.def];
            mm.d[mm.defs].id = mm.defs;
            e.def = (int)mm.defs++;
        }
        need(out->count < ENTRIES_N, "room in a merged namespace");
        out->e[out->count++] = e;
    }
}

/* The model's merge of the two sides from the base into mm, the
 * conflicts into want. */
static void model_merge(const struct model* bm, int ours_x, int lo_x) {
    static char sb[SERIAL];
    static char sxs[SERIAL];
    static char sys[SERIAL];
    int         mode[NS_N];
    memset(&mm, 0, sizeof mm);
    want_n = 0;
    for (uint32_t i = 0; i < NS_N; i++) {
        int up = i == 0 ? THREE : mode[ns_parent[i]];
        if (up != THREE) {
            mode[i] = up;
        } else {
            subtree(bm, (int)i, sb);
            subtree(&sx_m, (int)i, sxs);
            subtree(&sy_m, (int)i, sys);
            mode[i] = strcmp(sxs, sys) == 0 || strcmp(sb, sys) == 0 ? TAKE_X
                    : strcmp(sb, sxs) == 0
                        ? TAKE_Y
                        : THREE;
        }
        if (mode[i] == TAKE_X) {
            take_ns(&sx_m, (int)i);
        } else if (mode[i] == TAKE_Y) {
            take_ns(&sy_m, (int)i);
        } else {
            three_ns(bm, (int)i, ours_x, lo_x);
        }
    }
    /* a namespace merged three ways is there when both sides hold it or
     * when it holds anything, a namespace under it among that */
    for (uint32_t i = NS_N; i-- > 0;) {
        if (mode[i] == THREE) {
            mm.ns[i].present =
                i == 0 || (sx_m.ns[i].present && sy_m.ns[i].present) || mm.ns[i].comment[0] != 0
                || mm.ns[i].count != 0 || has_child(&mm, (int)i);
        }
    }
    for (uint32_t i = 1; i < NS_N; i++) {
        need(
            !mm.ns[i].present || mm.ns[ns_parent[i]].present,
            "a merged namespace's parent is there");
    }
}

/* The tree at where is the merge's. */
static void tree_is_merge(const char* where, const char* what) {
    uint8_t root[32];
    need(graph_tree(&ga, where, root) == 0, "%s reads back", what);
    serial_graph(ga.m, serial_a);
    serial_count(&mm, serial_b);
    need(
        strcmp(serial_a, serial_b) == 0,
        "%s is the model's merge:\n%s--- the model's:\n%s",
        what,
        serial_a,
        serial_b);
}

static int line_order(const void* a, const void* b) {
    return strcmp(*(const char* const*)a, *(const char* const*)b);
}

/* The sink the conflicts are read from: got_lines. */
static void got_write(void* arg, const char* bytes, uint32_t len) {
    (void)arg;
    need(len < sizeof got_lines - got_len, "the conflicts fit %zu bytes", sizeof got_lines);
    memcpy(got_lines + got_len, bytes, len);
    got_len += len;
}

/* The session's conflicts are the model's. */
static void conflicts_are(const char* session) {
    static char* got[WANT_MAX];
    static char* exp[WANT_MAX];
    uint32_t     n = 0;
    struct out   lines = { got_write, NULL };
    got_len = 0;
    ga.out = &lines;
    expect(graph_conflicts(&ga, session), 0, "the conflicts");
    ga.out = &log_out;
    got_lines[got_len] = 0;
    for (char* line = strtok(got_lines, "\n"); line != NULL && n < WANT_MAX;
         line = strtok(NULL, "\n"))
    {
        /* the kind, maybe "comment", the name: what precedes the three hashes */
        char* end = line + strlen(line);
        for (int k = 0; k < 3 && end > line; k++) {
            while (end > line && end[-1] != ' ') {
                end--;
            }
            *--end = 0;
        }
        got[n++] = line;
    }
    for (uint32_t i = 0; i < want_n; i++) {
        exp[i] = want[i];
    }
    qsort(got, n, sizeof got[0], line_order);
    qsort(exp, want_n, sizeof exp[0], line_order);
    need(n == want_n, "%u conflicts, the model says %u", n, want_n);
    for (uint32_t i = 0; i < n; i++) {
        need(strcmp(got[i], exp[i]) == 0, "the conflict %s, the model says %s", got[i], exp[i]);
    }
}

/* A namespace of the merge as the text of a replace-all, in full. */
static int ns_text(const struct model* x, int i, char* out, size_t max) {
    const struct mns* ns = &x->ns[i];
    int               len = 0;
    if (ns->comment[0] != 0) {
        len += snprintf(out + len, max - (size_t)len, "%s\n", ns->comment);
    } else if (ns->count > 0 && ns->e[0].def < 0) {
        len += snprintf(out + len, max - (size_t)len, "--\n\n");
    }
    for (uint32_t e = 0; e < ns->count; e++) {
        if (ns->e[e].def >= 0) {
            len += def_text(&x->d[ns->e[e].def], 0, out + len, max - (size_t)len);
        } else {
            len += snprintf(out + len, max - (size_t)len, "%s", ns->e[e].text);
        }
        len += snprintf(out + len, max - (size_t)len, "\n");
    }
    return len;
}

/* Whether the conflicts hold one of the comment of namespace ns. */
static int comment_conflict(const char* ns) {
    for (uint32_t i = 0; i < want_n; i++) {
        const char* name = strchr(want[i], ' ') + 1;
        if (strncmp(name, "comment ", 8) == 0
            && (strcmp(name + 8, ns) == 0 || (ns[0] == 0 && strcmp(name + 8, "(the root)") == 0)))
        {
            return 1;
        }
    }
    return 0;
}

/* Every conflict of the session cleared by a write that names it: the
 * definition put again where the session holds it, deleted where it does
 * not, a comment's namespace replaced by what it holds, which clears the
 * conflicts of the definitions in it too, so that a delete of one the
 * replace-all left out would name nothing. */
static void resolve(const char* session) {
    for (uint32_t i = 0; i < want_n; i++) {
        char*       name = strchr(want[i], ' ') + 1;
        const char* dot = strrchr(name, '.');
        char        ns[64];
        snprintf(ns, sizeof ns, "%.*s", dot != NULL ? (int)(dot - name) : 0, name);
        if (strncmp(name, "comment ", 8) != 0 && comment_conflict(ns)) {
            continue;
        }
        if (strncmp(name, "comment ", 8) == 0) {
            const char* ns = name + 8;
            int         n = 0;
            for (uint32_t k = 0; k < NS_N; k++) {
                n = strcmp(ns, ns_path[k]) == 0 || (k == 0 && strcmp(ns, "(the root)") == 0)
                      ? (int)k
                      : n;
            }
            int len = ns_text(&mm, n, text, sizeof text);
            expect(
                graph_replace_all(&ga, session, ns_path[n], text, (uint32_t)len),
                0,
                "a comment's conflict replaced");
            continue;
        }
        int d = def_find(&mm, name);
        if (d >= 0) {
            int len = def_text(&mm.d[d], 0, text, sizeof text);
            expect(
                graph_put(&ga, session, ns_path[mm.d[d].ns], text, (uint32_t)len, NULL),
                0,
                "a conflict put again");
        } else {
            expect(graph_delete(&ga, session, name), 0, "a conflict deleted");
        }
    }
    want_n = 0;
    conflicts_are(session);
}

/* SIDE_OPS random writes into session in model m, then committed: the
 * head after it in head, the side's model into side. */
static void side_writes(
    const char* session, const char* ref, struct model* side, uint8_t head[32]) {
    sess = session;
    m = *side;
    expect(graph_open(&ga, ref, session), 0, "a side's session");
    for (uint32_t i = 0; i < SIDE_OPS; i++) {
        uint32_t r = below(100);
        now_ms += 1 + below(5);
        ga.now_ms = now_ms;
        if (r < 40) {
            op_put();
        } else if (r < 52) {
            op_replace_all();
        } else if (r < 66) {
            op_delete();
        } else if (r < 68) {
            op_delete_ns();
        } else if (r < 76) {
            op_move();
        } else {
            op_place();
        }
        verify();
        writes++;
    }
    op_mend();
    char a[SERIAL];
    char b[SERIAL];
    serial_model(&m, a);
    serial_model(side, b);
    int want_status = strcmp(a, b) == 0 ? 2 : 0;
    expect(graph_commit(&ga, session, "a side", "graphtest"), want_status, "a side's commit");
    if (want_status == 0) {
        memcpy(head, ga.last, 32);
        *side = m;
    }
    expect(graph_abort(&ga, session), 0, "a side's abort");
    sess = "work";
}

static const uint8_t graph_zero_hash_of_test[32];

static void hex_of(const uint8_t h[32], char out[65]) {
    for (uint32_t k = 0; k < 32; k++) {
        snprintf(out + 2 * k, 3, "%02x", h[k]);
    }
}

/* A merge of the two heads that are apart, into the ref rx of head kx,
 * as merge, both ways, or into a session. */
static void merge_apart(
    const char*         rx,
    const char*         ry,
    const uint8_t       kx[32],
    const uint8_t       ky[32],
    const struct model* bm) {
    char hx[65];
    char hy[65];
    hex_of(kx, hx);
    hex_of(ky, hy);
    model_merge(bm, 1, memcmp(kx, ky, 32) < 0);
    if (want_n == 0) {
        expect(graph_merge(&ga, rx, hy, NULL), 0, "a clean merge");
        uint8_t first[32];
        memcpy(first, ga.last, 32);
        tree_is_merge(rx, "the clean merge");
        expect(graph_merge(&ga, ry, hx, NULL), 0, "the clean merge the other way");
        need(memcmp(first, ga.last, 32) == 0, "a clean merge both ways is one commit");
        merges[0]++;
        return;
    }
    expect(graph_merge(&ga, rx, hy, NULL), 1, "a merge that is not clean, with no session");
    expect(graph_merge(&ga, rx, hy, "mg"), 3, "a merge session");
    tree_is_merge("mg", "the merge session");
    conflicts_are("mg");
    resolve("mg");
    tree_is_merge("mg", "the resolved merge session");
    expect(graph_commit(&ga, "mg", "merged", "graphtest"), 0, "a resolved merge session's commit");
    tree_is_merge(rx, "the resolved merge");
    merges[1]++;
    expect(graph_abort(&ga, "mg"), 0, "the merge session's abort");
}

/* The tree at where is one of the two merges a commit can make, its
 * other parent's hash unknown before it is written. */
static void tree_is_either(
    const char* where, const struct model* a, const struct model* b, const char* what) {
    static char sa[SERIAL];
    uint8_t     root[32];
    need(graph_tree(&ga, where, root) == 0, "%s reads back", what);
    serial_graph(ga.m, serial_a);
    serial_count(a, sa);
    serial_count(b, serial_b);
    need(
        strcmp(serial_a, sa) == 0 || strcmp(serial_a, serial_b) == 0,
        "%s is a model's merge:\n%s",
        what,
        serial_a);
}

/* Two sessions on the ref rx, whose head's model is at: the first commits,
 * and the second's commit finds the ref moved and merges into it. */
static void moved_commit(const char* rx, const struct model* at) {
    static struct model other;
    uint8_t             k2[32];
    memset(k2, 0, 32);
    sx_m = *at;
    sy_m = *at;
    expect(graph_open(&ga, rx, "s3"), 0, "the second session");
    side_writes("s2", rx, &sx_m, k2);
    sess = "s3";
    m = sy_m;
    for (uint32_t i = 0; i < SIDE_OPS / 2; i++) {
        uint32_t r = below(100);
        now_ms += 1 + below(5);
        ga.now_ms = now_ms;
        if (r < 50) {
            op_put();
        } else if (r < 70) {
            op_delete();
        } else {
            op_place();
        }
        verify();
        writes++;
    }
    op_mend();
    char a[SERIAL];
    char b[SERIAL];
    serial_model(&m, a);
    serial_model(at, b);
    sy_m = m;
    int moved = memcmp(k2, graph_zero_hash_of_test, 32) != 0;
    int status = graph_commit(&ga, "s3", "the second", "graphtest");
    if (strcmp(a, b) == 0 || !moved) {
        expect(status, strcmp(a, b) == 0 ? 2 : 0, "a second commit");
    } else {
        model_merge(at, 0, 1);
        other = mm;
        model_merge(at, 0, 0);
        int clean = want_n == 0;
        expect(status, clean ? 0 : 3, "a commit whose ref moved");
        tree_is_either(clean ? rx : "s3", &mm, &other, "the moved commit's merge");
        if (!clean) {
            conflicts_are("s3");
        }
        merges[2]++;
    }
    expect(graph_abort(&ga, "s3"), 0, "the second session's abort");
    sess = "work";
}

static void phase_two(void) {
    static struct model now; /* the model of the x ref's head */
    if (commit_count == 0) {
        return;
    }
    for (uint32_t r = 0; r < ROUNDS; r++) {
        char    rx[8];
        char    ry[8];
        uint8_t kb[32];
        uint8_t kx[32];
        uint8_t ky[32];
        snprintf(rx, sizeof rx, "x%u", r);
        snprintf(ry, sizeof ry, "y%u", r);
        expect(graph_merge(&ga, rx, "main", NULL), 0, "a ref branched by a merge");
        memcpy(kb, ga.last, 32);
        expect(graph_merge(&ga, ry, "main", NULL), 0, "a second ref branched");
        memcpy(kx, kb, 32);
        memcpy(ky, kb, 32);
        sx_m = base;
        sy_m = base;
        /* the second side's new names begin seven after the first's, so
         * that the two sometimes add one name */
        uint32_t names = name_next;
        side_writes("sx", rx, &sx_m, kx);
        uint32_t after_x = name_next;
        name_next = names + 7;
        side_writes("sy", ry, &sy_m, ky);
        name_next = name_next > after_x ? name_next : after_x;
        char hy[65];
        hex_of(ky, hy);
        now = sx_m;
        if (memcmp(ky, kb, 32) == 0) {
            expect(graph_merge(&ga, rx, hy, NULL), 0, "nothing to merge");
            need(memcmp(ga.last, kx, 32) == 0, "nothing to merge leaves the ref");
        } else if (memcmp(kx, kb, 32) == 0) {
            expect(graph_merge(&ga, rx, hy, NULL), 0, "a fast-forward");
            need(memcmp(ga.last, ky, 32) == 0, "a fast-forward moves the ref to the commit");
            now = sy_m;
        } else {
            merge_apart(rx, ry, kx, ky, &base);
            now = mm;
        }
        moved_commit(rx, &now);
    }
}

/* ---- the directed cases of acceptance 3 and the note's examples ----------------- */

static uint8_t dir_kx[32];
static uint8_t dir_ky[32];

/* A fresh store whose main ref holds namespace x as the text, and the refs
 * x and y branched from it with a session each, sx and sy. */
static void branch(const char* x_text) {
    store_new(&kv_a, buf_a, &ga, 1);
    expect(graph_open(&ga, "main", "w"), 0, "a directed case's session");
    expect(
        graph_replace_all(&ga, "w", "x", x_text, (uint32_t)strlen(x_text)), 0, "the base's text");
    expect(graph_commit(&ga, "w", "base", "graphtest"), 0, "the base");
    expect(graph_merge(&ga, "x", "main", NULL), 0, "x branched");
    expect(graph_merge(&ga, "y", "main", NULL), 0, "y branched");
    expect(graph_open(&ga, "x", "sx"), 0, "x's session");
    expect(graph_open(&ga, "y", "sy"), 0, "y's session");
}

static void put_x(const char* session, const char* t) {
    expect(graph_put(&ga, session, "x", t, (uint32_t)strlen(t), NULL), 0, "a directed put");
}

static void commit_both(void) {
    expect(graph_commit(&ga, "sx", "x", "graphtest"), 0, "x's commit");
    memcpy(dir_kx, ga.last, 32);
    expect(graph_commit(&ga, "sy", "y", "graphtest"), 0, "y's commit");
    memcpy(dir_ky, ga.last, 32);
}

/* The definitions of namespace x at where, in their order, each with its
 * constant: "a1 b2". */
static void order_of(const char* where, char* out, size_t max) {
    uint8_t root[32];
    size_t  len = 0;
    need(graph_tree(&ga, where, root) == 0, "%s reads back", where);
    out[0] = 0;
    for (uint32_t n = 2; n < ga.m->ns_count; n++) {
        const struct graph_ns* ns = &ga.m->ns[n];
        if (ns->parent != 1 || ns->name_len != 1 || ga.m->text[ns->name] != 'x') {
            continue;
        }
        for (uint32_t e = ns->first; e != 0; e = ga.m->e[e].next) {
            const struct graph_entry* x = &ga.m->e[e];
            const char*               t = ga.m->text + x->text;
            const char*               eq = memchr(t, '=', x->len);
            len += (size_t)snprintf(
                out + len,
                max - len,
                "%s%.*s%d",
                len != 0 ? " " : "",
                x->name_len,
                ga.m->text + x->name,
                eq != NULL ? atoi(eq + 1) : -1);
        }
    }
}

static void order_is(const char* where, const char* want_order, const char* what) {
    char got[256];
    order_of(where, got, sizeof got);
    need(strcmp(got, want_order) == 0, "%s: %s, expected %s", what, got, want_order);
}

static void directed(void) {
    const char* abcd = "fn a -> int = 1\n\nfn b -> int = 2\n\nfn c -> int = 3\n\nfn d -> int = 4\n";
    char        hx[65];
    char        hy[65];
    char        first[65];
    /* each side adds three at the end: each side's three together, the
     * lower head's first, one commit both ways */
    branch("fn a -> int = 1\n\nfn b -> int = 2\n");
    put_x("sx", "fn p -> int = 5\n\nfn q -> int = 6\n\nfn r -> int = 7\n");
    put_x("sy", "fn u -> int = 8\n\nfn v -> int = 9\n\nfn w -> int = 10\n");
    commit_both();
    hex_of(dir_kx, hx);
    hex_of(dir_ky, hy);
    expect(graph_merge(&ga, "x", hy, NULL), 0, "the merge of two runs");
    hex_of(ga.last, first);
    order_is(
        "x",
        memcmp(dir_kx, dir_ky, 32) < 0 ? "a1 b2 p5 q6 r7 u8 v9 w10" : "a1 b2 u8 v9 w10 p5 q6 r7",
        "two runs added at the end");
    expect(graph_merge(&ga, "y", hx, NULL), 0, "the merge of two runs the other way");
    hex_of(ga.last, hx);
    need(strcmp(first, hx) == 0, "two runs merged both ways are one commit");
    /* one side moves a definition the other edits: the edit in the new place */
    branch(abcd);
    expect(graph_place(&ga, "sx", "x.a", "c"), 0, "a place");
    put_x("sy", "fn a -> int = 11\n");
    commit_both();
    hex_of(dir_ky, hy);
    expect(graph_merge(&ga, "x", hy, NULL), 0, "a move and an edit");
    order_is("x", "b2 c3 a11 d4", "a move and an edit");
    /* the price: an entry put after one the other side moved stays */
    branch("fn a -> int = 1\n\nfn b -> int = 2\n\nfn c -> int = 3\n");
    expect(graph_place(&ga, "sx", "x.a", "c"), 0, "a move to the end");
    expect(graph_put(&ga, "sy", "x", "fn z -> int = 9\n", 16, "a"), 0, "a put after a");
    commit_both();
    hex_of(dir_ky, hy);
    expect(graph_merge(&ga, "x", hy, NULL), 0, "a move and a put after it");
    order_is("x", "z9 b2 c3 a1", "a put after an entry moved away");
    /* one definition edited differently: a conflict by name; a session
     * aborted takes its conflicts with it */
    branch(abcd);
    put_x("sx", "fn b -> int = 20\n");
    put_x("sy", "fn b -> int = 21\n");
    commit_both();
    hex_of(dir_ky, hy);
    expect(graph_merge(&ga, "x", hy, NULL), 1, "two edits of one definition");
    expect(graph_merge(&ga, "x", hy, "mg"), 3, "two edits into a session");
    want_n = 0;
    want_add("both", 0, "x.b");
    conflicts_are("mg");
    order_is("mg", "a1 b20 c3 d4", "the session holds ours");
    expect(graph_abort(&ga, "mg"), 0, "the merge session's abort");
    expect(graph_open(&ga, "x", "mg"), 0, "a session of the name again");
    want_n = 0;
    conflicts_are("mg");
    expect(graph_merge(&ga, "mg", "main", NULL), 2, "a merge into a session's name");
    /* a comment changed on one side of a namespace the other deleted: the
     * namespace gone from the merge, its conflict kept so by a delete */
    branch("-- about x\n\nfn a -> int = 1\n");
    expect(graph_delete(&ga, "sx", "x.a"), 0, "a delete");
    expect(graph_delete(&ga, "sx", "x"), 0, "the namespace's delete");
    const char* changed = "-- about x, changed\n\nfn a -> int = 1\n";
    expect(
        graph_replace_all(&ga, "sy", "x", changed, (uint32_t)strlen(changed)),
        0,
        "the comment changed");
    commit_both();
    hex_of(dir_ky, hy);
    expect(graph_merge(&ga, "x", hy, "mg"), 3, "a comment against a deleted namespace");
    want_n = 0;
    want_add("deleted", 1, "x");
    conflicts_are("mg");
    expect(graph_delete(&ga, "mg", "x"), 0, "a delete of the namespace the session does not hold");
    want_n = 0;
    conflicts_are("mg");
    expect(
        graph_commit(&ga, "mg", "merged", "graphtest"), 0, "the merge kept without the namespace");
    /* A deleted target stays absolute, even beside a nearer name. */
    branch(abcd);
    expect(graph_delete(&ga, "sx", "x.a"), 0, "a delete");
    const char nearer[] = "fn a -> int = 9\n";
    const char caller[] = "fn e -> int = a ()\n";
    expect(graph_put(&ga, "sx", "x.mine", nearer, sizeof nearer - 1, NULL), 0, "a nearer a");
    expect(graph_put(&ga, "sy", "x.mine", caller, sizeof caller - 1, NULL), 0, "a caller of x.a");
    commit_both();
    hex_of(dir_ky, hy);
    expect(graph_merge(&ga, "x", hy, NULL), 0, "merge a caller of a deleted target");
    expect(read_lines(READ_SHOW, "x", "x.mine.e", 0, serial_a), 0, "read the caller");
    need(strstr(serial_a, "@x.a") != NULL, "keep the missing name absolute");
    expect(read_lines(READ_HASH, "x", "x.mine.e", 0, serial_a), 1, "check the caller");
    need(
        strstr(serial_a, "E007 x.mine.e:1 Unresolved @x.a") != NULL, "diagnose the missing target");
    /* a bare name the merge reads otherwise: rebound */
    branch("fn a -> int = 1\n");
    expect(
        graph_put(&ga, "sx", "", "fn push xs ref buffer int, x int = { }\n", 39, NULL),
        0,
        "a push");
    put_x("sy", "fn grow = { var v = buffer int; push v 1 }\n");
    commit_both();
    hex_of(dir_ky, hy);
    expect(graph_merge(&ga, "x", hy, "mg"), 3, "a rebound name");
    want_n = 0;
    want_add("rebound", 0, "x.grow");
    conflicts_are("mg");
}

/* A put of a definition that exists changes it where it stands and
 * deletes nothing; a replace-all of one definition deletes the others and
 * names them; a replace-all refused deletes nothing and names nothing. */
static void deleted_case(void) {
    const char* abc = "fn a -> int = 1\n\nfn b -> int = 2\n\nfn c -> int = 3\n";
    const char* b = "fn b -> int = 20\n";
    const char* twice = "fn b -> int = 2\n\nfn b -> int = 3\n";
    const char* bd = "fn b -> int = 21\n\nfn d -> int = 4\n";
    store_new(&kv_a, buf_a, &ga, 1);
    expect(graph_open(&ga, "main", "w"), 0, "the deleted case's session");
    write_says(0, "w", "x", abc, (int)strlen(abc), 0, "", "a put of three");
    write_says(0, "w", "x", b, (int)strlen(b), 0, "", "a put of b");
    order_is("w", "a1 b20 c3", "a put of b changes it in place");
    write_says(1, "w", "x", twice, (int)strlen(twice), 1, "", "a replace-all of b twice");
    order_is("w", "a1 b20 c3", "a replace-all refused");
    write_says(1, "w", "x", b, (int)strlen(b), 0, "deleted: a, c\n", "a replace-all of b alone");
    order_is("w", "b20", "a replace-all of b alone");
    write_says(1, "w", "x", bd, (int)strlen(bd), 0, "", "a replace-all that deletes nothing");
    order_is("w", "b21 d4", "a replace-all that deletes nothing");
}

/* ---- the refs meeting (docs/source.md 5, acceptance 4) --------------------------------- */

/* A store made a graph's with the hash key given: two Gardens' graphs are
 * one tree when their keys are one (docs/kvts.md 1, "Identity"). */
static void garden_new(
    struct kv* s, uint8_t* buf, struct graph* g, const uint8_t key[32], uint64_t replica) {
    memset(buf, 0, (size_t)CAPACITY * KV_BLOCK_SIZE);
    need(kv_open(s, buf, 1, CAPACITY, 1, 0) == 0, "a Garden's store opens");
    graph_attach(g, s, work_of(g), now_ms, &log_out, &log_err);
    need(graph_make(g, key, replica) == 0, "a Garden's store is made a graph's");
}

/* src's tree pulled into dst's as the replicator lands a pull (docs/kvr.md
 * 5): every entry src has that dst has not, or has with a lower clock, or
 * the lower hash at an equal one, written with src's clock. */
static void pull(struct graph* dst, struct graph* src) {
    struct kvt_info   info;
    struct kvt_cursor c;
    int64_t           r = kv_begin_read(src->s, 0);
    need(r >= 0 && kvt_info(&src->t, r, &info) == 0, "a pull reads its source");
    int64_t w = kvt_begin_merge(&dst->t, 0, now_ms, info.meta.clock);
    need(w >= 0, "a pull begins its merge");
    uint32_t taken = 0;
    for (int64_t k = kvt_seek(&src->t, r, &c, NULL, 0); k == 0; k = kvt_next(&src->t, &c)) {
        struct kvt_entry e;
        int              has = kvt_get(&dst->t, w, c.key, c.key_len, &e) >= 0;
        if (has
            && (e.clock > c.e.clock || (e.clock == c.e.clock && memcmp(e.hash, c.e.hash, 32) >= 0)))
        {
            continue;
        }
        need(
            kvt_put_clocked(
                &dst->t, w, c.key, c.key_len, c.e.value, c.e.value_len, c.e.clock, c.e.tombstone)
                >= 0,
            "a pull writes an entry");
        taken++;
    }
    need(kvt_commit(&dst->t, w) >= 0, "a pull commits");
    kv_end_read(src->s, r);
    dst->changed = 1;
    (void)taken;
}

/* The replica's own ref of main, zero for none. */
static void main_of(struct graph* g, uint8_t out[32]) {
    need(graph_begin(g), "a reader of the refs");
    int r = graph_ref_get(g, g->r0, "main", out);
    need(r >= 0, "main reads");
    if (r == 0) {
        memset(out, 0, 32);
    }
    graph_end(g, 0);
}

static int heads_one(void) {
    uint8_t a[32];
    uint8_t b[32];
    main_of(&ga, a);
    main_of(&gb, b);
    return memcmp(a, b, 32) == 0 && memcmp(a, graph_zero_hash, 32) != 0;
}

/* Both ways and a meet on each side, as two linked Gardens do. */
static void link_meet(int want_a, int want_b, const char* what) {
    pull(&gb, &ga);
    pull(&ga, &gb);
    expect(graph_meet(&ga), want_a, what);
    expect(graph_meet(&gb), want_b, what);
}

static void put_on(struct graph* g, const char* session, const char* t) {
    expect(graph_put(g, session, "x", t, (uint32_t)strlen(t), NULL), 0, "a Garden's put");
}

static void meet_case(void) {
    uint8_t        key[32];
    uint8_t        ha[32];
    uint8_t        hb[32];
    struct session s;
    for (uint32_t i = 0; i < 32; i++) {
        key[i] = (uint8_t)(7 * i + 1);
    }
    garden_new(&kv_a, buf_a, &ga, key, 1);
    garden_new(&kv_b, buf_b, &gb, key, 2);
    /* a's main, which b has not: b's is made by a fast-forward */
    expect(graph_open(&ga, "main", "w"), 0, "a's session");
    {
        const char* t = "fn a -> int = 1\n\nfn b -> int = 2\n";
        expect(graph_replace_all(&ga, "w", "x", t, (uint32_t)strlen(t)), 0, "a's text");
    }
    expect(graph_commit(&ga, "w", "base", "graphtest"), 0, "a's first commit");
    pull(&gb, &ga);
    expect(graph_meet(&gb), 0, "b meets a's main");
    need(heads_one(), "b's main is a's after a fast-forward");
    /* a commit on each, of different definitions: one head on both, the
     * automatic commit, which both make alike (acceptance 4) */
    expect(graph_open(&gb, "main", "w"), 0, "b's session");
    put_on(&ga, "w", "fn a -> int = 10\n");
    put_on(&gb, "w", "fn b -> int = 20\n");
    expect(graph_commit(&ga, "w", "a's", "graphtest"), 0, "a's commit");
    expect(graph_commit(&gb, "w", "b's", "graphtest"), 0, "b's commit");
    link_meet(0, 0, "a clean meet");
    need(heads_one(), "one head on both after a commit on each");
    order_is("main", "a10 b20", "the merge holds both commits");
    link_meet(0, 0, "a meet of one head");
    need(heads_one(), "one head stays one");
    /* both change a: each side's merge session merge-main, the heads apart */
    expect(graph_abort(&ga, "w"), 0, "a's session dropped");
    expect(graph_abort(&gb, "w"), 0, "b's session dropped");
    expect(graph_open(&ga, "main", "w"), 0, "a's session again");
    expect(graph_open(&gb, "main", "w"), 0, "b's session again");
    put_on(&ga, "w", "fn a -> int = 100\n");
    put_on(&gb, "w", "fn a -> int = 200\n");
    expect(graph_commit(&ga, "w", "a's", "graphtest"), 0, "a's conflicting commit");
    expect(graph_commit(&gb, "w", "b's", "graphtest"), 0, "b's conflicting commit");
    link_meet(3, 3, "a meet that conflicts");
    need(!heads_one(), "a conflict leaves the heads apart");
    need(graph_begin(&ga) && graph_session_get(&ga, "merge-main", &s) == 1, "a's merge-main");
    need(memcmp(s.other, graph_zero_hash, 32) != 0, "a's merge-main holds a merge");
    graph_end(&ga, 0);
    main_of(&ga, ha);
    link_meet(0, 0, "a meet while merge-main waits");
    main_of(&ga, hb);
    need(memcmp(ha, hb, 32) == 0, "a waiting merge session keeps its ref as it was");
    /* each side resolves alike: one head again */
    put_on(&ga, "merge-main", "fn a -> int = 300\n");
    put_on(&gb, "merge-main", "fn a -> int = 300\n");
    expect(graph_commit(&ga, "merge-main", "resolved", "graphtest"), 0, "a's resolution");
    expect(graph_commit(&gb, "merge-main", "resolved", "graphtest"), 0, "b's resolution");
    link_meet(0, 0, "a meet of two resolutions");
    need(heads_one(), "one head after both resolve");
    order_is("main", "a300 b20", "the resolution");
    /* a meet after that drops the merge session the commit left */
    put_on(&ga, "w", "fn b -> int = 21\n");
    expect(graph_commit(&ga, "w", "a's again", "graphtest"), 0, "a's commit after the resolution");
    link_meet(0, 0, "a meet after the resolution");
    need(heads_one(), "one head after a merge-main's commit");
    need(
        graph_begin(&gb) && graph_session_get(&gb, "merge-main", &s) == 0,
        "b's idle merge-main was dropped");
    graph_end(&gb, 0);
    /* The next update deletes a function as the other Garden adds a caller.
     * Both replicas record the same merge. Only checking needs the function. */
    expect(graph_open(&ga, "main", "remove"), 0, "delete on a");
    expect(graph_open(&gb, "main", "add"), 0, "add on b");
    expect(graph_delete(&ga, "remove", "x.b"), 0, "remove x.b");
    put_on(&gb, "add", "fn main = exit (b ())\n");
    expect(graph_commit(&ga, "remove", "remove", ""), 0, "commit delete");
    expect(graph_commit(&gb, "add", "add", ""), 0, "commit caller");
    link_meet(0, 0, "merge the missing reference");
    need(heads_one(), "same merge with a missing reference");
    expect(graph_check(&ga, "main"), 1, "a sees the missing target");
    expect(graph_check(&gb, "main"), 1, "b sees the missing target");
    expect(graph_hash(&gb, "main", "x.a"), 0, "independent definition still checks");
    /* a ref's name of 59 bytes is refused: merge- and it would name no session */
    expect(
        graph_open(&ga, "abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghi", "v"),
        2,
        "a 59-byte ref");
    dprintf(
        err_fd,
        "graphtest: the refs meeting: a fast-forward, a commit on each side to one head, a "
        "conflict on both sides, its resolution, the cap on a ref's name\n");
}

static void source_hash(const char* where, const char* name, uint8_t hash[32]) {
    struct into buf = { serial_a, 0 };
    struct out  sink = { into_write, &buf };
    ga.out = &sink;
    expect(graph_hash(&ga, where, name), 0, "source hash");
    ga.out = &log_out;
    need(buf.len > 64 && serial_a[64] == ' ', "source and code hashes printed");
    serial_a[64] = 0;
    need(graph_unhex(serial_a, hash), "source hash reads");
}

static void child_hash(const uint8_t parent[32], const char* name, uint8_t hash[32]) {
    const uint8_t*   bytes;
    uint32_t         len;
    struct ns_object ns;
    need(
        graph_object_get(&ga, ga.r0, parent, KIND_NS, &bytes, &len)
            && graph_ns_parse(&ga, bytes, len, &ns, name),
        "read stored namespace");
    struct ns_item it;
    uint32_t       off = ns.children_off;
    for (uint32_t i = 0; i < ns.children; i++, off += it.size) {
        need(graph_item_at(bytes, len, off, 1, &it), "read child");
        if (strlen(name) == it.name_len && !memcmp(name, it.name, it.name_len)) {
            memcpy(hash, it.hash, 32);
            return;
        }
    }
    need(0, "missing child %s", name);
}

/* The transports are independent. Queue wire bytes and deliver on the next
 * turn, as on the peer port. Only the receiver knows which hashes it lacks. */
struct pong_link {
    struct share_stream stream;
    uint8_t             bytes[16384];
    uint32_t            size;
    struct share_peer*  to;
};
static struct share_peer      author, recipient;
static struct pong_link       to_author, to_recipient;
static struct share_inventory closure;
static FILE*                  transcript;

static void* pong_reserve(void* arg, enum share_buffer which, uint32_t size) {
    static void* buffers[2][SHARE_RECORD + 1];
    void**       buffer = &buffers[arg == &to_author][which];
    free(*buffer);
    *buffer = malloc(size);
    return *buffer;
}

static int pong_send(void* arg, const uint8_t* frame, uint32_t size) {
    struct pong_link* link = arg;
    uint8_t           wire[SHARE_WIRE_MAX];
    uint32_t          n = share_encode(frame, size, wire);
    need(n && n <= sizeof link->bytes - link->size, "Pong wire queue fits");
    memcpy(link->bytes + link->size, wire, n);
    link->size += n;
    if (transcript) {
        fprintf(transcript, "%c ", link == &to_author ? '>' : '<');
        for (uint32_t i = 0; i < size; i++)
            fprintf(transcript, "%02x", frame[i]);
        fputc('\n', transcript);
    }
    return 1;
}

static int pong_receive(void* arg, const uint8_t* frame, uint32_t size) {
    need(share_frame(arg, frame, size), "valid Pong frame %u", frame[1]);
    return 1;
}

static void deliver(struct pong_link* link, uint32_t n) {
    need(n <= link->size, "queued wire bytes");
    for (uint32_t i = 0; i < n; i++)
        share_feed(&link->stream, link->bytes + i, 1, pong_receive, link->to);
    memmove(link->bytes, link->bytes + n, link->size - n);
    link->size -= n;
}

static int closed_link(void* arg, const uint8_t* frame, uint32_t size) {
    (void)arg;
    (void)frame;
    (void)size;
    return 0;
}

static void transfer(uint64_t id, uint8_t root[32], int cut) {
    need(share_fetch(&recipient, id, root), "request source by hash");
    deliver(&to_author, to_author.size);
    deliver(&to_recipient, to_recipient.size);
    deliver(&to_author, to_author.size);
    if (cut) {
        uint32_t n = 1;
        while (n < to_recipient.size && to_recipient.bytes[n] != 0xc0)
            n++;
        need(n + 20 < to_recipient.size, "cut inside second pack");
        deliver(&to_recipient, n + 20);
        /* The Mac can retain a suffix over reconnect. Leave only the last
         * complete (now stale) END after the cut. */
        memmove(to_recipient.bytes, to_recipient.bytes + to_recipient.size - 14, 14);
        to_recipient.size = 14;
    } else {
        deliver(&to_recipient, to_recipient.size);
        need(
            !recipient.fetching && graph_begin(&gb) && share_pinned(&gb, root, SHARE_INSTALLED),
            "installed");
        graph_end(&gb, 0);
    }
    dprintf(
        err_fd,
        "graphtest: source pack %llu: %u objects, %u encoded object bytes\n",
        (unsigned long long)id,
        recipient.objects,
        recipient.bytes);
}

static void pong_build(const uint8_t hash[32], const char* path, uint8_t result[32]) {
    char name[DEF_STR_MAX];
    need(
        graph_begin(&gb) && share_pinned(&gb, hash, SHARE_INSTALLED)
            && share_walk(&gb, hash, &closure, name) == SHARE_OK && closure.count == 10
            && check_begin(gb.ck, &gb.u) == 0,
        "read private offline closure");
    struct into buf = { serial_b, 0 };
    struct out  sink = { into_write, &buf };
    expect(run_program(gb.ck, build_passes, name, 1, &sink), 0, "build offline Pong");
    need(buf.len > 0, "compiler emitted Pong");
    sha256(serial_b, buf.len, result);
    FILE* file = fopen(path, "w");
    need(
        file && fwrite(serial_b, 1, buf.len, file) == buf.len && fclose(file) == 0,
        "save the offline build for the guest run");
    graph_end(&gb, 0);
}

static void pong_case(void) {
    static const char* const files[][2] = {
        { "sys", "type InputRecord = rec key int" },
        { "sys.wgpu", "fn createinstance -> int = 8" },
        { "app.pong.render", "fn frame -> int = sys.wgpu.createinstance ()" },
        { "app.pong",
          "fn handleinput -> int = { let e = sys.InputRecord { key = 1 }\n return e.key }" },
        { "app.pong", "fn main = exit (render.frame () + handleinput ())" },
        { "app.pong", "fn unused -> int = 99" },
    };
    uint8_t key[32] = { 42 };
    garden_new(&kv_a, buf_a, &ga, key, 1);
    garden_new(&kv_b, buf_b, &gb, key, 2);
    author = (struct share_peer){
        .g = &ga, .send = pong_send, .reserve = pong_reserve, .arg = &to_recipient
    };
    recipient = (struct share_peer){
        .g = &gb, .send = pong_send, .reserve = pong_reserve, .arg = &to_author
    };
    to_recipient.to = &recipient;
    to_author.to = &author;
    expect(graph_open(&gb, "main", "mine"), 0, "recipient session");
    const char local[] = "fn local -> int = 17";
    expect(graph_put(&gb, "mine", "", local, sizeof local - 1, NULL), 0, "recipient source");
    expect(graph_commit(&gb, "mine", "Mine", ""), 0, "recipient main");
    uint8_t authored[32], after[32];
    need(graph_begin(&gb) && kvt_root_hash(&gb.t, gb.r0, authored) == 0, "authored root");
    graph_end(&gb, 0);
    expect(graph_open(&ga, "main", "pong"), 0, "open Pong");
    for (uint32_t i = 0; i < sizeof files / sizeof files[0]; i++) {
        expect(
            graph_put(&ga, "pong", files[i][0], files[i][1], (uint32_t)strlen(files[i][1]), NULL),
            0,
            "write Pong");
    }
    uint8_t main[2][32], input[2][32], frame[2][32], compiled[2][32], original[32];
    uint8_t pong[2][32], render[2][32], sys[2][32];
    char    first[65];
    for (uint32_t v = 0; v < 2; v++) {
        if (v) {
            const char* edit =
                "fn handleinput -> int = { let e = sys.InputRecord { key = 2 }\n return e.key }";
            expect(
                graph_put(&ga, "pong", "app.pong", edit, (uint32_t)strlen(edit), NULL),
                0,
                "edit input");
        }
        expect(graph_commit(&ga, "pong", "Pong", ""), 0, "commit Pong");
        if (!v) {
            graph_hex(ga.last, first);
        }
        source_hash("main", "app.pong.main", main[v]);
        source_hash("main", "app.pong.handleinput", input[v]);
        source_hash("main", "app.pong.render.frame", frame[v]);
        struct where w;
        uint8_t      app[32];
        need(graph_begin(&ga) && graph_where_get(&ga, "main", &w), "read committed namespaces");
        child_hash(w.root, "app", app);
        child_hash(app, "pong", pong[v]);
        child_hash(pong[v], "render", render[v]);
        child_hash(w.root, "sys", sys[v]);
        graph_end(&ga, 0);
        need(
            share_pin(&ga, main[v], SHARE_PUBLISHED, &closure) == SHARE_OK,
            "publish verified root");
        if (!v) {
            transfer(1, main[v], 1);
            need(recipient.objects == 4, "four complete objects before cut");
            uint32_t removed;
            need(
                share_collect(&gb, &closure, &removed) && !removed,
                "pending inventory survives collection");
            transfer(2, main[v], 0);
            need(recipient.objects == 6, "resume sends only the six missing payloads");
            need(
                share_drop(&recipient, main[v]) && share_collect(&gb, &closure, &removed)
                    && removed == 10,
                "cold cache");
            transcript = fopen(PACK, "w");
            need(transcript != NULL, "open wire fixture");
        }
        transfer(3 + v, main[v], 0);
        need(recipient.objects == (v ? 3u : 10u), "cold and edited counts");
    }
    need(
        memcmp(main[0], main[1], 32) && memcmp(input[0], input[1], 32)
            && !memcmp(frame[0], frame[1], 32),
        "only input and its callers change");
    need(
        memcmp(pong[0], pong[1], 32) && !memcmp(render[0], render[1], 32)
            && !memcmp(sys[0], sys[1], 32),
        "Pong changes and its render and system subtrees stay shared");
    source_hash(first, "app.pong.main", original);
    need(!memcmp(original, main[0], 32), "old namespace still pins original main");
    need(fclose(transcript) == 0, "write codec fixture");
    FILE* actual = fopen(PACK, "r");
    FILE* expected = fopen("lang/test/source-pack-v2.hex", "r");
    need(actual && expected, "read public codec fixture");
    int ch;
    do {
        ch = fgetc(expected);
        need(ch == fgetc(actual), "frame contract matches fixture");
    } while (ch != EOF);
    need(
        !ferror(expected) && !ferror(actual) && !fclose(expected) && !fclose(actual),
        "fixture read");
    transcript = NULL;
    pong_build(main[1], PONG[1], compiled[1]);
    pong_build(main[0], PONG[0], compiled[0]);
    /* A pending offer can mention a pinned root but omit its dependencies.
     * Both versions must still be traced, including their shared frame. */
    struct share_entry entry;
    memcpy(entry.hash, main[0], 32);
    struct share_inventory partial = { .entries = &entry, .count = 1 };
    uint32_t               removed;
    struct kv_stat         before, now;
    need(share_pending(&gb, &partial), "pending root without dependencies");
    kv_stat(gb.s, &before);
    need(share_collect(&gb, &closure, &removed) && !removed, "pending cannot mask pinned edges");
    kv_stat(gb.s, &now);
    need(before.txn == now.txn, "empty sweep leaves the store unchanged");
    /* Failed attempts leave previously installed pins intact. */
    uint8_t bogus[32] = { 1 }, bad[64] = { 2, SHARE_OFFER };
    need(share_fetch(&recipient, 5, bogus), "request absent root");
    put64(bad + 2, 5);
    put32(bad + SHARE_HEADER, 1);
    memcpy(bad + SHARE_HEADER + 8, bogus, 32);
    put32(bad + SHARE_HEADER + 40, KVT_VALUE_MAX + 1);
    need(
        !share_frame(&recipient, bad, SHARE_HEADER + 44) && !recipient.fetching,
        "refuse over-limit object");
    need(share_fetch(&recipient, 6, bogus), "fresh request");
    put32(bad + SHARE_HEADER + 40, 2);
    put64(bad + 2, 5);
    need(
        share_frame(&recipient, bad, SHARE_HEADER + 44) == SHARE_HANDLED, "ignore stale inventory");
    put64(bad + 2, 6);
    need(share_frame(&recipient, bad, SHARE_HEADER + 44) == SHARE_RECEIVED, "offer missing object");
    bad[1] = SHARE_PACK;
    put32(bad + SHARE_HEADER, 2);
    bad[SHARE_HEADER + 4] = KIND_DEF;
    bad[SHARE_HEADER + 5] = '\n';
    need(
        !share_frame(&recipient, bad, SHARE_HEADER + 6) && !recipient.fetching,
        "refuse incorrect hash");
    need(share_fetch(&recipient, 7, bogus), "retry after bad data");
    put64(bad + 2, 7);
    bad[1] = SHARE_END;
    need(!share_frame(&recipient, bad, SHARE_HEADER), "refuse incomplete inventory");
    need(graph_begin(&gb) && !share_pinned(&gb, bogus, SHARE_INSTALLED), "never installed");
    graph_end(&gb, 0);
    to_author.size = 0;
    need(share_fetch(&recipient, 8, main[0]), "begin another attempt");
    deliver(&to_author, to_author.size);
    deliver(&to_recipient, to_recipient.size);
    deliver(&to_author, to_author.size);
    need(share_drop(&recipient, main[0]), "cancel after selection");
    deliver(&to_recipient, to_recipient.size);
    need(
        graph_begin(&gb) && !share_pinned(&gb, main[0], SHARE_INSTALLED),
        "queued end did not reinstall");
    graph_end(&gb, 0);
    recipient.send = closed_link;
    need(!share_fetch(&recipient, 9, bogus) && !recipient.fetching, "failed send ends attempt");
    recipient.send = pong_send;
    need(share_fetch(&recipient, 10, bogus), "new fetch after send failure");
    bad[0] = 1;
    put64(bad + 2, 10);
    need(
        !share_frame(&recipient, bad, SHARE_HEADER) && !recipient.fetching,
        "invalid response ends attempt");
    to_author.size = 0;
    need(share_fetch(&recipient, 11, main[1]), "request a published root");
    deliver(&to_author, to_author.size);
    deliver(&to_recipient, to_recipient.size);
    need(share_drop(&author, main[1]), "withdraw publication after offer");
    deliver(&to_author, to_author.size);
    uint8_t refusal[SHARE_HEADER] = { 2, SHARE_REFUSED }, wire[SHARE_WIRE_MAX];
    put64(refusal + 2, 11);
    uint32_t n = share_encode(refusal, sizeof refusal, wire);
    need(
        to_recipient.size == n && !memcmp(wire, to_recipient.bytes, n)
            && share_frame(&recipient, refusal, sizeof refusal) && !recipient.fetching,
        "withdrawn offer ends the remote attempt with REFUSED");
    to_recipient.size = 0;
    need(share_fetch(&recipient, 12, main[0]), "receive old pin again");
    deliver(&to_author, to_author.size);
    deliver(&to_recipient, to_recipient.size);
    deliver(&to_author, to_author.size);
    need(
        share_pin(&gb, main[0], SHARE_PUBLISHED, &closure) == SHARE_OK,
        "publish cached root before END");
    deliver(&to_recipient, to_recipient.size);
    need(
        graph_begin(&gb) && share_pinned(&gb, main[0], SHARE_INSTALLED)
            && share_pinned(&gb, main[0], SHARE_PUBLISHED),
        "both independent pins took");
    graph_end(&gb, 0);
    need(share_drop(&recipient, main[0]), "drop both pins");
    /* A compacted copy has the same roots. An older collector can keep
     * the entry object (e.g. pending) and remove only a dependency. */
    need(
        share_pin(&gb, main[0], SHARE_ON_DEMAND, &closure) == SHARE_OK && closure.count > 1,
        "retain an offline run");
    uint8_t dependency[33] = { 'o' };
    memcpy(dependency + 1, closure.entries[1].hash, 32);
    closure.count = 0;
    need(kv_compact(gb.s) >= 0, "compact the checked run");
    kv_stat(gb.s, &before);
    need(!share_restore_runs(&gb, &closure) && !closure.count, "reopen without a walk");
    kv_stat(gb.s, &now);
    need(before.txn == now.txn, "reopening is read only");
    need(
        kv_begin_write(gb.s, 1) >= 0 && !kv_del(gb.s, KV_WRITER, dependency, sizeof dependency)
            && kv_commit(gb.s, KV_WRITER) >= 0 && !share_restore_runs(&gb, &closure)
            && graph_begin(&gb) && !share_pinned(&gb, main[0], SHARE_ON_DEMAND),
        "a missing dependency invalidates the run after downgrade");
    graph_end(&gb, 0);
    const uint8_t* payload;
    need(graph_begin(&ga), "read the original dependency");
    int length = share_lookup(&ga, dependency + 1, &payload);
    need(
        length > 0 && share_cache(&gb, dependency + 1, payload, (uint32_t)length),
        "fetch the dependency again");
    graph_end(&ga, 0);
    /* A valid, unrelated object can satisfy its own advertised hash.
     * The pending set still has to equal the closure of the requested root. */
    struct share_inventory offered;
    struct share_entry     saved[11];
    need(
        graph_begin(&gb) && share_walk(&gb, main[0], &offered, (char[DEF_STR_MAX]){ 0 }) == SHARE_OK
            && offered.count == 10,
        "old graph");
    memcpy(saved, offered.entries, offered.count * sizeof *saved);
    offered.entries = saved;
    graph_end(&gb, 0);
    memcpy(recipient.root, main[0], 32);
    recipient.receive.assets.count = 1;
    need(
        share_pending(&gb, &offered) && !share_install_received(&recipient),
        "an advertised asset outside the reconstructed closure cannot install a root");
    memcpy(offered.entries[offered.count++].hash, main[1], 32);
    need(
        share_pending(&gb, &offered) && !share_install_received(&recipient),
        "extra inventory entry cannot install a root");
    need(
        share_drop(&recipient, main[0]) && share_collect(&gb, &closure, &removed) && removed == 3,
        "remove only the old objects");
    pong_build(main[1], PONG[1], compiled[1]);
    need(memcmp(compiled[0], compiled[1], 32), "two offline builds emit different programs");
    need(
        graph_begin(&gb) && kvt_root_hash(&gb.t, gb.r0, after) == 0 && !memcmp(authored, after, 32),
        "fetch, build, and collection preserve the entire authored tree");
    graph_end(&gb, 0);
    /* An old collector left run pins alone while sweeping objects. It
     * could also allocate every legacy slot without seeing a run pin. */
    uint8_t run_key[33] = { 'q' }, legacy_key[33] = { 'p' }, version = 1;
    memcpy(run_key + 1, main[0], 32);
    need(
        kv_begin_write(gb.s, 1) >= 0
            && kv_put(gb.s, KV_WRITER, run_key, sizeof run_key, &version, 1) == 0
            && kv_commit(gb.s, KV_WRITER) >= 0,
        "old collection left a run pin without its closure");
    expect(share_restore_runs(&gb, &closure), 0, "reconcile the missing closure");
    need(
        graph_begin(&gb) && !share_pinned(&gb, main[0], SHARE_ON_DEMAND),
        "a run can fetch the collected closure again");
    graph_end(&gb, 0);

    /* An intermediate reader knows q but can sweep a larger run. */
    run_key[0] = 'r';
    version = 2;
    need(
        kv_begin_write(gb.s, 1) >= 0
            && kv_put(gb.s, KV_WRITER, run_key, sizeof run_key, &version, 1) == 0
            && kv_commit(gb.s, KV_WRITER) >= 0 && graph_begin(&gb)
            && share_pinned(&gb, main[0], SHARE_ON_DEMAND),
        "recognize the version 2 run pin");
    graph_end(&gb, 0);
    need(
        !share_restore_runs(&gb, &closure) && graph_begin(&gb)
            && !share_pinned(&gb, main[0], SHARE_ON_DEMAND),
        "reconcile a large run after downgrade");
    graph_end(&gb, 0);
    run_key[0] = 'q';
    version = 1;

    /* main[1] is the existing installed pin. Move it to a run-only pin,
     * then populate the 16 slots an older system allowed independently. */
    memcpy(run_key + 1, main[1], 32);
    memcpy(legacy_key + 1, main[1], 32);
    need(
        kv_begin_write(gb.s, 1) >= 0 && kv_del(gb.s, KV_WRITER, legacy_key, sizeof legacy_key) == 0
            && kv_put(gb.s, KV_WRITER, run_key, sizeof run_key, &version, 1) == 0,
        "retain the available closure for on-demand use");
    for (unsigned i = 0; i < SHARE_PINS_MAX; i++) {
        memset(legacy_key + 1, (int)i, 32);
        need(
            kv_put(gb.s, KV_WRITER, legacy_key, sizeof legacy_key, &version, 1) == 0,
            "old system fills a slot");
    }
    need(
        kv_commit(gb.s, KV_WRITER) >= 0 && !share_restore_runs(&gb, &closure),
        "reconcile with the full legacy table");
    struct share_roots restored;
    need(
        graph_begin(&gb) && share_roots(&gb, &restored) && restored.count == SHARE_PINS_MAX
            && !share_pinned(&gb, main[1], SHARE_ON_DEMAND),
        "all legacy pins keep their slots");
    graph_end(&gb, 0);
    uint8_t pin_key[33] = { 'p' };
    memcpy(pin_key + 1, main[1], 32);
    const uint8_t invalid_flags[] = { 0, 4, 5 };
    for (size_t i = 0; i < sizeof invalid_flags; i++) {
        need(
            kv_begin_write(gb.s, 1) >= 0
                && kv_put(gb.s, KV_WRITER, pin_key, sizeof pin_key, &invalid_flags[i], 1) == 0
                && kv_commit(gb.s, KV_WRITER) >= 0,
            "set invalid pin flags");
        expect(share_list_installed(&gb), 2, "refuse invalid installed-pin flags");
    }
    dprintf(err_fd, "graphtest: both Pong roots built offline from their reachable source\n");
}

/* Transfer a file whose first declaration is the second member of a
 * recursive group. A traversal order alone cannot recover this file. */
static void namespace_case(void) {
    uint8_t key[32] = { 52 }, ns[32], play[32], extra[32], secret[32];
    garden_new(&kv_a, buf_a, &ga, key, 1);
    garden_new(&kv_b, buf_b, &gb, key, 2);
    author = (struct share_peer){
        .g = &ga, .send = pong_send, .reserve = pong_reserve, .arg = &to_recipient
    };
    recipient = (struct share_peer){
        .g = &gb, .send = pong_send, .reserve = pong_reserve, .arg = &to_author
    };
    to_author = (struct pong_link){ .to = &author };
    to_recipient = (struct pong_link){ .to = &recipient };
    const char file[] =
        "-- Weather\n\ntype Q = rec n opt link P, v int\n\n-- Screen\n\n"
        "fn main = exit FOO\n\n-- Kept\nconst FOO int = 123\n"
        "type P = rec n opt link Q, v int\nfn unused -> int = 9\n";
    const char sibling[] = "fn secret -> int = 10\n";
    expect(graph_open(&ga, "main", "weather"), 0, "open Weather");
    expect(graph_replace_all(&ga, "weather", "display", file, sizeof file - 1), 0, "display");
    expect(graph_put(&ga, "weather", "mine", sibling, sizeof sibling - 1, NULL), 0, "sibling");
    source_hash("weather", "display.main", play);
    source_hash("weather", "display.unused", extra);
    source_hash("weather", "mine.secret", secret);
    source_hash("weather", "display", ns);
    need(share_pin(&ga, play, SHARE_PUBLISHED, &closure) == SHARE_OK, "publish function");
    transfer(13, play, 0);
    const uint8_t* bytes;
    need(
        recipient.objects == 4 && graph_begin(&gb) && !share_lookup(&gb, extra, &bytes)
            && !share_lookup(&gb, secret, &bytes),
        "only main, FOO and their texts");
    graph_end(&gb, 0);
    need(share_pin(&ga, ns, SHARE_PUBLISHED, &closure) == SHARE_OK, "publish namespace");
    transfer(14, ns, 0);
    need(recipient.objects == 8, "namespace, two selectors, group, two type texts and unused pair");
    uint32_t removed;
    char     name[DEF_STR_MAX];
    need(
        share_drop(&recipient, play) && share_collect(&gb, &closure, &removed) && !removed
            && graph_begin(&gb) && share_snapshot(&gb, ns, &closure, name) == SHARE_OK && !*name
            && !gb.ck->root && closure.count == 12 && share_lookup(&gb, extra, &bytes) > 0
            && !share_lookup(&gb, secret, &bytes),
        "namespace keeps main and unused, excludes sibling");
    const struct file* f = &gb.u.files[0];
    need(gb.u.file_count == 1 && f->src_len < SERIAL, "one source file");
    memcpy(serial_b, gb.u.src + f->src_off, f->src_len);
    serial_b[f->src_len] = 0;
    const char* first = strstr(serial_b, "-- Weather\n\ntype Q");
    const char* screen = strstr(serial_b, "-- Screen\n\nfn main");
    const char* foo = strstr(serial_b, "-- Kept\nconst FOO");
    const char* last = strstr(serial_b, "type P");
    need(
        first && screen && foo && last && first < screen && screen < foo && foo < last,
        "file order, free and attached comments");
    need(
        share_walk(&gb, ns, &closure, name) == SHARE_ERROR
            && share_walk(&gb, play, &closure, name) == SHARE_OK,
        "only the member can be prepared");
    graph_end(&gb, 0);
    uint8_t constant[32];
    source_hash("weather", "display.FOO", constant);
    need(
        share_pin(&gb, constant, SHARE_INSTALLED, &closure) == SHARE_OK && graph_begin(&gb)
            && share_snapshot(&gb, constant, &closure, name) == SHARE_OK
            && !strcmp(name, "display.FOO") && !gb.ck->root && closure.count == 2
            && share_walk(&gb, constant, &closure, name) == SHARE_ERROR,
        "a constant has a name and no program");
    graph_end(&gb, 0);
    struct into buf = { serial_a, 0 };
    struct out  sink = { into_write, &buf };
    gb.out = &sink;
    expect(share_list_installed(&gb), 0, "list programs with a namespace and constant pinned");
    gb.out = &log_out;
    need(!buf.len, "Home offers no launch action for either pin");
    need(
        share_pin(&gb, constant, SHARE_ON_DEMAND, &closure) == SHARE_ERROR
            && share_drop(&recipient, constant),
        "constant never becomes a run pin");
    need(
        share_pin(&gb, ns, SHARE_ON_DEMAND, &closure) == SHARE_ERROR && share_drop(&recipient, ns)
            && share_collect(&gb, &closure, &removed) && removed == 12,
        "namespace never becomes a run pin");
}

/* An untrusted inventory can choose the same hash prefix for every entry.
 * Exercise both bounds without coupling them to the compiler's tree limits. */
static void inventory_case(void) {
    uint8_t key[32] = { 51 }, root[32] = { 1 };
    garden_new(&kv_b, buf_b, &gb, key, 2);
    recipient = (struct share_peer){
        .g = &gb, .send = pong_send, .reserve = pong_reserve, .arg = &to_author
    };
    to_author.size = 0;
    /* An older sender left the pending hashes in offer order. Protect a
     * cached object in the unsorted tail until the next offer replaces it. */
    uint8_t pending = 'f', old[96] = { 1 }, text[] = { KIND_DEF, 'x', '\n' };
    memset(old + 32, 255, 32);
    sha256(text, sizeof text, old + 64);
    uint32_t removed;
    need(
        share_cache(&gb, old + 64, text, sizeof text) && kv_begin_write(gb.s, 1) >= 0
            && kv_put(gb.s, KV_WRITER, &pending, 1, old, sizeof old) == 0
            && kv_commit(gb.s, KV_WRITER) >= 0 && share_collect(&gb, &closure, &removed)
            && !removed,
        "collect with a version 1 pending inventory");
    uint8_t  frame[SHARE_HEADER + 8 + SHARE_BATCH * 36] = { 2, SHARE_OFFER };
    uint8_t* body = frame + SHARE_HEADER;
    for (uint32_t attempt = 1; attempt <= 4; attempt++) {
        need(share_fetch(&recipient, attempt, root), "begin inventory");
        to_author.size = 0;
        put64(frame + 2, attempt);
        put32(body, SHARE_OBJECTS + (attempt == 1));
        for (uint32_t at = 0; at < SHARE_OBJECTS; at += SHARE_BATCH) {
            put32(body + 4, at);
            for (uint32_t j = 0; j < SHARE_BATCH; j++) {
                uint8_t* entry = body + 8 + 36 * j;
                memcpy(entry, root, 32);
                uint32_t index = at + j;
                int      last = index == SHARE_OBJECTS - 1;
                put32(entry + 28, last && attempt == 2 ? 1 : index);
                put32(entry + 32, SHARE_BYTES / SHARE_OBJECTS + (last && attempt == 3));
            }
            int reject = attempt == 1 || (attempt < 4 && at + SHARE_BATCH == SHARE_OBJECTS);
            need(
                share_frame(&recipient, frame, sizeof frame)
                    == (reject ? SHARE_INVALID : SHARE_RECEIVED),
                "inventory batch");
            if (reject)
                break;
        }
        if (attempt < 4)
            need(!recipient.fetching && !to_author.size, "no WANT for invalid inventory");
    }
    need(
        recipient.receive.bytes == SHARE_BYTES && recipient.receive.count == SHARE_OBJECTS
            && to_author.size && recipient.missing[sizeof recipient.missing - 1] == 255,
        "one WANT reaches the last bit at both limits");
    const uint8_t* value;
    need(
        graph_begin(&gb) && kv_get(gb.s, gb.r1, &pending, 1, &value) == SHARE_OBJECTS * 32 + 1
            && !memcmp(value, root, 32) && value[SHARE_OBJECTS * 32] == 2
            && share_lookup(&gb, old + 64, &value) == 0,
        "large inventory version");
    graph_end(&gb, 0);
    need(
        share_collect(&gb, &closure, &removed) && !removed && share_drop(&recipient, root),
        "collect and cancel a full pending inventory");
}

/* A prior installation can outlive both a compiler and cached objects.
 * Keep the pin's identity even when its name cannot be recovered. */
static void installed_case(void) {
    branch("fn play = exit 0\n");
    put_x("sx", "fn a = z ()\nfn z = a ()\n");
    uint8_t root[32], good[32], cycle[32];
    source_hash("sx", "x.play", good);
    need(share_pin(&ga, good, SHARE_INSTALLED, &closure) == SHARE_OK, "install play");
    need(graph_tree(&ga, "sx", root) == 0, "read the recursive pair");
    memcpy(cycle, graph_source_id(&ga, names_full(ga.ck, "x.z")), 32);
    need(
        share_pin(&ga, cycle, SHARE_INSTALLED, &closure) == SHARE_ERROR,
        "cannot install a cycle of calls");

    const uint8_t* member = NULL;
    uint8_t        bad[37], flags = SHARE_INSTALLED, key[33] = { 'p' };
    need(
        graph_begin(&ga) && share_lookup(&ga, cycle, &member) == 37 && member[0] == KIND_MEMBER
            && get32(member + 33) == 1,
        "second member of the group");
    memcpy(bad, member, sizeof bad);
    graph_end(&ga, 0);
    put32(bad + 33, 2);
    uint8_t invalid[32];
    sha256(bad, sizeof bad, invalid);
    need(
        share_cache(&ga, invalid, bad, sizeof bad) && kv_begin_write(ga.s, 1) >= 0,
        "cache out-of-range selector");
    const uint8_t* pins[] = { cycle, invalid, graph_zero_hash };
    for (unsigned i = 0; i < 3; i++) {
        memcpy(key + 1, pins[i], 32);
        need(kv_put(ga.s, KV_WRITER, key, sizeof key, &flags, 1) == 0, "restore pin");
    }
    need(kv_commit(ga.s, KV_WRITER) >= 0, "save pins");

    struct into buf = { serial_a, 0 };
    struct out  sink = { into_write, &buf };
    ga.out = &sink;
    expect(share_list_installed(&ga), 0, "list beside missing and broken programs");
    ga.out = &log_out;
    const uint8_t* ids[] = { good, cycle, invalid, graph_zero_hash };
    const char*    names[] = { "x.play", "x.z", "<unavailable>", "<unavailable>" };
    for (unsigned i = 0; i < 4; i++) {
        char hex[65], line[96];
        graph_hex(ids[i], hex);
        snprintf(line, sizeof line, "%s %s\n", hex, names[i]);
        need(strstr(serial_a, line) != NULL, "installed line %s", line);
    }

    /* Drop the missing pin, then the malformed selector. The remaining
     * recursive program fails admission but its stored edges still count.
     * Keep a cache duplicate of its authored selector through the sweep. */
    struct share_peer local = { .g = &ga };
    uint32_t          removed;
    need(
        share_drop(&local, graph_zero_hash) && !share_collect(&ga, &closure, &removed),
        "invalid selector prevents collection");
    put32(bad + 33, 1);
    need(
        share_drop(&local, invalid) && share_cache(&ga, cycle, bad, sizeof bad),
        "cache a second copy of the recursive selector");
    uint8_t broken[34] = { KEY_OBJECT };
    memset(broken + 1, 0xff, sizeof broken - 1);
    need(
        kv_begin_write(ga.s, 1) >= 0
            && !kv_put(ga.s, KV_WRITER, broken, sizeof broken, bad, sizeof bad)
            && kv_commit(ga.s, KV_WRITER) >= 0,
        "malformed last cache key");
    need(
        !share_collect(&ga, &closure, &removed) && !removed,
        "a late error aborts earlier deletions");
    need(
        kv_begin_write(ga.s, 1) >= 0 && !kv_del(ga.s, KV_WRITER, broken, sizeof broken)
            && kv_commit(ga.s, KV_WRITER) >= 0 && share_collect(&ga, &closure, &removed)
            && removed == 1,
        "collect only the unpinned selector on retry");
    key[0] = KEY_OBJECT;
    memcpy(key + 1, cycle, 32);
    need(
        graph_begin(&ga) && kv_get(ga.s, ga.r1, key, sizeof key, &member) == 37,
        "keep the cached copy of an authored object");
    graph_end(&ga, 0);
}

/* Keep only the creator installed. Both the ordinary group and the
 * recursive member are source dependencies, with no separate launch pin. */
static void sourceof_case(void) {
    uint8_t key[32] = { 45 }, root[32], targets[3][32], code[32];
    garden_new(&kv_a, buf_a, &ga, key, 1);
    garden_new(&kv_b, buf_b, &gb, key, 2);
    expect(graph_open(&ga, "main", "identity"), 0, "open identity");
    const char text[] =
        "type OpenFile = rec id int\n"
        "fn open_file = exit 0\n"
        "fn left = { let _ = sourceof right }\n"
        "fn right = { let _ = sourceof left }\n"
        "fn main = {\n  let a = sourceof open_file\n  let b = sourceof left\n"
        "  let c = sourceof OpenFile\n  exit (int (a[0] ^ b[0] ^ c[0]))\n}\n";
    expect(graph_put(&ga, "identity", "draw", text, sizeof text - 1, NULL), 0, "put creator");
    source_hash("identity", "draw.main", root);
    source_hash("identity", "draw.open_file", targets[0]);
    source_hash("identity", "draw.left", targets[1]);
    source_hash("identity", "draw.OpenFile", targets[2]);
    char name[DEF_STR_MAX];
    need(graph_begin(&ga) && share_walk(&ga, root, &closure, name) == SHARE_OK, "creator closure");
    memcpy(code, ga.ck->program_hash[ga.ck->root], 32);
    for (uint32_t i = 0; i < closure.count; i++) {
        const struct share_entry* e = &closure.entries[i];
        const uint8_t*            bytes;
        need(
            share_lookup(&ga, e->hash, &bytes) == (int)e->size
                && share_cache(&gb, e->hash, bytes, e->size),
            "transfer creator closure");
    }
    graph_end(&ga, 0);
    need(share_pin(&gb, root, SHARE_INSTALLED, &closure) == SHARE_OK, "install creator");
    recipient = (struct share_peer){ .g = &gb };
    for (int i = 0; i < 2; i++)
        need(
            share_pin(&gb, targets[i], SHARE_INSTALLED, &closure) == SHARE_OK
                && share_drop(&recipient, targets[i]),
            "drop target");
    uint32_t removed;
    need(share_collect(&gb, &closure, &removed) && !removed, "creator keeps all targets");
    need(kv_open(&kv_b, buf_b, kv_b.blocks, CAPACITY, 1, 0) == 0, "reopen recipient");
    graph_attach(&gb, &kv_b, work_b, now_ms, &log_out, &log_err);
    need(
        graph_begin(&gb) && share_pinned(&gb, root, SHARE_INSTALLED)
            && share_walk(&gb, root, &closure, name) == SHARE_OK
            && !memcmp(code, gb.ck->program_hash[gb.ck->root], 32)
            && check_begin(gb.ck, &gb.u) == 0,
        "verify retained creator");
    struct into buf = { serial_b, 0 };
    struct out  sink = { into_write, &buf };
    expect(run_program(gb.ck, build_passes, name, 1, &sink), 0, "build retained creator");
    for (int i = 0; i < 3; i++) {
        const uint8_t* bytes;
        char           literal[161];
        hash_literal(targets[i], literal);
        need(
            !share_pinned(&gb, targets[i], SHARE_INSTALLED)
                && share_lookup(&gb, targets[i], &bytes) > 0
                && bytes[0] == (i == 1 ? KIND_MEMBER : KIND_GROUP) && strstr(serial_b, literal),
            "exact retained source without a launch pin");
    }
    graph_end(&gb, 0);
    need(
        share_drop(&recipient, root) && share_collect(&gb, &closure, &removed) && removed,
        "release creator closure");
}

/* Home keeps the check of constants on main to run on demand. Each edit of
 * it makes another version, and only the last is of use. */
static void versions_case(void) {
    uint8_t key[32] = { 46 }, check[SHARE_PINS_MAX + 1][32], other[32];
    garden_new(&kv_a, buf_a, &ga, key, 1);
    expect(graph_open(&ga, "main", "versions"), 0, "open versions");
    const char drawing[] = "fn main = exit 9";
    expect(graph_put(&ga, "versions", "draw", drawing, sizeof drawing - 1, NULL), 0, "put drawing");
    source_hash("versions", "draw.main", other);
    recipient = (struct share_peer){ .g = &ga };
    need(share_pin(&ga, other, SHARE_ON_DEMAND, &closure) == SHARE_OK, "keep a drawing");
    for (uint32_t i = 0; i <= SHARE_PINS_MAX; i++) {
        char text[64];
        int  n = snprintf(text, sizeof text, "fn main = exit %u", i);
        expect(graph_put(&ga, "versions", "check", text, (uint32_t)n, NULL), 0, "edit the check");
        source_hash("versions", "check.main", check[i]);
        enum share_result kept = share_pin(&ga, check[i], SHARE_ON_DEMAND, &closure);
        need(
            kept == (i < SHARE_PINS_MAX - 1 ? SHARE_OK : SHARE_ERROR), "each version takes a slot");
    }
    need(
        share_pin(&ga, check[0], SHARE_INSTALLED, &closure) == SHARE_OK
            && share_pin(&ga, check[1], SHARE_PUBLISHED, &closure) == SHARE_OK,
        "install one version and publish another");
    /* A program as large as the real check has the other kind of run pin. */
    uint8_t small[33] = { 'q' }, large[33] = { 'r' }, version = 2;
    memcpy(small + 1, check[2], 32);
    memcpy(large + 1, check[2], 32);
    need(
        kv_begin_write(ga.s, 1) >= 0 && kv_del(ga.s, KV_WRITER, small, sizeof small) == 0
            && kv_put(ga.s, KV_WRITER, large, sizeof large, &version, 1) == 0
            && kv_commit(ga.s, KV_WRITER) >= 0,
        "keep one version as a large program");
    struct share_roots dropped, left;
    need(share_drop_versions(&ga, check[SHARE_PINS_MAX], &dropped), "drop the other versions");
    expect((int)dropped.count, SHARE_PINS_MAX - 2, "every version kept on demand");
    need(
        share_pin(&ga, check[SHARE_PINS_MAX], SHARE_ON_DEMAND, &closure) == SHARE_OK
            && share_drop_versions(&ga, check[SHARE_PINS_MAX], &dropped) && !dropped.count,
        "the last version takes a slot and keeps it");
    need(
        graph_begin(&ga) && share_roots(&ga, &left) && left.count == 4
            && share_pinned(&ga, check[SHARE_PINS_MAX], SHARE_ON_DEMAND)
            && share_pinned(&ga, other, SHARE_ON_DEMAND)
            && share_pinned(&ga, check[0], SHARE_INSTALLED)
            && share_pinned(&ga, check[1], SHARE_PUBLISHED)
            && !share_pinned(&ga, check[1], SHARE_ON_DEMAND),
        "a drawing, and what a person installed or published, stay");
    graph_end(&ga, 0);
}

static int never(void) {
    return 0;
}

/* Read the session's tree and find in it the function whose code hash is
 * want. How many functions the search hashed. */
static uint32_t find_program(const uint8_t want[32], char name[DEF_STR_MAX]) {
    struct session s;
    name[0] = 0;
    need(
        graph_begin(&ga) && graph_session_get(&ga, "find", &s) > 0
            && !graph_tree_read(&ga, s.root, 0),
        "read the tree to search");
    int found = run_find_program(ga.ck, ga.passes, want, name, never);
    need(found == (name[0] != 0), "a match has a name");
    uint32_t hashed = 0;
    for (uint32_t d = 1; d < ga.ck->def_count; d++)
        hashed += memcmp(ga.ck->program_hash[d], graph_zero_hash, 32) != 0;
    graph_end(&ga, 0);
    return hashed;
}

/* Source starts a program by its code hash alone, and keeps what the search
 * for it hashed: every main of a tree that checks, and no more than leads to
 * the match in one that does not. */
static void find_program_case(void) {
    uint8_t key[32] = { 47 }, code[4][32];
    char    name[DEF_STR_MAX];
    garden_new(&kv_a, buf_a, &ga, key, 1);
    expect(graph_open(&ga, "main", "find"), 0, "open find");
    const char first[] = "fn other = exit 7\nfn unused = exit 8\nfn main = exit 1\n";
    const char second[] = "fn main = exit 2\n";
    const char third[] = "fn main = exit 3\n";
    expect(graph_put(&ga, "find", "a", first, sizeof first - 1, NULL), 0, "put a");
    expect(graph_put(&ga, "find", "b", second, sizeof second - 1, NULL), 0, "put b");
    expect(graph_put(&ga, "find", "c", third, sizeof third - 1, NULL), 0, "put c");
    static const char* const names[] = { "a.main", "b.main", "c.main", "a.other" };
    for (uint32_t i = 0; i < 4; i++) {
        source_hash("find", names[i], code[i]);
        serial_a[129] = 0;
        need(graph_unhex(serial_a + 65, code[i]), "code hash reads");
    }
    for (uint32_t i = 0; i < 3; i++) {
        need(find_program(code[i], name) == 3, "one search hashes every main, and only those");
        need(!strcmp(name, names[i]), "find each main");
    }
    need(find_program(code[3], name) == 4 && !strcmp(name, names[3]), "find another function last");
    need(find_program(graph_zero_hash, name) == 5 && !name[0], "no such program");
    const char broken[] = "fn part = missing 1\n";
    expect(graph_put(&ga, "find", "a.draft", broken, sizeof broken - 1, NULL), 0, "put a draft");
    need(
        find_program(code[0], name) == 1 && !strcmp(name, names[0]),
        "an unfinished definition ends the search at the match");
}

/* A recursive pair uses one group. Its member identities are stable across
 * a namespace reorder, and an edit to one member changes both identities. */
static void recursive_source_case(void) {
    uint8_t key[32] = { 43 }, before[2][32], after[32], group[32];
    garden_new(&kv_a, buf_a, &ga, key, 1);
    expect(graph_open(&ga, "main", "cycle"), 0, "open recursive types");
    const char pair[] = "type P = rec n opt link Q, v int\ntype Q = rec n opt link P, v int";
    expect(graph_put(&ga, "cycle", "", pair, sizeof pair - 1, NULL), 0, "put recursive types");
    const char* names[] = { "P", "Q" };
    for (uint32_t i = 0; i < 2; i++) {
        source_hash("cycle", names[i], before[i]);
        const uint8_t*       bytes = NULL;
        uint32_t             len = 0;
        struct source_member m;
        need(
            graph_begin(&ga) && graph_object_get(&ga, ga.r0, before[i], KIND_MEMBER, &bytes, &len)
                && len == 36 && get32(bytes + 32) == i,
            "sorted member selector");
        if (i == 0) {
            memcpy(group, bytes, 32);
        }
        need(
            !memcmp(group, bytes, 32) && graph_source_member(&ga, before[i], &m)
                && !strcmp(m.name, names[i]) && m.count == 1
                && !strcmp((const char*)m.edges, names[1 - i])
                && !memcmp(m.edges + 2, graph_zero_hash, 32),
            "both recursive references resolve within their shared group");
        graph_end(&ga, 0);
    }
    const char prog[] = "fn main = { let p = P { v = 3 }\n exit p.v }";
    expect(
        graph_put(&ga, "cycle", "", prog, sizeof prog - 1, NULL),
        0,
        "root reaching a recursive group");
    uint8_t root[32];
    source_hash("cycle", "main", root);
    need(
        share_pin(&ga, root, SHARE_PUBLISHED, &closure) == SHARE_OK && closure.count == 6
            && closure.max_group == 2,
        "main and text, P selector, group and two texts, including Q reached only by name");
    expect(graph_place(&ga, "cycle", "P", "Q"), 0, "reorder recursive types");
    for (uint32_t i = 0; i < 2; i++) {
        source_hash("cycle", names[i], after);
        need(!memcmp(before[i], after, 32), "recursive hashes independent of order");
    }
    const char edit[] = "type P = rec n opt link Q, v byte";
    expect(graph_put(&ga, "cycle", "", edit, sizeof edit - 1, NULL), 0, "edit recursive type");
    for (uint32_t i = 0; i < 2; i++) {
        source_hash("cycle", names[i], after);
        need(memcmp(before[i], after, 32), "an edit changes both recursive hashes");
    }
    /* Q's text is identical in both versions. Pairing its old selector with
     * the new P keeps every text and breaks their stored bindings. */
    struct where     w;
    struct ns_object ns;
    struct ns_item   it;
    const uint8_t*   bytes = NULL;
    uint32_t         len = 0;
    need(
        graph_begin(&ga) && graph_where_get(&ga, "cycle", &w)
            && graph_object_get(&ga, ga.r0, w.root, KIND_NS, &bytes, &len)
            && graph_ns_parse(&ga, bytes, len, &ns, "root"),
        "read recursive namespace");
    memcpy(ga.obj, bytes - 1, 1 + len);
    uint32_t off = ns.entries_off;
    for (uint32_t i = 0; i < ns.entries; i++, off += it.size) {
        need(graph_item_at(bytes, len, off, 0, &it), "read recursive namespace entry");
        if (it.name[0] == 'Q') {
            memcpy(ga.obj + 1 + (it.hash - bytes), before[1], 32);
        }
    }
    graph_end(&ga, 0);
    need(
        kvt_begin_write(&ga.t, 0, ga.now_ms) >= 0 && graph_object_put(&ga, ga.obj, len, after)
            && kvt_commit(&ga.t, KV_WRITER) >= 0,
        "store mismatched namespace");
    need(graph_begin(&ga) && graph_tree_read(&ga, after, 0) == 2, "refuse mismatched bindings");
    graph_end(&ga, 0);
    need(
        share_pin(&ga, after, SHARE_PUBLISHED, &closure) == SHARE_ERROR,
        "cannot publish mismatched selectors");
    struct session stale = { .name = "stale", .ref = "main" };
    memcpy(stale.root, after, 32);
    need(graph_session_put(&ga, &stale), "name the mismatched snapshot");
    expect(graph_diff(&ga, "cycle", "stale"), 2, "diff refuses contradictory source bindings");
    expect(graph_commit(&ga, "stale", "invalid", ""), 2, "refuse contradictory source bindings");
}

/* A stored declaration still binds its callers. Only a check that
 * reaches it needs its implementation. */
static void declaration_case(void) {
    branch("fn independent = exit 0\n");
    put_x("sx", "fn retired v T -> T\nfn main = exit (retired 1)\n");
    expect(graph_list(&ga, "sx", "x"), 0, "list a declaration");
    expect(graph_diff(&ga, "x", "sx"), 0, "diff a declaration");
    expect(graph_hash(&ga, "sx", "x.independent"), 0, "an independent program checks");
    const char* names[] = { "x.retired", "x.main" };
    for (unsigned i = 0; i < 2; i++) {
        expect(read_lines(READ_HASH, "sx", names[i], 0, serial_a), 1, "missing implementation");
        need(!strcmp(serial_a, "E032 x.retired:0 Undefined retired has no body\n"), "one E032");
    }
    expect(graph_check(&ga, "sx"), 1, "the whole tree needs the implementation");
    expect(graph_commit(&ga, "sx", "broken", ""), 0, "save the declaration");
    expect(graph_merge(&ga, "main", "x", NULL), 0, "fast-forward to the declaration");
    expect(graph_check(&ga, "main"), 1, "check the fast-forwarded tree");
    put_x("sx", "type T = int\n");
    expect(graph_show(&ga, "sx", "x.retired", 0), 0, "read after an edit");
    expect(read_lines(READ_FIND, "sx", "x.T", 0, serial_a), 0, "references to the nearer type");
    need(!strcmp(serial_a, "type x.T = int\n"), "the declaration's T is still a type variable");
    const char root[] = "fn retired v T -> T\n";
    expect(graph_put(&ga, "sx", "", root, sizeof root - 1, NULL), 1, "unknown prelude builtin");
}

static void nearer_name_case(void) {
    branch("fn amount -> int = 41\n");
    const char answer[] = "fn answer -> int = amount () + 1\n";
    const char nearer[] = "fn amount -> int = 90\n";
    expect(graph_put(&ga, "sx", "x.mine", answer, sizeof answer - 1, NULL), 0, "personal caller");
    expect(graph_put(&ga, "sy", "x.mine", nearer, sizeof nearer - 1, NULL), 0, "nearer name");
    commit_both();
    uint8_t before[32], after[32];
    source_hash("x", "x.mine.answer", before);
    expect(graph_merge(&ga, "x", "y", NULL), 0, "merge a nearer name");
    source_hash("x", "x.mine.answer", after);
    need(!memcmp(before, after, 32), "the caller still names x.amount");
}

/* A program that reads the clock names no MonoTime, and its closure holds
 * the prelude's all the same: monotime gives that type, and a tree made of
 * the closure without it would give an int, which is no Duration when two
 * readings are subtracted. Then a prelude between two edits: a session
 * takes the declaration of one builtin, and only its check asks for the
 * rest (docs/source.md 6). */
static void clock_source_case(void) {
    uint8_t key[32] = { 49 }, root[32];
    garden_new(&kv_a, buf_a, &ga, key, 1);
    expect(graph_open(&ga, "main", "clock"), 0, "open the clock's session");
    const char types[] =
        "type Duration = int\nconst ms Duration = 1000000\n"
        "type MonoTime = point Duration";
    expect(graph_put(&ga, "clock", "", types, sizeof types - 1, NULL), 0, "the clock's types");
    const char prog[] =
        "fn span d Duration -> int = d / 1ms\n"
        "fn main = { let a = monotime ()\n let b = monotime ()\n exit (span (b - a)) }";
    expect(graph_put(&ga, "clock", "app", prog, sizeof prog - 1, NULL), 0, "a clock's reader");
    source_hash("clock", "app.main", root);
    need(
        share_pin(&ga, root, SHARE_PUBLISHED, &closure) == SHARE_OK && closure.count == 10,
        "main, span, ms, Duration and the MonoTime that only monotime names, a text each");
    expect(graph_check(&ga, "clock"), 0, "the clock's tree checks");
    const char one[] = "fn nop -> int";
    expect(graph_put(&ga, "clock", "", one, sizeof one - 1, NULL), 0, "one declaration, a draft");
    expect(graph_check(&ga, "clock"), 1, "a prelude that declares one builtin of them");
    expect(graph_commit(&ga, "clock", "Clock", ""), 0, "save a partial prelude");
}

/* The text of a chain of 14 functions over leaf that each may call the one before it
 * twice and suspend: 2^14 suspension points if each call were emitted in its
 * caller, more C than the emitter holds. leaf gives by more than it takes. */
static const char* branches_text(int by, int step) {
    static char text[4096];
    int         n = snprintf(
        text,
        sizeof text,
        "fn leaf x int -> int = { yield ()\n x + %d }\nfn s0 x int -> int = leaf x\n",
        by);
    for (int i = 1; i <= 14; i++)
        n += snprintf(
            text + n,
            sizeof text - (size_t)n,
            "fn s%d x int -> int = if x < %d then s%d (x + 1) else s%d (x - %d)\n",
            i,
            i,
            i - 1,
            i - 1,
            i == 14 ? step : 1);
    snprintf(text + n, sizeof text - (size_t)n, "fn main = exit (s14 5)\n");
    return text;
}

/* Saving, merging, checking and sharing such a program make no C, and
 * refuse what only a program's last checks find (lang/program.c). */
static void branches_case(void) {
    uint8_t root[32];
    branch(branches_text(1, 1));
    put_x("sx", branches_text(2, 1));
    put_x("sy", branches_text(1, 2));
    commit_both();
    expect(graph_merge(&ga, "x", "y", NULL), 0, "merge two edits of the branches");
    expect(graph_check(&ga, "x"), 0, "the merged branches check");
    source_hash("x", "x.main", root);
    need(
        share_pin(&ga, root, SHARE_PUBLISHED, &closure) == SHARE_OK && closure.count == 34,
        "the closure of the branches, a text each");
    put_x("sx", "type Work = rec work task int\nfn main w Work = drop w\n");
    expect(graph_check(&ga, "sx"), 1, "an entry argument that stays in its cell");
    source_hash("sx", "x.main", root);
    need(
        share_pin(&ga, root, SHARE_PUBLISHED, &closure) == SHARE_ERROR,
        "a program refused by its last checks is not shared");
}

/* A program's checks in memory that another pass wrote, as when the source
 * cell hashes a program and then checks it in the same arena. One program
 * has saved values, and the stacks pass makes types for the other. */
static void reused_memory_case(void) {
    static const char* const files[] = {
        "lang/test/build_persist_shapes.g", "lang/test/comments.g"
    };
    size_t unit = run_unit_bytes(), pass = run_pass_bytes(RUN_BUILD);
    char*  arena = malloc(unit + sizeof(struct checker) + pass);
    need(arena != NULL, "memory for the compiler");
    struct checker* ck = (void*)(arena + unit);
    for (uint32_t i = 0; i < 4; i++) {
        const char* file = files[i / 2];
        int         fill = i % 2 ? 0xAA : 1;
        struct unit u;
        run_unit(&u, arena, 1, &log_err);
        need(tree_text(&u, file) && tree_load(&u, "src", 1) && !parse(&u), "%s parses", file);
        memset(ck + 1, fill, pass);
        need(
            !check_begin(ck, &u) && !run_program(ck, (char*)(ck + 1), NULL, 1, &log_out),
            "%s builds in memory filled with %d",
            file,
            fill);
    }
    free(arena);
}

/* Two independent text-only heads with fixed clocks. Their automatic merge
 * must keep the commit identity of a writer that knows only kinds 1 to 3. */
static void legacy_merge_case(void) {
    uint8_t key[32] = { 45 }, root[32], head[32];
    garden_new(&kv_a, buf_a, &ga, key, 1);
    expect(graph_open(&ga, "main", "work"), 0, "open the fixture session");
    const char* names[] = { "left", "right" };
    for (unsigned i = 0; i < 2; i++) {
        char body[64];
        int  len = snprintf(body, sizeof body, "fn %s -> int = 1\n", names[i]);
        expect(graph_replace_all(&ga, "work", "", body, (uint32_t)len), 0, "prepare one head");
        struct where w;
        need(
            graph_begin(&ga) && graph_where_get(&ga, "work", &w)
                && graph_tree_read(&ga, w.root, 1) == 0,
            "read the head's source");
        int64_t writer = kvt_begin_write(&ga.t, 0, ga.now_ms);
        need(
            writer >= 0 && graph_tree_store(&ga, SOURCE_TEXT_ONLY, root)
                && graph_commit_put(&ga, root, graph_zero_hash, 0, 0, "", "", head)
                && graph_ref_move(&ga, writer, names[i], head) && kvt_commit(&ga.t, writer) >= 0,
            "store the text-only head");
        graph_end(&ga, 0);
    }
    expect(graph_merge(&ga, "left", "right", NULL), 0, "merge text-only heads");
    char merged[65];
    graph_hex(ga.last, merged);
    need(
        !strcmp(merged, "0883be2eed80b522e9fa06eee1412c6f11577bd44c04b556274b660e6e62289b"),
        "the legacy automatic commit is byte-identical across writers");
}

/* The short source fits the lexer. Qualifying every call adds 64 bytes
 * per call, taking the full form past SRC_MAX. The alternate input is the
 * original root. */
static int import_fixture(struct unit* u, void* original) {
    const char ns[] = "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghij";
    uint32_t   n = tree_ns(u, NS_ROOT, ns, sizeof ns - 1, ns);
    uint32_t   room;
    char*      bytes = tree_room(u, &room);
    need(n && bytes && room == EDIT_BYTES_MAX, "fresh import fixture");
    size_t len = (size_t)snprintf(bytes, room, "fn token -> int = 1\n");
    if (original == NULL) {
        const unsigned calls = 250;
        for (unsigned i = 0; i <= SRC_MAX / (calls * 64); i++) {
            len += (size_t)snprintf(bytes + len, room - len, "fn f%u -> int = {\n var n = 0\n", i);
            for (unsigned j = 0; j < calls; j++) {
                const char call[] = " n = n + token ()\n";
                memcpy(bytes + len, call, sizeof call - 1);
                len += sizeof call - 1;
            }
            len += (size_t)snprintf(bytes + len, room - len, " return n\n}\n");
        }
    }
    need(len < room, "short form fits the unit");
    return tree_file(u, n, ns, (uint32_t)len) != NULL;
}

static void import_base_case(void) {
    uint8_t key[32] = { 44 }, first[32], second[32], root[32];
    int     original = 1;
    garden_new(&kv_a, buf_a, &ga, key, 1);
    expect(graph_open(&ga, "main", "writer"), 0, "open writer");
    expect(graph_import(&ga, "writer", NULL, import_fixture, &original), 0, "original source");
    memcpy(root, ga.last, 32);
    expect(graph_commit(&ga, "writer", "first", ""), 0, "first commit");
    memcpy(first, ga.last, 32);
    expect(graph_open(&ga, "main", "reader"), 0, "unedited first session");
    const char add[] = "fn value -> int = 2";
    expect(graph_put(&ga, "writer", "", add, sizeof add - 1, NULL), 0, "edit source");
    expect(graph_commit(&ga, "writer", "second", ""), 0, "second commit");
    memcpy(second, ga.last, 32);
    expect(graph_import(&ga, "reader", second, import_fixture, NULL), 2, "refuse large full forms");
    struct session session;
    need(graph_begin(&ga) && graph_session_named(&ga, "reader", &session), "read after refusal");
    need(
        !memcmp(session.base, first, 32) && !memcmp(session.root, root, 32),
        "refused rebase preserves the original session");
    graph_end(&ga, 0);
    expect(
        graph_import(&ga, "reader", second, import_fixture, &original),
        0,
        "retry with original tree");
    need(graph_begin(&ga) && graph_session_named(&ga, "reader", &session), "read accepted import");
    need(
        !memcmp(session.base, second, 32) && !memcmp(session.root, root, 32),
        "an accepted import records the new base even when its root is identical");
    graph_end(&ga, 0);
}

/* A blob constant's text reads back as it was put, and the closure of a
 * program with two constants of one blob names that blob once. */
static char     blob_text[4096];
static uint32_t blob_text_len;
static int      blob_file(void* arg, const char* path, const char* bytes, uint32_t len) {
    (void)arg;
    (void)path;
    need(len < sizeof blob_text - blob_text_len, "the blob case's export fits");
    memcpy(blob_text + blob_text_len, bytes, len);
    blob_text_len += len;
    blob_text[blob_text_len] = 0;
    return 0;
}
static int blob_transfer(const struct share_assets* assets, enum share_pin purpose) {
    (void)assets;
    return purpose == SHARE_PUBLISHED || purpose == SHARE_ON_DEMAND;
}
static void blob_case(void) {
    uint8_t     key[32] = { 51 }, root[32], base[32], id[32], other_id[32];
    const char* word = "BGgw4WRqbECb2hXL66k8wkk7bUb4DbRgQko9mEDAQRKF";
    const char* other = "AvmUQ4BE3LAWMBDcMzjSmEqddYZ4FzDPZM5tJh5DX7mm";
    char        text[512];
    need(base58_decode32(word, (uint32_t)strlen(word), id), "the case's Blob ID");
    need(base58_decode32(other, (uint32_t)strlen(other), other_id), "the case's second Blob ID");
    garden_new(&kv_a, buf_a, &ga, key, 1);
    expect(graph_open(&ga, "main", "blobs"), 0, "open the blob session");
    int len = snprintf(
        text,
        sizeof text,
        "const LOGO str = blob \"%s\"\n\nconst AGAIN str = blob \"%s\"\n\n"
        "fn main = { assert LOGO.len == AGAIN.len }",
        word,
        word);
    expect(graph_put(&ga, "blobs", "app", text, (uint32_t)len, NULL), 0, "two blob constants");
    blob_text_len = 0;
    expect(
        graph_export(&ga, "blobs", GRAPH_EXPORT_SOURCE, blob_file, NULL, base),
        0,
        "export the blob constants");
    snprintf(text, sizeof text, "const LOGO str = blob \"%s\"\n", word);
    need(strstr(blob_text, text) != NULL, "a blob constant reads back as it was put");
    source_hash("blobs", "app.main", root);
    uint8_t first[32];
    memcpy(first, root, 32);
    ga.transfer_assets = blob_transfer;
    need(
        share_pin(&ga, root, SHARE_PUBLISHED, &closure) == SHARE_OK && closure.assets.count == 1
            && !memcmp(closure.assets.entries[0].id, id, 32),
        "the program's closure names its one blob");
    /* A program named through prog has slots of its own, and its blobs are
     * the closure's too. */
    len = snprintf(
        text,
        sizeof text,
        "const LOGO str = blob \"%s\"\n\nconst THEIRS str = blob \"%s\"\n\n"
        "fn reader w wchan int = {\n  try send w THEIRS.len }\n\n"
        "fn main = { let w, _ = channel int\n  let _ = try spawn prog reader w\n"
        "  assert LOGO.len >= 0 }",
        word,
        other);
    expect(
        graph_put(&ga, "blobs", "app", text, (uint32_t)len, NULL), 0, "a spawned program's blob");
    source_hash("blobs", "app.main", root);
    need(
        share_pin(&ga, root, SHARE_PUBLISHED, &closure) == SHARE_OK && closure.assets.count == 2
            && !memcmp(closure.assets.entries[0].id, other_id, 32)
            && !memcmp(closure.assets.entries[1].id, id, 32),
        "the closure names the blob of a program it spawns");
    struct share_assets saved;
    need(
        share_pin(&ga, first, SHARE_ON_DEMAND, &closure) == SHARE_OK
            && share_pin(&ga, root, SHARE_ON_DEMAND, &closure) == SHARE_OK && graph_begin(&ga)
            && share_run_assets(&ga, root, &saved) && saved.count == 2
            && !memcmp(saved.entries, closure.assets.entries, 2 * sizeof *saved.entries)
            && share_run_assets(&ga, first, &saved) && saved.count == 1
            && !memcmp(saved.entries[0].id, id, 32),
        "retain each run's exact blob IDs, including the child's");
    graph_end(&ga, 0);
    need(
        kv_begin_write(ga.s, 0) >= 0 && kv_commit(ga.s, KV_WRITER) >= 0 && graph_begin(&ga)
            && !share_run_assets(&ga, first, &saved) && !share_run_assets(&ga, root, &saved),
        "a new authored transaction invalidates all run checks even with the same local map");
    graph_end(&ga, 0);
    struct kv_stat st;
    kv_stat(ga.s, &st);
    uint8_t record[41 + 32 + 32] = { 0 }, check = 'R';
    put64(record, st.txn + 1);
    memcpy(record + 8, root, 32);
    record[40] = 1;
    memcpy(record + 41, id, 32);
    sha256(record, 73, record + 73);
    record[41] ^= 1;
    need(
        kv_begin_write(ga.s, 1) >= 0 && !kv_put(ga.s, KV_WRITER, &check, 1, record, sizeof record)
            && kv_commit(ga.s, KV_WRITER) >= 0 && graph_begin(&ga)
            && !share_run_assets(&ga, root, &saved),
        "a damaged blob ID cannot supply holds even with a matching transaction");
    graph_end(&ga, 0);
    kv_stat(ga.s, &st);
    put64(record, st.txn + 1);
    record[40] = 2;
    sha256(record, 73, record + 73);
    need(
        kv_begin_write(ga.s, 1) >= 0 && !kv_put(ga.s, KV_WRITER, &check, 1, record, sizeof record)
            && kv_commit(ga.s, KV_WRITER) >= 0 && graph_begin(&ga)
            && !share_run_assets(&ga, root, &saved),
        "a truncated check cannot supply holds even with a matching transaction");
    graph_end(&ga, 0);
    ga.transfer_assets = NULL;
}

void edit_test(struct graph* g, struct out* err);

int main(void) {
    err_fd = dup(2);
    paths_set();
    need(freopen(LOG, "w", stdout) != NULL && dup2(fileno(stdout), 2) == 2, "the log opens");
    log_out = (struct out){ log_write, stdout };
    log_err = (struct out){ log_write, stderr };
    buf_a = aligned_alloc(KV_PAGE_SIZE, (size_t)CAPACITY * KV_BLOCK_SIZE);
    buf_b = aligned_alloc(KV_PAGE_SIZE, (size_t)CAPACITY * KV_BLOCK_SIZE);
    work_a = malloc(graph_work_bytes());
    work_b = malloc(graph_work_bytes());
    build_passes = malloc(run_pass_bytes(RUN_BUILD));
    need(
        buf_a != NULL && buf_b != NULL && work_a != NULL && work_b != NULL && build_passes != NULL,
        "memory");
    store_new(&kv_a, buf_a, &ga, 1);
    edit_test(&ga, &log_err);
    for (uint64_t seed = 1; seed <= SEEDS; seed++) {
        run(seed);
        phase_two();
    }
    need(kept_moved > 0, "a session moved under a kept tree in some seed");
    directed();
    deleted_case();
    meet_case();
    pong_case();
    namespace_case();
    inventory_case();
    installed_case();
    recursive_source_case();
    sourceof_case();
    versions_case();
    find_program_case();
    declaration_case();
    nearer_name_case();
    clock_source_case();
    branches_case();
    reused_memory_case();
    import_base_case();
    blob_case();
    legacy_merge_case();
    dprintf(
        err_fd,
        "graphtest: %u seeds of %u operations: %u writes read back, exported and imported "
        "again; %u commits, %u failing explicit checks, %u unchanged; merges: %u "
        "clean both ways, %u sessions resolved and committed, %u "
        "commits merged into a moved ref; %u reads from a kept tree "
        "the same as from a fresh one; the directed cases\n",
        SEEDS,
        OPS,
        writes,
        saved,
        broken,
        unchanged,
        merges[0],
        merges[1],
        merges[2],
        kept_n);
    return 0;
}
