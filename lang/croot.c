/* lang/croot.c: the persistent roots as C (docs/lang.md 3, "Persistent
 * roots"; docs/lang_plan.md A8a, A8b). Every root has an entry in the
 * instance's table, which is root 0 of the cell's default store as a tree
 * (docs/kv.md 5, docs/kvt.md): the tree is what the replicator carries to
 * another Garden and merges entry by entry, the last writer's winning
 * (docs/kvr.md). The entry's key is the root's name relative to the
 * program's namespace (lang/names.c root_key), its value the header of
 * docs/store.md, "A persistent root's entry", then what the kind of root
 * keeps there.
 *
 *  - A root of a fixed-size type keeps its bytes in the entry. The root is
 *    static data, gv_<name>, which the program reads and writes as it does
 *    a global. Before the globals' initializers and main, in the program's
 *    own cell, every entry is read (g_roots_load). No entry is the root's
 *    zero value, which the static data holds already; an entry is checked,
 *    its version, its schema hash, its kind and size, then its bytes by
 *    the g_check of the root's type (lang/cmsg.c), as decode checks a
 *    message, and copied in. Anything else ends the cell with a line
 *    naming the root: bytes written as another type are never read as
 *    this one.
 *  - Any other root, one that grows or is sized at construction, is an
 *    object of its own (A8b): a space whose id the entry keeps, mapped at
 *    a run of the space slots in the high half (cell/cell.h,
 *    cell_space_run), its value after the object's header (docs/store.md,
 *    "A persistent root's object"). gv_<name> points at the value, a
 *    variable-size value's C as a global's is, and the value grows in
 *    place: a block is mapped at its first touch, and the space grown when
 *    the touch is past its end, by the runtime's fault handler. Before
 *    main, a root the table names an object for has it opened, its header
 *    and its value's extent checked (g_fits_<type>), and nothing more:
 *    what an object is trusted with, and why, is lang.md 3. A root it
 *    names none for has one made, its header written and its entry put,
 *    the objects of one start and their entries in one COMMIT, so that the
 *    drive never holds an object no entry names, nor an entry naming none.
 *    Decision: the object is made at the start that finds none, not at
 *    the first commit, since the root's address may not move while the
 *    cell runs and nothing else could hold its growth until then
 *    (lang_plan.md A8b).
 *  - commit a b: one write transaction of the tree, every fixed-size root
 *    named put whole and every object's entry put again with the
 *    transaction's clock, then one COMMIT of the store's space and every
 *    named object's with SYNC, so that the statement ends with the roots
 *    on the drive. What was not committed is gone at the next start, an
 *    object's growth with it. Decision: every fixed-size root's bytes are
 *    checked first by the g_check its read runs, and a root that would not
 *    read back ends the cell before the writer is opened: a link the
 *    program left on what is no value now, an element past a bound's
 *    length, would otherwise end every later start of the program. An
 *    object is not checked, as its open does not check its links.
 *  - Refused, naming the step that brings it: a spawn whose function
 *    reaches a root, and in a program that spawns, a global whose
 *    initializer reaches one, since every cell runs the initializers and a
 *    spawned cell shares its spawner's store today, which one cell writes
 *    (A8g).
 *
 * The schema hash is the code hash of the root's type (docs/source.md 3;
 * lang/hash.c hash_type), computed here and emitted as 32 bytes, into the
 * entry and the object's header alike. Decisions where the plan leaves a
 * choice open are marked "Decision:". */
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

/* The table, an entry's header, the failure line and the commit's three
 * steps, which every root and commit uses, into the declarations once,
 * after the roots' data. Decision: the header is filled at each commit and
 * checked at each read, so that the value written is the root's bytes as
 * they are, nothing staged beside them. */
