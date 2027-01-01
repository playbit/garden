/* Immutable closures and replica-local retention (docs/store.md). */
#include <stdlib.h>
#include <string.h>
#include "lang/graph_in.h"
#include "lang/share.h"

#define PIN           'p'
#define RUN_PIN       'q'
#define LARGE_RUN_PIN 'r'
#define RUN_CHECK     'R'
/* Older Source walks every run-only q at startup and exits on overflow.
 * Keep larger closures out of its scan, even on the same version 7 disk. */
#define V1_OBJECTS 1024u
#define V1_BYTES   (4u << 20)
#define PENDING    'f'

static void local_key(uint8_t key[33], uint8_t prefix, const uint8_t hash[32]) {
    key[0] = prefix;
    memcpy(key + 1, hash, 32);
}

static int64_t table_get(
    const struct share_table* t, const uint8_t hash[32], const uint8_t** bytes) {
    uint32_t low = 0, high = t->count;
    while (low < high) {
        uint32_t mid = low + (high - low) / 2;
        int      order = memcmp(t->entries[mid].hash, hash, 32);
        if (!order) {
            *bytes = (const uint8_t*)t + t->entries[mid].at;
            return t->entries[mid].size;
        }
        if (order < 0)
            low = mid + 1;
        else
            high = mid;
    }
    return KV_E_NOTFOUND;
}

static int64_t store_get(struct graph* g, const uint8_t hash[32], const uint8_t** bytes) {
    struct kvt_entry e;
    uint8_t          key[33];
    local_key(key, KEY_OBJECT, hash);
    int64_t n = kvt_get(&g->t, g->r0, key, sizeof key, &e);
    if (n >= 0)
        *bytes = e.value;
    else if (n == KV_E_NOTFOUND)
        n = kv_get(g->s, g->r1, key, sizeof key, bytes);
    return n;
}

int share_lookup(struct graph* g, const uint8_t hash[32], const uint8_t** bytes) {
    uint8_t actual[32];
    int64_t n = g->s ? store_get(g, hash, bytes) : table_get(g->objects, hash, bytes);
    if (n == KV_E_NOTFOUND)
        return 0;
    if (n < 2 || n > KVT_VALUE_MAX)
        return -1;
    sha256(*bytes, (uint32_t)n, actual);
    return memcmp(actual, hash, 32) ? -1 : (int)n;
}

#define ASKED_MAX 4096u /* a slot is taken by the last to want it */

/* The inventory stays live across the binding and program checks. */
struct walk {
    struct share_entry   entries[SHARE_OBJECTS];
    uint16_t             slots[2 * SHARE_OBJECTS]; /* entry index + 1, zero empty */
    const uint8_t*       objects[SHARE_OBJECTS];
    struct source_member members[SHARE_OBJECTS];
    int                  missing;
    uint8_t              failed[32]; /* the object a lookup did not give */
    /* A read by name: each model namespace's object in the tree, no bytes
     * where the tree has none. */
    struct ns_object trees[NS_MAX + 1];
    bool             grown, disagrees;
    /* Plain names of nothing already looked for in this read of the unit. */
    struct {
        uint32_t tok;
        uint16_t ns;
        bool     unit;
    } asked[ASKED_MAX];
};
size_t graph_walk_bytes(void) {
    return sizeof(struct walk);
}
_Static_assert(SHARE_OBJECTS <= UINT16_MAX, "one-based inventory index");

static uint32_t slot_of(struct walk* w, const uint8_t hash[32]) {
    /* At most half full. Only verified hashes enter this table. */
    uint32_t slot = get32(hash) % (2 * SHARE_OBJECTS);
    while (w->slots[slot]) {
        uint32_t i = w->slots[slot] - 1;
        if (!memcmp(w->entries[i].hash, hash, 32))
            break;
        slot = (slot + 1) % (2 * SHARE_OBJECTS);
    }
    return slot;
}

static int visit(struct graph* g, struct share_inventory* inv, const uint8_t hash[32]) {
    struct walk* w = g->walk;
    uint32_t     slot = slot_of(w, hash);
    if (w->slots[slot])
        return w->slots[slot] - 1;
    if (inv->count == SHARE_OBJECTS) {
        out_printf(
            g->err,
            "source: closure exceeds %u distinct objects (%u bytes so far)\n",
            SHARE_OBJECTS,
            inv->bytes);
        return -1;
    }
    uint32_t i = inv->count;
    int      n = share_lookup(g, hash, &w->objects[i]);
    if (n == 0)
        w->missing = 1;
    if (n <= 0) {
        memcpy(w->failed, hash, 32);
        return -1;
    }
    /* Past the count, the entry names the object that did not fit. */
    memcpy(inv->entries[i].hash, hash, 32);
    if ((uint32_t)n > SHARE_BYTES - inv->bytes) {
        out_printf(
            g->err, "source: closure exceeds %u encoded bytes at object %u\n", SHARE_BYTES, i + 1);
        return -1;
    }
    w->slots[slot] = (uint16_t)(i + 1);
    inv->entries[i].size = (uint32_t)n;
    inv->bytes += (uint32_t)n;
    inv->count++;
    return (int)i;
}

/* Decode the complete group even when only one member's name is wanted. */
static uint32_t read_group(struct graph* g, const uint8_t* b, uint32_t len) {
    if (len < 5 || *b != KIND_GROUP)
        return 0;
    uint32_t count = get32(b + 1);
    if (count > SHARE_OBJECTS) {
        out_printf(g->err, "source: group has %u members, limit %u\n", count, SHARE_OBJECTS);
        return 0;
    }
    return graph_group_read(b + 5, len - 5, count, g->walk->members) ? count : 0;
}

/* Roots and external edges name a single definition, including a
 * member of a recursive group through its selector. Check the edge
 * even when another root already reached the object in a different role. */
static int reference(struct graph* g, struct share_inventory* inv, const uint8_t hash[32]) {
    int i = visit(g, inv, hash);
    if (i < 0)
        return 0;
    const uint8_t* b = g->walk->objects[i];
    return *b == KIND_MEMBER
        || (*b == KIND_GROUP && inv->entries[i].size >= 5 && get32(b + 1) == 1);
}

/* The namespace comes first, followed by its members in file order.
 * Only a definition carries a full name, so require at least one. */
static int namespace_roots(struct graph* g, struct share_inventory* inv, struct ns_object* ns) {
    if (!graph_ns_parse(g, g->walk->objects[0] + 1, inv->entries[0].size - 1, ns, "shared"))
        return 0;
    if (ns->children) {
        out_put(g->err, "source: cannot share a namespace with children\n");
        return 0;
    }
    struct ns_item item;
    uint32_t       off = ns->entries_off;
    for (uint32_t i = 0; i < ns->entries; i++, off += item.size) {
        graph_item_at(ns->b, ns->len, off, 0, &item);
        if (item.tag == TAG_DEF && !reference(g, inv, item.hash))
            return 0;
    }
    if (inv->count == 1)
        out_put(g->err, "source: no definitions in shared namespace\n");
    return inv->count > 1;
}

