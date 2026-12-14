/* lang/tree.c: the files and the namespaces of a unit (docs/lang.md 2,
 * "Namespaces and files"), from memory: a namespace is made by its name
 * under its parent, and a file is bytes that its caller put after the
 * unit's text, which are lexed here. Nothing in this file reads a file
 * system: lang/dir.c reads a directory into a unit through it, and what
 * holds a tree some other way, the source graph (docs/source.md 4), is to
 * build its unit the same way.
 *
 * Decisions: a namespace's name is a lower word with no capital, since it
 * names a file and a directory, and a file system may hold fooBar and
 * foobar as one. No namespace of the root is named prelude, since
 * prelude.g there is the root's own file. A problem with the tree is a
 * message on the unit's err, never a diagnostic of the language, since no
 * definition is at fault. */
#include <stdio.h>
#include <string.h>
#include "lang/ast.h"

/* ---- names -------------------------------------------------------------- */

static int is_lower(char c) {
    return c >= 'a' && c <= 'z';
}

static int is_digit(char c) {
    return c >= '0' && c <= '9';
}

/* [a-z][a-z0-9_]*, the lexer's lower word with no capital. */
static int is_ns_word(const char* s, uint32_t len) {
    if (len == 0 || !is_lower(s[0])) {
        return 0;
    }
    for (uint32_t i = 1; i < len; i++) {
        if (!is_lower(s[i]) && !is_digit(s[i]) && s[i] != '_') {
            return 0;
        }
    }
    return 1;
}

/* Copies s into u->paths, NUL-terminated; its offset, or UINT32_MAX when
 * the paths are full, said. */
static uint32_t path_keep(struct unit* u, const char* s, uint32_t len) {
    if (u->paths_len + len + 1 > PATHS_MAX) {
        out_printf(u->err, "lang: the tree's paths are longer than %u bytes\n", PATHS_MAX);
        return UINT32_MAX;
    }
    uint32_t off = u->paths_len;
    memcpy(u->paths + off, s, len);
    u->paths[off + len] = 0;
    u->paths_len += len + 1;
    return off;
}

/* The hash of the name s under namespace ns, as lang/names.c hashes a
 * definition's. */
static uint32_t ns_hash(uint32_t ns, const char* s, uint32_t len) {
    uint32_t h = 2166136261u ^ ns * 2654435761u;
    for (uint32_t i = 0; i < len; i++) {
        h = (h ^ (uint8_t)s[i]) * 16777619u;
    }
    return h;
}

/* The slot of u->ns_slots that holds the child of ns named s, or the empty
 * slot it would take. The table holds at most NS_MAX of its NS_SLOTS, so
 * the probe ends at one or the other. */
static uint32_t ns_slot(const struct unit* u, uint32_t ns, const char* s, uint32_t len) {
    _Static_assert(NS_MAX <= UINT16_MAX && NS_MAX < NS_SLOTS, "ns_slots");
    _Static_assert((NS_SLOTS & (NS_SLOTS - 1)) == 0, "ns_slots: a power of two");
    uint32_t h = ns_hash(ns, s, len);
    uint32_t slot = h & (NS_SLOTS - 1);
    /* Bound: one turn a slot. */
    for (uint32_t i = 0; i < NS_SLOTS; i++) {
        slot = (h + i) & (NS_SLOTS - 1);
        uint32_t n = u->ns_slots[slot];
        if (n == 0) {
            break;
        }
        const char* name = u->paths + u->nss[n].name;
        if (u->nss[n].parent == ns && strlen(name) == len && memcmp(name, s, len) == 0) {
            break;
        }
    }
    return slot;
}

/* Puts namespace n, of u->nss, in u->ns_slots, where no namespace of its
 * parent has its name. */
static void ns_index(struct unit* u, uint32_t n) {
    const char* name = u->paths + u->nss[n].name;
    uint32_t    slot = ns_slot(u, u->nss[n].parent, name, (uint32_t)strlen(name));
    u->ns_slots[slot] = (uint16_t)n;
}