static void emit_roots_runtime(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "\n"
        "/* The instance's table: root 0 of the default store as a tree (lang/croot.c,\n"
        " * docs/kvt.md), and an entry's header (docs/store.md, \"A persistent root's\n"
        " * entry\"): the version, the kind, two zero bytes, the size of what follows\n"
        " * the header, the schema hash. The kind is G_ROOT_VALUE for a root of a\n"
        " * fixed-size type, its bytes after the header, and G_ROOT_OBJECT for any\n"
        " * other, its object's space id. The spaces of one commit: the store's, then\n"
        " * each object's that the commit names. */\n"
        "#define G_ROOT_HEAD    40\n"
        "#define G_ROOT_VERSION 1\n"
        "#define G_ROOT_VALUE   0\n"
        "#define G_ROOT_OBJECT  1\n"
        "static struct kvt g_table;\n"
        "static int64_t    g_tx[SYS_TX_SPACES_MAX];\n"
        "static uint32_t   g_tx_n;\n"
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
        "/* The table's writer, with the clock advanced from the wall clock\n"
        " * (docs/kvt.md 2), root 0 made a tree first when it is an empty root,\n"
        " * which the writer says now, not what the read before main found; or the\n"
        " * error that refused it. */\n"
        "static __attribute__((unused)) int64_t g_table_begin(void) {\n"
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
        "    g_tx[0] = cell_store_handle();\n"
        "    g_tx_n = 1;\n"
        "    return w;\n"
        "}\n"
        "\n"
        "/* commit: the table's writer, or the end of the cell. */\n"
        "static __attribute__((unused)) int64_t g_commit_begin(void) {\n"
        "    int64_t w = g_table_begin();\n"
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
        "/* The transaction, then the store's space with every object's the commit\n"
        " * named in one COMMIT: on the drive before this returns with\n"
        " * SYS_COMMIT_SYNC, in the flush within SYS_FLUSH_NS without. */\n"
        "static __attribute__((unused)) void g_commit_end(int64_t w, uint32_t flags) {\n"
        "    if (kvt_commit(&g_table, w) <= 0) {\n"
        "        G_FAIL(\"commit: the table refused the transaction\\n\");\n"
        "    }\n"
        "    int64_t r = cell_commit(g_tx, g_tx_n, flags);\n"
        "    if (r == SYS_E_FULL) {\n"
        "        G_FAIL(\"commit: the store has no room for the transaction\\n\");\n"
        "    }\n"
        "    if (r <= 0) {\n"
        "        G_FAIL(\"commit: sv refused the store's commit\\n\");\n"
        "    }\n"
        "}\n");
}

/* The entries' read and put, for a program with a root of a fixed-size
 * type, after the union of their types, which sizes the entry. */
static void emit_entries_runtime(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "\n"
        "static uint8_t g_root_entry[G_ROOT_HEAD + sizeof(union g_roots)] "
        "__attribute__((aligned(8)));\n"
        "\n"
        "/* One root's entry into place: none is the root's zero value, which place\n"
        " * holds already; one must be of this version, type, kind and size, and its\n"
        " * bytes a value of the type. */\n"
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
        "    if (e.value_len < G_ROOT_HEAD || e.value[0] != G_ROOT_VERSION || e.value[2] != 0\n"
        "        || e.value[3] != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry is of a version this program does not read\");\n"
        "    }\n"
        "    if (memcmp(e.value + 8, type, 32) != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry holds another type\");\n"
        "    }\n"
        "    uint32_t stored;\n"
        "    memcpy(&stored, e.value + 4, 4);\n"
        "    if (e.value[1] != G_ROOT_VALUE || stored != size || e.value_len != G_ROOT_HEAD + "
        "size) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry holds another size\");\n"
        "    }\n"
        "    if (!check(e.value + G_ROOT_HEAD, size)) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry is not a value of its type\");\n"
        "    }\n"
        "    memcpy(place, e.value + G_ROOT_HEAD, size);\n"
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
        "    g_root_entry[1] = G_ROOT_VALUE;\n"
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
        "}\n");
}

/* The objects' open, make and put, for a program with a root that is not
 * fixed-size, count of them. */
