/* lang/croot.c: the persistent roots as C (docs/lang.md 3, "Persistent
 * roots"; docs/lang_plan.md A8). A default root has an entry in the
 * instance's table, which is root 0 of the cell's default store as a tree
 * (docs/kv.md 5, docs/kvt.md): the tree is what the replicator carries to
 * another Garden and merges entry by entry, the last writer's winning
 * (docs/kvr.md). A bound root reads the spawner's committed table. Its key
 * is its bare name, a default root's its name relative to the program's
 * namespace (lang/names.c root_key). The value starts with the header of
 * docs/store.md, "A persistent root's entry", the root's schema
 * (lang/shape.c), then what the kind of root keeps there.
 *
 *  - A root of a fixed-size type keeps its bytes in the entry. The root is
 *    static data, gv_<name>, which the program reads and writes as it does
 *    a global. Before the globals' initializers and main, in the program's
 *    own cell, every entry is read (g_roots_load). No entry is the root's
 *    zero value, which the static data holds already; an entry is checked,
 *    its version and kind, and one of the program's schema hash read as
 *    A8a read one, its size, then its bytes by the g_check of the root's
 *    type (lang/cmsg.c), as decode checks a message, and copied in. One of
 *    another schema is walked (A8c, lib/schema.c): parsed, compared with
 *    the program's, its value checked by it, converted into the root and
 *    checked by g_check; one with fields or variants the program lacks
 *    keeps them in a Memory object while the cell runs, the entry the next
 *    commit puts, in the union of the two schemas (g_kept). Anything else
 *    ends the cell with a line naming the root and what differs: bytes
 *    written as another type are never read as this one.
 *    A slice entry keeps its fixed headers and live elements in wire order.
 *    Its working copy has a data stack so replacement preserves prior borrows.
 *  - Any other root, one that grows or is sized at construction, is an
 *    object of its own (A8b): a space whose id the entry keeps, mapped at
 *    a run of the space slots in the high half (cell/cell.h,
 *    cell_space_run), its value after the object's header and schema
 *    (docs/store.md, "A persistent root's object"). gv_<name> points at the value, a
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
 *    (lang_plan.md A8b). An entry of another schema hash than the
 *    program's has its object rewritten first, before any run takes the
 *    space slots (A8c, g_obj_rewrite): the old object and a new one mapped
 *    whole at slots of their own, the value converted by lib/schema.c,
 *    the entry put naming the new one in the same COMMIT.
 *  - commit a b: one write transaction of the tree, every fixed-size root
 *    named put whole and every object's entry put again with the
 *    transaction's clock, then one COMMIT of the store's space and every
 *    named object's with SYNC, so that the statement ends with the roots
 *    on the drive. A root that keeps fields its program does not know has
 *    its value converted over them and the whole checked by its schema
 *    before the writer opens, and that entry put. What was not committed
 *    is gone at the next start, an object's growth with it. Decision:
 *    every fixed-size root's bytes are checked first by the g_check its
 *    read runs, and a root that would not read back ends the cell before
 *    the writer is opened: a link the program left on what is no value
 *    now, an element past a counted buffer's length, would otherwise end every
 *    later start of the program. An object is not checked, as its open
 *    does not check its links. A sliced object also validates its row and
 *    element regions and records abandoned element bytes before commit.
 *  - A spawned cell (A8g): a spawn that names its cell (roots_named) gives
 *    Bedrock a word, and Bedrock gives the cell the table of its name, which it
 *    reads as the program's own cell reads its own: every cell
 *    with a table reads every root of the program at its start. A spawn
 *    that names none gives Bedrock none, and its cell reads no table.
 *
 * The schema is emitted as bytes and its hash, SHA-256 of them, as 32,
 * into the entry and the object's header alike, and the layout
 * lib/schema.c computes from it is held to C's by a static assertion per
 * type and field (layout_holds). Decisions where the plan leaves a choice
 * open are marked "Decision:". */
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"
#include "lib/schema.h"

static const struct node* at(const struct emitter* em, uint32_t n) {
    return &em->ck->u->nodes[n];
}

/* ---- what reaches a root ------------------------------------------------------ */

/* Accumulate each instance's namespace masks in postorder. Only call edges
 * run in this cell. A spawn edge contributes to naming below. */
static void storage_reach(struct emitter* em, uint32_t g) {
    struct checker* ck = em->ck;
    uint32_t        top = 0;
    if (em->reach_state[g])
        return;
    em->reach_state[g] = 1;
    em->reach_edge[g] = ck->gnodes[g].edges;
    em->reach_stack[top++] = g;
    while (top) {
        uint32_t n = em->reach_stack[top - 1];
        uint32_t e = em->reach_edge[n];
        if (!e) {
            top--;
            em->reach_state[n] = 2;
            continue;
        }
        uint32_t to = ck->edges[e].to;
        if (!em->reach_state[to]) {
            em->reach_state[to] = 1;
            em->reach_edge[to] = ck->gnodes[to].edges;
            em->reach_stack[top++] = to;
        } else {
            ck->gnodes[n].reads |= ck->gnodes[to].reads;
            ck->gnodes[n].writes |= ck->gnodes[to].writes;
            em->reach_edge[n] = ck->edges[e].next;
        }
    }
}

/* A spawn of g names its cell, and the cell has a table (lang.md 4,
 * "Cells"), when g reaches a root through what it calls, starts with spawn coro
 * and the blocks it runs; when it reaches so a spawn that names its cell,
 * so that a named cell's ancestors are all named and its name holds no
 * entry index (Bedrock refuses a word from a cell spawned without one); and in
 * every program where a global's initializer reaches a root, since every
 * cell runs the initializers. The least fixed point, pass after pass over
 * the calls and the spawns until none marks another node: each pass marks
 * one more node or ends, so there are at most as many as nodes. */
void roots_named(struct emitter* em) {
    struct checker* ck = em->ck;
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        storage_reach(em, g);
        if (ck->gnodes[g].init) {
            ck->init_reads |= ck->gnodes[g].reads;
            ck->init_writes |= ck->gnodes[g].writes;
        }
    }
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        ck->gnodes[g].reads |= ck->init_reads;
        ck->gnodes[g].writes |= ck->init_writes;
        em->named[g] = ck->gnodes[g].reads != 0 || ck->gnodes[g].spawns_program;
    }
    int changed = 1;
    for (uint32_t pass = 0; changed && pass < ck->gnode_count; pass++) { /* Bound: the nodes */
        changed = 0;
        for (uint32_t g = 1; g < ck->gnode_count; g++) {
            if (em->named[g]) {
                continue;
            }
            for (uint32_t e = ck->gnodes[g].edges; e != 0 && !em->named[g]; e = ck->edges[e].next) {
                em->named[g] = em->named[ck->edges[e].to];
            }
            for (uint32_t e = ck->gnodes[g].spawns; e != 0 && !em->named[g]; e = ck->edges[e].next)
            {
                em->named[g] = em->named[ck->edges[e].to];
            }
            changed |= em->named[g];
        }
    }
}

int roots_spawn_word(struct emitter* em, uint32_t n, uint32_t g, char* word) {
    struct checker* ck = em->ck;
    char            f[DEF_STR_MAX];
    char            full[DEF_STR_MAX];
    uint32_t        given = spawn_name_node(ck, n);
    const char*     kind = (at(em, n)->flags & NF_SPAWN_KIND) == NF_SPAWN_PROG ? "prog" : "cell";
    def_str(ck, ck->gnodes[g].def, f);
    word[0] = 0;
    if (!em->named[g]) {
        if (given == 0) {
            return 0;
        }
        refuse(
            em,
            E_PERSISTENT,
            "Persistent",
            "spawn %s %s %.*s names a cell that keeps no persistent root",
            kind,
            f,
            (int)ck->u->toks[at(em, given)->tok].len,
            tok_text(ck, at(em, given)->tok));
        return -1;
    }
    if (given != 0) {
        uint32_t len = ck->u->toks[at(em, given)->tok].len - 2; /* checked: lang/call.c */
        memcpy(word, tok_text(ck, at(em, given)->tok) + 1, len);
        word[len] = 0;
        return 1;
    }
    /* the last word of the function's namespace: f is "a.b.name" */
    char* last = strrchr(f, '.');
    if (last == NULL) {
        refuse(
            em,
            E_PERSISTENT,
            "Persistent",
            "spawn %s %s names its cell, and the root namespace has no word for it: write "
            "spawn %s %s \"name\"",
            kind,
            f,
            kind,
            f);
        return -1;
    }
    *last = 0;
    const char* ns = strrchr(f, '.');
    ns = ns != NULL ? ns + 1 : f;
    if (strlen(ns) > SPAWN_WORD_MAX) {
        refuse(
            em,
            E_PERSISTENT,
            "Persistent",
            "spawn %s %s names its cell by %s, longer than a spawn's name of %u bytes",
            kind,
            def_str(ck, ck->gnodes[g].def, full),
            ns,
            SPAWN_WORD_MAX);
        return -1;
    }
    memcpy(word, ns, strlen(ns) + 1);
    return 1;
}

/* All bindings in A8e come from one table. The mask names its aliases in
 * this binary. Check the complete requirements of the callee before moving
 * any arguments into the spawn. */
uint32_t roots_bindings(struct emitter* em, uint32_t n, uint32_t g, const char* word) {
    struct checker* ck = em->ck;
    uint32_t        mask = 0;
    for (uint32_t p = at(em, n)->b; p; p = at(em, p)->next) {
        uint32_t tok = at(em, p)->tok;
        uint32_t bit = storage_mask(ck, tok);
        if (!bit || !(bit & ck->gnodes[g].reads) || (bit & mask)) {
            refuse(
                em,
                E_PERSISTENT,
                "Persistent",
                "%s has an unused or repeated binding %.*s",
                word,
                (int)ck->u->toks[tok].len,
                tok_text(ck, tok));
            return 0;
        }
        mask |= bit;
    }
    for (uint32_t i = 1; i < ck->storage_count; i++) {
        uint32_t bit = 1u << i;
        if (!(ck->gnodes[g].reads & bit))
            continue;
        if (!(mask & bit) || (ck->gnodes[g].writes & bit)) {
            refuse(
                em,
                E_PERSISTENT,
                "Persistent",
                "%s %s %.*s",
                word,
                (mask & bit) ? "writes" : "needs",
                (int)ck->u->toks[ck->storage_names[i]].len,
                tok_text(ck, ck->storage_names[i]));
            return 0;
        }
    }
    return mask;
}

/* One ordered row per entry tag and one name per bound slot. Entry zero
 * is a direct start. The compact own-table declaration needs no trailer. */
