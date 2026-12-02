/* lang/mirror.c: the source graph's mirror on the Mac's file system
 * (docs/source.md 7): a tree of the graph exported to a directory as
 * src/ is, and a directory imported into a session. The graph itself
 * reads no file system (lang/graph.c); this file is the one that does
 * for it, beside lang/dir.c, which reads the directory.
 *
 * An export writes every namespace's file whose bytes are not already
 * there, so that a file that did not change keeps its time; then removes
 * every ".g" file the tree has no namespace for, and every directory left
 * empty that it has none for; then writes <directory>/.base, the commit
 * the tree is, 64 hexadecimal digits and a line feed, all zeros for a
 * session on nothing. A file that does not end in ".g" and a name that
 * begins with "." are left where they are, as lang/dir.c skips them.
 * An import reads .base when there is one, which the session's base must
 * be unless it has none (lang/graph.c). */
#include <dirent.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "lang/mirror.h"

#define PATH_BYTES 1024u
#define DIRS_MAX   (NS_MAX + 1u) /* the directories an export walks */

struct export {
    struct out* err; /* the graph's */
    const char* dir;
    uint32_t    count;
    char        kept[FILES_MAX][PATH_BYTES]; /* the files written, under dir */
};

static struct export ex;

/* Every directory above path made: 1, or 0 said on err. */
static int parents(struct out* err, char* path) {
    /* Bound: the bytes of the path, each "/" once. */
    for (char* c = path + 1; *c != 0; c++) {
        if (*c != '/') {
            continue;
        }
        *c = 0;
        int ok = mkdir(path, 0777) == 0 || errno == EEXIST;
        *c = '/';
        if (!ok) {
            out_printf(err, "lang: cannot make the directory of %s\n", path);
            return 0;
        }
    }
    return 1;
}

/* Whether the file at path holds exactly the len bytes at bytes. */
static int same(const char* path, const char* bytes, uint32_t len) {
    static char buf[EDIT_BYTES_MAX + 1];
    FILE*       fp = fopen(path, "rb");
    if (fp == NULL) {
        return 0;
    }
    size_t n = fread(buf, 1, sizeof buf, fp);
    fclose(fp);
    return n == len && memcmp(buf, bytes, len) == 0;
}

static int export_file(void* arg, const char* path, const char* bytes, uint32_t len) {
    struct export* e = arg;
    char*          full = e->kept[e->count];
    if ((uint32_t)snprintf(full, PATH_BYTES, "%s/%s", e->dir, path) >= PATH_BYTES) {
        out_put3(e->err, "lang: ", e->dir, "/");
        out_printf(e->err, "%s: a path longer than %u bytes\n", path, PATH_BYTES);
        return 1;
    }
    e->count++;
    if (same(full, bytes, len)) {
        return 0;
    }
    if (!parents(e->err, full)) {
        return 1;
    }
    FILE* fp = fopen(full, "wb");
    if (fp == NULL || fwrite(bytes, 1, len, fp) != len || fclose(fp) != 0) {
        out_printf(e->err, "lang: cannot write %s\n", full);
        return 1;
    }
    return 0;
}

static int kept(const struct export* e, const char* path) {
    for (uint32_t i = 0; i < e->count; i++) {
        if (strcmp(e->kept[i], path) == 0) {
            return 1;
        }
    }
    return 0;
}

/* The ".g" files under dir that the export did not write, removed, and
 * then the directories left empty, the deepest first. 1, or 0 said. */