static void emit_objects_runtime(struct emitter* em, uint32_t count) {
    ebuf_printf(&em->decls, "\n#define G_OBJECTS %u\n", count);
    ebuf_put(
        &em->decls,
        "\n"
        "/* The roots that are objects of their own (lang/croot.c; docs/store.md, \"A\n"
        " * persistent root's object\"): each a space mapped at a run of the space\n"
        " * slots that grows as the root does (cell/cell.h, cell_space_run), an equal\n"
        " * share of the slots the default store leaves, its last guard slots never\n"
        " * mapped. Its value is at G_OBJ_HEAD, after the object's header: the\n"
        " * version, three zero bytes, the value's offset, the schema hash and the id\n"
        " * of the store whose table names the object. */\n"
        "#define G_OBJ_HEAD  64\n"
        "#define G_OBJ_SLOTS ((SYS_SPACE_SLOTS - KV_BLOCKS_MAX) / G_OBJECTS)\n"
        "_Static_assert(G_OBJECTS <= CELL_RUNS_MAX && G_OBJECTS < SYS_TX_SPACES_MAX,\n"
        "    \"every object a run, and one COMMIT holds them with the store\");\n"
        "struct g_obj {\n"
        "    int64_t  handle;\n"
        "    uint64_t id[2];\n"
        "    uint8_t* base;  /* its run's first byte, the header's */\n"
        "    uint8_t  found; /* the table names one */\n"
        "};\n"
        "static struct g_obj g_objs[G_OBJECTS];\n"
        "static uint8_t      g_obj_entry[G_ROOT_HEAD + 16] __attribute__((aligned(8)));\n"
        "\n"
        "/* Object i's entry, read before main: its id, when the table names one. */\n"
        "static void g_obj_read(\n"
        "    int64_t r, uint32_t i, const char* key, uint32_t len, const uint8_t* type) {\n"
        "    struct kvt_entry e;\n"
        "    int64_t          got = kvt_get(&g_table, r, (const uint8_t*)key, len, &e);\n"
        "    if (got == KV_E_NOTFOUND) {\n"
        "        return;\n"
        "    }\n"
        "    if (got < 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry cannot be read\");\n"
        "    }\n"
        "    if (e.value_len < G_ROOT_HEAD || e.value[0] != G_ROOT_VERSION || e.value[2] != 0\n"
        "        || e.value[3] != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry is of a version this program does not read\");\n"
        "    }\n"
        "    if (memcmp(e.value + 8, type, 32) != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry holds another type\");\n"
        "    }\n"
        "    uint32_t size;\n"
        "    memcpy(&size, e.value + 4, 4);\n"
        "    if (e.value[1] != G_ROOT_OBJECT || size != 16 || e.value_len != G_ROOT_HEAD + 16) {\n"
        "        G_ROOT_FAIL(key, len, \"its entry names no object\");\n"
        "    }\n"
        "    memcpy(g_objs[i].id, e.value + G_ROOT_HEAD, 16);\n"
        "    g_objs[i].found = 1;\n"
        "}\n"
        "\n"
        "/* Object i's space at a run of the slots, its block 0 mapped. */\n"
        "static void g_obj_map(\n"
        "    uint32_t i, const char* key, uint32_t len, const char* name, uint32_t name_len,\n"
        "    uint64_t guard, struct sys_space_info* info) {\n"
        "    uint64_t va;\n"
        "    if (guard >= G_OBJ_SLOTS) {\n"
        "        G_ROOT_FAIL(key, len, \"its elements are larger than its share of the space "
        "slots\");\n"
        "    }\n"
        "    int64_t r = cell_space_run(\n"
        "        g_objs[i].handle, G_OBJ_SLOTS - guard, guard, name, name_len, &va, info);\n"
        "    if (r == SYS_E_FULL) {\n"
        "        G_ROOT_FAIL(key, len, \"no run of the space slots is free for its object\");\n"
        "    }\n"
        "    if (r < 0) {\n"
        "        G_ROOT_FAIL(key, len, \"sv refused the map of its object\");\n"
        "    }\n"
        "    g_objs[i].base = (uint8_t*)(uintptr_t)va;\n"
        "}\n"
        "\n"
        "/* An object the table names: opened by its id and mapped, its header and\n"
        " * its value's extent checked, nothing more (docs/lang.md 3, \"What an\n"
        " * object is trusted with\"). */\n"
        "static void g_obj_open(\n"
        "    uint32_t i, const char* key, uint32_t len, const char* name, uint32_t name_len,\n"
        "    const uint8_t* type, uint64_t guard, int (*fits)(const void*, int64_t)) {\n"
        "    struct g_obj*         o = &g_objs[i];\n"
        "    struct sys_space_info info;\n"
        "    uint64_t              store[2];\n"
        "    uint32_t              off;\n"
        "    o->handle = cell_space_open(o->id);\n"
        "    if (o->handle == SYS_E_INVALID) {\n"
        "        G_ROOT_FAIL(key, len, \"its object is not on this machine\");\n"
        "    }\n"
        "    if (o->handle < 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its object cannot be opened\");\n"
        "    }\n"
        "    g_obj_map(i, key, len, name, name_len, guard, &info);\n"
        "    cell_store_id(store);\n"
        "    memcpy(&off, o->base + 4, 4);\n"
        "    if (o->base[0] != G_ROOT_VERSION || o->base[1] != 0 || o->base[2] != 0 || o->base[3] "
        "!= 0\n"
        "        || off != G_OBJ_HEAD) {\n"
        "        G_ROOT_FAIL(key, len, \"its object is of a version this program does not "
        "read\");\n"
        "    }\n"
        "    if (memcmp(o->base + 8, type, 32) != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its object holds another type\");\n"
        "    }\n"
        "    if (memcmp(o->base + 40, store, 16) != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its object is another table's, a fork's or another "
        "Garden's\");\n"
        "    }\n"
        "    if (!fits(o->base + G_OBJ_HEAD, (int64_t)(info.blocks * SYS_BLOCK_SIZE) - "
        "G_OBJ_HEAD)) {\n"
        "        G_ROOT_FAIL(key, len, \"its object's lengths run past its blocks\");\n"
        "    }\n"
        "    /* A space larger than the run, which two cells growing the root at\n"
        "     * once can make, is fine while the value fits the run: the blocks\n"
        "     * past it are never mapped. */\n"
        "    if (info.blocks > G_OBJ_SLOTS - guard\n"
        "        && !fits(o->base + G_OBJ_HEAD,\n"
        "            (int64_t)((G_OBJ_SLOTS - guard) * SYS_BLOCK_SIZE) - G_OBJ_HEAD)) {\n"
        "        G_ROOT_FAIL(key, len, \"its value is larger than its run of the space slots\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* Object i's entry put in the writer w and its space among the commit's. */\n"
        "static void g_obj_put(int64_t w, uint32_t i, const char* key, uint32_t len, const "
        "uint8_t* type) {\n"
        "    uint32_t size = 16;\n"
        "    memset(g_obj_entry, 0, G_ROOT_HEAD);\n"
        "    g_obj_entry[0] = G_ROOT_VERSION;\n"
        "    g_obj_entry[1] = G_ROOT_OBJECT;\n"
        "    memcpy(g_obj_entry + 4, &size, 4);\n"
        "    memcpy(g_obj_entry + 8, type, 32);\n"
        "    memcpy(g_obj_entry + G_ROOT_HEAD, g_objs[i].id, 16);\n"
        "    int64_t e = kvt_put(&g_table, w, (const uint8_t*)key, len, g_obj_entry, G_ROOT_HEAD + "
        "16);\n"
        "    if (e == KV_E_FULL) {\n"
        "        G_ROOT_FAIL(key, len, \"the store has no room for its commit\");\n"
        "    }\n"
        "    if (e != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"the table refused its commit\");\n"
        "    }\n"
        "    for (uint32_t k = 1; k < g_tx_n; k++) { /* Bound: G_OBJECTS */\n"
        "        if (g_tx[k] == g_objs[i].handle) {\n"
        "            return;\n"
        "        }\n"
        "    }\n"
        "    g_tx[g_tx_n++] = g_objs[i].handle;\n"
        "}\n"
        "\n"
        "/* The writer the start's objects are made in, or the end of the cell,\n"
        " * naming the first root that needs one. */\n"
        "static int64_t g_obj_begin(const char* key, uint32_t len) {\n"
        "    int64_t w = g_table_begin();\n"
        "    if (w == KV_E_READONLY) {\n"
        "        G_ROOT_FAIL(key, len, \"the store is mapped without WRITE, so its object cannot "
        "be made\");\n"
        "    }\n"
        "    if (w != KV_WRITER) {\n"
        "        G_ROOT_FAIL(key, len, \"the table's writer did not open, so its object cannot be "
        "made\");\n"
        "    }\n"
        "    return w;\n"
        "}\n"
        "\n"
        "/* An object for a root the table names none for: made, mapped, its header\n"
        " * written and its entry put in w, whose commit holds the object too, so\n"
        " * that the two reach the drive in one flush. Its value is zero bytes, its\n"
        " * type's empty value (docs/lang.md 3, \"Zero values\"). */\n"
        "static void g_obj_make(\n"
        "    int64_t w, uint32_t i, const char* key, uint32_t len, const char* name, uint32_t "
        "name_len,\n"
        "    const uint8_t* type, uint64_t guard) {\n"
        "    struct g_obj*         o = &g_objs[i];\n"
        "    struct sys_space_info info;\n"
        "    uint64_t              store[2];\n"
        "    uint32_t              off = G_OBJ_HEAD;\n"
        "    o->handle = cell_space_create(1, 0, o->id);\n"
        "    if (o->handle == SYS_E_FULL) {\n"
        "        G_ROOT_FAIL(key, len, \"the store has no room for its object\");\n"
        "    }\n"
        "    if (o->handle < 0) {\n"
        "        G_ROOT_FAIL(key, len, \"sv refused to make its object\");\n"
        "    }\n"
        "    g_obj_map(i, key, len, name, name_len, guard, &info);\n"
        "    cell_store_id(store);\n"
        "    o->base[0] = G_ROOT_VERSION;\n"
        "    memcpy(o->base + 4, &off, 4);\n"
        "    memcpy(o->base + 8, type, 32);\n"
        "    memcpy(o->base + 40, store, 16);\n"
        "    g_obj_put(w, i, key, len, type);\n"
        "}\n");
}

