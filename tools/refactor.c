/* Small trusted fixtures from refactor.py. Reuse the planner's own test
 * reader, including its separate arena for checking proposed files. */
#include <stdio.h>
#include "lang/test/edit_test.c"

static void report(void* arg, const char* bytes, uint32_t len) {
    assert(fwrite(bytes, 1, len, arg) == len);
}

/* Pairs of NUL-terminated strings. G source in this trial is UTF-8 text. */
static void pair(const char* key, const char* value, size_t len) {
    assert(!memchr(value, 0, len));
    printf("%s%c", key, 0);
    assert(fwrite(value, 1, len, stdout) == len);
    putchar(0);
}

int main(int argc, char** argv) {
    static struct fixture files[3][FILES_MAX + 1];
    struct edit_snapshot  pins[3] = { 0 };
    struct out            err = { report, stderr };
    diagnostics = &err;
    assert(argc >= 4);
    unsigned count = !strcmp(argv[1], "merge") ? 3 : 1;
    int      at = 2;
    for (unsigned i = 0; i < count; i++) {
        assert(at < argc && graph_unhex(argv[at], pins[i].revision));
        at++;
        unsigned n = 0;
        while (at < argc && *argv[at]) {
            assert(n < FILES_MAX && at + 1 < argc);
            files[i][n++] = (struct fixture){ argv[at], argv[at + 1] };
            at += 2;
        }
        assert(at < argc);
        at++;
        pins[i].ck = read_files(i, (struct inputs){ files[i], NULL });
        assert(pins[i].ck);
    }

    struct checker* ck = pins[0].ck;
    if (!strcmp(argv[1], "forms")) {
        assert(at == argc);
        for (uint32_t d = 1; d < ck->def_count; d++) {
            if (ck->defs[d].owner)
                continue;
            char name[DEF_STR_MAX];
            fmt_one(ck->u, ck->defs[d].node, FMT_STORED);
            assert(!ck->u->out_overflow);
            pair(def_str(ck, d, name), ck->u->out, ck->u->out_len);
        }
        return 0;
    }
    if (!strcmp(argv[1], "move")) {
        assert(at + 2 == argc);
        if (!edit_move(pins, argv[at], argv[at + 1], overlay, files[0], &group))
            return 2;
    } else {
        assert(count == 3 && at == argc);
        struct edit_conflict c;
        enum edit_result     result = edit_merge(
            pins, pins + 1, pins + 2, NULL, 0, &c, overlay, files[1], &group);
        if (result == EDIT_CONFLICT) {
            assert(!group.count);
            printf("%s%s", c.rebound ? "rebound " : "conflict ", c.name);
            return 3;
        }
        assert(result == EDIT_CLEAN);
    }
    for (uint32_t i = 0; i < group.count; i++) {
        const struct edit_file* e = &group.files[i];
        putchar(e->bytes ? '+' : '-');
        pair(e->path, e->bytes ? e->bytes : "", e->len);
    }
    return 0;
}
