/* Volatile working leaves for the store's embedder. Keep the object held
 * and its committed block unchanged until adoption or abandonment. One
 * owner per position, initially zero. A replacement consumes the previous
 * leaf only on success. No pointer here goes in a record before adoption. */
#ifndef LIB_OSTORE_PRIVATE_H
#define LIB_OSTORE_PRIVATE_H
#include "lib/ostore.h"

struct ostore_private {
    uint64_t          rec, block;
    struct ostore_ptr base, leaf;
};

int64_t ostore_stage(
    struct ostore*         s,
    struct ostore_private* work,
    uint64_t               rec,
    uint64_t               block,
    const uint8_t*         src);
int64_t ostore_reload(
    struct ostore* s, const struct ostore_private* work, uint8_t* dst, struct ostore_block* node);
void ostore_abandon(struct ostore* s, struct ostore_private* work);
/* Count as a write with data = 0. A failed verification consumes neither
 * the working leaf nor a transaction position. */
int64_t ostore_tx_adopt(struct ostore* s, struct ostore_private* work);

#endif
