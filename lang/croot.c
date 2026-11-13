/* lang/croot.c: the persistent roots as C (docs/lang.md 3, "Persistent
 * roots"; docs/lang_plan.md A8a). A root of a fixed-size type is an entry of
 * the instance's table, which is root 0 of the cell's default store as a
 * tree (docs/kv.md 5, docs/kvt.md): the tree is what the replicator carries
 * to another Garden and merges entry by entry, the last writer's winning
 * (docs/kvr.md). The entry's key is the root's name relative to the
 * program's namespace (lang/names.c root_key), its value the header of
 * docs/store.md, "A persistent root's entry", and the root's bytes. The
 * root itself is static data, gv_<name>, which the program reads and
 * writes as it does a global.
 *
 *  - Before the globals' initializers and main, in the program's own cell,
 *    every root's entry is read (g_roots_load). No entry is the root's
 *    zero value, which the static data holds already; an entry is checked,
 *    its version, its schema hash, its size, then its bytes by the g_check
 *    of the root's type (lang/cmsg.c), as decode checks a message, and
 *    copied in. Anything else ends the cell with a line naming the root:
 *    bytes written as another type are never read as this one.
 *  - commit a b: one write transaction of the tree, every root named put
 *    whole with the transaction's clock, then COMMIT of the store's space
 *    with SYNC, so that the statement ends with the roots on the drive.
 *    What was not committed is gone at the next start. Decision: every
 *    root's bytes are checked first by the g_check its read runs, and a
 *    root that would not read back ends the cell before the writer is
 *    opened: a link the program left on what is no value now, an element
 *    past a bound's length, would otherwise end every later start of the
 *    program.
 *  - Refused, each naming the step that brings it: a root whose type is not fixed-size
 *    (A8b); a spawn whose function reaches a root, and in a program that
 *    spawns, a global whose initializer reaches one, since every cell runs
 *    the initializers and a spawned cell shares its spawner's store today,
 *    which one cell writes (A8g).
 *
 * The schema hash is the code hash of the root's type (docs/source.md 3;
 * lang/hash.c hash_type), computed here and emitted as 32 bytes. Decisions
 * where the plan leaves a choice open are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"

static const struct node* at(const struct emitter* em, uint32_t n) {
    return &em->ck->u->nodes[n];
}

/* ---- what reaches a root ------------------------------------------------------ */

/* The first persistent root the graph node g reaches through its calls, go
 * starts and the blocks it runs, or 0: a walk with an explicit stack, each
 * node's answer kept, since the call graph has no cycle (E017). A spawn adds
 * no edge, and is judged where it is emitted. */
static uint32_t root_reach(struct emitter* em, uint32_t g) {
    struct checker* ck = em->ck;
    uint32_t        top = 0;
    if (em->reach_state[g] == 2) {
        return em->reach[g];
    }
    em->reach_state[g] = 1;
    em->reach_edge[g] = ck->gnodes[g].edges;
    em->reach_stack[top++] = g;
    while (top > 0) { /* Bound: each node is pushed once, each edge followed once */
        uint32_t n = em->reach_stack[top - 1];
        uint32_t e = em->reach_edge[n];
        if (e != 0 && em->reach[n] == 0 && ck->gnodes[n].root == 0) {
            uint32_t to = ck->edges[e].to;
            em->reach_edge[n] = ck->edges[e].next;
            if (em->reach_state[to] == 2) {
                em->reach[n] = em->reach[to];
            } else if (em->reach_state[to] == 0) {
                em->reach_state[to] = 1;
                em->reach_edge[to] = ck->gnodes[to].edges;
                em->reach_stack[top++] = to;
            }
            continue;
        }
        if (em->reach[n] == 0) {
            em->reach[n] = ck->gnodes[n].root;
        }
        em->reach_state[n] = 2;
        top--;
        if (top > 0 && em->reach[em->reach_stack[top - 1]] == 0) {
            em->reach[em->reach_stack[top - 1]] = em->reach[n];
        }
    }
    return em->reach[g];
}

