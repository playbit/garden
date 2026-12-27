/* List what a merge did and what it asks, against the candidate a person
 * may have edited since. Every comparison is of one definition's written
 * bytes and its resolved full form, never of what it reaches. */
#include <stdio.h>
#include <string.h>
#include "lang/edit_review.h"
#include "lib/sha256.h"

struct review {
    const struct edit_snapshot* pins;
    struct checker*             ck[4];
    uint32_t                    first[4];
    edit_report*                report;
    void*                       arg;
    /* The proposed files as edit_merge gave them to be read. It clears its
     * group when the result does not stand, and a person still edits it. */
    edit_read* read;
    void*      context;
    uint32_t   files, used;
    bool       merged; /* no conflict was left before the reading */
    char*      names;  /* the lists that moves makes */
    uint32_t   names_max;
};

static struct edit_choice choices[EDIT_CONFLICTS_MAX];
static struct edit_item   item;

static struct checker* proposed(void* context, const struct edit_group* group) {
    struct review* r = context;
    r->merged = true;
    r->files = group->count;
    r->used = group->used;
    r->ck[EDIT_CANDIDATE] = r->read(r->context, group);
    return r->ck[EDIT_CANDIDATE];
}

/* ---- one definition ------------------------------------------------------ */

static bool declared(const struct review* r, uint32_t side, uint32_t d) {
    const struct def* e = &r->ck[side]->defs[d];
    return e->kind != D_VARIANT && e->file >= r->first[side]
        && e->file < r->ck[side]->u->file_count;
}

static uint32_t find(const struct review* r, uint32_t side, const char* name) {
    if (!r->ck[side])
        return 0;
    uint32_t d = names_full(r->ck[side], name);
    return d && declared(r, side, d) ? d : 0;
}

static struct edit_piece trimmed(const struct unit* u, uint32_t start, uint32_t end) {
    while (end > start && u->src[end - 1] && strchr(" \t\n\r", u->src[end - 1]))
        end--;
    return (struct edit_piece){ u->src + start, end - start };
}

/* What a file has from an entry to the next. */
static struct edit_piece entry_text(const struct unit* u, const struct file* f, uint32_t n) {
    return trimmed(u, edit_start(u, f, n), edit_start(u, f, u->nodes[n].next));
}

/* The same bytes edit_merge moves, with the attached comments. */
static struct edit_piece written(const struct review* r, uint32_t side, uint32_t d) {
    if (!d)
        return (struct edit_piece){ 0 };
    const struct checker* ck = r->ck[side];
    const struct unit*    u = ck->u;
    const struct file*    f = &u->files[ck->defs[d].file];
    return entry_text(u, f, ck->defs[d].node);
}

static const struct file* file_at(const struct review* r, uint32_t side, const char* path) {
    if (!r->ck[side])
        return NULL;
    const struct unit* u = r->ck[side]->u;
    for (uint32_t i = r->first[side]; i < u->file_count; i++) {
        char own[DEF_STR_MAX + 10];
        if (edit_path(own, u, u->files[i].ns) && !strcmp(own, path))
            return &u->files[i];
    }
    return NULL;
}

/* The first entry after the leading comment. */
static uint32_t entry(const struct unit* u, const struct file* f) {
    uint32_t n = f->entries;
    return n && u->nodes[n].kind == N_FREE ? u->nodes[n].next : n;
}

static struct edit_piece header(const struct review* r, uint32_t side, const char* path) {
    const struct file* f = file_at(r, side, path);
    if (!f)
        return (struct edit_piece){ 0 };
    const struct unit* u = r->ck[side]->u;
    return trimmed(u, f->src_off, edit_start(u, f, entry(u, f)));
}

static bool same_piece(struct edit_piece a, struct edit_piece b) {
    return a.len == b.len && (!a.len || !memcmp(a.bytes, b.bytes, a.len));
}

