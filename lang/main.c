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
 *   lang fmt src                     the path of every file that is not its
 *                                    own canonical form, one per line
 *   lang fmt src src/apps/hello.g    the canonical form of that file, named
 *                                    as the list names it: every reference
 *                                    short, the definitions in the order
 *                                    written
 *   lang fmt src apps.hello.main     the short form of one definition
 *   lang full src apps.hello.main    its full form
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

enum command { C_FMT, C_FULL, C_CHECK, C_BUILD, C_HASH };

static int usage(void) {
    fputs(
        "usage: lang build dir program | lang check dir program | lang fmt dir [file | name] | "
        "lang full dir name | lang hash dir name\n"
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

/* fmt of one file of a tree, named by its path, and fmt and full of one
 * definition, named by its full name. */
static int render(struct checker* ck, struct unit* u, enum command cmd, const char* name) {
    if (cmd == C_FMT && strchr(name, '/') != NULL) {
        for (uint32_t f = 0; f < u->file_count; f++) {
            if (strcmp(u->paths + u->files[f].path, name) == 0) {
                fmt_file(u, f, FMT_SHORT);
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
    fmt_one(u, ck->defs[d].node, cmd == C_FULL ? FMT_FULL : FMT_SHORT);
    return write_out(u, name);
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
    } else {
        return usage();
    }
    if (stat(argv[2], &sb) != 0) {
        fprintf(stderr, "lang: cannot open %s\n", argv[2]);
        return 2;
    }
    int         tree = S_ISDIR(sb.st_mode);
    const char* name = argc == 4 ? argv[3] : NULL;
    /* What each form takes: a program for check and build of a tree, a
     * definition for full and hash; a text is rendered whole and built from
     * its main, and hash takes one of its definitions. */
    if (cmd == C_HASH ? name == NULL
        : tree        ? (name == NULL && cmd != C_FMT)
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
    size_t emitted =
        cmd == C_BUILD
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
        if (cmd == C_CHECK || cmd == C_BUILD) {
            status = compile(ck, &u, (char*)(ck + 1), cmd, name);
        } else if (cmd == C_HASH) {
            status = hash(ck, (char*)(ck + 1), name);
        } else if (errors != 0) {
            status = 1; /* a name defined twice: what a reference means is not known */
        } else {
            resolve_all(ck);
            status = name != NULL ? render(ck, &u, cmd, name) : list_unformatted(&u);
        }
    }
    free(arena);
    return status;
}