int roots_spawn_refused(struct emitter* em, uint32_t g) {
    uint32_t r = root_reach(em, g);
    char     f[DEF_STR_MAX];
    char     name[DEF_STR_MAX];
    if (r == 0) {
        return 0;
    }
    refuse(
        em,
        E_PERSISTENT,
        "Persistent",
        "spawn %s reaches persist %s, which a spawned cell's own table will hold (A8g)",
        def_str(em->ck, em->ck->gnodes[g].def, f),
        def_str(em->ck, r, name));
    return 1;
}

/* In a program that spawns: every cell runs the globals' initializers
 * (lang/emit.c emit_main), so one that reaches a root would read a table a
 * spawned cell does not have yet. The calls an initializer makes are
 * recorded on the instance called (lang/call.c), since no edge holds them. */
void roots_spawn_globals(struct emitter* em) {
    struct checker* ck = em->ck;
    char            g[DEF_STR_MAX];
    char            name[DEF_STR_MAX];
    if (!em->spawns) {
        return;
    }
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (ck->defs[d].kind == D_GLOBAL && ck->defs[d].root != 0) {
            ck->def = d;
            ck->stmt = 0;
            refuse(
                em,
                E_PERSISTENT,
                "Persistent",
                "global %s reads persist %s in every cell, a spawned one too (A8g)",
                def_str(ck, d, g),
                def_str(ck, ck->defs[d].root, name));
        }
    }
    for (uint32_t n = 1; n < ck->gnode_count; n++) {
        uint32_t d = ck->gnodes[n].init;
        uint32_t r = d != 0 ? root_reach(em, n) : 0;
        if (r != 0) {
            ck->def = d;
            ck->stmt = 0;
            refuse(
                em,
                E_PERSISTENT,
                "Persistent",
                "global %s reads persist %s in every cell, a spawned one too (A8g)",
                def_str(ck, d, g),
                def_str(ck, r, name));
        }
    }
    ck->def = 0;
}

/* ---- the runtime ---------------------------------------------------------------- */

/* The table, an entry's header and the four functions every root and commit
 * uses, into the declarations once, after the roots' static data. Decision:
 * the header is filled at each commit and checked at each read, so that the
 * value written is the root's bytes as they are, nothing staged beside
 * them. */
