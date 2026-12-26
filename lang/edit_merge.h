/* Three-way merge over immutable directory revisions. */
#ifndef LANG_EDIT_MERGE_H
#define LANG_EDIT_MERGE_H

#include "lang/edit.h"

enum edit_result { EDIT_CLEAN, EDIT_CONFLICT, EDIT_INVALID };

/* Retain all three pins. The name selects the alternatives, including a
 * deletion. For the namespace comment and leading whitespace use its file. */
struct edit_conflict {
    uint8_t revision[3][32]; /* base, ours, theirs */
    char    name[DEF_STR_MAX];
    bool    header;
    bool    rebound;
};

struct edit_choice {
    struct edit_conflict conflict;
    bool                 theirs;
};

/* The filesystem supplies the common ancestor and both heads. On conflict,
 * append a choice for that conflict and call again with the same inputs.
 * A rebound needs an edit to disambiguate the name before merging again.
 * Only EDIT_CLEAN gives a publishable group, including when choosing our
 * bytes leaves no files to replace. The resolution still observes both pins. */
enum edit_result edit_merge(
    const struct edit_snapshot* base,
    const struct edit_snapshot* ours,
    const struct edit_snapshot* theirs,
    const struct edit_choice*   choices,
    uint32_t                    count,
    struct edit_conflict*       conflict,
    edit_read*                  read,
    void*                       context,
    struct edit_group*          group);

#endif
