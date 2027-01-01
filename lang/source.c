/* Immutable source references (docs/store.md, "The source graph"). The resolver
 * supplies exactly the definitions the compiler reaches, including implicit
 * calls. Every object is built from full names and bytes, never compiler ids. */
#include <stdlib.h>
#include <string.h>
#include "lang/graph_in.h"
#include "lang/hash.h"

struct named_def {
    struct checker* ck;
    uint32_t        id;
};

/* Only recursive groups have selectors. Their decoded members live for one
 * read transaction, alongside the store pages their names and edges point to. */
struct read_group {
    const uint8_t* hash;
    uint32_t       first, count;
};

struct source_cache {
    struct read_group    groups[DEFS_MAX]; /* at most one group per two members */
    struct source_member members[DEFS_MAX];
    uint32_t             member_count;
};

struct source_work {
    struct hnode     nodes[DEFS_MAX];
    struct hedge     edges[HASH_EDGES_MAX];
    uint32_t         path[DEFS_MAX];
    uint32_t         stack[DEFS_MAX];
    struct named_def order[DEFS_MAX];
    uint32_t         edge_count;
    enum { HASH_ONLY, STORE_TREE, CACHE_SELECTION } write;
};

size_t graph_source_cache_bytes(void) {
    return sizeof(struct source_cache);
}

size_t graph_source_bytes(void) {
    return sizeof(struct source_work);
}

const uint8_t* graph_source_id(struct graph* g, uint32_t d) {
    return g->source->nodes[d].hash;
}

static void source_edge(void* arg, uint32_t from, uint32_t to) {
    struct source_work* w = arg;
    /* Definitions are resolved one at a time. Record each direct target once. */
    if (w->nodes[to].member == from) {
        return;
    }
    w->nodes[to].member = from;
    if (w->edge_count >= HASH_EDGES_MAX) {
        w->edge_count = HASH_EDGES_MAX + 1;
        return;
    }
    struct hnode* node = &w->nodes[from];
    if (node->edge_count == 0) {
        node->edge_first = w->edge_count;
    }
    w->edges[w->edge_count++].to = to;
    node->edge_count++;
}

static int name_order(const void* left, const void* right) {
    const struct named_def* a = left;
    const struct named_def* b = right;
    return def_order(a->ck, a->id, b->id);
}

static void sort_edges(struct graph* g, uint32_t d) {
    struct source_work* w = g->source;
    struct hnode*       node = &w->nodes[d];
    if (node->edge_count < 2) {
        return;
    }
    struct hedge* edges = w->edges + node->edge_first;
    for (uint32_t i = 0; i < node->edge_count; i++) {
        w->order[i] = (struct named_def){ g->ck, edges[i].to };
    }
    qsort(w->order, node->edge_count, sizeof w->order[0], name_order);
    for (uint32_t i = 0; i < node->edge_count; i++) {
        edges[i].to = w->order[i].id;
    }
}

int graph_source_resolve(struct graph* g) {
    struct source_work* w = g->source;
    memset(w->nodes, 0, g->ck->def_count * sizeof w->nodes[0]);
    w->edge_count = 0;
    resolve_all(g->ck, source_edge, w);
    if (g->ck->errors)
        return 0; /* an input alias cannot be erased unambiguously */
    if (w->edge_count > HASH_EDGES_MAX) {
        out_put(g->err, "lang: too many direct source references\n");
        return 0;
    }
    for (uint32_t d = 1; d < g->ck->def_count; d++)
        sort_edges(g, d);
    return 1;
}

/* g->obj holds the group being assembled. g->def holds each text while it
 * is stored. Both include their kind byte at offset zero. */
static int append(struct graph* g, uint32_t* len, const void* bytes, uint32_t count) {
    if (count > GRAPH_OBJECT_MAX + 1 - *len) {
        out_put(g->err, "lang: a source group is larger than a graph object\n");
        return 0;
    }
    memcpy(g->obj + *len, bytes, count);
    *len += count;
    return 1;
}

