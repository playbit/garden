/* The immutable assets distributed in the Garden image. Init and source
 * hold the catalog; a started program gets only its reachable slices. */
#ifndef CELL_SYSTEM_ASSETS_H
#define CELL_SYSTEM_ASSETS_H
#include "cell/cell.h"
#include "cell/assets.h"
#include "lib/sha256.h"

struct system_assets {
    const uint8_t* slots;
    const uint8_t* payload;
    uint32_t       count;
};
static inline int system_assets_open(struct system_assets* out, int64_t cap, uint64_t length) {
    struct sys_mem_info info;
    const uint8_t*      bytes = cell_mem_frozen(cap, &info);
    if (!bytes || length > info.size || length < 16 || __builtin_memcmp(bytes, "GRNSYS1", 8))
        return 0;
    uint64_t count;
    __builtin_memcpy(&count, bytes + 8, 8);
    if (count > SYS_ASSETS_MAX || count > (length - 16) / sizeof(struct sys_asset_slot))
        return 0;
    uint64_t start = 16 + count * sizeof(struct sys_asset_slot), offset = start;
    for (uint32_t i = 0; i < count; i++) {
        struct sys_asset_slot slot;
        __builtin_memcpy(&slot, bytes + 16 + i * sizeof slot, sizeof slot);
        if (slot.size > length - offset)
            return 0;
        uint8_t sum[32];
        sha256(bytes + offset, slot.size, sum);
        if (__builtin_memcmp(sum, slot.digest, 32))
            return 0;
        offset += slot.size;
    }
    if (offset != length)
        return 0;
    *out = (struct system_assets){ bytes + 16, bytes + start, (uint32_t)count };
    return 1;
}
static inline const uint8_t* system_asset(
    const struct system_assets* catalog, uint64_t size, const uint8_t digest[32]) {
    const uint8_t* payload = catalog->payload;
    for (uint32_t i = 0; i < catalog->count; i++) {
        struct sys_asset_slot slot;
        __builtin_memcpy(&slot, catalog->slots + i * sizeof slot, sizeof slot);
        if (slot.size == size && !__builtin_memcmp(slot.digest, digest, 32))
            return payload;
        payload += slot.size;
    }
    return NULL;
}
#endif
