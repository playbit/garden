/* Freeze the source closure of each root from one import of a tree.
 * Write a record per root to stdout in order: a u32 status, a u32 size and
 * that many bytes. Status 0 carries the 32-byte root and its source records,
 * as Source freezes them (apps/source_native.h). Status 1 is a diagnostic.
 * Exit 1 if the tree's source is refused and 2 on any other failure, with
 * the reason on stderr. */
#include "lang/graph_in.h"
#include "lang/share.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint8_t roots[DEFS_MAX][32];

/* The store's embedder (lib/kv.h). Its blocks are all allocated at the start. */
int64_t kv_host_grow(struct kv* s) {
    (void)s;
    return 0;
}

_Noreturn void kv_host_fail(const char* what) {
    fprintf(stderr, "freeze: %s\n", what);
    abort();
}

static int load(struct unit* u, void* dir) {
    return tree_load(u, dir, 0);
}

/* What the graph said about the current step. */
static struct {
    char     bytes[64 << 10];
    uint32_t len;
} said;

static void report(void* arg, const char* bytes, uint32_t len) {
    (void)arg;
    uint32_t room = (uint32_t)sizeof said.bytes - 1 - said.len;
    len = len < room ? len : room;
    memcpy(said.bytes + said.len, bytes, len);
    said.len += len;
    said.bytes[said.len] = 0;
}

static int failed(int status) {
    fputs(said.len ? said.bytes : "freeze: failed\n", stderr);
    return status;
}

/* The session's hashes, which the graph's commands print. */
static void discard(void* arg, const char* bytes, uint32_t len) {
    (void)arg, (void)bytes, (void)len;
}

static int record(uint32_t status, const uint8_t* root, uint32_t size) {
    uint32_t header[2] = { status, size + (root ? 32 : 0) };
    return fwrite(header, sizeof header, 1, stdout) == 1
        && (!root || fwrite(root, 32, 1, stdout) == 1);
}

static int refused(const char* name, const char* why) {
    uint32_t size = (uint32_t)(strlen(name) + strlen(why) + 3);
    return record(1, NULL, size) && printf("%s: %s", name, why) == (int)size - 1
        && putchar('\n') != EOF;
}

static int freeze(struct graph* g, const char* name, const uint8_t root[32]) {
    static struct share_inventory inv;
    said.len = 0;
    if (share_source(g, root, 1, &inv) != SHARE_OK) {
        if (said.len && said.bytes[said.len - 1] == '\n')
            said.bytes[--said.len] = 0;
        return refused(name, said.len ? said.bytes : "its source closure cannot be read");
    }
    uint32_t size = 0; /* read_closure keeps it below SHARE_BYTES */
    for (uint32_t i = 0; i < inv.count; i++)
        size += (uint32_t)sizeof(uint32_t) + inv.entries[i].size;
    if (!record(0, root, size))
        return 0;
    for (uint32_t i = 0; i < inv.count; i++) {
        const struct share_entry* e = &inv.entries[i];
        const uint8_t*            data;
        if (share_lookup(g, e->hash, &data) != (int)e->size
            || fwrite(&e->size, sizeof e->size, 1, stdout) != 1
            || fwrite(data, 1, e->size, stdout) != e->size)
            return 0;
    }
    return 1;
}

int main(int argc, char** argv) {
    if (argc < 3 || argc - 2 > (int)DEFS_MAX) {
        fputs("usage: freeze dir root...\n", stderr);
        return 2;
    }
    static struct kv    store;
    static struct graph g;
    struct out          out = { discard, NULL };
    struct out          err = { report, NULL };
    char*               work = malloc(graph_work_bytes());
    void*               blocks = calloc(64, KV_BLOCK_SIZE);
    if (!work || !blocks || kv_open(&store, blocks, 1, 64, 1, 0))
        return failed(2);
    graph_attach(&g, &store, work, 1, &out, &err);
    uint8_t tree[32];
    if (graph_make(&g, (uint8_t[32]){ 1 }, 1) || graph_open(&g, "main", "work"))
        return failed(2);
    int status = graph_import(&g, "work", NULL, load, argv[1]);
    if (status || (status = graph_tree(&g, "work", tree)) != 0)
        return failed(status == 1 ? 1 : 2);
    /* Reading a closure reuses the model. Find every root in it first. */
    for (int i = 2; i < argc; i++) {
        const uint8_t* hash = graph_model_source(&g, argv[i]);
        if (hash)
            memcpy(roots[i - 2], hash, 32);
    }
    if (!graph_begin(&g))
        return failed(2);
    static const uint8_t none[32];
    int                  ok = 1;
    for (int i = 2; ok && i < argc; i++)
        ok = memcmp(roots[i - 2], none, 32)
               ? freeze(&g, argv[i], roots[i - 2])
               : refused(argv[i], "no such definition");
    status = graph_end(&g, 0);
    free(blocks);
    free(work);
    return !ok || status || fclose(stdout) ? failed(2) : 0;
}