/* The copy of a heading in a side's file, counted from 1, or none. */
static struct edit_piece heading(
    const struct review* r,
    uint32_t             side,
    const char*          path,
    struct edit_piece    text,
    uint32_t             copy) {
    const struct file* f = file_at(r, side, path);
    if (!f)
        return (struct edit_piece){ 0 };
    const struct unit* u = r->ck[side]->u;
    for (uint32_t n = entry(u, f); n; n = u->nodes[n].next) {
        if (u->nodes[n].kind != N_FREE)
            continue;
        struct edit_piece p = entry_text(u, f, n);
        if (same_piece(p, text) && !--copy)
            return p;
    }
    return (struct edit_piece){ 0 };
}

/* Lengths keep neighbouring fields apart. */
static void add(struct sha256* h, const void* bytes, uint32_t len) {
    sha256_update(h, &len, sizeof len);
    if (len)
        sha256_update(h, bytes, len);
}

/* Absence, or the written bytes and the full form. */
static bool state(const struct review* r, uint32_t side, uint32_t d, uint8_t out[32]) {
    struct sha256 h;
    sha256_init(&h);
    if (d) {
        struct edit_piece p = written(r, side, d);
        struct unit*      u = r->ck[side]->u;
        fmt_one(u, r->ck[side]->defs[d].node, FMT_STORED);
        if (u->out_overflow)
            return false;
        add(&h, p.bytes, p.len);
        add(&h, u->out, u->out_len);
    }
    sha256_final(&h, out);
    return true;
}

static void begin(struct sha256* h) {
    uint8_t kind[2] = { (uint8_t)item.kind, item.header };
    sha256_init(h);
    add(h, kind, sizeof kind);
    add(h, item.name, (uint32_t)strlen(item.name));
}

static void send(struct review* r, struct sha256* key) {
    sha256_final(key, item.key);
    r->report(r->arg, &item);
}

/* The definition name. Its states on the three sides are in the key, but
 * for REBOUND. */
static bool definition(
    struct review* r, enum edit_kind kind, const char* name, uint8_t states[3][32]) {
    struct sha256 key;
    item = (struct edit_item){ .kind = kind };
    strcpy(item.name, name);
    begin(&key);
    for (uint32_t s = 0; s < 3; s++) {
        item.piece[s] = written(r, s, find(r, s, name));
        if (states)
            add(&key, states[s], 32);
    }
    uint32_t d = find(r, EDIT_CANDIDATE, name);
    item.piece[EDIT_CANDIDATE] = written(r, EDIT_CANDIDATE, d);
    if (!state(r, EDIT_CANDIDATE, d, item.holds))
        return false;
    send(r, &key);
    return true;
}

static bool alternatives(const struct review* r, const char* name, uint8_t states[3][32]) {
    for (uint32_t s = 0; s < 3; s++)
        if (!state(r, s, find(r, s, name), states[s]))
            return false;
    return true;
}

/* ---- conflicts ----------------------------------------------------------- */

/* A comment that is a file's own. copy is 0 for the leading one, and else
 * tells apart headings with the same bytes. */
static void comment(
    struct review*          r,
    enum edit_kind          kind,
    const char*             path,
    const struct edit_piece piece[4],
    uint32_t                copy) {
    struct sha256 key, holds;
    item = (struct edit_item){ .kind = kind, .header = true };
    strcpy(item.name, path);
    begin(&key);
    if (copy)
        add(&key, &copy, sizeof copy);
    sha256_init(&holds);
    for (uint32_t s = 0; s < 4; s++) {
        struct edit_piece p = item.piece[s] = piece[s];
        uint8_t           present = p.bytes != NULL;
        add(s < 3 ? &key : &holds, &present, 1);
        add(s < 3 ? &key : &holds, p.bytes, p.len);
    }
    sha256_final(&holds, item.holds);
    send(r, &key);
}

static bool conflict(struct review* r, const struct edit_conflict* c) {
    if (!c->header) {
        uint8_t states[3][32];
        return alternatives(r, c->name, states)
            && definition(r, EDIT_KIND_CONFLICT, c->name, states);
    }
    struct edit_piece piece[4];
    for (uint32_t s = 0; s < 4; s++)
        piece[s] = header(r, s, c->name);
    comment(r, EDIT_KIND_CONFLICT, c->name, piece, 0);
    return true;
}

/* While collecting, the key alone is wanted. */
static void ignore(void* context, const struct edit_item* i) {
    (void)context;
    (void)i;
}

