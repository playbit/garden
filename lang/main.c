/* lang/main.c: the commands of the Garden app language's compiler
 * (docs/lang_plan.md 2, docs/lang.md 2 "Namespaces and files").
 *
 * Of a source tree, a directory in which a file is a namespace
 * (lang/dir.c):
 *
 *   lang build src tests.hello.main   the program rooted at that function:
 *                                    checks, the stacks and coroutine passes,
 *                                    its C on stdout (lang_plan.md A4, A6)
 *   lang check src tests.hello.main   the same without the C: the stack
 *                                    report and the suspension report on
 *                                    stdout when clean (lang.md 5)
 *   lang check src tests.hello.main f  every check of build's, and what the
 *                                    program requires into the file f, as
 *                                    build writes it: its identity and the
 *                                    programs it names
 *   lang check src out/ name...      that of each program named, from one
 *                                    reading of the tree: into out/name.deps
 *                                    what it requires, into out/name.err its
 *                                    diagnostics, and its status in a line
 *                                    on stdout, in the order named
 *   lang check src                   the tree's check (lang/run.c, run_tree):
 *                                    every definition, and every function
 *                                    named main as build takes it; one
 *                                    line on stdout when clean, the
 *                                    definitions and the programs counted
 *   lang fmt src                     the path of every file that is not its
 *                                    own canonical form, one per line
 *   lang fmt src src/tests/hello.g    the canonical form of that file, named
 *                                    as the list names it: every reference
 *                                    short, the definitions in the order
 *                                    written
 *   lang fmt src tests.hello.main     the short form of one definition
 *   lang full src tests.hello.main    its full form
 *   lang full src src/tests/hello.g   the file with every definition in its
 *                                    full form: what reads back as the same
 *                                    tree whatever else is added to it
 *   lang fmt src src/tests/           the canonical form of every file under
 *                                    that directory of the tree, src/ for
 *                                    all of it, in one run: before each
 *                                    file's, a line of how many lines it is
 *                                    and the file's path
 *   lang full src src/               the same of their full forms
 *   lang list src tests.clicker       the namespace's listing (lang/fmt.c,
 *                                    fmt_list): a line a definition, the
 *                                    headings, the namespaces under it; the
 *                                    root's without a name
 *   lang show src std.scene.put [80]      the definition, then the comment and
 *                                    the head of each definition it refers
 *                                    to (lang/read.c); with a width, 20 to
 *                                    400 columns, laid out to fit it
 *                                    (lang/fmt.c, fmt_shown)
 *   lang find src put                the definitions named so, by a full
 *                                    name or its last words. With --refs,
 *                                    include the places that refer to each
 *   lang hash src tests.hello.main    its two hashes (lang/hash.c): one line,
 *                                    the text hash, the code hash and the
 *                                    name; a program's hash is its root's
 *                                    code hash
 *   lang mains src                   the qualified name of each namespace main function
 *   lang sources src name...         the bound source hash of each definition, as sourceof
 *                                    gives it, from one reading of the tree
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
 * Of a text a model is writing (docs/lang.md 6, "The cursor"):
 *
 *   lang cursor               a request on stdin, a length line and that many
 *                             bytes, answered with a line: complete, viable,
 *                             final and the first error, or refused
 *   lang cursor src           every definition of the tree cut at its tokens'
 *                             ends and middles and its lines' ends: none may
 *                             be final, and each whole is complete
 *
 * Of the source graph, a store in a file (lang/cmdgraph.c, docs/lang.md 2,
 * "The source graph"):
 *
 *   lang graph store operation [arguments]
 *
 * A program is its root and what the root reaches (lang/resolve.c); only
 * that is checked and emitted, whatever else the tree holds.
 * A standalone text loads the prelude and standard device bindings from
 * ../src beside the compiler (src under the current directory for a bare
 * command name). Other library definitions belong to a source tree.
 * Decision: a file of the tree is told from a definition's name by its
 * "/", which the list's paths have and no name has, and a directory from a
 * file by the "/" at its end.
 * A syntax or check error is one line on stderr in the format of lang.md
 * section 5 and the exit status is 1; a problem with a file, the tree or
 * the command is a message on stderr and status 2. Everything a compile
 * needs is one allocation, released at exit. This file and
 * lang/cmdgraph.c are the only ones of lang that name the process's
 * streams: the library says things through the two sinks main binds to
 * stdout and stderr (lang/out.h). */
