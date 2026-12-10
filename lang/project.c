/* Discover shorter namespace spellings from resolved references. The
 * renderer tries each candidate at the canonical width before using it.
 * Source directives and the qualifiers the author typed are outside this walk. */
#include <string.h>
#include "lang/project.h"

struct scan {
    const struct unit* u;
    struct projection* p;
    int                conflicts;
    uint32_t           blocks, sequence;
};

static const char* word(const struct unit* u, uint32_t ns) {
    return u->paths + u->nss[ns].name;
}

/* A name used within the alias's scope, or a local already visible at its
 * declaration. A local can also hide the first word of a relative directive. */
static void conflict(struct scan* s, uint32_t ns, const char* name, uint32_t len, int local) {
    struct project_alias* a = &s->p->alias[ns];
    const char*           leaf = word(s->u, ns);
    if (strlen(leaf) == len && !memcmp(leaf, name, len))
        a->blocked = 1;
    if (!local || a->path_words == REF_KEEP_FULL)
        return;
    for (uint32_t k = 1; k < a->path_words; k++)
        ns = s->u->nss[ns].parent;
    const char* head = word(s->u, ns);
    if (strlen(head) == len && !memcmp(head, name, len))
        a->path_words = REF_KEEP_FULL;
}

static void occupied(struct scan* s, const char* name, uint32_t len) {
    for (uint32_t i = 0; i < s->p->count; i++) {
        uint32_t                    ns = s->p->order[i];
        const struct project_alias* a = &s->p->alias[ns];
        if (a->begin <= s->sequence && s->sequence <= a->end)
            conflict(s, ns, name, len, 0);
    }
}

static void occupied_tok(struct scan* s, uint32_t tok) {
    const struct tok* t = &s->u->toks[tok];
    if (t->kind == T_LOWER && !t->full)
        occupied(s, s->u->src + t->off, t->len);
}

/* The resolver records the binding visible on entry and its predecessors.
 * This includes a let escaping an unbraced branch and excludes a let in its
 * own initializer. Bindings declared inside the block are checked by visit. */
static void entry_scope(struct scan* s, uint32_t ns) {
    const struct unit* u = s->u;
    const struct node* block = &u->nodes[s->p->alias[ns].block];
    if (block->flags & NF_BLOCK_IT)
        conflict(s, ns, "it", 2, 1);
    for (uint32_t param = block->a; param; param = u->nodes[param].next) {
        const struct tok* t = &u->toks[u->nodes[param].tok];
        conflict(s, ns, u->src + t->off, t->len, 1);
    }
    for (uint32_t b = block->d; b; b = u->nodes[b].d) {
        const struct node* e = &u->nodes[b];
        if (e->kind == N_BLOCK) {
            if (e->flags & NF_BLOCK_IT)
                conflict(s, ns, "it", 2, 1);
        } else {
            const struct tok* t = &u->toks[e->tok];
            conflict(s, ns, u->src + t->off, t->len, 1);
        }
    }
}

static void reference(struct scan* s, uint32_t n) {
    const struct unit* u = s->u;
    uint32_t           ns = u->ref_ns[n];
    uint8_t            keep = u->ref_keep[n];
    int                absolute = keep == REF_KEEP_FULL;
    uint32_t           words = absolute ? u->nss[ns].depth : keep;
    uint32_t           chain[NS_DEPTH_MAX];
    for (uint32_t i = words; i; i--) {
        chain[i - 1] = ns;
        ns = u->nss[ns].parent;
    }
    if (s->conflicts) {
        if (!absolute && words) {
            const char* head = word(u, chain[0]);
            occupied(s, head, (uint32_t)strlen(head));
        }
        return;
    }
    if (!s->blocks)
        return;
    uint32_t saved = absolute;
    for (uint32_t i = 0; i < words; i++) {
        ns = chain[i];
        if (saved) {
            struct project_alias* a = &s->p->alias[ns];
            uint8_t               path = absolute ? REF_KEEP_FULL : (uint8_t)(i + 1);
            if (!a->occurrences) {
                s->p->order[s->p->count++] = ns;
                a->first = s->sequence;
                a->path_words = path;
            }
            if (path < a->path_words)
                a->path_words = path;
            a->occurrences++;
            a->savings += saved;
            a->block = 0; /* the next enclosing block containing all occurrences wins */
        }
        saved += (uint32_t)strlen(word(u, ns)) + 1;
    }
}

