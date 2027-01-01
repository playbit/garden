/* lang/run.c: one run of the compiler over a unit, for a caller that is
 * not the command line (docs/source_plan.md L3b): the memory a run needs
 * and how it is laid out, and what lang/main.c's commands do once a unit
 * is read and parsed and its checker begun (check_begin): a program's
 * checks and its C, the tree's check and a definition's two hashes.
 *
 * A run's memory is two pieces, which lang/main.c takes as one allocation:
 * the unit's tables with its text, and after the checker what the passes
 * of the run's kind use. Each function here returns a status as the
 * commands do: 0, 1 for a diagnostic of the language, said on the unit's
 * err in the format of lang.md 5, 2 for anything else, said there too.
 * What a run prints when clean goes to its out. */
#include <string.h>
#include "lang/run.h"

/* ---- memory --------------------------------------------------------------- */

/* The growing part is last. Once all files have been lexed, the parser
 * puts the two per-token tables and the nodes right after the tokens
 * actually written. No pointer moves during a parse or a check. */
struct tables {
    struct file files[FILES_MAX];
    struct ns   nss[NS_MAX];
    uint16_t    ref_ns[AST_NODES_MAX];
    uint8_t     ref_keep[AST_NODES_MAX];
    _Alignas(16) char out[OUT_MAX];
    char       src[EDIT_BYTES_MAX + 1];
    char       paths[PATHS_MAX];
    struct tok toks[];
};

size_t run_unit_bytes(void) {
    size_t bytes =
        sizeof(struct tables)
        + (size_t)LEX_TOKENS_MAX * (sizeof(struct tok) + sizeof(uint32_t) + sizeof(uint16_t))
        + (size_t)AST_NODES_MAX * sizeof(struct node);
    return (bytes + 15) & ~(size_t)15;
}

size_t run_unit_start(void) {
    return sizeof(struct tables);
}

void run_unit(struct unit* u, char* mem, int names, struct out* err) {
    struct tables* t = (void*)mem;
    memset(u, 0, sizeof *u);
    u->err = err;
    u->files = t->files;
    u->nss = t->nss;
    u->out = t->out;
    u->src = t->src;
    u->paths = t->paths;
    u->toks = t->toks;
    if (names) {
        u->ref_ns = t->ref_ns;
        u->ref_keep = t->ref_keep;
    }
}

void unit_parse_begin(struct unit* u) {
    char* next = (char*)(u->toks + u->tok_count);
    if (u->ref_ns) {
        u->tok_def = (void*)next;
        u->tok_local = (void*)(u->tok_def + u->tok_count);
        next = (char*)(u->tok_local + ((u->tok_count + 1) & ~1u));
    }
    u->nodes = (void*)next;
    u->bound = NULL;
    u->node_count = 0;
    u->node_room = u->grow ? 0 : AST_NODES_MAX;
    u->made_nodes = 0;
}

size_t run_pass_bytes(enum run_kind kind) {
    size_t checks = sizeof(struct passes);
    size_t fold = source_fold_bytes(); /* the checker's, before a pass begins */
    switch (kind) {
        case RUN_HASH: return fold > sizeof(struct hasher) ? fold : sizeof(struct hasher);
        case RUN_BUILD:
            return checks + sizeof(struct emitter) + EMIT_TYPES_MAX + EMIT_DECLS_MAX + EMIT_CODE_MAX
                 + EMIT_FRAME_MAX;
        case RUN_CHECK: break;
    }
    return fold > checks ? fold : checks;
}

uint32_t blob_slots(struct checker* ck, uint8_t ids[BLOBS_MAX][32]) {
    uint32_t count = 0;
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint8_t id[32];
        if (!const_blob(ck, ck->prog[i], id)) {
            continue;
        }
        uint32_t j = 0;
        while (j < count && memcmp(ids[j], id, 32) < 0) {
            j++;
        }
        if (j < count && memcmp(ids[j], id, 32) == 0) {
            continue; /* two constants of one blob share its slot */
        }
        if (count == BLOBS_MAX) {
            return BLOBS_MAX + 1;
        }
        memmove(ids[j + 1], ids[j], (size_t)(count - j) * 32);
        memcpy(ids[j], id, 32);
        count++;
    }
    return count;
}

