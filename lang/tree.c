/* lang/tree.c: the files of a unit (docs/lang.md 2, "Namespaces and
 * files"). A source tree is a directory in which a directory is a namespace
 * and a file is a definition, <name>.<kind>.g with the kind one of fn, type,
 * const, global and persist: src/apps/clicker/main.fn.g is the function
 * main of the namespace apps.clicker. The kind is in the name so that
 * Shape, a type, and shape, a function, are two files on a file system
 * that does not tell their case apart.
 *
 * The whole tree is read on every compile: a variant constructor is a name
 * of its type's namespace, so what a name refers to cannot be found by a
 * file's name alone. The namespaces are numbered breadth first and a
 * directory's entries are read in the order of their bytes, so the unit is
 * the same wherever the tree is read.
 *
 * Decisions: a namespace's name is a lower word, as a function's is. A name
 * that begins with "." is skipped, file or directory. A file that does not
 * end in ".g" is not the language's and is skipped; one that does and is
 * not <name>.<kind>.g is an error, as is a directory that is no lower word.
 * A problem with the tree is a message on stderr, never a diagnostic of
 * the language, since no definition is at fault. */
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "lang/ast.h"

#define DIR_ENTRIES_MAX 4096u /* entries of one namespace (docs/source.md 4) */
#define PATH_BYTES      1024u /* one path */
/* What a directory's entries average at most, so that a namespace full of
 * the longest names fits: a name, ".persist.g" and the NUL. */
#define ENTRY_BYTES (NAME_MAX_BYTES + 11u)

/* ---- names -------------------------------------------------------------- */

static int is_lower(char c) {
    return c >= 'a' && c <= 'z';
}

