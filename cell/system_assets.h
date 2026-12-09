/* The immutable public blobs distributed in the Garden image, and what a
 * holder of a program's blob bytes checks. Init and source hold the catalog;
 * a started program gets only the slots it reaches. */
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
/* Whether size bytes are the blob Memory of the manifest: its length table,
 * then every slot's bytes, each the blob its slot names. */
static inline int cell_assets_are(
    const uint8_t* bytes, uint64_t size, const struct cell_asset_manifest* m) {
    uint64_t offset = cell_asset_table_size(m->count);
    if (size < offset)
        return 0;
    for (uint32_t i = 0; i < m->count; i++) {
        uint64_t length;
        __builtin_memcpy(&length, bytes + i * sizeof length, sizeof length);
        if (length > size - offset
            || !cell_blob_is(bytes + offset, length, m->slots + i * sizeof(struct sys_asset_slot)))
            return 0;
        offset += length;
    }
    return size == cell_asset_memory_size(offset);
}

/* The catalog: "GRNSYS2", a count, then a length and a Blob ID an entry,
 * then the entries' bytes in order (tools/system-assets.py). */
struct system_asset {
    uint64_t length;
    uint8_t  blob[32];
};
struct system_assets {
    const uint8_t* entries;
    const uint8_t* payload;
    uint32_t       count;
};
static inline int system_assets_open(struct system_assets* out, int64_t cap, uint64_t length) {
    struct sys_mem_info info;
    const uint8_t*      bytes = cell_mem_frozen(cap, &info);
    if (!bytes || length > info.size || length < 16 || __builtin_memcmp(bytes, "GRNSYS2", 8))
        return 0;
    uint64_t count;
    __builtin_memcpy(&count, bytes + 8, 8);
    if (count > SYS_ASSETS_MAX || count > (length - 16) / sizeof(struct system_asset))
        return 0;
    uint64_t start = 16 + count * sizeof(struct system_asset), offset = start;
    for (uint32_t i = 0; i < count; i++) {
        struct system_asset entry;
        __builtin_memcpy(&entry, bytes + 16 + i * sizeof entry, sizeof entry);
        if (entry.length > length - offset
            || !cell_blob_is(bytes + offset, entry.length, entry.blob))
            return 0;
        offset += entry.length;
    }
    if (offset != length)
        return 0;
    *out = (struct system_assets){ bytes + 16, bytes + start, (uint32_t)count };
    return 1;
}
/* The catalog's bytes of the blob id, and their length. */
static inline const uint8_t* system_asset(
    const struct system_assets* catalog, const uint8_t id[32], uint64_t* length) {
    const uint8_t* payload = catalog->payload;
    for (uint32_t i = 0; i < catalog->count; i++) {
        struct system_asset entry;
        __builtin_memcpy(&entry, catalog->entries + i * sizeof entry, sizeof entry);
        if (!__builtin_memcmp(entry.blob, id, 32)) {
            *length = entry.length;
            return payload;
        }
        payload += entry.length;
    }
    return NULL;
}
#endif
