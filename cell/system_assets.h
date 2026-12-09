/* What a holder of blob bytes checks before a program maps them: the
 * image's catalog of public blobs, and a catalog source made for a program. */
#ifndef CELL_SYSTEM_ASSETS_H
#define CELL_SYSTEM_ASSETS_H
#include "cell/cell.h"
#include "cell/assets.h"
#include "lib/sha256.h"

/* The Blob ID of a public blob: SHA-256 of its 64-byte descriptor with both
 * times zero (docs/store.md, "descriptor v1"), so the bytes' alone. */
static inline void cell_blob_id(uint64_t length, const uint8_t digest[32], uint8_t id[32]) {
    uint8_t descriptor[64] = "GRDNBLB1";
    __builtin_memcpy(descriptor + 8, &length, sizeof length);
    __builtin_memcpy(descriptor + 32, digest, 32);
    sha256(descriptor, sizeof descriptor, id);
}
static inline int cell_blob_is(const uint8_t* bytes, uint64_t length, const uint8_t id[32]) {
    uint8_t digest[32], found[32];
    sha256(bytes, length, digest);
    cell_blob_id(length, digest, found);
    return !__builtin_memcmp(found, id, 32);
}
/* Whether every entry's bytes are the blob its id names. */
static inline int cell_asset_catalog_true(const struct cell_asset_catalog* catalog) {
    const uint8_t* payload = catalog->payload;
    for (uint32_t i = 0; i < catalog->count; i++) { /* Bound: SYS_ASSETS_MAX */
        struct cell_asset_entry entry;
        __builtin_memcpy(&entry, catalog->entries + i * sizeof entry, sizeof entry);
        if (!cell_blob_is(payload, entry.length, entry.blob))
            return 0;
        payload += entry.length;
    }
    return 1;
}
/* Whether size bytes are a catalog of the manifest's blobs and no other:
 * an entry a slot in slot order, each the blob its slot names, then the
 * page's padding. */
static inline int cell_assets_are(
    const uint8_t* bytes, uint64_t size, const struct cell_asset_manifest* m) {
    struct cell_asset_catalog catalog;
    if (!cell_asset_catalog_read(&catalog, bytes, size) || catalog.count != m->count
        || size != cell_asset_memory_size(catalog.size))
        return 0;
    for (uint32_t i = 0; i < m->count; i++) /* Bound: SYS_ASSETS_MAX */
        if (__builtin_memcmp(
                catalog.entries + i * sizeof(struct cell_asset_entry) + sizeof(uint64_t),
                m->slots + i * sizeof(struct sys_asset_slot),
                32))
            return 0;
    return cell_asset_catalog_true(&catalog);
}

/* The image's catalog, /system-assets, in the frozen Memory cap: length
 * bytes exactly, every entry the blob its id names. */
static inline int system_assets_open(struct cell_asset_catalog* out, int64_t cap, uint64_t length) {
    struct sys_mem_info       info;
    struct cell_asset_catalog catalog;
    const uint8_t*            bytes = cell_mem_frozen(cap, &info);
    if (!bytes || length > info.size || !cell_asset_catalog_read(&catalog, bytes, length)
        || catalog.size != length || !cell_asset_catalog_true(&catalog))
        return 0;
    *out = catalog;
    return 1;
}
#endif
