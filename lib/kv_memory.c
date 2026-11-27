/* The Mac KV embedder holds a plain buffer. Discard in place. */
#include "lib/kv.h"

#include <string.h>

int64_t kv_host_discard(struct kv* s, const uint64_t free_blocks[KV_BLOCKS_MAX / 64]) {
    for (uint32_t b = 1; b < s->blocks; b++) {
        if ((free_blocks[b / 64] >> (b % 64)) & 1)
            memset(s->base + (uint64_t)b * KV_BLOCK_SIZE, 0, KV_BLOCK_SIZE);
    }
    return 0;
}
