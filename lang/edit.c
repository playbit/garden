/* A structural edit has two readings. First try the authored bytes at
 * their new locations. Repair references that would change, then require
 * the same full forms as a graph move or put before returning any writes.
 * Neither the projection nor the probe survives this call. */
#include "lang/edit.h"
#include "lang/graph_in.h"
#include <stdio.h>
#include <string.h>

uint32_t edit_start(const struct unit* u, const struct file* f, uint32_t n) {
    if (!n)
        return f->src_off + f->src_len;
    const struct node* e = &u->nodes[n];
    uint32_t           i = e->tok;
    if (e->kind != N_FREE) {
        /* The keyword precedes the name, possibly with comments between. */
        while (i > f->tok_first && u->toks[--i].kind == T_COMMENT) {}
        if (e->kind == N_FN && (e->flags & (NF_RAW | NF_SCRUB))) {
            while (i > f->tok_first && u->toks[--i].kind == T_COMMENT) {}
        }
        if (e->d && u->nodes[e->d].tok < i)
            i = u->nodes[e->d].tok;
    }
    uint32_t off = u->toks[i].off;
    while (off > f->src_off && (u->src[off - 1] == ' ' || u->src[off - 1] == '\t'))
        off--;
    return off;
}

static void file_name(char* path, const char* ns, bool binary) {
    strcpy(path, ns[0] ? ns : "prelude");
    for (char* p = path; *p; p++)
        if (*p == '.')
            *p = '/';
    strcat(path, binary ? ".binary.g" : ".g");
}

bool edit_path(char path[DEF_STR_MAX + 10], const struct unit* u, uint32_t ns) {
    if (u->has_text) {
        if (u->file_count != 1 || ns != NS_ROOT)
            return false;
        const char* leaf = u->paths + u->files[0].path;
        size_t      len = strlen(leaf);
        if (len <= 2 || len >= DEF_STR_MAX || strchr(leaf, '/') || strcmp(leaf + len - 2, ".g"))
            return false;
        strcpy(path, leaf);
        return true;
    }
    char name[DEF_STR_MAX];
    file_name(path, ns_str(u, ns, name, sizeof name), u->nss[ns].is_binary);
    return true;
}

int edit_equal(struct unit* a, uint32_t x, struct unit* b, uint32_t y) {
    if (a == b)
        return x == y;
    fmt_one(a, x, FMT_STORED);
    fmt_one(b, y, FMT_STORED);
    if (a->out_overflow || b->out_overflow)
        return -1;
    return a->out_len == b->out_len && !memcmp(a->out, b->out, a->out_len);
}

/* Compare definitions, not closures. A changed callee alone is one edit.
 * A changed binding appears in the full form of the caller itself. */
bool edit_diff(
    const struct edit_snapshot* before, const struct edit_snapshot* after, struct out* out) {
    struct checker* sides[] = { before->ck, after->ck };
    if (!sides[0] || !sides[1] || sides[0]->errors || sides[1]->errors)
        return false;
    for (unsigned side = 0; side < 2; side++) {
        struct checker* a = sides[side];
        struct checker* b = sides[1 - side];
        for (uint32_t d = 1; d < a->def_count; d++) {
            if (a->defs[d].kind == D_VARIANT)
                continue;
            char     name[DEF_STR_MAX];
            uint32_t other = names_full(b, def_str(a, d, name));
            if (other) {
                if (side)
                    continue;
                int same = edit_equal(a->u, a->defs[d].node, b->u, b->defs[other].node);
                if (same < 0)
                    return false;
                if (same)
                    continue;
            } else {
                fmt_one(a->u, a->defs[d].node, FMT_STORED);
                if (a->u->out_overflow)
                    return false;
            }
            out_printf(out, "%c %s\n", side ? '+' : '-', name);
            out_bytes(out, a->u->out, a->u->out_len);
            if (other) {
                out_printf(out, "+ %s\n", name);
                out_bytes(out, b->u->out, b->u->out_len);
            }
        }
    }
    return true;
}

