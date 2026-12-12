/* lang/dir.c: a unit read from the file system (docs/lang.md 2,
 * "Namespaces and files"). A source tree is a directory in which a file is
 * a namespace: src/tests/clicker.g holds every definition of the namespace
 * tests.clicker, and a directory holds the namespaces under the one it is
 * named for, so that a namespace has a file, a directory or both. The root
 * namespace has no name for a file to carry: its definitions are in
 * prelude.g of the tree's own directory, the one special case.
 *
 * The whole tree is read on every compile: what a name refers to depends
 * on every namespace from its own out to the root. The namespaces are
 * numbered breadth first and a directory's entries are read in the order
 * of their bytes, so the unit is the same wherever the tree is read.
 *
 * Decisions: a name that begins with "." is skipped, file or directory. A
 * file that does not end in ".g" is not the language's and is skipped; one
 * that does and is not a namespace's name before it is an error, as is a
 * directory that is not one (lang/tree.c). The only file of the compiler
 * but lang/main.c that needs a file system. */
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "lang/ast.h"

#define DIR_ENTRIES_MAX 4096u /* entries of one namespace (docs/source.md 4) */
#define PATH_BYTES      1024u /* one path */
/* What a directory's entries average at most, so that one full of the
 * longest names fits: a name, ".g" and the NUL. */
#define ENTRY_BYTES (NAME_MAX_BYTES + 3u)

/* Appends the file at path to the unit as namespace ns's: its bytes read to
 * where the unit's text ends, then lexed (lang/tree.c). Returns its files[]
 * entry, or NULL, said. */
static struct file* file_read(struct unit* u, uint32_t ns, const char* path) {
    uint32_t room = 0;
    char*    at = tree_room(u, &room);
    if (at == NULL) {
        return NULL;
    }
    FILE* fp = fopen(path, "rb");
    if (fp == NULL) {
        out_printf(u->err, "lang: cannot open %s\n", path);
        return NULL;
    }
    size_t n = fread(at, 1, (size_t)room + 1, fp); /* one byte more: the text has it to spare */
    int    err = ferror(fp);
    fclose(fp);
    if (err) {
        out_printf(u->err, "lang: cannot read %s\n", path);
        return NULL;
    }
    if (n > room) {
        out_printf(u->err, "lang: %s: the source is larger than %u bytes\n", path, EDIT_BYTES_MAX);
        return NULL;
    }
    return tree_file(u, ns, path, (uint32_t)n);
}

int tree_text(struct unit* u, const char* path) {
    tree_begin(u);
    if (file_read(u, NS_ROOT, path) == NULL) {
        return 0;
    }
    u->has_text = 1;
    return 1;
}

static int entry_order(const void* a, const void* b) {
    return strcmp(*(const char* const*)a, *(const char* const*)b);
}

/* The entries of one directory, sorted: names[0..count), each a pointer
 * into text. Returns 0, said on err, when it cannot be read or holds too
 * much. */
static int dir_entries(
    struct out*  err,
    const char*  path,
    char*        text,
    uint32_t     text_max,
    const char** names,
    uint32_t*    count) {
    DIR* dir = opendir(path);
    if (dir == NULL) {
        out_printf(err, "lang: cannot open the directory %s\n", path);
        return 0;
    }
    uint32_t used = 0;
    *count = 0;
    /* Bound: readdir ends; a directory of more entries than fit is refused. */
    for (struct dirent* e = readdir(dir); e != NULL; e = readdir(dir)) {
        uint32_t len = (uint32_t)strlen(e->d_name);
        if (e->d_name[0] == '.') {
            continue;
        }
        if (*count == DIR_ENTRIES_MAX) {
            out_printf(err, "lang: %s: more than %u entries\n", path, DIR_ENTRIES_MAX);
            closedir(dir);
            return 0;
        }
        if (used + len + 1 > text_max) {
            out_printf(
                err, "lang: %s: its entries' names are longer than %u bytes\n", path, text_max);
            closedir(dir);
            return 0;
        }
        memcpy(text + used, e->d_name, len + 1);
        names[(*count)++] = text + used;
        used += len + 1;
    }
    closedir(dir);
    qsort(names, *count, sizeof names[0], entry_order);
    return 1;
}

/* One entry of the directory of namespace ns: the directory of a child
 * namespace, the file of one, the root's own file, or nothing of the
 * language's. */
