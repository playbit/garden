/* lang/test/graph_test.c: the source graph's model test (docs/source_plan.md
 * L3c), built with the host clang under ASan and UBSan and run by the
 * Makefile on every build. A model of namespaces, each a comment and a
 * list of entries in their order, definitions with their full forms and
 * free comments, is the truth; random puts, replaces, deletes, moves,
 * places and commits go to the graph and to the model and must agree.
 *
 * After every write the session's tree is read back and must be the
 * model, its order included; the tree is exported to a directory and
 * imported into an empty store, which must give the same root hash. After
 * every commit, and at the end, every commit made so far is read back and
 * must be the model's copy of it. A commit is refused exactly when the
 * model says the tree does not check: a reference to a definition that is
 * not there, or a cycle of calls. The refusals of a write come last.
 *
 * A definition is "fn <name> -> int = <k> + @<full name> () ...;", maybe
 * with a comment; a put writes a reference into its own namespace as the
 * bare name, which the graph stores in full. References only go to
 * definitions made before, so a cycle needs a move onto a name that a
 * stale reference holds. The graph's own lines on stdout and its
 * refusals on stderr go to _build/graphtest.log. */
#include <inttypes.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "lang/mirror.h"

#define CAPACITY  64u /* blocks of each store: 128 MiB */
#define OPS       300u
#define SEEDS     6u
#define NS_N      5u /* the namespaces the test writes into */
#define DEFS_N    512u
#define ENTRIES_N 64u /* a namespace's */
#define REFS_N    3u
#define COMMITS_N 128u
#define SERIAL    (1u << 18)
#define DIR       "_build/graphtest.dir"
#define LOG       "_build/graphtest.log"

static const char* const ns_path[NS_N] = { "", "a", "a.b", "c", "d" };
static const int         ns_parent[NS_N] = { -1, 0, 1, 0, 0 };