/* The program's slots, a line each: the slot's number and its blob's id. */
int asset_manifest(struct checker* ck, struct out* out) {
    static uint8_t ids[BLOBS_MAX][32];
    uint32_t       count = blob_slots(ck, ids);
    if (count > BLOBS_MAX) {
        return 1;
    }
    for (uint32_t i = 0; i < count; i++) {
        char text[45];
        base58_encode32(ids[i], text);
        out_printf(out, "%u %s\n", i, text);
    }
    return 0;
}

/* ---- runs ----------------------------------------------------------------- */

/* The roots of the program: the definition named, or every definition of
 * the text in the order written. Returns 0, said, when the name names none. */
static int roots(struct checker* ck, const char* name) {
    const struct unit* u = ck->u;
    if (name != NULL) {
        uint32_t d = names_full(ck, name);
        if (d == 0) {
            out_put3(u->err, "lang: no definition named ", name, "\n");
            return 0;
        }
        program_add(ck, d);
        ck->root = d;
        return 1;
    }
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind != D_VARIANT && ck->defs[d].file == 0 && u->has_text) {
            program_add(ck, d);
        }
    }
    ck->root = names_find(ck, NS_ROOT, "main", 4);
    return 1;
}

/* The definition and what it reaches checked, then its two hashes.
 * The stacks and coroutine passes are not run: a hash does not say that
 * the program builds. */
static int check_hash_root(struct checker* ck, char* after, const char* name) {
    if (!roots(ck, name)) {
        return 2;
    }
    uint32_t root = ck->root;
    ck->root = 0; /* hash dependencies do not share a slot declaration */
    if (program_reach(ck, after) != 0 || check(ck) != 0) {
        return 1;
    }
    check_structural(ck);
    ck->root = root;
    return 0;
}

int run_code_hash(struct checker* ck, char* after, const char* name, uint8_t digest[32]) {
    int status = check_hash_root(ck, after, name);
    return status ? status
                  : hash_code((struct hasher*)(void*)after, ck, ck->root, digest) != HASH_OK;
}

int run_hash(
    struct checker* ck, char* after, const char* name, const uint8_t* source, struct out* out) {
    int status = check_hash_root(ck, after, name);
    if (status)
        return status;
    uint32_t root = ck->root;
    return hash_print((struct hasher*)(void*)after, ck, root, name, source, out) != 0 ? 2 : 0;
}

/* The code hash includes prog edges. Storage slots and initializers belong
 * to one executable. Resolve and hash the complete graph, then check the
 * executable closure separately. During the first check, remember direct
 * spawn sites in the arena which the later stack pass reuses. */
