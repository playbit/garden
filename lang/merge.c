/* lang/merge.c: the merge of two commits of the source graph (docs/source.md
 * 5; the bytes are docs/store.md's, "The source graph").
 *
 * The base is found by a walk from the two heads in the order of the
 * commits' generations, largest first, as git's paint-down-to-common walks
 * by its commit graph's: each commit is marked by the heads that reach it,
 * a commit both reach is a nearest common ancestor and makes everything
 * below it stale, and the walk ends when every commit it has queued is
 * stale. A commit's children all have larger generations, so each is
 * popped before it is, and stale reaches every ancestor of a nearest
 * common ancestor before that ancestor is popped: the result is exact, and
 * the walk only goes as far as the heads' divergence. The bound is
 * GRAPH_LOG_MAX commits walked. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/graph_in.h"
#include "lang/order.h"

/* ---- the base: the walk by generation ---------------------------------------- */

#define WALK_SLOTS (2u * GRAPH_LOG_MAX) /* a power of two: the table at most half full */
#define FROM_H     0x01u
#define FROM_O     0x02u
#define STALE      0x04u
#define POPPED     0x08u
#define INHERITED  (FROM_H | FROM_O | STALE) /* what a parent takes of its child's marks */

struct walk_slot {
    uint8_t  hash[32];
    uint64_t generation;
    uint8_t  marks;
    uint8_t  used;
};

static struct walk_slot slots[WALK_SLOTS];
static uint32_t         heap[GRAPH_LOG_MAX]; /* slots, the next to pop first */
static uint32_t         heap_n;
static uint32_t         walked;

/* Whether slot a pops before slot b: the larger generation, then the lower
 * hash, so that the walk's order is fixed. */
static int pops_before(uint32_t a, uint32_t b) {
    if (slots[a].generation != slots[b].generation) {
        return slots[a].generation > slots[b].generation;
    }
    return memcmp(slots[a].hash, slots[b].hash, 32) < 0;
}

static void heap_push(uint32_t x) {
    uint32_t i = heap_n++;
    heap[i] = x;
    /* Bound: the heap's depth. */
    while (i > 0 && pops_before(heap[i], heap[(i - 1) / 2])) {
        uint32_t up = (i - 1) / 2;
        uint32_t t = heap[up];
        heap[up] = heap[i];
        heap[i] = t;
        i = up;
    }
}

static uint32_t heap_pop(void) {
    uint32_t top = heap[0];
    uint32_t i = 0;
    heap[0] = heap[--heap_n];
    /* Bound: the heap's depth. */
    for (;;) {
        uint32_t l = 2 * i + 1;
        uint32_t r = l + 1;
        uint32_t m = i;
        if (l < heap_n && pops_before(heap[l], heap[m])) {
            m = l;
        }
        if (r < heap_n && pops_before(heap[r], heap[m])) {
            m = r;
        }
        if (m == i) {
            return top;
        }
        uint32_t t = heap[m];
        heap[m] = heap[i];
        heap[i] = t;
        i = m;
    }
}

/* The slot of the commit hash names, *fresh when it was not in the table. */
static uint32_t slot_of(const uint8_t hash[32], int* fresh) {
    uint32_t i = get32(hash) & (WALK_SLOTS - 1u);
    /* Bound: the table is never more than half full, so a free slot is
     * found within WALK_SLOTS probes. */
    for (uint32_t probe = 0; probe < WALK_SLOTS; probe++, i = (i + 1) & (WALK_SLOTS - 1u)) {
        if (!slots[i].used) {
            memset(&slots[i], 0, sizeof slots[i]);
            memcpy(slots[i].hash, hash, 32);
            slots[i].used = 1;
            *fresh = 1;
            return i;
        }
        if (memcmp(slots[i].hash, hash, 32) == 0) {
            *fresh = 0;
            return i;
        }
    }
    *fresh = 0;
    return UINT32_MAX; /* not reached: walked stops at GRAPH_LOG_MAX */
}

/* The commit hash names into the walk with marks, or its marks added to it
 * if it is there: 1, or 0 said. *active counts the queued commits that
 * are not stale. */
static int walk_add(struct graph* g, const uint8_t hash[32], uint8_t marks, uint32_t* active) {
    int      fresh = 0;
    uint32_t x = slot_of(hash, &fresh);
    if (fresh) {
        struct commit c;
        if (++walked > GRAPH_LOG_MAX) {
            fprintf(
                stderr,
                "lang: the merge's walk passed %u commits without finding the heads' base\n",
                GRAPH_LOG_MAX);
            return 0;
        }
        if (!graph_commit_get(g, g->r0, hash, &c)) {
            return 0;
        }
        slots[x].generation = c.generation;
        slots[x].marks = marks;
        heap_push(x);
        *active += (marks & STALE) == 0;
        return 1;
    }
    if (slots[x].marks & POPPED) {
        char s[65];
        graph_hex(hash, s);
        fprintf(
            stderr,
            "lang: the commit %s is reached after its children: its generation is wrong\n",
            s);
        return 0;
    }
    if ((slots[x].marks & STALE) == 0 && (marks & STALE) != 0) {
        (*active)--;
    }
    slots[x].marks |= marks;
    return 1;
}

/* The popped commit x's parents into the walk with its marks, and its
 * generation checked against theirs: 1, or 0 said. */
static int walk_parents(struct graph* g, uint32_t x, uint32_t* active) {
    struct commit c;
    uint64_t      largest = 0;
    if (!graph_commit_get(g, g->r0, slots[x].hash, &c)) {
        return 0;
    }
    for (uint32_t i = 0; i < c.parents; i++) {
        if (!walk_add(g, c.parent + 32 * i, slots[x].marks & INHERITED, active)) {
            return 0;
        }
        int      fresh = 0;
        uint32_t p = slot_of(c.parent + 32 * i, &fresh);
        largest = slots[p].generation > largest ? slots[p].generation : largest;
    }
    if (c.generation != largest + 1) {
        char s[65];
        graph_hex(slots[x].hash, s);
        fprintf(stderr, "lang: the commit %s has a generation that is not its parents'\n", s);
        return 0;
    }
    return 1;
}