static int tree_entry(struct unit* u, uint32_t ns, const char* dir_path, const char* entry) {
    char        path[PATH_BYTES];
    struct stat sb;
    uint32_t    len = (uint32_t)strlen(entry);
    if ((uint32_t)snprintf(path, sizeof path, "%s/%s", dir_path, entry) >= sizeof path) {
        out_printf(
            u->err, "lang: %s/%s: a path longer than %u bytes\n", dir_path, entry, PATH_BYTES);
        return 0;
    }
    int named_g = len >= 3 && strcmp(entry + len - 2, ".g") == 0;
    int binary = len > 9 && !strcmp(entry + len - 9, ".binary.g");
    if (stat(path, &sb) != 0) {
        if (!named_g && !binary) {
            return 1; /* a link to nothing that is no namespace's: not the language's */
        }
        out_printf(u->err, "lang: cannot stat %s\n", path);
        return 0;
    }
    if (S_ISDIR(sb.st_mode)) {
        uint32_t child = tree_ns(u, ns, entry, len, path);
        if (child == 0) {
            return 0;
        }
        u->nss[child].dir = 1;
        return 1;
    }
    if (!named_g && !binary) {
        return 1;
    }
    if (!S_ISREG(sb.st_mode)) {
        /* a pipe or a device named as a namespace: reading it could wait
         * for ever */
        out_printf(u->err, "lang: %s: not a file\n", path);
        return 0;
    }
    if (binary) {
        char  buf[66];
        FILE* fp = fopen(path, "rb");
        if (!fp)
            return 0;
        uint32_t size = (uint32_t)fread(buf, 1, sizeof buf, fp);
        int      ok = !ferror(fp);
        fclose(fp);
        return ok && tree_binary(u, ns, entry, len - 9, buf, size, path);
    }
    int      own = ns == NS_ROOT && strcmp(entry, "prelude.g") == 0;
    uint32_t in = own ? ns : tree_ns(u, ns, entry, len - 2, path);
    if (in == 0) {
        return 0;
    }
    return file_read(u, in, path) != NULL;
}

/* Standalone texts load the root prelude, the standard device bindings and
 * std.atomic. */
static int standalone_entry(const char* sub, const char* entry) {
    if (sub[0] == 0)
        return strcmp(entry, "prelude.g") == 0 || strcmp(entry, "std") == 0;
    if (strcmp(sub, "std") == 0)
        return strcmp(entry, "atomic.g") == 0 || strcmp(entry, "display.g") == 0
            || strcmp(entry, "input.g") == 0 || strcmp(entry, "instance.g") == 0
            || strcmp(entry, "clipboard") == 0 || strcmp(entry, "mailbox.g") == 0;
    return strcmp(sub, "std/clipboard") == 0 && strcmp(entry, "device.g") == 0;
}

int tree_load(struct unit* u, const char* dir, int shallow) {
    /* One directory's entries at a time, so static: the names are copied
     * into the unit before the next directory is read. */
    static char        text[DIR_ENTRIES_MAX * ENTRY_BYTES];
    static const char* names[DIR_ENTRIES_MAX];
    tree_begin(u);
    /* Bound: every namespace is visited once; ns_count grows as their
     * files and directories are found and is at most NS_MAX. */
    for (uint32_t ns = NS_ROOT; ns < u->ns_count; ns++) {
        char     sub[NS_DEPTH_MAX * (NAME_MAX_BYTES + 1)];
        char     path[PATH_BYTES];
        uint32_t count = 0;
        if (ns != NS_ROOT && !u->nss[ns].dir) {
            continue; /* a file alone: no namespaces under it */
        }
        ns_str(u, ns, sub, sizeof sub);
        for (char* c = sub; *c != 0; c++) {
            if (*c == '.') {
                *c = '/';
            }
        }
        if ((uint32_t)snprintf(path, sizeof path, "%s%s%s", dir, sub[0] != 0 ? "/" : "", sub)
            >= sizeof path)
        {
            out_put3(u->err, "lang: ", dir, "/");
            out_printf(u->err, "%s: a path longer than %u bytes\n", sub, PATH_BYTES);
            return 0;
        }
        if (!dir_entries(u->err, path, text, sizeof text, names, &count)) {
            return 0;
        }
        for (uint32_t i = 0; i < count; i++) {
            const char* entry = names[i];
            if (shallow && !standalone_entry(sub, entry))
                continue;
            if (!tree_entry(u, ns, path, entry)) {
                return 0;
            }
        }
    }
    return 1;
}