struct plan {
    struct checker*    ck;
    struct unit        expected; /* shallow copy, only the renderer's move fields change */
    struct edit_group* group;
    const char*        text; /* add */
    const char*        from;
    const char*        to;
    char               dest[DEF_STR_MAX]; /* file receiving the added or moved definition */
    uint32_t           moving;
    struct checker*    probe;
    bool               absolute;
};

static const char* leaf(const char* s) {
    const char* dot = strrchr(s, '.');
    return dot ? dot + 1 : s;
}

/* Map both definitions and namespaces. Never match a partial word. */
static bool destination(const struct plan* p, char name[DEF_STR_MAX]) {
    if (!p->expected.move_ns)
        return true;
    size_t n = strlen(p->from), m = strlen(p->to);
    if (strncmp(name, p->from, n) || (name[n] && name[n] != '.'))
        return true;
    size_t tail = strlen(name + n);
    if (m + tail >= DEF_STR_MAX)
        return false;
    memmove(name + m, name + n, tail + 1);
    memcpy(name, p->to, m);
    return true;
}

static bool target(const struct plan* p, uint32_t d, char name[DEF_STR_MAX]) {
    if (d == p->moving)
        strcpy(name, p->to);
    else if (p->moving && p->ck->defs[d].owner == p->moving) {
        uint32_t t = p->ck->defs[d].tok;
        int      n = snprintf(
            name,
            DEF_STR_MAX,
            "%s%s%.*s",
            p->dest,
            *p->dest ? "." : "",
            (int)p->ck->u->toks[t].len,
            tok_text(p->ck, t));
        return n > 0 && n < (int)DEF_STR_MAX;
    } else
        def_str(p->ck, d, name);
    return destination(p, name);
}

static bool append(struct edit_group* g, const char* s, size_t len) {
    if (len > sizeof g->data - g->used)
        return false;
    memcpy(g->data + g->used, s, len);
    g->used += (uint32_t)len;
    return true;
}

bool edit_replace(
    const struct edit_snapshot* base,
    const struct edit_range*    range,
    const char*                 text,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group) {
    group->count = group->used = 0;
    if (!base->ck || base->ck->errors || range->source.ck != base->ck
        || memcmp(range->source.revision, base->revision, 32))
        return false;
    const struct unit* u = base->ck->u;
    if (range->file >= u->file_count)
        return false;
    const struct file* f = &u->files[range->file];
    struct edit_file*  change = &group->files[0];
    if (range->off > f->src_len || range->len > f->src_len - range->off
        || !edit_path(change->path, u, f->ns))
        return false;
    const char* src = u->src + f->src_off;
    uint32_t    end = range->off + range->len;
    if (!append(group, src, range->off) || !append(group, text, strlen(text))
        || !append(group, src + end, f->src_len - end))
    {
        group->used = 0;
        return false;
    }
    memcpy(group->revision, base->revision, 32);
    memset(group->other, 0, 32);
    change->bytes = group->data;
    change->len = group->used;
    group->count = 1;
    struct checker* after = read(context, group);
    if (after && !after->errors)
        return true;
    group->count = group->used = 0;
    return false;
}

/* Quote an old identifier that is now a keyword, including in a path. */
static bool write_name(struct edit_group* g, const char* name, bool absolute) {
    if (absolute && !append(g, "@", 1))
        return false;
    for (;;) {
        const char* dot = strchr(name, '.');
        size_t      n = dot ? (size_t)(dot - name) : strlen(name);
        if (n == 3 && !memcmp(name, "use", 3)) {
            if (!append(g, "`use`", 5))
                return false;
        } else if (!append(g, name, n))
            return false;
        if (!dot)
            return true;
        if (!append(g, ".", 1))
            return false;
        name = dot + 1;
    }
}