void emit_namespaces(struct emitter* em) {
    struct checker* ck = em->ck;
    if (ck->storage_count == 1)
        return;
    struct ebuf* b = &em->decls;
    ebuf_printf(
        b,
        "\nstatic const struct { struct sys_namespace_header header; "
        "struct sys_namespace_access entry[%u]; char names[%u][SYS_NAMESPACE_NAME]; "
        "} g_namespaces __attribute__((used, aligned(4))) = { {%u, %u}, {\n",
        em->co_count + 1,
        ck->storage_count - 1,
        ck->storage_count,
        em->co_count + 1);
    for (uint32_t k = 0; k <= em->co_count; k++) {
        uint32_t g = k ? em->co_roots[k] : inst_of_def(em, ck->root);
        uint32_t own =
            k == 0 || em->named[g] ? 1u : 0; /* opens and initializes the default store */
        ebuf_printf(b, "    {%uu, %uu},\n", ck->gnodes[g].reads | own, ck->gnodes[g].writes | own);
    }
    ebuf_put(b, "}, {\n");
    for (uint32_t i = 1; i < ck->storage_count; i++) {
        uint32_t tok = ck->storage_names[i];
        ebuf_printf(b, "    \"%.*s\",\n", (int)ck->u->toks[tok].len, tok_text(ck, tok));
    }
    ebuf_printf(
        b,
        "} };\n"
        "__asm__(\".globl cell_binary_flags\\n.set cell_binary_flags, g_namespaces + %u\\n\");\n"
        "static uint32_t g_bound_reads(uint64_t entry) {\n"
        "    if (entry >= g_namespaces.header.entries) G_FAIL(\"persist: unknown entry\\n\");\n"
        "    return g_namespaces.entry[entry].reads & ~1u;\n}\n",
        em->has_assets ? 2u : 0u);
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
        "#include \"lib/civil.h\"\n"
        "#include \"lib/schema.h\"\n"
        "\n"
        "/* The instance's table: root 0 of the default store as a tree (lang/croot.c,\n"
        " * docs/kvt.md), and an entry's header (docs/store.md, \"A persistent root's\n"
        " * entry\"): the version, the kind, the schema's length, the size of what\n"
        " * follows the schema, the schema hash; then the schema, zero bytes to a\n"
        " * multiple of 8, and the value. The kind is G_ROOT_VALUE for a root of a\n"
        " * fixed-size type, its bytes, and G_ROOT_OBJECT for any other, its object's\n"
        " * space id. The spaces of one commit: the store's, then each object's that\n"
        " * the commit names. */\n"
        "#define G_ROOT_HEAD    40\n"
        "#define G_ROOT_VERSION 2\n"
        "#define G_ROOT_OWNED   3\n"
        "#define G_ROOT_VALUE   0\n"
        "#define G_ROOT_OBJECT  1\n"
        "#define G_PAD8(n)      (((n) + 7u) & ~7u)\n"
        "static struct kvt g_table;\n"
        "static int64_t    g_tx[SYS_TX_SPACES_MAX];\n"
        "static int64_t g_deletes[SYS_TX_DELETES_MAX];\n"
        "static uint32_t g_delete_count;\n"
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
        "/* The line of a root, why the walk's (lib/schema.c). */\n"
        "static __attribute__((unused, noreturn)) void g_root_fail_why(\n"
        "    const char* key, uint32_t len, const char* why) {\n"
        "    int64_t n = 0;\n"
        "    while (n < SCHEMA_WHY_MAX && why[n] != 0) { /* Bound: a line */\n"
        "        n++;\n"
        "    }\n"
        "    g_write(\"persist \", 8);\n"
        "    g_write(key, len);\n"
        "    g_write(\": \", 2);\n"
        "    g_write(why, n);\n"
        "    g_write(\"\\n\", 1);\n"
        "    __asm__ volatile(\"brk #0\");\n"
        "    __builtin_unreachable();\n"
        "}\n"
        "\n"
        "/* A development start (SYS_CELL_DISCARD in the boot info; docs/lang.md 3,\n"
        " * \"A type that changed\"): a root whose stored value is of another form the\n"
        " * start cannot read is its zero value, or for an object a new empty one,\n"
        " * and the log says so with g_root_warn, where any other start ends the\n"
        " * cell. Set before the entries are read. g_form says that the reason the\n"
        " * read gave last is such a form, through g_other_form: the value is of\n"
        " * another version, kind or schema, or only its other form overruns a limit\n"
        " * (the kept fields' schema or entry, the slots or the run of a rewrite).\n"
        " * Any other reason, damage, ends the cell under a development start too. */\n"
        "static _Bool g_discard;\n"
        "static _Bool g_form;\n"
        "\n"
        "static const char* g_other_form(const char* why) {\n"
        "    g_form = 1;\n"
        "    return why;\n"
        "}\n"
        "\n"
        "/* The wall clock as 2026-11-13T23:59:59Z into out, 20 bytes (lib/civil.h). */\n"
        "static void g_date(char* out) {\n"
        "    int64_t      t = (int64_t)(cell_time() / 1000000000u);\n"
        "    int64_t      sec = t % 86400;\n"
        "    struct civil c = civil_from_days(t / 86400);\n"
        "    int64_t      v[6] = { c.year, c.month, c.day, sec / 3600, sec / 60 % 60, sec % 60 };\n"
        "    char     sep[6] = { '-', '-', 'T', ':', ':', 'Z' };\n"
        "    uint32_t n = 0;\n"
        "    for (uint32_t i = 0; i < 6; i++) { /* Bound: six numbers */\n"
        "        int64_t  x = v[i];\n"
        "        uint32_t w = i == 0 ? 4 : 2;\n"
        "        for (uint32_t k = 0; k < w; k++) { /* Bound: four digits */\n"
        "            out[n + w - 1 - k] = (char)('0' + x % 10);\n"
        "            x /= 10;\n"
        "        }\n"
        "        n += w;\n"
        "        out[n++] = sep[i];\n"
        "    }\n"
        "}\n"
        "\n"
        "/* A root the start could not read, under a development start: the line\n"
        " * the log gets in place of the end of the cell, which names the time, the\n"
        " * root's definition, its type and why. */\n"
        "static void g_root_warn(const char* key, uint32_t len, const char* type, const char* "
        "source,\n"
        "    const char* why) {\n"
        "    char    date[20];\n"
        "    int64_t n = 0;\n"
        "    while (n < SCHEMA_WHY_MAX && why[n] != 0) { /* Bound: a line */\n"
        "        n++;\n"
        "    }\n"
        "    int64_t ns = 0;\n"
        "    int64_t nt = 0;\n"
        "    while (ns < SCHEMA_WHY_MAX && source[ns] != 0) { /* Bound: a path and a line */\n"
        "        ns++;\n"
        "    }\n"
        "    while (nt < SCHEMA_WHY_MAX && type[nt] != 0) { /* Bound: a type as written */\n"
        "        nt++;\n"
        "    }\n"
        "    g_date(date);\n"
        "    g_write(date, sizeof date);\n"
        "    g_write(\": \", 2);\n"
        "    g_write(source, ns);\n"
        "    g_write(\": warning: dropping incompatible data of type \", 46);\n"
        "    g_write(type, nt);\n"
        "    g_write(\" for persist \", 13);\n"
        "    g_write(key, len);\n"
        "    g_write(\" (dev mode): \", 13);\n"
        "    g_write(why, n);\n"
        "    g_write(\"\\n\", 1);\n"
        "}\n"
        "\n"
        "/* An entry's header: of this version and of kind, its schema inside it,\n"
        " * its length at *s; else why not. */\n"
        "static __attribute__((unused)) const char* g_entry_head(\n"
        "    const struct kvt_entry* e, uint8_t kind, uint32_t* s) {\n"
        "    if (e->value_len < G_ROOT_HEAD) {\n"
        "        return \"its entry is shorter than its header\";\n"
        "    }\n"
        "    if (e->value[0] == 1) { /* before the schema (docs/store.md) */\n"
        "        return g_other_form(\"its entry is of version 1, which this program does not "
        "read\");\n"
        "    }\n"
        "    if (e->value[0] != G_ROOT_VERSION && e->value[0] != G_ROOT_OWNED) {\n"
        "        return \"its entry's version is none a program writes\";\n"
        "    }\n"
        "    *s = (uint32_t)e->value[2] | (uint32_t)e->value[3] << 8;\n"
        "    if (*s == 0 || *s > SCHEMA_BYTES_MAX || G_PAD8(*s) > e->value_len - G_ROOT_HEAD) {\n"
        "        return \"its entry's schema runs past it\";\n"
        "    }\n"
        "    if (e->value[1] != G_ROOT_VALUE && e->value[1] != G_ROOT_OBJECT) {\n"
        "        return \"its entry's kind is none a program writes\";\n"
        "    }\n"
        "    if (e->value[1] != kind && kind == G_ROOT_OBJECT) {\n"
        "        return g_other_form(\"its entry names no object\");\n"
        "    }\n"
        "    if (e->value[1] != kind) {\n"
        "        return g_other_form(\"its entry names an object, and the root is fixed-size\");\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* A prior object of this table. Version 3 records carry no provenance\n"
        " * that distinguishes a cell's space from a named child's table. */\n"
        "static __attribute__((unused)) int64_t g_previous(const uint64_t id[2]) {\n"
        "    int64_t h = cell_space_open(cell_store_handle(), id);\n"
        "    if (h == SYS_E_INVALID) return 0; /* a remote or missing object */\n"
        "    if (h < 0) G_FAIL(\"persist: cannot open superseded object\\n\");\n"
        "    struct sys_space_info info;\n"
        "    uint64_t va = cell_space_reserve(h, 1);\n"
        "    if (!va || cell_space_map_at(h, 0, 1, va, &info) < 0)\n"
        "        G_FAIL(\"persist: cannot inspect superseded object\\n\");\n"
        "    if (info.flags & SYS_SPACE_DELETABLE) {\n"
        "        cell_space_unmap(h);\n"
        "        return h;\n"
        "    }\n"
        "    cell_assert(cell_space_close(h) == 0);\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "static __attribute__((unused)) void g_retire(int64_t* old) {\n"
        "    if (!*old) return;\n"
        "    if (g_delete_count == SYS_TX_DELETES_MAX)\n"
        "        G_FAIL(\"commit: too many objects to retire in one commit\\n\");\n"
        "    g_deletes[g_delete_count++] = *old;\n"
        "    *old = 0;\n"
        "}\n"
        "\n"
        "/* An entry's header and schema at b; where its value goes. */\n"
        "static __attribute__((unused)) uint32_t g_entry_write(uint8_t* b, uint8_t version, "
        "uint8_t kind,\n"
        "    uint32_t size, const uint8_t* type, const uint8_t* schema, uint32_t slen) {\n"
        "    memset(b, 0, G_ROOT_HEAD + G_PAD8(slen));\n"
        "    b[0] = version;\n"
        "    b[1] = kind;\n"
        "    b[2] = (uint8_t)slen;\n"
        "    b[3] = (uint8_t)(slen >> 8);\n"
        "    memcpy(b + 4, &size, 4);\n"
        "    memcpy(b + 8, type, 32);\n"
        "    memcpy(b + G_ROOT_HEAD, schema, slen);\n"
        "    return G_ROOT_HEAD + G_PAD8(slen);\n"
        "}\n"
        "\n"
        "static uint8_t* g_root_memory(uint64_t n, int64_t* handle) {\n"
        "    *handle = cell_mem_create((n + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE);\n"
        "    return *handle < 0 ? NULL : cell_mem_map(*handle, NULL);\n"
        "}\n"
        "\n"
        "/* Most holders have increasing, disjoint extents. For other orders use one\n"
        " * bit per eight bytes of the used tail to reject overlapping allocations. */\n"
        "static __attribute__((unused)) int64_t g_holder_check(const struct schema* s,\n"
        "    const uint8_t* v, uint64_t n, uint64_t first, uint64_t* live) {\n"
        "    int64_t r = schema_check_holder(s, v, n, first, NULL, 0, live);\n"
        "    if (r != SCHEMA_E_ORDER) return r;\n"
        "    uint64_t bytes = (n - first - 1) / 64 + 1;\n"
        "    uint8_t local[128];\n"
        "    if (bytes <= sizeof local) return schema_check_holder(s, v, n, first, local, sizeof "
        "local, live);\n"
        "    int64_t h;\n"
        "    uint8_t* marks = g_root_memory(bytes, &h);\n"
        "    if (!marks) G_FAIL(\"persist: no Memory to check disjoint slice extents\\n\");\n"
        "    r = schema_check_holder(s, v, n, first, marks, bytes, live);\n"
        "    cell_assert(cell_cap_drop(h) == 0);\n"
        "    return r;\n"
        "}\n"
        "\n"
        "/* The table's writer, with the clock advanced from the wall clock\n"
        " * (docs/kvt.md 2), root 0 made a tree first when it is an empty root,\n"
        " * which the writer says now, not what the read before main found; or the\n"
        " * error that refused it, KV_E_INVALID for a root 0 that is no tree and\n"
        " * cannot become one, which the caller says in its own words: a commit's,\n"
        " * or a start's that makes an object. The cell is the store's one writer\n"
        " * (docs/kv.md 5): no other makes root 0 a tree between the look and\n"
        " * kvt_init. */\n"
        "static __attribute__((unused)) int64_t g_table_begin(void) {\n"
        "    int64_t w = kvt_begin_write(&g_table, 0, kvt_now_ms(cell_time()));\n"
        "    if (w == KV_E_INVALID) {\n"
        "        uint8_t  key[SHA256_SIZE];\n"
        "        uint64_t replica;\n"
        "        cell_store_tree_key(key, &replica);\n"
        "        if (kvt_init(&g_table, 0, key, replica, KVT_BRANCH_FACTOR) != 0) {\n"
        "            return KV_E_INVALID;\n"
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
        "    if (w == KV_E_INVALID) {\n"
        "        G_FAIL(\"commit: root 0 of the store is no tree and cannot become one\\n\");\n"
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
        "    int64_t r = cell_commit_delete(g_tx, g_tx_n, g_deletes, g_delete_count, flags);\n"
        "    g_delete_count = 0;\n"
        "    if (r == SYS_E_FULL) {\n"
        "        G_FAIL(\"commit: the store has no room for the transaction\\n\");\n"
        "    }\n"
        "    if (r <= 0) {\n"
        "        G_FAIL(\"commit: Bedrock refused the store's commit\\n\");\n"
        "    }\n"
        "}\n");
}

/* The entries' read and put, for a program with a root of a fixed-size
 * type, after the union of their types, which sizes the entry. */