int graph_merge_base(
    struct graph* g, const uint8_t h[32], const uint8_t o[32], int* rel, uint8_t base[32]) {
    uint32_t active = 0;
    int      found = 0;
    memset(base, 0, 32);
    *rel = MERGE_APART;
    if (memcmp(h, o, 32) == 0) {
        *rel = MERGE_NOTHING;
        return 1;
    }
    memset(slots, 0, sizeof slots);
    heap_n = 0;
    walked = 0;
    if (!walk_add(g, h, FROM_H, &active) || !walk_add(g, o, FROM_O, &active)) {
        return 0;
    }
    /* Bound: each commit is pushed once and walked stops at GRAPH_LOG_MAX. */
    while (heap_n > 0 && active > 0) {
        uint32_t          x = heap_pop();
        struct walk_slot* s = &slots[x];
        if ((s->marks & STALE) == 0) {
            active--;
        }
        if ((s->marks & (FROM_H | FROM_O | STALE)) == (FROM_H | FROM_O)) {
            /* a nearest common ancestor: what is below it is not */
            s->marks |= STALE;
            if (memcmp(s->hash, h, 32) == 0) {
                *rel = MERGE_FORWARD;
            } else if (memcmp(s->hash, o, 32) == 0) {
                *rel = MERGE_NOTHING;
            }
            if (!found || memcmp(s->hash, base, 32) < 0) {
                memcpy(base, s->hash, 32);
                found = 1;
            }
        }
        s->marks |= POPPED;
        if (!walk_parents(g, x, &active)) {
            return 0;
        }
    }
    if (*rel != MERGE_APART) {
        memset(base, 0, 32);
    }
    return 1;
}

/* ---- the tree: three-way over names --------------------------------------------- */

/* The merge of three trees into g->m. The pairs of namespace objects are
 * compared by hash and descended only where they differ: a namespace the
 * two heads hold alike, or only one changed from the base, is taken whole
 * (graph_model_load); one both changed is merged entry by entry, its
 * comment, its definitions by name, its free comments and its order
 * (lang/order.c), and its children by name, which are queued. */

#define CONFLICTS_MAX  65536u
#define CONFLICT_NAMES (4u << 20)
#define FULL_BYTES     (PATH_BYTES + NAME_MAX_BYTES + 2u) /* a namespace's path, a dot, a name */

enum { SIDE_BASE = 0, SIDE_LO = 1, SIDE_HI = 2 };

struct conflict {
    uint8_t  kind;    /* CONFLICT_BOTH, CONFLICT_DELETED, CONFLICT_REBOUND */
    uint8_t  subject; /* SUBJECT_DEF, SUBJECT_COMMENT */
    uint16_t name_len;
    uint32_t name;        /* in conflict_names */
    uint8_t  hash[3][32]; /* base, ours, theirs; zero for none */
};

static struct conflict conflicts[CONFLICTS_MAX];
static uint32_t        conflict_count;
static char            conflict_names[CONFLICT_NAMES];
static uint32_t        conflict_names_len;
static int             ours_side; /* SIDE_LO or SIDE_HI: the side a conflict holds */

/* One namespace object of a side, its entries found. */
struct side_ns {
    struct ns_object o;
    struct ns_item   item[NS_ENTRIES_MAX];
};

static struct side_ns sides[3];

/* An entry of one of the three sides, for its identity. */
struct ident {
    const uint8_t* key; /* a definition's name, a free comment's lines */
    uint32_t       len;
    uint32_t       occurrence; /* of a free comment's text on its side */
    uint32_t       index;      /* in its side's order */
    uint8_t        tag;
    uint8_t        side;
};

static struct ident idents[ORDER_IDS];
static uint32_t     id_of[3][NS_ENTRIES_MAX];
static uint32_t     side_ids[3][NS_ENTRIES_MAX];
static uint32_t     id_first[ORDER_IDS]; /* an ident of the identity */
static uint8_t      id_held[ORDER_IDS];  /* a bit a side */
static uint8_t      id_hash[ORDER_IDS][3][32];
static uint8_t      kept[ORDER_IDS];
static uint32_t     merged[ORDER_IDS];

/* A namespace both heads changed: the model's, and the three objects. */
struct triple {
    uint32_t n;
    uint8_t  h[3][32];
};

static struct triple triples[NS_MAX + 1];
static uint8_t       vanish[NS_MAX + 1]; /* one head does not hold it: gone if it ends empty */

static int conflict_add(
    uint8_t       kind,
    uint8_t       subject,
    const char*   full,
    const uint8_t base[32],
    const uint8_t ours[32],
    const uint8_t theirs[32]) {
    uint32_t len = (uint32_t)strlen(full);
    if (conflict_count == CONFLICTS_MAX || len > CONFLICT_NAMES - conflict_names_len) {
        fprintf(
            stderr,
            "lang: the merge has more than %u conflicts, or their names more than %u bytes\n",
            CONFLICTS_MAX,
            CONFLICT_NAMES);
        return 0;
    }
    struct conflict* c = &conflicts[conflict_count++];
    c->kind = kind;
    c->subject = subject;
    c->name_len = (uint16_t)len;
    c->name = conflict_names_len;
    memcpy(conflict_names + conflict_names_len, full, len);
    conflict_names_len += len;
    memcpy(c->hash[0], base, 32);
    memcpy(c->hash[1], ours, 32);
    memcpy(c->hash[2], theirs, 32);
    return 1;
}

static int conflict_named(uint8_t subject, const char* full) {
    size_t len = strlen(full);
    for (uint32_t i = 0; i < conflict_count; i++) {
        const struct conflict* c = &conflicts[i];
        if (c->subject == subject && c->name_len == len
            && memcmp(conflict_names + c->name, full, len) == 0)
        {
            return 1;
        }
    }
    return 0;
}

/* The path of model namespace n, "" for the root. */
static void model_path(const struct graph_model* m, uint32_t n, char out[PATH_BYTES]) {
    uint32_t chain[NS_MAX];
    uint32_t depth = 0;
    int      len = 0;
    /* Bound: a namespace's parent has a smaller index. */
    for (uint32_t x = n; x > 1 && depth < NS_MAX; x = m->ns[x].parent) {
        chain[depth++] = x;
    }
    out[0] = 0;
    for (uint32_t i = depth; i > 0 && len < (int)PATH_BYTES; i--) {
        const struct graph_ns* ns = &m->ns[chain[i - 1]];
        len += snprintf(
            out + len,
            PATH_BYTES - (size_t)len,
            "%s%.*s",
            len != 0 ? "." : "",
            ns->name_len,
            m->text + ns->name);
    }
}