/* Index the resolver's references by their last token for one splice pass.
 * The output buffer is idle until the subsequent verification. */
static void index_refs(struct unit* u) {
    _Static_assert(LEX_TOKENS_MAX * sizeof(uint32_t) <= OUT_MAX, "token index");
    memset(u->out, 0, u->tok_count * sizeof(uint32_t));
    for (uint32_t i = 1; i < u->node_count; i++) {
        const struct node* e = &u->nodes[i];
        if (e->kind == N_CONS && (e->flags & NF_CONS_BARE))
            continue;
        if (u->ref_ns[i] || e->kind == N_NS_PATH) {
            memcpy(u->out + e->tok * sizeof i, &i, sizeof i);
        } else if (e->kind == N_NAME || e->kind == N_TNAME || e->kind == N_CONS) {
            /* A draft may still have a known namespace prefix. Index
             * the last known word, leaving the missing suffix intact. */
            uint32_t q = e->kind == N_CONS ? e->b : e->a;
            if (!q || !u->nodes[q].qualifier_ns)
                continue;
            while (u->nodes[q].next && u->nodes[u->nodes[q].next].qualifier_ns)
                q = u->nodes[q].next;
            memcpy(u->out + u->nodes[q].tok * sizeof i, &i, sizeof i);
        }
    }
}

/* Only a quoted use lexes as an identifier. The neighboring
 * byte alone could be the quote of an adjacent name. */
static bool quoted(const struct checker* ck, uint32_t i) {
    return ck->u->toks[i].kind == T_LOWER && tok_is(ck, i, "use");
}

/* Keep a spelling that reaches the intended definition in the probe.
 * The probe changed only declaration names and use paths. */