static bool picked(const struct edit_pick* picks, uint32_t count) {
    for (uint32_t i = 0; i < count; i++)
        if (!memcmp(picks[i].key, item.key, 32))
            return true;
    return false;
}

/* ---- names dropped and added --------------------------------------------- */

/* Which of base, ours and theirs has the name, a bit each. */
static uint32_t present(const struct review* r, const char* name) {
    uint32_t in = 0;
    for (uint32_t s = 0; s < 3; s++)
        in |= (uint32_t)(find(r, s, name) != 0) << s;
    return in;
}

#define IN(side) (1u << EDIT_##side)

/* Names of one side whose presence within mask is want, a line each, in
 * the bytes the group leaves over. */
static bool list(
    struct review*     r,
    uint32_t           side,
    uint32_t           mask,
    uint32_t           want,
    struct edit_piece* out,
    uint32_t*          used) {
    struct checker* ck = r->ck[side];
    uint32_t        start = *used;
    for (uint32_t d = 1; d < ck->def_count; d++) {
        char name[DEF_STR_MAX];
        if (!declared(r, side, d) || (present(r, def_str(ck, d, name)) & mask) != want)
            continue;
        uint32_t len = (uint32_t)strlen(name);
        if (len + 1 > r->names_max - *used)
            return false;
        memcpy(r->names + *used, name, len);
        r->names[*used + len] = '\n';
        *used += len + 1;
    }
    *out = *used == start
             ? (struct edit_piece){ 0 }
             : (struct edit_piece){ r->names + start, *used - start };
    return true;
}

/* The names of one list with what that side has for each. With kept, also
 * list those it has. */
static bool listed(
    struct review* r, const struct edit_piece* p, uint32_t side, struct sha256* h, uint32_t* kept) {
    for (uint32_t at = 0; at < p->len;) {
        const char* line = p->bytes + at;
        uint32_t    len = (uint32_t)((const char*)memchr(line, '\n', p->len - at) - line);
        char        name[DEF_STR_MAX];
        uint8_t     has[32];
        memcpy(name, line, len);
        name[len] = 0;
        at += len + 1;
        uint32_t d = find(r, side, name);
        if (!state(r, side, d, has))
            return false;
        add(h, name, len);
        add(h, has, sizeof has);
        if (!kept || !d)
            continue;
        if (len + 1 > r->names_max - *kept)
            return false;
        memcpy(r->names + *kept, line, len + 1);
        *kept += len + 1;
    }
    return true;
}

static bool names(
    struct review* r, enum edit_kind kind, struct edit_piece piece[3], uint32_t used) {
    struct sha256 key, holds;
    item = (struct edit_item){ .kind = kind };
    uint32_t len =
        (uint32_t)((const char*)memchr(piece[0].bytes, '\n', piece[0].len) - piece[0].bytes);
    memcpy(item.name, piece[0].bytes, len);
    begin(&key);
    sha256_init(&holds);
    uint32_t start = used;
    for (uint32_t s = 0; s < 3; s++) {
        item.piece[s] = piece[s];
        uint8_t has = piece[s].bytes != NULL;
        add(&key, &has, 1);
        if (!listed(r, &piece[s], s, &key, NULL))
            return false;
        /* A person can answer with a name of their own, so the answer to
         * COMPETING covers every name that is new in the candidate. A move
         * on both sides lists the same destinations twice. */
        if ((s == EDIT_BASE
             || (kind == EDIT_KIND_MOVE
                 && (s < EDIT_THEIRS || piece[s].bytes != piece[EDIT_OURS].bytes)))
            && !listed(r, &piece[s], EDIT_CANDIDATE, &holds, &used))
            return false;
    }
    if (kind == EDIT_KIND_COMPETING) {
        struct edit_piece own;
        if (!list(r, EDIT_CANDIDATE, IN(BASE), 0, &own, &used)
            || !listed(r, &own, EDIT_CANDIDATE, &holds, NULL))
            return false;
    }
    if (used != start)
        item.piece[EDIT_CANDIDATE] = (struct edit_piece){ r->names + start, used - start };
    sha256_final(&holds, item.holds);
    send(r, &key);
    return true;
}