static uint32_t program_check(struct checker* ck, struct passes* p, bool full, int whole_text) {
    uint32_t root = ck->root;
    uint32_t pins = 0;
    for (uint32_t i = 0; i < ck->prog_count; i++)
        pins += ck->defs[ck->prog[i]].named;
    if (!pins || !root)
        return check_program_types(ck);
    struct program_site* sites = (struct program_site*)(void*)&p->st;
    _Static_assert(
        (SITES_MAX + 1) * sizeof *sites <= sizeof p->st, "spawn sites fit before stacks");
    if (full) {
        memset(ck->first_site, 0, ck->def_count * sizeof ck->first_site[0]);
        ck->sites = sites;
        ck->site_count = 1;
    }
    ck->root = 0; /* no per-binary namespace limit on the union of hash dependencies */
    if (check(ck))
        return ck->errors;
    ck->sites = NULL;
    ck->root = root;
    check_structural(ck);
    if (!full)
        return check_executable(ck, root, whole_text);
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        uint32_t d = ck->prog[i];
        if ((ck->defs[d].named || d == root)
            && hash_code(&p->hs, ck, d, ck->program_hash[d]) != HASH_OK)
            return UINT32_MAX;
    }
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (!ck->first_site[d])
            continue;
        if (check_executable(ck, d, 0))
            return ck->errors;
        struct program* spawned = &p->program;
        program_begin(spawned, ck, &p->st, &p->co, &p->hs);
        roots_named(spawned);
        uint32_t g = inst_of_def(ck, d);
        /* Main opens all of this binary's own roots, including those only
         * a function child later uses. */
        for (uint32_t i = 0; i < ck->prog_count; i++)
            if (ck->defs[ck->prog[i]].kind == D_PERSIST)
                spawned->named[g] = 1;
        for (uint32_t s = ck->first_site[d]; s; s = sites[s].next) {
            char word[SPAWN_WORD_MAX + 1];
            ck->def = sites[s].def;
            ck->stmt = sites[s].stmt;
            if (roots_spawn_word(spawned, sites[s].node, g, word) >= 0)
                roots_bindings(spawned, sites[s].node, g, word);
        }
        if (ck->errors)
            return ck->errors;
    }
    return check_executable(ck, root, whole_text);
}

/* The last checks of a program, and its identity: the code hash into
 * program_hash and its boot type's digest, which a dependent reads. A text
 * checked whole has no identity. */
static uint32_t program_finish(struct checker* ck, struct passes* p, bool whole_text) {
    uint32_t root = ck->root;
    program_begin(&p->program, ck, &p->st, &p->co, &p->hs);
    uint32_t errors = program_validate(&p->program, NULL);
    if (errors || whole_text)
        return errors;
    if (!ck->executable && hash_code(&p->hs, ck, root, ck->program_hash[root]) != HASH_OK)
        return UINT32_MAX;
    uint32_t t = type_plain(ck, program_arg(ck, root));
    return hash_boot_type(&p->hs, ck, t, p->program.boot_type) == HASH_OK ? 0 : UINT32_MAX;
}

/* The passes over a program whose roots are in place. full: also what a
 * backend needs checked, the dependencies and the storage bindings of every
 * program named by a spawn and the last checks. Without it the passes stop
 * with their reports on out. Returns the errors, each said, or UINT32_MAX
 * for a program refused whole. */
static uint32_t program_passes(
    struct checker* ck, char* after, bool full, bool whole_text, struct out* out) {
    struct passes* p = (struct passes*)(void*)after;
    uint32_t       errors = program_reach(ck, after);
    if (errors == 0)
        errors = program_check(ck, p, full, whole_text);
    if (errors == 0)
        errors = co_mark(&p->co, ck);
    if (errors == 0)
        errors = stacks(&p->st, ck, &p->co, out);
    if (errors == 0)
        errors = coroutines(&p->co, ck, &p->st, out);
    if (errors == 0 && full)
        errors = program_finish(ck, p, whole_text);
    return errors;
}

static int status_of(uint32_t errors) {
    return errors == UINT32_MAX ? 2 : errors != 0 ? 1 : 0;
}

int prepare_program(struct checker* ck, char* after, const char* name) {
    if (!roots(ck, name))
        return 2;
    int status = status_of(program_passes(ck, after, true, name == NULL, NULL));
    ck->whole_text = name == NULL;
    return status;
}

/* The emitter after the passes, its output after it. What it refuses has
 * passed every check: past one of the emitter's own limits, or a refusal
 * lang/program.c lacks, which this line shows. */
static uint32_t emit_program(
    char* after, const char* path, const uint32_t* runtime, struct out* out) {
    struct passes* p = (struct passes*)(void*)after;
    uint32_t       errors = emit((struct emitter*)(void*)(p + 1), &p->program, path, runtime, out);
    if (errors != 0) {
        out_put(p->program.ck->u->err, "lang: refused only by the C emitter\n");
    }
    return errors;
}

