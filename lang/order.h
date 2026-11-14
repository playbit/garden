/* lang/order.h: the merge of a namespace's order as a list (docs/source.md
 * 5), a function of three lists alone: lang/order.c. */
#ifndef LANG_ORDER_H
#define LANG_ORDER_H

#include <stdint.h>
#include "lang/ast.h"

/* The identities one merge names: the base's entries and the two heads',
 * at most NS_ENTRIES_MAX each. */
#define ORDER_IDS  (3u * NS_ENTRIES_MAX)
#define ORDER_NONE UINT32_MAX

/* The merged order of one namespace. base, lo and hi are the entries of
 * the base and of the two heads, lo the head whose commit hash is the
 * lower, each in its order, as identities below ids (at most ORDER_IDS),
 * none twice in one list: the caller gives one definition, or one free
 * comment of a text and an occurrence, one identity in all three.
 * kept[id] says the merged list holds the entry; every kept identity is in
 * at least one list. The kept entries in their merged order into out,
 * which has room for ids: their count, or ORDER_NONE said on err for a
 * call that breaks these rules. */
uint32_t order_merge(
    const uint32_t* base,
    uint32_t        base_n,
    const uint32_t* lo,
    uint32_t        lo_n,
    const uint32_t* hi,
    uint32_t        hi_n,
    const uint8_t*  kept,
    uint32_t        ids,
    uint32_t*       out,
    struct out*     err);

#endif
