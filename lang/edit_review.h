/* What a person must decide between two revisions, and what their
 * candidate holds. Built on edit_merge, which remains the only planner.
 * Nothing here is kept: the pins, the picks and the candidate name every
 * answer, so an interrupted review is computed again. */
#ifndef LANG_EDIT_REVIEW_H
#define LANG_EDIT_REVIEW_H

#include "lang/edit_merge.h"

/* Ours is the target the candidate is meant for, theirs the source. */
enum edit_side { EDIT_BASE, EDIT_OURS, EDIT_THEIRS, EDIT_CANDIDATE };

enum edit_kind {
    EDIT_KIND_OURS = 1,  /* only ours changed it */
    EDIT_KIND_THEIRS,    /* only theirs did */
    EDIT_KIND_BOTH,      /* the same change on both */
    EDIT_KIND_CONFLICT,  /* asks */
    EDIT_KIND_COMPETING, /* asks: both dropped a name and each added its own */
    EDIT_KIND_REBOUND,   /* asks: the written definition may now mean something else */
    EDIT_KIND_MOVE,      /* a possible move. No edit follows from it */
    /* 8 is Source's own. cell/source.h names 9 and 10 too. */
    EDIT_KIND_WRITTEN = 9, /* a constant as each revision has it written */
    EDIT_KIND_VALUE,       /* what that comes to, right after */
};

/* bytes is NULL when that side has no such definition. */
struct edit_piece {
    const char* bytes;
    uint32_t    len;
};

/* key covers the kind, the name and every alternative with its resolved
 * meaning. holds covers what the candidate has there. A decision keeps
 * both, and stands only while a review reports both again. For REBOUND
 * key has the name alone and holds has the meaning, so one answer serves
 * every comparison in which the candidate means that. For COMPETING
 * and MOVE each piece lists names, a line each: those dropped, then what
 * each side added. The candidate's are the dropped names it still has and
 * where they went, which for COMPETING is every name new to it. */
struct edit_item {
    enum edit_kind    kind;
    bool              header; /* name is a file, and this is a comment of its own */
    char              name[DEF_STR_MAX + 10];
    struct edit_piece piece[4];
    uint8_t           key[32];
    uint8_t           holds[32];
};

/* Take theirs for the conflict with this key. Ours is the default. */
struct edit_pick {
    uint8_t key[32];
};

/* An item and its pieces last for the call. */
typedef void edit_report(void* context, const struct edit_item* item);

/* Report each project constant whose written text or checked value is not
 * the same in all four, as two items without a key: they ask nothing. A
 * side that writes it as the candidate does has a value and no text. An
 * empty value is one that the check could not give, which the rest of the
 * revision may still have. A constant that reads the same and comes to
 * something else is the consequence of an edit elsewhere. One that reads
 * otherwise and comes to the same was only rewritten.
 *
 * This checks the constants and what they reach, in the pins' own
 * readings. It replaces what an earlier check left there, and an edit may
 * be planned from them no more. passes is as program_reach takes it. */
void edit_values(
    const struct edit_snapshot pins[4],
    char*                      passes,
    edit_report*               report,
    void*                      arg,
    struct edit_group*         group);

#define EDIT_CONFLICTS_MAX 256

/* With no candidate, plan one: group receives the files that differ from
 * ours and read supplies the reading of them. With a candidate, group
 * receives nothing and read is not called. False means these inputs
 * cannot be compared by definition, and items already reported mean
 * nothing. True says nothing about whether the candidate type checks. */
bool edit_review(
    const struct edit_snapshot pins[3],
    struct checker*            candidate,
    const uint32_t*            candidate_first, /* its first project file, once it is read */
    const struct edit_pick*    picks,
    uint32_t                   count,
    edit_read*                 read,
    void*                      context,
    edit_report*               report,
    void*                      arg,
    struct edit_group*         group);

#endif