/* The closure walk adds definitions in dependency and recursive group
 * order. Check that the direct hashes select exactly one namespace, then
 * restore its order, heading and free comments before parsing the model. */
static int namespace_order(struct graph* g, const struct ns_object* ns, uint32_t count) {
    struct graph_model* m = g->m;
    struct walk*        w = g->walk;
    uint32_t*           order = (void*)g->passes;
    memset(order, 0, count * sizeof *order);
    uint32_t target = 0;
    for (uint32_t n = 1; n < m->ns_count; n++) {
        for (uint32_t e = m->ns[n].first; e; e = m->e[e].next) {
            uint32_t slot = w->slots[slot_of(w, m->e[e].source)];
            if (slot < 2 || slot - 2 >= count)
                continue;
            if ((target && target != n) || order[slot - 2])
                return 0;
            target = n;
            order[slot - 2] = e;
        }
    }
    if (!target || m->ns[target].count != count)
        return 0;
    struct graph_ns* file = &m->ns[target];
    file->comment = graph_pool_add(g, m, ns->b + NS_HEAD, ns->comment_len);
    if (file->comment == UINT32_MAX)
        return 0;
    file->comment_len = ns->comment_len;
    file->first = file->last = file->count = 0;
    struct ns_item item;
    uint32_t       off = ns->entries_off, d = 0;
    for (uint32_t i = 0; i < ns->entries; i++, off += item.size) {
        graph_item_at(ns->b, ns->len, off, 0, &item);
        uint32_t e;
        if (item.tag == TAG_FREE) {
            e = graph_model_entry_new(g, m, GE_FREE, "", 0, item.text, item.text_len);
            if (!e)
                return 0;
        } else {
            if (d == count || !(e = order[d++]) || m->e[e].name_len != item.name_len
                || memcmp(m->text + m->e[e].name, item.name, item.name_len))
                return 0;
        }
        graph_model_append(m, target, e);
    }
    return 1;
}

/* An in-group edge has no physical selector. Recreate each member's
 * identity for the compiler's binding check, without inventing an object
 * to request. Every external edge, including a selector, is visited. */
static int group(
    struct graph*           g,
    struct share_inventory* inv,
    uint32_t                i,
    int                     root_group,
    uint32_t                index,
    char                    name[DEF_STR_MAX]) {
    struct walk* w = g->walk;
    uint32_t     count = read_group(g, w->objects[i], inv->entries[i].size);
    if (!count || (root_group && index >= count))
        return 0;
    if (count > inv->max_group)
        inv->max_group = count;
    if (root_group && name)
        strcpy(name, w->members[index].name);
    for (uint32_t j = 0; j < count; j++) {
        struct source_member* m = &w->members[j];
        int                   t = visit(g, inv, m->text);
        if (t < 0 || w->objects[t][0] != KIND_DEF)
            return 0;
        if (name) {
            const uint8_t* identity = inv->entries[i].hash;
            uint8_t        selector[37] = { KIND_MEMBER }, hash[32];
            if (count > 1) {
                memcpy(selector + 1, identity, 32);
                put32(selector + 33, j);
                sha256(selector, sizeof selector, hash);
                identity = hash;
            }
            if (!graph_model_member(
                    g, m->name, identity, w->objects[t] + 1, inv->entries[t].size - 1))
                return 0;
        }
        const uint8_t* edge = m->edges;
        for (uint32_t e = 0; e < m->count; e++) {
            edge += strlen((const char*)edge) + 1;
            if (memcmp(edge, graph_zero_hash, 32) && !reference(g, inv, edge))
                return 0;
            edge += 32;
        }
    }
    return 1;
}

/* KV and KVT reader values stay at distinct, stable offsets in the
 * mapping for the life of the snapshot. Never mark a writer address.
 * Use idle compiler pass memory, clearing bits only for pages we mark. */
struct marks {
    uint8_t initialized[KV_PAGES_MAX / 8];
    uint8_t bits[KV_PAGES_MAX][KV_PAGE_SIZE / 8];
};

size_t share_marks_bytes(void) {
    return sizeof(struct marks);
}

static int marked(struct graph* g, const uint8_t* value, int set) {
    struct marks* m = (void*)g->passes;
    size_t        offset = (size_t)(value - g->s->base);
    size_t        page = offset / KV_PAGE_SIZE;
    uint8_t       used = (uint8_t)(1u << (page % 8));
    if (!(m->initialized[page / 8] & used)) {
        if (!set)
            return 0;
        m->initialized[page / 8] |= used;
        memset(m->bits[page], 0, sizeof m->bits[page]);
    }
    uint8_t* v = &m->bits[page][offset % KV_PAGE_SIZE / 8];
    uint8_t  mask = (uint8_t)(1u << (offset % 8));
    int      prior = (*v & mask) != 0;
    if (set)
        *v |= mask;
    return prior;
}

/* Protect the cached copy even if lookup preferred authored source. */
static int protect(struct graph* g, const uint8_t hash[32]) {
    uint8_t        key[33];
    const uint8_t* v;
    local_key(key, KEY_OBJECT, hash);
    int64_t n = kv_get(g->s, g->r1, key, sizeof key, &v);
    if (n == KV_E_NOTFOUND)
        return 1;
    if (n <= 0)
        return 0;
    marked(g, v, 1);
    return 1;
}

enum read_mode { DEFINITION, SNAPSHOT, COLLECT };

/* Collection and source-only reads follow stored edges
 * without rebuilding a compiler model. Drain each root before advancing
 * the reader, sharing marks but never its transfer or member budgets. */