static bool splice(struct plan* p, uint32_t d, uint32_t start, uint32_t end) {
    const struct unit* u = p->ck->u;
    struct edit_group* g = p->group;
    uint32_t           first = p->ck->defs[d].tok;
    uint32_t           probe_tok = 0;
    char               name[DEF_STR_MAX];
    if (p->probe) {
        if (!target(p, d, name))
            return false;
        uint32_t found = names_full(p->probe, name);
        if (!found)
            return false;
        probe_tok = p->probe->defs[found].tok;
    }
    for (uint32_t i = first; i < u->tok_count && u->toks[i].off < end; i++, probe_tok++) {
        const struct tok* t = &u->toks[i];
        uint32_t          n;
        memcpy(&n, u->out + i * sizeof n, sizeof n);
        const struct node* e = &u->nodes[n];
        uint32_t           head = i;
        bool               absolute = false;
        if (d == p->moving
            && (i == first || (u->toks[i - 1].kind == T_FROM && tok_is(p->ck, i, leaf(p->from)))))
        {
            strcpy(name, leaf(p->to));
        } else if (n && e->kind == N_NS_PATH) {
            if (!e->qualifier_ns)
                return false;
            ns_str(u, e->qualifier_ns, name, sizeof name);
            char old[DEF_STR_MAX];
            strcpy(old, name);
            if (!destination(p, name))
                return false;
            uint32_t first_word = e->a ? u->nodes[e->a].tok : i;
            bool     full = u->toks[first_word].full;
            if (!strcmp(name, old)) {
                /* Qualify by insertion. Keep comments and whitespace
                 * between the authored words, even in the probe. */
                if (full)
                    continue;
                uint32_t prefix = u->nss[e->qualifier_ns].parent;
                uint32_t bit = 1;
                for (uint32_t q = e->a; q; q = u->nodes[q].next) {
                    prefix = u->nss[prefix].parent;
                    bit <<= 1;
                }
                if (p->probe) {
                    probe_tok += 1 + 2 * u->nss[prefix].depth;
                    struct unit* v = p->probe->u;
                    if (probe_tok >= v->tok_count)
                        return false;
                    uint32_t path;
                    memcpy(&path, v->out + probe_tok * sizeof path, sizeof path);
                    if (!path || v->nodes[path].kind != N_NS_PATH)
                        return false;
                    if (v->nodes[path].d & bit)
                        continue;
                }
                uint32_t left = u->toks[first_word].off;
                if (quoted(p->ck, first_word))
                    left--;
                if (left < start || !append(g, u->src + start, left - start))
                    return false;
                ns_str(u, prefix, name, sizeof name);
                if (!write_name(g, name, true) || (prefix != NS_ROOT && !append(g, ".", 1)))
                    return false;
                start = left;
                continue;
            }
            if (p->probe) {
                probe_tok -= i - first_word + full;
                probe_tok++;
                for (const char* c = name; *c; c++)
                    if (*c == '.')
                        probe_tok += 2;
            }
            absolute = true;
        } else if (n && p->probe && !u->ref_ns[n]) {
            if (!p->expected.move_ns)
                continue;
            uint32_t q = e->kind == N_CONS ? e->b : e->a;
            while (q && u->nodes[q].tok != i)
                q = u->nodes[q].next;
            if (!q)
                return false;
            ns_str(u, u->nodes[q].qualifier_ns, name, sizeof name);
            if (!destination(p, name))
                return false;
            absolute = true;
        } else if (n && p->probe) {
            if (!u->tok_def[i] || u->tok_def[i] >= p->ck->def_count
                || !target(p, u->tok_def[i], name))
                return false;
            struct unit* v = p->probe->u;
            if (probe_tok >= v->tok_count)
                return false;
            uint32_t actual = v->tok_def[probe_tok];
            char     got[DEF_STR_MAX];
            if (actual && actual < p->probe->def_count && !v->tok_local[probe_tok]
                && !strcmp(name, def_str(p->probe, actual, got)))
                continue;
            absolute = p->absolute || !strchr(name, '.') || t->zero;
        } else
            continue;

        if (n) {
            uint32_t qual = e->kind == N_CONS ? e->b : e->a;
            if (qual)
                head = u->nodes[qual].tok;
            if (u->toks[head].full)
                head--;
        }
        uint32_t left = u->toks[head].off;
        if (quoted(p->ck, head))
            left--;
        if (left < start || !append(g, u->src + start, left - start)
            || !write_name(g, name, absolute))
            return false;
        /* Never drop a comment embedded in a qualified name. */
        for (uint32_t k = head; k < i; k++)
            if (u->toks[k].kind == T_COMMENT)
                return false;
        start = t->off + t->len;
        if (quoted(p->ck, i)) {
            start++;
            /* A closing quote can be the only separator before the
             * next path. Stored forms omit unused imports, so joining
             * two words here could go unnoticed by verification. */
            if (e->kind == N_NS_PATH && e->next && g->data[g->used - 1] != '`' && start < end
                && u->src[start] >= 'a' && u->src[start] <= 'z' && !append(g, " ", 1))
                return false;
        }
    }
    return start <= end && append(g, u->src + start, end - start);
}

static bool extra(struct plan* p, uint32_t mark) {
    struct edit_group* g = p->group;
    /* A trailing free comment must not become attached to the addition. */
    if (g->used > mark) {
        if (g->data[g->used - 1] != '\n' && !append(g, "\n", 1))
            return false;
        if ((g->used - mark < 2 || g->data[g->used - 2] != '\n') && !append(g, "\n", 1))
            return false;
    }
    if (p->text)
        return append(g, p->text, strlen(p->text));
    const struct unit* u = p->ck->u;
    const struct def*  d = &p->ck->defs[p->moving];
    const struct file* f = &u->files[d->file];
    return splice(
        p, p->moving, edit_start(u, f, d->node), edit_start(u, f, u->nodes[d->node].next));
}

/* A file is copied in source order. Only cross-file moves remove an
 * entry and append it elsewhere. Leave empty files in place. */