int run_program(struct checker* ck, char* after, const char* name, int bld, struct out* out) {
    if (!bld)
        return roots(ck, name) ? status_of(program_passes(ck, after, false, name == NULL, out)) : 2;
    int status = prepare_program(ck, after, name);
    if (status)
        return status;
    const struct unit* u = ck->u;
    return status_of(
        emit_program(after, name != NULL ? name : u->paths + u->files[0].path, NULL, out));
}

/* Same checked G as an app, with three fixed entry signatures. No raw
 * syntax, storage, scheduler or program dependencies on this page. */
int check_runtime(struct checker* ck, char* after, uint32_t exports[3]) {
    static const char* const names[] = {
        "sys.runtime.memcmp", "sys.runtime.memcpy", "sys.runtime.memset"
    };
    for (uint32_t i = 0; i < 3; i++) {
        if (!roots(ck, names[i]))
            return 2;
        exports[i] = ck->root;
    }
    ck->root = 0;
    if (program_reach(ck, after) || check_program_types(ck))
        return 1;
    uint32_t view = type_new(ck, TY_VIEW, TY_BYTE, 0);
    uint32_t str = type_new(ck, TY_SLICE, TY_BYTE, 0);
    for (uint32_t i = 0; i < 3; i++) {
        const struct def* d = &ck->defs[exports[i]];
        uint32_t          params[] = { i ? view : str, i == 2 ? TY_BYTE : str };
        if (d->kind != D_FN || d->nvars || !ck->u->nodes[d->node].c
            || ck->types[d->type].a != type_list(ck, params, 2)
            || type_results(ck, ck->types[d->type].b) != (i ? TY_UNIT : TY_INT))
        {
            out_printf(ck->u->err, "lang: wrong runtime signature for %s\n", names[i]);
            return 1;
        }
    }
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        const struct def* d = &ck->defs[ck->prog[i]];
        if (d->kind == D_GLOBAL || d->kind == D_PERSIST || d->builtin || d->named || d->binary
            || d->bedrock || (d->kind == D_FN && !ck->u->nodes[d->node].c))
        {
            out_put(ck->u->err, "lang: runtime must be freestanding and stateless\n");
            return 1;
        }
    }
    struct passes* p = (struct passes*)(void*)after;
    struct co*     co = &p->co;
    if (co_mark(co, ck) || stacks(&p->st, ck, co, NULL) || coroutines(co, ck, &p->st, NULL))
        return 1;
    for (uint32_t g = 1; g < ck->gnode_count; g++) {
        if (co->root[g] || co->suspends[g]) {
            out_put(ck->u->err, "lang: runtime cannot spawn or suspend\n");
            return 1;
        }
    }
    /* Handle types in prelude signatures alone do not need the scheduler. */
    co->conc = 0;
    program_begin(&p->program, ck, &p->st, co, &p->hs);
    return program_validate(&p->program, exports) != 0;
}

int emit_checked_runtime(char* after, const uint32_t exports[3], struct out* out) {
    return emit_program(after, "sys.runtime", exports, out) != 0;
}

int run_runtime(struct checker* ck, char* after, struct out* out) {
    uint32_t exports[3];
    int      status = check_runtime(ck, after, exports);
    return status ? status : emit_checked_runtime(after, exports, out);
}

/* What the tree's check knows of each definition, by its number, which is
 * the same in every root's checker: the table is a function of the unit. */
struct tree {
    uint8_t  said[DEFS_MAX];    /* enum said */
    bool     held[DEFS_MAX];    /* it has an error or reaches what has one */
    bool     covered[DEFS_MAX]; /* a clean root reached it */
    bool     named[DEFS_MAX];   /* a function a prog names */
    uint32_t users[DEFS_MAX];   /* head of the list of what refers to it, in uses */
    uint32_t work[DEFS_MAX];
    uint32_t use_count; /* 0 before the first error: index 0 ends a list */
    bool     full;      /* uses had no room */
    struct {
        uint32_t from, next;
    } uses[EDGES_MAX]; /* last: written as it fills, so a clean tree costs none of it */
};