static int read_closure(
    struct graph*           g,
    const uint8_t           roots[],
    uint32_t                count,
    struct share_inventory* inv,
    char                    name[DEF_STR_MAX],
    enum read_mode          mode) {
    struct walk* w = g->walk;
    w->missing = 0;
    memset(w->slots, 0, sizeof w->slots);
    inv->entries = w->entries;
    inv->count = inv->bytes = inv->max_group = 0;
    if (name)
        graph_model_clear(g->m);
    struct ns_object ns;
    uint32_t         direct = 0;
    if (mode == SNAPSHOT || mode == COLLECT) {
        if (visit(g, inv, roots) < 0)
            return 0;
        if (*w->objects[0] == KIND_NS) {
            if (!namespace_roots(g, inv, &ns))
                return 0;
            direct = inv->count - 1;
            if (name)
                name[0] = 0;
        }
    }
    if (!direct) {
        for (uint32_t i = 0; i < count; i++)
            if (!reference(g, inv, roots + 32 * i))
                return 0;
    }
    uint32_t root_group = 0, index = 0;
    for (uint32_t i = 0; i < inv->count; i++) {
        const uint8_t* b = w->objects[i];
        uint32_t       len = inv->entries[i].size;
        if (mode == COLLECT) {
            if (marked(g, b, 1))
                continue;
            if (!protect(g, inv->entries[i].hash))
                return 0;
        }
        switch (*b) {
            case KIND_NS:
                if (i || !direct)
                    return 0;
                break;
            case KIND_DEF:
                if (b[len - 1] != '\n' || memchr(b + 1, 0, len - 1))
                    return 0;
                break;
            case KIND_MEMBER: {
                if (len != 37)
                    return 0;
                int k = visit(g, inv, b + 1);
                if (k < 0 || w->objects[k][0] != KIND_GROUP || inv->entries[k].size < 5
                    || get32(w->objects[k] + 1) < 2 || get32(b + 33) >= get32(w->objects[k] + 1))
                    return 0;
                if (!i) {
                    root_group = (uint32_t)k;
                    index = get32(b + 33);
                }
                break;
            }
            case KIND_GROUP:
                if (!group(g, inv, i, i == root_group, index, name))
                    return 0;
                break;
            default: return 0;
        }
    }
    return !direct || !name || namespace_order(g, &ns, direct);
}

enum share_result share_source(
    struct graph* g, const uint8_t* roots, uint32_t count, struct share_inventory* inv) {
    if (!count || count > SHARE_OBJECTS)
        return SHARE_ERROR;
    if (!read_closure(g, roots, count, inv, NULL, DEFINITION))
        return g->walk->missing ? SHARE_MISSING : SHARE_ERROR;
    return SHARE_OK;
}

enum share_result share_bind(
    struct graph* g, const uint8_t* roots, uint32_t count, struct share_inventory* inv) {
    char name[DEF_STR_MAX];
    if (!count || count > SHARE_OBJECTS)
        return SHARE_ERROR;
    if (!read_closure(g, roots, count, inv, name, DEFINITION))
        return g->walk->missing ? SHARE_MISSING : SHARE_ERROR;
    return SHARE_OK;
}

/* ---- a definition by its name in a stored tree ------------------------------ */

static int disagree(struct graph* g) {
    if (!g->walk->disagrees)
        out_put(g->err, "lang: stored source references disagree with the namespace\n");
    g->walk->disagrees = true;
    return 0;
}

static int tree_open(struct graph* g, const uint8_t hash[32], struct ns_object* ns) {
    const uint8_t* b;
    uint32_t       len;
    char           s[65];
    graph_hex(hash, s);
    return graph_object_get(g, g->r0, hash, KIND_NS, &b, &len) && graph_ns_parse(g, b, len, ns, s);
}

/* The definition or namespace named s. graph_ns_parse refuses a second. */
static int item_named(const struct ns_object* ns, const char* s, uint32_t len, struct ns_item* it) {
    uint32_t off = ns->entries_off;
    for (uint32_t i = 0; i < ns->entries + ns->children; i++, off += it->size) {
        graph_item_at(ns->b, ns->len, off, i >= ns->entries, it);
        if (it->tag != TAG_FREE && it->name_len == len && !memcmp(it->name, s, len))
            return 1;
    }
    return 0;
}

/* The source hash the tree at root gives the full name: 1, 0 for none, or
 * -1 said. Reads only the namespaces the name is in. */
static int tree_name(struct graph* g, const uint8_t root[32], const char* full, uint8_t hash[32]) {
    struct ns_object ns;
    struct ns_item   it;
    const uint8_t*   at = root;
    /* Bound: each turn consumes a word and its dot. */
    for (;;) {
        const char* dot = strchr(full, '.');
        uint32_t    len = dot ? (uint32_t)(dot - full) : (uint32_t)strlen(full);
        if (!tree_open(g, at, &ns))
            return -1;
        if (!item_named(&ns, full, len, &it) || it.tag != (dot ? TAG_NS : TAG_DEF))
            return 0;
        at = it.hash;
        if (!dot) {
            memcpy(hash, at, 32);
            return 1;
        }
        full = dot + 1;
    }
}

/* The tree's object of model namespace n, under its parent's. */
static int tree_child(struct graph* g, uint32_t n) {
    struct graph_ns*  ns = &g->m->ns[n];
    struct ns_object* trees = g->walk->trees;
    struct ns_item    it;
    if (!trees[ns->parent].len
        || !item_named(&trees[ns->parent], g->m->text + ns->name, ns->name_len, &it)
        || it.tag != TAG_NS)
        return disagree(g);
    return tree_open(g, it.hash, &trees[n]);
}

/* Every definition of the closure is the tree's of that name, and stands
 * in the tree's order, in which the checker numbers and reports them. A
 * namespace is made after its parent. */
static int tree_agrees(struct graph* g, const uint8_t root[32]) {
    struct graph_model* m = g->m;
    struct walk*        w = g->walk;
    uint32_t*           list = (void*)g->passes;
    if (!tree_open(g, root, &w->trees[1]))
        return 0;
    for (uint32_t n = 1; n < m->ns_count; n++) {
        if (n > 1 && !tree_child(g, n))
            return 0;
        uint32_t count = 0, placed = 0;
        for (uint32_t e = m->ns[n].first; e; e = m->e[e].next)
            list[count++] = e;
        m->ns[n].first = m->ns[n].last = m->ns[n].count = 0;
        struct ns_item it;
        uint32_t       off = w->trees[n].entries_off;
        for (uint32_t i = 0; i < w->trees[n].entries && placed < count; i++, off += it.size) {
            graph_item_at(w->trees[n].b, w->trees[n].len, off, 0, &it);
            if (it.tag != TAG_DEF)
                continue;
            for (uint32_t k = placed; k < count; k++) {
                const struct graph_entry* e = &m->e[list[k]];
                if (e->name_len != it.name_len || memcmp(m->text + e->name, it.name, it.name_len))
                    continue;
                if (memcmp(e->source, it.hash, 32))
                    return disagree(g);
                graph_model_append(m, n, list[k]);
                list[k] = list[placed++];
                break;
            }
        }
        if (placed != count)
            return disagree(g);
    }
    return 1;
}

/* Whether the word at tok finds the stored definition hash of model
 * namespace n, as names_build and plain_lookup have it. The root's functions
 * without a body declare builtins and are no names, and a constant with a
 * lower-case name is a unit, found only where a unit would do. */
