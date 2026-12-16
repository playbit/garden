/* cell/sync.h: the sync Channel between the replicator and a cell whose
 * store it fills while the cell runs (docs/kvr.md 5): what the replicator
 * sends on the cell's end, the boot info's sync word, and what the cell's
 * runtime (cell/kv.c) answers. Bedrock copies these and parses none. */
#ifndef CELL_SYNC_H
#define CELL_SYNC_H

#include <stdint.h>

/* The messages, each a struct sync_message. HELLO comes first and once,
 * its capability the Memory object the batches ride in, READ. APPLY says
 * a batch of count entries in the object's first bytes bytes; the
 * runtime applies it by last writer wins, commits the store, and answers
 * ACK with the entries applied and the generation, or applied negative
 * for a batch it could not take, dropped. One APPLY is outstanding.
 * After refusing, a raw owner can send RETRY on this same Channel
 * when it makes room. All other fields are zero. RETRY never ACKs. */
#define SYNC_HELLO 1
#define SYNC_APPLY 2
#define SYNC_ACK   3
#define SYNC_RETRY 4

#define SYNC_BATCH_SIZE 0x200000 /* 2 MiB: a leaf of KVT_VALUE_MAX with room, or many smaller */

struct sync_message { /* 32 bytes */
    uint32_t kind;
    uint32_t count;      /* APPLY: entries in batch. ACK: 1 when winners exceeded quota. */
    uint64_t bytes;      /* APPLY: the batch's bytes in the object */
    int64_t  applied;    /* ACK: entries written, or an error */
    uint64_t generation; /* ACK: the store's generation after the commit */
};

/* An entry of a batch, 8-aligned: this header, the key, then the leaf's
 * entry bytes as they are in a tree (docs/kvt.md 2: hash, flags, clock,
 * value), which the runtime verifies with kvt_leaf_check. */
struct sync_entry {
    uint32_t key_len;
    uint32_t entry_len;
};

#endif /* CELL_SYNC_H */