/* Distinct additions beside a common deletion could be two destinations
 * for one move, even with no caller and no content in common. A move is
 * never established here: the lists are what a person compares. */
static bool moves(struct review* r) {
    const uint32_t    all = IN(BASE) | IN(OURS) | IN(THEIRS);
    struct edit_piece dropped, common, added[3] = { 0 };
    uint32_t          used = 0;
    if (!list(r, EDIT_BASE, all, IN(BASE), &dropped, &used)
        || !list(r, EDIT_OURS, all, IN(OURS) | IN(THEIRS), &common, &used)
        || !list(r, EDIT_OURS, all, IN(OURS), &added[EDIT_OURS], &used)
        || !list(r, EDIT_THEIRS, all, IN(THEIRS), &added[EDIT_THEIRS], &used))
        return false;
    if (dropped.len && common.len
        && !names(r, EDIT_KIND_MOVE, (struct edit_piece[3]){ dropped, common, common }, used))
        return false;
    if (dropped.len && added[EDIT_OURS].len && added[EDIT_THEIRS].len)
        return names(
            r,
            EDIT_KIND_COMPETING,
            (struct edit_piece[3]){ dropped, added[EDIT_OURS], added[EDIT_THEIRS] },
            used);
    for (uint32_t s = EDIT_OURS; s <= EDIT_THEIRS; s++) {
        /* A name both sides moved together is no source for another move. */
        uint32_t          mask = common.len ? all : IN(BASE) | 1u << s;
        struct edit_piece piece[3] = { [EDIT_BASE] = { 0 } };
        if (!added[s].len)
            continue;
        if (!list(r, EDIT_BASE, mask, mask & ~(1u << s), &piece[EDIT_BASE], &used))
            return false;
        piece[s] = added[s];
        if (piece[EDIT_BASE].len && !names(r, EDIT_KIND_MOVE, piece, used))
            return false;
    }
    return true;
}

/* ---- every definition ---------------------------------------------------- */

/* Compare what was written, without layout or comments. */
static uint32_t word(const struct unit* u, uint32_t k, uint32_t end) {
    while (k < u->tok_count && u->toks[k].off < end
           && (!u->toks[k].len || u->toks[k].kind == T_COMMENT))
        k++;
    return k < u->tok_count && u->toks[k].off < end ? k : UINT32_MAX;
}

static bool same_words(const struct review* r, uint32_t a, uint32_t x, uint32_t b, uint32_t y) {
    const struct unit* u[] = { r->ck[a]->u, r->ck[b]->u };
    struct edit_piece  p[] = { written(r, a, x), written(r, b, y) };
    uint32_t           k[2], end[2];
    for (uint32_t i = 0; i < 2; i++) {
        uint32_t start = (uint32_t)(p[i].bytes - u[i]->src);
        end[i] = start + p[i].len;
        k[i] = u[i]->nodes[r->ck[i ? b : a]->defs[i ? y : x].node].tok;
        while (k[i] && u[i]->toks[k[i] - 1].off >= start)
            k[i]--;
    }
    for (;; k[0]++, k[1]++) {
        for (uint32_t i = 0; i < 2; i++)
            k[i] = word(u[i], k[i], end[i]);
        if (k[0] == UINT32_MAX || k[1] == UINT32_MAX)
            return k[0] == k[1];
        const struct tok *l = &u[0]->toks[k[0]], *h = &u[1]->toks[k[1]];
        if (l->len != h->len || memcmp(u[0]->src + l->off, u[1]->src + h->off, l->len))
            return false;
    }
}

/* A definition, a constructor or a builtin, which is there for everyone. */
static bool stands(const struct review* r, uint32_t side, const char* name) {
    return names_any(r->ck[side], name) || sys_lookup(name, (uint32_t)strlen(name));
}

static bool everywhere(const struct review* r, const char* name) {
    for (uint32_t s = 0; s < 3; s++)
        if (!stands(r, s, name))
            return false;
    return true;
}

static bool is_word(const struct unit* u, uint32_t i) {
    return u->toks[i].kind == T_LOWER || u->toks[i].kind == T_UPPER;
}