static int finds(struct graph* g, uint32_t n, const uint8_t hash[32], uint32_t tok, int unit) {
    struct source_member m;
    const uint8_t*       text;
    uint32_t             len, quotes = 0;
    if (!graph_source_member(g, hash, &m) || !graph_def_get(g, m.text, &text, &len)) {
        g->walk->disagrees = true; /* said */
        return 0;
    }
    unsigned first = T_COMMENT;
    for (uint32_t i = 0; i < len;) {
        struct tok t;
        lex((const char*)text + i, len - i, 0, &t, 1, &quotes);
        if (first == T_COMMENT)
            first = t.kind;
        if (t.kind == T_EQ || (first != T_COMMENT && first != T_FN))
            break;
        if (t.kind == T_EOF)
            return n != 1;
        i += t.off + t.len;
    }
    return first != T_CONST || unit || g->u.toks[tok].kind != T_LOWER;
}

/* What the tree has at a word in model namespace n: 0 when that says
 * nothing new. A definition the closure lacks is one the record left out.
 * A namespace it lacks is made, so that the name's diagnostic is the
 * tree's, and the closure read again. */
enum word { WORD_NONE, WORD_DEF, WORD_NEW, WORD_NS };
static enum word tree_word(struct graph* g, uint32_t n, uint32_t tok, int unit, uint32_t* child) {
    struct graph_model* m = g->m;
    const char*         s = g->u.src + g->u.toks[tok].off;
    uint32_t            len = g->u.toks[tok].len;
    struct ns_item      it;
    if (!item_named(&g->walk->trees[n], s, len, &it))
        return WORD_NONE;
    if (it.tag == TAG_DEF)
        return finds(g, n, it.hash, tok, unit) ? WORD_DEF : WORD_NONE;
    for (uint32_t c = 2; c < m->ns_count; c++) {
        if (m->ns[c].parent == n && m->ns[c].name_len == len
            && !memcmp(m->text + m->ns[c].name, s, len))
        {
            *child = c;
            return WORD_NS;
        }
    }
    uint32_t c = graph_model_ns_new(g, m, n, s, len);
    if (!c) {
        g->walk->disagrees = true; /* said */
        return WORD_NEW;
    }
    memset(&g->walk->trees[c], 0, sizeof g->walk->trees[c]);
    if (it.tag == TAG_BINARY) {
        m->ns[c].is_binary = 1;
        memcpy(m->ns[c].digest, it.hash, 32);
    } else if (!tree_open(g, it.hash, &g->walk->trees[c])) {
        g->walk->disagrees = true; /* said */
    }
    g->walk->grown = true;
    return WORD_NEW;
}

/* Whether the same plain name was looked for from n before. */
static bool asked(struct graph* g, uint32_t n, uint32_t tok, int unit) {
    const struct tok* t = &g->u.toks[tok];
    uint32_t          h = 2166136261u ^ n ^ (uint32_t)unit << 16;
    for (uint32_t i = 0; i < t->len; i++)
        h = (h ^ (uint8_t)g->u.src[t->off + i]) * 16777619u;
    h = (h ^ h >> 15) % ASKED_MAX;
    uint32_t          old = g->walk->asked[h].tok;
    const struct tok* o = &g->u.toks[old];
    bool same = old && g->walk->asked[h].ns == n && g->walk->asked[h].unit == !!unit
             && o->len == t->len && !memcmp(g->u.src + o->off, g->u.src + t->off, t->len);
    g->walk->asked[h].tok = tok;
    g->walk->asked[h].ns = (uint16_t)n;
    g->walk->asked[h].unit = unit;
    return same;
}

void graph_absent(struct graph* g, uint32_t ns, uint32_t qual, uint32_t tok, int unit) {
    const struct unit*        u = &g->u;
    const struct graph_model* m = g->m;
    if (!g->partial || g->walk->disagrees)
        return;
    uint32_t n = 1;
    while (n < m->ns_count && !(m->ns[n].file && u->files[m->ns[n].file - 1].ns == ns))
        n++;
    if (!qual && !u->toks[tok].full && asked(g, n, tok, unit))
        return;
    uint32_t  head = qual ? u->nodes[qual].tok : tok, child = 0;
    enum word found = WORD_NONE;
    if (u->toks[head].full)
        n = 1;
    /* The rule's walk outward. A name passes over a namespace of its name,
     * a qualifier's first word stops at the nearest of either. */
    for (; n; n = u->toks[head].full ? 0 : m->ns[n].parent) {
        found = tree_word(g, n, head, qual ? 0 : unit, &child);
        if (found != WORD_NONE && !(found == WORD_NS && !qual))
            break;
    }
    if (qual && found == WORD_NS) {
        for (uint32_t q = u->nodes[qual].next; q && found == WORD_NS; q = u->nodes[q].next)
            found = tree_word(g, child, u->nodes[q].tok, 1, &child);
        if (found == WORD_NS)
            found = tree_word(g, child, tok, 1, &child);
        else if (found == WORD_DEF)
            return; /* a definition is no qualifier: the name is of nothing */
    } else if (qual) {
        return;
    }
    if (found == WORD_DEF)
        disagree(g);
}

int share_named(
    struct graph*           g,
    const uint8_t           root[32],
    const char* const*      names,
    uint32_t                count,
    struct share_inventory* inv) {
    uint8_t hashes[3][32];
    char    name[DEF_STR_MAX];
    for (uint32_t i = 0; i < count; i++) {
        int found = tree_name(g, root, names[i], hashes[i]);
        if (!found)
            out_put3(g->err, "lang: no definition named ", names[i], "\n");
        if (found <= 0)
            return 2;
        /* An older tree's definition is its text, which records no
         * reference. Only the whole tree says what its names mean. */
        const uint8_t* b;
        uint32_t       len;
        if (!graph_object_get(g, g->r0, hashes[i], 0, &b, &len))
            return 2;
        if (b[-1] == KIND_DEF)
            return graph_tree_read(g, root, 0);
    }
    g->walk->disagrees = false;
    memset(g->walk->failed, 0, 32);
    if (!read_closure(g, hashes[0], count, inv, name, DEFINITION)) {
        const uint8_t* b;
        uint32_t       len;
        if (!memcmp(g->walk->failed, graph_zero_hash, 32)
            || graph_object_get(g, g->r0, g->walk->failed, 0, &b, &len))
            out_put(g->err, "lang: invalid stored source closure\n");
        return 2;
    }
    if (!tree_agrees(g, root))
        return 2;
    g->partial = true;
    /* Bound: each turn but the last makes a namespace of the tree's. */
    int status;
    do {
        g->walk->grown = false;
        memset(g->walk->asked, 0, sizeof g->walk->asked);
        status = graph_read_loaded(g, 0);
    } while (!status && !g->walk->disagrees && g->walk->grown);
    g->partial = false;
    return status || g->walk->disagrees ? 2 : 0;
}

static void skip_summary(void* arg, const char* bytes, uint32_t len) {
    (void)arg;
    (void)bytes;
    (void)len;
}