static void tree_use(void* arg, uint32_t from, uint32_t to) {
    struct tree* t = arg;
    uint32_t     head = t->users[to];
    if (head != 0 && t->uses[head].from == from) {
        return; /* a definition is walked once, so its uses of one are together */
    }
    if (t->use_count == EDGES_MAX) {
        t->full = true;
        return;
    }
    t->uses[t->use_count].from = from;
    t->uses[t->use_count].next = head;
    t->users[to] = t->use_count++;
}

/* After a pass that found errors: nothing more is said of what has one, and
 * what reaches it is held back. False, said, for a tree whose uses do not
 * fit. Ends the checker's use for this root: the walk resolves the tree. */
static bool tree_hold(struct tree* t, struct checker* ck) {
    uint32_t count = 0;
    for (uint32_t d = 1; d < DEFS_MAX; d++) {
        if (t->said[d] == SAID_UNUSED || t->said[d] == SAID_NOW) {
            t->said[d] = SAID_BEFORE;
        }
        if (t->said[d] == SAID_BEFORE && !t->held[d]) {
            t->held[d] = true;
            t->work[count++] = d;
        }
    }
    if (t->use_count == 0) {
        t->use_count = 1;
        ck->executable = 0; /* as step 1 walks it, so the uses are the same after any pass */
        for (uint32_t d = 1; d < ck->def_count; d++) {
            ck->defs[d].resolved = 0;
        }
        resolve_all(ck, tree_use, t);
    }
    if (t->full) {
        out_printf(ck->u->err, "E004 ?:0 Limit more than %u uses of definitions\n", EDGES_MAX - 1);
        return false;
    }
    /* Bound: a definition is added once. */
    while (count > 0) {
        for (uint32_t e = t->users[t->work[--count]]; e != 0; e = t->uses[e].next) {
            uint32_t from = t->uses[e].from;
            if (!t->held[from]) {
                t->held[from] = true;
                t->work[count++] = from;
            }
        }
    }
    return true;
}

/* Whether anything that is not held back refers to d, by the uses there are. */
static bool tree_used(const struct tree* t, uint32_t d) {
    for (uint32_t e = t->users[d]; e != 0; e = t->uses[e].next) {
        if (!t->held[t->uses[e].from] && t->uses[e].from != d) {
            return true;
        }
    }
    return false;
}

/* One root's checks from a fresh check_begin, those of a program full.
 * count is the unit's definitions. Marks what a clean root reached as
 * covered. Returns the errors, each said, or UINT32_MAX for a fault of the
 * compiler's, said. */
static uint32_t root_checks(
    struct checker* ck, char* after, uint32_t d, uint32_t count, bool full, struct tree* t) {
    if (check_begin(ck, ck->u) != 0 || ck->def_count != count) {
        out_put(ck->u->err, "lang: internal: the definitions changed between two checks\n");
        return UINT32_MAX;
    }
    ck->said = t->said;
    program_add(ck, d);
    ck->root = d;
    uint32_t errors = program_passes(ck, after, full, false, NULL);
    for (uint32_t i = 0; errors == 0 && i < ck->prog_count; i++) {
        t->covered[ck->prog[i]] = true;
    }
    return errors;
}

/* Step 1 of the tree's check (run_tree): every definition of the tree a
 * root, resolved and checked in one checker, counted in defs. In the
 * tree's check (said) a name of nothing keeps no other definition from
 * being checked. What uses the one that has it finds no type there, as
 * with a plain name of nothing. Returns the errors, each said. */
