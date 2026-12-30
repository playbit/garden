/* Freeze the existing Source pack records in one graph read transaction.
 * Write the checked manifest, bindings, pinned source identity and complete PACK payload.
 */
#include "lang/graph_in.h"
#include "lang/share.h"
#include "lang/hash.h"
#include "lib/schema.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int load(struct unit* u, void* dir) {
    return tree_load(u, dir, 0);
}

static void report(void* arg, const char* bytes, uint32_t len) {
    if (arg)
        fwrite(bytes, 1, len, arg);
}

/* Compare the resolver's own bindings by member and byte offset. File
 * order, token numbers and declaration indices differ between builds. */
static int bindings(struct graph* g) {
    if (graph_read_loaded(g, 1))
        return 0;
    const struct unit* u = &g->u;
    for (uint32_t i = 1; i < g->m->ns_count; i++) {
        const struct graph_ns* ns = &g->m->ns[i];
        if (!ns->first)
            continue;
        const struct file* file = &u->files[ns->file - 1];
        char               prefix[DEF_STR_MAX];
        ns_str(u, file->ns, prefix, sizeof prefix);
        uint32_t start = file->src_off, tok = file->tok_first;
        for (uint32_t j = ns->first; j; j = g->m->e[j].next) {
            const struct graph_entry* member = &g->m->e[j];
            for (; u->toks[tok].kind != T_EOF && u->toks[tok].off < start + member->len; tok++) {
                uint32_t d = u->tok_def[tok], local = u->tok_local[tok];
                if (!local && (!d || d == UINT32_MAX))
                    continue;
                char target[DEF_STR_MAX];
                if (local)
                    snprintf(target, sizeof target, "#%u", local);
                else
                    def_str(g->ck, d, target);
                if (printf(
                        "%s%s%.*s %u %s\n",
                        prefix,
                        *prefix ? "." : "",
                        (int)member->name_len,
                        g->m->text + member->name,
                        u->toks[tok].off - start,
                        target)
                    < 0)
                    return 0;
            }
            start += member->len + 1;
        }
    }
    return putchar(0) != EOF;
}

/* Record membership by name before graph_read_loaded replaces the
 * executable check with the source walk. Omit synthesized instances. */
static int manifest(struct checker* ck) {
    uint8_t  ids[BLOBS_MAX][32];
    uint32_t count = blob_slots(ck, ids);
    if (count > BLOBS_MAX || fwrite(&count, sizeof count, 1, stdout) != 1
        || fwrite(ids, 32, count, stdout) != count)
        return 0;
    for (uint32_t i = 1; i < ck->def_count; i++) {
        const struct def* d = &ck->defs[i];
        if (d->kind == D_VARIANT || def_inst_of(ck, i))
            continue;
        unsigned roles = d->in_prog | d->named << 1 | d->binary << 2;
        if (!roles)
            continue;
        char name[DEF_STR_MAX];
        if (printf("%s %u", def_str(ck, i, name), roles) < 0)
            return 0;
        /* Named-only targets in uncalled generic bodies have no
         * signature in this executable. Compare exactly what was checked. */
        if (d->kind == D_FN && d->type) {
            char sig[TYPE_STR_MAX];
            ck->var_def = i;
            printf(" signature=%s", type_str(ck, d->type, sig));
            ck->var_def = 0;
        }
        if (d->kind == D_PERSIST) {
            uint8_t  schema[SCHEMA_BYTES_MAX], digest[32];
            uint32_t len = shape_write(ck, d->type, schema);
            if (!len)
                return 0;
            sha256(schema, len, digest);
            printf(" schema=");
            for (unsigned j = 0; j < 32; j++)
                printf("%02x", digest[j]);
        }
        if (d->binary) {
            putchar(' ');
            for (unsigned j = 0; j < 32; j++)
                printf("%02x", ck->program_hash[i][j]);
        }
        putchar('\n');
    }
    return putchar(0) != EOF && !ferror(stdout);
}