static void emit_entries_runtime(struct emitter* em) {
    ebuf_put(
        &em->decls,
        "\n"
        "static uint8_t g_root_entry[G_ROOT_HEAD + G_SCHEMA_MAX + sizeof(union g_roots)] "
        "__attribute__((aligned(8)));\n"
        "\n"
        "/* A root whose entry holds fields or variants its type lacks keeps them\n"
        " * while the cell runs, in a Memory object of its own: the entry the root's\n"
        " * next commit puts, with the union of the entry's schema and the program's\n"
        " * and the value in the union's shape (docs/lang.md 3, \"A type that\n"
        " * changed\"). The walk's three schemas and its line are the runtime's. */\n"
        "struct g_kept {\n"
        "    int owns_fields;\n"
        "    int64_t old; /* retired by the first commit after discard */\n"
        "    uint64_t* top; /* working entry holder's allocation cursor, or NULL */\n"
        "    uint8_t* packed; /* current schema and live elements, prepared before opening the "
        "writer */\n"
        "    int64_t packed_handle;\n"
        "    uint32_t packed_cap, packed_len;\n"
        "    uint8_t* p;    /* 0: the root keeps nothing */\n"
        "    uint32_t len;  /* the entry's bytes */\n"
        "    uint32_t slen; /* the union's schema's */\n"
        "};\n"
        "static struct g_kept  g_kepts[G_ENTRIES];\n"
        "static struct schema g_sch_a;\n"
        "static struct schema g_sch_b;\n"
        "static struct schema g_sch_c;\n"
        "static char          g_why[SCHEMA_WHY_MAX];\n"
        "static uint8_t       g_union[SCHEMA_BYTES_MAX];\n"
        "\n"
        "static void g_entry_room(const char* key, uint32_t len, uint64_t size) {\n"
        "    if (size <= KVT_VALUE_MAX - G_ROOT_HEAD) return;\n"
        "    char text[80] = \"value and padded schema are \";\n"
        "    uint32_t i = sizeof \"value and padded schema are \" - 1, end = i;\n"
        "    do { text[end++] = '0' + size % 10; size /= 10; } while (size);\n"
        "    for (uint32_t j = end; i < --j; i++) {\n"
        "        char c = text[i]; text[i] = text[j]; text[j] = c;\n"
        "    }\n"
        "    memcpy(text + end, \" bytes: nothing committed\", sizeof \" bytes: nothing "
        "committed\");\n"
        "    g_root_fail_why(key, len, text);\n"
        "}\n"
        "\n"
        "/* The entry's value v, of from, which has what the program's to lacks:\n"
        " * the entry its next commit puts made in kept, of the union of the two\n"
        " * schemas, v converted into the union's shape; else why not. */\n"
        "static const char* g_kept_make(const char* key, const struct schema* from, const uint8_t* "
        "v,\n"
        "    uint32_t stored, const struct schema* to, struct g_kept* kept) {\n"
        "    uint8_t h[SHA256_SIZE];\n"
        "    int64_t ul = schema_union(from, to, g_union, sizeof g_union);\n"
        "    if (ul < 0) {\n"
        "        return g_other_form(\"its entry's form and the program's need a schema past 4096 "
        "bytes\");\n"
        "    }\n"
        "    if (schema_parse(&g_sch_c, g_union, (uint32_t)ul) != 0 || g_sch_c.nodes[1].var) {\n"
        "        G_FAIL(\"persist: the union of two schemas is no schema\\n\");\n"
        "    }\n"
        "    struct schema_conv msize;\n"
        "    int64_t r = schema_convert(from, v, stored, &g_sch_c, NULL, INT64_MAX, 0, key, g_why, "
        "&msize);\n"
        "    if (r == SCHEMA_E_UNKNOWN) return g_other_form(g_why);\n"
        "    if (r != 0) return \"its value cannot be retained\";\n"
        "    uint64_t size = msize.end;\n"
        "    uint64_t total = G_ROOT_HEAD + G_PAD8((uint64_t)ul) + size;\n"
        "    if (total > KVT_VALUE_MAX) {\n"
        "        return g_other_form(\n"
        "            \"its entry's form and the program's together are larger than an entry\");\n"
        "    }\n"
        "    int64_t  m = cell_mem_create(((g_sch_c.nodes[1].slices ? KVT_VALUE_MAX : total) + "
        "SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * "
        "SYS_PAGE_SIZE);\n"
        "    uint8_t* p = m < 0 ? (uint8_t*)0 : (uint8_t*)cell_mem_map(m, (void*)0);\n"
        "    if (p == 0) {\n"
        "        if (m >= 0) {\n"
        "            (void)cell_cap_drop(m); /* nothing kept holds it */\n"
        "        }\n"
        "        return \"no Memory is left to keep the fields this program does not know\";\n"
        "    }\n"
        "    sha256(g_union, (uint64_t)ul, h);\n"
        "    uint32_t at = g_entry_write(p, kept->owns_fields ? G_ROOT_OWNED : "
        "g_entry_versions[kept - g_kepts], G_ROOT_VALUE, (uint32_t)size, h, g_union, "
        "(uint32_t)ul);\n"
        "    int64_t converted = schema_convert(from, v, stored, &g_sch_c, p + at, "
        "size, 0, key, "
        "g_why,\n"
        "            (struct schema_conv*)0);\n"
        "    if (converted == SCHEMA_E_UNKNOWN) {\n"
        "        (void)cell_cap_drop(m);\n"
        "        return g_other_form(g_why); /* a kept link whose target changed type */\n"
        "    }\n"
        "    if (converted != 0) {\n"
        "        G_FAIL(\"persist: a value does not go into the union of its schema\\n\");\n"
        "    }\n"
        "    kept->p = p;\n"
        "    kept->len = (uint32_t)total;\n"
        "    kept->slen = (uint32_t)ul;\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* An entry of another schema than the program's: the one walk of\n"
        " * lib/schema.c. Its schema parsed and compared with the program's, the\n"
        " * value checked by its own, converted into place and checked by the\n"
        " * program's; what the program lacks kept. Else why not, and the entry is\n"
        " * as it was. */\n"
        "static const char* g_root_walk(const char* key, void* place, uint32_t size,\n"
        "    const uint8_t* schema, uint32_t slen, const struct kvt_entry* e, uint32_t s,\n"
        "    int (*check)(const uint8_t*, int64_t), struct g_kept* kept) {\n"
        "    const uint8_t* es = e->value + G_ROOT_HEAD;\n"
        "    uint8_t        h[SHA256_SIZE];\n"
        "    uint32_t       more;\n"
        "    uint32_t       stored;\n"
        "    sha256(es, s, h);\n"
        "    if (memcmp(h, e->value + 8, SHA256_SIZE) != 0) {\n"
        "        return \"its entry's schema hash is not its schema's\";\n"
        "    }\n"
        "    int64_t r = schema_parse(&g_sch_a, es, s);\n"
        "    if (r != 0) {\n"
        "        return \"its entry's schema cannot be read\";\n"
        "    }\n"
        "    if (schema_parse(&g_sch_b, schema, slen) != 0 || g_sch_b.nodes[1].size != size) {\n"
        "        G_FAIL(\"persist: the program's own schema is not its root's\\n\");\n"
        "    }\n"
        "    if (schema_compare(&g_sch_a, &g_sch_b, key, \"entry\", g_why, &more) != 0) {\n"
        "        return g_other_form(g_why);\n"
        "    }\n"
        "    memcpy(&stored, e->value + 4, 4);\n"
        "    if (g_sch_a.nodes[1].var\n"
        "        || stored != e->value_len - G_ROOT_HEAD - G_PAD8(s)) {\n"
        "        return \"its entry holds another size than its schema says\";\n"
        "    }\n"
        "    const uint8_t* v = es + G_PAD8(s);\n"
        "    if (schema_check(&g_sch_a, v, stored) != 0) {\n"
        "        return \"its entry is not a value of its type\";\n"
        "    }\n"
        "    memset(place, 0, size);\n"
        "    struct schema_conv converted;\n"
        "    uint64_t cap = kept->top ? KVT_VALUE_MAX - G_ROOT_HEAD - G_PAD8(slen) : size;\n"
        "    r = schema_convert(&g_sch_a, v, stored, &g_sch_b, place, cap, 0, key, g_why, "
        "&converted);\n"
        "    if (r == SCHEMA_E_UNKNOWN) {\n"
        "        return g_other_form(g_why);\n"
        "    }\n"
        "    if (r == SCHEMA_E_LIMIT) return g_other_form(\"its converted value exceeds its "
        "holder\");\n"
        "    if (r != 0 || !check(place, (int64_t)converted.end)) {\n"
        "        return \"its entry is not a value of its type\";\n"
        "    }\n"
        "    if (kept->top) *kept->top = (uintptr_t)place + G_PAD8(converted.end);\n"
        "    if (more & SCHEMA_MORE_FROM) {\n"
        "        return g_kept_make(key, &g_sch_a, v, stored, &g_sch_b, kept);\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* One root's entry into place: none is the root's zero value, which place\n"
        " * holds already; one of this version and kind, and of the program's\n"
        " * schema, is read as it is, its size the type's and its bytes a value of\n"
        " * it; one of another schema is walked. Else why not. */\n"
        "static const char* g_root_try(int64_t r, const char* key, uint32_t len, void* place,\n"
        "    uint32_t size, const uint8_t* type, const uint8_t* schema, uint32_t slen,\n"
        "    int (*check)(const uint8_t*, int64_t), struct g_kept* kept) {\n"
        "    struct kvt_entry e;\n"
        "    uint32_t         s;\n"
        "    int64_t          got = kvt_get(&g_table, r, (const uint8_t*)key, len, &e);\n"
        "    if (got == KV_E_NOTFOUND) {\n"
        "        return 0;\n"
        "    }\n"
        "    if (got < 0) {\n"
        "        return \"its entry cannot be read\";\n"
        "    }\n"
        "    kept->owns_fields = e.value_len >= G_ROOT_HEAD && e.value[0] == G_ROOT_OWNED;\n"
        "    if (g_discard && g_table.s == cell_store() && e.value_len >= G_ROOT_HEAD\n"
        "        && e.value[0] == G_ROOT_VERSION && e.value[1] == G_ROOT_OBJECT) {\n"
        "        uint32_t size_field;\n"
        "        uint64_t id[2];\n"
        "        memcpy(&size_field, e.value + 4, 4);\n"
        "        if (!g_entry_head(&e, G_ROOT_OBJECT, &s) && size_field == 16 &&\n"
        "            e.value_len == G_ROOT_HEAD + G_PAD8(s) + 16) {\n"
        "            memcpy(id, e.value + e.value_len - 16, sizeof id);\n"
        "            kept->old = g_previous(id);\n"
        "        }\n"
        "    }\n"
        "    const char* why = g_entry_head(&e, G_ROOT_VALUE, &s);\n"
        "    if (why != 0) {\n"
        "        return why;\n"
        "    }\n"
        "    if (memcmp(e.value + 8, type, 32) != 0) {\n"
        "        return g_root_walk(key, place, size, schema, slen, &e, s, check, kept);\n"
        "    }\n"
        "    if (s != slen || memcmp(e.value + G_ROOT_HEAD, schema, slen) != 0)\n"
        "        return \"its entry's schema hash is not its schema's\";\n"
        "    uint32_t       stored;\n"
        "    const uint8_t* v = e.value + G_ROOT_HEAD + G_PAD8(s);\n"
        "    memcpy(&stored, e.value + 4, 4);\n"
        "    if ((!kept->top && stored != size) || stored != e.value_len - G_ROOT_HEAD - "
        "G_PAD8(s)) {\n"
        "        return \"its entry holds another size\";\n"
        "    }\n"
        "    /* A table entry can begin at any byte. Check the aligned working copy. */\n"
        "    memcpy(place, v, stored);\n"
        "    if (!check(place, stored)) {\n"
        "        return \"its entry is not a value of its type\";\n"
        "    }\n"
        "    if (kept->top) *kept->top = (uintptr_t)place + G_PAD8(stored);\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* g_root_try, and where it says why not, the end of the cell with a line\n"
        " * that names the root; under a development start, for a reason that the\n"
        " * value is of another form, the root's zero value and g_root_warn's line.\n"
        " * tname is the root's type and source its definition, for that line. */\n"
        "static void g_root_read(int64_t r, const char* key, uint32_t len, void* place,\n"
        "    uint32_t size, const uint8_t* type, const uint8_t* schema, uint32_t slen,\n"
        "    int (*check)(const uint8_t*, int64_t), struct g_kept* kept, const char* tname,\n"
        "    const char* source) {\n"
        "    g_form = 0;\n"
        "    const char* why = g_root_try(r, key, len, place, size, type, schema, slen, check, "
        "kept);\n"
        "    if (why == 0) {\n"
        "        return;\n"
        "    }\n"
        "    if (g_discard && g_form && kept->owns_fields)\n"
        "        G_ROOT_FAIL(key, len, \"cannot discard a document with owned fields\");\n"
        "    if (!g_discard || !g_form) {\n"
        "        g_root_fail_why(key, len, why);\n"
        "    }\n"
        "    memset(place, 0, size);\n"
        "    if (kept->top) *kept->top = (uintptr_t)place + G_PAD8(size);\n"
        "    kept->p = 0;\n"
        "    g_root_warn(key, len, tname, source, why);\n"
        "}\n"
        "\n"
        "/* A root about to be committed: a value its read takes back, else the\n"
        " * cell ends before the commit's writer is opened; one that keeps fields\n"
        " * its program does not know has its value converted over them, and the\n"
        " * whole checked, so that a kept link the program's changes left on no\n"
        " * value ends it here too. */\n"
        "static __attribute__((unused)) void g_commit_check(\n"
        "    const char* key, uint32_t len, const void* place, uint32_t size,\n"
        "    int (*check)(const uint8_t*, int64_t), const uint8_t* type, const uint8_t* schema, "
        "uint32_t slen,\n"
        "    struct g_kept* kept) {\n"
        "    if (kept->top) {\n"
        "        uint64_t used = *kept->top - (uintptr_t)place, live;\n"
        "        if (used > SYS_DATA_STACK_SIZE - 8 || schema_parse(&g_sch_a, schema, slen) ||\n"
        "            g_holder_check(&g_sch_a, place, used, size, &live))\n"
        "            G_ROOT_FAIL(key, len, \"invalid slice holder: nothing committed\");\n"
        "        if (kept->p) {\n"
        "            size = (uint32_t)used; /* the union below sets the durable size */\n"
        "        } else {\n"
        "            struct schema_conv m;\n"
        "            if (schema_convert(&g_sch_a, place, used, &g_sch_a, NULL, INT64_MAX, 0, key, "
        "g_why, &m))\n"
        "                G_ROOT_FAIL(key, len, \"invalid entry: nothing committed\");\n"
        "            g_entry_room(key, len, G_PAD8(slen) + m.end);\n"
        "            size = (uint32_t)m.end;\n"
        "            uint32_t at = G_ROOT_HEAD + G_PAD8(slen);\n"
        "            if (kept->packed_cap < at + size) {\n"
        "                if (kept->packed) cell_assert(cell_cap_drop(kept->packed_handle) == 0);\n"
        "                kept->packed = g_root_memory(at + size, &kept->packed_handle);\n"
        "                if (!kept->packed) G_ROOT_FAIL(key, len, \"no Memory for packed "
        "entry\");\n"
        "                kept->packed_cap = (at + size + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * "
        "SYS_PAGE_SIZE;\n"
        "            }\n"
        "            g_entry_write(kept->packed, g_entry_versions[kept - g_kepts], G_ROOT_VALUE,\n"
        "                          size, type, schema, slen);\n"
        "            memset(kept->packed + at, 0, size);\n"
        "            if (schema_convert(&g_sch_a, place, used, &g_sch_a, kept->packed + at, size,\n"
        "                               0, key, g_why, NULL))\n"
        "                G_ROOT_FAIL(key, len, \"cannot pack entry\");\n"
        "            kept->packed_len = at + size;\n"
        "            place = kept->packed + at;\n"
        "        }\n"
        "    }\n"
        "    if (!(kept->top && kept->p) && !check((const uint8_t*)place, size)) {\n"
        "        G_ROOT_FAIL(key, len, \"a link in it lands on no value of its type: nothing "
        "committed\");\n"
        "    }\n"
        "    if (kept->p == 0) {\n"
        "        return;\n"
        "    }\n"
        "    uint8_t* kv = kept->p + G_ROOT_HEAD + G_PAD8(kept->slen);\n"
        "    if (schema_parse(&g_sch_a, schema, slen) != 0\n"
        "        || schema_parse(&g_sch_b, kept->p + G_ROOT_HEAD, kept->slen) != 0) {\n"
        "        G_FAIL(\"persist: invalid retained schema\\n\");\n"
        "    }\n"
        "    if (g_sch_b.nodes[1].slices) {\n"
        "        uint32_t head = G_ROOT_HEAD + G_PAD8(kept->slen);\n"
        "        uint32_t old = kept->len - head;\n"
        "        struct schema_conv m;\n"
        "        /* The temporary holds the old value and the replacement elements. An\n"
        "         * overlay that fits can append at most one entry of live elements. */\n"
        "        uint64_t work = old + (uint64_t)KVT_VALUE_MAX;\n"
        "        int64_t h;\n"
        "        uint8_t* tmp = g_root_memory(work, &h);\n"
        "        if (!tmp) G_ROOT_FAIL(key, len, \"no Memory for retained entry\");\n"
        "        memcpy(tmp, kv, old);\n"
        "        int64_t r = schema_overlay_size(&g_sch_a, place, size, &g_sch_b, kv, key, "
        "g_why);\n"
        "        if (r == SCHEMA_E_OWNER) G_ROOT_FAIL(key, len, \"edit would discard a kept object "
        "field\");\n"
        "        if (r < 0) G_ROOT_FAIL(key, len, \"cannot measure retained entry\");\n"
        "        g_entry_room(key, len, (uint64_t)r + G_PAD8(kept->slen));\n"
        "        uint32_t n = (uint32_t)r;\n"
        "        r = schema_convert_tail(&g_sch_a, place, size, &g_sch_b, tmp, work, old,\n"
        "                                SCHEMA_KEEP_OWNERS, key, g_why, &m);\n"
        "        if (r == SCHEMA_E_OWNER) G_ROOT_FAIL(key, len, \"edit would discard a kept object "
        "field\");\n"
        "        if (r) G_ROOT_FAIL(key, len, \"cannot overlay retained entry\");\n"
        "        memset(kv, 0, n);\n"
        "        r = schema_convert(&g_sch_b, tmp, work, &g_sch_b, kv, n, 0, key, g_why, &m);\n"
        "        if (r || m.end != n || schema_check(&g_sch_b, kv, n)) G_ROOT_FAIL(key, len, "
        "\"invalid retained "
        "value\");\n"
        "        /* Structural schemas cannot distinguish nominal G link targets. Check\n"
        "         * the program's own packed projection before committing the union. */\n"
        "        if (kept->top && g_sch_a.nodes[1].link) {\n"
        "            memset(tmp, 0, g_sch_a.nodes[1].size);\n"
        "            r = schema_convert(&g_sch_a, place, size, &g_sch_a, tmp, work, 0, key, g_why, "
        "&m);\n"
        "            if (r || !check(tmp, m.end)) G_ROOT_FAIL(key, len, \"invalid link: nothing "
        "committed\");\n"
        "        }\n"
        "        cell_assert(cell_cap_drop(h) == 0);\n"
        "        memcpy(kept->p + 4, &n, 4);\n"
        "        kept->len = head + n;\n"
        "        return;\n"
        "    }\n"
        "    int64_t r = schema_convert(&g_sch_a, (const uint8_t*)place, size, &g_sch_b, kv,\n"
        "            g_sch_b.nodes[1].size, SCHEMA_KEEP_OWNERS, key, g_why, NULL);\n"
        "    if (r == SCHEMA_E_OWNER)\n"
        "        G_ROOT_FAIL(key, len, \"edit would discard a kept object field\");\n"
        "    if (r != 0) G_FAIL(\"persist: a value does not go into the form its entry "
        "keeps\\n\");\n"
        "    if (schema_check(&g_sch_b, kv, g_sch_b.nodes[1].size) != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"a field this program does not know links to what it \"\n"
        "            \"changed: nothing committed\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The root's entry put in w: its own schema and value, or what it keeps,\n"
        " * which g_commit_check brought up to its value. */\n"
        "static __attribute__((unused)) void g_commit_put(int64_t w, const char* key, uint32_t "
        "len,\n"
        "    const void* place, uint32_t size, const uint8_t* type, const uint8_t* schema,\n"
        "    uint32_t slen, struct g_kept* kept) {\n"
        "    g_retire(&kept->old);\n"
        "    const uint8_t* b = kept->p;\n"
        "    uint32_t       n = kept->len;\n"
        "    if (!b && kept->packed) { b = kept->packed; n = kept->packed_len; }\n"
        "    if (b == 0) {\n"
        "        uint32_t at = g_entry_write(g_root_entry, g_entry_versions[kept - g_kepts], "
        "G_ROOT_VALUE, size, type, schema, "
        "slen);\n"
        "        memcpy(g_root_entry + at, place, size);\n"
        "        b = g_root_entry;\n"
        "        n = at + size;\n"
        "    }\n"
        "    int64_t e = kvt_put(&g_table, w, (const uint8_t*)key, len, b, n);\n"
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
        " * mapped. Its header: the version, a zero byte, the schema's length, the\n"
        " * value's offset, the schema hash, the id of the store whose table names\n"
        " * the object, eight zero bytes; then the schema, and the value at the\n"
        " * offset, G_OBJ_OFF of the schema's length. */\n"
        "#define G_OBJ_HEAD    64\n"
        "#define G_OBJ_VERSION 2\n"
        "#define G_OBJ_OFF(s)  (G_OBJ_HEAD + (((s) + 63u) & ~63u))\n"
        "#define G_OBJ_SLOTS   ((SYS_SPACE_SLOTS - KV_BLOCKS_MAX - G_CHILD_SLOTS) / G_OBJECTS)\n"
        "_Static_assert(G_OBJECTS <= CELL_RUNS_MAX / 2 && G_OBJECTS < SYS_TX_SPACES_MAX,\n"
        "    \"leave runs for field handles, and one COMMIT holds the roots with the store\");\n"
        "struct g_obj {\n"
        "    int owns_fields;\n"
        "    int64_t old; /* retired with the entry that supersedes it */\n"
        "    int64_t  handle;\n"
        "    uint64_t id[2];\n"
        "    uint8_t* base;     /* its run's first byte, the header's */\n"
        "    uint32_t split;    /* writable row region of a slice buffer in this run */\n"
        "    uint32_t off;      /* where its value begins */\n"
        "    uint64_t room;     /* mapped run capacity, excluding the guard */\n"
        "    uint8_t  publish;  /* validated startup replacement or new root */\n"
        "    uint8_t  found;    /* the table names one */\n"
        "    uint8_t  other;    /* of another schema hash than the program's */\n"
        "    uint8_t  dropped;  /* a development start's: a new object, its entry put at a commit "
        "*/\n"
        "    uint8_t  hash[32]; /* its entry's schema hash */\n"
        "};\n"
        "static struct g_obj  g_objs[G_OBJECTS];\n"
        "static uint8_t       g_obj_entry[G_ROOT_HEAD + G_SCHEMA_MAX + 16] "
        "__attribute__((aligned(8)));\n"
        "static struct schema g_sch_o;\n"
        "static struct schema g_sch_p;\n"
        "static char          g_owhy[SCHEMA_WHY_MAX];\n"
        "/* Object kind 2 adds this descriptor immediately before the value. Offsets\n"
        " * are relative to the buffer, independent of the run's virtual address. */\n"
        "struct g_arena { uint32_t split, used; uint64_t allocated; };\n"
        "_Static_assert(sizeof(struct g_arena) == 16, \"stored slice arena\");\n"
        "static struct g_arena* g_arena(uint8_t* value) { return (struct g_arena*)value - 1; }\n"
        "#ifdef G_SLICE_OBJECTS\n"
        "static struct g_obj* g_holder_object(const void* p) {\n"
        "    uintptr_t addr = (uintptr_t)p;\n"
        "    for (uint32_t i = 0; i < G_OBJECTS; i++) {\n"
        "        struct g_obj* o = &g_objs[i];\n"
        "        if (g_obj_sliced[i] && o->base && addr >= (uintptr_t)o->base + o->off\n"
        "            && addr - (uintptr_t)o->base < o->room) return o;\n"
        "    }\n"
        "    G_FAIL(\"slice holder outside object run\\n\");\n"
        "}\n"
        "static uint64_t g_obj_rows_room(const void* p) {\n"
        "    struct g_obj* o = g_holder_object(p);\n"
        "    cell_assert(p == o->base + o->off);\n"
        "    return o->split - 8;\n"
        "}\n"
        "static uintptr_t g_obj_slice_alloc(const void* field, uint64_t bytes) {\n"
        "    struct g_obj* o = g_holder_object(field);\n"
        "    uint8_t* value = o->base + o->off;\n"
        "    struct g_arena* a = g_arena(value);\n"
        "    if (!a->used) a->split = o->split;\n"
        "    uint64_t at = (uint64_t)a->split + a->used, limit = o->room - o->off;\n"
        "    cell_assert((uintptr_t)field - (uintptr_t)value < a->split);\n"
        "    if (at > limit || bytes > limit - at) G_FAIL(\"slice data past object run\\n\");\n"
        "    a->used += (uint32_t)((bytes + 7) & ~UINT64_C(7));\n"
        "    a->allocated += bytes;\n"
        "    return (uintptr_t)value + at;\n"
        "}\n"
        "#endif\n"
        "static int g_arena_check(const struct schema* schema, const uint8_t* value,\n"
        "                         uint64_t extent, uint64_t room, uint64_t* live) {\n"
        "    const struct g_arena* a = (const struct g_arena*)value - 1;\n"
        "    if (a->split < 8 || a->split % 8 || a->used % 8 || a->allocated > a->used\n"
        "        || (a->used && (a->split > room || a->used > room - a->split))) return 0;\n"
        "    uint64_t end = (uint64_t)a->split + a->used;\n"
        "    if (a->used && end > extent) return 0;\n"
        "    if (!a->used && end > extent) end = extent;\n"
        "    if (end > room) end = room;\n"
        "    return !g_holder_check(schema, value, end, a->split, live) && *live <= "
        "a->allocated;\n"
        "}\n"
        "static int g_arena_valid(const struct schema* schema, const uint8_t* base, uint32_t off,\n"
        "                         uint64_t extent, uint64_t room) {\n"
        "    uint64_t live, dead;\n"
        "    memcpy(&dead, base + 56, 8);\n"
        "    const struct g_arena* a = (const struct g_arena*)(base + off) - 1;\n"
        "    return g_arena_check(schema, base + off, extent - off, room - off, &live)\n"
        "        && dead == a->allocated - live;\n"
        "}\n"
        "static __attribute__((unused)) void g_obj_check_slices(uint32_t i, const char* key, "
        "uint32_t len,\n"
        "                               const uint8_t* schema, uint32_t slen) {\n"
        "    struct g_obj* o = &g_objs[i];\n"
        "    uint64_t live;\n"
        "    uint8_t* value = o->base + o->off;\n"
        "    if (schema_parse(&g_sch_p, schema, slen) ||\n"
        "        !g_arena_check(&g_sch_p, value, o->room - o->off, o->room - o->off, &live))\n"
        "        G_ROOT_FAIL(key, len, \"invalid slice extent: nothing committed\");\n"
        "    uint64_t dead = g_arena(value)->allocated - live;\n"
        "    memcpy(o->base + 56, &dead, 8);\n"
        "}\n"
        "\n"
        "/* Object i's entry, read before main: its id, when the table names one,\n"
        " * and whether its schema is another than the program's; else why not. */\n"
        "static const char* g_obj_try_read(\n"
        "    int64_t r, uint32_t i, const char* key, uint32_t len, const uint8_t* type) {\n"
        "    struct kvt_entry e;\n"
        "    uint32_t         s;\n"
        "    uint32_t         size;\n"
        "    int64_t          got = kvt_get(&g_table, r, (const uint8_t*)key, len, &e);\n"
        "    if (got == KV_E_NOTFOUND) {\n"
        "        return 0;\n"
        "    }\n"
        "    if (got < 0) {\n"
        "        return \"its entry cannot be read\";\n"
        "    }\n"
        "    g_objs[i].owns_fields = e.value_len >= G_ROOT_HEAD && e.value[0] == G_ROOT_OWNED;\n"
        "    const char* why = g_entry_head(&e, G_ROOT_OBJECT, &s);\n"
        "    if (why != 0) {\n"
        "        return why;\n"
        "    }\n"
        "    memcpy(&size, e.value + 4, 4);\n"
        "    if (size != 16 || e.value_len != G_ROOT_HEAD + G_PAD8(s) + 16) {\n"
        "        return \"its entry's object id is not 16 bytes\";\n"
        "    }\n"
        "    memcpy(g_objs[i].id, e.value + G_ROOT_HEAD + G_PAD8(s), 16);\n"
        "    memcpy(g_objs[i].hash, e.value + 8, 32);\n"
        "    g_objs[i].found = 1;\n"
        "    g_objs[i].other = memcmp(e.value + 8, type, 32) != 0;\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* A root whose object the start cannot read, why: the end of the cell, or\n"
        " * under a development start, for a reason that it is of another form, a\n"
        " * new, empty object for it, whose entry the root's next commit puts, so\n"
        " * that the entry stays as it was until then, and g_root_warn's line. */\n"
        "static void g_obj_drop_root(uint32_t i, const char* key, uint32_t len, const char* why,\n"
        "    const char* tname, const char* source) {\n"
        "    if (g_discard && g_form && g_objs[i].owns_fields)\n"
        "        G_ROOT_FAIL(key, len, \"cannot discard a document with owned fields\");\n"
        "    if (!g_discard || !g_form) {\n"
        "        g_root_fail_why(key, len, why);\n"
        "    }\n"
        "    g_objs[i].found = 0;\n"
        "    g_objs[i].other = 0;\n"
        "    g_objs[i].dropped = 1;\n"
        "    g_objs[i].handle = 0;\n"
        "    g_root_warn(key, len, tname, source, why);\n"
        "}\n"
        "\n"
        "static void g_obj_read(int64_t r, uint32_t i, const char* key, uint32_t len,\n"
        "    const uint8_t* type, const char* tname, const char* source) {\n"
        "    g_form = 0;\n"
        "    const char* why = g_obj_try_read(r, i, key, len, type);\n"
        "    if (why != 0) {\n"
        "        g_obj_drop_root(i, key, len, why, tname, source);\n"
        "    }\n"
        "}\n"
        "\n"
        "/* An object's header at b, of this version and this table, its schema\n"
        " * inside its block 0, its length at *s; else why not. */\n"
        "static const char* g_obj_head(const uint8_t* b, uint32_t* s, const uint64_t* owner) {\n"
        "    uint64_t store[2];\n"
        "    uint64_t zero;\n"
        "    uint32_t off;\n"
        "    *s = (uint32_t)b[2] | (uint32_t)b[3] << 8;\n"
        "    memcpy(&off, b + 4, 4);\n"
        "    memcpy(&zero, b + 56, 8);\n"
        "    if (b[0] == 1) { /* before the schema (docs/store.md) */\n"
        "        return g_other_form(\"its object is of version 1, which this program does not "
        "read\");\n"
        "    }\n"
        "    if (b[0] != G_OBJ_VERSION) {\n"
        "        return \"its object's version is none a program writes\";\n"
        "    }\n"
        "    if ((b[1] != 0 && b[1] != 2) || (b[1] == 0 && zero != 0) || *s == 0 || *s > "
        "SCHEMA_BYTES_MAX || off != G_OBJ_OFF(*s) + (b[1] == 2 ? 16u : 0u)) {\n"
        "        return \"its object's header is not one of this version\";\n"
        "    }\n"
        "    if (owner == NULL) { cell_store_id(store); owner = store; }\n"
        "    if (memcmp(b + 40, owner, 16) != 0) {\n"
        "        return \"its object is another table's, a fork's or another Garden's\";\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* An object's header and schema at b, the root's own. */\n"
        "static void g_obj_header(uint8_t* b, const uint8_t* type, const uint8_t* schema, uint32_t "
        "slen, int sliced) {\n"
        "    uint64_t store[2];\n"
        "    uint32_t off = G_OBJ_OFF(slen) + (sliced ? 16u : 0u);\n"
        "    cell_store_id(store);\n"
        "    memset(b, 0, off);\n"
        "    b[0] = G_OBJ_VERSION;\n"
        "    b[1] = sliced ? 2 : 0;\n"
        "    b[2] = (uint8_t)slen;\n"
        "    b[3] = (uint8_t)(slen >> 8);\n"
        "    memcpy(b + 4, &off, 4);\n"
        "    memcpy(b + 8, type, 32);\n"
        "    memcpy(b + 40, store, 16);\n"
        "    memcpy(b + G_OBJ_HEAD, schema, slen);\n"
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
        "        G_ROOT_FAIL(key, len, \"Bedrock refused the map of its object\");\n"
        "    }\n"
        "    g_objs[i].base = (uint8_t*)(uintptr_t)va;\n"
        "    g_objs[i].room = (G_OBJ_SLOTS - guard) * SYS_BLOCK_SIZE;\n"
        "}\n"
        "\n"
        "/* An object the table names, of the program's schema: opened by its id\n"
        " * through the table, which owns it, unless a rewrite at this start made\n"
        " * it, and mapped, its header and its\n"
        " * value's extent checked, nothing more (docs/lang.md 3, \"What an object is\n"
        " * trusted with\"). */\n"
        "static void g_obj_open(\n"
        "    uint32_t i, const char* key, uint32_t len, const char* name, uint32_t name_len,\n"
        "    const uint8_t* type, const uint8_t* schema, uint32_t slen, uint64_t guard, int "
        "(*fits)(const void*, "
        "int64_t)) {\n"
        "    struct g_obj*         o = &g_objs[i];\n"
        "    struct sys_space_info info;\n"
        "    if (o->handle == 0) {\n"
        "        o->handle = cell_space_open(cell_store_handle(), o->id);\n"
        "    }\n"
        "    if (o->handle == SYS_E_INVALID) {\n"
        "        G_ROOT_FAIL(key, len, \"its object is not on this machine\");\n"
        "    }\n"
        "    if (o->handle < 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its object cannot be opened\");\n"
        "    }\n"
        "    g_obj_map(i, key, len, name, name_len, guard, &info);\n"
        "    uint32_t    s;\n"
        "    const char* why = g_obj_head(o->base, &s, NULL);\n"
        "    if (why != 0) {\n"
        "        g_root_fail_why(key, len, why);\n"
        "    }\n"
        "    if (s != slen || memcmp(o->base + 8, type, 32) != 0 || memcmp(o->base + G_OBJ_HEAD, "
        "schema, s) || (o->base[1] == 2) != g_obj_sliced[i]) {\n"
        "        G_ROOT_FAIL(key, len, \"its object holds another type than its entry says\");\n"
        "    }\n"
        "    o->off = G_OBJ_OFF(slen) + (g_obj_sliced[i] ? 16u : 0u);\n"
        "    if (g_obj_sliced[i] && (schema_parse(&g_sch_p, schema, slen) ||\n"
        "        !g_arena_valid(&g_sch_p, o->base, o->off, info.blocks * SYS_BLOCK_SIZE, "
        "o->room)))\n"
        "        G_ROOT_FAIL(key, len, \"invalid stored slice extent or dead-byte count\");\n"
        "    if (g_obj_sliced[i]) {\n"
        "        const uint8_t* value = o->base + o->off;\n"
        "        o->split = ((const struct g_arena*)value - 1)->split;\n"
        "        if (o->split > o->room - o->off) {\n"
        "            /* An empty tail can move when other roots shrink the run. */\n"
        "            uint64_t rows = 8 + *(const uint64_t*)value * "
        "g_sch_p.nodes[g_sch_p.nodes[1].child].size;\n"
        "            o->split = (uint32_t)(o->room / 2 - o->off);\n"
        "            if (rows > o->split) o->split = (uint32_t)G_PAD8(rows);\n"
        "        }\n"
        "    }\n"
        "    if (!fits(o->base + o->off, (int64_t)(info.blocks * SYS_BLOCK_SIZE) - o->off)) {\n"
        "        G_ROOT_FAIL(key, len, \"its object's lengths run past its blocks\");\n"
        "    }\n"
        "    /* A space larger than the run is fine while the value fits the run:\n"
        "     * the blocks past it are never mapped. */\n"
        "    if (info.blocks > G_OBJ_SLOTS - guard\n"
        "        && !fits(o->base + o->off, (int64_t)((G_OBJ_SLOTS - guard) * SYS_BLOCK_SIZE) - "
        "o->off)) {\n"
        "        G_ROOT_FAIL(key, len, \"its value is larger than its run of the space slots\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* Object i's entry put in the writer w and its space among the commit's. */\n"
        "static void g_obj_put(int64_t w, uint32_t i, const char* key, uint32_t len,\n"
        "    const uint8_t* type, const uint8_t* schema, uint32_t slen) {\n"
        "    g_retire(&g_objs[i].old);\n"
        "    uint32_t at = g_entry_write(g_obj_entry, g_object_versions[i], G_ROOT_OBJECT, 16, "
        "type, schema, slen);\n"
        "    memcpy(g_obj_entry + at, g_objs[i].id, 16);\n"
        "    int64_t e = kvt_put(&g_table, w, (const uint8_t*)key, len, g_obj_entry, at + 16);\n"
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
        "/* The writer that publishes the prepared roots, or the end of the cell,\n"
        " * naming the first root that needs one. */\n"
        "static int64_t g_obj_begin(const char* key, uint32_t len) {\n"
        "    int64_t w = g_table_begin();\n"
        "    if (w == KV_E_READONLY) {\n"
        "        G_ROOT_FAIL(key, len, \"the store is mapped without WRITE, so its object cannot "
        "be made\");\n"
        "    }\n"
        "    if (w == KV_E_INVALID) {\n"
        "        G_ROOT_FAIL(key, len, \"root 0 of the store is no tree and cannot become one, so "
        "its object cannot be made\");\n"
        "    }\n"
        "    if (w != KV_WRITER) {\n"
        "        G_ROOT_FAIL(key, len, \"the table's writer did not open, so its object cannot be "
        "made\");\n"
        "    }\n"
        "    return w;\n"
        "}\n"
        "\n"
        "/* A new space of blocks blocks for object i, its id in i's, or the end of\n"
        " * the cell. */\n"
        "static void g_obj_create(uint32_t i, const char* key, uint32_t len, uint64_t blocks) {\n"
        "    g_objs[i].handle = cell_space_create(cell_store_handle(), blocks, 0, g_objs[i].id);\n"
        "    if (g_objs[i].handle == SYS_E_FULL) {\n"
        "        G_ROOT_FAIL(key, len, \"the store has no room for its object\");\n"
        "    }\n"
        "    if (g_objs[i].handle < 0) {\n"
        "        G_ROOT_FAIL(key, len, \"Bedrock refused to make its object\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* An object for a root the table names none for: made, mapped, its header\n"
        " * written and its entry staged. The publishing commit holds the object, so\n"
        " * that the two reach the drive in one flush. Its value is zero bytes, its\n"
        " * type's empty value (docs/lang.md 3, \"Zero values\"). A root a development\n"
        " * start dropped gets its object with put 0: its old entry stays until the\n"
        " * root's commit puts the new one. The object is made under the table,\n"
        " * new until a commit names it, so that one no commit names, a start's\n"
        " * that ends before its commit, is gone with the cell (docs/store_plan.md\n"
        " * 13). */\n"
        "static void g_obj_make(uint32_t i, const char* key, uint32_t len, const char* "
        "name,\n"
        "    uint32_t name_len, const uint8_t* type, const uint8_t* schema, uint32_t slen,\n"
        "    uint64_t guard, _Bool put) {\n"
        "    struct sys_space_info info;\n"
        "    g_obj_create(i, key, len, 1);\n"
        "    g_obj_map(i, key, len, name, name_len, guard, &info);\n"
        "    struct g_obj* o = &g_objs[i];\n"
        "    g_obj_header(o->base, type, schema, slen, g_obj_sliced[i]);\n"
        "    o->off = G_OBJ_OFF(slen) + (g_obj_sliced[i] ? 16u : 0u);\n"
        "    if (g_obj_sliced[i])\n"
        "        o->split = g_arena(o->base + o->off)->split = (uint32_t)(o->room / 2) - o->off;\n"
        "    g_objs[i].publish = put;\n"
        "}\n"
        "\n"
        "/* Blocks [0, blocks) of the space of handle at slots of their own, which\n"
        " * are not a run. Bedrock keeps a handle's windows until the handle is dropped\n"
        " * and maps a block once per handle, so a mapping of these is the handle's\n"
        " * only one and ends with it (cell_space_close). 0 and why when the slots\n"
        " * or Bedrock refuse. */\n"
        "static uint8_t* g_obj_window(\n"
        "    int64_t handle, uint64_t blocks, struct sys_space_info* info, const char** why, int "
        "snapshot) {\n"
        "    uint64_t va = cell_space_reserve(handle, blocks);\n"
        "    if (va == 0) {\n"
        "        *why = g_other_form(\n"
        "            \"its object and its rewrite need more of the space slots than are free\");\n"
        "        return (uint8_t*)0;\n"
        "    }\n"
        "    if ((snapshot ? cell_space_snapshot_at : cell_space_map_at)(handle, 0, blocks, va, "
        "info) < 0) {\n"
        "        *why = \"Bedrock refused the map of its object\";\n"
        "        return (uint8_t*)0;\n"
        "    }\n"
        "    return (uint8_t*)(uintptr_t)va;\n"
        "}\n"
        "\n"
        "static void g_obj_num(uint64_t v) {\n"
        "    char     d[20];\n"
        "    uint32_t n = 0;\n"
        "    do { /* Bound: 20 digits */\n"
        "        d[n++] = (char)('0' + v % 10);\n"
        "        v /= 10;\n"
        "    } while (v != 0);\n"
        "    for (uint32_t k = 0; k < n; k++) { /* Bound: 20 */\n"
        "        g_write(&d[n - 1 - k], 1);\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The space with id opened, or why not, a negative handle. */\n"
        "static int64_t g_obj_open_id(int64_t owner, const uint64_t id[2], const char** why) {\n"
        "    int64_t h = cell_space_open(owner, id);\n"
        "    /* Decision: a development start drops an object of another form that is\n"
        "     * not on this machine, as it does one it cannot convert */\n"
        "    *why = h == SYS_E_INVALID ? g_other_form(\"its object is not on this machine\")\n"
        "         : h < 0              ? \"its object cannot be opened\"\n"
        "                              : (const char*)0;\n"
        "    return h;\n"
        "}\n"
        "\n"
        "static void g_obj_drop(const char* key, uint32_t len, int64_t h) {\n"
        "    if (cell_space_close(h) != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"a handle of its object does not close\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The old object's handle closed, and why the rewrite gave up. */\n"
        "static const char* g_obj_give_up(const char* key, uint32_t len, int64_t old, const char* "
        "why) {\n"
        "    g_obj_drop(key, len, old);\n"
        "    return why;\n"
        "}\n"
        "\n"
        "/* A bound object of the same shape is a byte copy, including its links. */\n"
        "static int64_t g_obj_copy(int copy, const uint8_t* v, uint64_t n,\n"
        "    uint8_t* out, uint64_t cap, uint64_t split, const char* key, struct schema_conv* m) "
        "{\n"
        "    if (!copy) return schema_convert_tail(&g_sch_o, v, n, &g_sch_p, out, cap, split,\n"
        "        SCHEMA_LOOSE, key, g_owhy, m);\n"
        "    if (n > cap) return SCHEMA_E_LIMIT;\n"
        "    m->end = n;\n"
        "    if (out && g_sch_o.nodes[1].slices) {\n"
        "        const struct g_arena* a = (const struct g_arena*)v - 1;\n"
        "        int64_t rows = schema_value_prefix(&g_sch_o, v, n, 1);\n"
        "        cell_assert(rows >= 8 && (uint64_t)rows <= n);\n"
        "        memcpy(out, v, (size_t)rows);\n"
        "        if (a->used) memcpy(out + a->split, v + a->split, a->used);\n"
        "    } else if (out) memcpy(out, v, (size_t)n);\n"
        "    return 0;\n"
        "}\n"
        "/* An object of another schema than the program's (docs/lang.md 3, \"A root\n"
        " * that is an object\"), rewritten before any root's run takes the space\n"
        " * slots: its source mapped at slots of its own, its schema compared\n"
        " * with the program's, the value measured in the program's shape, a new\n"
        " * object of as many blocks made and mapped the same way, its header written\n"
        " * and the value converted into it. Its entry is staged and the publishing commit\n"
        " * holds the new space too, so that a start that ends before it finds the\n"
        " * old object whole. One of a later form, or one the comparison refuses,\n"
        " * ends the cell: it cannot be read in place, and a copy into the program's\n"
        " * shape would drop what the program does not know. The replacing commit\n"
        " * retires an old object with provenance. The mappings go with their handles,\n"
        " * the new space's after a second handle of it is open, which keeps its\n"
        " * writes and which the run of the start maps. Where the old object cannot\n"
        " * be read as one of the program's form, why not, its handle closed. */\n"
        "static const char* g_obj_rewrite(const uint64_t* source_id, "
        "uint32_t i, const "
        "char* key, uint32_t len,\n"
        "    const uint8_t* type, const uint8_t* schema, uint32_t slen) {\n"
        "    struct g_obj*         o = &g_objs[i];\n"
        "    struct sys_space_info info;\n"
        "    struct schema_conv    m = {0};\n"
        "    uint8_t               h[SHA256_SIZE];\n"
        "    uint32_t              more;\n"
        "    uint64_t              t0 = cell_ticks();\n"
        "    const char*           why;\n"
        "    int64_t owner = source_id ? (int64_t)g_boot->binding : cell_store_handle();\n"
        "    int64_t               old = g_obj_open_id(owner, o->id, &why);\n"
        "    if (why != 0) {\n"
        "        return why;\n"
        "    }\n"
        "    uint64_t blocks = 1;\n"
        "    const uint8_t* ob = g_obj_window(old, blocks, &info, &why, source_id != NULL);\n"
        "    if (ob == 0) {\n"
        "        return g_obj_give_up(key, len, old, why);\n"
        "    }\n"
        "    uint32_t s;\n"
        "    why = g_obj_head(ob, &s, source_id);\n"
        "    if (why != 0) {\n"
        "        return g_obj_give_up(key, len, old, why);\n"
        "    }\n"
        "    _Bool retire = !source_id && (info.flags & SYS_SPACE_DELETABLE);\n"
        "    uint32_t ooff = G_OBJ_OFF(s) + (ob[1] == 2 ? 16u : 0u);\n"
        "    sha256(ob + G_OBJ_HEAD, s, h);\n"
        "    if (memcmp(h, ob + 8, SHA256_SIZE) != 0) {\n"
        "        return g_obj_give_up(key, len, old, \"its object's schema hash is not its "
        "schema's\");\n"
        "    }\n"
        "    if (memcmp(ob + 8, o->hash, SHA256_SIZE) != 0) {\n"
        "        return g_obj_give_up(key, len, old, \"its entry and its object hold two "
        "schemas\");\n"
        "    }\n"
        "    int64_t r = schema_parse(&g_sch_o, ob + G_OBJ_HEAD, s);\n"
        "    if (r != 0) {\n"
        "        return g_obj_give_up(key, len, old, \"its object's schema cannot be read\");\n"
        "    }\n"
        "    if (schema_parse(&g_sch_p, schema, slen) != 0) {\n"
        "        G_FAIL(\"persist: the program's own schema cannot be read\\n\");\n"
        "    }\n"
        "    if (schema_compare(&g_sch_o, &g_sch_p, key, \"object\", g_owhy, &more) != 0) {\n"
        "        return g_obj_give_up(key, len, old, g_other_form(g_owhy));\n"
        "    }\n"
        "    if (more & SCHEMA_MORE_FROM) {\n"
        "        return g_obj_give_up(\n"
        "            key, len, old, g_other_form(\"its object is of a later form than this "
        "program's\"));\n"
        "    }\n"
        "    /* the measure, bounded by the root's run, where the new object is\n"
        "     * mapped at the start: no value larger is read at all */\n"
        "    const uint64_t generation = info.generation;\n"
        "    const int sliced_old = ob[1] == 2, sliced_new = g_obj_sliced[i];\n"
        "    if (sliced_old != g_sch_o.nodes[1].slices || (sliced_old && g_sch_o.nodes[1].kind != "
        "SCHEMA_BUF))\n"
        "        return g_obj_give_up(key, len, old, \"its object kind does not match its "
        "schema\");\n"
        "    const int copy = source_id && !o->other;\n"
        "    uint64_t n;\n"
        "    for (;;) { /* Each pass maps through the next tag, length or end, bounded by schema "
        "depth. */\n"
        "        n = blocks * SYS_BLOCK_SIZE - ooff;\n"
        "        uint64_t need = info.blocks;\n"
        "        if (source_id) {\n"
        "            int64_t end = schema_value_prefix(&g_sch_o, ob + ooff, n, copy);\n"
        "            if (end < 0 || (uint64_t)end > info.blocks * SYS_BLOCK_SIZE - ooff)\n"
        "                return g_obj_give_up(key, len, old, \"its object runs past its blocks or "
        "has an invalid value\");\n"
        "            n = (uint64_t)end;\n"
        "            if (sliced_old) {\n"
        "                const struct g_arena* a = (const struct g_arena*)(ob + ooff) - 1;\n"
        "                uint64_t tail = (uint64_t)a->split + a->used;\n"
        "                if (a->used && tail > n) n = tail;\n"
        "                if (n > info.blocks * SYS_BLOCK_SIZE - ooff)\n"
        "                    return g_obj_give_up(key, len, old, \"its slice data run past its "
        "blocks\");\n"
        "            }\n"
        "            need = (ooff + n + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;\n"
        "        }\n"
        "        if (need <= blocks) break;\n"
        "        cell_space_unmap(old);\n"
        "        blocks = need;\n"
        "        ob = g_obj_window(old, blocks, &info, &why, source_id != NULL);\n"
        "        if (!ob) return g_obj_give_up(key, len, old, why);\n"
        "        if (source_id && info.generation != generation)\n"
        "            return g_obj_give_up(key, len, old, \"its committed object changed during "
        "startup\");\n"
        "        g_sch_o.bytes = ob + G_OBJ_HEAD;\n"
        "    }\n"
        "    if (sliced_old && !g_arena_valid(&g_sch_o, ob, ooff, n + ooff,\n"
        "                                    SYS_SPACE_SLOTS * SYS_BLOCK_SIZE))\n"
        "        return g_obj_give_up(key, len, old, \"invalid stored slice extent or dead-byte "
        "count\");\n"
        "    uint32_t noff = G_OBJ_OFF(slen) + (sliced_new ? 16u : 0u);\n"
        "    uint64_t room = (uint64_t)G_OBJ_SLOTS * SYS_BLOCK_SIZE;\n"
        "    uint64_t split = 0;\n"
        "    if (sliced_new) {\n"
        "        uint32_t elem = g_sch_p.nodes[g_sch_p.nodes[1].child].size;\n"
        "        uint64_t guard = 1 + elem / SYS_BLOCK_SIZE;\n"
        "        if (guard >= G_OBJ_SLOTS)\n"
        "            return g_obj_give_up(key, len, old, g_other_form(\"its converted elements "
        "exceed the run\"));\n"
        "        room -= guard * SYS_BLOCK_SIZE;\n"
        "        split = copy ? ((const struct g_arena*)(ob + ooff) - 1)->split : room / 2 - "
        "noff;\n"
        "        if (copy && split > room - noff && !((const struct g_arena*)(ob + ooff) - "
        "1)->used) {\n"
        "            split = room / 2 - noff;\n"
        "            if (n > split) split = G_PAD8(n);\n"
        "        }\n"
        "        if (split > room - noff)\n"
        "            return g_obj_give_up(key, len, old, g_other_form(\"its slice arena exceeds "
        "the run\"));\n"
        "    }\n"
        "    r = g_obj_copy(copy, ob + ooff, n, NULL,\n"
        "        room - noff, split, key, &m);\n"
        "    /* Decision: a value the program's form cannot hold, a variant or a\n"
        "     * field it lacks or a bare link on no value, which an earlier program\n"
        "     * left after a trim and which no form can hold, is of another form to\n"
        "     * a development start, as an unknown variant is: the program has no\n"
        "     * other way past it. */\n"
        "    if (r == SCHEMA_E_UNKNOWN) {\n"
        "        return g_obj_give_up(key, len, old, g_other_form(g_owhy));\n"
        "    }\n"
        "    if (r == SCHEMA_E_LIMIT) {\n"
        "        return g_obj_give_up(key, len, old,\n"
        "            g_other_form(\n"
        "                \"its object in this program's form is larger than its run of the space "
        "slots\"));\n"
        "    }\n"
        "    if (r != 0) {\n"
        "        return g_obj_give_up(key, len, old,\n"
        "            \"its object is not a value of its schema: a length, a tag or a link in it is "
        "none, \"\n"
        "            \"or runs past its blocks\");\n"
        "    }\n"
        "    if (sliced_new) {\n"
        "        uint64_t count;\n"
        "        memcpy(&count, ob + ooff, sizeof count);\n"
        "        if (count > (split - 8) / g_sch_p.nodes[g_sch_p.nodes[1].child].size)\n"
        "            return g_obj_give_up(key, len, old, g_other_form(\"its converted rows exceed "
        "the buffer region\"));\n"
        "    }\n"
        "    uint64_t nblocks = (noff + m.end + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;\n"
        "    uint64_t prior_id[2] = {o->id[0], o->id[1]};\n"
        "    g_obj_create(i, key, len, nblocks);\n"
        "    uint8_t* nb = g_obj_window(o->handle, nblocks, &info, &why, 0);\n"
        "    if (nb == 0) {\n"
        "        g_obj_drop(key, len, o->handle); /* new and named by no commit: gone with it */\n"
        "        o->handle = 0;\n"
        "        memcpy(o->id, prior_id, sizeof prior_id);\n"
        "        return g_obj_give_up(key, len, old, why);\n"
        "    }\n"
        "    g_obj_header(nb, type, schema, slen, sliced_new);\n"
        "    r = g_obj_copy(copy, ob + ooff, n, nb + noff,\n"
        "        nblocks * SYS_BLOCK_SIZE - noff, split, key, &m);\n"
        "    if (r != 0) {\n"
        "        G_FAIL(\"persist: a value that was measured does not convert\\n\");\n"
        "    }\n"
        "    if (sliced_new && copy) {\n"
        "        memcpy(nb + 56, ob + 56, 8);\n"
        "        *g_arena(nb + noff) = *((const struct g_arena*)(ob + ooff) - 1);\n"
        "        g_arena(nb + noff)->split = (uint32_t)split;\n"
        "    } else if (sliced_new) {\n"
        "        struct g_arena* a = g_arena(nb + noff);\n"
        "        a->split = (uint32_t)split;\n"
        "        a->used = m.end > split ? (uint32_t)((m.end - split + 7) & ~UINT64_C(7)) : 0;\n"
        "        uint64_t live = 0;\n"
        "        cell_assert(!g_holder_check(&g_sch_p, nb + noff, nblocks * SYS_BLOCK_SIZE - "
        "noff, split, &live));\n"
        "        a->allocated = live;\n"
        "    }\n"
        "    int64_t writer = o->handle;\n"
        "    o->handle = g_obj_open_id(cell_store_handle(), o->id, &why);\n"
        "    if (why != 0) {\n"
        "        G_ROOT_FAIL(key, len, \"its new object cannot be opened\");\n"
        "    }\n"
        "    g_obj_drop(key, len, writer);\n"
        "    if (retire) {\n"
        "        cell_space_unmap(old);\n"
        "        o->old = old;\n"
        "    } else {\n"
        "        g_obj_drop(key, len, old);\n"
        "    }\n"
        "    if (source_id) { o->other = 0; return NULL; } /* child's private working copy */\n"
        "    o->publish = 1;\n"
        "    o->other = 0;\n"
        "    uint64_t us = (cell_ticks() - t0) * 1000000 / cell_ticks_per_second();\n"
        "    g_write(\"persist \", 8);\n"
        "    g_write(key, len);\n"
        "    g_write(\": its object rewritten from an earlier form, \", 45);\n"
        "    g_obj_num(m.elements);\n"
        "    g_write(\" elements, \", 11);\n"
        "    g_obj_num(m.end);\n"
        "    g_write(\" bytes, in \", 11);\n"
        "    g_obj_num(us / 1000);\n"
        "    g_write(\".\", 1);\n"
        "    g_obj_num(us / 100 % 10);\n"
        "    g_write(\" ms\", 3);\n"
        "    if (m.loose != 0) {\n"
        "        g_write(\", \", 2);\n"
        "        g_obj_num(m.loose);\n"
        "        g_write(\" links that landed on no value written as none\", 46);\n"
        "    }\n"
        "    g_write(\"\\n\", 1);\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* Under a development start, an object the table names of the program's\n"
        " * schema hash: opened and its header read before any run takes the slots,\n"
        " * so that one not on this machine, which no open through the table finds\n"
        " * (one made before objects had owners, another Garden's, a fork's\n"
        " * original's; docs/store_plan.md 13, decision 30), or one of version 1 is\n"
        " * dropped as a rewrite drops one, where the open would end the cell\n"
        " * (docs/lang.md 3, \"A development start\"). Anything else, damage, is\n"
        " * the open's to say. */\n"
        "static __attribute__((unused)) void g_obj_peek_root(\n"
        "    uint32_t i, const char* key, uint32_t len, const char* tname, const char* source) {\n"
        "    struct sys_space_info info;\n"
        "    const char*           why;\n"
        "    uint32_t              s;\n"
        "    g_form = 0;\n"
        "    int64_t h = g_obj_open_id(cell_store_handle(), g_objs[i].id, &why);\n"
        "    if (why != 0) {\n"
        "        if (g_form) {\n"
        "            g_obj_drop_root(i, key, len, why, tname, source);\n"
        "        }\n"
        "        return;\n"
        "    }\n"
        "    const uint8_t* b = g_obj_window(h, 1, &info, &why, 0);\n"
        "    g_form = 0;\n"
        "    why = b != 0 ? g_obj_head(b, &s, NULL) : (const char*)0;\n"
        "    g_obj_drop(key, len, h);\n"
        "    if (why != 0 && g_form) {\n"
        "        g_objs[i].old = g_previous(g_objs[i].id);\n"
        "        g_obj_drop_root(i, key, len, why, tname, source);\n"
        "    }\n"
        "}\n"
        "\n"
        "/* g_obj_rewrite, and where it says why not, g_obj_drop_root. */\n"
        "static void g_obj_rewrite_root(const uint64_t* source_id, "
        "uint32_t i, const "
        "char* key, uint32_t len,\n"
        "    const uint8_t* type, const uint8_t* schema, uint32_t slen, const char* tname,\n"
        "    const char* source) {\n"
        "    g_form = 0;\n"
        "    const char* why = g_obj_rewrite(source_id, i, key, len, type, schema, "
        "slen);\n"
        "    if (why != 0) {\n"
        "        if (!source_id && g_discard && g_form) g_objs[i].old = g_previous(g_objs[i].id);\n"
        "        g_obj_drop_root(i, key, len, why, tname, source);\n"
        "    }\n"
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
    return def->kind == D_PERSIST && !type_refused(em, def->type) && !is_resized(em->st, def->type);
}

static int root_object(struct emitter* em, uint32_t d) {
    const struct def* def = &em->ck->defs[d];
    return def->kind == D_PERSIST && !type_refused(em, def->type) && is_resized(em->st, def->type);
}

/* Root d's index among the program's objects, in the program's order. */
static uint32_t object_index(struct emitter* em, uint32_t d) {
    uint32_t i = 0;
    for (uint32_t k = 0; k < em->ck->prog_count && em->ck->prog[k] != d; k++) {
        i += (uint32_t)root_object(em, em->ck->prog[k]);
    }
    return i;
}

/* Root d's index among the program's entries, in the program's order. */
static uint32_t entry_index(struct emitter* em, uint32_t d) {
    uint32_t i = 0;
    for (uint32_t k = 0; k < em->ck->prog_count && em->ck->prog[k] != d; k++) {
        i += (uint32_t)root_entry(em, em->ck->prog[k]);
    }
    return i;
}

/* The C name of root d's schema. */
static const char* schema_cname(struct emitter* em, uint32_t d, char* buf) {
    char name[CNAME_MAX];
    def_cstr(em, d, name);
    snprintf(buf, CX_MAX, "gs_%s", name);
    return buf;
}

/* Root d's definition as a development start's warning names it, the path
 * of its file in the tree and its line, "tests/user.g:22" (lang.md 3, "A
 * type that changed"): the namespace's path, the tree's own whatever its
 * root is called on lang's command line, or a text's name as given. Its
 * place and its type's name are in the binary and in no hash (lang.md 2,
 * "The two hashes"). A C string literal's contents. */
static void root_source(struct emitter* em, uint32_t d, char* buf, size_t max) {
    const struct unit* u = em->ck->u;
    const struct tok*  t = &u->toks[em->ck->defs[d].tok];
    const struct file* fi = NULL;
    const char*        parts[NS_DEPTH_MAX + 1]; /* a namespace's words, the nearest first */
    uint32_t           n = 0;
    size_t             at = 0;
    for (uint32_t f = 0; f < u->file_count; f++) {
        if (t->off >= u->files[f].src_off && t->off < u->files[f].src_off + u->files[f].src_len) {
            fi = &u->files[f];
        }
    }
    uint32_t line = fi != NULL ? 1 + lex_lines(u->src, fi->src_off, t->off) : 0;
    if (fi == NULL || (u->has_text && fi == &u->files[0])) {
        snprintf(buf, max, "%s:%u", fi != NULL ? u->paths + fi->path : "?", line);
    } else {
        for (uint32_t ns = fi->ns; ns > NS_ROOT && n <= NS_DEPTH_MAX; ns = u->nss[ns].parent) {
            parts[n++] = u->paths + u->nss[ns].name;
        }
        buf[0] = 0;
        while (n > 0 && at < max) { /* Bound: the depth */
            n--;
            at += (size_t)snprintf(buf + at, max - at, "%s%s", parts[n], n > 0 ? "/" : "");
        }
        if (at < max) {
            snprintf(buf + at, max - at, "%s.g:%u", fi->ns == NS_ROOT ? "prelude" : "", line);
        }
    }
    for (char* c = buf; *c != 0; c++) {
        if (*c == '"' || *c == '\\' || (unsigned char)*c < ' ') {
            *c = '_';
        }
    }
}

/* The layout lib/schema.c gives node x of schema s, held to C's for t, the
 * type x was written from: sizeof and _Alignof of t's C type and every
 * field's offset, as static assertions, once per type. The walk at a start
 * lays out an entry's value by the schema, so this is what keeps it C's
 * (docs/lang.md 3, "What the compiler settles"), as lang/layout.c is kept
 * (lang/emit.c). Bounded recursion (Tier B): as deep as the schema. */
static void layout_holds(struct emitter* em, const struct schema* s, uint32_t x, uint32_t t) {
    const struct schema_node* n = &s->nodes[x];
    const struct type*        y = &em->ck->types[t];
    struct ebuf*              b = &em->decls;
    char                      cb[CX_MAX];
    char                      name[CNAME_MAX];
    char                      fn[CNAME_MAX];
    char                      vn[CNAME_MAX];
    if (n->kind == SCHEMA_BACK || em->shaped[t]) {
        return;
    }
    em->shaped[t] = 1;
    ctype(em, t, cb);
    ebuf_printf(
        b,
        "_Static_assert(sizeof(%s) == %u && _Alignof(%s) == %u, \"the schema's layout\");\n",
        cb,
        n->size,
        cb,
        n->align);
    switch (y->kind) {
        case TY_REC:
        case TY_ENUM: {
            const struct node* body = at(em, at(em, em->ck->defs[y->a].node)->a);
            uint32_t           c = n->child;
            def_cstr(em, y->a, name);
            for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
                uint32_t fields = y->kind == TY_REC ? body->a : at(em, v)->a;
                uint32_t f = y->kind == TY_REC ? c : s->nodes[c].child;
                vn[0] = 0;
                if (y->kind == TY_ENUM) {
                    snprintf(vn, sizeof vn, "u.%s.", tok_cstr(em, at(em, v)->tok, fn));
                }
                for (uint32_t p = fields; p != 0; p = at(em, p)->next, f = s->nodes[f].next) {
                    ebuf_printf(
                        b,
                        "_Static_assert(__builtin_offsetof(struct T_%s, %sf_%s) == %u, \"the "
                        "schema's layout\");\n",
                        name,
                        vn,
                        tok_cstr(em, at(em, p)->tok, fn),
                        s->nodes[f].off);
                    layout_holds(em, s, f, field_type(em->ck, p));
                }
                if (y->kind == TY_REC) {
                    return;
                }
                c = s->nodes[c].next;
            }
            return;
        }
        case TY_OPT:
            if (em->ck->types[y->a].kind == TY_LINK) {
                return;
            }
            layout_holds(em, s, n->child, y->a);
            return;
        case TY_FIX:
        case TY_BOUND:
        case TY_ARR:
        case TY_VEC:
        case TY_SLICE:
        case TY_PACKED: layout_holds(em, s, n->child, y->a); return;
        default:        return;
    }
}