/* The C name of root d's data and of its schema hash. */
static void root_cnames(struct emitter* em, uint32_t d, char* place, char* hash) {
    char name[CNAME_MAX];
    def_cstr(em, d, name);
    snprintf(place, CX_MAX, "gv_%s", name);
    snprintf(hash, CX_MAX, "gr_%s", name);
}

/* Whether d is a root of a fixed-size type, an entry of the table, or one
 * of any other type, an object of its own. */
static int root_entry(struct emitter* em, uint32_t d) {
    const struct def* def = &em->ck->defs[d];
    return def->kind == D_PERSIST && !type_refused(em, def->type) && !varsize(em, def->type);
}

static int root_object(struct emitter* em, uint32_t d) {
    const struct def* def = &em->ck->defs[d];
    return def->kind == D_PERSIST && !type_refused(em, def->type) && varsize(em, def->type);
}

/* Root d's index among the program's objects, in the program's order. */
static uint32_t object_index(struct emitter* em, uint32_t d) {
    uint32_t i = 0;
    for (uint32_t k = 0; k < em->ck->prog_count && em->ck->prog[k] != d; k++) {
        i += (uint32_t)root_object(em, em->ck->prog[k]);
    }
    return i;
}

/* Root d's data and its schema hash as bytes: a fixed-size root's value as
 * static data; any other's a pointer to its value in its object, which the
 * load sets. Returns 0, or 1 when the hasher said it failed. */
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
    if (varsize(em, t)) {
        ebuf_printf(
            &em->decls, "static %s* %s __attribute__((unused));\n", ctype(em, t, cb), place);
    } else {
        ebuf_printf(&em->decls, "static %s %s;\n", ctype(em, t, cb), place);
    }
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