static int is_upper(char c) {
    return c >= 'A' && c <= 'Z';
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

/* [A-Z][a-zA-Z0-9_]*, the lexer's upper word. */
static int is_upper_word(const char* s, uint32_t len) {
    if (len == 0 || !is_upper(s[0])) {
        return 0;
    }
    for (uint32_t i = 1; i < len; i++) {
        if (!is_lower(s[i]) && !is_upper(s[i]) && !is_digit(s[i]) && s[i] != '_') {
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

static const struct {
    const char* word;
    uint8_t     kind;
} file_kinds[] = {
    { "fn", N_FN },         { "type", N_TYPE },       { "const", N_CONST },
    { "global", N_GLOBAL }, { "persist", N_PERSIST },
};

/* <name>.<kind>.g: the definition a file of the tree holds, into file.
 * Functions, globals and persistent roots are lower words, types and
 * constants upper ones (lang.md 2, "Lexical"). */
static int file_named(struct unit* u, struct file* file, const char* entry, const char* path) {
    uint32_t    len = (uint32_t)strlen(entry) - 2; /* without ".g" */
    const char* dot = memchr(entry, '.', len);
    uint32_t    name_len = dot != NULL ? (uint32_t)(dot - entry) : 0;
    uint8_t     kind = 0;
    for (uint32_t i = 0; dot != NULL && i < sizeof file_kinds / sizeof file_kinds[0]; i++) {
        const char* word = file_kinds[i].word;
        if (len - name_len - 1 == strlen(word) && memcmp(dot + 1, word, strlen(word)) == 0) {
            kind = file_kinds[i].kind;
        }
    }
    int upper = kind == N_TYPE || kind == N_CONST;
    if (kind == 0 || !(upper ? is_upper_word(entry, name_len) : is_lower_word(entry, name_len))) {
        fprintf(
            stderr,
            "lang: %s: not <name>.<kind>.g, the kind one of fn, type, const, global, persist\n",
            path);
        return 0;
    }
    if (name_len > NAME_MAX_BYTES) {
        fprintf(stderr, "lang: %s: a name longer than %u bytes\n", path, NAME_MAX_BYTES);
        return 0;
    }
    file->kind = kind;
    file->name = path_keep(u, entry, name_len);
    file->name_len = name_len;
    return file->name != UINT32_MAX;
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

/* One entry of the directory of namespace ns: a namespace of its own, a
 * definition's file, or nothing of the language's. */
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
            return 1; /* a link to nothing that is no definition's: not the language's */
        }
        fprintf(stderr, "lang: cannot stat %s\n", path);
        return 0;
    }
    if (S_ISDIR(sb.st_mode)) {
        if (shallow) {
            return 1;
        }
        if (!is_lower_word(entry, len) || len > NAME_MAX_BYTES) {
            fprintf(
                stderr,
                "lang: %s: a namespace is a lower word of at most %u bytes\n",
                path,
                NAME_MAX_BYTES);
            return 0;
        }
        if (u->nss[ns].depth == NS_DEPTH_MAX) {
            fprintf(stderr, "lang: %s: namespaces nest deeper than %u\n", path, NS_DEPTH_MAX);
            return 0;
        }
        if (u->ns_count == NS_MAX) {
            fprintf(stderr, "lang: more than %u namespaces\n", NS_MAX);
            return 0;
        }
        struct ns* child = &u->nss[u->ns_count];
        child->parent = ns;
        child->depth = u->nss[ns].depth + 1;
        child->name = path_keep(u, entry, len);
        if (child->name == UINT32_MAX) {
            return 0;
        }
        u->ns_count++;
        return 1;
    }
    if (!named_g) {
        return 1;
    }
    if (!S_ISREG(sb.st_mode)) {
        /* a pipe or a device named as a definition: reading it could wait
         * for ever */
        fprintf(stderr, "lang: %s: not a file\n", path);
        return 0;
    }
    struct file* file = file_read(u, path);
    if (file == NULL) {
        return 0;
    }
    file->ns = ns;
    return file_named(u, file, entry, path);
}

int tree_load(struct unit* u, const char* dir, int shallow) {
    /* One directory's entries at a time, so static: the names are copied
     * into the unit before the next directory is read. */
    static char        text[DIR_ENTRIES_MAX * ENTRY_BYTES];
    static const char* names[DIR_ENTRIES_MAX];
    unit_begin(u);
    /* Bound: every namespace is visited once; ns_count grows as their
     * directories are found and is at most NS_MAX. */
    for (uint32_t ns = NS_ROOT; ns < u->ns_count; ns++) {
        char     sub[NS_DEPTH_MAX * (NAME_MAX_BYTES + 1)];
        char     path[PATH_BYTES];
        uint32_t count = 0;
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

static const char* kind_word(uint8_t kind) {
    for (uint32_t i = 0; i < sizeof file_kinds / sizeof file_kinds[0]; i++) {
        if (file_kinds[i].kind == kind) {
            return file_kinds[i].word;
        }
    }
    return "?";
}

uint32_t tree_verify(const struct unit* u) {
    uint32_t wrong = 0;
    for (uint32_t f = 0; f < u->file_count; f++) {
        const struct file* file = &u->files[f];
        const char*        path = u->paths + file->path;
        if (file->kind == 0 || file->errors != 0) {
            continue; /* the text, or a file whose syntax errors were reported */
        }
        if (file->defs == 0 || u->nodes[file->defs].next != 0) {
            fprintf(
                stderr,
                "lang: %s: holds %s, a file of the tree holds one\n",
                path,
                file->defs == 0 ? "no definition" : "more than one definition");
            wrong++;
            continue;
        }
        const struct node* d = &u->nodes[file->defs];
        const struct tok*  t = &u->toks[d->tok];
        if (d->kind != file->kind || t->len != file->name_len
            || memcmp(u->src + t->off, u->paths + file->name, t->len) != 0)
        {
            fprintf(
                stderr,
                "lang: %s: holds %s %.*s, not %s %.*s\n",
                path,
                kind_word(d->kind),
                (int)t->len,
                u->src + t->off,
                kind_word(file->kind),
                (int)file->name_len,
                u->paths + file->name);
            wrong++;
        }
    }
    return wrong;
}
