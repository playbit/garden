/* lang/main.c: the commands of the Garden app language's compiler
 * (docs/lang_plan.md 2, docs/lang.md 2 "Namespaces and files").
 *
 * Of a source tree, a directory in which a file is a namespace
 * (lang/tree.c):
 *
 *   lang build src apps.hello.main   the program rooted at that function:
 *                                    checks, the stacks and coroutine passes,
 *                                    its C on stdout (lang_plan.md A4, A6)
 *   lang check src apps.hello.main   the same without the C: the stack
 *                                    report and the suspension report on
 *                                    stdout when clean (lang.md 5)
 *   lang check src                   the tree's check (check_tree, below):
 *                                    every definition, and every function
 *                                    named main as build takes it; one
 *                                    line on stdout when clean, the
 *                                    definitions and the programs counted
 *   lang fmt src                     the path of every file that is not its
 *                                    own canonical form, one per line
 *   lang fmt src src/apps/hello.g    the canonical form of that file, named
 *                                    as the list names it: every reference
 *                                    short, the definitions in the order
 *                                    written
 *   lang fmt src apps.hello.main     the short form of one definition
 *   lang full src apps.hello.main    its full form
 *   lang full src src/apps/hello.g   the file with every definition in its
 *                                    full form: what reads back as the same
 *                                    tree whatever else is added to it
 *   lang list src apps.clicker       the namespace's listing (lang/fmt.c,
 *                                    fmt_list): a line a definition, the
 *                                    headings, the namespaces under it; the
 *                                    root's without a name
 *   lang show src apps.clicker.put   the definition, then the comment and
 *                                    the head of each definition it refers
 *                                    to (lang/read.c)
 *   lang find src put                the definitions named so, by a full
 *                                    name or its last words, and under each
 *                                    the places that refer to it
 *   lang hash src apps.hello.main    its two hashes (lang/hash.c): one line,
 *                                    the text hash, the code hash and the
 *                                    name; a program's hash is its root's
 *                                    code hash
 *
 * Of a text, any number of definitions put into the root namespace, which
 * is how the compiler's tests and the documentation's examples are written:
 *
 *   lang fmt file.g           its canonical rendering, names and order as
 *                             written
 *   lang check file.g         checks every definition, then the reports
 *   lang check file.g name    checks one definition and what it reaches
 *   lang build file.g         the C of the program rooted at its main
 *   lang hash file.g name     the two hashes of one definition, over what
 *                             it reaches: lang build file.g roots every
 *                             definition of the text, so it builds more
 *                             than its main's hash covers
 *
 * A program is its root and what the root reaches (lang/resolve.c); only
 * that is checked and emitted, whatever else the tree holds.
 * Decision: a text sees the root namespace of the tree beside the
 * compiler and no other: the file prelude.g of ../src from the binary's
 * directory, which the Makefile puts at _build/lang; run as a bare name,
 * the current directory is taken as the repository. That file is the
 * prelude, which every program has. A test of qualified names is a tree.
 * Decision: a file of the tree is told from a definition's name by its
 * "/", which the list's paths have and no name has.
 * A syntax or check error is one line on stderr in the format of lang.md
 * section 5 and the exit status is 1; a problem with a file, the tree or
 * the command is a message on stderr and status 2. Everything a compile
 * needs is one allocation, released at exit. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "lang/emit.h"
#include "lang/hash.h"

enum command { C_FMT, C_FULL, C_CHECK, C_BUILD, C_HASH, C_LIST, C_SHOW, C_FIND };

static int usage(void) {
    fputs(
        "usage: lang build dir program | lang check dir [program] | lang fmt dir [file | name] | "
        "lang full dir file | lang full dir name | lang hash dir name\n"
        "       lang list dir [namespace] | lang show dir name | lang find dir name\n"
        "       lang fmt file.g | lang check file.g [name] | lang build file.g | "
        "lang hash file.g name\n",
        stderr);
    return 2;
}

/* The tree beside the compiler: the directory of the binary, up one, src. */
static void beside(const char* argv0, char* path, size_t max) {
    const char* slash = strrchr(argv0, '/');
    if (slash == NULL) {
        snprintf(path, max, "src");
        return;
    }
    snprintf(path, max, "%.*s/../src", (int)(slash - argv0), argv0);
}