static void visit(struct scan* s, uint32_t n);

static void visit_list(struct scan* s, uint32_t n) {
    for (; n; n = s->u->nodes[n].next)
        visit(s, n);
}

static void visit(struct scan* s, uint32_t n) {
    const struct unit* u = s->u;
    const struct node* e = &u->nodes[n];
    uint32_t           begin = ++s->sequence;
    uint32_t           a = e->a, b = e->b, c = e->c;
    /* A construction that the short form writes with no name refers to
     * its type in no word of the rendering (lang/fmt.c nameless). */
    if (u->ref_ns[n] && !(e->kind == N_CONS && (e->flags & NF_CONS_SHORT)))
        reference(s, n);
    /* A bare global is captured by an alias only when a field follows it. */
    if (s->conflicts && e->kind == N_FIELD && u->ref_ns[a] && !u->ref_keep[a]) {
        const struct tok* head = &u->toks[u->nodes[a].tok];
        if (head->kind == T_LOWER)
            occupied(s, u->src + head->off, head->len);
    }
    /* Skip written qualifiers. For a missing relative name, protect its head. */
    if (e->kind == N_NAME || e->kind == N_TNAME || e->kind == N_CONS) {
        uint32_t* q = e->kind == N_CONS ? &b : &a;
        if (s->conflicts && !u->ref_ns[n] && (!*q || !u->nodes[*q].d))
            occupied_tok(s, *q ? u->nodes[*q].tok : e->tok);
        *q = 0;
    }
    if (e->kind == N_PARAM)
        b = 0; /* optional storage name token */
    if (s->conflicts && (e->kind == N_IFLET || e->kind == N_FOR))
        occupied_tok(s, e->tok);
    if (e->kind == N_BLOCK) {
        c = 0; /* input directives */
        s->blocks++;
        if (s->conflicts && (e->flags & NF_BLOCK_IT))
            occupied(s, "it", 2);
    }
    if (e->kind == N_ARM) {
        visit_list(s, c); /* the heads, written before the names and the body */
        c = 0;
    }
    visit_list(s, a);
    visit_list(s, b);
    visit_list(s, c);
    if (e->kind != N_BLOCK)
        return;
    s->blocks--;
    if (s->conflicts)
        return;
    for (uint32_t i = 0; i < s->p->count; i++) {
        struct project_alias* alias = &s->p->alias[s->p->order[i]];
        if (!alias->block && alias->first >= begin) {
            alias->block = n;
            alias->begin = begin;
            alias->end = s->sequence;
        }
    }
}

void project_candidates(struct projection* p, const struct unit* u, uint32_t def) {
    for (uint32_t i = 0; i < p->count; i++) {
        memset(&p->alias[p->order[i]], 0, sizeof p->alias[0]);
    }
    p->count = 0;
    struct scan s = { .u = u, .p = p };
    visit(&s, def);
    if (!p->count)
        return;
    for (uint32_t i = 0; i < p->count; i++)
        entry_scope(&s, p->order[i]);
    s.conflicts = 1;
    s.sequence = 0;
    visit(&s, def);
    /* Greatest potential saving first, first occurrence breaks ties. */
    for (uint32_t i = 1; i < p->count; i++) {
        uint32_t ns = p->order[i], j = i;
        while (j && p->alias[p->order[j - 1]].savings < p->alias[ns].savings) {
            p->order[j] = p->order[j - 1];
            j--;
        }
        p->order[j] = ns;
    }
}
