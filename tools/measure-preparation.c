/* Disposable Mac measurement. Read a private lang graph store after commit.
 * Emit one C file per P. Never publish, install or run any candidate. */
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/graph_in.h"

static struct graph g;
static struct kv    store;
static char*        passes;
static char         previous[DEFS_MAX][65];
static uint32_t     known;

/* One GiB across all revisions, supplied as a remaining byte count. */
static size_t remaining;

static void copy_bytes(void* arg, const char* bytes, uint32_t len) {
    if (arg != stderr) {
        if (len > remaining)
            exit(2);
        remaining -= len;
    }
    if (fwrite(bytes, 1, len, arg) != len)
        exit(2);
}

static void measure(uint32_t d, const char* dir) {
    struct checker* ck = g.ck;
    char            name[DEF_STR_MAX], h[65], p[65], path[1024];
    uint8_t         digest[32];
    def_str(ck, d, name);
    const uint8_t* source = graph_model_source(&g, name);
    if (!source)
        exit(2);
    graph_hex(source, h);
    for (uint32_t i = 0; i < known; i++) {
        if (!strcmp(h, previous[i])) {
            printf("same %s %s\n", name, h);
            return;
        }
    }
    if (check_begin(ck, &g.u))
        exit(2);
    if (run_code_hash(ck, g.passes, name, digest)) {
        if (!ck->errors && !ck->defs[d].rooted)
            return; /* templates, including functions with a block parameter */
        printf("error %s %s\n", name, h);
        return;
    }
    uint32_t arg = program_arg(ck, d);
    if (arg == TY_ERR)
        return;
    graph_hex(digest, p);
    if ((size_t)snprintf(path, sizeof path, "%s/%s.c", dir, p) >= sizeof path)
        exit(2);
    FILE* f = fopen(path, "wx");
    if (!f && errno != EEXIST)
        exit(2);
    struct out out = { copy_bytes, f };
    int status = check_begin(ck, &g.u)
              || (f ? run_program(ck, passes, name, 1, &out) : prepare_program(ck, passes, name));
    if (f && fclose(f))
        exit(2);
    if (status) {
        if (f && remove(path))
            exit(2);
        printf("refused %s %s %s\n", name, h, p);
        return;
    }
    if (memcmp(ck->program_hash[ck->root], digest, 32))
        exit(2);
    printf("entry %s %s %s %d", name, h, p, arg != TY_UNIT);
    /* Same executable reach as apps/source.c. A C content edge needs no G job. */
    for (uint32_t i = 1; i < ck->def_count; i++) {
        if (ck->defs[i].named)
            printf(" %s", def_str(ck, i, name));
    }
    puts("");
}

int main(int argc, char** argv) {
    if (argc != 4)
        return 2;
    remaining = strtoul(argv[3], NULL, 10);
    if (remaining > (1u << 30))
        return 2;
    while (known < DEFS_MAX && scanf("%64s", previous[known]) == 1)
        known++;
    if (!feof(stdin))
        return 2;
    FILE*  f = fopen(argv[1], "rb");
    size_t limit = 128 * KV_BLOCK_SIZE;
    void*  bytes = malloc(limit);
    char*  work = malloc(graph_work_bytes());
    passes = malloc(run_pass_bytes(RUN_BUILD)); /* the graph's have no room for the emitter */
    if (!f || !bytes || !work || !passes)
        return 2;
    size_t n = fread(bytes, 1, limit, f);
    if (!n || !feof(f) || fclose(f) || n % KV_BLOCK_SIZE
        || kv_open(&store, bytes, n / KV_BLOCK_SIZE, 128, 1, 0))
        return 2;
    struct out err = { copy_bytes, stderr };
    graph_attach(&g, &store, work, 1, &err, &err);
    uint8_t root[32];
    if (graph_valid(&g) || graph_tree(&g, "main", root))
        return 2;
    struct checker* ck = g.ck;
    uint32_t        count = ck->def_count, functions = 0;
    for (uint32_t d = 1; d < count; d++) {
        if (ck->defs[d].kind != D_FN)
            continue;
        const struct node* fn = &g.u.nodes[ck->defs[d].node];
        functions += !!fn->c;
        /* As in run_find_program, check each candidate in isolation. */
        if (!fn->b && fn->c && (!fn->a || !g.u.nodes[fn->a].next))
            measure(d, argv[2]);
    }
    printf("functions %u\n", functions);
    return 0;
}