/* ---- an object's extent ------------------------------------------------------------ */

/* The last field of a field list, 0 for none. */
static uint32_t last_field(struct emitter* em, uint32_t fields) {
    uint32_t last = 0;
    for (uint32_t p = fields; p != 0; p = at(em, p)->next) {
        last = p;
    }
    return last;
}

static const char* fits_fn(struct emitter* em, uint32_t t, char* buf);

/* g_fits of an enum or packed enum t, named buf: the tag, then the live
 * variant's extent, its variable-size part's emitted first. */
static void fits_enum(struct emitter* em, uint32_t t, const char* buf) {
    const struct type* x = &em->ck->types[t];
    struct ebuf*       b = &em->decls;
    char               inner[CX_MAX];
    char               name[CNAME_MAX];
    char               fn[CNAME_MAX];
    char               vn[CNAME_MAX];
    int                packed = x->kind == TY_PACKED;
    uint32_t           e = packed ? x->a : t;
    const struct node* body = at(em, at(em, em->ck->defs[em->ck->types[e].a].node)->a);
    def_cstr(em, em->ck->types[e].a, name);
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
        uint32_t last = last_field(em, at(em, v)->a);
        if (last != 0 && varsize(em, field_type(em->ck, last))) {
            fits_fn(em, field_type(em->ck, last), inner); /* the parts' first */
        }
    }
    ebuf_printf(
        b,
        "static int %s(const void* v, int64_t n) {\n"
        "    const struct T_%s* p = v;\n"
        "    if (n < 1) {\n"
        "        return 0;\n"
        "    }\n"
        "    switch (p->tag) {\n",
        buf,
        name);
    uint32_t i = 0;
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next, i++) {
        uint32_t last = last_field(em, at(em, v)->a);
        tok_cstr(em, at(em, v)->tok, vn);
        if (last != 0 && varsize(em, field_type(em->ck, last))) {
            tok_cstr(em, at(em, last)->tok, fn);
            ebuf_printf(
                b,
                "    case %u: {\n"
                "        int64_t o = (int64_t)__builtin_offsetof(struct T_%s, u.%s.f_%s);\n"
                "        return n >= o && %s(&p->u.%s.f_%s, n - o);\n"
                "    }\n",
                i,
                name,
                vn,
                fn,
                fits_fn(em, field_type(em->ck, last), inner),
                vn,
                fn);
        } else if (packed && last == 0) {
            ebuf_printf(b, "    case %u: return 1;\n", i);
        } else if (packed) {
            ebuf_printf(
                b,
                "    case %u: return n >= (int64_t)(__builtin_offsetof(struct T_%s, u) + "
                "sizeof(p->u.%s));\n",
                i,
                name,
                vn);
        } else {
            ebuf_printf(b, "    case %u: return n >= (int64_t)sizeof(struct T_%s);\n", i, name);
        }
    }
    ebuf_put(b, "    default: return 0;\n    }\n}\n");
}