static int source_object(struct graph* g, uint8_t* obj, uint32_t size, uint8_t hash[32]) {
    if (g->source->write == CACHE_SELECTION)
        return graph_cache_object(g, obj, size, hash);
    if (g->source->write) {
        return graph_object_put(g, obj, size - 1, hash);
    }
    sha256(obj, size, hash);
    return 1;
}

static int source_text(struct graph* g, uint32_t d, uint8_t hash[32]) {
    if (g->source->write)
        fmt_one(&g->u, g->ck->defs[d].node, FMT_STORED);
    else
        hash_text(&g->u, g->ck->defs[d].node, hash);
    if (g->u.out_overflow || g->u.out_len > GRAPH_OBJECT_MAX) {
        out_put(g->err, "lang: a definition's full form is larger than a graph object\n");
        return 0;
    }
    if (!g->source->write)
        return 1;
    g->def[0] = KIND_DEF;
    memcpy(g->def + 1, g->u.out, g->u.out_len);
    return source_object(g, g->def, 1 + g->u.out_len, hash);
}

static int write_member(struct graph* g, uint32_t d, uint32_t* len) {
    struct hnode* n = &g->source->nodes[d];
    char          name[DEF_STR_MAX];
    uint8_t       text[32], count[4];
    def_str(g->ck, d, name);
    put32(count, n->edge_count);
    if (!source_text(g, d, text) || !append(g, len, name, (uint32_t)strlen(name) + 1)
        || !append(g, len, text, 32) || !append(g, len, count, 4))
    {
        return 0;
    }
    for (uint32_t i = 0; i < n->edge_count; i++) {
        uint32_t      to = g->source->edges[n->edge_first + i].to;
        struct hnode* target = &g->source->nodes[to];
        def_str(g->ck, to, name);
        if (!append(g, len, name, (uint32_t)strlen(name) + 1)
            || !append(g, len, n->unit == target->unit ? graph_zero_hash : target->hash, 32))
        {
            return 0;
        }
    }
    return 1;
}

static int store_group(void* arg, uint32_t* members, uint32_t count, uint32_t unit) {
    struct graph*       g = arg;
    struct source_work* w = g->source;
    for (uint32_t i = 0; i < count; i++) {
        w->nodes[members[i]].unit = unit;
        w->order[i] = (struct named_def){ g->ck, members[i] };
    }
    qsort(w->order, count, sizeof w->order[0], name_order);
    g->obj[0] = KIND_GROUP;
    put32(g->obj + 1, count);
    uint32_t len = 5;
    for (uint32_t i = 0; i < count; i++) {
        if (!write_member(g, w->order[i].id, &len)) {
            return 0;
        }
    }
    uint8_t member[37] = { KIND_MEMBER };
    if (!source_object(g, g->obj, len, member + 1)) {
        return 0;
    }
    if (count == 1) {
        memcpy(w->nodes[members[0]].hash, member + 1, 32);
        return 1;
    }
    for (uint32_t i = 0; i < count; i++) {
        put32(member + 33, i);
        if (!source_object(g, member, sizeof member, w->nodes[w->order[i].id].hash)) {
            return 0;
        }
    }
    return 1;
}

/* Follow just the selected roots. hash_components visits each dependency
 * before its callers, including all members of a recursive group. */
static int store_bound(struct graph* g, uint32_t entry, uint32_t ns) {
    struct source_work* w = g->source;
    for (uint32_t d = 1; d < g->ck->def_count; d++) {
        w->nodes[d].index = 0;
        w->nodes[d].unit = 0;
    }
    for (uint32_t d = 1; d < g->ck->def_count; d++) {
        const struct def* def = &g->ck->defs[d];
        if ((entry ? d == entry : !ns || def->ns == ns) && def->kind != D_VARIANT
            && !w->nodes[d].index
            && !hash_components(w->nodes, w->edges, w->path, w->stack, d, store_group, g))
            return 0;
    }
    return 1;
}

int graph_source_store(struct graph* g, enum source_format format, int write) {
    struct source_work* w = g->source;
    w->write = write ? STORE_TREE : HASH_ONLY;
    if (format == SOURCE_TEXT_ONLY) {
        for (uint32_t d = 1; d < g->ck->def_count; d++) {
            if (g->ck->defs[d].kind != D_VARIANT && !source_text(g, d, w->nodes[d].hash)) {
                return 0;
            }
        }
        return 1;
    }
    return store_bound(g, 0, 0);
}