static int sweep(const struct export* e) {
    static char dirs[DIRS_MAX][PATH_BYTES];
    uint32_t    count = 1;
    snprintf(dirs[0], PATH_BYTES, "%s", e->dir);
    /* Bound: each directory once, at most DIRS_MAX of them. */
    for (uint32_t i = 0; i < count; i++) {
        DIR* d = opendir(dirs[i]);
        if (d == NULL) {
            out_printf(e->err, "lang: cannot open the directory %s\n", dirs[i]);
            return 0;
        }
        for (struct dirent* de = readdir(d); de != NULL; de = readdir(d)) {
            char        path[PATH_BYTES];
            struct stat sb;
            size_t      len = strlen(de->d_name);
            if (de->d_name[0] == '.'
                || (size_t)snprintf(path, sizeof path, "%s/%s", dirs[i], de->d_name) >= sizeof path
                || lstat(path, &sb) != 0)
            {
                continue;
            }
            if (S_ISDIR(sb.st_mode) && count < DIRS_MAX) {
                snprintf(dirs[count++], PATH_BYTES, "%s", path);
            } else if (
                S_ISREG(sb.st_mode)
                && ((len > 2 && !strcmp(de->d_name + len - 2, ".g"))
                    || (len > 7 && !strcmp(de->d_name + len - 7, ".binary")))
                && !kept(e, path) && unlink(path) != 0)
            {
                out_printf(e->err, "lang: cannot remove %s\n", path);
                closedir(d);
                return 0;
            }
        }
        closedir(d);
    }
    /* A directory that is empty now: rmdir refuses one that is not. */
    for (uint32_t i = count; i-- > 1;) {
        rmdir(dirs[i]);
    }
    return 1;
}

int mirror_export(
    struct graph* g, const char* where, const char* dir, enum graph_export_kind kind) {
    uint8_t base[32];
    char    path[PATH_BYTES];
    ex.err = g->err;
    ex.dir = dir;
    ex.count = 0;
    if (mkdir(dir, 0777) != 0 && errno != EEXIST) {
        out_put3(g->err, "lang: cannot make the directory ", dir, "\n");
        return 2;
    }
    int status = graph_export(g, where, kind, export_file, &ex, base, NULL);
    if (status != 0) {
        return status;
    }
    if (!sweep(&ex)) {
        return 2;
    }
    static const char digits[] = "0123456789abcdef";
    char              line[66];
    for (uint32_t i = 0; i < 32; i++) {
        line[2 * i] = digits[base[i] >> 4];
        line[2 * i + 1] = digits[base[i] & 15];
    }
    line[64] = '\n';
    line[65] = 0;
    snprintf(path, sizeof path, "%s/.base", dir);
    if (!same(path, line, 65)) {
        FILE* fp = fopen(path, "wb");
        if (fp == NULL || fwrite(line, 1, 65, fp) != 65 || fclose(fp) != 0) {
            out_printf(g->err, "lang: cannot write %s\n", path);
            return 2;
        }
    }
    return 0;
}

static int load_dir(struct unit* u, void* arg) {
    return tree_load(u, arg, 0);
}

/* <dir>/.base: 1 and the commit, 0 for none, -1 said on err for one that
 * is not 64 hexadecimal digits and a line feed. */
static int read_base(struct out* err, const char* dir, uint8_t base[32]) {
    char  path[PATH_BYTES];
    char  line[80];
    FILE* fp;
    snprintf(path, sizeof path, "%s/.base", dir);
    fp = fopen(path, "rb");
    if (fp == NULL) {
        return 0;
    }
    size_t n = fread(line, 1, sizeof line, fp);
    fclose(fp);
    int ok = n == 65 && line[64] == '\n';
    for (uint32_t i = 0; ok && i < 32; i++) {
        int digit[2];
        for (uint32_t k = 0; k < 2; k++) {
            char c = line[2 * i + k];
            digit[k] = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
            ok = ok && digit[k] >= 0;
        }
        base[i] = (uint8_t)(digit[0] << 4 | (digit[1] & 15));
    }
    if (!ok) {
        out_printf(err, "lang: %s is not a commit's 64 digits and a line feed\n", path);
        return -1;
    }
    return 1;
}

/* A code projection already names immutable contents. Reading it does
 * not create a filesystem pin or grant access to those contents. */
static int projected_asset(
    const char*           ref,
    const char*           session,
    const char*           name,
    const char*           path,
    struct asset_binding* binding) {
    (void)ref;
    (void)session;
    (void)name;
    (void)path;
    return binding->bound;
}

int mirror_import(struct graph* g, const char* session, const char* dir, int projection) {
    static const uint8_t none[32];
    uint8_t              base[32];
    int                  has = read_base(g->err, dir, base);
    if (has < 0) {
        return 2;
    }
    /* a base of zeros is an export of a session on nothing */
    int any = has > 0 && memcmp(base, none, 32) != 0;
    if (projection)
        g->bind_asset = projected_asset;
    int status = graph_import(g, session, any ? base : NULL, load_dir, (void*)dir);
    g->bind_asset = NULL;
    return status;
}
