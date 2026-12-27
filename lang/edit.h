/* Structural edits of a complete, pinned collection of G files. */
#ifndef LANG_EDIT_H
#define LANG_EDIT_H

#include "lang/check.h"

/* Parse and run check_begin afresh for each pin and overlay. Project
 * readers resolve_all, including drafts. A checked document reader must
 * also check every definition, e.g. program_reach on all its constants
 * followed by check_def for each. Apply the same checks to candidates.
 * A pin covers the whole collection, including absences and external
 * inputs. Missing files or an incomplete enumeration fail the read. */
struct edit_snapshot {
    uint8_t         revision[32];
    struct checker* ck;
    /* The project's first file and namespace. The external definitions a
     * selection binds are read before them and are never merged. */
    uint32_t first_file, first_ns;
};

/* A checker range belongs to one reading. off is relative to its file. */
struct edit_range {
    struct edit_snapshot source;
    uint32_t             file, off, len;
};

struct edit_file {
    char        path[DEF_STR_MAX + 10]; /* relative, including .g */
    const char* bytes; /* NULL deletes, non-NULL with length zero creates an empty file */
    uint32_t    len;
};

/* Publish only on success. The filesystem must check the revision, all
 * observed heads and grants together. Data lives until the next plan. */
struct edit_group {
    uint8_t          revision[32];
    uint8_t          other[32]; /* second observed head of a merge, zero for ordinary edits */
    uint32_t         count;
    struct edit_file files[2 * FILES_MAX];
    uint32_t         used;
    char             data[EDIT_BYTES_MAX];
};

/* Re-read the base with the proposed replacements, without publishing.
 * Returns a separate, freshly resolved unit or NULL. */
typedef struct checker* edit_read(void* context, const struct edit_group* group);

/* Byte offset of an entry including its attached comments. Zero node
 * means end of file. Offsets are absolute in u->src. */
uint32_t edit_start(const struct unit* u, const struct file* file, uint32_t node);
bool     edit_path(char path[DEF_STR_MAX + 10], const struct unit* u, uint32_t ns);

int edit_equal(struct unit* a, uint32_t x, struct unit* b, uint32_t y);

/* Replace exactly the selected bytes. The reader checks the candidate.
 * A standalone text has one root file named by its relative leaf. */
bool edit_replace(
    const struct edit_snapshot* base,
    const struct edit_range*    range,
    const char*                 text,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group);
bool edit_add(
    const struct edit_snapshot* base,
    const char*                 ns,
    const char*                 text,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group);
bool edit_move(
    const struct edit_snapshot* base,
    const char*                 from,
    const char*                 to,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group);
bool edit_diff(
    const struct edit_snapshot* before, const struct edit_snapshot* after, struct out* out);

#endif