static void full_name(char out[FULL_BYTES], const char* path, const uint8_t* name, uint32_t len) {
    snprintf(
        out, FULL_BYTES, "%s%s%.*s", path, path[0] != 0 ? "." : "", (int)len, (const char*)name);
}

/* The namespace object hash names, or the empty namespace for zero, into
 * side k with its entries found. 1, or 0 said. */
static int side_load(struct graph* g, int k, const uint8_t hash[32], const char* what) {
    static const uint8_t empty[NS_HEAD];
    const uint8_t*       b = empty;
    uint32_t             len = NS_HEAD;
    struct side_ns*      s = &sides[k];
    if (memcmp(hash, graph_zero_hash, 32) != 0
        && !graph_object_get(g, g->r0, hash, KIND_NS, &b, &len))
    {
        return 0;
    }
    if (!graph_ns_parse(b, len, &s->o, what)) {
        return 0;
    }
    uint32_t off = s->o.entries_off;
    for (uint32_t i = 0; i < s->o.entries; i++) {
        graph_item_at(b, len, off, 0, &s->item[i]);
        off += s->item[i].size;
    }
    return 1;
}

static int ident_bytes(const struct ident* x, const struct ident* y) {
    if (x->tag != y->tag) {
        return x->tag < y->tag ? -1 : 1;
    }
    uint32_t n = x->len < y->len ? x->len : y->len;
    int      c = memcmp(x->key, y->key, n);
    return c != 0 ? c : x->len < y->len ? -1 : x->len > y->len ? 1 : 0;
}

/* By bytes, then side and place: a side's free comments of one text
 * together, in its order. */
static int ident_by_place(const void* a, const void* b) {
    const struct ident* x = a;
    const struct ident* y = b;
    int                 c = ident_bytes(x, y);
    if (c != 0) {
        return c;
    }
    if (x->side != y->side) {
        return x->side < y->side ? -1 : 1;
    }
    return x->index < y->index ? -1 : x->index > y->index ? 1 : 0;
}

/* By identity: bytes, then occurrence, then side. */
static int ident_by_identity(const void* a, const void* b) {
    const struct ident* x = a;
    const struct ident* y = b;
    int                 c = ident_bytes(x, y);
    if (c != 0) {
        return c;
    }
    if (x->occurrence != y->occurrence) {
        return x->occurrence < y->occurrence ? -1 : 1;
    }
    return x->side < y->side ? -1 : x->side > y->side ? 1 : 0;
}

static int same_identity(const struct ident* x, const struct ident* y) {
    return ident_bytes(x, y) == 0 && x->occurrence == y->occurrence;
}

/* The identities of the three sides' entries: a definition by its name, a
 * free comment by its text and its occurrence of that text on its side.
 * Their count. */
static uint32_t identities(void) {
    uint32_t n = 0;
    for (int k = 0; k < 3; k++) {
        for (uint32_t i = 0; i < sides[k].o.entries; i++) {
            const struct ns_item* it = &sides[k].item[i];
            struct ident*         x = &idents[n++];
            x->tag = it->tag;
            x->key = it->tag == TAG_DEF ? it->name : it->text;
            x->len = it->tag == TAG_DEF ? it->name_len : it->text_len;
            x->side = (uint8_t)k;
            x->index = i;
            x->occurrence = 0;
        }
    }
    qsort(idents, n, sizeof idents[0], ident_by_place);
    for (uint32_t i = 1; i < n; i++) {
        if (ident_bytes(&idents[i - 1], &idents[i]) == 0 && idents[i - 1].side == idents[i].side) {
            idents[i].occurrence = idents[i - 1].occurrence + 1;
        }
    }
    qsort(idents, n, sizeof idents[0], ident_by_identity);
    uint32_t count = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (i == 0 || !same_identity(&idents[i - 1], &idents[i])) {
            id_first[count] = i;
            id_held[count] = 0;
            memset(id_hash[count], 0, sizeof id_hash[0]);
            count++;
        }
        uint32_t            id = count - 1;
        const struct ident* x = &idents[i];
        id_of[x->side][x->index] = id;
        id_held[id] |= (uint8_t)(1u << x->side);
        if (x->tag == TAG_DEF) {
            memcpy(id_hash[id][x->side], sides[x->side].item[x->index].hash, 32);
        }
    }
    for (int k = 0; k < 3; k++) {
        for (uint32_t i = 0; i < sides[k].o.entries; i++) {
            side_ids[k][i] = id_of[k][i];
        }
    }
    return count;
}

/* Three versions of one thing, a definition's text hash or a comment's,
 * merged: the index of the side the result is, or -1 for a conflict. */
static int three_way(const uint8_t* b, const uint8_t* lo, const uint8_t* hi) {
    if (memcmp(lo, hi, 32) == 0 || memcmp(b, hi, 32) == 0) {
        return SIDE_LO;
    }
    if (memcmp(b, lo, 32) == 0) {
        return SIDE_HI;
    }
    return -1;
}

static void lines_hash(const struct ns_object* o, uint8_t out[32]) {
    if (o->comment_len == 0) {
        memset(out, 0, 32);
    } else {
        sha256(o->b + NS_HEAD, o->comment_len, out);
    }
}

/* The namespace's comment, merged into model namespace n. 1, or 0 said. */
static int merge_comment(struct graph_model* m, uint32_t n, const char* path) {
    uint8_t h[3][32];
    for (int k = 0; k < 3; k++) {
        lines_hash(&sides[k].o, h[k]);
    }
    int side = three_way(h[SIDE_BASE], h[SIDE_LO], h[SIDE_HI]);
    if (side < 0) {
        int     other = ours_side == SIDE_LO ? SIDE_HI : SIDE_LO;
        uint8_t kind =
            memcmp(h[SIDE_LO], graph_zero_hash, 32) == 0
                    || memcmp(h[SIDE_HI], graph_zero_hash, 32) == 0
                ? CONFLICT_DELETED
                : CONFLICT_BOTH;
        if (!conflict_add(kind, SUBJECT_COMMENT, path, h[SIDE_BASE], h[ours_side], h[other])) {
            return 0;
        }
        side = ours_side;
    }
    const struct ns_object* o = &sides[side].o;
    m->ns[n].comment = graph_pool_add(m, o->b + NS_HEAD, o->comment_len);
    m->ns[n].comment_len = o->comment_len;
    return m->ns[n].comment != UINT32_MAX;
}

