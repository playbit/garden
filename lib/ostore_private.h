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
void ostore_use_work(struct ostore* s, struct ostore_pair* pairs, uint32_t n, uint64_t credit);
void ostore_tx_reserved(struct ostore* s, struct ostore_tx_size size);

struct ostore_private {
    uint64_t          rec, block;
    struct ostore_ptr base, leaf;
    /* A checked prepare retains the unused ends of its node pair and
     * unspent run credits. Dropping the leaf restores the same promise. */
    struct ostore_range retained[2];
    uint32_t            credit;
};

int64_t ostore_stage(
    struct ostore*         s,
    struct ostore_private* work,
    uint64_t               rec,
    uint64_t               block,
    const uint8_t*         src,
    struct ostore_pair*    pair,
    int                    retain);
int     ostore_resume(struct ostore* s, struct ostore_private* work, struct ostore_pair* pair);
int64_t ostore_check_work(struct ostore* s, const struct ostore_private* work);
int64_t ostore_reload(
    struct ostore* s, const struct ostore_private* work, uint8_t* dst, struct ostore_block* node);
void ostore_abandon(struct ostore* s, struct ostore_private* work);
/* Count as a write with data = 0. A failed verification consumes neither
 * the working leaf nor a transaction position. */
int64_t ostore_tx_adopt(struct ostore* s, struct ostore_private* work);

#endif
