/* Read each program named on the input from a private graph store, by the
 * whole tree and by its name, as apps/source.c does for a build, and compare
 * everything the build takes from the read. Changes nothing. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include "lang/graph_in.h"
#include "lang/share.h"

static struct graph g;
static struct kv    store;

struct text {
    char     s[1 << 16];
    uint32_t len;
};
static struct text said;
static void        say(void* arg, const char* b, uint32_t len) {
    struct text* t = arg;
    if (len > sizeof t->s - 1 - t->len)
        len = (uint32_t)sizeof t->s - 1 - t->len;
    memcpy(t->s + t->len, b, len);
    t->len += len;
    t->s[t->len] = 0;
}

struct result {
    int         status, stage;
    uint8_t     program[32], source[32], input[32], needs[32], writer, kind, bedrock[32];
    uint32_t    input_size, need_count, objects;
    double      read_ms, ms;
    struct text said;
    uint32_t    read_objects; uint64_t read_bytes;
    uint32_t    cost_objects, parses, tokens, nodes, defs, text, names;
    uint64_t    bytes, parsed;
};

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec * 1e3 + (double)t.tv_nsec / 1e6;
}

static struct share_inventory inv;

static int build_files(uint8_t* buffer, uint32_t room) {
    struct unit* u = &g.u;
    static uint32_t lengths[FILES_MAX];
    uint32_t size = 0;
    for (uint32_t i = 0; i < u->file_count; i++) {
        fmt_file(u, i, FMT_SHORT);
        if (u->out_overflow || u->out_len > room - size)
            return 2;
        memcpy(buffer + size, u->out, u->out_len);
        lengths[i] = u->out_len;
        size += lengths[i];
    }
    memcpy(u->src, buffer, size);
    u->src_len = u->quote_bytes = u->tok_count = 0;
    for (uint32_t i = 0; i < u->file_count; i++)
        if (!tree_lex(u, &u->files[i], lengths[i]))
            return 2;
    int r = parse(u) || check_begin(g.ck, u);
    graph_cost_parse(&g);
    return r;
}

static void interface(struct result* r) {
    struct checker* ck = g.ck;
    r->kind = 1;
    if (ck->storage_count == 1) {
        r->writer = ck->raw_store != 0;
        for (uint32_t i = 0; i < ck->prog_count; i++)
            if (ck->defs[ck->prog[i]].kind == D_PERSIST)
                r->writer = 1;
    }
    uint32_t declaration = ck->defs[ck->root].bedrock;
    if (declaration) {
        char digest[65] = { 0 };
        str_decode(ck, declaration, (uint8_t*)digest, 64);
        graph_unhex(digest, r->bedrock);
    }
}

static void needs_hash(struct result* r, const uint32_t* targets) {
    struct sha256 h;
    sha256_init(&h);
    for (uint32_t i = 0; i < r->need_count && i < 1024; i++) {
        uint8_t kind = g.ck->defs[targets[i]].binary;
        sha256_update(&h, &kind, 1);
        sha256_update(&h, g.ck->program_hash[targets[i]], 32);
    }
    sha256_final(&h, r->needs);
}

static int frozen(struct result* r) {
    struct sha256 h;
    if (share_source(&g, r->source, 1, &inv) != SHARE_OK)
        return 2;
    sha256_init(&h);
    sha256_update(&h, r->source, 32);
    r->input_size = 32;
    for (uint32_t i = 0; i < inv.count; i++) {
        const uint8_t* b;
        if (share_lookup(&g, inv.entries[i].hash, &b) != (int)inv.entries[i].size)
            return 2;
        sha256_update(&h, (const uint8_t*)&inv.entries[i].size, 4);
        sha256_update(&h, b, inv.entries[i].size);
        r->input_size += 4 + inv.entries[i].size;
    }
    sha256_final(&h, r->input);
    r->objects = inv.count;
    return 0;
}

static int steps(struct result* r, const uint8_t root[32], const char* name, int named) {
    r->stage = 1;
    double at = now();
#ifdef NAMED
    int status = named ? share_named(&g, root, &name, 1, &inv) : graph_tree_read(&g, root, 0);
#else
    int status = graph_tree_read(&g, root, 0);
    (void)named;
#endif
    r->read_ms = now() - at;
    r->read_objects = g.cost.objects;
    r->read_bytes = g.cost.bytes;
    if (status)
        return status;
    r->stage = 2;
    if (run_code_hash(g.ck, g.passes, name, r->program))
        return 2;
    r->stage = 3;
    status = graph_read_loaded(&g, 1);
    if (status)
        return status;
    r->stage = 4;
    const uint8_t* id = graph_model_source(&g, name);
    if (!id)
        return 2;
    memcpy(r->source, id, 32);
    static uint8_t* buffer;
    if (!buffer)
        buffer = malloc(SRC_MAX * 2);
    r->stage = 5;
    status = build_files(buffer, SRC_MAX * 2);
    if (status)
        return status;
    r->stage = 6;
    status = prepare_program(g.ck, g.passes, name);
    if (status)
        return status;
    struct checker* ck = g.ck;
    if (memcmp(ck->program_hash[ck->root], r->program, 32))
        return 9;
    interface(r);
    uint32_t targets[1024];
    r->need_count = program_requirements(ck, targets, 1024);
    needs_hash(r, targets);
    r->stage = 7;
    if (frozen(r))
        return 2;
    r->stage = 8;
    return 0;
}

static void run(struct result* r, const char* where, const char* name, int named) {
    memset(r, 0, sizeof *r);
    said.len = 0;
    said.s[0] = 0;
    double       at = now();
    struct where w;
    r->status = graph_begin(&g) && graph_where_get(&g, where, &w) ? steps(r, w.root, name, named) : 2;
    graph_end(&g, 0);
    r->ms = now() - at;
    r->said = said;
    r->cost_objects = g.cost.objects;
    r->parses = g.cost.parses;
    r->tokens = g.cost.tokens;
    r->nodes = g.cost.nodes;
    r->defs = g.cost.defs;
    r->text = g.cost.text;
    r->names = g.cost.names;
    r->bytes = g.cost.bytes;
    r->parsed = g.cost.parsed;
}

static void row(const char* name, const char* how, const struct result* r) {
    char p[65], s[65], in[65];
    graph_hex(r->program, p);
    graph_hex(r->source, s);
    graph_hex(r->input, in);
    printf(
        "%s %s status=%d stage=%d read_ms=%.1f ms=%.1f read_objects=%u read_bytes=%llu objects=%u bytes=%llu parses=%u parsed=%llu "
        "tokens=%u nodes=%u defs=%u names=%u text=%u input=%u needs=%u code=%.12s source=%.12s "
        "frozen=%.12s\n",
        name, how, r->status, r->stage, r->read_ms, r->ms, r->read_objects, (unsigned long long)r->read_bytes, r->cost_objects,
        (unsigned long long)r->bytes, r->parses, (unsigned long long)r->parsed, r->tokens, r->nodes,
        r->defs, r->names, r->text, r->input_size, r->need_count, p, s, in);
}

static int equal(const struct result* a, const struct result* b) {
    return a->status == b->status && (a->status || a->stage == b->stage) && !memcmp(a->program, b->program, 32)
        && !memcmp(a->source, b->source, 32) && !memcmp(a->input, b->input, 32)
        && !memcmp(a->needs, b->needs, 32) && a->need_count == b->need_count
        && a->writer == b->writer && !memcmp(a->bedrock, b->bedrock, 32)
        && !strcmp(a->said.s, b->said.s);
}

#ifndef CASES
/* The control for many programs: one read of the whole tree, each program
 * checked from a fresh name table, as tools/measure-preparation.c does. */