/* Instance numbers and discovery order are local to the checker. */
static void instances(struct checker* ck, const struct hasher* h) {
    for (uint32_t i = 1; i < ck->gnode_count; i++) {
        const struct gnode* node = &ck->gnodes[i];
        if (node->kind != G_FN)
            continue;
        char name[DEF_STR_MAX];
        fputs(def_str(ck, node->def, name), stdout);
        for (uint32_t j = 0; j < ck->defs[node->def].nvars; j++) {
            char text[TYPE_STR_MAX];
            printf("\t%s", type_str(ck, node->bindings[j], text));
        }
        if (h) {
            const struct hnode* n = &h->nodes[DEFS_MAX + i];
            putchar('\t');
            for (unsigned j = 0; j < SHA256_SIZE; j++)
                printf("%02x", n->unit ? n->hash[j] : 0);
        }
        putchar('\n');
    }
    putchar(0);
}

enum mode { PACK, INSTANCES, HASHES, REQUIREMENTS, SOURCE, STANDALONE };

/* A standalone unit runs every initializer, including those with no
 * ordinary path from main. Capture the additional roots in file order
 * before reading the corresponding closures. The receiver
 * deduplicates shared records. No checked manifest accompanies the pack. */
static int source(struct graph* g, const uint8_t root[32], int standalone) {
    static uint8_t roots[DEFS_MAX][32];
    uint32_t       count = 1;
    memcpy(roots[0], root, 32);
    if (standalone) {
        for (uint32_t i = 1; i < g->ck->def_count; i++) {
            const struct def* d = &g->ck->defs[i];
            if (d->kind == D_GLOBAL && g->u.nodes[d->node].b)
                memcpy(roots[count++], graph_source_id(g, i), 32);
        }
    }
    if (fwrite(&count, sizeof count, 1, stdout) != 1 || fwrite(roots, 32, count, stdout) != count)
        return 1;
    if (!graph_begin(g))
        return 1;
    for (uint32_t i = 0; i < count; i++) {
        struct share_inventory inv;
        if (share_source(g, roots[i], 1, &inv) != SHARE_OK)
            return graph_end(g, 1);
        for (uint32_t j = 0; j < inv.count; j++) {
            const struct share_entry* e = &inv.entries[j];
            const uint8_t*            data;
            if (share_lookup(g, e->hash, &data) != (int)e->size
                || fwrite(&e->size, sizeof e->size, 1, stdout) != 1
                || fwrite(data, 1, e->size, stdout) != e->size)
                return graph_end(g, 1);
        }
    }
    return graph_end(g, 0);
}

/* The source identity of every definition of the tree, used or not. */
static int identities(const struct graph* g) {
    for (uint32_t i = 1; i < g->m->ns_count; i++) {
        char prefix[DEF_STR_MAX];
        if (!g->m->ns[i].first)
            continue;
        ns_str(&g->u, g->u.files[g->m->ns[i].file - 1].ns, prefix, sizeof prefix);
        for (uint32_t j = g->m->ns[i].first; j; j = g->m->e[j].next) {
            const struct graph_entry* e = &g->m->e[j];
            if (!e->name_len)
                continue; /* a free comment */
            for (unsigned k = 0; k < 32; k++)
                printf("%02x", e->source[k]);
            printf(
                " %s%s%.*s\n", prefix, *prefix ? "." : "", (int)e->name_len, g->m->text + e->name);
        }
    }
    return ferror(stdout) != 0;
}

