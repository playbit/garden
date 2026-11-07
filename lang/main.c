/* lang/main.c: the commands of the Garden app language's compiler
 * (docs/lang_plan.md 2):
 *
 *   lang fmt file.g           prints the canonical rendering of the file
 *   lang check file.g         checks every definition: the stack report
 *                             on stdout when clean (lang.md 5)
 *   lang check file.g name    checks one definition and what it depends on
 *
 * A syntax or check error is one line on stderr in the format of lang.md
 * section 5 and the exit status is 1; a problem with the file or the
 * command is a message on stderr and status 2. Everything a compile needs
 * is one allocation, released at exit. */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/stacks.h"

static int usage(void) {
    fputs("usage: lang fmt file.g | lang check file.g [name]\n", stderr);
    return 2;
}

static int read_file(const char* path, char* buf, uint32_t max, uint32_t* len) {
    FILE* fp = fopen(path, "rb");
    if (fp == NULL) {
        fprintf(stderr, "lang: cannot open %s\n", path);
        return 0;
    }
    size_t n = fread(buf, 1, max + 1, fp);
    int    err = ferror(fp);
    fclose(fp);
    if (err) {
        fprintf(stderr, "lang: cannot read %s\n", path);
        return 0;
    }
    if (n > max) {
        fprintf(stderr, "lang: %s is larger than %u bytes\n", path, max);
        return 0;
    }
    *len = (uint32_t)n;
    return 1;
}

static int do_fmt(struct unit* u, const char* path) {
    fmt_unit(u);
    if (u->out_overflow) {
        fprintf(stderr, "lang: the rendering of %s does not fit %u bytes\n", path, OUT_MAX);
        return 2;
    }
    if (fwrite(u->out, 1, u->out_len, stdout) != u->out_len) {
        fputs("lang: cannot write the rendering\n", stderr);
        return 2;
    }
    return 0;
}

int main(int argc, char** argv) {
    int fmt = argc == 3 && strcmp(argv[1], "fmt") == 0;
    int chk = (argc == 3 || argc == 4) && strcmp(argv[1], "check") == 0;
    if (!fmt && !chk) {
        return usage();
    }
    /* One arena: the source, the tokens, the nodes, the rendering and the
     * checker's tables. */
    size_t text = (size_t)SRC_MAX + 1 + (size_t)LEX_TOKENS_MAX * sizeof(struct tok)
                + (size_t)AST_NODES_MAX * sizeof(struct node) + OUT_MAX;
    text = (text + 15) & ~(size_t)15;
    size_t size = text + (chk ? sizeof(struct checker) + sizeof(struct stacks) : 0);
    char*  arena = malloc(size);
    if (arena == NULL) {
        fputs("lang: out of memory\n", stderr);
        return 2;
    }
    /* The arrays first, aligned as malloc aligns; the text after them. */
    struct unit u;
    memset(&u, 0, sizeof u);
    u.toks = (struct tok*)(void*)arena;
    u.nodes = (struct node*)(void*)(arena + (size_t)LEX_TOKENS_MAX * sizeof(struct tok));
    u.out = (char*)u.nodes + (size_t)AST_NODES_MAX * sizeof(struct node);
    u.src = u.out + OUT_MAX;
    int status = 0;
    if (!read_file(argv[2], u.src, SRC_MAX, &u.src_len)) {
        status = 2;
    } else if ((u.tok_count = lex(u.src, u.src_len, u.toks, LEX_TOKENS_MAX)) == 0) {
        fprintf(stderr, "lang: %s has more than %u tokens\n", argv[2], LEX_TOKENS_MAX);
        status = 2;
    } else if (parse(&u) != 0) {
        status = 1;
    } else if (fmt) {
        status = do_fmt(&u, argv[2]);
    } else {
        struct checker* ck = (struct checker*)(void*)(arena + text);
        const char*     only = argc == 4 ? argv[3] : NULL;
        struct stacks*  st = (struct stacks*)(void*)(ck + 1);
        uint32_t        errors = check(ck, &u, only, only != NULL ? (uint32_t)strlen(only) : 0);
        if (errors == 0) {
            errors = stacks(st, ck, stdout);
        }
        status = errors == UINT32_MAX ? 2 : errors != 0 ? 1 : 0;
    }
    free(arena);
    return status;
}
