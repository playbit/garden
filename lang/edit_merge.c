/* Three pinned parses in, ordinary replacement bytes out. Use full forms
 * for comparison only. No commit walk, mutable graph or conflict store. */
#include <string.h>
#include "lang/edit_merge.h"
#include "lang/order.h"

enum { BASE, OURS, THEIRS };

struct merge {
    struct checker*           ck[3];
    uint32_t                  first_file[3], first_ns[3];
    struct edit_group*        group;
    struct edit_conflict*     conflict;
    const struct edit_choice* choices;
    uint32_t                  left;
    uint32_t                  lo, hi;
};

/* Scratch for one namespace. The slice [start,end) includes attached
 * comments. The gap [end,next) can change independently when e.g. one
 * side appends a definition and the other edits the previous last one. */
struct span {
    uint32_t start, end, next, def;
    uint8_t  last;           /* last written token */
    bool leading, continued; /* attached comment before the keyword or continuing below the line */
};

struct row {
    const char* key;
    uint32_t    len;
    struct span part[3];
    uint32_t    body, gap;
};

static struct row rows[ORDER_IDS];
static uint32_t   order[3][NS_ENTRIES_MAX], merged[ORDER_IDS];
static uint8_t    kept[ORDER_IDS];
static bool       selected[3][DEFS_MAX];

static struct span span(const struct unit* u, uint32_t start, uint32_t next, uint32_t def) {
    uint32_t end = next;
    while (end > start && u->src[end - 1] && strchr(" \t\n\r", u->src[end - 1]))
        end--;
    return (struct span){ .start = start, .end = end, .next = next, .def = def };
}

/* A definition by name, a heading by its exact bytes and occurrence.
 * The first free comment belongs to the file and merges separately. */
static uint32_t entries(
    struct checker* ck, const struct file* file, uint32_t side, struct row* header, uint32_t* n) {
    if (!file)
        return 0;
    const struct unit* u = ck->u;
    uint32_t           node = file->entries;
    if (node && u->nodes[node].kind == N_FREE)
        node = u->nodes[node].next;
    uint32_t start = edit_start(u, file, node);
    header->part[side] = span(u, file->src_off, start, 0);
    uint32_t count = 0;
    for (; node; node = u->nodes[node].next) {
        const struct node* e = &u->nodes[node];
        const struct tok*  t = &u->toks[e->tok];
        uint32_t           next = edit_start(u, file, e->next);
        bool               free = e->kind == N_FREE;
        const char*        key = u->src + (free ? start : t->off);
        struct span        part = span(u, start, next, 0);
        uint32_t           len = free ? part.end - start : t->len;
        uint32_t           id = 0;
        for (; id < *n; id++) {
            const struct row* r = &rows[id];
            if (r->part[side].next == 0 && len == r->len && !memcmp(key, r->key, len))
                break;
        }
        if (id == *n) {
            rows[id] = (struct row){ .key = key, .len = len };
            (*n)++;
        }
        if (!free) {
            part.def = names_entry(ck, file->ns, key, len);
            uint32_t first = start;
            while (first < part.end && (u->src[first] == ' ' || u->src[first] == '\t'))
                first++;
            part.leading = first < part.end && u->src[first] == '-';
            for (uint32_t k = e->tok; k < u->tok_count && u->toks[k].off < part.end; k++) {
                if (!u->toks[k].len)
                    continue;
                part.continued = u->toks[k].kind == T_COMMENT && part.last == T_COMMENT;
                part.last = u->toks[k].kind;
            }
        }
        rows[id].part[side] = part;
        order[side][count++] = id;
        start = next;
    }
    return count;
}

/* A byte-identical definition can have a different meaning. Compare
 * canonical full forms too, never the transitive closure of a caller. */
static int same(const struct merge* m, const struct row* r, uint32_t a, uint32_t b, bool gap) {
    struct span     x = r->part[a], y = r->part[b];
    struct checker* l = m->ck[a];
    struct checker* h = m->ck[b];
    if (gap)
        return x.next - x.end == y.next - y.end
            && !memcmp(l->u->src + x.end, h->u->src + y.end, x.next - x.end);
    if (x.end - x.start != y.end - y.start
        || memcmp(l->u->src + x.start, h->u->src + y.start, x.end - x.start))
        return 0;
    if (!x.def || !y.def)
        return x.def == y.def;
    return edit_equal(l->u, l->defs[x.def].node, h->u, h->defs[y.def].node);
}

/* Three-way choice on each part. An explicit choice takes the whole
 * spelling from the reviewed version, including its whitespace. */