int graph_cache_sources(struct graph* g, uint32_t entry, uint32_t ns) {
    g->source->write = CACHE_SELECTION;
    return store_bound(g, entry, ns);
}

/* A directory has no graph model. Borrow the next pass's arena, which
 * lang/run.c makes at least this large, to resolve just the requested
 * closures. The component stack is free until all their edges have been
 * collected. */
struct source_scratch {
    struct graph       graph;
    struct source_work work;
    uint8_t            object[GRAPH_OBJECT_MAX + 1];
};

uint64_t source_fold_bytes(void) {
    return sizeof(struct source_scratch);
}

static int directory_source(struct graph* g, uint32_t root) {
    struct source_work* w = g->source;
    if (w->nodes[root].index)
        return 1;
    uint32_t count = 1;
    w->stack[0] = root;
    w->nodes[root].queued = 1;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t d = w->stack[i];
        resolve_source(g->ck, d, source_edge, w);
        if (g->ck->errors)
            return 0;
        if (w->edge_count > HASH_EDGES_MAX) {
            out_put(g->err, "lang: too many direct source references\n");
            return 0;
        }
        sort_edges(g, d);
        struct hnode* node = &w->nodes[d];
        for (uint32_t j = 0; j < node->edge_count; j++) {
            uint32_t to = w->edges[node->edge_first + j].to;
            if (!w->nodes[to].queued) {
                w->nodes[to].queued = 1;
                w->stack[count++] = to;
            }
        }
    }
    return hash_components(w->nodes, w->edges, w->path, w->stack, root, store_group, g);
}

static struct graph* directory_graph(struct checker* ck, char* passes) {
    struct source_scratch* scratch = (void*)passes;
    struct graph*          g = &scratch->graph;
    g->u = *ck->u;
    g->ck = ck;
    g->err = ck->u->err;
    g->obj = scratch->object;
    g->source = &scratch->work;
    g->source->write = 0;
    g->source->edge_count = 0;
    memset(g->source->nodes, 0, ck->def_count * sizeof(struct hnode));
    return g;
}

void source_roots(struct checker* ck, char* passes, char** names, int count, struct out* out) {
    struct graph* g = directory_graph(ck, passes);
    for (int i = 0; i < count; i++) {
        uint32_t d = names_full(ck, names[i]);
        char     hash[65] = "-";
        if (d && directory_source(g, d)) {
            graph_hex(graph_source_id(g, d), hash);
        } else if (d) {
            /* It leaves nodes without a hash. The next closure starts anew. */
            ck->errors = 0;
            g = directory_graph(ck, passes);
        }
        out_put3(out, hash, "\n", "");
    }
}

int source_fold(struct checker* ck, char* passes) {
    struct unit*  u = ck->u;
    struct graph* g = u->bound ? u->bound : directory_graph(ck, passes);
    for (uint32_t n = ck->source_calls; n; n = u->nodes[n].d) {
        struct node*       call = &u->nodes[n];
        const struct node* a = &u->nodes[call->b];
        call->c = UINT32_MAX; /* leave an invalid operand for the checker to diagnose */
        if (!call->b || a->next || a->kind != N_NAME || u->tok_local[a->tok])
            continue; /* diagnosed by the checker */
        uint32_t d = names_lookup(ck, a->tok);
        if (!d
            || (ck->defs[d].kind != D_TYPE
                && (ck->defs[d].kind != D_FN || !u->nodes[ck->defs[d].node].c)))
            continue;
        if (ck->errors) {
            call->c = 0; /* a source the checker accepts, in a tree with no program to make */
            continue;
        }
        char name[DEF_STR_MAX];
        if (!u->bound && !directory_source(g, d))
            return 0;
        const uint8_t* hash =
            u->bound ? graph_model_source(g, def_str(ck, d, name)) : graph_source_id(g, d);
        if (!hash) {
            out_put3(u->err, "lang: missing bound source for ", name, "\n");
            return 0;
        }
        if (ck->cfield_count > CFIELDS_MAX - 4) {
            out_put(u->err, "lang: sourceof exceeds shared constant field space\n");
            return 0;
        }
        call->c = ck->cfield_count;
        memcpy(&ck->cfields[call->c], hash, 32);
        ck->cfield_count += 4;
    }
    ck->source_fields = ck->cfield_count;
    ck->source_calls = 0;
    return 1;
}