static enum share_result checked(
    struct graph*           g,
    const uint8_t           root[32],
    struct share_inventory* inv,
    char                    name[DEF_STR_MAX],
    enum read_mode          mode) {
    if (!read_closure(g, root, 1, inv, name, mode))
        return g->walk->missing ? SHARE_MISSING : SHARE_ERROR;
    if (graph_read_loaded(g, 0) != 0)
        return SHARE_ERROR;
    /* Only the current program check can supply a member hash. */
    memset(g->ck->program_hash, 0, g->ck->def_count * sizeof g->ck->program_hash[0]);
    uint32_t entry = *name ? names_full(g->ck, name) : 0;
    if (entry && g->ck->defs[entry].kind == D_FN) {
        if (prepare_program(g->ck, g->passes, name))
            return SHARE_ERROR;
    } else {
        if (mode != SNAPSHOT || (*name && (!entry || g->ck->defs[entry].kind != D_CONST)))
            return SHARE_ERROR;
        struct out summary = { skip_summary, NULL };
        if (run_tree(g->ck, g->passes, &summary))
            return SHARE_ERROR;
        g->ck->root = 0;
    }
    /* The walk loaded only this closure: every blob constant in it belongs
     * to it. By how each is written, since the check above judged only the
     * root program's definitions and a program named through prog has
     * slots of its own. */
    inv->assets.count = 0;
    for (uint32_t d = 1; d < g->ck->def_count; d++) {
        uint8_t           id[32];
        const struct def* def = &g->ck->defs[d];
        if (def->kind != D_CONST || !def->node)
            continue;
        const struct node* value = &g->u.nodes[g->u.nodes[def->node].b];
        if (value->kind != N_BLOB || !blob_id(&g->u, value->tok, id))
            continue;
        uint32_t j = 0;
        while (j < inv->assets.count && memcmp(inv->assets.entries[j].id, id, 32) < 0)
            j++;
        struct share_asset* a = &inv->assets.entries[j];
        if (j < inv->assets.count && !memcmp(a->id, id, 32))
            continue;
        if (inv->assets.count == BLOBS_MAX) {
            out_printf(
                g->err,
                "source: the program and those it names reach more than %u blobs\n",
                BLOBS_MAX);
            return SHARE_ERROR;
        }
        memmove(a + 1, a, (inv->assets.count - j) * sizeof *a);
        inv->assets.count++;
        memcpy(a->id, id, 32);
    }
    return SHARE_OK;
}

enum share_result share_snapshot(
    struct graph* g, const uint8_t root[32], struct share_inventory* inv, char name[DEF_STR_MAX]) {
    return checked(g, root, inv, name, SNAPSHOT);
}

enum share_result share_walk(
    struct graph* g, const uint8_t root[32], struct share_inventory* inv, char name[DEF_STR_MAX]) {
    return checked(g, root, inv, name, DEFINITION);
}

/* Every mutation targets the plain map in root 1. The owner serializes
 * operations and settles successful commits to the space. */
static int finish(struct graph* g, int ok) {
    if (!ok) {
        kv_abort(g->s, KV_WRITER);
        return 0;
    }
    if (kv_commit(g->s, KV_WRITER) < 0)
        return 0;
    g->changed = 1;
    return 1;
}

static int valid_pin_flags(const uint8_t* value, int64_t len) {
    return len == 1 && *value && !(*value & ~(SHARE_INSTALLED | SHARE_PUBLISHED));
}

static int pin_flags(struct graph* g, int64_t txn, const uint8_t root[32]) {
    uint8_t        key[33];
    const uint8_t* v = NULL;
    local_key(key, PIN, root);
    int64_t n = kv_get(g->s, txn, key, sizeof key, &v);
    if (n != KV_E_NOTFOUND && !valid_pin_flags(v, n))
        return -1;
    int flags = n == KV_E_NOTFOUND ? 0 : *v;
    for (uint8_t kind = RUN_PIN; kind <= LARGE_RUN_PIN; kind++) {
        key[0] = kind;
        n = kv_get(g->s, txn, key, sizeof key, &v);
        if (n == KV_E_NOTFOUND)
            continue;
        if (n != 1 || *v != (kind == RUN_PIN ? 1 : 2) || (flags & SHARE_ON_DEMAND))
            return -1;
        flags |= SHARE_ON_DEMAND;
    }
    return flags;
}

/* The adjacent key families may retain the same root. Count and walk
 * it once, leaving installed/published records readable by older systems. */
int share_roots(struct graph* g, struct share_roots* roots) {
    roots->count = 0;
    struct kv_cursor c;
    uint8_t          prefix = PIN;
    int64_t          r = kv_seek(g->s, g->r1, &c, &prefix, 1);
    while (!r && c.key_len && c.key[0] >= PIN && c.key[0] <= LARGE_RUN_PIN) {
        if (c.key_len != 33)
            return 0;
        uint32_t i = 0;
        while (i < roots->count && memcmp(roots->id[i], c.key + 1, 32))
            i++;
        if (i == roots->count) {
            int flags = pin_flags(g, g->r1, c.key + 1);
            if (i == SHARE_PINS_MAX || flags < 1)
                return 0;
            memcpy(roots->id[i], c.key + 1, 32);
            roots->flags[i] = (uint8_t)flags;
            roots->count++;
        }
        r = kv_next(g->s, &c);
    }
    return !r || r == KV_E_NOTFOUND;
}

int share_pinned(struct graph* g, const uint8_t root[32], enum share_pin flag) {
    int f = pin_flags(g, g->r1, root);
    return f > 0 && (f & flag);
}

/* A run check records only the retention facts established by share_walk.
 * The local record is the transaction followed by at most SHARE_PINS_MAX
 * (source hash, one-byte blob count, blob IDs) tuples and a checksum.
 * Either root changing invalidates the set, including a sweep by an older
 * collector. Compaction preserves the root transactions.
 * Never use this for launch or collection. */
_Static_assert(
    BLOBS_MAX <= UINT8_MAX && 8 + SHARE_PINS_MAX * (33 + 32 * BLOBS_MAX) + 32 <= GRAPH_OBJECT_MAX,
    "run checks fit in the graph's object scratch");
static int run_checks(struct graph* g, int64_t txn, const uint8_t** bytes) {
    uint8_t key = RUN_CHECK;
    int64_t n = kv_get(g->s, txn, &key, 1, bytes);
    if (n < 0)
        return n == KV_E_NOTFOUND ? 0 : -1;
    struct kv_stat st;
    kv_stat(g->s, &st);
    if (n < 8 + 33 + 32 || n > GRAPH_OBJECT_MAX || get64(*bytes) != st.last_write)
        return 0;
    n -= 32;
    uint8_t checksum[32];
    sha256(*bytes, (uint32_t)n, checksum);
    if (memcmp(checksum, *bytes + n, 32))
        return 0;
    int i = 8;
    for (unsigned k = 0; i < n && k < SHARE_PINS_MAX; k++) {
        if (n - i < 33 || (*bytes)[i + 32] > BLOBS_MAX)
            return 0;
        i += 33 + 32 * (*bytes)[i + 32];
    }
    return i == n ? i : 0;
}