static enum edit_result choose(struct merge* m, struct row* r, const char* path) {
    for (uint32_t gap = 0; gap <= 1; gap++) {
        int both = same(m, r, OURS, THEIRS, gap);
        int ours = same(m, r, BASE, OURS, gap);
        int theirs = same(m, r, BASE, THEIRS, gap);
        if (both < 0 || ours < 0 || theirs < 0)
            return EDIT_INVALID;
        if (!both && !ours && !theirs) {
            /* Blank lines after a definition mean nothing a person could
             * choose between. Either side can stand, so take the same one
             * in both directions. */
            if (gap) {
                r->gap = m->lo;
                continue;
            }
            struct edit_conflict* c = m->conflict;
            c->header = path != NULL;
            if (path)
                strcpy(c->name, path);
            else {
                uint32_t s = r->part[OURS].def ? OURS : THEIRS;
                def_str(m->ck[s], r->part[s].def, c->name);
            }
            if (!m->left)
                return EDIT_CONFLICT;
            const struct edit_choice*   pick = m->choices++;
            const struct edit_conflict* seen = &pick->conflict;
            if (seen->rebound || seen->header != c->header
                || strncmp(seen->name, c->name, sizeof c->name)
                || memcmp(seen->revision, c->revision, sizeof c->revision))
                return EDIT_INVALID;
            m->left--;
            r->body = r->gap = pick->theirs ? THEIRS : OURS;
            return EDIT_CLEAN;
        }
        uint32_t side = both ? m->lo : theirs ? OURS : THEIRS;
        if (gap)
            r->gap = side;
        else
            r->body = side;
    }
    return EDIT_CLEAN;
}

static bool append(struct edit_group* g, const char* text, uint32_t len) {
    if (len > EDIT_BYTES_MAX - g->used)
        return false;
    memcpy(g->data + g->used, text, len);
    g->used += len;
    return true;
}

static bool write_row(const struct merge* m, const struct row* r, uint32_t breaks) {
    struct span body = r->part[r->body], gap = r->part[r->gap];
    const char* spaces = m->ck[r->gap]->u->src + gap.end;
    uint32_t    len = gap.next - gap.end;
    for (uint32_t i = 0; i < len && breaks; i++)
        breaks -= spaces[i] == '\n';
    if (body.def)
        selected[r->body][body.def] = true;
    return append(m->group, m->ck[r->body]->u->src + body.start, body.end - body.start)
        && append(m->group, spaces, len) && append(m->group, "\n\n", breaks);
}

static enum edit_result merge_file(struct merge* m, const struct file* f[3], const char* path) {
    struct row header = { 0 };
    uint32_t   n = 0, count[3];
    for (uint32_t s = 0; s < 3; s++)
        count[s] = entries(m->ck[s], f[s], s, &header, &n);
    enum edit_result status = choose(m, &header, path);
    if (status != EDIT_CLEAN)
        return status;
    for (uint32_t id = 0; id < n; id++) {
        status = choose(m, &rows[id], NULL);
        if (status != EDIT_CLEAN)
            return status;
        kept[id] = rows[id].part[rows[id].body].next != 0;
    }
    uint32_t total = order_merge(
        order[BASE],
        count[BASE],
        order[m->lo],
        count[m->lo],
        order[m->hi],
        count[m->hi],
        kept,
        n,
        merged,
        m->ck[OURS]->u->err);
    if (total > NS_ENTRIES_MAX)
        return EDIT_INVALID;
    struct edit_group* g = m->group;
    uint32_t           start = g->used;
    struct span        head = header.part[header.body];
    bool               comment = head.end != head.start;
    if (!write_row(m, &header, comment && total ? 2 : 0))
        return EDIT_INVALID;
    for (uint32_t i = 0; i < total; i++) {
        const struct row* r = &rows[merged[i]];
        bool              heading = !r->part[r->body].def;
        if (!i && heading && !comment && !append(g, "--\n\n", 4))
            return EDIT_INVALID;
        /* Mirror parse_def and free_comments. A continuation needs a
         * blank line below it. A leading comment must start a line,
         * even after a written semicolon. */
        uint32_t breaks = 0;
        if (i + 1 < total) {
            const struct row*  next = &rows[merged[i + 1]];
            const struct span* a = &r->part[r->body];
            const struct span* b = &next->part[next->body];
            if (heading || a->continued || (!b->def && a->last == T_COMMENT))
                breaks = 2;
            else if (a->last != T_SEMI || !b->def || b->leading)
                breaks = 1;
        }
        if (!write_row(m, r, breaks))
            return EDIT_INVALID;
    }
    uint32_t len = g->used - start;
    bool     present = len || (f[BASE] ? f[OURS] && f[THEIRS] : f[OURS] || f[THEIRS]);
    if (f[OURS] ? present && len == f[OURS]->src_len
                      && !memcmp(g->data + start, m->ck[OURS]->u->src + f[OURS]->src_off, len)
                : !present)
    {
        g->used = start;
        return EDIT_CLEAN;
    }
    if (g->count == 2 * FILES_MAX)
        return EDIT_INVALID;
    struct edit_file* change = &g->files[g->count++];
    strcpy(change->path, path);
    change->bytes = present ? g->data + start : NULL;
    change->len = len;
    return EDIT_CLEAN;
}