static bool write_files(struct plan* p) {
    struct edit_group* g = p->group;
    struct unit*       u = p->ck->u;
    g->count = g->used = 0;
    index_refs(u);
    if (p->probe)
        index_refs(p->probe->u);
    bool add = p->text
            || (p->moving && ns_full(u, *p->dest ? p->dest : NULL) != p->ck->defs[p->moving].ns);
    uint32_t d = 1;
    for (uint32_t i = 0; i < u->file_count; i++) {
        const struct file* f = &u->files[i];
        char               name[DEF_STR_MAX];
        ns_str(u, f->ns, name, sizeof name);
        bool     receive = add && !strcmp(name, p->dest);
        uint32_t mark = g->used, pos = f->src_off;
        while (d < p->ck->def_count && p->ck->defs[d].file == i) {
            const struct def* def = &p->ck->defs[d];
            if (!def->owner) {
                uint32_t start = edit_start(u, f, def->node);
                uint32_t end = edit_start(u, f, u->nodes[def->node].next);
                if (start < pos || !append(g, u->src + pos, start - pos)
                    || (!(d == p->moving && add) && !splice(p, d, start, end)))
                    return false;
                pos = end;
            }
            d++;
        }
        if (!append(g, u->src + pos, f->src_off + f->src_len - pos) || (receive && !extra(p, mark)))
            return false;
        if (!destination(p, name))
            return false;
        struct edit_file* e = &g->files[g->count];
        file_name(e->path, name, false);
        char old[DEF_STR_MAX + 10];
        if (!edit_path(old, u, f->ns))
            return false;
        e->len = g->used - mark;
        e->bytes = g->data + mark;
        if (strcmp(e->path, old)) {
            g->count++;
            struct edit_file* del = &g->files[g->count++];
            strcpy(del->path, old);
            del->bytes = NULL;
            del->len = 0;
        } else if (e->len != f->src_len || memcmp(e->bytes, u->src + f->src_off, e->len))
            g->count++;
        else
            g->used = mark;
    }
    if (add) {
        uint32_t ns = ns_full(u, *p->dest ? p->dest : NULL);
        for (uint32_t i = 0; i < u->file_count; i++)
            if (u->files[i].ns == ns)
                return true;
        uint32_t mark = g->used;
        if (!extra(p, mark))
            return false;
        struct edit_file* e = &g->files[g->count++];
        file_name(e->path, p->dest, false);
        e->bytes = g->data + mark;
        e->len = g->used - mark;
    }
    for (uint32_t n = NS_ROOT + 1; n < u->ns_count && p->expected.move_ns; n++) {
        if (!u->nss[n].is_binary)
            continue;
        char name[DEF_STR_MAX], old[DEF_STR_MAX + 10];
        ns_str(u, n, name, sizeof name);
        if (!edit_path(old, u, n))
            return false;
        if (!destination(p, name))
            return false;
        struct edit_file* e = &g->files[g->count];
        file_name(e->path, name, true);
        if (!strcmp(e->path, old))
            continue;
        char hex[66];
        for (unsigned i = 0; i < 32; i++)
            snprintf(hex + i * 2, 3, "%02x", u->nss[n].digest[i]);
        hex[64] = '\n';
        e->bytes = g->data + g->used;
        e->len = 65;
        if (!append(g, hex, 65))
            return false;
        g->count++;
        struct edit_file* del = &g->files[g->count++];
        strcpy(del->path, old);
        del->bytes = NULL;
        del->len = 0;
    }
    return true;
}

static bool preserved(struct plan* p, struct checker* after) {
    if (!after || after->errors)
        return false;
    for (uint32_t d = 1; d < p->ck->def_count; d++) {
        const struct def* def = &p->ck->defs[d];
        if (def->owner)
            continue;
        char name[DEF_STR_MAX];
        if (!target(p, d, name))
            return false;
        uint32_t other = names_full(after, name);
        if (!other || edit_equal(&p->expected, def->node, after->u, after->defs[other].node) != 1)
            return false;
    }
    return true;
}