static int write_out(const struct unit* u, const char* what) {
    if (u->out_overflow) {
        fprintf(stderr, "lang: the rendering of %s does not fit %u bytes\n", what, OUT_MAX);
        return 2;
    }
    if (fwrite(u->out, 1, u->out_len, stdout) != u->out_len) {
        fputs("lang: cannot write the rendering\n", stderr);
        return 2;
    }
    return 0;
}

/* lang fmt dir: the files that are not their own canonical form. */
static int list_unformatted(struct unit* u) {
    for (uint32_t f = 0; f < u->file_count; f++) {
        const struct file* file = &u->files[f];
        const char*        path = u->paths + file->path;
        fmt_file(u, f, FMT_SHORT);
        if (u->out_overflow) {
            fprintf(stderr, "lang: the rendering of %s does not fit %u bytes\n", path, OUT_MAX);
            return 2;
        }
        if (u->out_len != file->src_len
            || memcmp(u->out, u->src + file->src_off, file->src_len) != 0)
        {
            printf("%s\n", path);
        }
    }
    return 0;
}

/* The roots of the program: the definition named, or every definition of
 * the text in the order written. Returns 0, said, when the name names none. */
static int roots(struct checker* ck, const struct unit* u, const char* name) {
    if (name != NULL) {
        uint32_t d = names_full(ck, name);
        if (d == 0) {
            fprintf(stderr, "lang: no definition named %s\n", name);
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

/* hash: the definition and what it reaches checked, then its two hashes.
 * The stacks and coroutine passes are not run: a hash does not say that
 * the program builds. */
static int hash(struct checker* ck, char* after, const char* name) {
    if (!roots(ck, ck->u, name)) {
        return 2;
    }
    if (program_reach(ck) != 0 || check(ck) != 0) {
        return 1;
    }
    return hash_print((struct hasher*)(void*)after, ck, ck->root, name, stdout) != 0 ? 2 : 0;
}

/* check and build: the program's checks, its reports or its C. */
static int compile(
    struct checker* ck, struct unit* u, char* after, enum command cmd, const char* name) {
    struct stacks* st = (struct stacks*)(void*)after;
    struct co*     co = (struct co*)(void*)(st + 1);
    int            bld = cmd == C_BUILD;
    if (!roots(ck, u, name)) {
        return 2;
    }
    if (program_reach(ck) != 0) {
        return 1; /* a qualified name of nothing: the checker would misread it */
    }
    uint32_t errors = check(ck);
    if (errors == 0) {
        errors = stacks(st, ck, bld ? NULL : stdout);
    }
    if (errors == 0) {
        errors = coroutines(co, ck, st, bld ? NULL : stdout);
    }
    if (errors == 0 && bld) {
        struct emitter* em = (struct emitter*)(void*)(co + 1);
        errors = emit(em, ck, st, co, name != NULL ? name : u->paths + u->files[0].path, stdout);
    }
    return errors == UINT32_MAX ? 2 : errors != 0 ? 1 : 0;
}

/* One root's checks from a fresh check_begin: it and what it reaches
 * resolved and checked, then the stacks pass and the coroutine pass, and
 * for a program the emitter's refusals, its C written nowhere. count is
 * the unit's definitions, numbered as they were: the table is a function
 * of the unit. Marks what the root reached in covered. Returns the
 * errors, each said, or UINT32_MAX for a fault of the compiler's, said. */
static uint32_t root_checks(
    struct checker* ck, char* after, uint32_t d, uint32_t count, int program, uint8_t* covered) {
    struct stacks*  st = (struct stacks*)(void*)after;
    struct co*      co = (struct co*)(void*)(st + 1);
    struct emitter* em = (struct emitter*)(void*)(co + 1);
    char            name[DEF_STR_MAX];
    if (check_begin(ck, ck->u) != 0 || ck->def_count != count) {
        fputs("lang: internal: the definitions changed between two checks\n", stderr);
        return UINT32_MAX;
    }
    program_add(ck, d);
    ck->root = d;
    uint32_t errors = program_reach(ck);
    if (errors == 0) {
        errors = check(ck);
    }
    if (errors == 0) {
        errors = stacks(st, ck, NULL);
    }
    if (errors == 0) {
        errors = coroutines(co, ck, st, NULL);
    }
    if (errors == 0 && program) {
        errors = emit(em, ck, st, co, def_str(ck, d, name), NULL);
    }
    for (uint32_t i = 0; i < ck->prog_count; i++) {
        covered[ck->prog[i]] = 1;
    }
    return errors;
}

/* lang check dir: the tree's check, what docs/source.md 6 asks of a
 * namespace before a commit of it may advance a ref. Three steps, each
 * run only when the one before is clean:
 *
 * 1. Every definition of the tree is a root: each resolves, and each is
 *    checked, a function without type variables or block parameters as
 *    its one instance. One pass, so a type error is said once however
 *    many programs reach it.
 * 2. Every function named main is a program: checked as lang build dir
 *    program does it, the stacks pass, the coroutine pass and the
 *    emitter's refusals, with no C written. So a tree that checks holds
 *    no main that does not build, and a function named main that is no
 *    program's root, one with a parameter, is refused as build refuses it.
 * 3. Every definition that no root so far reached is a root of its own,
 *    in the order written, for the stacks pass and the coroutine pass:
 *    what those say of a function (a root that escapes, a handle moved
 *    twice) is as wrong in one nothing calls yet. Not the emitter: a
 *    declaration without a body is fine until a program reaches it.
 *
 * Decision: the roots of steps 2 and 3 are checked one at a time, each
 * from check_begin, since those passes read the program from the
 * checker's tables: a program's stacks are counted over what its root
 * reaches, and one program has one boot channel type. The resolver has by
 * then rewritten the dotted names that are qualified names (N_FIELD to
 * N_NAME, lang/resolve.c) and resolves them again as what they became:
 * the same definition, but ref_keep, which only a rendering reads, is not
 * to be relied on after this.
 * Decision: the check ends at the first root of steps 2 and 3 that fails.
 * A function two programs reach would say its error once for each, and no
 * line says which program it was said for.
 * Decision: a function with type variables or block parameters is checked
 * once per use (lang/check.c, check_def), so one that nothing in the tree
 * uses is held to its syntax and to its qualified names alone. No program
 * holds it, and main is not one: step 2 refuses a main with a parameter.
 * Step 1 holds the whole tree in the tables of one program (TYPES_MAX,
 * GNODES_MAX, EDGES_MAX), and says E004 when it does not fit: a tree of
 * some 65,536 instances and blocks, where the unit holds 65,535
 * definitions and a megabyte of text.
 * Step 3 costs a check_begin for each root, which is the tree's size
 * again: 180 microseconds a root with 4,000 definitions no program
 * reaches, 0.7 s for that tree, under the sanitizers. One run for all of
 * them would count their stacks together, which is no program's count.
 * The reports of a program are not printed: one line says what was
 * checked. */
static int check_tree(struct checker* ck, char* after) {
    static uint8_t covered[DEFS_MAX];
    uint32_t       count = ck->def_count;
    uint32_t       defs = 0;
    uint32_t       programs = 0;
    for (uint32_t d = 1; d < count; d++) {
        if (ck->defs[d].kind != D_VARIANT) {
            program_add(ck, d);
            defs++;
        }
    }
    if (program_reach(ck) != 0 || check(ck) != 0) {
        return 1;
    }
    memset(covered, 0, sizeof covered);
    /* Bound, both loops: one turn per definition of the unit. */
    for (uint32_t d = 1; d < count; d++) {
        if (ck->defs[d].kind != D_FN || !tok_is(ck, ck->defs[d].tok, "main")) {
            continue;
        }
        uint32_t errors = root_checks(ck, after, d, count, 1, covered);
        if (errors != 0) {
            return errors == UINT32_MAX ? 2 : 1;
        }
        programs++;
    }
    for (uint32_t d = 1; d < count; d++) {
        if (ck->defs[d].kind == D_VARIANT || covered[d]) {
            continue;
        }
        uint32_t errors = root_checks(ck, after, d, count, 0, covered);
        if (errors != 0) {
            return errors == UINT32_MAX ? 2 : 1;
        }
    }
    printf("%u definitions, %u programs\n", defs, programs);
    return 0;
}

/* fmt and full of one file of a tree, named by its path, and of one
 * definition, named by its full name. */
static int render(struct checker* ck, struct unit* u, enum command cmd, const char* name) {
    enum fmt_form form = cmd == C_FULL ? FMT_FULL : FMT_SHORT;
    if (strchr(name, '/') != NULL) {
        for (uint32_t f = 0; f < u->file_count; f++) {
            if (strcmp(u->paths + u->files[f].path, name) == 0) {
                fmt_file(u, f, form);
                return write_out(u, name);
            }
        }
        fprintf(stderr, "lang: no file %s in the tree\n", name);
        return 2;
    }
    uint32_t d = names_full(ck, name);
    if (d == 0) {
        fprintf(stderr, "lang: no definition named %s\n", name);
        return 2;
    }
    fmt_one(u, ck->defs[d].node, form);
    return write_out(u, name);
}

/* The namespace with the full name s, the root for no name; 0 for none
 * such, which a name with an empty word, "lib.", is. */
static uint32_t ns_full(const struct unit* u, const char* s) {
    uint32_t ns = NS_ROOT;
    /* Bound: each turn consumes a word and its dot. */
    while (s != NULL && ns != 0) {
        const char* dot = strchr(s, '.');
        ns = ns_child(u, ns, s, dot != NULL ? (uint32_t)(dot - s) : (uint32_t)strlen(s));
        s = dot != NULL ? dot + 1 : NULL;
    }
    return ns;
}

/* list, show and find: the listing rendered and written. */
static int read_out(struct checker* ck, struct unit* u, enum command cmd, const char* name) {
    int status = 0;
    if (cmd == C_LIST) {
        uint32_t ns = ns_full(u, name);
        if (ns == 0) {
            fprintf(stderr, "lang: no namespace named %s\n", name);
            return 2;
        }
        fmt_list(u, ns);
    } else {
        status = cmd == C_SHOW ? read_show(ck, name) : read_find(ck, name);
    }
    return status != 0 ? status : write_out(u, name != NULL ? name : "the root namespace");
}

int main(int argc, char** argv) {
    enum command cmd = C_FMT;
    struct stat  sb;
    if (argc < 3 || argc > 4) {
        return usage();
    }
    if (strcmp(argv[1], "fmt") == 0) {
        cmd = C_FMT;
    } else if (strcmp(argv[1], "full") == 0) {
        cmd = C_FULL;
    } else if (strcmp(argv[1], "check") == 0) {
        cmd = C_CHECK;
    } else if (strcmp(argv[1], "build") == 0) {
        cmd = C_BUILD;
    } else if (strcmp(argv[1], "hash") == 0) {
        cmd = C_HASH;
    } else if (strcmp(argv[1], "list") == 0) {
        cmd = C_LIST;
    } else if (strcmp(argv[1], "show") == 0) {
        cmd = C_SHOW;
    } else if (strcmp(argv[1], "find") == 0) {
        cmd = C_FIND;
    } else {
        return usage();
    }
    if (stat(argv[2], &sb) != 0) {
        fprintf(stderr, "lang: cannot open %s\n", argv[2]);
        return 2;
    }
    int         tree = S_ISDIR(sb.st_mode);
    const char* name = argc == 4 ? argv[3] : NULL;
    int         reading = cmd == C_LIST || cmd == C_SHOW || cmd == C_FIND;
    /* What each form takes: a program for build of a tree, a program or
     * nothing for check, a definition for full and hash; a text is rendered
     * whole and built from its main, and hash takes one of its definitions.
     * The reading commands are a tree's: a namespace or nothing for list, a
     * name for show and find. */
    if (reading         ? (!tree || (name == NULL && cmd != C_LIST))
        : cmd == C_HASH ? name == NULL
        : tree          ? (name == NULL && cmd != C_FMT && cmd != C_CHECK)
                        : (cmd == C_FULL || (name != NULL && cmd != C_CHECK)))
    {
        return usage();
    }
    int plain = !tree && cmd == C_FMT; /* a text rendered as written: no names needed */
    /* One arena: the tokens, the nodes, the files and namespaces, what the
     * resolver records, the rendering and the text; then the checker's
     * tables, the stacks pass's, the coroutine pass's and, for build, the
     * emitter's with its output; for hash, the hasher's after the checker's. */
    size_t at_nodes = (size_t)LEX_TOKENS_MAX * sizeof(struct tok);
    size_t at_files = at_nodes + (size_t)AST_NODES_MAX * sizeof(struct node);
    size_t at_nss = at_files + (size_t)FILES_MAX * sizeof(struct file);
    size_t at_tok_def = at_nss + (size_t)NS_MAX * sizeof(struct ns);
    size_t at_ref_ns = at_tok_def + (size_t)LEX_TOKENS_MAX * sizeof(uint32_t);
    size_t at_ref_keep = at_ref_ns + (size_t)AST_NODES_MAX * sizeof(uint32_t);
    size_t at_tok_local = (at_ref_keep + AST_NODES_MAX + 3) & ~(size_t)3;
    size_t at_out = at_tok_local + (size_t)LEX_TOKENS_MAX * sizeof(uint32_t);
    size_t at_src = at_out + OUT_MAX;
    size_t at_paths = at_src + SRC_MAX + 1;
    size_t text = (at_paths + PATHS_MAX + 15) & ~(size_t)15;
    size_t passes =
        plain ? 0
        : cmd == C_HASH
            ? sizeof(struct checker) + sizeof(struct hasher)
            : sizeof(struct checker) + sizeof(struct stacks) + sizeof(struct co);
    int    whole = cmd == C_CHECK && tree && name == NULL; /* the tree's check */
    size_t emitted =
        cmd == C_BUILD || whole
            ? sizeof(struct emitter) + EMIT_TYPES_MAX + EMIT_DECLS_MAX + EMIT_CODE_MAX
                  + EMIT_FRAME_MAX
            : 0;
    char* arena = malloc(text + passes + emitted);
    if (arena == NULL) {
        fputs("lang: out of memory\n", stderr);
        return 2;
    }
    /* The arrays first, aligned as malloc aligns; the text after them. */
    struct unit u;
    memset(&u, 0, sizeof u);
    u.toks = (struct tok*)(void*)arena;
    u.nodes = (struct node*)(void*)(arena + at_nodes);
    u.files = (struct file*)(void*)(arena + at_files);
    u.nss = (struct ns*)(void*)(arena + at_nss);
    u.out = arena + at_out;
    u.src = arena + at_src;
    u.paths = arena + at_paths;
    if (!plain) {
        u.tok_def = (uint32_t*)(void*)(arena + at_tok_def);
        u.ref_ns = (uint32_t*)(void*)(arena + at_ref_ns);
        u.ref_keep = (uint8_t*)(arena + at_ref_keep);
        u.tok_local = (uint32_t*)(void*)(arena + at_tok_local);
    }
    char src_dir[4096];
    beside(argv[0], src_dir, sizeof src_dir);
    int status = 0;
    if (tree ? !tree_load(&u, argv[2], 0)
             : !tree_text(&u, argv[2]) || (!plain && !tree_load(&u, src_dir, 1)))
    {
        status = 2;
    } else if (parse(&u) != 0) {
        status = 1;
    } else if (plain) {
        fmt_file(&u, 0, FMT_WRITTEN);
        status = write_out(&u, argv[2]);
    } else {
        struct checker* ck = (struct checker*)(void*)(arena + text);
        uint32_t        errors = check_begin(ck, &u);
        if (whole) {
            status = check_tree(ck, (char*)(ck + 1));
        } else if (cmd == C_CHECK || cmd == C_BUILD) {
            status = compile(ck, &u, (char*)(ck + 1), cmd, name);
        } else if (cmd == C_HASH) {
            status = hash(ck, (char*)(ck + 1), name);
        } else if (errors != 0) {
            status = 1; /* a name defined twice: what a reference means is not known */
        } else {
            resolve_all(ck);
            status = reading      ? read_out(ck, &u, cmd, name)
                   : name != NULL ? render(ck, &u, cmd, name)
                                  : list_unformatted(&u);
        }
    }
    free(arena);
    return status;
}