static uint32_t every_definition(struct checker* ck, char* after, uint32_t* defs) {
    /* Bound: one turn per definition of the unit. */
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind != D_VARIANT) {
            program_add(ck, d);
            (*defs)++;
        }
    }
    uint32_t errors = program_reach(ck, after);
    if (errors != 0 && (ck->said == NULL || ck->errors == 0)) {
        return errors; /* or the tree was refused whole */
    }
    for (uint32_t d = 1; errors != 0 && d < ck->def_count; d++) {
        if (ck->said[d] == SAID_NOW) {
            ck->said[d] = SAID_BEFORE; /* the checker would name it again */
        }
    }
    return check(ck);
}

/* During identity lookup diagnostics from an unrelated live edit do not
 * belong to the selected program. Its final build reports its own errors. */
static void skip_candidate_error(void* arg, const char* bytes, uint32_t len) {
    (void)arg;
    (void)bytes;
    (void)len;
}

int run_find_program(
    struct checker* ck,
    char*           after,
    const uint8_t   want[32],
    char            name[DEF_STR_MAX],
    int (*expired)(void)) {
    memset(ck->program_hash, 0, ck->def_count * sizeof ck->program_hash[0]);
    if (expired())
        return 0;
    struct out  quiet = { skip_candidate_error, NULL };
    struct out* err = ck->u->err;
    ck->u->err = &quiet;
    uint32_t defs = 0;
    int      whole = every_definition(ck, after, &defs) == 0;
    if (whole)
        check_structural(ck);
    int found = 0;
    /* Nearly every program that is started is a main. The deadline check
     * may cross into Bedrock. Check before each candidate's expensive work
     * and every 64 definitions through the scan. */
    for (int mains = 1; mains >= 0 && !found; mains--) {
        for (uint32_t d = 1; d < ck->def_count; d++) {
            const struct node* f = &ck->u->nodes[ck->defs[d].node];
            int                candidate =
                ck->defs[d].kind == D_FN && !f->b && f->c && (!f->a || !ck->u->nodes[f->a].next)
                && tok_is(ck, ck->defs[d].tok, "main") == mains;
            if ((candidate || (d - 1) % 64 == 0) && expired())
                break;
            if (!candidate)
                continue;
            if (!whole) {
                /* A session can contain an unfinished sibling. Use the same
                 * reachable check as hashing one definition by name. */
                if (check_begin(ck, ck->u))
                    break;
                program_add(ck, d);
                if (program_reach(ck, after) || check(ck))
                    continue;
                check_structural(ck);
            }
            if (program_arg(ck, d) == TY_ERR)
                continue;
            uint8_t digest[32];
            if (hash_code((struct hasher*)(void*)after, ck, d, digest) != HASH_OK)
                continue;
            memcpy(ck->program_hash[d], digest, 32);
            if (!found && !memcmp(want, digest, 32)) {
                def_str(ck, d, name);
                found = 1;
                if (!mains || !whole)
                    break;
            }
        }
    }
    ck->u->err = err;
    return found;
}