static void emit_roots_runtime(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "\n"
        "/* The instance's table: root 0 of the default store as a tree (lang/croot.c,\n"
        " * docs/kvt.md), and an entry's header (docs/store.md, \"A persistent root's\n"
        " * entry\"): the version, three zero bytes, the value's size, the schema hash. */\n"
        "#define G_ROOT_HEAD    40\n"
        "#define G_ROOT_VERSION 1\n"
        "static struct kvt g_table;\n"
        "static uint8_t    g_root_entry[G_ROOT_HEAD + sizeof(union g_roots)] "
        "__attribute__((aligned(8)));\n"
        "\n"
        "__attribute__((noreturn)) static void g_root_fail(\n"
        "    const char* key, uint32_t len, const char* why, int64_t n) {\n"
        "    g_write(\"persist \", 8);\n"
        "    g_write(key, len);\n"
        "    g_write(\": \", 2);\n"
        "    g_write(why, n);\n"
        "    __asm__ volatile(\"brk #0\");\n"
        "    __builtin_unreachable();\n"
        "}\n"
        "#define G_ROOT_FAIL(key, len, why) g_root_fail(key, len, why \"\\n\", sizeof why)\n"
        "\n"
        "/* One root's entry into place: none is the root's zero value, which place\n"
        " * holds already; one must be of this version, type and size, and its bytes\n"
        " * a value of the type. */\n"
        "static void g_root_read(\n"
        "    int64_t        r,\n"
        "    const char*    key,\n"
        "    uint32_t       len,\n"
        "    void*          place,\n"
        "    uint32_t       size,\n"
        "    const uint8_t* type,\n"
        "    int (*check)(const uint8_t*, int64_t)) {\n"
        "    struct kvt_entry e;\n"
        "    int64_t          got = kvt_get(&g_table, r, (const uint8_t*)key, len, &e);\n"
        "    if (got == KV_E_NOTFOUND) {\n"
        "        return;\n"
        "    }\n"
        "    if (got < 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry cannot be read\");\n"
        "    }\n"
        "    if (e.value_len < G_ROOT_HEAD || e.value[0] != G_ROOT_VERSION || e.value[1] != 0\n"
        "        || e.value[2] != 0 || e.value[3] != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry is of a version this program does not read\");\n"
        "    }\n"
        "    if (memcmp(e.value + 8, type, 32) != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry holds another type\");\n"
        "    }\n"
        "    uint32_t stored;\n"
        "    memcpy(&stored, e.value + 4, 4);\n"
        "    if (stored != size || e.value_len != G_ROOT_HEAD + size) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry holds another size\");\n"
        "    }\n"
        "    if (!check(e.value + G_ROOT_HEAD, size)) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry is not a value of its type\");\n"
        "    }\n"
        "    memcpy(place, e.value + G_ROOT_HEAD, size);\n"
        "}\n"
        "\n"
        "/* commit: the tree's writer, with the clock advanced from the wall clock\n"
        " * (docs/kvt.md 2); root 0 made a tree first when it is an empty root, which\n"
        " * the writer says now, not what the read before main found. */\n"
        "static __attribute__((unused)) int64_t g_commit_begin(void) {\n"
        "    int64_t w = kvt_begin_write(&g_table, 0, kvt_now_ms(cell_time()));\n"
        "    if (w == KV_E_INVALID) {\n"
        "        uint8_t  key[SHA256_SIZE];\n"
        "        uint64_t replica;\n"
        "        cell_store_tree_key(key, &replica);\n"
        "        if (kvt_init(&g_table, 0, key, replica, KVT_BRANCH_FACTOR) != 0) {\n"
        "            G_FAIL(\"commit: root 0 of the store is no tree and cannot become one\\n\");\n"
        "        }\n"
        "        w = kvt_begin_write(&g_table, 0, kvt_now_ms(cell_time()));\n"
        "    }\n"
        "    if (w == KVT_E_CLOCK) {\n"
        "        G_FAIL(\"commit: the table's clock has no successor this millisecond\\n\");\n"
        "    }\n"
        "    if (w == KV_E_BUSY) {\n"
        "        G_FAIL(\"commit: the table's writer is open\\n\");\n"
        "    }\n"
        "    if (w == KV_E_READONLY) {\n"
        "        G_FAIL(\"commit: the store is mapped without WRITE\\n\");\n"
        "    }\n"
        "    if (w != KV_WRITER) {\n"
        "        G_FAIL(\"commit: the table's tree cannot be read\\n\");\n"
        "    }\n"
        "    return w;\n"
        "}\n"
        "\n"
        "/* A root about to be committed: a value its read takes back, else the\n"
        " * cell ends before the commit's writer is opened. */\n"
        "static __attribute__((unused)) void g_commit_check(\n"
        "    const char* key, uint32_t len, const void* place, uint32_t size,\n"
        "    int (*check)(const uint8_t*, int64_t)) {\n"
        "    if (!check((const uint8_t*)place, size)) {\n"
        "        G_ROOT_FAIL(key, len, \"a link in it lands on no value of its type: nothing "
        "committed\");\n"
        "    }\n"
        "}\n"
        "\n"
        "static __attribute__((unused)) void g_commit_put(\n"
        "    int64_t w, const char* key, uint32_t len, const void* place, uint32_t size,\n"
        "    const uint8_t* type) {\n"
        "    memset(g_root_entry, 0, G_ROOT_HEAD);\n"
        "    g_root_entry[0] = G_ROOT_VERSION;\n"
        "    memcpy(g_root_entry + 4, &size, 4);\n"
        "    memcpy(g_root_entry + 8, type, 32);\n"
        "    memcpy(g_root_entry + G_ROOT_HEAD, place, size);\n"
        "    int64_t e = kvt_put(&g_table, w, (const uint8_t*)key, len, g_root_entry,\n"
        "        G_ROOT_HEAD + size);\n"
        "    if (e == KV_E_FULL) {\n"
        "        G_ROOT_FAIL(key, len, \"the store has no room for its commit\");\n"
        "    }\n"
        "    if (e != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"the table refused its commit\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The transaction, then the store's space committed alone, on the drive\n"
        " * before this returns. */\n"
        "static __attribute__((unused)) void g_commit_end(int64_t w) {\n"
        "    if (kvt_commit(&g_table, w) <= 0) {\n"
        "        G_FAIL(\"commit: the table refused the transaction\\n\");\n"
        "    }\n"
        "    int64_t h = cell_store_handle();\n"
        "    if (cell_commit(&h, 1, SYS_COMMIT_SYNC) <= 0) {\n"
        "        G_FAIL(\"commit: sv refused the store's commit\\n\");\n"
        "    }\n"
        "}\n");
}