#define _DEFAULT_SOURCE 1 /* fork, sysconf */
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include "lang/mirror.h"
#include "lang/graph_in.h"
#include "lib/sha256.h"

enum command {
    C_FMT,
    C_FULL,
    C_CHECK,
    C_CHECK_EACH,
    C_BUILD,
    C_HASH,
    C_LIST,
    C_SHOW,
    C_FIND,
    C_REFS,
    C_MAINS,
    C_ASSETS,
    C_SOURCES
};

static int usage(void) {
    fputs(
        "usage: lang build dir program [requirements] | "
        "lang check dir [program [requirements]] | lang check dir out/ program... | "
        "lang fmt dir [file | dir/ | name] | lang full dir file | lang full dir dir/ | "
        "lang full dir name | lang hash dir name\n"
        "       lang list dir [namespace] | lang show dir name [columns] | lang find dir name "
        "[--refs] | "
        "lang mains dir | lang sources dir name... | lang assets dir program | lang blob file\n"
        "       lang fmt file.g | lang check file.g [name] | lang build file.g | "
        "lang hash file.g name\n"
        "       lang graph store operation [arguments] | lang cursor [dir]\n",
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

/* A sink of lang's library (lang/out.h) on a stream of the process. A
 * write that fails leaves the stream's error set, which written says. */
static void stream_write(void* arg, const char* bytes, uint32_t len) {
    fwrite(bytes, 1, len, (FILE*)arg);
}

/* The command's status, or 2, said, when stdout did not take all that
 * was written to it. */
static int written(int status) {
    if (fflush(stdout) != 0 || ferror(stdout)) {
        fputs("lang: cannot write stdout\n", stderr);
        return 2;
    }
    return status;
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

/* fmt and full of every file under a directory of a tree, named as the
 * list names its files, to the "/" at its end: the tree's own directory for
 * every file. Before each file's form is a line of the form's count of
 * lines and the file's path, which is what tells the files apart in the one
 * text: a form ends every line it has (lang/fmt.c, fmt_file), so the next
 * file's line follows the count's last. */
static int render_under(struct unit* u, enum fmt_form form, const char* dir) {
    size_t   dir_len = strlen(dir);
    uint32_t found = 0;
    for (uint32_t f = 0; f < u->file_count; f++) {
        const char* path = u->paths + u->files[f].path;
        if (strncmp(path, dir, dir_len) != 0) {
            continue;
        }
        fmt_file(u, f, form);
        if (!u->out_overflow) { /* write_out says the one that did not fit */
            uint32_t lines = 0;
            for (uint32_t i = 0; i < u->out_len; i++) { /* Bound: the bytes rendered */
                lines += u->out[i] == '\n';
            }
            printf("%u %s\n", lines, path);
        }
        int status = write_out(u, path);
        if (status != 0) {
            return status;
        }
        found++;
    }
    if (found == 0) {
        fprintf(stderr, "lang: no file under %s in the tree\n", dir);
        return 2;
    }
    return 0;
}

/* fmt and full of one file of a tree, named by its path, of the files
 * under a directory of it, and of one definition, named by its full name. */
static int render(struct checker* ck, struct unit* u, enum command cmd, const char* name) {
    enum fmt_form form = cmd == C_FULL ? FMT_FULL : FMT_SHORT;
    size_t        len = strlen(name);
    if (len != 0 && name[len - 1] == '/') {
        return render_under(u, form, name);
    }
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

/* list, show and find: the listing rendered and written. */
static int read_out(
    struct checker* ck, struct unit* u, enum command cmd, const char* name, uint32_t columns) {
    int status = 0;
    if (cmd == C_LIST) {
        uint32_t ns = ns_full(u, name);
        if (ns == 0) {
            fprintf(stderr, "lang: no namespace named %s\n", name);
            return 2;
        }
        fmt_list(u, ns, NULL);
    } else {
        status = cmd == C_SHOW ? read_show(ck, name, columns) : read_find(ck, name, cmd == C_REFS);
    }
    return status != 0 ? status : write_out(u, name != NULL ? name : "the root namespace");
}

/* ---- the cursor (docs/lang.md 6, "The cursor") -------------------------- */

/* The first line said on a sink, the parser's first error. */
struct first_line {
    char     text[OUT_LINE_MAX];
    uint32_t len;
    bool     ended;
};

static void first_line_write(void* arg, const char* bytes, uint32_t len) {
    struct first_line* l = arg;
    for (uint32_t i = 0; i < len && !l->ended; i++) {
        if (bytes[i] == '\n' || l->len + 1 == sizeof l->text) {
            l->ended = true;
        } else {
            l->text[l->len++] = bytes[i];
        }
    }
}

static const char* const verdicts[] = { "complete", "viable", "final", "refused" };

/* lang cursor: a request on stdin is a line of a length in bytes, then that
 * many bytes of text; the answer a line on stdout: complete, viable, final
 * and the first error, or refused when the text does not fit a unit. A
 * line that is no length and a newline ends the process, status 2, since
 * what follows it can no longer be told apart. */
static int cursor_serve(struct unit* u, char* arena, char* text) {
    char line[32];
    /* Bound: one request per turn, until stdin ends. */
    while (fgets(line, sizeof line, stdin) != NULL) {
        char* end = NULL;
        errno = 0;
        unsigned long len = strtoul(line, &end, 10);
        if (line[0] < '0' || line[0] > '9' || errno != 0 || *end != '\n') {
            fputs(
                "lang: cursor: a request begins with its length in bytes and a newline\n", stderr);
            return 2;
        }
        bool refused = len > EDIT_BYTES_MAX; /* more than a unit holds */
        if (refused && (printf("refused\n") < 0 || fflush(stdout) != 0)) {
            return written(2); /* said before the text is read past */
        }
        /* Bound: the text a part at a time, each as much as the buffer holds;
         * a text larger than that is read past. */
        unsigned long left = len;
        do {
            size_t part = left < EDIT_BYTES_MAX ? left : EDIT_BYTES_MAX;
            if (fread(text, 1, part, stdin) != part) {
                fputs("lang: cursor: the text ended before its length\n", stderr);
                return 2;
            }
            left -= part;
        } while (left > 0);
        if (!refused) {
            struct first_line first = { .len = 0, .ended = false };
            struct out        sink = { first_line_write, &first };
            run_unit(u, arena, 0, &sink);
            enum cursor_verdict v = cursor_viable(u, text, (uint32_t)len);
            if (v == CURSOR_FINAL) {
                printf("final %.*s\n", (int)first.len, first.text);
            } else {
                printf("%s\n", verdicts[v]);
            }
        }
        if (fflush(stdout) != 0) {
            return written(2);
        }
    }
    return 0;
}

/* Whether off begins its line of the file whose text begins at start. A
 * definition of the tree begins at column 0, as its canonical form writes
 * it (lang/fmt.c); an indented keyword is inside a definition, a field or a
 * nested function, which this scan of tokens could not tell from a
 * definition's start. */
static bool at_line_start(const char* src, uint32_t start, uint32_t off) {
    return off == start || src[off - 1] == '\n';
}

/* A token that begins a definition, as lang/parse.c starts_def reads one. */
static bool def_start(const struct unit* t, const struct tok* k) {
    if (k->kind == T_LOWER && k->len == 5 && !memcmp(t->src + k->off, "scrub", 5)
        && k[1].kind == T_FN)
    {
        return true;
    }
    return k->kind == T_FN || k->kind == T_TYPE || k->kind == T_GLOBAL || k->kind == T_PERSIST
        || k->kind == T_CONST || k->kind == T_RAW;
}

/* One definition's sweep: each cut of text[0..len) a continuation of which
 * is the definition must not be final, and the whole must be complete. */
static void cursor_cuts(
    struct unit*    u,
    char*           arena,
    const char*     text,
    uint32_t        len,
    const uint32_t* cuts,
    uint32_t        cut_count,
    const char*     where,
    uint64_t*       tried,
    uint64_t*       wrong) {
    for (uint32_t i = 0; i < cut_count; i++) {
        struct first_line first = { .len = 0, .ended = false };
        struct out        sink = { first_line_write, &first };
        uint32_t          c = cuts[i];
        run_unit(u, arena, 0, &sink);
        enum cursor_verdict v = cursor_viable(u, text, c);
        (*tried)++;
        if (c == len ? v == CURSOR_COMPLETE : v != CURSOR_FINAL) {
            continue;
        }
        if ((*wrong)++ < 20) {
            uint32_t from = c > 40 ? c - 40 : 0;
            printf(
                "%s: %s at byte %u of %u, after \"%.*s\": %.*s\n",
                where,
                verdicts[v],
                c,
                len,
                (int)(c - from),
                text + from,
                (int)first.len,
                first.text);
        }
    }
}

/* lang cursor src: every definition of the tree cut at each token's end
 * and middle and each line's end. Counts on stdout, then the cuts judged
 * wrong; status 1 for any. cuts holds CURSOR_CUTS_MAX of them: a
 * definition of len bytes has at most a cut a byte at its tokens' ends and
 * middles (one for a token of one byte, two for a longer one), the last of
 * them the whole but for a closing quote, one a line and that whole,
 * 2 * len + 1, and len is at most EDIT_BYTES_MAX, the room of a unit's text
 * (lang/tree.c tree_room). */
#define CURSOR_CUTS_MAX (2u * EDIT_BYTES_MAX + 1u)
static int cursor_sweep(
    struct unit* u, char* arena, char* tree_arena, const char* dir, uint32_t* cuts) {
    struct unit t;
    struct out  wrong_out = { stream_write, stderr };
    run_unit(&t, tree_arena, 0, &wrong_out);
    if (!tree_load(&t, dir, 0)) {
        return 2;
    }
    uint64_t tried = 0;
    uint64_t wrong = 0;
    uint32_t defs = 0;
    for (uint32_t f = 0; f < t.file_count; f++) {
        const struct file* file = &t.files[f];
        uint32_t           last = f + 1 < t.file_count ? t.files[f + 1].tok_first : t.tok_count;
        uint32_t           line = 1; /* of the definition at, counted on from the last */
        uint32_t           at = file->src_off;
        /* Bound: each turn takes one definition of the file's tokens. */
        for (uint32_t k = file->tok_first; k < last; k++) {
            const struct tok* s = &t.toks[k];
            if (!def_start(&t, s) || !at_line_start(t.src, file->src_off, s->off)) {
                continue;
            }
            uint32_t e = k + 1;
            while (
                e < last
                && !(
                    def_start(&t, &t.toks[e]) && at_line_start(t.src, file->src_off, t.toks[e].off))
                && t.toks[e].kind != T_EOF)
            {
                e++;
            }
            /* The definition's text: to its last token that is no comment and
             * no ";" a line's end supplied; one written stays. */
            uint32_t z = e - 1;
            while (z > k
                   && (t.toks[z].kind == T_COMMENT
                       || (t.toks[z].kind == T_SEMI && t.toks[z].len == 0)))
            {
                z--;
            }
            const char* text = t.src + s->off;
            uint32_t    len = t.toks[z].off + t.toks[z].len - s->off;
            uint32_t    end = file->src_off + file->src_len;
            bool        quoted =
                t.toks[z].off + t.toks[z].len < end && t.src[t.toks[z].off + t.toks[z].len] == '`';
            if (quoted) {
                len++; /* "`use`" is a word of 3 bytes between its quotes */
            }
            uint32_t count = 0;
            for (uint32_t j = k; j <= z; j++) {
                uint32_t off = t.toks[j].off - s->off;
                uint32_t n = t.toks[j].len;
                if (n >= 2) {
                    cuts[count++] = off + n / 2;
                }
                if (n >= 1) {
                    cuts[count++] = off + n;
                }
            }
            for (uint32_t c = 0; c < len; c++) {
                if (text[c] == '\n') {
                    cuts[count++] = c + 1;
                }
            }
            if (quoted) {
                cuts[count++] = len; /* the whole, past the last token's end */
            }
            char where[256];
            line += lex_lines(t.src, at, s->off);
            at = s->off;
            snprintf(where, sizeof where, "%s:%u", t.paths + file->path, line);
            cursor_cuts(u, arena, text, len, cuts, count, where, &tried, &wrong);
            defs++;
            k = e - 1;
        }
    }
    printf(
        "cursor: %u definitions, %llu cuts, %llu judged wrong\n",
        defs,
        (unsigned long long)tried,
        (unsigned long long)wrong);
    return wrong != 0;
}

static int cursor_main(int argc, char** argv) {
    if (argc > 3) {
        return usage();
    }
    size_t unit = run_unit_bytes();
    bool   sweep = argc == 3;
    /* The text's unit and a buffer of one text to serve; a sweep's tree in a
     * second unit, and its cuts. */
    size_t text = sweep ? 0 : ((size_t)EDIT_BYTES_MAX + 1 + 15) & ~(size_t)15; /* aligned */
    size_t cuts = sweep ? (size_t)CURSOR_CUTS_MAX * sizeof(uint32_t) : 0;
    char*  arena = malloc(unit + text + (sweep ? unit : 0) + cuts);
    if (arena == NULL) {
        fputs("lang: out of memory\n", stderr);
        return 2;
    }
    struct unit u;
    int         status =
        sweep
            ? cursor_sweep(
                  &u,
                  arena,
                  arena + unit + text,
                  argv[2],
                  (uint32_t*)(void*)(arena + unit + text + unit))
            : cursor_serve(&u, arena, arena + unit);
    return written(status);
}

/* lang blob file: the id a blob of the file's bytes has, in base58, as a
 * blob constant writes it (lang.md 2, "Blobs"). The id is SHA-256 of the
 * blob's descriptor with both of its times zero (docs/store.md, "descriptor
 * v1"), so it is the bytes' alone and needs no instance. */
static int blob_main(const char* path) {
    FILE* f = fopen(path, "rb");
    if (f == NULL) {
        fprintf(stderr, "lang: cannot open %s\n", path);
        return 2;
    }
    struct sha256 h;
    uint8_t       buf[1 << 16], descriptor[64] = "GRDNBLB1", id[32];
    uint64_t      length = 0;
    size_t        n;
    sha256_init(&h);
    while ((n = fread(buf, 1, sizeof buf, f)) > 0) {
        sha256_update(&h, buf, n);
        length += n;
    }
    int failed = ferror(f);
    fclose(f);
    if (failed) {
        fprintf(stderr, "lang: cannot read %s\n", path);
        return 2;
    }
    for (uint32_t i = 0; i < 8; i++) {
        descriptor[8 + i] = (uint8_t)(length >> (8 * i));
    }
    sha256_final(&h, descriptor + 32);
    sha256(descriptor, sizeof descriptor, id);
    char text[45];
    base58_encode32(id, text);
    puts(text);
    return 0;
}

/* Write the same checked identities as the native compiler's dependency
 * export, after the program's last checks. The optional output of build and
 * check belongs to host tools alone. */
static int requirements(struct checker* ck, const char* path) {
    const struct passes* p = (const void*)(ck + 1);
    FILE*                f = fopen(path, "w");
    if (!f) {
        perror(path);
        return 2;
    }
    char hash[65], type[65], name[DEF_STR_MAX];
    graph_hex(ck->program_hash[ck->root], hash);
    graph_hex(p->program.boot_type, type);
    /* Whether its one store is written, as emit.c declares it. A table of
     * named stores carries the rights of each. */
    int writer = ck->raw_store;
    for (uint32_t i = 0; i < ck->prog_count; i++)
        writer |= ck->defs[ck->prog[i]].kind == D_PERSIST;
    fprintf(f, "%s %s %d\n", hash, type, ck->storage_count == 1 && writer);
    _Static_assert(sizeof *p >= DEFS_MAX * sizeof(uint32_t), "reuse the passes");
    uint32_t* targets = (void*)(ck + 1);
    uint32_t  count = program_requirements(ck, targets, DEFS_MAX);
    for (uint32_t i = 0; i < count; i++) {
        uint32_t d = targets[i];
        graph_hex(ck->program_hash[d], hash);
        fprintf(
            f, "%s %s %s\n", ck->defs[d].binary ? "binary" : "prog", hash, def_str(ck, d, name));
    }
    int failed = ferror(f);
    if (fclose(f) || failed) {
        fprintf(stderr, "lang: cannot write %s\n", path);
        return 2;
    }
    return 0;
}

/* The name's file in dir, whose name ends with "/". */
static int beneath(char path[4096], const char* dir, const char* name, const char* suffix) {
    int n = strchr(name, '/') ? -1 : snprintf(path, 4096, "%s%s%s", dir, name, suffix);
    return n > 0 && n < 4096;
}

/* One program's checks in a process of its own, which ends with their status. */
static _Noreturn void check_child(struct checker* ck, const char* dir, const char* name) {
    char path[4096];
    int  err =
        beneath(path, dir, name, ".err") ? open(path, O_WRONLY | O_CREAT | O_TRUNC, 0666) : -1;
    if (err < 0 || dup2(err, STDERR_FILENO) < 0) {
        fprintf(stderr, "lang: cannot write the diagnostics of %s\n", name);
        _exit(2);
    }
    int status = prepare_program(ck, (char*)(ck + 1), name);
    if (!status)
        status = beneath(path, dir, name, ".deps") ? requirements(ck, path) : 2;
    _exit(status);
}

/* Checks each program in a child, one a CPU at a time. A check writes over
 * the names, types and nodes of the tree, so each child begins with this
 * process's memory as the reading left it, which is what a check of one
 * program begins with, and none sees another's. */
static int check_each(struct checker* ck, const char* dir, char** names, int count) {
    struct row {
        pid_t pid;
        int   status;
    }*   rows = calloc((size_t)count, sizeof *rows);
    long room = sysconf(_SC_NPROCESSORS_ONLN);
    int  started = 0, ended = 0, failed = 0;
    if (!rows) {
        fputs("lang: out of memory\n", stderr);
        return 2;
    }
    /* Bound: each turn starts one child or sees one end. */
    while (ended < started || (started < count && !failed)) {
        if (started < count && !failed && started - ended < (room > 0 ? room : 1)) {
            pid_t pid = fork();
            if (pid == 0)
                check_child(ck, dir, names[started]);
            if (pid > 0)
                rows[started++].pid = pid;
            else
                failed = errno;
            continue;
        }
        int   status;
        pid_t pid = wait(&status);
        if (pid < 0 && errno == EINTR)
            continue;
        if (pid < 0) {
            failed = errno;
            break;
        }
        for (int i = 0; i < started; i++) { /* none for a child from before this program */
            if (rows[i].pid != pid)
                continue;
            rows[i].pid = 0;
            rows[i].status = WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
            ended++;
        }
    }
    if (failed) {
        fprintf(stderr, "lang: cannot check in a process each: %s\n", strerror(failed));
        free(rows);
        return 2;
    }
    int refused = 0;
    for (int i = 0; i < count; i++) {
        printf("%d\n", rows[i].status);
        refused |= rows[i].status != 0;
    }
    free(rows);
    return refused;
}

int main(int argc, char** argv) {
    enum command cmd = C_FMT;
    struct stat  sb;
    struct out   answer = { stream_write, stdout };
    struct out   wrong = { stream_write, stderr };
    if (argc >= 2 && strcmp(argv[1], "graph") == 0) {
        return written(graph_main(argc, argv, &answer, &wrong));
    }
    if (argc >= 2 && strcmp(argv[1], "cursor") == 0) {
        return cursor_main(argc, argv);
    }
    if (argc == 3 && strcmp(argv[1], "blob") == 0) {
        return blob_main(argv[2]);
    }
    bool refs = argc == 5 && !strcmp(argv[1], "find") && !strcmp(argv[4], "--refs");
    bool deps = argc == 5 && (!strcmp(argv[1], "build") || !strcmp(argv[1], "check"));
    bool each =
        argc >= 5 && !strcmp(argv[1], "check") && argv[3][0] && argv[3][strlen(argv[3]) - 1] == '/';
    bool many = each || (argc >= 4 && !strcmp(argv[1], "sources"));
    if (argc < 3 || (argc > 5 && !many)
        || (argc == 5 && !refs && !deps && !many && strcmp(argv[1], "show") != 0))
    {
        return usage();
    }
    uint32_t columns = 0; /* show's width, 0 for the canonical form */
    if (argc == 5 && !refs && !deps && !many) {
        columns = fmt_columns(argv[4]);
        if (columns == 0) {
            fprintf(
                stderr,
                "lang: a width is %u to %u columns, not %s\n",
                FMT_COLUMNS_MIN,
                FMT_COLUMNS_MAX,
                argv[4]);
            return 2;
        }
    }
    if (strcmp(argv[1], "fmt") == 0) {
        cmd = C_FMT;
    } else if (strcmp(argv[1], "full") == 0) {
        cmd = C_FULL;
    } else if (strcmp(argv[1], "check") == 0) {
        cmd = each ? C_CHECK_EACH : C_CHECK;
    } else if (strcmp(argv[1], "build") == 0) {
        cmd = C_BUILD;
    } else if (strcmp(argv[1], "hash") == 0) {
        cmd = C_HASH;
    } else if (strcmp(argv[1], "list") == 0) {
        cmd = C_LIST;
    } else if (strcmp(argv[1], "show") == 0) {
        cmd = C_SHOW;
    } else if (strcmp(argv[1], "find") == 0) {
        cmd = refs ? C_REFS : C_FIND;
    } else if (strcmp(argv[1], "assets") == 0) {
        cmd = C_ASSETS;
    } else if (strcmp(argv[1], "mains") == 0) {
        cmd = C_MAINS;
    } else if (strcmp(argv[1], "sources") == 0) {
        cmd = C_SOURCES;
    } else {
        return usage();
    }
    if (stat(argv[2], &sb) != 0) {
        fprintf(stderr, "lang: cannot open %s\n", argv[2]);
        return 2;
    }
    int         tree = S_ISDIR(sb.st_mode);
    const char* name = argc >= 4 ? argv[3] : NULL;
    int         reading = cmd == C_LIST || cmd == C_SHOW || cmd == C_FIND || cmd == C_REFS;
    /* What each form takes: a program for build of a tree, a program or
     * nothing for check, a definition for full and hash; a text is rendered
     * whole and built from its main, and hash takes one of its definitions.
     * The reading commands are a tree's: a namespace or nothing for list, a
     * name for show and find. */
    if (cmd == C_MAINS                                               ? (!tree || name != NULL)
        : cmd == C_ASSETS || cmd == C_SOURCES || cmd == C_CHECK_EACH ? (!tree || name == NULL)
        : reading       ? (!tree || (name == NULL && cmd != C_LIST))
        : cmd == C_HASH ? name == NULL
        : tree          ? (name == NULL && cmd != C_FMT && cmd != C_CHECK)
                        : (cmd == C_FULL || (name != NULL && cmd != C_CHECK)))
    {
        return usage();
    }
    int plain = !tree && cmd == C_FMT; /* a text rendered as written: no names needed */
    int whole = cmd == C_CHECK && tree && name == NULL; /* the tree's check */
    /* One allocation: the unit, then the checker and what the run's passes
     * need after it (lang/run.c). */
    enum run_kind kind = cmd == C_BUILD ? RUN_BUILD : RUN_CHECK;
    if (cmd == C_HASH) {
        kind = RUN_HASH;
    }
    size_t unit = run_unit_bytes();
    size_t run = plain ? 0 : (sizeof(struct checker) + run_pass_bytes(kind) + 15) & ~(size_t)15;
    char*  arena = malloc(unit + run);
    if (arena == NULL) {
        fputs("lang: out of memory\n", stderr);
        return 2;
    }
    /* A source cell builds one program after another in this memory, so no
     * pass may count on finding it zero. lang/test.sh sets a byte to fill it
     * with. */
    const char* fill = getenv("LANG_TEST_FILL");
    if (fill != NULL)
        memset(arena, atoi(fill), unit + run);
    struct unit u;
    run_unit(&u, arena, !plain, &wrong);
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
        struct checker* ck = (struct checker*)(void*)(arena + unit);
        uint32_t        errors = check_begin(ck, &u);
        if (cmd == C_ASSETS) {
            if (errors)
                status = 1;
            else if (name) {
                status = prepare_program(ck, (char*)(ck + 1), name);
                if (!status)
                    status = asset_manifest(ck, &answer);
            }
        } else if (cmd == C_SOURCES) {
            status = errors != 0;
            if (!status)
                source_roots(ck, (char*)(ck + 1), argv + 3, argc - 3, &answer);
        } else if (cmd == C_MAINS) {
            status = errors != 0;
            for (uint32_t d = 1; status == 0 && d < ck->def_count; d++) {
                const struct def* def = &ck->defs[d];
                if (def->kind == D_FN && def->ns != NS_ROOT && tok_is(ck, def->tok, "main")) {
                    char full[DEF_STR_MAX];
                    puts(def_str(ck, d, full));
                }
            }
        } else if (cmd == C_CHECK_EACH) {
            status = errors ? 1 : check_each(ck, name, argv + 4, argc - 4);
        } else if (whole) {
            status = run_tree(ck, (char*)(ck + 1), &answer);
        } else if (cmd == C_CHECK || cmd == C_BUILD) {
            status = deps && cmd == C_CHECK
                       ? prepare_program(ck, (char*)(ck + 1), name)
                       : run_program(ck, (char*)(ck + 1), name, cmd == C_BUILD, &answer);
            if (!status && deps)
                status = requirements(ck, argv[4]);
        } else if (cmd == C_HASH) {
            status = run_hash(ck, (char*)(ck + 1), name, NULL, &answer);
        } else if (errors != 0) {
            status = 1; /* a name defined twice: what a reference means is not known */
        } else {
            resolve_all(ck, NULL, NULL);
            status = ck->errors   ? 1
                   : reading      ? read_out(ck, &u, cmd, name, columns)
                   : name != NULL ? render(ck, &u, cmd, name)
                                  : list_unformatted(&u);
        }
    }
    free(arena);
    return written(status);
}
