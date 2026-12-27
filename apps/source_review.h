/* Compare revisions of a selection by definition (cell/source.h, REVIEW).
 * Three pinned readings stay beside the graph's own, which reads the
 * candidate. Nothing is stored and no name is resolved outside the sets. */
struct review_slot {
    struct checker ck;
    _Alignas(16) char unit[];
};

/* The readings, the planned files and their frames, made at the first
 * review and kept: a cell cannot use a window's addresses again. The
 * object is promised whole, and backed only where a review writes. */
static struct {
    char*              slots;
    struct edit_group* group;
    uint8_t*           frames;
} review_work;
static struct unit      review_units[3];
static struct directory review_dirs[3]; /* a unit looks its asset paths up here */

/* Both sides' bindings at most, before the planned files are measured. */
#define REVIEW_BOUND_MAX (3u + 2u * SHARE_OBJECTS * (DEF_STR_MAX + 66u))

/* What the candidate's reading needs beside the group edit_merge planned. */
struct review_plan {
    struct graph* g;
    struct files  sets[4];
    struct files  candidate;
    const char*   bound; /* merged bindings */
    uint32_t      bound_len;
    uint32_t      first_file;
};

static size_t review_slot_bytes(void) {
    return (sizeof(struct review_slot) + run_unit_bytes() + 15) & ~(size_t)15;
}