/* The C name of root d's static data and of its schema hash. */
static void root_cnames(struct emitter* em, uint32_t d, char* place, char* hash) {
    char name[CNAME_MAX];
    def_cstr(em, d, name);
    snprintf(place, CX_MAX, "gv_%s", name);
    snprintf(hash, CX_MAX, "gr_%s", name);
}

/* Root d's static data and its schema hash as bytes. Returns 0, or 1 when
 * the hasher said it failed. */
static int emit_root_data(struct emitter* em, uint32_t d) {
    struct checker* ck = em->ck;
    uint32_t        t = ck->defs[d].type;
    char            cb[CX_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    uint8_t         h[SHA256_SIZE];
    root_cnames(em, d, place, hash);
    if (hash_type(em->hs, ck, t, h) != HASH_OK) {
        return 1;
    }
    ebuf_printf(&em->decls, "static %s %s;\n", ctype(em, t, cb), place);
    ebuf_printf(&em->decls, "static const uint8_t %s[32] = {", hash);
    for (uint32_t i = 0; i < SHA256_SIZE; i++) {
        ebuf_printf(
            &em->decls,
            "%s0x%02x%s",
            i % 8 == 0 ? "\n    " : " ",
            h[i],
            i + 1 < SHA256_SIZE ? "," : "");
    }
    ebuf_put(&em->decls, "\n};\n");
    return 0;
}

/* Whether d is a root this step emits: a persistent root of a fixed-size type. */
static int root_entry(struct emitter* em, uint32_t d) {
    const struct def* def = &em->ck->defs[d];
    return def->kind == D_PERSIST && !type_refused(em, def->type) && !varsize(em, def->type);
}

uint32_t emit_roots(struct emitter* em) {
    struct checker* ck = em->ck;
    char            name[CNAME_MAX];
    char            key[DEF_STR_MAX];
    char            cb[CX_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    char            check[CX_MAX];
    uint32_t        count = 0;
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (ck->defs[d].kind != D_PERSIST) {
            continue;
        }
        ck->def = d;
        ck->stmt = 0;
        if (type_refused(em, ck->defs[d].type)) {
            continue;
        }
        if (varsize(em, ck->defs[d].type)) {
            refuse(
                em,
                E_PERSISTENT,
                "Persistent",
                "persist %s, whose type is not fixed-size (A8b)",
                def_cstr(em, d, name));
            continue;
        }
        if (emit_root_data(em, d) != 0) {
            check_error(ck, 4, "Limit", "the schema hash of %s", def_cstr(em, d, name));
            continue;
        }
        count++;
    }
    ck->def = 0;
    if (count == 0) {
        return 0;
    }
    /* Decision: the entry is built in one buffer as large as the largest
     * root's, which a union of every root's type sizes. */
    ebuf_put(&em->decls, "union g_roots {\n");
    for (uint32_t i = 0, k = 0; i < ck->prog_count; i++) {
        if (root_entry(em, ck->prog[i])) {
            ebuf_printf(
                &em->decls, "    %s r%u;\n", ctype(em, ck->defs[ck->prog[i]].type, cb), k++);
        }
    }
    ebuf_put(&em->decls, "};\n");
    emit_roots_runtime(em);
    /* The check of each root's type first, so that each precedes the load. */
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        if (root_entry(em, ck->prog[i])) {
            check_fn(em, ck->defs[ck->prog[i]].type, check);
        }
    }
    ebuf_put(
        &em->decls,
        "\n"
        "/* Every root's entry, before the globals' initializers and main. */\n"
        "static void g_roots_load(void) {\n"
        "    kvt_attach(&g_table, cell_store());\n"
        "    int64_t r = kv_begin_read(g_table.s, 0);\n"
        "    if (r < 0) {\n"
        "        G_FAIL(\"persist: the table cannot be read\\n\");\n"
        "    }\n"
        "    struct kvt_info info;\n"
        "    int64_t         tree = kvt_info(&g_table, r, &info);\n"
        "    struct kv_cursor c;\n"
        "    if (tree == KV_E_INVALID && kv_seek(g_table.s, r, &c, (void*)0, 0) == 0) {\n"
        "        G_FAIL(\"persist: root 0 of the store holds entries and is no tree\\n\");\n"
        "    }\n"
        "    if (tree != 0 && tree != KV_E_INVALID) {\n"
        "        G_FAIL(\"persist: the table's tree cannot be read\\n\");\n"
        "    }\n"
        "    if (tree == 0) { /* else an empty root, no tree yet: every root its zero value */\n");
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (!root_entry(em, d)) {
            continue;
        }
        root_cnames(em, d, place, hash);
        check_fn(em, ck->defs[d].type, check);
        root_key(ck, d, key);
        ebuf_printf(
            &em->decls,
            "        g_root_read(r, \"%s\", %u, &%s, (uint32_t)sizeof %s, %s, %s);\n",
            key,
            (uint32_t)strlen(key),
            place,
            place,
            hash,
            check);
    }
    ebuf_put(
        &em->decls,
        "    }\n"
        "    if (kv_end_read(g_table.s, r) != 0) {\n"
        "        G_FAIL(\"persist: the table's reader does not end\\n\");\n"
        "    }\n"
        "}\n");
    return count;
}