/* Token b goes on with the name that token a is in: no space between. */
static bool goes_on(const struct unit* u, uint32_t a, uint32_t b) {
    return (u->toks[a].kind == T_DOT) != (u->toks[b].kind == T_DOT)
        && u->toks[a].off + u->toks[a].len == u->toks[b].off
        && (u->toks[a].kind == T_DOT ? is_word(u, b) : is_word(u, a));
}

struct tok_span {
    uint32_t first, last;
};

/* The first and last token of the dotted name with token i. */
static struct tok_span dotted(const struct unit* u, uint32_t i, uint32_t first, uint32_t end) {
    struct tok_span s = { i, i };
    while (s.first > first && goes_on(u, s.first - 1, s.first))
        s.first--;
    while (s.last + 1 < end && goes_on(u, s.last, s.last + 1))
        s.last++;
    if (u->toks[s.last].kind == T_DOT)
        s.last--;
    return s;
}

/* Whether some side has another answer for a name than what it means, in a
 * namespace or one around it, and one of the two is not in every revision.
 * The name can go on with fields, so each beginning of it counts. */
static bool answered(
    const struct review* r, uint32_t ns, const char* name, const char* meant, bool known) {
    const struct unit* u = r->ck[EDIT_CANDIDATE]->u;
    char               scope[DEF_STR_MAX], full[2 * DEF_STR_MAX];
    ns_str(u, ns, scope, sizeof scope);
    for (;;) {
        int n = snprintf(full, sizeof full, "%s%s%s", scope, scope[0] ? "." : "", name);
        for (char* end = full + n; end; end = strrchr(full + (size_t)n - strlen(name), '.')) {
            *end = 0;
            if (!strcmp(full, meant))
                continue;
            for (uint32_t s = EDIT_OURS; s <= EDIT_CANDIDATE; s++)
                if (stands(r, s, full) && !(known && everywhere(r, full)))
                    return true;
        }
        if (!scope[0])
            return false;
        char* dot = strrchr(scope, '.');
        *(dot ? dot : scope) = 0;
    }
}

/* Put the namespace that a use before token i binds to the first word of
 * name in its place. *at is where that use stands, and the next search
 * goes on before it, since a use can name an earlier one. */
static bool used(const struct unit* u, uint32_t first, uint32_t* at, char* name, uint32_t max) {
    uint32_t    found = 0, words = 0;
    const char* dot = strchr(name, '.');
    size_t      head = dot ? (size_t)(dot - name) : strlen(name);
    for (uint32_t i = first; i < *at; i++) {
        if (u->toks[i].kind == T_USE)
            words = 1;
        else if (
            words && u->toks[i].kind != T_LOWER && u->toks[i].kind != T_DOT
            && u->toks[i].kind != T_FULL)
            words = 0;
        if (!words || u->toks[i].kind != T_LOWER || u->toks[i].len != head
            || memcmp(u->src + u->toks[i].off, name, head) || goes_on(u, i, i + 1))
            continue;
        found = i;
    }
    if (!found)
        return false;
    struct tok_span s = dotted(u, found, first, found + 1);
    char            rest[DEF_STR_MAX];
    uint32_t        start = u->toks[s.first].off;
    snprintf(rest, sizeof rest, "%s", name + head);
    int n = snprintf(
        name,
        max,
        "%.*s%s",
        (int)(u->toks[found].off + u->toks[found].len - start),
        u->src + start,
        rest);
    *at = s.first;
    return n > 0 && (uint32_t)n < max && !u->toks[s.first].full;
}

/* A person's own text says which definition it meant only by a name. Ask
 * when the name has a second answer, which it may have meant when it was
 * written. A full name has none. */