static const struct file* find_file(const struct merge* m, uint32_t side, const char* name) {
    const struct unit* u = m->ck[side]->u;
    uint32_t           ns = *name ? ns_full(u, name) : NS_ROOT;
    for (uint32_t i = m->first_file[side]; i < u->file_count; i++)
        if (u->files[i].ns == ns)
            return &u->files[i];
    return NULL;
}

/* Walk the union of paths once. A changed binary leaf needs a file-level
 * decision first, never silently discard its incoming version. */
static enum edit_result merge_files(struct merge* m) {
    for (uint32_t s = 0; s < 3; s++) {
        const struct unit* u = m->ck[s]->u;
        char               name[DEF_STR_MAX];
        for (uint32_t n = NS_ROOT + 1; n < u->ns_count; n++) {
            if (n < m->first_ns[s] || !u->nss[n].is_binary)
                continue;
            const struct unit* next = m->ck[(s + 1) % 3]->u;
            uint32_t           other = ns_full(next, ns_str(u, n, name, sizeof name));
            if (!other || !next->nss[other].is_binary
                || memcmp(u->nss[n].digest, next->nss[other].digest, 32))
                return EDIT_INVALID;
        }
        for (uint32_t i = m->first_file[s]; i < u->file_count; i++) {
            const struct file* f[3];
            uint32_t           ns = u->files[i].ns;
            ns_str(u, ns, name, sizeof name);
            for (uint32_t k = 0; k < 3; k++)
                f[k] = find_file(m, k, name);
            if ((s > BASE && f[BASE]) || (s > OURS && f[OURS]))
                continue;
            char path[DEF_STR_MAX + 10];
            if (!edit_path(path, u, ns))
                return EDIT_INVALID;
            enum edit_result status = merge_file(m, f, path);
            if (status != EDIT_CLEAN)
                return status;
        }
    }
    return m->left ? EDIT_INVALID : EDIT_CLEAN;
}

/* A successful parse alone would accept a newly shadowed call. Check
 * every selected definition, even in files with no replacement bytes. */
static enum edit_result verify(struct merge* m, struct checker* after) {
    if (!after || after->errors)
        return EDIT_INVALID;
    for (uint32_t s = OURS; s <= THEIRS; s++) {
        struct checker* ck = m->ck[s];
        for (uint32_t d = 1; d < ck->def_count; d++) {
            if (!selected[s][d])
                continue;
            char     name[DEF_STR_MAX];
            uint32_t other = names_full(after, def_str(ck, d, name));
            if (!other)
                return EDIT_INVALID;
            int same = edit_equal(ck->u, ck->defs[d].node, after->u, after->defs[other].node);
            if (same < 0)
                return EDIT_INVALID;
            if (!same) {
                strcpy(m->conflict->name, name);
                m->conflict->header = false;
                m->conflict->rebound = true;
                return EDIT_CONFLICT;
            }
        }
    }
    return EDIT_CLEAN;
}

enum edit_result edit_merge(
    const struct edit_snapshot* base,
    const struct edit_snapshot* ours,
    const struct edit_snapshot* theirs,
    const struct edit_choice*   choices,
    uint32_t                    count,
    struct edit_conflict*       conflict,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group) {
    group->used = group->count = 0;
    if (!base || !ours || !theirs || !read || !conflict || (count && !choices))
        return EDIT_INVALID;
    const struct edit_snapshot* pins[] = { base, ours, theirs };
    struct edit_conflict        pending = { 0 };
    struct merge m = { .group = group, .conflict = &pending, .choices = choices, .left = count };
    memset(selected, 0, sizeof selected);
    for (uint32_t s = 0; s < 3; s++) {
        m.ck[s] = pins[s]->ck;
        m.first_file[s] = pins[s]->first_file;
        m.first_ns[s] = pins[s]->first_ns;
        if (!m.ck[s] || m.ck[s]->errors)
            return EDIT_INVALID;
        const struct unit* u = m.ck[s]->u;
        const struct unit* first = m.ck[BASE]->u;
        if (u->has_text != first->has_text
            || (u->has_text
                && (u->file_count != 1
                    || strcmp(u->paths + u->files[0].path, first->paths + first->files[0].path))))
            return EDIT_INVALID;
        memcpy(pending.revision[s], pins[s]->revision, 32);
    }
    memcpy(group->revision, ours->revision, 32);
    memcpy(group->other, theirs->revision, 32);
    m.lo = memcmp(ours->revision, theirs->revision, 32) <= 0 ? OURS : THEIRS;
    m.hi = m.lo == OURS ? THEIRS : OURS;
    enum edit_result status = merge_files(&m);
    if (status == EDIT_CLEAN)
        status = verify(&m, read(context, group));
    if (status == EDIT_CONFLICT)
        *conflict = pending;
    if (status != EDIT_CLEAN)
        group->used = group->count = 0;
    return status;
}
