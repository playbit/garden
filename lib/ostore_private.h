/* Volatile working leaves for the store's embedder. Keep the object held
 * and its committed block unchanged until adoption or abandonment. One
 * owner per position, initially zero. A replacement consumes the previous
 * leaf only on success. No pointer here goes in a record before adoption. */
#ifndef LIB_OSTORE_PRIVATE_H
#define LIB_OSTORE_PRIVATE_H
#include "lib/ostore.h"

/* One pair for each distinct node, plus credits for splittable runs
 * and record debt. A pair is already taken out of free_pages. */
struct ostore_pair {
    uint64_t page[2];
};
#define OSTORE_RUN_PAGES (OSTORE_BLOCK_PAGES + 5)
int  ostore_reserve_work(struct ostore* s, struct ostore_pair* pairs, uint32_t n, uint64_t credit);
void ostore_return_work(struct ostore* s, struct ostore_pair* pairs, uint32_t n, uint64_t credit);

struct ostore_private {
    uint64_t          rec, block;
    struct ostore_ptr base, leaf;
    /* A checked prepare retains the unused ends of its node pair and
     * unspent run credits. Dropping the leaf restores the same promise. */
    struct ostore_range retained[2];
    uint32_t            credit;
};

/* After cancelling a resident proposal, its just-encoded node supplies
 * the places. Otherwise pass NULL to verify the inventory from storage. */
int ostore_resume(
    struct ostore*             s,
    struct ostore_private*     work,
    struct ostore_pair*        pair,
    const struct ostore_block* cached);
int64_t ostore_check_work(struct ostore* s, const struct ostore_private* work);
int64_t ostore_reload(
    struct ostore* s, const struct ostore_private* work, uint8_t* dst, struct ostore_block* node);
void ostore_abandon(struct ostore* s, struct ostore_private* work);
/* Adopt without a data reservation. Direct adoption verifies before
 * taking a transaction position. A failed plan must be cancelled. */
int64_t ostore_tx_adopt(struct ostore* s, struct ostore_private* work);

/* One proposed top per publish handle, regardless of the number of edits.
 * Keep this storage, the path pairs and edits alive independently of the
 * caller. Freeze the participants and their families. Do not rewrite
 * a submitted edit until cancellation finishes. Other Spaces may
 * reserve, spill, reload and abandon work. Readers can unpin throughout. */
#define OSTORE_PLAN_ROOTS 64
struct ostore_root {
    uint64_t            rec;
    struct ostore_ptr   top;
    struct ostore_pair* path;
    uint32_t            paths;
    int                 changed;
};

struct ostore_plan {
    struct ostore_root roots[OSTORE_PLAN_ROOTS];
    uint64_t           marks;
    uint32_t           count, bitmap, end, cleanup;
    int                failed;
    enum { OSTORE_BUILD, OSTORE_CANCEL, OSTORE_APPLY } state;
};

/* Use tx_object, tx_adopt and tx_discard in order. Adoption verifies
 * once and leaves the edit intact. A flush can begin while building.
 * Decide once after revalidating the operation. Only success with publish
 * set is irreversible. On any error or cancellation still run plan_step
 * until it returns 1. Defer new flushes and pins during apply. Finish the
 * last step and the admitted births and retirements under the same lock.
 * marks covers the combined OSTORE_OWED debt of that metadata. */
void    ostore_plan_begin(struct ostore* s, struct ostore_plan* plan);
int64_t ostore_decide(struct ostore* s, int publish, uint64_t marks);
int     ostore_plan_step(struct ostore* s);
/* After successful publication, drop the edit without rereading it. */
void ostore_consumed(struct ostore* s, struct ostore_private* work);

#endif