static bool ambiguous(const struct review* r, uint32_t d) {
    struct checker*    ck = r->ck[EDIT_CANDIDATE];
    const struct unit* u = ck->u;
    struct edit_piece  p = written(r, EDIT_CANDIDATE, d);
    uint32_t           stop = (uint32_t)(p.bytes - u->src) + p.len;
    uint32_t           first = u->nodes[ck->defs[d].node].tok, end = first;
    while (end < u->tok_count && u->toks[end].off < stop)
        end++;
    for (uint32_t i = first + 1; i < end; i++) {
        const struct tok* t = &u->toks[i];
        uint32_t          x = u->tok_def[i];
        struct tok_span   s = dotted(u, i, first + 1, end);
        char              name[DEF_STR_MAX], meant[DEF_STR_MAX];
        if (x >= ck->def_count || u->tok_local[i] || u->toks[s.first].full)
            continue;
        if (!x && (t->kind != T_LOWER || s.first != s.last || !sys_lookup(u->src + t->off, t->len)))
            continue;
        uint32_t start = u->toks[s.first].off,
                 len = u->toks[s.last].off + u->toks[s.last].len - start;
        if (len >= sizeof name)
            continue;
        memcpy(name, u->src + start, len);
        name[len] = 0;
        if (x)
            def_str(ck, x, meant);
        else
            strcpy(meant, name);
        bool     known = everywhere(r, meant);
        uint32_t at = i;
        do {
            if (answered(r, ck->defs[d].ns, name, meant, known))
                return true;
        } while (used(u, first, &at, name, sizeof name));
    }
    return false;
}

/* A caller nobody edited can bind to a name the other side added. Compare
 * the candidate with the sides that wrote its exact text, and only when
 * there is none with those that wrote the same words. The rest is a
 * person's own. */
static int rebound(struct review* r, uint32_t d, const char* name) {
    struct edit_piece mine = written(r, EDIT_CANDIDATE, d);
    for (uint32_t exact = 1;; exact--) {
        bool wrote = false;
        for (uint32_t s = EDIT_OURS; s <= EDIT_THEIRS; s++) {
            uint32_t e = find(r, s, name);
            if (!e
                || !(
                    exact ? same_piece(written(r, s, e), mine)
                          : same_words(r, s, e, EDIT_CANDIDATE, d)))
                continue;
            int same = edit_equal(
                r->ck[s]->u,
                r->ck[s]->defs[e].node,
                r->ck[EDIT_CANDIDATE]->u,
                r->ck[EDIT_CANDIDATE]->defs[d].node);
            if (same)
                return same < 0 ? -1 : 0;
            wrote = true;
        }
        if (wrote)
            return true;
        if (!exact)
            return ambiguous(r, d);
    }
}

/* The kind of a change that a merge takes without asking, or 0. */
static enum edit_kind settled(bool ours, bool theirs, bool both) {
    return ours && theirs ? (both ? EDIT_KIND_BOTH : 0)
         : ours           ? EDIT_KIND_OURS
         : theirs         ? EDIT_KIND_THEIRS
                          : 0;
}

static void commented(
    struct review* r, const char* path, const struct edit_piece piece[4], uint32_t copy) {
    enum edit_kind kind = settled(
        !same_piece(piece[EDIT_BASE], piece[EDIT_OURS]),
        !same_piece(piece[EDIT_BASE], piece[EDIT_THEIRS]),
        same_piece(piece[EDIT_OURS], piece[EDIT_THEIRS]));
    if (kind)
        comment(r, kind, path, piece, copy);
}

/* A file's leading comment and its headings, which are no definition's. */
static void comments(struct review* r) {
    for (uint32_t side = EDIT_BASE; side <= EDIT_THEIRS; side++) {
        const struct unit* u = r->ck[side]->u;
        for (uint32_t i = r->first[side]; i < u->file_count; i++) {
            const struct file* f = &u->files[i];
            char               path[DEF_STR_MAX + 10];
            struct edit_piece  piece[4];
            if (!edit_path(path, u, f->ns))
                continue;
            bool seen = false;
            for (uint32_t s = 0; s < 4; s++) {
                seen |= s < side && file_at(r, s, path);
                piece[s] = header(r, s, path);
                if (!piece[s].len)
                    piece[s].bytes = NULL;
            }
            if (!seen)
                commented(r, path, piece, 0);
            for (uint32_t n = entry(u, f); n; n = u->nodes[n].next) {
                if (u->nodes[n].kind != N_FREE)
                    continue;
                struct edit_piece text = entry_text(u, f, n);
                uint32_t          copy = 1;
                for (uint32_t k = entry(u, f); k != n; k = u->nodes[k].next)
                    copy += u->nodes[k].kind == N_FREE && same_piece(entry_text(u, f, k), text);
                seen = false;
                for (uint32_t s = 0; s < 4; s++) {
                    piece[s] = heading(r, s, path, text, copy);
                    seen |= s < side && piece[s].bytes;
                }
                if (!seen)
                    commented(r, path, piece, copy);
            }
        }
    }
}

