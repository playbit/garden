/* lang/tree.c: the files of a unit (docs/lang.md 2, "Namespaces and
 * files"). A source tree is a directory in which a file is a namespace:
 * src/apps/clicker.g holds every definition of the namespace apps.clicker,
 * and a directory holds the namespaces under the one it is named for, so
 * that a namespace has a file, a directory or both. The root namespace has
 * no name for a file to carry: its definitions are in prelude.g of the
 * tree's own directory, the one special case, and no namespace of the
 * root is named prelude.
 *
 * The whole tree is read on every compile: what a name refers to depends
 * on every namespace from its own out to the root. The namespaces are
 * numbered breadth first and a directory's entries are read in the order
 * of their bytes, so the unit is the same wherever the tree is read.
 *
 * Decisions: a namespace's name is a lower word, as a function's is. A name
 * that begins with "." is skipped, file or directory. A file that does not
 * end in ".g" is not the language's and is skipped; one that does and is
 * not a namespace's name before it is an error, as is a directory that is
 * no lower word. A problem with the tree is a message on stderr, never a
 * diagnostic of the language, since no definition is at fault. */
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

/* ---- names -------------------------------------------------------------- */

static int is_lower(char c) {
    return c >= 'a' && c <= 'z';
}

static int is_digit(char c) {
    return c >= '0' && c <= '9';
}

/* [a-z][a-z0-9]*, the lexer's lower word. */
static int is_lower_word(const char* s, uint32_t len) {
    if (len == 0 || !is_lower(s[0])) {
        return 0;
    }
    for (uint32_t i = 1; i < len; i++) {
        if (!is_lower(s[i]) && !is_digit(s[i])) {
            return 0;
        }
    }
    return 1;
}

/* Copies s into u->paths, NUL-terminated; its offset, or UINT32_MAX when
 * the paths are full, said. */
static uint32_t path_keep(struct unit* u, const char* s, uint32_t len) {
    if (u->paths_len + len + 1 > PATHS_MAX) {
        fprintf(stderr, "lang: the tree's paths are longer than %u bytes\n", PATHS_MAX);
        return UINT32_MAX;
    }
    uint32_t off = u->paths_len;
    memcpy(u->paths + off, s, len);
    u->paths[off + len] = 0;
    u->paths_len += len + 1;
    return off;
}

uint32_t ns_child(const struct unit* u, uint32_t ns, const char* s, uint32_t len) {
    for (uint32_t i = NS_ROOT + 1; i < u->ns_count; i++) {
        const char* name = u->paths + u->nss[i].name;
        if (u->nss[i].parent == ns && strlen(name) == len && memcmp(name, s, len) == 0) {
            return i;
        }
    }
    return 0;
}

const char* ns_str(const struct unit* u, uint32_t ns, char* buf, uint32_t max) {
    uint32_t chain[NS_DEPTH_MAX];
    uint32_t count = 0;
    uint32_t len = 0;
    for (uint32_t n = ns; n > NS_ROOT && count < NS_DEPTH_MAX; n = u->nss[n].parent) {
        chain[count++] = n;
    }
    buf[0] = 0;
    for (uint32_t i = count; i > 0; i--) {
        int n = snprintf(
            buf + len,
            max - len,
            "%s%s",
            len == 0 ? "" : ".",
            u->paths + u->nss[chain[i - 1]].name);
        if (n < 0 || (uint32_t)n >= max - len) {
            break;
        }
        len += (uint32_t)n;
    }
    return buf;
}

/* ---- files ---------------------------------------------------------------- */

static void unit_begin(struct unit* u) {
    if (u->ns_count == 0) {
        memset(&u->nss[0], 0, sizeof u->nss[0]);
        memset(&u->nss[NS_ROOT], 0, sizeof u->nss[NS_ROOT]);
        u->paths[0] = 0; /* the root's name, and offset 0 */
        u->paths_len = 1;
        u->ns_count = NS_ROOT + 1;
    }
}

/* Appends the file at path to the unit: its bytes after the unit's text,
 * its tokens after the unit's. Returns its files[] entry, or NULL, said. */
static struct file* file_read(struct unit* u, const char* path) {
    if (u->file_count == FILES_MAX) {
        fprintf(stderr, "lang: more than %u files\n", FILES_MAX);
        return NULL;
    }
    FILE* fp = fopen(path, "rb");
    if (fp == NULL) {
        fprintf(stderr, "lang: cannot open %s\n", path);
        return NULL;
    }
    uint32_t room = SRC_MAX - u->src_len;
    size_t   n = fread(u->src + u->src_len, 1, (size_t)room + 1, fp);
    int      err = ferror(fp);
    fclose(fp);
    if (err) {
        fprintf(stderr, "lang: cannot read %s\n", path);
        return NULL;
    }
    if (n > room) {
        fprintf(stderr, "lang: %s: the source is larger than %u bytes\n", path, SRC_MAX);
        return NULL;
    }
    struct file* file = &u->files[u->file_count];
    memset(file, 0, sizeof *file);
    file->path = path_keep(u, path, (uint32_t)strlen(path));
    if (file->path == UINT32_MAX) {
        return NULL;
    }
    file->ns = NS_ROOT;
    file->src_off = u->src_len;
    file->src_len = (uint32_t)n;
    file->tok_first = u->tok_count;
    uint32_t count = lex(
        u->src + file->src_off,
        file->src_len,
        file->src_off,
        u->toks + u->tok_count,
        LEX_TOKENS_MAX - u->tok_count);
    if (count == 0) {
        fprintf(stderr, "lang: %s: the source has more than %u tokens\n", path, LEX_TOKENS_MAX);
        return NULL;
    }
    u->src_len += file->src_len;
    u->tok_count += count;
    u->file_count++;
    return file;
}