static bool plan(struct plan* p, edit_read* read, void* context) {
    if (p->ck->u->has_text)
        return false; /* Adding and moving require a project namespace tree. */
    /* A local may hide even the first word of a full path. Retry with
     * the root marker, still subject to the same verification. */
    for (unsigned pass = 0; pass < 2; pass++) {
        p->probe = NULL;
        if (!write_files(p))
            break;
        p->probe = read(context, p->group);
        if (!p->probe || p->probe->errors || (p->text && p->probe->def_count <= p->ck->def_count))
            break;
        p->absolute = pass;
        if (!write_files(p))
            break;
        if (preserved(p, read(context, p->group)))
            return true;
    }
    p->group->count = p->group->used = 0;
    out_put(p->ck->u->err, "lang: cannot preserve bindings across this edit\n");
    return false;
}

static bool namespace_name(const char* name) {
    char test[DEF_STR_MAX];
    int  n = snprintf(test, sizeof test, "%s.a", name);
    return n > 0 && n < (int)sizeof test && graph_full_word((const uint8_t*)test, (uint32_t)n)
        && strcmp(name, "prelude") && strncmp(name, "prelude.", 8);
}

bool edit_add(
    const struct edit_snapshot* base,
    const char*                 ns,
    const char*                 text,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group) {
    group->count = group->used = 0;
    if (!base->ck || base->ck->errors || (*ns && !namespace_name(ns)))
        return false;
    memcpy(group->revision, base->revision, 32);
    memset(group->other, 0, 32);
    struct plan p = { .ck = base->ck, .expected = *base->ck->u, .group = group, .text = text };
    strcpy(p.dest, ns);
    return plan(&p, read, context);
}

bool edit_move(
    const struct edit_snapshot* base,
    const char*                 from,
    const char*                 to,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group) {
    group->count = group->used = 0;
    struct checker* ck = base->ck;
    if (!ck || ck->errors || !*from || strlen(to) >= DEF_STR_MAX
        || !graph_full_word((const uint8_t*)to, (uint32_t)strlen(to)) || ns_full(ck->u, to)
        || names_full(ck, to))
        return false;
    memcpy(group->revision, base->revision, 32);
    memset(group->other, 0, 32);
    struct plan p = { .ck = ck, .expected = *ck->u, .group = group, .from = from, .to = to };
    uint32_t    ns = ns_full(ck->u, from);
    if (ns) {
        if (ck->u->nss[ns].is_binary || !namespace_name(to)
            || (!strncmp(from, to, strlen(from)) && to[strlen(from)] == '.'))
            return false;
        p.expected.move_ns = ns;
        p.expected.move_path = to;
    } else {
        p.moving = names_full(ck, from);
        if (!p.moving)
            return false;
        const char* last = leaf(to);
        if (last != to) {
            memcpy(p.dest, to, (size_t)(last - to - 1));
            if (!namespace_name(p.dest))
                return false;
        }
        /* Feed the stored renderer the same destinations as the byte
         * splices. names_build places constructors directly after the enum. */
        static char              variants[VARIANTS_MAX][DEF_STR_MAX];
        static struct fmt_rename renames[1 + VARIANTS_MAX];
        uint32_t                 parent = ck->defs[p.moving].ns;
        renames[0] = (struct fmt_rename){ parent, leaf(from), to };
        uint32_t count = 1;
        for (uint32_t v = p.moving + 1; v < ck->def_count && ck->defs[v].owner == p.moving; v++) {
            if (count > VARIANTS_MAX)
                return false;
            char* path = variants[count - 1];
            if (!target(&p, v, path))
                return false;
            renames[count++] = (struct fmt_rename){ parent, leaf(path), path };
        }
        p.expected.renames = renames;
        p.expected.rename_count = count;
        p.expected.rename_node = ck->defs[p.moving].node;
        p.expected.rename_name = last;
    }
    return plan(&p, read, context);
}