int share_run_assets(struct graph* g, const uint8_t root[32], struct share_assets* assets) {
    const uint8_t* b;
    int            n = run_checks(g, g->r1, &b);
    for (int i = 8; i < n; i += 33 + 32 * b[i + 32]) {
        if (!memcmp(b + i, root, 32)) {
            assets->count = b[i + 32];
            memcpy(assets->entries, b + i + 33, assets->count * 32);
            return 1;
        }
    }
    return 0;
}

static int record_run(struct graph* g, const uint8_t root[32], const struct share_assets* assets) {
    const uint8_t* b;
    int            n = run_checks(g, KV_WRITER, &b);
    if (n < 0)
        return 0;
    struct kv_stat st;
    kv_stat(g->s, &st);
    uint8_t  key = RUN_CHECK;
    uint8_t* p = g->obj;
    put64(p, st.txn + 1);
    memcpy(p + 8, root, 32);
    p[40] = (uint8_t)assets->count;
    memcpy(p + 41, assets->entries, assets->count * 32);
    int      len = 41 + 32 * (int)assets->count;
    unsigned count = 1;
    for (int i = 8; i < n && count < SHARE_PINS_MAX;) {
        int size = 33 + 32 * b[i + 32];
        if (memcmp(b + i, root, 32)) {
            memcpy(p + len, b + i, size);
            len += size;
            count++;
        }
        i += size;
    }
    /* A full store can still retain the pin. The old record, if any,
     * will no longer match the committed root. */
    sha256(p, (uint32_t)len, p + len);
    int64_t r = kv_put(g->s, KV_WRITER, &key, 1, p, (uint32_t)len + 32);
    return !r || r == KV_E_FULL;
}

/* An older collector sees p or p and q. On reopening, forget run pins
 * whose cached closure it collected, or whose slot it used for a p pin. */
int share_restore_runs(struct graph* g, struct share_inventory* inv) {
    if (!graph_begin(g))
        return graph_end(g, 2);
    struct kv_cursor c;
    uint8_t          prefix = RUN_PIN;
    int64_t          r = kv_seek(g->s, g->r1, &c, &prefix, 1);
    if (r || !c.key_len || (*c.key != RUN_PIN && *c.key != LARGE_RUN_PIN))
        return graph_end(g, r == 0 || r == KV_E_NOTFOUND ? 0 : 2);
    prefix = PIN;
    r = kv_seek(g->s, g->r1, &c, &prefix, 1);
    uint32_t count = 0;
    while (!r && c.key_len && *c.key == PIN) {
        if (++count > SHARE_PINS_MAX || c.key_len != 33 || !valid_pin_flags(c.value, c.value_len))
            return graph_end(g, 2);
        r = kv_next(g->s, &c);
    }
    /* Successive downgrades can fill all three families independently. */
    uint8_t  stale[2 * SHARE_PINS_MAX][33];
    uint32_t dropped = 0;
    while (!r && c.key_len && (*c.key == RUN_PIN || *c.key == LARGE_RUN_PIN)) {
        if (c.key_len != 33)
            return graph_end(g, 2);
        int flags = pin_flags(g, g->r1, c.key + 1);
        if (flags < 0)
            return graph_end(g, 2);
        if (flags == SHARE_ON_DEMAND) {
            char name[DEF_STR_MAX];
            if (count < SHARE_PINS_MAX
                && (share_run_assets(g, c.key + 1, &inv->assets)
                    || read_closure(g, c.key + 1, 1, inv, name, DEFINITION)))
                count++;
            else {
                if ((count < SHARE_PINS_MAX && !g->walk->missing) || dropped == 2 * SHARE_PINS_MAX)
                    return graph_end(g, 2);
                memcpy(stale[dropped++], c.key, 33);
            }
        }
        r = kv_next(g->s, &c);
    }
    if (graph_end(g, r == 0 || r == KV_E_NOTFOUND ? 0 : 2))
        return 2;
    if (!dropped)
        return 0;
    if (kv_begin_write(g->s, 1) < 0)
        return 2;
    int ok = 1;
    for (uint32_t i = 0; ok && i < dropped; i++)
        ok = kv_del(g->s, KV_WRITER, stale[i], 33) == 0;
    return finish(g, ok) ? 0 : 2;
}

/* Home lists programs. Return an empty name for a namespace or constant,
 * NULL for an unavailable program. */
static const char* installed_name(struct graph* g, const uint8_t root[32]) {
    const uint8_t* b;
    int            len = share_lookup(g, root, &b);
    if (len <= 0)
        return NULL;
    if (*b == KIND_NS) {
        struct ns_object ns;
        return graph_ns_parse(g, b + 1, (uint32_t)len - 1, &ns, "installed") && !ns.children
                 ? ""
                 : NULL;
    }
    uint32_t index = 0;
    int      selector = *b == KIND_MEMBER;
    if (selector) {
        if (len != 37)
            return NULL;
        index = get32(b + 33);
        len = share_lookup(g, b + 1, &b);
        if (len <= 0)
            return NULL;
    }
    uint32_t count = read_group(g, b, (uint32_t)len);
    if (index >= count || selector != (count > 1))
        return NULL;
    /* A group stores names, not declaration kinds. Skip attached comments
     * in the root text without loading or checking its dependencies. */
    const struct source_member* m = &g->walk->members[index];
    len = share_lookup(g, m->text, &b);
    if (len <= 0 || *b != KIND_DEF)
        return NULL;
    uint32_t quotes = 0;
    for (uint32_t i = 1; i < (uint32_t)len;) {
        struct tok t;
        lex((const char*)b + i, (uint32_t)len - i, 0, &t, 1, &quotes);
        if (t.kind != T_COMMENT)
            return t.kind == T_CONST ? "" : m->name;
        i += t.off + t.len;
    }
    return NULL;
}

int share_list_installed(struct graph* g) {
    if (!graph_begin(g))
        return graph_end(g, 2);
    struct kv_cursor c;
    uint8_t          prefix = PIN;
    int64_t          r = kv_seek(g->s, g->r1, &c, &prefix, 1);
    while (r == 0 && c.key_len && c.key[0] == PIN) {
        if (c.key_len != 33 || !valid_pin_flags(c.value, c.value_len))
            return graph_end(g, 2);
        if (c.value[0] & SHARE_INSTALLED) {
            char hash[65];
            graph_hex(c.key + 1, hash);
            const char* name = installed_name(g, c.key + 1);
            if (!name || *name)
                out_printf(g->out, "%s %s\n", hash, name ? name : "<unavailable>");
        }
        r = kv_next(g->s, &c);
    }
    return graph_end(g, r == 0 || r == KV_E_NOTFOUND ? 0 : 2);
}