static bool changes(struct review* r) {
    for (uint32_t side = EDIT_BASE; side <= EDIT_THEIRS; side++) {
        struct checker* ck = r->ck[side];
        for (uint32_t d = 1; d < ck->def_count; d++) {
            char    name[DEF_STR_MAX];
            uint8_t states[3][32];
            if (!declared(r, side, d) || present(r, def_str(ck, d, name)) & ((1u << side) - 1))
                continue;
            if (!alternatives(r, name, states))
                return false;
            bool           ours = memcmp(states[EDIT_BASE], states[EDIT_OURS], 32) != 0;
            bool           theirs = memcmp(states[EDIT_BASE], states[EDIT_THEIRS], 32) != 0;
            bool           both = memcmp(states[EDIT_OURS], states[EDIT_THEIRS], 32) == 0;
            enum edit_kind kind = settled(ours, theirs, both);
            if (kind && !definition(r, kind, name, states))
                return false;
        }
    }
    struct checker* ck = r->ck[EDIT_CANDIDATE];
    for (uint32_t d = 1; d < ck->def_count; d++) {
        char name[DEF_STR_MAX];
        if (!declared(r, EDIT_CANDIDATE, d))
            continue;
        int other = rebound(r, d, def_str(ck, d, name));
        if (other < 0 || (other && !definition(r, EDIT_KIND_REBOUND, name, NULL)))
            return false;
    }
    comments(r);
    return true;
}

/* ---- what the constants come to ------------------------------------------ */

static void quiet(void* arg, const char* bytes, uint32_t len) {
    (void)arg;
    (void)bytes;
    (void)len;
}

/* An error elsewhere in the project leaves these values standing, also one
 * that the resolver says and the checker then finds in its place. */
static bool check_constants(const struct review* r, uint32_t side, char* passes) {
    struct checker* ck = r->ck[side];
    struct unit*    u = ck->u;
    struct out*     err = u->err;
    u->err = &(struct out){ quiet, NULL };
    bool begun = !check_begin(ck, u);
    for (uint32_t d = 1; begun && d < ck->def_count; d++)
        if (declared(r, side, d) && ck->defs[d].kind == D_CONST)
            program_add(ck, d);
    if (begun) {
        (void)program_reach(ck, passes);
        (void)check(ck);
    }
    u->err = err;
    return begun;
}

struct value_text {
    char*    bytes;
    uint32_t len, max;
};

static void append(void* arg, const char* bytes, uint32_t len) {
    struct value_text* t = arg;
    if (len <= t->max - t->len)
        memcpy(t->bytes + t->len, bytes, len);
    /* A text that does not fit stays unknown. */
    t->len = len <= t->max - t->len ? t->len + len : t->max;
}

static bool differ(const struct edit_piece p[4]) {
    for (uint32_t s = 1; s < 4; s++)
        if (!p[s].bytes != !p[0].bytes || !same_piece(p[s], p[0]))
            return true;
    return false;
}