/* u->ns_slots made again for u->nss[NS_ROOT + 1 .. ns_count). */
static void ns_reindex(struct unit* u) {
    memset(u->ns_slots, 0, sizeof u->ns_slots);
    for (uint32_t n = NS_ROOT + 1; n < u->ns_count; n++) {
        ns_index(u, n);
    }
}

uint32_t ns_child(const struct unit* u, uint32_t ns, const char* s, uint32_t len) {
    return u->ns_slots[ns_slot(u, ns, s, len)];
}

/* The namespace with the full name s, the root for no name; 0 for none
 * such, which a name with an empty word, "lib.", is. */
uint32_t ns_full(const struct unit* u, const char* s) {
    uint32_t ns = NS_ROOT;
    /* Bound: each turn consumes a word and its dot. */
    while (s != NULL && ns != 0) {
        const char* dot = strchr(s, '.');
        ns = ns_child(u, ns, s, dot != NULL ? (uint32_t)(dot - s) : (uint32_t)strlen(s));
        s = dot != NULL ? dot + 1 : NULL;
    }
    return ns;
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

void tree_begin(struct unit* u) {
    if (u->ns_count == 0) {
        memset(&u->nss[0], 0, sizeof u->nss[0]);
        memset(&u->nss[NS_ROOT], 0, sizeof u->nss[NS_ROOT]);
        u->paths[0] = 0; /* the root's name, and offset 0 */
        u->paths_len = 1;
        u->ns_count = NS_ROOT + 1;
        memset(u->ns_slots, 0, sizeof u->ns_slots);
    }
}

/* Keep the root and paths to files. While loading a directory, tree_ns
 * also creates entries for directories that turn out to contain no G files.
 * Before parsing, only files and namespaces refer to namespace indices. */
void tree_finish(struct unit* u) {
    uint32_t kept[NS_MAX] = { [NS_ROOT] = NS_ROOT };
    for (uint32_t f = 0; f < u->file_count; f++) {
        kept[u->files[f].ns] = 1;
    }
    for (uint32_t n = u->ns_count; n-- > NS_ROOT + 1;) {
        if (u->nss[n].is_binary)
            kept[n] = 1;
        if (kept[n]) {
            kept[u->nss[n].parent] = 1;
        }
    }
    uint32_t count = NS_ROOT + 1;
    for (uint32_t n = NS_ROOT + 1; n < u->ns_count; n++) {
        if (kept[n]) {
            u->nss[count] = u->nss[n];
            u->nss[count].parent = kept[u->nss[count].parent];
            kept[n] = count++;
        }
    }
    for (uint32_t f = 0; f < u->file_count; f++) {
        u->files[f].ns = kept[u->files[f].ns];
    }
    u->ns_count = count;
    ns_reindex(u);
}

uint32_t tree_ns(struct unit* u, uint32_t ns, const char* s, uint32_t len, const char* path) {
    if (!is_ns_word(s, len) || len > NAME_MAX_BYTES) {
        out_printf(
            u->err,
            "lang: %s: a namespace is a lower word with no capital, of at most %u bytes\n",
            path,
            NAME_MAX_BYTES);
        return 0;
    }
    uint32_t child = ns_child(u, ns, s, len);
    if (u->nss[ns].is_binary || (child && u->nss[child].is_binary)) {
        out_printf(u->err, "lang: %s collides with a binary leaf\n", path);
        return 0;
    }
    if (child != 0) {
        return child;
    }
    if (ns == NS_ROOT && len == 7 && memcmp(s, "prelude", 7) == 0) {
        out_printf(
            u->err,
            "lang: %s: prelude.g is the root namespace's file, so no namespace of the root "
            "is named prelude\n",
            path);
        return 0;
    }
    if (u->nss[ns].depth == NS_DEPTH_MAX) {
        out_printf(u->err, "lang: %s: namespaces nest deeper than %u\n", path, NS_DEPTH_MAX);
        return 0;
    }
    if (u->ns_count == NS_MAX) {
        out_printf(u->err, "lang: more than %u namespaces\n", NS_MAX);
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
    ns_index(u, child);
    return child;
}

int tree_digest(const char hex[64], uint8_t digest[32]) {
    memset(digest, 0, 32);
    for (uint32_t i = 0; i < 64; i++) {
        char c = hex[i];
        int  v = c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
        if (v < 0)
            return 0;
        digest[i / 2] |= (uint8_t)(v << (i % 2 ? 0 : 4));
    }
    return 1;
}

int tree_binary(
    struct unit* u,
    uint32_t     parent,
    const char*  name,
    uint32_t     len,
    const char*  bytes,
    uint32_t     size,
    const char*  path) {
    if (ns_child(u, parent, name, len) || size != 65 || bytes[64] != '\n') {
        out_printf(u->err, "lang: %s: duplicate name or invalid binary digest\n", path);
        return 0;
    }
    uint32_t n = tree_ns(u, parent, name, len, path);
    if (!n)
        return 0;
    if (!tree_digest(bytes, u->nss[n].digest)) {
        out_printf(u->err, "lang: %s: expected lowercase SHA-256\n", path);
        return 0;
    }
    u->nss[n].is_binary = 1;
    return 1;
}

char* tree_room(struct unit* u, uint32_t* room) {
    if (u->file_count == FILES_MAX) {
        out_printf(u->err, "lang: more than %u files\n", FILES_MAX);
        return NULL;
    }
    *room = EDIT_BYTES_MAX - u->src_len;
    return u->src + u->src_len;
}

struct file* tree_file(struct unit* u, uint32_t ns, const char* path, uint32_t len) {
    if (u->file_count == FILES_MAX || len > EDIT_BYTES_MAX - u->src_len) {
        out_printf(u->err, "lang: internal: %s: a file with no room asked for it\n", path);
        return NULL;
    }
    struct file* file = &u->files[u->file_count];
    memset(file, 0, sizeof *file);
    file->path = path_keep(u, path, (uint32_t)strlen(path));
    if (file->path == UINT32_MAX) {
        return NULL;
    }
    file->ns = ns;
    if (!tree_lex(u, file, len))
        return NULL;
    u->file_count++;
    return file;
}

int tree_lex(struct unit* u, struct file* file, uint32_t len) {
    uint32_t quotes = u->quote_bytes;
    file->src_off = u->src_len;
    file->src_len = len;
    file->tok_first = u->tok_count;
    if (u->grow) {
        /* At most one token per byte, then a final semicolon and EOF.
         * An implicit semicolon takes a newline or one of a comment's
         * two leading dashes. Cap the request just as lex caps writes. */
        uint32_t end = u->tok_count + len + 2;
        if (end > LEX_TOKENS_MAX)
            end = LEX_TOKENS_MAX;
        u->grow((uintptr_t)u->toks + end * sizeof *u->toks);
    }
    uint32_t count = lex(
        u->src + file->src_off,
        file->src_len,
        file->src_off,
        u->toks + u->tok_count,
        LEX_TOKENS_MAX - u->tok_count,
        &quotes);
    if (count == 0) {
        out_printf(
            u->err,
            "lang: %s: the source has more than %u tokens\n",
            u->paths + file->path,
            LEX_TOKENS_MAX);
        return 0;
    }
    if (u->src_len + len - quotes > SRC_MAX) {
        out_printf(
            u->err,
            "lang: %s: the source is larger than %u bytes excluding identifier quotes\n",
            u->paths + file->path,
            SRC_MAX);
        return 0;
    }
    u->src_len += file->src_len;
    u->tok_count += count;
    u->quote_bytes = quotes;
    return 1;
}
