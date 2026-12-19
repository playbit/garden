/* Syntax before resolution. Node numbers are local to each parse. */
#include "lang/run.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void report(void* arg, const char* bytes, uint32_t len) {
    fwrite(bytes, 1, len, arg);
}

static int tree(struct unit* u) {
    _Static_assert(sizeof(struct node) == 28, "syntax test node");
    return fwrite(&u->files[0].entries, 4, 1, stdout) == 1
        && fwrite(&u->files[0].tail, 4, 1, stdout) == 1
        && fwrite(u->nodes, sizeof *u->nodes, u->node_count, stdout) == u->node_count;
}

/* Read each stored text independently so no neighbouring definition
 * or duplicate spelling can affect the expected token and node indices. */
static int stored(struct unit* u, char* work, struct out* err, const char* name) {
    for (;;) {
        uint32_t len;
        size_t   n = fread(&len, 1, sizeof len, stdin);
        if (!n)
            return !ferror(stdin);
        run_unit(u, work, 1, err);
        tree_begin(u);
        uint32_t ns = NS_ROOT;
        char     path[NAME_MAX_BYTES + 3] = "";
        if (name) {
            if (strlen(name) > NAME_MAX_BYTES)
                return 0;
            snprintf(path, sizeof path, "%s.g", name);
            ns = tree_ns(u, ns, name, (uint32_t)strlen(name), path);
            if (!ns)
                return 0;
        } else {
            u->has_text = 1;
        }
        if (n != sizeof len || len > EDIT_BYTES_MAX || fread(u->src, 1, len, stdin) != len
            || !tree_file(u, ns, path, len))
            return 0;
        for (uint32_t i = 0; i < u->tok_count; i++)
            if (u->toks[i].kind == T_USE)
                u->toks[i].kind = T_LOWER; /* lang/graph.c unit_file */
        _Static_assert(sizeof(struct tok) == 12, "syntax test token");
        if (parse(u) || !u->files[0].entries || u->nodes[u->files[0].entries].next
            || u->files[0].tail || fwrite(&u->tok_count, 4, 1, stdout) != 1
            || fwrite(&u->node_count, 4, 1, stdout) != 1
            || fwrite(u->toks, sizeof *u->toks, u->tok_count, stdout) != u->tok_count || !tree(u))
            return 0;
    }
}

int main(int argc, char** argv) {
    struct unit u;
    struct out  err = { report, stderr };
    char*       work = malloc(run_unit_bytes());
    if ((argc != 2 && argc != 3) || !work)
        return 2;
    int ok;
    if (!strcmp(argv[1], "--stored")) {
        ok = stored(&u, work, &err, argc == 3 ? argv[2] : NULL);
    } else {
        run_unit(&u, work, 1, &err);
        ok = tree_text(&u, argv[1]) && !parse(&u);
        if (ok) {
            fmt_file(&u, 0, FMT_WRITTEN);
            if (u.out_overflow)
                fputs("source rendering too large\n", stderr);
            ok = !u.out_overflow && fwrite(&u.out_len, 4, 1, stdout) == 1
              && fwrite(u.out, 1, u.out_len, stdout) == u.out_len && tree(&u);
        }
    }
    free(work);
    return !ok || fclose(stdout);
}