static int pack(struct graph* g, const char* name, enum mode mode) {
    uint8_t root[32];
    if (graph_tree(g, "work", root))
        return 1;
    if (!strcmp(name, "--identities"))
        return identities(g);
    const uint8_t* hash = graph_model_source(g, name);
    if (!hash)
        return 1;
    memcpy(root, hash, sizeof root);
    if (mode == SOURCE || mode == STANDALONE)
        return source(g, root, mode == STANDALONE);
    char                   entry[DEF_STR_MAX];
    struct share_inventory inv;
    if (!graph_begin(g) || share_walk(g, root, &inv, entry) != SHARE_OK || strcmp(entry, name))
        return graph_end(g, 1);
    if (mode == REQUIREMENTS) {
        struct checker* ck = g->ck;
        _Static_assert(sizeof(struct hasher) >= DEFS_MAX * sizeof(uint32_t), "reuse the hasher");
        uint32_t* targets = (void*)g->passes;
        uint32_t  count = program_requirements(ck, targets, DEFS_MAX);
        if (count > DEFS_MAX || fwrite(&count, sizeof count, 1, stdout) != 1
            || fwrite(ck->program_hash[ck->root], 1, 32, stdout) != 32)
            return graph_end(g, 1);
        for (uint32_t i = 0; i < count; i++) {
            char     full[DEF_STR_MAX];
            uint32_t d = targets[i];
            putchar(ck->defs[d].binary ? 'B' : 'P');
            if (fwrite(ck->program_hash[d], 1, 32, stdout) != 32 || puts(def_str(ck, d, full)) < 0)
                return graph_end(g, 1);
        }
    } else if (mode == INSTANCES || mode == HASHES) {
        int hashes = mode == HASHES;
        /* With named children the executable check has already dropped
         * their instances. Use the saved program hashes instead. */
        if (hashes && g->ck->executable)
            return graph_end(g, 1);
        struct hasher* h = (void*)g->passes;
        uint8_t        code[SHA256_SIZE];
        if (hashes
            && (hash_code(h, g->ck, g->ck->root, code) != HASH_OK
                || memcmp(code, g->ck->program_hash[g->ck->root], sizeof code)))
            return graph_end(g, 1);
        instances(g->ck, hashes ? h : NULL);
        if (hashes && fwrite(code, 1, sizeof code, stdout) != sizeof code)
            return graph_end(g, 1);
    }
    uint8_t  boot[32];
    uint32_t type = type_plain(g->ck, program_arg(g->ck, g->ck->root));
    if (hash_boot_type((void*)g->passes, g->ck, type, boot) != HASH_OK
        || fwrite(boot, 1, sizeof boot, stdout) != sizeof boot)
        return graph_end(g, 1);
    if (!manifest(g->ck) || !bindings(g) || fwrite(root, 1, sizeof root, stdout) != sizeof root)
        return graph_end(g, 1);
    for (uint32_t i = 0; i < inv.count; i++) {
        const struct share_entry* e = &inv.entries[i];
        const uint8_t*            data;
        if (share_lookup(g, e->hash, &data) != (int)e->size
            || fwrite(&e->size, sizeof e->size, 1, stdout) != 1
            || fwrite(data, 1, e->size, stdout) != e->size)
            return graph_end(g, 1);
    }
    return graph_end(g, 0);
}

int main(int argc, char** argv) {
    enum mode mode = PACK;
    if (argc == 4 && !strcmp(argv[3], "--hashes"))
        mode = HASHES;
    else if (argc == 4 && !strcmp(argv[3], "--instances"))
        mode = INSTANCES;
    else if (argc == 4 && !strcmp(argv[3], "--requirements"))
        mode = REQUIREMENTS;
    else if (argc == 4 && !strcmp(argv[3], "--source"))
        mode = SOURCE;
    else if (argc == 4 && !strcmp(argv[3], "--standalone"))
        mode = STANDALONE;
    else if (argc != 3)
        return 2;
    static struct kv    store;
    static struct graph g;
    struct out          out = { report, NULL }, err = { report, stderr };
    char*               work = malloc(graph_work_bytes());
    void*               blocks = calloc(64, KV_BLOCK_SIZE);
    if (!work || !blocks || kv_open(&store, blocks, 1, 64, 1, 0))
        return 2;
    graph_attach(&g, &store, work, 1, &out, &err);
    int status = graph_make(&g, (uint8_t[32]){ 1 }, 1) || graph_open(&g, "main", "work")
              || graph_import(&g, "work", NULL, load, argv[1]) || pack(&g, argv[2], mode);
    free(blocks);
    free(work);
    return status || fclose(stdout);
}