/* The entries of the three sides, merged by name and then as a list, into
 * model namespace n. 1, or 0 said. */
static int merge_entries(struct graph* g, uint32_t n, const char* path) {
    struct graph_model* m = g->m;
    uint32_t            ids = identities();
    int                 other = ours_side == SIDE_LO ? SIDE_HI : SIDE_LO;
    static uint8_t      result[ORDER_IDS][32];
    for (uint32_t id = 0; id < ids; id++) {
        const struct ident* x = &idents[id_first[id]];
        if (x->tag == TAG_FREE) {
            kept[id] = id_held[id] & (1u << SIDE_BASE) ? (id_held[id] & 6u) == 6u : 1;
            continue;
        }
        uint8_t (*h)[32] = id_hash[id];
        int side = three_way(h[SIDE_BASE], h[SIDE_LO], h[SIDE_HI]);
        if (side < 0) {
            char    full[FULL_BYTES];
            uint8_t kind =
                memcmp(h[SIDE_LO], graph_zero_hash, 32) == 0
                        || memcmp(h[SIDE_HI], graph_zero_hash, 32) == 0
                    ? CONFLICT_DELETED
                    : CONFLICT_BOTH;
            full_name(full, path, x->key, x->len);
            if (!conflict_add(kind, SUBJECT_DEF, full, h[SIDE_BASE], h[ours_side], h[other])) {
                return 0;
            }
            side = ours_side;
        }
        memcpy(result[id], h[side], 32);
        kept[id] = memcmp(result[id], graph_zero_hash, 32) != 0;
    }
    uint32_t count = order_merge(
        side_ids[SIDE_BASE],
        sides[SIDE_BASE].o.entries,
        side_ids[SIDE_LO],
        sides[SIDE_LO].o.entries,
        side_ids[SIDE_HI],
        sides[SIDE_HI].o.entries,
        kept,
        ids,
        merged);
    if (count == ORDER_NONE) {
        return 0;
    }
    for (uint32_t i = 0; i < count; i++) {
        const struct ident* x = &idents[id_first[merged[i]]];
        const uint8_t*      text = x->key;
        uint32_t            len = x->len;
        uint32_t            e = 0;
        if (x->tag == TAG_DEF) {
            if (!graph_def_get(g, result[merged[i]], &text, &len)) {
                return 0;
            }
            e = graph_model_entry_new(m, GE_DEF, x->key, x->len, text, len);
        } else {
            e = graph_model_entry_new(m, GE_FREE, "", 0, text, len);
        }
        if (e == 0) {
            return 0;
        }
        graph_model_append(m, n, e);
    }
    return 1;
}

/* A namespace of the model under parent, loaded whole from the object
 * hash names: 1, or 0 said. */
static int take(
    struct graph* g, uint32_t parent, const uint8_t* name, uint32_t len, const uint8_t hash[32]) {
    uint32_t c = graph_model_ns_new(g->m, parent, name, len);
    return c != 0 && graph_model_load(g, c, hash);
}

/* The children of the three sides, by name: those the heads hold alike or
 * one changed taken whole, the others queued at *count. 1, or 0 said. */
static int merge_children(struct graph* g, uint32_t n, uint32_t* count) {
    uint32_t       next[3];
    struct ns_item it[3];
    for (int k = 0; k < 3; k++) {
        next[k] = sides[k].o.children_off;
    }
    /* Bound: the three lists' children, at least one consumed a turn. */
    for (;;) {
        const struct ns_item* least = NULL;
        int                   has[3] = { 0, 0, 0 };
        for (int k = 0; k < 3; k++) {
            const struct ns_object* o = &sides[k].o;
            has[k] = next[k] < o->len && graph_item_at(o->b, o->len, next[k], 1, &it[k]);
            if (has[k] && it[k].tag == TAG_IMAGE) {
                fputs("lang: a namespace holds an image, which nothing reads before G2\n", stderr);
                return 0;
            }
            if (has[k]) {
                struct name_ref x = { it[k].name, it[k].name_len };
                struct name_ref y = {
                    least != NULL ? least->name : NULL, least != NULL ? least->name_len : 0
                };
                if (least == NULL || graph_name_order(&x, &y) < 0) {
                    least = &it[k];
                }
            }
        }
        if (least == NULL) {
            return 1;
        }
        uint8_t        h[3][32];
        const uint8_t* name = least->name;
        uint32_t       len = least->name_len;
        for (int k = 0; k < 3; k++) {
            memset(h[k], 0, 32);
            if (has[k] && it[k].name_len == len && memcmp(it[k].name, name, len) == 0) {
                memcpy(h[k], it[k].hash, 32);
                next[k] += it[k].size;
            }
        }
        int side = three_way(h[SIDE_BASE], h[SIDE_LO], h[SIDE_HI]);
        if (side >= 0) {
            if (memcmp(h[side], graph_zero_hash, 32) != 0 && !take(g, n, name, len, h[side])) {
                return 0;
            }
            continue;
        }
        uint32_t c = graph_model_ns_new(g->m, n, name, len);
        if (c == 0) {
            return 0;
        }
        triples[*count].n = c;
        memcpy(triples[*count].h, h, sizeof h);
        vanish[c] = memcmp(h[SIDE_LO], graph_zero_hash, 32) == 0
                 || memcmp(h[SIDE_HI], graph_zero_hash, 32) == 0;
        (*count)++;
    }
}

/* The namespaces that one head deleted and that hold nothing now, gone. A
 * child's index is above its parent's, so one pass from the top counts
 * the children that stay. */
static void vanish_empty(struct graph_model* m) {
    static uint32_t staying[NS_MAX + 1];
    memset(staying, 0, sizeof staying);
    for (uint32_t n = m->ns_count; n-- > 2;) {
        struct graph_ns* ns = &m->ns[n];
        if (ns->gone) {
            continue;
        }
        if (vanish[n] && ns->comment_len == 0 && ns->count == 0 && staying[n] == 0) {
            ns->gone = 1;
        } else {
            staying[ns->parent]++;
        }
    }
}