/* g_fits_<tname>(v, n): whether the variable-size value of t at v ends
 * within n bytes, by its own lengths and tags, each length compared before
 * it is multiplied, so that nothing overflows. It reads what g_size_<tname>
 * reads, a length or a tag per level, and so loads only the blocks those
 * lie in. Emitted once per type, each part's before its own. */
static const char* fits_fn(struct emitter* em, uint32_t t, char* buf) {
    const struct type* x = &em->ck->types[t];
    struct ebuf*       b = &em->decls;
    char               tn[CX_MAX];
    char               cb[CX_MAX];
    char               inner[CX_MAX];
    char               name[CNAME_MAX];
    char               fn[CNAME_MAX];
    snprintf(buf, CX_MAX, "g_fits_%s", tname(em, t, tn));
    if (em->fitsfn[t]) {
        return buf;
    }
    em->fitsfn[t] = 1;
    switch (x->kind) {
        case TY_ARR:
        case TY_VEC:
            ebuf_printf(
                b,
                "static int %s(const void* v, int64_t n) {\n"
                "    const g_%s* p = v;\n"
                "    return n >= 8 && p->len >= 0 && p->len <= (n - 8) / (int64_t)sizeof(%s);\n"
                "}\n",
                buf,
                tn,
                ctype(em, x->a, cb));
            return buf;
        case TY_OPT:
            fits_fn(em, x->a, inner);
            ebuf_printf(
                b,
                "static int %s(const void* v, int64_t n) {\n"
                "    const g_%s* p = v;\n"
                "    int64_t     o = (int64_t)__builtin_offsetof(g_%s, v);\n"
                "    return n >= o && %s(&p->v, n - o);\n"
                "}\n",
                buf,
                tn,
                tn,
                inner);
            return buf;
        case TY_REC: {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            uint32_t           last = last_field(em, body->a);
            def_cstr(em, x->a, name);
            tok_cstr(em, at(em, last)->tok, fn);
            fits_fn(em, field_type(em->ck, last), inner);
            ebuf_printf(
                b,
                "static int %s(const void* v, int64_t n) {\n"
                "    const struct T_%s* p = v;\n"
                "    int64_t            o = (int64_t)__builtin_offsetof(struct T_%s, f_%s);\n"
                "    return n >= o && %s(&p->f_%s, n - o);\n"
                "}\n",
                buf,
                name,
                name,
                fn,
                inner,
                fn);
            return buf;
        }
        case TY_ENUM:
        case TY_PACKED: break;
        default:
            ebuf_printf(b, "static int %s(const void* v, int64_t n) {\n", buf);
            ebuf_printf(
                b, "    (void)v;\n    return n >= (int64_t)sizeof(%s);\n}\n", ctype(em, t, cb));
            return buf;
    }
    fits_enum(em, t, buf);
    return buf;
}