int tree_text(struct unit* u, const char* path) {
    unit_begin(u);
    if (file_read(u, path) == NULL) {
        return 0;
    }
    u->has_text = 1;
    return 1;
}

static int entry_order(const void* a, const void* b) {
    return strcmp(*(const char* const*)a, *(const char* const*)b);
}

/* The entries of one directory, sorted: names[0..count), each a pointer
 * into text. Returns 0, said, when it cannot be read or holds too much. */
static int dir_entries(
    const char* path, char* text, uint32_t text_max, const char** names, uint32_t* count) {
    DIR* dir = opendir(path);
    if (dir == NULL) {
        fprintf(stderr, "lang: cannot open the directory %s\n", path);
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
            fprintf(stderr, "lang: %s: more than %u entries\n", path, DIR_ENTRIES_MAX);
            closedir(dir);
            return 0;
        }
        if (used + len + 1 > text_max) {
            fprintf(
                stderr, "lang: %s: its entries' names are longer than %u bytes\n", path, text_max);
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

/* The child of ns named by the len bytes at s, made when ns has none of
 * the name yet: its file and its directory name one namespace. Returns 0,
 * said, when the name is no namespace's or a limit is met; path is what
 * the message names. */
static uint32_t ns_enter(
    struct unit* u, uint32_t ns, const char* s, uint32_t len, const char* path) {
    if (!is_lower_word(s, len) || len > NAME_MAX_BYTES) {
        fprintf(
            stderr,
            "lang: %s: a namespace is a lower word of at most %u bytes\n",
            path,
            NAME_MAX_BYTES);
        return 0;
    }
    uint32_t child = ns_child(u, ns, s, len);
    if (child != 0) {
        return child;
    }
    if (u->nss[ns].depth == NS_DEPTH_MAX) {
        fprintf(stderr, "lang: %s: namespaces nest deeper than %u\n", path, NS_DEPTH_MAX);
        return 0;
    }
    if (u->ns_count == NS_MAX) {
        fprintf(stderr, "lang: more than %u namespaces\n", NS_MAX);
        return 0;
    }
    child = u->ns_count;
    memset(&u->nss[child], 0, sizeof u->nss[child]);
    u->nss[child].parent = ns;
    u->nss[child].depth = u->nss[ns].depth + 1;
    u->nss[child].name = path_keep(u, s, len);
    if (u->nss[child].name == UINT32_MAX) {
        return 0;
    }
    u->ns_count++;
    return child;
}

/* One entry of the directory of namespace ns: the directory of a child
 * namespace, the file of one, the root's own file, or nothing of the
 * language's. With shallow only the root's own file is read. */
static int tree_entry(
    struct unit* u, uint32_t ns, const char* dir_path, const char* entry, int shallow) {
    char        path[PATH_BYTES];
    struct stat sb;
    uint32_t    len = (uint32_t)strlen(entry);
    if ((uint32_t)snprintf(path, sizeof path, "%s/%s", dir_path, entry) >= sizeof path) {
        fprintf(stderr, "lang: %s/%s: a path longer than %u bytes\n", dir_path, entry, PATH_BYTES);
        return 0;
    }
    int named_g = len >= 3 && strcmp(entry + len - 2, ".g") == 0;
    if (stat(path, &sb) != 0) {
        if (!named_g) {
            return 1; /* a link to nothing that is no namespace's: not the language's */
        }
        fprintf(stderr, "lang: cannot stat %s\n", path);
        return 0;
    }
    if (S_ISDIR(sb.st_mode)) {
        if (shallow) {
            return 1;
        }
        if (ns == NS_ROOT && strcmp(entry, "prelude") == 0) {
            fprintf(
                stderr,
                "lang: %s: prelude.g is the root namespace's file, so no namespace of the root "
                "is named prelude\n",
                path);
            return 0;
        }
        uint32_t child = ns_enter(u, ns, entry, len, path);
        if (child == 0) {
            return 0;
        }
        u->nss[child].dir = 1;
        return 1;
    }
    if (!named_g) {
        return 1;
    }
    if (!S_ISREG(sb.st_mode)) {
        /* a pipe or a device named as a namespace: reading it could wait
         * for ever */
        fprintf(stderr, "lang: %s: not a file\n", path);
        return 0;
    }
    int own = ns == NS_ROOT && strcmp(entry, "prelude.g") == 0;
    if (shallow && !own) {
        return 1;
    }
    uint32_t in = own ? ns : ns_enter(u, ns, entry, len - 2, path);
    if (in == 0) {
        return 0;
    }
    struct file* file = file_read(u, path);
    if (file == NULL) {
        return 0;
    }
    file->ns = in;
    return 1;
}

int tree_load(struct unit* u, const char* dir, int shallow) {
    /* One directory's entries at a time, so static: the names are copied
     * into the unit before the next directory is read. */
    static char        text[DIR_ENTRIES_MAX * ENTRY_BYTES];
    static const char* names[DIR_ENTRIES_MAX];
    unit_begin(u);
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
            fprintf(stderr, "lang: %s/%s: a path longer than %u bytes\n", dir, sub, PATH_BYTES);
            return 0;
        }
        if (!dir_entries(path, text, sizeof text, names, &count)) {
            return 0;
        }
        for (uint32_t i = 0; i < count; i++) {
            if (!tree_entry(u, ns, path, names[i], shallow)) {
                return 0;
            }
        }
    }
    return 1;
}