static void constant(struct review* r, const char* name) {
    struct edit_piece text[4] = { 0 }, value[4] = { 0 };
    uint32_t          max = r->names_max / 4;
    for (uint32_t s = 0; s < 4; s++) {
        uint32_t d = find(r, s, name);
        if (!d || r->ck[s]->defs[d].kind != D_CONST)
            continue;
        struct value_text t = { r->names + s * max, 0, max };
        text[s] = written(r, s, d);
        bool known = const_text(r->ck[s], d, &(struct out){ append, &t });
        value[s] = (struct edit_piece){ t.bytes, known && t.len < max ? t.len : 0 };
    }
    if (!differ(text) && !differ(value))
        return;
    /* A long list of consequences reads alike everywhere. Say it once. */
    for (uint32_t s = 0; s < EDIT_CANDIDATE; s++)
        if (text[EDIT_CANDIDATE].bytes && same_piece(text[s], text[EDIT_CANDIDATE]))
            text[s] = (struct edit_piece){ 0 };
    for (enum edit_kind kind = EDIT_KIND_WRITTEN; kind <= EDIT_KIND_VALUE; kind++) {
        item = (struct edit_item){ .kind = kind };
        strcpy(item.name, name);
        memcpy(item.piece, kind == EDIT_KIND_VALUE ? value : text, sizeof item.piece);
        r->report(r->arg, &item);
    }
}

void edit_values(
    const struct edit_snapshot pins[4],
    char*                      passes,
    edit_report*               report,
    void*                      arg,
    struct edit_group*         group) {
    struct review r = {
        .pins = pins,
        .report = report,
        .arg = arg,
        .names = group->data,
        .names_max = EDIT_BYTES_MAX
    };
    for (uint32_t s = 0; s < 4; s++) {
        r.ck[s] = pins[s].ck;
        r.first[s] = pins[s].first_file;
        if (!check_constants(&r, s, passes))
            return;
    }
    for (uint32_t s = 0; s < 4; s++) {
        struct checker* ck = r.ck[s];
        for (uint32_t d = 1; d < ck->def_count; d++) {
            char name[DEF_STR_MAX];
            bool seen = !declared(&r, s, d) || ck->defs[d].kind != D_CONST;
            if (seen)
                continue;
            def_str(ck, d, name);
            for (uint32_t e = 0; e < s; e++) {
                uint32_t other = find(&r, e, name);
                seen |= other && r.ck[e]->defs[other].kind == D_CONST;
            }
            if (!seen)
                constant(&r, name);
        }
    }
}

/* ---- the review ---------------------------------------------------------- */

/* The candidate to judge is the person's, not the one planned here. */
static struct checker* unread(void* context, const struct edit_group* group) {
    (void)group;
    ((struct review*)context)->merged = true;
    return NULL;
}

bool edit_review(
    const struct edit_snapshot pins[3],
    struct checker*            candidate,
    const uint32_t*            candidate_first,
    const struct edit_pick*    picks,
    uint32_t                   count,
    edit_read*                 read,
    void*                      context,
    edit_report*               report,
    void*                      arg,
    struct edit_group*         group) {
    struct review r = { .pins = pins, .report = ignore, .read = read, .context = context };
    group->count = group->used = 0;
    if (!candidate && !read)
        return false;
    for (uint32_t s = 0; s < 3; s++) {
        r.ck[s] = pins[s].ck;
        r.first[s] = pins[s].first_file;
        if (!r.ck[s] || r.ck[s]->errors)
            return false;
    }

    /* Collect every conflict, with the bytes picked so far in its place. */
    uint32_t             asked = 0;
    struct edit_conflict c = { 0 };
    enum edit_result     status;
    for (;;) {
        status = edit_merge(
            &pins[EDIT_BASE],
            &pins[EDIT_OURS],
            &pins[EDIT_THEIRS],
            choices,
            asked,
            &c,
            candidate ? unread : proposed,
            &r,
            group);
        if (status != EDIT_CONFLICT || c.rebound)
            break;
        if (asked == EDIT_CONFLICTS_MAX || !conflict(&r, &c))
            return false;
        choices[asked++] = (struct edit_choice){ c, picked(picks, count) };
    }
    if (!r.merged || (!candidate && !r.ck[EDIT_CANDIDATE]))
        return false;
    if (candidate)
        r.ck[EDIT_CANDIDATE] = candidate;
    else {
        group->count = r.files;
        group->used = r.used;
    }
    r.first[EDIT_CANDIDATE] = *candidate_first;
    r.report = report;
    r.arg = arg;
    r.names = group->data + group->used;
    r.names_max = EDIT_BYTES_MAX - group->used;
    for (uint32_t i = 0; i < asked; i++)
        if (!conflict(&r, &choices[i].conflict))
            return false;
    return moves(&r) && changes(&r);
}