static bool review_room(void) {
    if (review_work.slots)
        return true;
    size_t  group = (sizeof(struct edit_group) + 15) & ~(size_t)15;
    size_t  size = 3 * review_slot_bytes() + group + SOURCE_IMPORT_MAX + REVIEW_BOUND_MAX;
    int64_t mem = cell_mem_create((size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
    char*   at = mem < 0 ? NULL : cell_mem_map(mem, NULL);
    if (!at) {
        if (mem > 0 && cell_cap_drop(mem))
            fail("drop the review's memory");
        out_put(&sink_err, "source: no room to compare revisions\n");
        return false;
    }
    review_work.slots = at;
    review_work.group = (void*)(at + 3 * review_slot_bytes());
    review_work.frames = (uint8_t*)review_work.group + group;
    return true;
}

/* ---- readings ------------------------------------------------------------ */

/* A pin is read in the graph's place and keeps its own memory after. */
static int review_pin(struct graph* g, struct files f, uint32_t slot, struct edit_snapshot* pin) {
    struct review_slot* s = (void*)(review_work.slots + slot * review_slot_bytes());
    struct checker*     ck = g->ck;
    char*               unit = g->unit_mem;
    void (*grow)(uintptr_t) = g->grow;
    g->ck = &s->ck;
    g->unit_mem = s->unit;
    g->grow = NULL;
    struct directory* d = &review_dirs[slot];
    int               status =
        !directory_read(g, f, d)
            ? 1
            : graph_directory(
                  g, directory_load, d, DIRECTORY_RESOLVED, &pin->first_file, &pin->first_ns);
    review_units[slot] = g->u;
    s->ck.u = &review_units[slot];
    pin->ck = &s->ck;
    sha256(f.at, f.len, pin->revision);
    g->ck = ck;
    g->unit_mem = unit;
    g->grow = grow;
    return status;
}

static int review_read(struct review_plan* p, enum directory_depth depth) {
    uint32_t names;
    if (!directory_read(p->g, p->candidate, &dir))
        return 1;
    return graph_directory(p->g, directory_load, &dir, depth, &p->first_file, &names);
}

/* ---- the planned candidate ----------------------------------------------- */

struct review_file {
    const char* path;
    const char* bytes;
    uint32_t    path_len, len;
};

static int review_order(const void* a, const void* b) {
    const struct review_file *x = a, *y = b;
    uint32_t                  n = x->path_len < y->path_len ? x->path_len : y->path_len;
    int                       r = memcmp(x->path, y->path, n);
    return r ? r : (x->path_len > y->path_len) - (x->path_len < y->path_len);
}

static bool review_text(const char* path) {
    size_t n = strlen(path);
    return !strcmp(path, "bindings") || (n > 2 && !strcmp(path + n - 2, ".g"));
}

/* The target's files with the planned ones in their place, every asset
 * path a side has, and the bindings, as one set of frames. */
static bool review_candidate(struct review_plan* p, const struct edit_group* group) {
    static struct review_file files[2 * FILES_MAX + 3 * BLOBS_MAX + 1];
    uint32_t                  count = 0;
    for (uint32_t s = 0; s < 3; s++) {
        struct files f = p->sets[s];
        while (f.len) {
            char               path[SOURCE_PATH_MAX + 1];
            struct source_file h;
            const char*        bytes;
            cell_assert(next_file(&f, &h, path, &bytes));
            bool code = review_text(path);
            bool replaced = !strcmp(path, "bindings") || (code && s != EDIT_OURS);
            for (uint32_t i = 0; i < group->count && !replaced; i++)
                replaced = !strcmp(group->files[i].path, path);
            for (uint32_t i = 0; i < count && !replaced && !code; i++)
                replaced = files[i].path_len == h.path_len
                        && !memcmp(files[i].path, path, h.path_len);
            if (!replaced)
                files[count++] =
                    (struct review_file){ bytes - h.path_len, bytes, h.path_len, h.len };
        }
    }
    for (uint32_t i = 0; i < group->count; i++) {
        const struct edit_file* e = &group->files[i];
        if (e->bytes)
            files[count++] =
                (struct review_file){ e->path, e->bytes, (uint32_t)strlen(e->path), e->len };
    }
    files[count++] = (struct review_file){ "bindings", p->bound, 8, p->bound_len };
    cell_assert(count <= sizeof files / sizeof files[0]);
    qsort(files, count, sizeof files[0], review_order);
    uint32_t used = 0;
    for (uint32_t i = 0; i < count; i++) {
        struct source_file h = { files[i].path_len, files[i].len };
        uint32_t           body = (h.path_len + h.len + 7) & ~7u;
        if (sizeof h + body > SOURCE_IMPORT_MAX - used) {
            out_put(p->g->err, "source: the planned files exceed the import limit\n");
            return false;
        }
        uint8_t* at = review_work.frames + used;
        memcpy(at, &h, sizeof h);
        memcpy(at + sizeof h, files[i].path, h.path_len);
        memcpy(at + sizeof h + h.path_len, files[i].bytes, h.len);
        memset(at + sizeof h + h.path_len + h.len, 0, body - h.path_len - h.len);
        used += (uint32_t)sizeof h + body;
    }
    p->candidate = (struct files){ review_work.frames, used };
    return true;
}

static struct checker* review_proposed(void* context, const struct edit_group* group) {
    struct review_plan* p = context;
    if (!review_candidate(p, group) || review_read(p, DIRECTORY_RESOLVED))
        return NULL;
    return p->g->ck;
}

_Static_assert(
    (int)EDIT_KIND_WRITTEN == SOURCE_REVIEW_WRITTEN && (int)EDIT_KIND_VALUE == SOURCE_REVIEW_VALUE,
    "Source sends these kinds as lang numbers them");

/* ---- items --------------------------------------------------------------- */

static void review_put(
    uint32_t                kind,
    const char*             name,
    const struct edit_piece piece[4],
    bool                    header,
    const uint8_t           key[32],
    const uint8_t           holds[32]) {
    struct source_review_item h = {
        .kind = kind, .header = header, .name = (uint32_t)strlen(name)
    };
    uint64_t size = sizeof h + h.name;
    for (uint32_t i = 0; i < 4; i++) {
        h.pieces[i] = piece[i].bytes ? piece[i].len : SOURCE_ABSENT;
        size += piece[i].len;
    }
    /* Four texts each within the import limit fit the field. */
    uint32_t padding = (uint32_t)(-size & 7);
    h.bytes = (uint32_t)(size + padding);
    if (key)
        memcpy(h.key, key, 32);
    if (holds)
        memcpy(h.holds, holds, 32);
    out_bytes(&sink_out, (const char*)&h, sizeof h);
    out_bytes(&sink_out, name, h.name);
    for (uint32_t i = 0; i < 4; i++)
        if (piece[i].len)
            out_bytes(&sink_out, piece[i].bytes, piece[i].len);
    out_bytes(&sink_out, "\0\0\0\0\0\0\0", padding);
}

static void review_emit(void* context, const struct edit_item* item) {
    (void)context;
    review_put(item->kind, item->name, item->piece, item->header, item->key, item->holds);
}

/* The next file Source reads in a set, or false at its end. */
static bool review_code(struct files* f, char path[SOURCE_PATH_MAX + 1], struct edit_piece* piece) {
    struct source_file h;
    const char*        bytes;
    while (f->len) {
        cell_assert(next_file(f, &h, path, &bytes));
        if (review_text(path)) {
            *piece = (struct edit_piece){ bytes, h.len };
            return true;
        }
    }
    return false;
}

/* The files that turn the target into the plan, in path order. */
static void review_changes(struct files target, struct files plan) {
    static char       paths[2][SOURCE_PATH_MAX + 1];
    struct edit_piece piece[2];
    bool              more[2] = {
        review_code(&target, paths[0], &piece[0]), review_code(&plan, paths[1], &piece[1])
    };
    while (more[0] || more[1]) { /* Bound: each turn leaves a file of one set */
        int order = !more[0] ? 1 : !more[1] ? -1 : strcmp(paths[0], paths[1]);
        if (order || piece[0].len != piece[1].len
            || memcmp(piece[0].bytes, piece[1].bytes, piece[0].len))
        {
            struct edit_piece none = { 0 };
            review_put(
                SOURCE_REVIEW_FILE,
                paths[order > 0],
                &(struct edit_piece[4]){ [EDIT_CANDIDATE] = order < 0 ? none : piece[1] }[0],
                false,
                NULL,
                NULL);
        }
        if (order <= 0)
            more[0] = review_code(&target, paths[0], &piece[0]);
        if (order >= 0)
            more[1] = review_code(&plan, paths[1], &piece[1]);
    }
}

/* ---- bindings ------------------------------------------------------------ */

struct review_line {
    const char* bytes; /* the whole line, its newline included, or NULL */
    uint32_t    name, len;
};

/* directory_read has checked every line. */
static bool review_next(const char** at, const char* end, struct review_line* line) {
    if (*at == end)
        return false;
    const char* stop = memchr(*at, '\n', (size_t)(end - *at));
    line->bytes = *at;
    line->len = (uint32_t)(stop + 1 - *at);
    line->name = line->len - 66;
    *at = stop + 1;
    return true;
}

struct review_text {
    const char* bytes;
    uint32_t    len;
};

static struct review_text review_bindings(struct files f) {
    while (f.len) {
        char               path[SOURCE_PATH_MAX + 1];
        struct source_file h;
        const char*        bytes;
        cell_assert(next_file(&f, &h, path, &bytes));
        if (!strcmp(path, "bindings"))
            return (struct review_text){ bytes + 3, h.len - 3 };
    }
    return (struct review_text){ 0 };
}

static struct review_line review_find(struct review_text t, const struct review_line* name) {
    const char*        at = t.bytes;
    struct review_line line;
    while (t.len && review_next(&at, t.bytes + t.len, &line))
        if (line.name == name->name && !memcmp(line.bytes, name->bytes, name->name))
            return line;
    return (struct review_line){ 0 };
}

static bool review_same(struct review_line a, struct review_line b) {
    return a.len == b.len && (!a.len || !memcmp(a.bytes, b.bytes, a.len));
}

/* One external name: which side stands, and an item when asked to report. */
static struct review_line review_line(
    const struct review_text  sets[4],
    const struct review_line* name,
    const uint8_t*            picks,
    uint32_t                  count,
    bool                      report) {
    static struct edit_item item;
    struct review_line      side[4];
    struct sha256           key;
    for (uint32_t i = 0; i < 4; i++)
        side[i] = review_find(sets[i], name);
    bool ours = !review_same(side[EDIT_BASE], side[EDIT_OURS]);
    bool theirs = !review_same(side[EDIT_BASE], side[EDIT_THEIRS]);
    bool both = review_same(side[EDIT_OURS], side[EDIT_THEIRS]);
    if (!ours && !theirs)
        return side[EDIT_OURS];
    item = (struct edit_item){
        .kind = both    ? EDIT_KIND_BOTH
              : !theirs ? EDIT_KIND_OURS
              : !ours   ? EDIT_KIND_THEIRS
                        : EDIT_KIND_CONFLICT,
    };
    memcpy(item.name, name->bytes, name->name);
    sha256_init(&key);
    sha256_update(&key, "binding", 8);
    sha256_update(&key, item.name, name->name + 1);
    for (uint32_t i = 0; i < 4; i++) {
        if (side[i].bytes)
            item.piece[i] = (struct edit_piece){ side[i].bytes + side[i].name + 1, 64 };
        static const char none[64];
        if (i < 3)
            sha256_update(&key, side[i].bytes ? item.piece[i].bytes : none, 64);
    }
    sha256_final(&key, item.key);
    sha256(item.piece[3].bytes, item.piece[3].len, item.holds);
    if (report)
        review_emit(NULL, &item);
    bool take = item.kind == EDIT_KIND_THEIRS;
    for (uint32_t i = 0; i < count && item.kind == EDIT_KIND_CONFLICT; i++)
        take |= !memcmp(picks + 32 * i, item.key, 32);
    return side[take ? EDIT_THEIRS : EDIT_OURS];
}

/* Every external name once, in the target's order and then the source's.
 * The merged lines go to out unless it is NULL. */
static uint32_t review_external(
    struct review_plan* p, const uint8_t* picks, uint32_t count, bool report, char* out) {
    static const uint32_t order[] = { EDIT_OURS, EDIT_THEIRS, EDIT_BASE };
    struct review_text    sets[4] = { 0 };
    uint32_t              used = 3;
    for (uint32_t i = 0; i < 4; i++)
        if (i < 3 || p->candidate.len)
            sets[i] = review_bindings(i < 3 ? p->sets[i] : p->candidate);
    if (out)
        memcpy(out, "G1\n", 3);
    for (uint32_t i = 0; i < 3; i++) {
        const char*        at = sets[order[i]].bytes;
        const char*        end = at + sets[order[i]].len;
        struct review_line line;
        while (at != end && review_next(&at, end, &line)) {
            if ((i > 0 && review_find(sets[EDIT_OURS], &line).bytes)
                || (i > 1 && review_find(sets[EDIT_THEIRS], &line).bytes))
                continue;
            struct review_line keep = review_line(sets, &line, picks, count, report);
            if (out && keep.bytes) {
                memcpy(out + used, keep.bytes, keep.len);
                used += keep.len;
            }
        }
    }
    return used;
}

static void review_quiet(void* arg, const char* bytes, uint32_t len) {
    (void)arg;
    (void)bytes;
    (void)len;
}

/* The candidate's programs that a window can run. The check that follows
 * reports what is wrong with a signature. */
static void review_programs(struct graph* g, uint32_t first) {
    static const struct edit_piece none[4];
    char                           name[DEF_STR_MAX];
    struct out*                    err = g->u.err;
    g->u.err = &(struct out){ review_quiet, NULL };
    for (uint32_t d = 1; d < g->ck->def_count; d++) {
        if (g->ck->defs[d].kind != D_FN || g->ck->defs[d].file < first || !argument_type(g, d, name)
            || strcmp(name, "std.start.Grants"))
            continue;
        def_str(g->ck, d, name);
        review_put(SOURCE_REVIEW_PROGRAM, name, none, false, NULL, NULL);
    }
    g->u.err = err;
}

/* ---- the operation ------------------------------------------------------- */

static int review(struct graph* g, const struct source_request* q, struct files f) {
    struct source_review h;
    struct review_plan   p = { .g = g };
    struct edit_snapshot pins[3];
    uint8_t              digest[32];
    sha256(f.at, f.len, digest);
    if (f.len < sizeof h || memcmp(digest, q->base, 32))
        return SYS_E_INVALID;
    memcpy(&h, f.at, sizeof h);
    f.at += sizeof h;
    f.len -= sizeof h;
    for (uint32_t i = 0; i < 4; i++) {
        if (h.sets[i] > f.len || (i < 3 && !h.sets[i]))
            return SYS_E_INVALID;
        p.sets[i] = (struct files){ f.at, h.sets[i] };
        f.at += h.sets[i];
        f.len -= h.sets[i];
    }
    if (h.picks > EDIT_CONFLICTS_MAX) {
        out_put(g->err, "source: more conflicts were picked than one review can take\n");
        return SYS_E_INVALID;
    }
    if (h.reserved || f.len != 32 * h.picks || (h.sets[SOURCE_REVIEW_CANDIDATE] && h.picks))
        return SYS_E_INVALID;
    if (!review_room())
        return SYS_E_FULL;
    if (!graph_begin(g))
        return graph_end(g, 2);
    static const char* const sides[] = { "base", "target", "source", "candidate" };
    for (uint32_t i = 0; i < 3; i++) {
        int status = review_pin(g, p.sets[i], i, &pins[i]);
        if (status) {
            out_printf(g->err, "source: the %s cannot be read by definition\n", sides[i]);
            return graph_end(g, status == 2 || dependency_missing ? 2 : SOURCE_UNLIKE);
        }
    }
    bool planned = !p.sets[SOURCE_REVIEW_CANDIDATE].len;
    p.candidate = p.sets[SOURCE_REVIEW_CANDIDATE];
    if (planned) {
        char* bound = (char*)review_work.frames + SOURCE_IMPORT_MAX;
        p.bound = bound;
        p.bound_len = review_external(&p, f.at, h.picks, false, bound);
    } else {
        int status = review_read(&p, DIRECTORY_RESOLVED);
        if (status) {
            out_printf(g->err, "source: the candidate cannot be read by definition\n");
            return graph_end(g, status == 2 || dependency_missing ? 2 : SOURCE_UNLIKE);
        }
    }
    if (!edit_review(
            pins,
            planned ? NULL : g->ck,
            &p.first_file,
            (const struct edit_pick*)(const void*)f.at,
            h.picks,
            planned ? review_proposed : NULL,
            &p,
            review_emit,
            NULL,
            review_work.group))
    {
        out_put(g->err, "source: these revisions cannot be merged by definition\n");
        return graph_end(g, dependency_missing ? 2 : SOURCE_UNLIKE);
    }
    (void)review_external(&p, NULL, 0, true, NULL);
    if (planned)
        review_changes(p.sets[EDIT_OURS], p.candidate);
    /* The items are out. The check may overwrite the candidate's reading. */
    if (review_read(&p, DIRECTORY_CHECKED))
        return graph_end(g, 1);
    review_programs(g, p.first_file);
    edit_values(
        (struct edit_snapshot[4]){
            pins[0], pins[1], pins[2], { .ck = g->ck, .first_file = p.first_file } },
        g->passes,
        review_emit,
        NULL,
        review_work.group);
    if (review_read(&p, DIRECTORY_UNRESOLVED)
        || run_tree(g->ck, g->passes, &(struct out){ review_quiet, NULL }))
        return graph_end(g, 1);
    return graph_end(g, 0);
}

static int64_t review_files(const struct source_request* q) {
    if (!q->text)
        return SYS_E_INVALID;
    if (!(q->flags & SOURCE_CHUNK))
        return review(&graph, q, (struct files){ (const uint8_t*)transfer, q->text });
    int64_t status = chunk_text(q, 4 * SOURCE_IMPORT_MAX);
    if (status)
        return status;
    status = review(&graph, q, (struct files){ incoming.data, incoming.used });
    drop_import();
    return status;
}