/* The text hash of the definition name in namespace path of the tree of
 * root, zero for none. 1, or 0 said. */
static int def_hash_at(
    struct graph*  g,
    const uint8_t  root[32],
    const char*    path,
    const uint8_t* name,
    uint32_t       len,
    uint8_t        out[32]) {
    uint8_t          at[32];
    struct ns_object o;
    struct ns_item   it;
    const char*      s = path;
    memset(out, 0, 32);
    memcpy(at, root, 32);
    /* Bound: each turn consumes a word of the path, and then the entries. */
    for (;;) {
        const uint8_t* b = NULL;
        uint32_t       blen = 0;
        if (memcmp(at, graph_zero_hash, 32) == 0) {
            return 1;
        }
        if (!graph_object_get(g, g->r0, at, KIND_NS, &b, &blen)
            || !graph_ns_parse(b, blen, &o, path))
        {
            return 0;
        }
        uint32_t off = o.entries_off;
        if (*s == 0) {
            for (uint32_t i = 0; i < o.entries; i++, off += it.size) {
                graph_item_at(b, blen, off, 0, &it);
                if (it.tag == TAG_DEF && it.name_len == len && memcmp(it.name, name, len) == 0) {
                    memcpy(out, it.hash, 32);
                }
            }
            return 1;
        }
        const char* dot = strchr(s, '.');
        uint32_t    wlen = dot != NULL ? (uint32_t)(dot - s) : (uint32_t)strlen(s);
        memset(at, 0, 32);
        off = o.children_off;
        for (uint32_t i = 0; i < o.children; i++, off += it.size) {
            graph_item_at(b, blen, off, 1, &it);
            if (it.tag == TAG_NS && it.name_len == wlen && memcmp(it.name, s, wlen) == 0) {
                memcpy(at, it.hash, 32);
            }
        }
        s = dot != NULL ? dot + 1 : s + wlen;
    }
}

/* Every definition of the merged tree, read and resolved, rendered in its
 * full form: one that is not the text the merge took reads a bare name
 * otherwise than its side did (docs/source.md decision 37), a conflict of
 * its own unless it is one already. 1, or 0 said. */
static int rebound(struct graph* g, const uint8_t roots[3][32]) {
    struct graph_model* m = g->m;
    struct unit*        u = &g->u;
    int                 other = ours_side == SIDE_LO ? SIDE_HI : SIDE_LO;
    for (uint32_t n = 1; n < m->ns_count; n++) {
        const struct graph_ns* ns = &m->ns[n];
        if (ns->gone || ns->file == 0) {
            continue;
        }
        uint32_t e = u->files[ns->file - 1].entries;
        char     path[PATH_BYTES];
        model_path(m, n, path);
        if (ns->comment_len != 0 || (ns->first != 0 && m->e[ns->first].kind == GE_FREE)) {
            e = u->nodes[e].next; /* the comment, or the mark */
        }
        /* Bound: the namespace's entries, beside the file's, which
         * graph_edit_read matched. */
        for (uint32_t x = ns->first; x != 0; x = m->e[x].next, e = u->nodes[e].next) {
            const struct graph_entry* me = &m->e[x];
            if (me->kind != GE_DEF) {
                continue;
            }
            fmt_one(u, e, FMT_FULL);
            if (u->out_overflow) {
                fprintf(stderr, "lang: a definition's rendering is more than %u bytes\n", OUT_MAX);
                return 0;
            }
            if (u->out_len == me->len && memcmp(u->out, m->text + me->text, me->len) == 0) {
                continue;
            }
            char           full[FULL_BYTES];
            uint8_t        h[3][32];
            const uint8_t* name = (const uint8_t*)m->text + me->name;
            full_name(full, path, name, me->name_len);
            if (conflict_named(SUBJECT_DEF, full)) {
                continue;
            }
            for (int k = 0; k < 3; k++) {
                if (!def_hash_at(g, roots[k], path, name, me->name_len, h[k])) {
                    return 0;
                }
            }
            if (!conflict_add(
                    CONFLICT_REBOUND, SUBJECT_DEF, full, h[SIDE_BASE], h[ours_side], h[other]))
            {
                return 0;
            }
        }
    }
    return 1;
}

int graph_merge_tree(struct graph* g, const uint8_t roots[3][32], int ours) {
    struct graph_model* m = g->m;
    uint32_t            count = 0;
    conflict_count = 0;
    conflict_names_len = 0;
    ours_side = ours;
    graph_model_clear(m);
    memset(vanish, 0, sizeof vanish);
    int side = three_way(roots[SIDE_BASE], roots[SIDE_LO], roots[SIDE_HI]);
    if (side >= 0) {
        if (!graph_model_load(g, 1, roots[side])) {
            return 2;
        }
    } else {
        triples[count].n = 1;
        memcpy(triples[count].h, roots, sizeof triples[0].h);
        count++;
    }
    /* Bound: a triple a namespace of the model, which graph_model_ns_new
     * stops at NS_MAX. */
    for (uint32_t i = 0; i < count; i++) {
        const struct triple* t = &triples[i];
        char                 path[PATH_BYTES];
        model_path(m, t->n, path);
        for (int k = 0; k < 3; k++) {
            if (!side_load(g, k, t->h[k], path[0] != 0 ? path : "the root")) {
                return 2;
            }
        }
        if (!merge_comment(m, t->n, path) || !merge_entries(g, t->n, path)
            || !merge_children(g, t->n, &count))
        {
            return 2;
        }
    }
    vanish_empty(m);
    int status = graph_edit_read(g, 1);
    if (status != 0) {
        return status;
    }
    return rebound(g, roots) ? 0 : 2;
}

/* ---- the conflict entries ----------------------------------------------------------- */

/* A conflict entry of root 1 (docs/store.md, "The source graph"): key "c",
 * the session's name, a zero byte and SHA-256 of the subject byte and the
 * full name; value the kind, the subject, the name's length, the three
 * text hashes and the name. */
#define CONFLICT_PREFIX_MAX (1u + GRAPH_NAME_MAX + 1u)
#define CONFLICT_KEY_MAX    (CONFLICT_PREFIX_MAX + 32u)
#define CONFLICT_HEAD       100u
#define CONFLICT_VALUE_MAX  (CONFLICT_HEAD + FULL_BYTES)

