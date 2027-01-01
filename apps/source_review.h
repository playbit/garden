/* Compare revisions of a selection by definition (cell/source.h, REVIEW).
 * Three pinned readings stay beside the graph's own, which reads the
 * candidate. Nothing is stored and no name is resolved outside the sets. */
struct review_slot {
    struct checker ck;
    _Alignas(16) char unit[];
};

/* A review runs in a cell of its own (review_main), whose memory all goes
 * back when it ends. These are its data stacks, backed where it writes. */
enum { REVIEW_GRAPH, REVIEW_WORK, REVIEW_ANSWER, REVIEW_STACKS };
const uint32_t cell_stack_count = REVIEW_STACKS;

/* The readings, the planned files and their frames. */
static struct {
    char*              slots;
    struct edit_group* group;
    uint8_t*           whole; /* the sets after the base's */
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

static void review_room(void) {
    size_t group = (sizeof(struct edit_group) + 15) & ~(size_t)15;
    char*  at = cell_stack_base(REVIEW_WORK);
    cell_assert(
        3 * review_slot_bytes() + group + 4 * (size_t)SOURCE_IMPORT_MAX + REVIEW_BOUND_MAX
        <= SYS_DATA_STACK_SIZE);
    review_work.slots = at;
    review_work.group = (void*)(at + 3 * review_slot_bytes());
    review_work.whole = (uint8_t*)review_work.group + group;
    review_work.frames = review_work.whole + 3 * (size_t)SOURCE_IMPORT_MAX;
}

/* ---- what the base has too ------------------------------------------------ */

/* A frame whose bytes are the base's, at the start of f. */
static bool review_shared(struct files f, struct source_file* h) {
    if (f.len < sizeof *h)
        return false;
    memcpy(h, f.at, sizeof *h);
    return h->len == SOURCE_ABSENT && h->path_len && h->path_len <= SOURCE_PATH_MAX
        && h->path_len <= f.len - sizeof *h && !memchr(f.at + sizeof *h, 0, h->path_len);
}

static uint32_t review_shared_bytes(const struct source_file* h) {
    return ((uint32_t)sizeof *h + h->path_len + 7) & ~7u;
}

/* The base's next frame if it has this path. Both sets are in path order,
 * which directory_read checks later, so what was passed is never needed. */
static bool review_base_frame(
    struct files* base, const uint8_t* path, uint32_t path_len, struct files* frame) {
    while (base->len) {
        struct files       f = *base;
        struct source_file h;
        char               name[SOURCE_PATH_MAX + 1];
        const char*        bytes;
        if (!next_file(&f, &h, name, &bytes))
            return false;
        uint32_t n = h.path_len < path_len ? h.path_len : path_len;
        int      r = memcmp(name, path, n);
        if (!r)
            r = (h.path_len > path_len) - (h.path_len < path_len);
        if (r > 0)
            return false;
        *frame = (struct files){ base->at, base->len - f.len };
        *base = f;
        if (!r)
            return true;
    }
    return false;
}

/* A set with the base's bytes put back, in memory of its own. The caller
 * checks the frames. SYS_E_INVALID when the base has no such file, and
 * SYS_E_FULL when the whole would exceed the import limit. */
static int64_t review_whole(struct files base, struct files* set, uint8_t* out) {
    uint32_t     used = 0;
    struct files f = *set;
    while (f.len) { /* Bound: each turn takes a frame */
        struct source_file h;
        struct files       frame = f;
        if (review_shared(f, &h)) {
            uint32_t size = review_shared_bytes(&h);
            if (size > f.len || !review_base_frame(&base, f.at + sizeof h, h.path_len, &frame))
                return SYS_E_INVALID;
            f.at += size;
            f.len -= size;
        } else {
            char        path[SOURCE_PATH_MAX + 1];
            const char* bytes;
            if (!next_file(&f, &h, path, &bytes))
                return SYS_E_INVALID;
            frame.len -= f.len;
        }
        if (frame.len > SOURCE_IMPORT_MAX - used)
            return SYS_E_FULL;
        memcpy(out + used, frame.at, frame.len);
        used += frame.len;
    }
    *set = (struct files){ out, used };
    return 0;
}

/* ---- readings ------------------------------------------------------------ */

/* A pin is read in the graph's place and keeps its own memory after. */
static int review_pin(struct graph* g, struct files f, uint32_t slot, struct edit_snapshot* pin) {
    struct review_slot* s = (void*)(review_work.slots + slot * review_slot_bytes());
    struct checker*     ck = g->ck;
    char*               unit = g->unit_mem;
    g->ck = &s->ck;
    g->unit_mem = s->unit;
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
    review_room();
    for (uint32_t i = 1; i < 4; i++) {
        int64_t status = review_whole(
            p.sets[0], &p.sets[i], review_work.whole + (i - 1) * (size_t)SOURCE_IMPORT_MAX);
        if (status == SYS_E_FULL)
            out_put(g->err, "source: a revision exceeds the import limit\n");
        if (status)
            return (int)status;
    }
    if (!graph_begin(g))
        return graph_end(g, 2);
    static const char* const sides[] = { "base", "target", "source", "candidate" };
    /* A side waits for what it names, also when another cannot be read.
     * The base is history, which nobody can repair, so without it the files
     * are compared whole. */
    static const uint8_t order[] = { EDIT_OURS, EDIT_THEIRS, EDIT_BASE };
    bool                 unlike = false;
    for (uint32_t n = 0; n < 3; n++) {
        uint32_t i = order[n];
        int      status = review_pin(g, p.sets[i], i, &pins[i]);
        if (!status)
            continue;
        out_printf(g->err, "source: the %s cannot be read by definition\n", sides[i]);
        if (i != EDIT_BASE && (status == 2 || dependency_missing))
            return graph_end(g, 2);
        unlike = true;
    }
    if (unlike)
        return graph_end(g, SOURCE_UNLIKE);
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

/* ---- the review's own cell ----------------------------------------------- */

#define REVIEW_ENTRY 1 /* cell_main's */
/* A plan is made again for each of up to 256 conflicts. */
#define REVIEW_SECONDS 600

struct review_ask {
    uint8_t  digest[32]; /* of the text, as the request names it */
    uint32_t text;
};
struct review_done {
    int64_t  status;
    uint32_t records; /* bytes of agent records in the answer's Memory */
};

/* The child holds the reply Channel, the text and the source objects that
 * the text's bindings reach, both read-only. */
static void review_main(void) {
    const struct sys_event* e = cell_event_wait();
    struct review_ask       ask;
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof ask || e->ncaps != 3)
        fail("a review with no request");
    memcpy(&ask, e->payload, sizeof ask);
    int64_t reply = (int64_t)e->caps[0];
    void*   text = cell_mem_map((int64_t)e->caps[1], NULL);
    void*   objects = cell_mem_map((int64_t)e->caps[2], NULL);
    cell_event_done();
    cell_ready();
    if (!text || !objects)
        fail("a review's request does not map");
    graph_attach(&graph, NULL, cell_stack_base(REVIEW_GRAPH), 0, &sink_out, &sink_err);
    graph.objects = objects;
    answers = cell_stack_base(REVIEW_ANSWER);
    answers_size = (uint32_t)SYS_DATA_STACK_SIZE;
    serving = 1;
    struct source_request q = { 0 };
    memcpy(q.base, ask.digest, sizeof q.base);
    struct review_done done = { .status = review(&graph, &q, (struct files){ text, ask.text }) };
    serving = 0;
    done.records = answered;
    int64_t mem = cell_mem_create((answered + SYS_PAGE_SIZE) & ~(uint64_t)(SYS_PAGE_SIZE - 1));
    void*   at = mem > 0 ? cell_mem_map(mem, NULL) : NULL;
    if (!at)
        fail("no room for a review's answer");
    memcpy(at, answers, answered);
    struct sys_attachment cap = { (uint64_t)mem, SYS_RIGHT_READ, SYS_CAP_MOVE };
    if (cell_msg_send_attached(reply, &done, sizeof done, &cap, 1, 0) < 0)
        fail("a review's answer");
}

/* The hashes of the objects a set's bindings reach, after the count at
 * hashes. The child reports what is wrong with a set. */
static uint32_t review_reach(
    struct graph* g, struct files f, uint8_t (*hashes)[SHA256_SIZE], uint32_t count) {
    char               path[SOURCE_PATH_MAX + 1];
    struct source_file h;
    const char*        bytes;
    closure.entries = NULL;
    closure.count = 0;
    while (f.len) {
        /* The base's own bindings reach what a set that shares them does. */
        if (review_shared(f, &h) && review_shared_bytes(&h) <= f.len) {
            f.at += review_shared_bytes(&h);
            f.len -= review_shared_bytes(&h);
            continue;
        }
        if (!next_file(&f, &h, path, &bytes))
            break;
        if (strcmp(path, "bindings"))
            continue;
        graph_model_clear(g->m);
        (void)bindings(g, bytes, h.len);
        break;
    }
    /* With the entry past the count, which a full closure stopped at. */
    for (uint32_t i = 0; closure.entries && i <= closure.count && i < SHARE_OBJECTS; i++)
        memcpy(hashes[count++], closure.entries[i].hash, SHA256_SIZE);
    return count;
}

static int review_hash_order(const void* a, const void* b) {
    return memcmp(a, b, SHA256_SIZE);
}

/* What the text's bindings reach, as a share_table: a Memory, or an error. */
static int64_t review_objects(struct graph* g, struct files f) {
    static uint8_t       hashes[4 * SHARE_OBJECTS][SHA256_SIZE];
    struct source_review h = { 0 };
    uint32_t             count = 0, kept = 0;
    uint64_t             size = 0;
    const uint8_t*       bytes;
    if (f.len >= sizeof h) {
        memcpy(&h, f.at, sizeof h);
        f.at += sizeof h;
        f.len -= sizeof h;
    }
    for (uint32_t i = 0; i < 4 && h.sets[i] <= f.len; i++) {
        count = review_reach(g, (struct files){ f.at, h.sets[i] }, hashes, count);
        f.at += h.sets[i];
        f.len -= h.sets[i];
    }
    qsort(hashes, count, sizeof hashes[0], review_hash_order);
    for (uint32_t i = 0; i < count; i++) {
        int n = kept && !memcmp(hashes[kept - 1], hashes[i], SHA256_SIZE)
                  ? 0
                  : share_lookup(g, hashes[i], &bytes);
        if (n <= 0)
            continue;
        memmove(hashes[kept++], hashes[i], SHA256_SIZE);
        size += (uint32_t)n;
    }
    struct share_table* t = NULL;
    uint64_t            at = sizeof *t + kept * sizeof t->entries[0];
    int64_t mem = cell_mem_create((at + size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
    t = mem > 0 ? cell_mem_map(mem, NULL) : NULL;
    if (!t) {
        cell_cap_drop(mem);
        return SYS_E_FULL;
    }
    t->count = kept;
    for (uint32_t i = 0; i < kept; i++) {
        uint32_t n = (uint32_t)share_lookup(g, hashes[i], &bytes);
        memcpy(t->entries[i].hash, hashes[i], SHA256_SIZE);
        t->entries[i].at = (uint32_t)at;
        t->entries[i].size = n;
        memcpy((uint8_t*)t + at, bytes, n);
        at += n;
    }
    return mem;
}

/* The child's answer, off the queue once the child has ended well: its
 * Memory, or 0. */
static int64_t review_reply(
    int64_t rx, int64_t child, uint64_t deadline, struct review_done* done) {
    while (build_now() < deadline) {
        uint32_t head = cell_event_head(), at = SYS_CQ_ENTRIES;
        bool     ended = false;
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint == (uint64_t)rx)
                at = i;
            if (e->endpoint == (uint64_t)child && e->kind == SYS_EVENT_ENDED) {
                struct sys_ended s;
                memcpy(&s, e->payload, sizeof s);
                if (s.code)
                    return 0;
                ended = true;
            }
        }
        if (ended && at < SYS_CQ_ENTRIES) {
            const struct sys_event* e = cell_event_peek(at);
            if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof *done || e->ncaps != 1)
                return 0;
            int64_t mem = (int64_t)e->caps[0];
            memcpy(done, e->payload, sizeof *done);
            cell_event_remove(at);
            return mem;
        }
        if (cell_wait_after(head, deadline) == SYS_E_FULL)
            return 0;
    }
    return 0;
}