/* The C sizes of the elements an object's value may grow by or be built
 * of, " + sizeof(E)" each, into out: a guard of slots after the run as
 * large as all of them together, plus one, so that a store anywhere in an
 * element pushed at the run's end lands in the guard and never in the next
 * run. A whole value copied in, of any size, reaches the guard first too,
 * since the runtime's memset, memcpy and memmove store upward, memmove but
 * for a destination that starts inside its source (cell/mem.c). */
static void elem_sizes(struct emitter* em, uint32_t t, char* out, size_t max) {
    const struct type* x = &em->ck->types[t];
    char               cb[CX_MAX];
    size_t             n = strlen(out);
    switch (x->kind) {
        case TY_ARR:
        case TY_VEC:    snprintf(out + n, max - n, " + sizeof(%s)", ctype(em, x->a, cb)); return;
        case TY_OPT:    elem_sizes(em, x->a, out, max); return;
        case TY_PACKED: elem_sizes(em, x->a, out, max); return;
        case TY_REC:
        case TY_ENUM:   {
            const struct node* body = at(em, at(em, em->ck->defs[x->a].node)->a);
            /* a rec's one variable-size part is its last field; an enum's,
             * each variant's last */
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                uint32_t last = last_field(em, x->kind == TY_REC ? body->a : at(em, v)->a);
                if (last != 0 && varsize(em, field_type(em->ck, last))) {
                    elem_sizes(em, field_type(em->ck, last), out, max);
                }
                if (x->kind == TY_REC) {
                    return;
                }
            }
            return;
        }
        default: return;
    }
}

/* ---- the load -------------------------------------------------------------------- */

/* g_roots_load's first part: the table's reader, every root's entry read
 * in it, a fixed-size root's into its static data, an object's id into
 * g_objs. */