static uint32_t conflict_prefix(uint8_t key[CONFLICT_KEY_MAX], const char* session) {
    uint32_t len = (uint32_t)strlen(session);
    key[0] = KEY_CONFLICT;
    memcpy(key + 1, session, len);
    key[1 + len] = 0;
    return 2 + len;
}

static uint32_t conflict_key(
    uint8_t     key[CONFLICT_KEY_MAX],
    const char* session,
    uint8_t     subject,
    const char* name,
    uint32_t    len) {
    uint8_t  b[1 + FULL_BYTES];
    uint32_t n = conflict_prefix(key, session);
    b[0] = subject;
    memcpy(b + 1, name, len);
    sha256(b, (uint64_t)len + 1, key + n);
    return n + 32;
}

static int conflict_order(const void* a, const void* b) {
    const struct conflict* x = a;
    const struct conflict* y = b;
    uint32_t               n = x->name_len < y->name_len ? x->name_len : y->name_len;
    int                    c = memcmp(conflict_names + x->name, conflict_names + y->name, n);
    if (c != 0 || x->name_len != y->name_len) {
        return c != 0 ? c : x->name_len < y->name_len ? -1 : 1;
    }
    return x->subject < y->subject ? -1 : x->subject > y->subject ? 1 : 0;
}

int graph_conflicts_delete(struct graph* g, int64_t w, const char* session) {
    uint8_t          key[CONFLICT_KEY_MAX];
    uint32_t         len = conflict_prefix(key, session);
    struct kv_cursor c;
    /* Bound: one entry a turn, of at most CONFLICTS_MAX. */
    for (uint32_t i = 0; i <= CONFLICTS_MAX; i++) {
        uint8_t found[KV_KEY_MAX];
        if (kv_seek(g->s, w, &c, key, len) != 0 || c.key_len < len || memcmp(c.key, key, len) != 0)
        {
            return 1;
        }
        uint32_t found_len = c.key_len;
        memcpy(found, c.key, found_len);
        if (kv_del(g->s, w, found, found_len) < 0) {
            break;
        }
    }
    fprintf(stderr, "lang: the store refused the deletion of %s's conflicts\n", session);
    return 0;
}

/* The session's conflict entries made the merge's list, in one transaction
 * of root 1. 1, or 0 said. */
static int conflicts_store(struct graph* g, const char* session) {
    int64_t w = kv_begin_write(g->s, 1);
    if (w < 0) {
        fprintf(stderr, "lang: the store has no writer for its sessions (%lld)\n", (long long)w);
        return 0;
    }
    if (!graph_conflicts_delete(g, w, session)) {
        kv_abort(g->s, w);
        return 0;
    }
    for (uint32_t i = 0; i < conflict_count; i++) {
        const struct conflict* c = &conflicts[i];
        uint8_t                key[CONFLICT_KEY_MAX];
        uint8_t                v[CONFLICT_VALUE_MAX];
        uint32_t               key_len = conflict_key(
            key, session, c->subject, conflict_names + c->name, c->name_len);
        memset(v, 0, CONFLICT_HEAD);
        v[0] = c->kind;
        v[1] = c->subject;
        v[2] = (uint8_t)c->name_len;
        v[3] = (uint8_t)(c->name_len >> 8);
        memcpy(v + 4, c->hash, sizeof c->hash);
        memcpy(v + CONFLICT_HEAD, conflict_names + c->name, c->name_len);
        if (kv_put(g->s, w, key, key_len, v, CONFLICT_HEAD + c->name_len) < 0) {
            kv_abort(g->s, w);
            fprintf(stderr, "lang: the store refused a conflict of %s\n", session);
            return 0;
        }
    }
    if (kv_commit(g->s, w) < 0) {
        fprintf(stderr, "lang: the store refused %s's conflicts\n", session);
        return 0;
    }
    g->changed = 1;
    return 1;
}

static const char* const kind_word[] = { "", "both", "deleted", "rebound" };

/* One conflict as a line: its kind, "comment" for a namespace's comment,
 * the full name, and base, ours and theirs as digits or "none". */
static void conflict_line(
    FILE*       out,
    uint8_t     kind,
    uint8_t     subject,
    const char* name,
    uint32_t    len,
    const uint8_t (*h)[32]) {
    char s[3][65];
    for (int k = 0; k < 3; k++) {
        if (memcmp(h[k], graph_zero_hash, 32) == 0) {
            snprintf(s[k], sizeof s[k], "none");
        } else {
            graph_hex(h[k], s[k]);
        }
    }
    fprintf(
        out,
        "%s%s %.*s %s %s %s\n",
        kind_word[kind <= CONFLICT_REBOUND ? kind : 0],
        subject == SUBJECT_COMMENT ? " comment" : "",
        len != 0 ? (int)len : (int)strlen("(the root)"),
        len != 0 ? name : "(the root)",
        s[0],
        s[1],
        s[2]);
}

/* ---- the outcomes ------------------------------------------------------------------- */

/* The tree of root read and checked as a commit is, its apps folded into
 * g->apps for the index of the ref it moves to: 0, or the status said. */
static int tree_checks(struct graph* g, const uint8_t root[32]) {
    int status = graph_tree_read(g, root, 0);
    return status != 0 ? status : run_tree(g->ck, g->passes, NULL, g->apps);
}

/* A session that is not new, moved on to the commit and its root, its
 * conflicts gone. 1, or 0 said. */
static int session_on(
    struct graph* g, struct session* s, const uint8_t commit[32], const uint8_t root[32]) {
    memcpy(s->base, commit, 32);
    memcpy(s->root, root, 32);
    memset(s->other, 0, 32);
    conflict_count = 0;
    return graph_session_put(g, s) && conflicts_store(g, s->name);
}