static int clear_pending(struct graph* g, const uint8_t root[32]) {
    const uint8_t* v;
    uint8_t        key = PENDING;
    int64_t        n = kv_get(g->s, KV_WRITER, &key, 1, &v);
    if (n == KV_E_NOTFOUND)
        return 1;
    return n >= 32 && (memcmp(v, root, 32) || kv_del(g->s, KV_WRITER, &key, 1) == 0);
}

int share_pending_root(struct graph* g, const uint8_t root[32]) {
    const uint8_t* hashes;
    uint8_t        key = PENDING;
    return kv_get(g->s, g->r1, &key, 1, &hashes) >= 32 && !memcmp(hashes, root, 32);
}

/* Keep the original f value through 1,024 objects. The larger format
 * appends a version byte so old collectors refuse it before sweeping.
 * Both keep the root first for lookup and cancellation. */
#define PENDING_V2 2u
_Static_assert(SHARE_OBJECTS * 32 + 1 <= GRAPH_OBJECT_MAX + 1, "pending fits g->obj");

static uint32_t pending_count(const uint8_t* value, int64_t len) {
    if (len <= 0 || len > SHARE_OBJECTS * 32 + 1)
        return 0;
    if (len > V1_OBJECTS * 32) {
        if (len == V1_OBJECTS * 32 + 1 || value[len - 1] != PENDING_V2)
            return 0;
        len--;
    }
    return len % 32 ? 0 : (uint32_t)len / 32;
}

static int hash_order(const void* a, const void* b) {
    return memcmp(a, b, 32);
}

/* Sort a private copy, never the order used by WANT. Bound the cost of
 * duplicate detection even for hashes chosen by a peer. */
static void ordered_hashes(struct graph* g, const struct share_inventory* inv) {
    for (uint32_t i = 0; i < inv->count; i++)
        memcpy(g->obj + 32 * i, inv->entries[i].hash, 32);
    qsort(g->obj + 32, inv->count - 1, 32, hash_order);
}

/* END always compares against this attempt's freshly written inventory.
 * A retry after reopening starts with GET, even for an older unsorted f. */
static int matches_pending(struct graph* g, const struct share_inventory* inv) {
    const uint8_t* hashes = NULL;
    uint8_t        key = PENDING;
    int64_t        len = kv_get(g->s, g->r1, &key, 1, &hashes);
    if (pending_count(hashes, len) != inv->count)
        return 0;
    ordered_hashes(g, inv);
    return !memcmp(g->obj, hashes, inv->count * 32);
}

static enum share_result pin(
    struct graph*              g,
    const uint8_t              root[32],
    enum share_pin             flag,
    struct share_inventory*    inv,
    const struct share_assets* received) {
    enum share_result result = SHARE_ERROR;
    char              name[DEF_STR_MAX];
    uint8_t           key[33];
    local_key(key, PIN, root);
    int f = graph_begin(g) ? pin_flags(g, g->r1, root) : -1;
    if (!f) {
        struct share_roots roots;
        if (!share_roots(g, &roots))
            f = -1;
        else if (roots.count == SHARE_PINS_MAX) {
            out_printf(g->err, "source: all %u source pin slots are in use\n", SHARE_PINS_MAX);
            f = -1;
        }
    }
    if (f >= 0)
        result = flag == SHARE_ON_DEMAND
                   ? share_walk(g, root, inv, name)
                   : share_snapshot(g, root, inv, name);
    if (result == SHARE_OK && !received && flag == SHARE_ON_DEMAND && !f
        && share_pending_root(g, root))
        result = SHARE_MISSING; /* Finish the peer's inventory comparison at END. */
    if (result == SHARE_OK && flag == SHARE_ON_DEMAND && g->ck->defs[g->ck->root].bedrock) {
        out_put(g->err, "source: a system root requires boot by hash\n");
        result = SHARE_ERROR;
    }
    if (received && result == SHARE_OK
        && (!matches_pending(g, inv) || received->count != inv->assets.count
            || memcmp(
                received->entries,
                inv->assets.entries,
                received->count * sizeof(struct share_asset))))
        result = SHARE_ERROR;
    if (result == SHARE_OK && inv->assets.count) {
        if (g->hold_assets && !g->hold_assets(&inv->assets))
            result = SHARE_ERROR;
        else if (received || flag != SHARE_INSTALLED || (f & SHARE_ON_DEMAND)) {
            if (!g->transfer_assets || !g->transfer_assets(&inv->assets, flag))
                result = SHARE_ERROR;
        } else {
            result = g->verify_local_assets
                       ? g->verify_local_assets(&inv->assets, share_pending_root(g, root))
                       : SHARE_ERROR;
            if (result != SHARE_OK)
                out_put(g->err, "source: cannot verify the program's local blobs\n");
        }
    }
    int retained = result == SHARE_OK && flag == SHARE_ON_DEMAND && (f & SHARE_ON_DEMAND)
                && !received && !share_pending_root(g, root);
    graph_end(g, 0);
    if (result != SHARE_OK || retained)
        return result;
    if (kv_begin_write(g->s, 1) < 0)
        return SHARE_ERROR;
    uint8_t flags = (uint8_t)((f | flag) & (SHARE_INSTALLED | SHARE_PUBLISHED));
    /* Group members can share text and need no internal selectors. Older
     * walkers bounded members separately from distinct objects. */
    int large = inv->count > V1_OBJECTS || inv->bytes > V1_BYTES || inv->max_group > V1_OBJECTS;
    if (flag == SHARE_ON_DEMAND && !(f & SHARE_INSTALLED)) {
        key[0] = large ? LARGE_RUN_PIN : RUN_PIN;
        flags = large ? 2 : 1; /* run pin format version */
    }
    int ok = kv_put(g->s, KV_WRITER, key, sizeof key, &flags, 1) == 0
          && (flag == SHARE_PUBLISHED || clear_pending(g, root));
    if (ok && (key[0] == RUN_PIN || key[0] == LARGE_RUN_PIN))
        ok = record_run(g, root, &inv->assets);
    if (ok && flag == SHARE_INSTALLED && (f & SHARE_ON_DEMAND)) {
        key[0] = large ? LARGE_RUN_PIN : RUN_PIN;
        ok = kv_del(g->s, KV_WRITER, key, sizeof key) == 0;
    }
    return finish(g, ok) ? SHARE_OK : SHARE_ERROR;
}

enum share_result share_pin(
    struct graph* g, const uint8_t root[32], enum share_pin flag, struct share_inventory* inv) {
    return pin(g, root, flag, inv, 0);
}

int share_install_received(struct share_peer* p) {
    struct share_assets advertised = p->receive.assets;
    return pin(p->g,
               p->root,
               p->on_demand ? SHARE_ON_DEMAND : SHARE_INSTALLED,
               &p->receive,
               &advertised)
        == SHARE_OK;
}