/* Root d's data, its schema and its schema hash as bytes: a fixed-size
 * root's value as static data; any other's a pointer to its value in its
 * object, which the load sets. The schema's length at *len, or 1 returned
 * when it has none (lang/stacks.c refused the root). */
static int emit_root_data(struct emitter* em, uint32_t d, uint32_t* len) {
    static uint8_t       bytes[SCHEMA_BYTES_MAX];
    static struct schema s;
    struct checker*      ck = em->ck;
    uint32_t             t = ck->defs[d].type;
    char                 cb[CX_MAX];
    char                 place[CX_MAX];
    char                 hash[CX_MAX];
    char                 sname[CX_MAX];
    uint8_t              h[SHA256_SIZE];
    root_cnames(em, d, place, hash);
    *len = shape_write(ck, t, bytes);
    if (*len == 0 || schema_parse(&s, bytes, *len) != 0) {
        return 1;
    }
    sha256(bytes, *len, h);
    if (varsize(em, t) || ck->types[t].kind == TY_SLICE) {
        ebuf_printf(
            &em->decls, "static %s* %s __attribute__((unused));\n", ctype(em, t, cb), place);
    } else {
        ebuf_printf(&em->decls, "static %s %s;\n", ctype(em, t, cb), place);
    }
    layout_holds(em, &s, 1, t);
    ebuf_printf(&em->decls, "static const uint8_t %s[%u] = {", schema_cname(em, d, sname), *len);
    for (uint32_t i = 0; i < *len; i++) {
        ebuf_printf(
            &em->decls, "%s%u%s", i % 16 == 0 ? "\n    " : " ", bytes[i], i + 1 < *len ? "," : "");
    }
    ebuf_put(&em->decls, "\n};\n");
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
        "    if (n < (int64_t)sizeof p->tag) {\n"
        "        return 0;\n"
        "    }\n"
        "    switch (p->tag) {\n",
        buf,
        name);
    for (uint32_t v = body->a; v != 0; v = at(em, v)->next) {
        unsigned long long tag = variant_tag(em->ck->u, v);
        uint32_t           last = last_field(em, at(em, v)->a);
        tok_cstr(em, at(em, v)->tok, vn);
        if (last != 0 && varsize(em, field_type(em->ck, last))) {
            tok_cstr(em, at(em, last)->tok, fn);
            ebuf_printf(
                b,
                "    case %lluu: {\n"
                "        int64_t o = (int64_t)__builtin_offsetof(struct T_%s, u.%s.f_%s);\n"
                "        return n >= o && %s(&p->u.%s.f_%s, n - o);\n"
                "    }\n",
                tag,
                name,
                vn,
                fn,
                fits_fn(em, field_type(em->ck, last), inner),
                vn,
                fn);
        } else if (packed && last == 0) {
            ebuf_printf(b, "    case %lluu: return 1;\n", tag);
        } else if (packed) {
            ebuf_printf(
                b,
                "    case %lluu: return n >= (int64_t)(__builtin_offsetof(struct T_%s, u) + "
                "sizeof(p->u.%s));\n",
                tag,
                name,
                vn);
        } else {
            ebuf_printf(
                b, "    case %lluu: return n >= (int64_t)sizeof(struct T_%s);\n", tag, name);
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
static const char* entry_check(struct emitter* em, uint32_t t, char* buf) {
    char name[CX_MAX];
    check_fn(em, t, buf);
    if (tinfo_get(em->st, t, 0)->has_slice)
        snprintf(buf, CX_MAX, "g_value_%s", tname(em, t, name));
    return buf;
}

static void entry_place(struct emitter* em, uint32_t d, char* place) {
    if (tinfo_get(em->st, em->ck->defs[d].type, 0)->has_slice) {
        memmove(place + 1, place, strlen(place) + 1);
        place[0] = '*';
    }
}

static void load_entries(struct emitter* em) {
    struct checker* ck = em->ck;
    char            sname[CX_MAX];
    char            tn[TYPE_STR_MAX];
    char            source[CX_MAX];
    char            key[DEF_STR_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    char            check[CX_MAX];
    ebuf_put(
        &em->decls,
        "\n"
        "/* Every root's entry, before the globals' initializers and main, then\n"
        " * every object opened, or made with its entry in one commit. */\n"
        "static void g_read_entries(struct kv* store, uint32_t namespaces) {\n"
        "    kvt_attach(&g_table, store);\n"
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
        ebuf_printf(
            &em->decls,
            "        if (namespaces & %uu)\n",
            storage_mask(ck, at(em, ck->defs[d].node)->b));
        root_source(em, d, source, sizeof source);
        if (root_object(em, d)) {
            ebuf_printf(
                &em->decls,
                "        g_obj_read(r, %u, \"%s\", %u, %s, \"%s\", \"%s\");\n",
                object_index(em, d),
                key,
                (uint32_t)strlen(key),
                hash,
                type_str(ck, ck->defs[d].type, tn),
                source);
            continue;
        }
        entry_check(em, ck->defs[d].type, check);
        entry_place(em, d, place);
        schema_cname(em, d, sname);
        ebuf_printf(
            &em->decls,
            "        g_root_read(r, \"%s\", %u, &%s, (uint32_t)sizeof %s, %s, %s, (uint32_t)sizeof "
            "%s,\n            %s, &g_kepts[%u], \"%s\", \"%s\");\n",
            key,
            (uint32_t)strlen(key),
            place,
            place,
            hash,
            sname,
            sname,
            check,
            entry_index(em, d),
            type_str(ck, ck->defs[d].type, tn),
            source);
    }
    ebuf_put(
        &em->decls,
        "    }\n"
        "    if (kv_end_read(g_table.s, r) != 0) {\n"
        "        G_FAIL(\"persist: the table's reader does not end\\n\");\n"
        "    }\n"
        "}\n");
}

/* g_roots_load's second part: every object the table names opened, the
 * others prepared, each root mapped, then the entries and objects published. */
static void load_objects(struct emitter* em, uint32_t object_namespaces) {
    struct checker* ck = em->ck;
    char            sname[CX_MAX];
    char            tn[TYPE_STR_MAX];
    char            source[CX_MAX];
    char            key[DEF_STR_MAX];
    char            cb[CX_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    char            check[CX_MAX];
    char            sizes[CX_MAX * 4];
    ebuf_put(&em->decls, "    int64_t w = 0;\n    int     made = 0;\n");
    /* The rewrites first, before any root's run takes the space slots: a
     * rewrite maps the old object and the new one whole beside each other. */
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (!root_object(em, d)) {
            continue;
        }
        uint32_t k = object_index(em, d);
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        schema_cname(em, d, sname);
        root_source(em, d, source, sizeof source);
        uint32_t ns = at(em, ck->defs[d].node)->b;
        if (ns) {
            ebuf_printf(
                &em->decls,
                "    if ((bound & %uu) && g_objs[%u].found) {\n"
                "        g_obj_rewrite_root(snapshot.id, %u, \"%s\", %u, %s, %s, "
                "sizeof %s, "
                "\"%s\", \"%s\");\n"
                "    }\n",
                storage_mask(ck, ns),
                k,
                k,
                key,
                (uint32_t)strlen(key),
                hash,
                sname,
                sname,
                type_str(ck, ck->defs[d].type, tn),
                source);
            continue;
        }
        ebuf_printf(
            &em->decls,
            "    if (g_objs[%u].found && g_objs[%u].other) {\n"
            "        g_obj_rewrite_root(NULL, %u, \"%s\", %u, %s, %s, (uint32_t)sizeof "
            "%s, "
            "\"%s\",\n"
            "            \"%s\");\n"
            "    } else if (g_discard && g_objs[%u].found) {\n"
            "        g_obj_peek_root(%u, \"%s\", %u, \"%s\", \"%s\");\n"
            "    }\n",
            k,
            k,
            k,
            key,
            (uint32_t)strlen(key),
            hash,
            sname,
            sname,
            type_str(ck, ck->defs[d].type, tn),
            source,
            k,
            k,
            key,
            (uint32_t)strlen(key),
            tn,
            source);
    }
    if (object_namespaces) {
        ebuf_printf(
            &em->decls,
            "    if (bound & %uu) {\n"
            "        struct sys_space_info end;\n"
            "        int64_t h = (int64_t)g_boot->binding;\n"
            "        uint64_t va = cell_space_reserve(h, 1);\n"
            "        if (!va || cell_space_snapshot_at(h, 0, 1, va, &end) < 0 ||\n"
            "            end.generation != snapshot.generation)\n"
            "            G_FAIL(\"persist: binding changed while reading objects\\n\");\n"
            "        cell_assert(cell_space_close(h) == 0);\n"
            "    }\n",
            object_namespaces);
    }
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (!root_object(em, d)) {
            continue;
        }
        uint32_t k = object_index(em, d);
        uint32_t len;
        root_cnames(em, d, place, hash);
        schema_cname(em, d, sname);
        root_key(ck, d, key);
        uint32_t ns = at(em, ck->defs[d].node)->b;
        if (ns)
            ebuf_printf(&em->decls, "    if (bound & %uu) {\n", storage_mask(ck, ns));
        len = (uint32_t)strlen(key);
        sizes[0] = 0;
        elem_sizes(em, ck->defs[d].type, sizes, sizeof sizes);
        ebuf_printf(
            &em->decls,
            "    const uint64_t guard%u = 1 + (0%s) / SYS_BLOCK_SIZE;\n"
            "    if (g_objs[%u].found) {\n"
            "        g_obj_open(%u, \"%s\", %u, \"persist %s\", %u, %s, %s, (uint32_t)sizeof %s, "
            "guard%u,\n"
            "            %s);\n"
            "    } else if (%u || g_objs[%u].dropped) { /* a private or discarded object */\n"
            "        g_obj_make(%u, \"%s\", %u, \"persist %s\", %u, %s, %s, (uint32_t)sizeof "
            "%s,\n"
            "            guard%u, 0);\n"
            "    } else {\n"
            "        g_obj_make(%u, \"%s\", %u, \"persist %s\", %u, %s, %s, (uint32_t)sizeof "
            "%s,\n"
            "            guard%u, 1);\n"
            "    }\n"
            "    %s = (%s*)(g_objs[%u].base + g_objs[%u].off);\n",
            k,
            sizes,
            k,
            k,
            key,
            len,
            key,
            len + 8,
            hash,
            sname,
            sname,
            k,
            fits_fn(em, ck->defs[d].type, check),
            ns != 0,
            k,
            k,
            key,
            len,
            key,
            len + 8,
            hash,
            sname,
            sname,
            k,
            k,
            key,
            len,
            key,
            len + 8,
            hash,
            sname,
            sname,
            k,
            place,
            ctype(em, ck->defs[d].type, cb),
            k,
            k);
        if (ns)
            ebuf_put(&em->decls, "    }\n");
    }
    /* First prepare every conversion and map every root. A failure before
     * this pass leaves the earlier program able to open the whole document.
     * Each batch publishes its prepared roots and retires their predecessors. */
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (!root_object(em, d))
            continue;
        uint32_t k = object_index(em, d);
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        schema_cname(em, d, sname);
        ebuf_printf(
            &em->decls,
            "    if (g_objs[%u].publish) {\n"
            "        if (made && g_delete_count == SYS_TX_DELETES_MAX) {\n"
            "            g_commit_end(w, 0);\n"
            "            made = 0;\n"
            "        }\n"
            "        if (!made) { w = g_obj_begin(\"%s\", %u); made = 1; }\n"
            "        g_obj_put(w, %u, \"%s\", %u, %s, %s, sizeof %s);\n"
            "    }\n",
            k,
            key,
            (uint32_t)strlen(key),
            k,
            key,
            (uint32_t)strlen(key),
            hash,
            sname,
            sname);
    }
    ebuf_put(&em->decls, "    if (made) g_commit_end(w, 0);\n");
}

uint32_t emit_roots(struct emitter* em) {
    struct checker* ck = em->ck;
    char            cb[CX_MAX];
    char            place[CX_MAX];
    char            check[CX_MAX];
    uint32_t        entries = 0;
    uint32_t        objects = 0;
    uint32_t        object_namespaces = 0;
    uint32_t        schema_max = 0;
    uint32_t        len;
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
        if (emit_root_data(em, d, &len) != 0) {
            uint32_t tok = ck->defs[d].tok;
            check_error(ck, 4, "Limit", "the schema of %.*s", tok_len(ck, tok), tok_text(ck, tok));
            continue;
        }
        schema_max = (len + 7) / 8 * 8 > schema_max ? (len + 7) / 8 * 8 : schema_max;
        if (root_object(em, d)) {
            objects++;
            uint32_t ns = at(em, ck->defs[d].node)->b;
            if (ns)
                object_namespaces |= storage_mask(ck, ns);
        } else {
            entries++;
        }
    }
    ck->def = 0;
    if (entries + objects == 0) {
        return 0;
    }
    ebuf_printf(
        &em->decls, "\n#define G_SCHEMA_MAX %u\n#define G_ENTRIES    %u\n", schema_max, entries);
    ebuf_printf(
        &em->decls,
        "#define G_CHILD_SLOTS %s\n",
        ck->object_types ? "((SYS_SPACE_SLOTS - KV_BLOCKS_MAX) / 2)" : "0");
    emit_roots_runtime(em);
    if (objects) {
        ebuf_put(&em->decls, "static const uint8_t g_obj_sliced[] = {");
        for (uint32_t i = 0; i < ck->prog_count; i++) {
            uint32_t d = ck->prog[i];
            if (root_object(em, d))
                ebuf_printf(&em->decls, "%u,", is_holder(em->st, ck->defs[d].type));
        }
        ebuf_put(&em->decls, "};\n");
    }
    /* Keep documents without owners readable by earlier binaries. */
    for (unsigned object = 0; object <= 1; object++) {
        if (!(object ? objects : entries))
            continue;
        ebuf_printf(
            &em->decls, "static const uint8_t g_%s_versions[] = {", object ? "object" : "entry");
        for (uint32_t i = 0; i < ck->prog_count; i++) {
            uint32_t d = ck->prog[i];
            if (object ? root_object(em, d) : root_entry(em, d))
                ebuf_put(
                    &em->decls,
                    type_contains(ck, ck->defs[d].type, TY_OBJ)
                        ? "G_ROOT_OWNED,"
                        : "G_ROOT_VERSION,");
        }
        ebuf_put(&em->decls, "};\n");
    }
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
            uint32_t d = ck->prog[i];
            fits_fn(em, ck->defs[d].type, check);
        }
    }
    load_entries(em);
    if (ck->storage_count > 1) {
        ebuf_put(
            &em->decls,
            "static uint32_t g_bound_reads(uint64_t entry);\n"
            "static struct kv g_snapshot;\n");
    }
    ebuf_put(
        &em->decls,
        "static void g_roots_load(void) {\n"
        "    g_discard = (g_boot->flags & SYS_CELL_DISCARD) != 0;\n");
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if (!root_entry(em, d) || !tinfo_get(em->st, ck->defs[d].type, 0)->has_slice)
            continue;
        char hash[CX_MAX];
        root_cnames(em, d, place, hash);
        ebuf_printf(
            &em->decls,
            "    %s = G_HELD(%u, 1);\n"
            "    g_held_init(%s, (uintptr_t)(%s + 1));\n"
            "    g_kepts[%u].top = ((uint64_t*)%s) - 1;\n",
            place,
            em->st->global_stack[d],
            place,
            place,
            entry_index(em, d),
            place);
    }
    ebuf_put(&em->decls, "    g_read_entries(cell_store(), 1);\n");
    if (ck->storage_count > 1) {
        ebuf_put(
            &em->decls,
            "    uint32_t bound = g_bound_reads(g_boot->entry);\n"
            "    struct sys_space_info snapshot;\n"
            "    if (bound) {\n"
            "        int64_t h = (int64_t)g_boot->binding;\n"
            "        int64_t r = KV_E_BUSY;\n"
            "        for (unsigned i = 0; i < 8 && r == KV_E_BUSY; i++)\n"
            "            r = cell_kv_open_snapshot(h, &g_snapshot, &snapshot);\n"
            "        if (r == 0) {\n"
            "            g_read_entries(&g_snapshot, bound);\n"
            "            cell_space_unmap(h);\n"
            "            kvt_attach(&g_table, cell_store());\n"
            "        } else if (r != KV_E_READONLY) {\n"
            "            G_FAIL(\"persist: cannot open committed namespace\\n\");\n"
            "        }\n");
        ebuf_printf(
            &em->decls,
            "        if (!(bound & %uu)) cell_assert(cell_space_close(h) == 0);\n",
            object_namespaces);
        ebuf_put(&em->decls, "    }\n");
    }
    if (objects != 0) {
        load_objects(em, object_namespaces);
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
/* Field paths are checked persistent places. Their definition numbers are
 * local transaction keys, never written to the store. */
static uint32_t field_root(struct emitter* em, uint32_t a) {
    while (at(em, a)->kind == N_FIELD || at(em, a)->kind == N_INDEX)
        a = at(em, a)->a;
    return names_lookup(em->ck, at(em, a)->tok);
}

void xchild(struct emitter* em, uint32_t n, uint32_t op, char* out) {
    uint32_t a = at(em, n)->b;
    char     v[CX_MAX], field[CX_MAX], value[CX_MAX], cb[CX_MAX], init[CX_MAX + 80];
    if (op == SB_OBJREF) {
        xemit(em, a, v);
        snprintf(init, sizeof init, "cell_obj_ref(%s)", v);
        temp_init(em, em->ck->ntype[n], init, out);
        return;
    }
    uint32_t ft;
    xplace(em, a, field, &ft);
    uint32_t t = em->ck->types[ft].a;
    if (op != SB_MOVEOBJ && !em->child_type[t]) {
        uint8_t  schema[SCHEMA_BYTES_MAX], hash[SHA256_SIZE];
        uint32_t len = shape_write(em->ck, t, schema);
        sha256(schema, len, hash);
        char check[CX_MAX];
        char sizes[CX_MAX * 4] = "";
        if (varsize(em, t)) {
            elem_sizes(em, t, sizes, sizeof sizes);
            strcpy(check, "NULL");
        } else {
            check_fn(em, t, check);
        }
        ebuf_printf(&em->decls, "static const uint8_t g_payload_%u[] = {", t);
        for (uint32_t i = 0; i < len; i++)
            ebuf_printf(&em->decls, "%u,", schema[i]);
        ebuf_printf(&em->decls, "};\nstatic const struct cell_obj_type g_child_type_%u = {{", t);
        for (uint32_t i = 0; i < SHA256_SIZE; i++)
            ebuf_printf(&em->decls, "%s0x%02x", i ? ", " : "", hash[i]);
        if (varsize(em, t))
            ebuf_printf(&em->decls, "}, 0, 1 + (0%s) / SYS_BLOCK_SIZE,", sizes);
        else
            ebuf_printf(&em->decls, "}, sizeof(%s), 0,", ctype(em, t, cb));
        ebuf_printf(&em->decls, " %u, g_payload_%u, %s};\n", len, t, check);
        em->child_type[t] = 1;
    }
    uint32_t root = field_root(em, a);
    uint32_t b = at(em, a)->next;
    if (op == SB_OPENOBJ) {
        snprintf(init, sizeof init, "cell_obj_open(%u, &(%s), &g_child_type_%u)", root, field, t);
        temp_init(em, TY_INT, init, v);
        temp_new(em, em->ck->ntype[n], out);
        eline(em, "%s.tag = (uint8_t)(%s > 0);", out, v);
        eline(em, "%s.v = %s;", out, v);
    } else if (op == SB_MOVEOBJ) {
        xplace(em, b, v, &ft);
        eline(em, "cell_obj_move(%u, &(%s), %u, &(%s));", root, field, field_root(em, b), v);
    } else {
        if (varsize(em, t) && em->ck->ntype[b] != t) {
            char k[CX_MAX], type[CX_MAX];
            if (!stack_expr(em, n, k)) {
                refuse(em, E_STACKS, "Stacks", "the field initializer needs a stack");
                return;
            }
            ctype(em, t, type);
            strcat(type, "*");
            stack_ptr(em, t, k, is_holder(em->st, t) || !may_run(em, b), init);
            temp_c(em, type, init, cb);
            held_init(em, t, cb);
            vemit(em, b, cb, t);
        } else {
            xemit(em, b, v);
            coerce(em, v, em->ck->ntype[b], t, cb);
        }
        if (varsize(em, t)) {
            size_expr(em, t, cb, value);
            eline(
                em,
                "cell_obj_new(%u, &(%s), &g_child_type_%u, %s, %s);",
                root,
                field,
                t,
                cb,
                value);
        } else {
            temp_init(em, t, cb, value);
            eline(
                em,
                "cell_obj_new(%u, &(%s), &g_child_type_%u, &%s, sizeof %s);",
                root,
                field,
                t,
                value,
                value);
        }
    }
}

void xcommit(struct emitter* em, uint32_t n) {
    struct checker* ck = em->ck;
    char            w[CX_MAX];
    char            v[CX_MAX];
    char            key[DEF_STR_MAX];
    char            place[CX_MAX];
    char            hash[CX_MAX];
    char            check[CX_MAX];
    char            sname[CX_MAX];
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
            if (is_holder(em->st, ck->defs[d].type)) {
                root_key(ck, d, key);
                schema_cname(em, d, sname);
                eline(
                    em,
                    "g_obj_check_slices(%u, \"%s\", %u, %s, sizeof %s);",
                    object_index(em, d),
                    key,
                    (uint32_t)strlen(key),
                    sname,
                    sname);
            }
            continue;
        }
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        schema_cname(em, d, sname);
        entry_place(em, d, place);
        eline(
            em,
            "g_commit_check(\"%s\", %u, &%s, (uint32_t)sizeof %s, %s, %s, %s, (uint32_t)sizeof %s, "
            "&g_kepts[%u]);",
            key,
            (uint32_t)strlen(key),
            place,
            place,
            entry_check(em, ck->defs[d].type, check),
            hash,
            sname,
            sname,
            entry_index(em, d));
    }
    temp_c(em, "int64_t", "g_commit_begin()", w);
    for (uint32_t a = args; a != 0; a = at(em, a)->next) {
        uint32_t d = names_lookup(ck, at(em, a)->tok);
        root_cnames(em, d, place, hash);
        root_key(ck, d, key);
        schema_cname(em, d, sname);
        if (root_object(em, d)) {
            eline(
                em,
                "g_obj_put(%s, %u, \"%s\", %u, %s, %s, (uint32_t)sizeof %s);",
                w,
                object_index(em, d),
                key,
                (uint32_t)strlen(key),
                hash,
                sname,
                sname);
            continue;
        }
        strcpy(v, place);
        entry_place(em, d, v);
        eline(
            em,
            "g_commit_put(%s, \"%s\", %u, &%s, (uint32_t)sizeof %s, %s, %s, (uint32_t)sizeof %s, "
            "&g_kepts[%u]);",
            w,
            key,
            (uint32_t)strlen(key),
            v,
            v,
            hash,
            sname,
            sname,
            entry_index(em, d));
    }
    if (ck->object_types) {
        eline(em, "{");
        eprintf(em, "const uint32_t roots[] = {");
        for (uint32_t a = args; a; a = at(em, a)->next)
            eprintf(em, "%u,", names_lookup(ck, at(em, a)->tok));
        eprintf(em, "};\n");
        eline(
            em,
            "cell_obj_prepare(roots, sizeof roots / sizeof roots[0], g_tx, &g_tx_n, g_deletes, "
            "&g_delete_count);");
        eline(em, "}");
    }
    eline(em, "g_commit_end(%s, SYS_COMMIT_SYNC);", w);
    if (ck->object_types)
        eline(em, "cell_obj_committed();");
}