/* The fast-forward: the ref moved to o, whose tree must check. */
static int forward(
    struct graph* g, const char* ref, const uint8_t o[32], struct session* s, int fresh) {
    struct commit c;
    uint8_t       root[32];
    if (!graph_commit_get(g, g->r0, o, &c)) {
        return 2;
    }
    memcpy(root, c.root, 32);
    int status = tree_checks(g, root);
    if (status != 0) {
        return status;
    }
    int64_t w = kvt_begin_write(&g->t, 0, g->now_ms);
    if (w < 0 || !graph_ref_move(g, w, ref, o) || kvt_commit(&g->t, w) < 0) {
        if (w >= 0) {
            kvt_abort(&g->t, w);
        }
        fputs("lang: the store refused the fast-forward\n", stderr);
        return 2;
    }
    g->changed = 1;
    if (!graph_index_put(g, ref, o, g->apps)) {
        return 2;
    }
    if (s != NULL && !fresh && !session_on(g, s, o, root)) {
        return 2;
    }
    graph_print_hash(g, o);
    return 0;
}

/* The merged tree's objects written and, for a clean merge, the automatic
 * commit of the two heads and the ref moved to it, then the ref's app
 * index, of the apps the check folded: the root in root, the commit in
 * commit. 1, or 0 said. */
static int merged_store(
    struct graph*  g,
    const char*    ref,
    const uint8_t* parents,
    int            clean,
    uint8_t        root[32],
    uint8_t        commit[32]) {
    int64_t w = kvt_begin_write(&g->t, 0, g->now_ms);
    if (w < 0) {
        fprintf(stderr, "lang: the store has no writer (%lld)\n", (long long)w);
        return 0;
    }
    g->puts = 0;
    if (!graph_tree_store(g, 1, root)
        || (clean
            && (!graph_commit_put(g, root, parents, 2, 0, "", "", commit)
                || !graph_ref_move(g, w, ref, commit))))
    {
        kvt_abort(&g->t, w);
        return 0;
    }
    if (!clean && g->puts == 0) {
        kvt_abort(&g->t, w);
        return 1;
    }
    if (kvt_commit(&g->t, w) < 0) {
        fputs("lang: the store refused the merge\n", stderr);
        return 0;
    }
    g->changed = 1;
    return !clean || graph_index_put(g, ref, commit, g->apps);
}

static void conflicts_print(FILE* out) {
    qsort(conflicts, conflict_count, sizeof conflicts[0], conflict_order);
    for (uint32_t i = 0; i < conflict_count; i++) {
        const struct conflict* c = &conflicts[i];
        conflict_line(out, c->kind, c->subject, conflict_names + c->name, c->name_len, c->hash);
    }
}

int graph_merge_into(
    struct graph*   g,
    const char*     ref,
    const uint8_t   head[32],
    const uint8_t   o[32],
    int             ours_o,
    struct session* s,
    int             fresh) {
    int     rel = MERGE_FORWARD;
    uint8_t base[32];
    uint8_t parents[64];
    uint8_t roots[3][32];
    memset(base, 0, 32);
    if (memcmp(head, graph_zero_hash, 32) != 0 && !graph_merge_base(g, head, o, &rel, base)) {
        return 2;
    }
    if (rel == MERGE_NOTHING) {
        struct commit c;
        if (!graph_commit_get(g, g->r0, head, &c)) {
            return 2;
        }
        if (s != NULL && !fresh && !session_on(g, s, head, c.root)) {
            return 2;
        }
        fputs("lang: nothing to merge: the ref holds the commit already\n", stderr);
        graph_print_hash(g, head);
        return 0;
    }
    if (rel == MERGE_FORWARD) {
        return forward(g, ref, o, s, fresh);
    }
    /* the heads in the order of their hashes, the lower first */
    int            o_lo = memcmp(o, head, 32) < 0;
    const uint8_t* lo = o_lo ? o : head;
    const uint8_t* hi = o_lo ? head : o;
    memcpy(parents, lo, 32);
    memcpy(parents + 32, hi, 32);
    const uint8_t* commits[3] = { base, lo, hi };
    for (int k = 0; k < 3; k++) {
        struct commit c;
        memset(roots[k], 0, 32);
        if (k == 0 && memcmp(base, graph_zero_hash, 32) == 0) {
            continue;
        }
        if (!graph_commit_get(g, g->r0, commits[k], &c)) {
            return 2;
        }
        memcpy(roots[k], c.root, 32);
    }
    int ours = (ours_o != 0) == o_lo ? SIDE_LO : SIDE_HI;
    int status = graph_merge_tree(g, roots, ours);
    if (status != 0) {
        return status;
    }
    int clean = conflict_count == 0;
    if (clean) {
        /* the check reads the tree unresolved, and the store wants it
         * resolved; it folds the apps for the ref's index.
         * Decision: a check that fails with status 2, a fault said,
         * refuses the merge: a merge session would hold nothing to
         * resolve, and its commit would fail the same way. A tree whose
         * apps pass the index's limits does not check, status 1, and is
         * a merge session, in which apps can be deleted */
        int checked = 0;
        if ((status = graph_edit_read(g, 0)) == 0) {
            checked = run_tree(g->ck, g->passes, NULL, g->apps);
        }
        if (status != 0 || checked == 2 || (status = graph_edit_read(g, 1)) != 0) {
            return status != 0 ? status : 2;
        }
        clean = checked == 0;
    }
    if (!clean && s == NULL) {
        conflicts_print(stdout);
        fprintf(
            stderr,
            "lang: the merge is not clean (%u conflicts, or a tree that does not check): name a "
            "session to make for it\n",
            conflict_count);
        return 1;
    }
    uint8_t root[32];
    uint8_t commit[32];
    if (!merged_store(g, ref, parents, clean, root, commit)) {
        return 2;
    }
    if (clean) {
        if (s != NULL && !fresh && !session_on(g, s, commit, root)) {
            return 2;
        }
        graph_print_hash(g, commit);
        return 0;
    }
    memcpy(s->base, head, 32);
    memcpy(s->other, o, 32);
    memcpy(s->root, root, 32);
    if (!graph_session_put(g, s) || !conflicts_store(g, s->name)) {
        return 2;
    }
    graph_print_hash(g, root);
    conflicts_print(stdout);
    return 3;
}

/* ---- a merge session's conflicts, read and cleared --------------------------------- */