int share_drop(struct share_peer* p, const uint8_t root[32]) {
    struct graph* g = p->g;
    uint8_t       key[33];
    local_key(key, PIN, root);
    if (kv_begin_write(g->s, 1) < 0)
        return 0;
    int ok = 1;
    for (uint8_t kind = PIN; ok && kind <= LARGE_RUN_PIN; kind++) {
        key[0] = kind;
        int64_t r = kv_del(g->s, KV_WRITER, key, sizeof key);
        ok = r == 0 || r == KV_E_NOTFOUND;
    }
    if (!finish(g, ok && clear_pending(g, root)))
        return 0;
    if (!memcmp(p->root, root, 32))
        p->fetching = 0;
    return 1;
}

int share_drop_versions(struct graph* g, const uint8_t root[32], struct share_roots* dropped) {
    struct share_roots roots;
    char               name[DEF_STR_MAX] = { 0 };
    dropped->count = 0;
    if (!graph_begin(g) || !share_roots(g, &roots))
        return graph_end(g, 0);
    const char* found = installed_name(g, root);
    if (found)
        memcpy(name, found, strlen(found) + 1);
    for (uint32_t i = 0; name[0] && i < roots.count; i++) {
        if (!(roots.flags[i] & SHARE_ON_DEMAND) || !memcmp(roots.id[i], root, 32))
            continue;
        found = installed_name(g, roots.id[i]);
        if (!found || strcmp(found, name))
            continue;
        memcpy(dropped->id[dropped->count], roots.id[i], 32);
        dropped->flags[dropped->count++] = roots.flags[i];
    }
    graph_end(g, 0);
    if (!dropped->count)
        return 1;
    if (kv_begin_write(g->s, 1) < 0)
        return 0;
    int ok = 1;
    for (uint32_t i = 0; ok && i < dropped->count; i++) {
        uint8_t key[33];
        for (uint8_t kind = RUN_PIN; ok && kind <= LARGE_RUN_PIN; kind++) {
            local_key(key, kind, dropped->id[i]);
            int64_t r = kv_del(g->s, KV_WRITER, key, sizeof key);
            ok = r == 0 || r == KV_E_NOTFOUND;
        }
    }
    return finish(g, ok);
}

int share_pending(struct graph* g, const struct share_inventory* inv) {
    uint8_t key = PENDING;
    if (!inv->count || inv->count > SHARE_OBJECTS)
        return 0;
    ordered_hashes(g, inv);
    for (uint32_t i = 1; i < inv->count; i++) {
        const uint8_t* hash = g->obj + i * 32;
        if (!memcmp(hash, g->obj, 32) || !memcmp(hash, hash - 32, 32))
            return 0;
    }
    uint32_t len = inv->count * 32;
    if (inv->count > V1_OBJECTS)
        g->obj[len++] = PENDING_V2;
    if (kv_begin_write(g->s, 1) < 0)
        return 0;
    const uint8_t* old;
    int64_t        previous = kv_get(g->s, KV_WRITER, &key, 1, &old);
    if (!finish(
            g,
            (previous >= 0 || previous == KV_E_NOTFOUND)
                && kv_put(g->s, KV_WRITER, &key, 1, g->obj, len) == 0))
    {
        out_printf(g->err, "source: cannot store %u pending hashes\n", inv->count);
        return 0;
    }
    if (previous >= 0) {
        /* Replacing a failed peer's inventory must also release objects
         * it advertised outside the new set, before accepting more bytes. */
        struct share_inventory work;
        uint32_t               removed;
        return share_collect(g, &work, &removed);
    }
    return 1;
}

int share_cache(struct graph* g, const uint8_t hash[32], const uint8_t* bytes, uint32_t size) {
    uint8_t actual[32], key[33];
    if (size < 2 || size > KVT_VALUE_MAX)
        return 0;
    switch (bytes[0]) {
        case KIND_NS: {
            struct ns_object ns;
            if (!graph_ns_parse(g, bytes + 1, size - 1, &ns, "received") || ns.children)
                return 0;
            break;
        }
        case KIND_DEF:
            if (bytes[size - 1] != '\n' || memchr(bytes + 1, 0, size - 1))
                return 0;
            break;
        case KIND_MEMBER:
            if (size != 37 || get32(bytes + 33) >= SHARE_OBJECTS)
                return 0;
            break;
        case KIND_GROUP:
            if (!read_group(g, bytes, size))
                return 0;
            break;
        default: return 0;
    }
    sha256(bytes, size, actual);
    if (memcmp(hash, actual, 32) || kv_begin_write(g->s, 1) < 0)
        return 0;
    local_key(key, KEY_OBJECT, hash);
    if (!finish(g, kv_put(g->s, KV_WRITER, key, sizeof key, bytes, size) == 0)) {
        out_printf(g->err, "source: cannot cache a %u byte object, check store space\n", size);
        return 0;
    }
    return 1;
}

static int collect(struct graph* g, struct share_inventory* inv, uint32_t* removed) {
    struct marks* m = (void*)g->passes;
    memset(m->initialized, 0, sizeof m->initialized);
    struct share_roots roots;
    if (!share_roots(g, &roots))
        return 0;
    for (uint32_t i = 0; i < roots.count; i++)
        if (!read_closure(g, roots.id[i], 1, inv, NULL, COLLECT))
            return 0;

    /* A pending inventory may lack dependencies. Mark it last so it
     * cannot stop traversal from a pin at an object they share. */
    struct kv_cursor c;
    uint8_t          key = PENDING;
    const uint8_t*   pending = NULL;
    int64_t          n = kv_get(g->s, g->r1, &key, 1, &pending);
    if (n != KV_E_NOTFOUND) {
        uint32_t count = pending_count(pending, n);
        if (!count)
            return 0;
        for (uint32_t i = 0; i < count; i++)
            if (!protect(g, pending + 32 * i))
                return 0;
    }
    key = KEY_OBJECT;
    int64_t r = kv_seek(g->s, g->r1, &c, &key, 1);
    while (r == 0 && c.key_len && *c.key == KEY_OBJECT) {
        if (c.key_len != 33)
            return 0;
        if (!c.value_len || !marked(g, c.value, 0)) {
            if (!*removed && kv_begin_write(g->s, 1) < 0)
                return 0;
            (*removed)++;
            if (kv_del(g->s, KV_WRITER, c.key, c.key_len) < 0)
                return 0;
        }
        r = kv_next(g->s, &c);
    }
    return r == KV_E_NOTFOUND || r == 0;
}
int share_collect(struct graph* g, struct share_inventory* inv, uint32_t* removed) {
    *removed = 0;
    int ok = graph_begin(g) && collect(g, inv, removed);
    if (*removed)
        ok = finish(g, ok);
    if (!ok)
        *removed = 0;
    graph_end(g, 0);
    return ok;
}