/* ---- commit ---------------------------------------------------------------------- */

/* commit a b: the roots named, each checked as its read will check it, then
 * each put whole, in one transaction (lang/call.c checked that each argument
 * is a root by its name). A root whose type is not fixed-size was refused at
 * its definition, so its commit emits nothing. */
void xcommit(struct emitter* em, uint32_t n) {
    struct checker* ck = em->ck;
    char            w[CX_MAX];
    char            v[CX_MAX];
    char            key[DEF_STR_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    char            check[CX_MAX];
    uint32_t        args = at(em, n)->b;
    for (uint32_t a = args; a != 0; a = at(em, a)->next) {
        uint32_t d = names_lookup(ck, at(em, a)->tok);
        if (d == 0 || !root_entry(em, d)) {
            return; /* a root whose type is not fixed-size: refused at its definition */
        }
    }
    for (uint32_t a = args; a != 0; a = at(em, a)->next) {
        uint32_t d = names_lookup(ck, at(em, a)->tok);
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        eline(
            em,
            "g_commit_check(\"%s\", %u, &%s, (uint32_t)sizeof %s, %s);",
            key,
            (uint32_t)strlen(key),
            place,
            place,
            check_fn(em, ck->defs[d].type, check));
    }
    temp_c(em, "int64_t", "g_commit_begin()", w);
    for (uint32_t a = args; a != 0; a = at(em, a)->next) {
        uint32_t d = names_lookup(ck, at(em, a)->tok);
        xemit(em, a, v); /* the root's static data, gv_<name> */
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        eline(
            em,
            "g_commit_put(%s, \"%s\", %u, &%s, (uint32_t)sizeof %s, %s);",
            w,
            key,
            (uint32_t)strlen(key),
            v,
            v,
            hash);
    }
    eline(em, "g_commit_end(%s);", w);
}