struct mdef {
    int      live;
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
static char*           work;
static struct model    m;
static struct model    base; /* the model at the session's base */
static struct snapshot commits[COMMITS_N];
static uint32_t        commit_count;
static uint64_t        rng;
static uint64_t        seed_now;
static uint32_t        op_now;
static uint32_t        heading;
static uint64_t        now_ms = 1000000;
static int             err_fd; /* the real stderr */
static char            text[8192];
static char            serial_a[SERIAL];
static char            serial_b[SERIAL];
static uint32_t        done[3]; /* commits made, refused for no check, refused for no change */
static uint32_t        writes;  /* writes read back, exported and imported */

int64_t kv_host_grow(struct kv* s) {
    (void)s;
    return 0;
}

_Noreturn void kv_host_fail(const char* what) {
    dprintf(
        err_fd, "graphtest: kv_host_fail: %s (seed %" PRIu64 ", op %u)\n", what, seed_now, op_now);
    abort();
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
        err_fd, " (seed %" PRIu64 ", op %u; the graph's lines are in " LOG ")\n", seed_now, op_now);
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

/* The definition's text: in full, or with a reference into its own
 * namespace as the bare name, as a person writes it. */
static int def_text(const struct mdef* d, int short_form, char* out, size_t max) {
    int n = snprintf(out, max, "%sfn %s -> int = %u", d->comment ? "-- note\n" : "", d->name, d->k);
    for (uint32_t i = 0; i < d->refs; i++) {
        const char* r = d->ref[i];
        const char* dot = strrchr(r, '.');
        size_t      len = dot != NULL ? (size_t)(dot - r) : 0;
        int         own = short_form && strlen(ns_path[d->ns]) == len
                       && memcmp(ns_path[d->ns], r, len) == 0;
        n += snprintf(
            out + n,
            max - (size_t)n,
            own ? " + %s ()" : " + @%s ()",
            own ? (dot != NULL ? dot + 1 : r) : r);
    }
    n += snprintf(out + n, max - (size_t)n, ";\n");
    return n;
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
 * is there, and no cycle of calls among them. */
static int model_checks(const struct model* x) {
    static int to[DEFS_N][REFS_N];
    static int state[DEFS_N];
    for (uint32_t i = 0; i < x->defs; i++) {
        state[i] = 0;
        for (uint32_t r = 0; x->d[i].live && r < x->d[i].refs; r++) {
            to[i][r] = def_find(x, x->d[i].ref[r]);
            if (to[i][r] < 0) {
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

static void store_new(struct kv* s, uint8_t* buf, struct graph* g, uint64_t replica) {
    uint8_t key[32];
    memset(buf, 0, (size_t)(s->blocks > 0 ? s->blocks : CAPACITY) * KV_BLOCK_SIZE);
    need(kv_open(s, buf, 1, CAPACITY, 1, 0) == 0, "a store opens");
    for (uint32_t i = 0; i < 32; i++) {
        key[i] = (uint8_t)rnd();
    }
    graph_attach(g, s, work, now_ms);
    need(graph_make(g, key, replica) == 0, "a store is made a graph's");
    need(graph_valid(g) == 0, "a new graph is valid");
}

/* The session's tree read back: the model, and the export imported into
 * an empty store for the same root. */
static void verify(void) {
    uint8_t root_a[32];
    uint8_t root_b[32];
    need(graph_tree(&ga, "work", root_a) == 0, "the session's tree reads back");
    serial_graph(ga.m, serial_a);
    serial_count(&m, serial_b);
    need(
        strcmp(serial_a, serial_b) == 0,
        "the tree is the model's:\n%s--- the model's:\n%s",
        serial_a,
        serial_b);
    need(mirror_export(&ga, "work", DIR) == 0, "the session exports");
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
    need(graph_tree(&ga, "work", root) == 0, "the session's tree reads back");
}

/* ---- the operations ------------------------------------------------------------ */

/* A new definition in namespace n, its references to live definitions made before it. */
static int def_new(int n) {
    need(m.defs < DEFS_N, "the model has room");
    struct mdef* d = &m.d[m.defs];
    memset(d, 0, sizeof *d);
    d->live = 1;
    d->ns = n;
    d->id = m.defs;
    d->k = below(100);
    d->comment = below(3) == 0;
    snprintf(d->name, sizeof d->name, "f%u", d->id);
    for (uint32_t t = 0; t < 4 && d->refs < REFS_N && m.defs > 0; t++) {
        uint32_t j = below(m.defs);
        if (m.d[j].live && below(2) == 0) {
            full_name(&m.d[j], d->ref[d->refs++], sizeof d->ref[0]);
        }
    }
    return (int)m.defs++;
}

/* A new body for an existing definition: other constants and references. */
static void def_redo(struct mdef* d) {
    d->k = below(100);
    d->comment = below(3) == 0;
    d->refs = 0;
    for (uint32_t t = 0; t < 4 && d->refs < REFS_N; t++) {
        uint32_t j = below(d->id);
        if (j < d->id && m.d[j].live && below(2) == 0) {
            full_name(&m.d[j], d->ref[d->refs++], sizeof d->ref[0]);
        }
    }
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
        graph_put(&ga, "work", ns_path[n], text, (uint32_t)len, after >= 0 ? after_name : NULL),
        0,
        "a put");
    text[0] = 0;
}

static void op_replace(void) {
    int         n = (int)below(NS_N);
    struct mns* ns = &m.ns[n];
    struct mns  old = *ns;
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
        if (e.def >= 0 && below(5) == 0) {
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
    expect(graph_replace(&ga, "work", ns_path[n], text, (uint32_t)len), 0, "a replace");
}

/* A live definition: its index, -1 for none. */
static int def_pick(void) {
    for (uint32_t t = 0; t < 8 && m.defs > 0; t++) {
        uint32_t i = below(m.defs);
        if (m.d[i].live) {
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
    expect(graph_delete(&ga, "work", full), 0, "a delete");
}

static void op_delete_ns(void) {
    for (uint32_t n = 1; n < NS_N; n++) {
        if (m.ns[n].present && m.ns[n].count == 0 && m.ns[n].comment[0] == 0
            && !has_child(&m, (int)n))
        {
            m.ns[n].present = 0;
            expect(graph_delete(&ga, "work", ns_path[n]), 0, "a namespace's delete");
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
    snprintf(name, sizeof name, "r%u", (uint32_t)below(1000));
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
    expect(graph_move(&ga, "work", from, to), 0, "a move");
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
            expect(graph_place(&ga, "work", full, m.d[ns->e[i].def].name), 0, "a place after");
            return;
        }
    }
    entry_insert(ns, 0, e);
    expect(graph_place(&ga, "work", full, NULL), 0, "a place at the top");
}

/* Every definition of a namespace that refers to one that is not there
 * put again with references that are, so that a commit can check. */
static void op_mend(void) {
    for (uint32_t n = 0; n < NS_N; n++) {
        int len = 0;
        for (uint32_t e = 0; e < m.ns[n].count; e++) {
            int d = m.ns[n].e[e].def;
            int bad = 0;
            for (uint32_t r = 0; d >= 0 && r < m.d[d].refs; r++) {
                bad |= def_find(&m, m.d[d].ref[r]) < 0;
            }
            if (bad) {
                def_redo(&m.d[d]);
                len += def_text(&m.d[d], 1, text + len, sizeof text - (size_t)len);
            }
        }
        if (len > 0) {
            expect(graph_put(&ga, "work", ns_path[n], text, (uint32_t)len, NULL), 0, "a mend");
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
    int want = !model_checks(&m) ? 1 : strcmp(a, b) == 0 ? 2 : 0;
    if (commit_count == 0 && strcmp(a, b) == 0) {
        want = model_checks(&m) ? 0 : 1; /* the first commit has no base to equal */
    }
    int status = graph_commit(&ga, "work", "a commit", "graphtest");
    expect(status, want, "a commit");
    done[status]++;
    if (status == 0) {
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
    }
}

static void refusals(void) {
    uint8_t before[32];
    uint8_t after[32];
    root_now(before);
    expect(graph_put(&ga, "work", "a", "fn = ;\n", 7, NULL), 1, "a text that does not parse");
    const char* twice = "fn z1 -> int = 1;\nfn z1 -> int = 2;\n";
    expect(
        graph_put(&ga, "work", "a", twice, (uint32_t)strlen(twice), NULL),
        1,
        "a name twice in a text");
    if (m.ns[2].present) {
        const char* clash = "fn b -> int = 1;\n";
        expect(
            graph_put(&ga, "work", "a", clash, (uint32_t)strlen(clash), NULL),
            1,
            "a definition named as a namespace");
    }
    expect(
        graph_put(&ga, "work", "a", "fn y -> int = 1;\n", 17, "nothing"), 2, "a put after nothing");
    expect(graph_delete(&ga, "work", "nothing.here"), 2, "a delete of nothing");
    expect(graph_commit(&ga, "nobody", "x", ""), 2, "a commit of no session");
    expect(graph_open(&ga, "main", "work"), 2, "a session's name twice");
    expect(graph_open(&ga, "main", "main"), 2, "a session named as its ref");
    int a = def_pick();
    int b = def_pick();
    if (a >= 0 && b >= 0 && a != b) {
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

static void run(uint64_t seed) {
    seed_now = seed;
    rng = seed * 0x9E3779B97F4A7C15ull + 1;
    memset(&m, 0, sizeof m);
    m.ns[0].present = 1;
    base = m;
    for (uint32_t i = 0; i < commit_count; i++) {
        free(commits[i].serial);
    }
    commit_count = 0;
    store_new(&kv_a, buf_a, &ga, 1);
    need(graph_open(&ga, "main", "work") == 0, "the session opens");
    for (op_now = 0; op_now < OPS; op_now++) {
        uint32_t r = below(100);
        now_ms += 1 + below(5);
        ga.now_ms = now_ms;
        if (r < 30) {
            op_put();
        } else if (r < 40) {
            op_replace();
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
}

int main(void) {
    err_fd = dup(2);
    need(freopen(LOG, "w", stdout) != NULL && dup2(fileno(stdout), 2) == 2, "the log opens");
    buf_a = aligned_alloc(KV_PAGE_SIZE, (size_t)CAPACITY * KV_BLOCK_SIZE);
    buf_b = aligned_alloc(KV_PAGE_SIZE, (size_t)CAPACITY * KV_BLOCK_SIZE);
    work = malloc(graph_work_bytes());
    need(buf_a != NULL && buf_b != NULL && work != NULL, "memory");
    for (uint64_t seed = 1; seed <= SEEDS; seed++) {
        run(seed);
    }
    dprintf(
        err_fd,
        "graphtest: %u seeds of %u operations: %u writes read back, exported and imported "
        "again; %u commits, %u refused as not checking, %u as changing nothing\n",
        SEEDS,
        OPS,
        writes,
        done[0],
        done[1],
        done[2]);
    return 0;
}
