/* The default store, opened with a checked header read. An existing
 * index needs no write grant until the caller starts a writer. */
#ifndef CELL_KV_INTERNAL_H
#define CELL_KV_INTERNAL_H
#include "cell/cell.h"

int64_t cell_store_checked(struct kv** result);

#endif