/* The child's records as this request's answer, once they are all whole. */
static bool review_answer(const uint8_t* records, uint32_t size) {
    struct agent_header h;
    for (uint32_t send = 0; send < 2; send++) {
        for (uint32_t at = 0; at < size; at += (uint32_t)sizeof h + h.size) {
            if (size - at < sizeof h)
                return false;
            memcpy(&h, records + at, sizeof h);
            if (h.size > size - at - sizeof h
                || (h.type != AGENT_SOURCE_OUT && h.type != AGENT_SOURCE_ERR))
                return false;
            if (send)
                answer_bytes(h.type, (const char*)records + at + sizeof h, h.size);
        }
    }
    return true;
}

/* The text in a Memory of its own, which the child takes. */
static int64_t review_run(const uint8_t digest[32], int64_t text, struct files f) {
    struct out  quiet = { review_quiet, NULL };
    struct out* err = graph.err;
    graph.err = &quiet;
    int64_t objects = graph_begin(&graph) ? review_objects(&graph, f) : SYS_E_FULL;
    graph_end(&graph, 0);
    graph.err = err;
    int64_t tx = 0;
    int64_t rx = cell_channel_create(1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &tx);
    struct review_ask     ask = { .text = f.len };
    struct sys_attachment caps[3] = {
        { (uint64_t)tx, SYS_RIGHT_SEND, SYS_CAP_MOVE },
        { (uint64_t)text, SYS_RIGHT_READ, SYS_CAP_MOVE },
        { (uint64_t)objects, SYS_RIGHT_READ, SYS_CAP_MOVE },
    };
    memcpy(ask.digest, digest, sizeof ask.digest);
    int64_t child =
        objects > 0 && rx > 0
            ? cell_fork_attached(REVIEW_ENTRY, &ask, sizeof ask, caps, 3, NULL)
            : 0;
    if (child <= 0) {
        cell_cap_drop(text);
        cell_cap_drop(objects);
        cell_cap_drop(tx);
        cell_cap_drop(rx);
        out_put(&sink_err, "source: no room to compare revisions\n");
        return SYS_E_FULL;
    }
    cell_msg_recv(rx, 1);
    struct review_done done;
    int64_t            mem = review_reply(
        rx, child, build_now() + REVIEW_SECONDS * UINT64_C(1000000000), &done);
    cancel_reply(rx);
    cell_cap_drop(rx);
    cell_cap_drop(child);
    /* The child has ended or just been stopped. Remove its queued
     * lifecycle events without consuming other clients' deliveries. */
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES;) {
        const struct sys_event* e = cell_event_peek(i);
        if (!e)
            break;
        if (e->endpoint == (uint64_t)child)
            cell_event_remove(i);
        else
            i++;
    }
    struct sys_mem_info info;
    const uint8_t*      records = mem ? cell_mem_map(mem, &info) : NULL;
    if (!records || done.records > info.size || !review_answer(records, done.records)) {
        out_put(&sink_err, "source: the revisions could not be compared here\n");
        done.status = SYS_E_FULL;
    }
    if (mem)
        cell_cap_drop(mem);
    return done.status;
}

static int64_t review_files(const struct source_request* q) {
    if (!q->text)
        return SYS_E_INVALID;
    if (q->flags & SOURCE_CHUNK) {
        int64_t status = chunk_text(q, 4 * SOURCE_IMPORT_MAX);
        if (status)
            return status;
        struct files f = { incoming.data, incoming.used };
        int64_t      text = incoming.mem;
        memset(&incoming, 0, sizeof incoming);
        return review_run(q->base, text, f);
    }
    int64_t text = cell_mem_create((q->text + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
    void*   at = text > 0 ? cell_mem_map(text, NULL) : NULL;
    if (!at) {
        cell_cap_drop(text);
        out_put(&sink_err, "source: no room to compare revisions\n");
        return SYS_E_FULL;
    }
    memcpy(at, transfer, q->text);
    return review_run(q->base, text, (struct files){ at, q->text });
}