/* Explicit whole-tree check for a directory or graph revision
 * (docs/source.md 6), in three steps.
 *
 * 1. Every definition of the tree is a root: each resolves, and each is
 *    checked, a function without type variables or block parameters as
 *    its one instance. One pass, so a type error is said once however
 *    many programs reach it.
 * 2. Every function named main, and every function a prog names
 *    (docs/source.md 6), is a program: checked as lang build dir program
 *    does it, the stacks pass, the coroutine pass and the last checks
 *    (lang/program.c). So a tree that checks holds no main and no program
 *    a prog names that G refuses to build, and a function named
 *    main that is no program's root, one with a result, is refused as
 *    build refuses it. Each is counted once, however many progs name it.
 * 3. Every definition that no root so far reached is a root of its own,
 *    in the order written, for the stacks pass and the coroutine pass:
 *    what those say of a function (a root that escapes, a handle moved
 *    twice) is as wrong in one nothing calls yet. Not the last checks: what
 *    they refuse, a raw fn, is fine until a program reaches it.
 *
 * Decision: an error holds back the roots that reach it and nothing else,
 * so one that stays, a name that only a build supplies, hides no error
 * beside it. The first pass that finds errors in a definition says them,
 * and later ones stay silent about it (enum said): the checker would name
 * again what the resolver already has. What met a type that failed in
 * another definition stays silent too: its next error can be that one's,
 * and to correct it would break what is right. So these wait until the
 * first is gone.
 * Decision: the roots of steps 2 and 3 are checked one at a time, each
 * from check_begin, since those passes read the program from the
 * checker's tables: a program's stacks are counted over what its root
 * reaches. The resolver has by
 * then rewritten the dotted names that are qualified names (N_FIELD to
 * N_NAME, lang/resolve.c) and resolves them again as what they became:
 * the same definition, but ref_keep, which only a rendering reads, is not
 * to be relied on after this.
 * Decision: a function with type variables or block parameters is checked
 * once per use (lang/check.c, check_def), so one that nothing in the tree
 * uses is held to its syntax and to its qualified names alone. No program
 * holds it, and main is not one: step 2 refuses a generic main.
 * An error of no definition, a full table, ends the check. So does step 1
 * in a tree whose names do not build, as when one is defined twice: no root
 * can begin there.
 * Step 1 holds the whole tree in the tables of one program (TYPES_MAX,
 * GNODES_MAX, EDGES_MAX), and says E004 when it does not fit: a tree of
 * some 65,536 instances and blocks, where the unit holds 65,535
 * definitions and SRC_MAX of text.
 * Step 3 costs a check_begin for each root, which is the tree's size
 * again: 180 microseconds a root with 4,000 definitions no program
 * reaches, 0.7 s for that tree, under the sanitizers. One run for all of
 * them would count their stacks together, which is no program's count.
 * Print one summary for a tree without errors. */
int run_tree(struct checker* ck, char* after, struct out* out) {
    static struct tree t;
    uint32_t           count = ck->def_count;
    uint32_t           defs = 0;
    uint32_t           programs = 0;
    bool               tables = ck->errors == 0; /* check_begin's, which each root begins with */
    memset(&t, 0, offsetof(struct tree, uses));
    ck->said = t.said;
    bool failed = every_definition(ck, after, &defs) != 0;
    /* What step 1's resolver marked, read before step 2's check_begin
     * makes the definitions again. */
    for (uint32_t d = 1; d < count; d++) {
        t.named[d] = ck->defs[d].kind == D_FN && ck->defs[d].named;
    }
    if (failed && (!tables || ck->errors == 0 || t.said[0] != SAID_NOTHING || !tree_hold(&t, ck))) {
        return 1;
    }
    /* Step 2, then step 3 in two turns. With programs held back, much that
     * only they reached is left: first what nothing else uses, since each
     * such root covers what it reaches, then what is in cycles.
     * Bound: three turns of one each per definition of the unit. */
    for (int turn = 2; turn <= 4; turn++) {
        for (uint32_t d = 1; d < count; d++) {
            bool program =
                ck->defs[d].kind == D_FN && (t.named[d] || tok_is(ck, ck->defs[d].tok, "main"));
            if (t.held[d] || (turn == 2 ? !program : ck->defs[d].kind == D_VARIANT || t.covered[d])
                || (turn == 3 && tree_used(&t, d)))
            {
                continue;
            }
            uint32_t errors = root_checks(ck, after, d, count, turn == 2, &t);
            if (errors == UINT32_MAX) {
                return 2;
            }
            if (errors != 0 && (t.said[0] != SAID_NOTHING || !tree_hold(&t, ck))) {
                return 1;
            }
            failed |= errors != 0;
            programs += turn == 2;
        }
    }
    if (failed) {
        return 1;
    }
    out_printf(out, "%u definitions, %u programs\n", defs, programs);
    return 0;
}
