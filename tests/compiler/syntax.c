/* Raw syntax before resolution. Node numbers are local to each parse. */
#include "lang/run.h"
#include <stdio.h>
#include <stdlib.h>

static void report(void* arg, const char* bytes, uint32_t len) {
    fwrite(bytes, 1, len, arg);
}

int main(int argc, char** argv) {
    struct unit u;
    struct out  err = { report, stderr };
    char*       work = malloc(run_unit_bytes());
    if (argc != 2 || !work)
        return 2;
    run_unit(&u, work, 1, &err);
    if (!tree_text(&u, argv[1]) || parse(&u))
        return 1;
    _Static_assert(sizeof(struct node) == 28, "syntax test node");
    int failed = fwrite(&u.files[0].entries, 4, 1, stdout) != 1
              || fwrite(&u.files[0].tail, 4, 1, stdout) != 1
              || fwrite(u.nodes, sizeof *u.nodes, u.node_count, stdout) != u.node_count;
    free(work);
    return failed || fclose(stdout);
}