static void load_entries(struct emitter* em) {
    struct checker* ck = em->ck;
    char            key[DEF_STR_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    char            check[CX_MAX];
    ebuf_put(
        &em->decls,
        "\n"
        "/* Every root's entry, before the globals' initializers and main, then\n"
        " * every object opened, or made with its entry in one commit. */\n"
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
        if (!root_entry(em, d) && !root_object(em, d)) {
            continue;
        }
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        if (root_object(em, d)) {
            ebuf_printf(
                &em->decls,
                "        g_obj_read(r, %u, \"%s\", %u, %s);\n",
                object_index(em, d),
                key,
                (uint32_t)strlen(key),
                hash);
            continue;
        }
        check_fn(em, ck->defs[d].type, check);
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
        "    }\n");
}

/* g_roots_load's second part: every object the table names opened, the
 * others made in one writer, whose commit holds them and their entries,
 * and each root's pointer set to its value. */
static void load_objects(struct emitter* em) {
    struct checker* ck = em->ck;
    char            key[DEF_STR_MAX];
    char            cb[CX_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    char            check[CX_MAX];
    char            sizes[CX_MAX * 4];
    ebuf_put(&em->decls, "    int64_t w = 0;\n    int     made = 0;\n");
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (!root_object(em, d)) {
            continue;
        }
        uint32_t k = object_index(em, d);
        uint32_t len;
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        len = (uint32_t)strlen(key);
        sizes[0] = 0;
        elem_sizes(em, ck->defs[d].type, sizes, sizeof sizes);
        ebuf_printf(
            &em->decls,
            "    const uint64_t guard%u = 1 + (0%s) / SYS_BLOCK_SIZE;\n"
            "    if (g_objs[%u].found) {\n"
            "        g_obj_open(%u, \"%s\", %u, \"persist %s\", %u, %s, guard%u, %s);\n"
            "    } else {\n"
            "        if (!made) {\n"
            "            w = g_obj_begin(\"%s\", %u);\n"
            "            made = 1;\n"
            "        }\n"
            "        g_obj_make(w, %u, \"%s\", %u, \"persist %s\", %u, %s, guard%u);\n"
            "    }\n"
            "    %s = (%s*)(g_objs[%u].base + G_OBJ_HEAD);\n",
            k,
            sizes,
            k,
            k,
            key,
            len,
            key,
            len + 8,
            hash,
            k,
            fits_fn(em, ck->defs[d].type, check),
            key,
            len,
            k,
            key,
            len,
            key,
            len + 8,
            hash,
            k,
            place,
            ctype(em, ck->defs[d].type, cb),
            k);
    }
    /* Decision: without SYNC. What the creation needs is that the object
     * and its entry reach the drive in one flush, which one COMMIT gives;
     * that they are on the drive before main runs would be a wait for
     * nothing the program can see, since an object no commit filled is
     * its type's empty value either way. */
    ebuf_put(&em->decls, "    if (made) {\n        g_commit_end(w, 0);\n    }\n");
}

uint32_t emit_roots(struct emitter* em) {
    struct checker* ck = em->ck;
    char            cb[CX_MAX];
    char            place[CX_MAX];
    char            check[CX_MAX];
    uint32_t        entries = 0;
    uint32_t        objects = 0;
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
        if (emit_root_data(em, d) != 0) {
            check_error(ck, 4, "Limit", "the schema hash of %s", def_cstr(em, d, place));
            continue;
        }
        if (varsize(em, ck->defs[d].type)) {
            objects++;
        } else {
            entries++;
        }
    }
    ck->def = 0;
    if (entries + objects == 0) {
        return 0;
    }
    emit_roots_runtime(em);
    if (entries != 0) {
        /* Decision: the entry is built in one buffer as large as the
         * largest root's, which a union of every root's type sizes. */
        ebuf_put(&em->decls, "union g_roots {\n");
        for (uint32_t i = 0, k = 0; i < ck->prog_count; i++) {
            if (root_entry(em, ck->prog[i])) {
                ebuf_printf(
                    &em->decls, "    %s r%u;\n", ctype(em, ck->defs[ck->prog[i]].type, cb), k++);
            }
        }
        ebuf_put(&em->decls, "};\n");
        emit_entries_runtime(em);
    }
    if (objects != 0) {
        emit_objects_runtime(em, objects);
    }
    /* The check of each entry's type and the extent of each object's, so
     * that each precedes the load. */
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        if (root_entry(em, ck->prog[i])) {
            check_fn(em, ck->defs[ck->prog[i]].type, check);
        } else if (root_object(em, ck->prog[i])) {
            fits_fn(em, ck->defs[ck->prog[i]].type, check);
        }
    }
    load_entries(em);
    if (objects != 0) {
        load_objects(em);
    }
    ebuf_put(&em->decls, "}\n");
    return entries + objects;
}

/* ---- commit ---------------------------------------------------------------------- */

/* commit a b: the roots named, each fixed-size one checked as its read
 * will check it, then each put whole and each object's entry put again, so
 * that this commit's clock names this machine's object, in one
 * transaction, which one COMMIT makes durable with every named object's
 * space (lang/call.c checked that each argument is a root by its name). */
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
        if (d == 0 || (!root_entry(em, d) && !root_object(em, d))) {
            return; /* a root whose type was refused at its definition */
        }
    }
    for (uint32_t a = args; a != 0; a = at(em, a)->next) {
        uint32_t d = names_lookup(ck, at(em, a)->tok);
        if (!root_entry(em, d)) {
            continue;
        }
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
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        if (root_object(em, d)) {
            eline(
                em,
                "g_obj_put(%s, %u, \"%s\", %u, %s);",
                w,
                object_index(em, d),
                key,
                (uint32_t)strlen(key),
                hash);
            continue;
        }
        xemit(em, a, v); /* the root's static data, gv_<name> */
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
    eline(em, "g_commit_end(%s, SYS_COMMIT_SYNC);", w);
}