static struct result shared(struct graph* t, const char* name) {
    static struct result r;
    memset(&r, 0, sizeof r);
    said.len = 0;
    said.s[0] = 0;
    struct graph keep = g;
    g = *t;
    r.stage = 2;
    r.status = check_begin(g.ck, &g.u) || run_code_hash(g.ck, g.passes, name, r.program) ? 2 : 0;
    if (!r.status) {
        r.stage = 6;
        r.status = check_begin(g.ck, &g.u) ? 2 : prepare_program(g.ck, g.passes, name);
    }
    if (!r.status) {
        uint32_t targets[1024];
        r.need_count = program_requirements(g.ck, targets, 1024);
        needs_hash(&r, targets);
        interface(&r);
        const uint8_t* id = graph_model_source(&g, name);
        memcpy(r.source, id, 32);
        r.stage = 7;
        r.status = frozen(&r);
    }
    if (!r.status)
        r.stage = 8;
    r.said = said;
    *t = g;
    g = keep;
    return r;
}

int main(int argc, char** argv) {
    if (argc < 3)
        return 2;
    int    rows = argc > 3 && !strcmp(argv[3], "all");
    int    quick = argc > 3 && !strcmp(argv[3], "quick");
    FILE*  f = fopen(argv[1], "rb");
    size_t blocks = 256;
    void*  bytes = NULL;
    if (!f || posix_memalign(&bytes, 1 << 16, blocks * KV_BLOCK_SIZE))
        return 2;
    char*  work = malloc(graph_work_bytes());
    size_t n = fread(bytes, 1, blocks * KV_BLOCK_SIZE, f);
    if (!n || n % KV_BLOCK_SIZE || kv_open(&store, bytes, n / KV_BLOCK_SIZE, (uint32_t)blocks, 1, 0))
        return 2;
    struct out out = { say, &said };
    graph_attach(&g, &store, work, 1, &out, &out);
    if (graph_valid(&g))
        return 2;
    char                 name[DEF_STR_MAX];
    static struct result a, b;
    unsigned             same = 0, differ = 0;
    static struct graph tree;
    if (quick) {
        static struct kv second;
        void*  copy = NULL;
        struct where w;
        if (posix_memalign(&copy, 1 << 16, blocks * KV_BLOCK_SIZE))
            return 2;
        memcpy(copy, bytes, blocks * KV_BLOCK_SIZE);
        if (kv_open(&second, copy, n / KV_BLOCK_SIZE, (uint32_t)blocks, 1, 0))
            return 2;
        graph_attach(&tree, &second, malloc(graph_work_bytes()), 1, &out, &out);
        if (graph_valid(&tree) || !graph_begin(&tree) || !graph_where_get(&tree, argv[2], &w)
            || graph_tree_read(&tree, w.root, 0))
            return 2;
    }
    while (scanf("%255s", name) == 1) {
        if (quick)
            a = shared(&tree, name);
        else
            run(&a, argv[2], name, 0);
        run(&b, argv[2], name, 1);
        int eq = equal(&a, &b);
        eq ? same++ : differ++;
        if (rows || !eq) {
            row(name, "tree", &a);
            row(name, "named", &b);
        }
        if (!eq || (rows && a.said.len))
            printf("%s\n--tree: %s--named: %s", eq ? "same" : "DIFFER", a.said.s, b.said.s);
        fflush(stdout);
    }
    printf("same %u differ %u\n", same, differ);
    return differ != 0;
}
#endif
