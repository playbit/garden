/* The default store, opened with a checked header read. An existing
 * index needs no write grant until the caller starts a writer. */
#ifndef CELL_KV_INTERNAL_H
#define CELL_KV_INTERNAL_H
#include "cell/cell.h"

int64_t cell_store_checked(struct kv** result);

/* One fixed-size value from plain root 0 at one committed generation.
 * Leave the owner's live mapping alone. Never format an empty index. */
int64_t cell_kv_get_inline_snapshot(
    int64_t owner, const uint8_t* key, uint32_t key_size, void* value, uint32_t size);

/* The same value through an open store's own mapping, whose blocks stay
 * resident until Bedrock evicts them. It sees what the store's writer has committed,
 * published or not. */
int64_t cell_kv_get_inline(
    struct kv* s, const uint8_t* key, uint32_t key_size, void* value, uint32_t size);

/* Settle a refused local edit or APPLY on the private replica only.
 * Another owner can have unrelated edits pending in its Space. */
int64_t cell_replica_settle(struct kv* s, int64_t result);

#endif