/* Read a name and advance past its terminator. */
static const char* read_name(const uint8_t** at, const uint8_t* end) {
    const uint8_t* s = *at;
    const uint8_t* nul = memchr(s, 0, (size_t)(end - s));
    if (nul == NULL || !graph_full_word(s, (uint32_t)(nul - s))) {
        return NULL;
    }
    *at = nul + 1;
    return (const char*)s;
}

int graph_group_read(
    const uint8_t* p, uint32_t len, uint32_t count, struct source_member* members) {
    const uint8_t* end = p + len;
    const char*    prev = NULL;
    for (uint32_t i = 0; i < count; i++) {
        struct source_member m;
        m.name = read_name(&p, end);
        if (m.name == NULL || (prev && strcmp(prev, m.name) >= 0) || end - p < 36) {
            return 0;
        }
        prev = m.name;
        m.text = p;
        m.count = get32(p + 32);
        p += 36;
        m.edges = p;
        const char* last = NULL;
        for (uint32_t j = 0; j < m.count; j++) {
            const char* name = read_name(&p, end);
            if (name == NULL || (last && strcmp(last, name) >= 0) || end - p < 32) {
                return 0;
            }
            last = name;
            p += 32;
        }
        members[i] = m;
    }
    return p == end;
}

void graph_source_begin(struct graph* g) {
    g->source_cache->member_count = 0;
}

/* A group's content hash selects its slot. A miss parses every member once,
 * even when a namespace interleaves selectors of different groups. */
static int recursive_member(
    struct graph* g, const uint8_t hash[32], uint32_t index, struct source_member* out) {
    struct source_cache* w = g->source_cache;
    if (w->member_count == 0) {
        memset(w->groups, 0, sizeof w->groups);
    }
    uint32_t slot = get32(hash) % DEFS_MAX;
    while (w->groups[slot].hash && memcmp(w->groups[slot].hash, hash, 32) != 0) {
        slot = (slot + 1) % DEFS_MAX;
    }
    struct read_group* group = &w->groups[slot];
    if (!group->hash) {
        const uint8_t* b;
        uint32_t       len;
        if (!graph_object_get(g, g->r0, hash, KIND_GROUP, &b, &len) || len < 4) {
            return 0;
        }
        uint32_t count = get32(b);
        if (count < 2 || count > DEFS_MAX || index >= count) {
            return 0;
        }
        /* A diff or merge can read several whole trees in one transaction. */
        if (count > DEFS_MAX - w->member_count) {
            memset(w->groups, 0, sizeof w->groups);
            w->member_count = 0;
            group = &w->groups[get32(hash) % DEFS_MAX];
        }
        if (!graph_group_read(b + 4, len - 4, count, w->members + w->member_count)) {
            return 0;
        }
        *group = (struct read_group){ hash, w->member_count, count };
        w->member_count += count;
    }
    if (index >= group->count) {
        return 0;
    }
    *out = w->members[group->first + index];
    return 1;
}

int graph_source_member(struct graph* g, const uint8_t hash[32], struct source_member* out) {
    const uint8_t* b;
    uint32_t       len;
    if (!graph_object_get(g, g->r0, hash, 0, &b, &len)) {
        return 0;
    }
    if (b[-1] == KIND_DEF) { /* A namespace written before source edges. */
        *out = (struct source_member){ .text = hash };
        return 1;
    }
    if (b[-1] == KIND_MEMBER && len == 36 && recursive_member(g, b, get32(b + 32), out)) {
        return 1;
    }
    if (b[-1] == KIND_GROUP && len >= 4 && get32(b) == 1
        && graph_group_read(b + 4, len - 4, 1, out))
    {
        return 1;
    }
    out_put(g->err, "lang: invalid source definition object\n");
    return 0;
}