/* A conflict entry's value: 1 and its parts, or 0. */
static int conflict_parse(const uint8_t* v, uint32_t len, struct conflict* c, const char** name) {
    if (len < CONFLICT_HEAD) {
        return 0;
    }
    c->kind = v[0];
    c->subject = v[1];
    c->name_len = (uint16_t)(v[2] | v[3] << 8);
    memcpy(c->hash, v + 4, sizeof c->hash);
    *name = (const char*)v + CONFLICT_HEAD;
    return c->kind >= CONFLICT_BOTH && c->kind <= CONFLICT_REBOUND
        && (c->subject == SUBJECT_DEF
            || (c->subject == SUBJECT_COMMENT && c->kind != CONFLICT_REBOUND))
        && len == CONFLICT_HEAD + c->name_len && c->name_len < FULL_BYTES
        && (c->name_len != 0 || c->subject == SUBJECT_COMMENT);
}

/* Whether a conflict is in namespace path: a definition's whose name is
 * the path's and one more word, or the namespace's comment. */
static int conflict_in(const struct conflict* c, const char* name, const char* path) {
    size_t plen = strlen(path);
    if (c->subject == SUBJECT_COMMENT) {
        return c->name_len == plen && memcmp(name, path, plen) == 0;
    }
    const char* dot = NULL;
    for (uint32_t i = 0; i < c->name_len; i++) {
        dot = name[i] == '.' ? name + i : dot;
    }
    size_t at = dot != NULL ? (size_t)(dot - name) : 0;
    return at == plen && memcmp(name, path, plen) == 0;
}

int graph_conflicts_count(struct graph* g, const char* session, uint32_t* count) {
    uint8_t          key[CONFLICT_KEY_MAX];
    uint32_t         len = conflict_prefix(key, session);
    struct kv_cursor c;
    *count = 0;
    /* Bound: the session's entries, at most CONFLICTS_MAX. */
    for (int64_t r = kv_seek(g->s, g->r1, &c, key, len);
         r == 0 && c.key_len >= len && memcmp(c.key, key, len) == 0;
         r = kv_next(g->s, &c))
    {
        if (++*count > CONFLICTS_MAX) {
            fprintf(
                stderr,
                "lang: the session %s holds more than %u conflicts\n",
                session,
                CONFLICTS_MAX);
            return 0;
        }
    }
    return 1;
}

int graph_conflicts_clear(
    struct graph*          g,
    const struct session*  s,
    const char*            path,
    const struct name_ref* names,
    uint32_t               count,
    int                    scope) {
    uint8_t key[CONFLICT_KEY_MAX];
    if (memcmp(s->other, graph_zero_hash, 32) == 0) {
        return 1;
    }
    int64_t w = kv_begin_write(g->s, 1);
    if (w < 0) {
        fprintf(stderr, "lang: the store has no writer for its sessions (%lld)\n", (long long)w);
        return 0;
    }
    int ok = 1;
    for (uint32_t i = 0; ok && scope == CLEAR_NAMES && i < count; i++) {
        char full[FULL_BYTES];
        full_name(full, path, names[i].s, names[i].len);
        uint32_t len = conflict_key(key, s->name, SUBJECT_DEF, full, (uint32_t)strlen(full));
        int64_t  r = kv_del(g->s, w, key, len);
        ok = r == 0 || r == KV_E_NOTFOUND;
    }
    if (ok && scope != CLEAR_NAMES) {
        uint32_t         len = conflict_prefix(key, s->name);
        struct kv_cursor c;
        int64_t          r = kv_seek(g->s, w, &c, key, len);
        /* Bound: the session's entries, each passed or deleted once. */
        while (ok && r == 0 && c.key_len >= len && memcmp(c.key, key, len) == 0) {
            struct conflict x;
            const char*     name = NULL;
            if (!conflict_parse(c.value, c.value_len, &x, &name)) {
                fprintf(
                    stderr, "lang: the store holds a conflict of %s that is not one\n", s->name);
                ok = 0;
                break;
            }
            if (scope == CLEAR_ALL || conflict_in(&x, name, path)) {
                uint8_t  at[KV_KEY_MAX];
                uint32_t at_len = c.key_len;
                memcpy(at, c.key, at_len);
                ok = kv_del(g->s, w, at, at_len) == 0;
                r = kv_seek(g->s, w, &c, at, at_len);
            } else {
                r = kv_next(g->s, &c);
            }
        }
    }
    if (!ok || kv_commit(g->s, w) < 0) {
        if (!ok) {
            kv_abort(g->s, w);
        }
        fprintf(stderr, "lang: the store refused the clearing of %s's conflicts\n", s->name);
        return 0;
    }
    g->changed = 1;
    return 1;
}

int graph_conflicts(struct graph* g, const char* session, FILE* out) {
    struct session   s;
    uint8_t          key[CONFLICT_KEY_MAX];
    struct kv_cursor c;
    if (!graph_begin(g) || !graph_session_named(g, session, &s)) {
        return graph_end(g, 2);
    }
    uint32_t len = conflict_prefix(key, session);
    conflict_count = 0;
    conflict_names_len = 0;
    /* Bound: the session's entries, at most CONFLICTS_MAX. */
    for (int64_t r = kv_seek(g->s, g->r1, &c, key, len);
         r == 0 && c.key_len >= len && memcmp(c.key, key, len) == 0;
         r = kv_next(g->s, &c))
    {
        struct conflict x;
        const char*     name = NULL;
        char            full[FULL_BYTES];
        if (!conflict_parse(c.value, c.value_len, &x, &name)) {
            fprintf(stderr, "lang: the store holds a conflict of %s that is not one\n", session);
            return graph_end(g, 2);
        }
        snprintf(full, sizeof full, "%.*s", (int)x.name_len, name);
        if (!conflict_add(x.kind, x.subject, full, x.hash[0], x.hash[1], x.hash[2])) {
            return graph_end(g, 2);
        }
    }
    conflicts_print(out);
    return graph_end(g, 0);
}

int graph_conflict_held(
    struct graph*         g,
    const struct session* s,
    uint8_t               subject,
    const char*           path,
    const uint8_t*        name,
    uint32_t              len) {
    uint8_t        key[CONFLICT_KEY_MAX];
    char           full[FULL_BYTES];
    const uint8_t* v = NULL;
    if (memcmp(s->other, graph_zero_hash, 32) == 0) {
        return 0;
    }
    full_name(full, path, name, len);
    uint32_t key_len = conflict_key(key, s->name, subject, full, (uint32_t)strlen(full));
    return kv_get(g->s, g->r1, key, key_len, &v) >= 0;
}
