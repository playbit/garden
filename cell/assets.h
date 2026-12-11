/* The blob section ends immediately before the optional G interface.
 * A parser can read an unaligned cache row or a private executable image. */
#ifndef CELL_ASSETS_H
#define CELL_ASSETS_H
#include "cell/sys.h"
struct cell_asset_manifest {
    const uint8_t* slots;
    uint32_t       count;
};
/* A blob catalog: the magic, a u64 count, then a length and a Blob ID an
 * entry, then the entries' bytes in order, little-endian. The image's
 * public one (tools/system-assets.py): a read-only Memory a program finds
 * blobs in by id. */
#define CELL_ASSET_CATALOG_MAGIC "GRNSYS3"
#define CELL_ASSET_DESCRIPTOR    (UINT64_C(1) << 63)
/* A bounded set of installed public ranges, each served by one scoped inbox. */
#define CELL_ASSET_RANGES_MAX 8
struct cell_asset_entry {
    uint64_t length; /* CELL_ASSET_DESCRIPTOR: the body holds its 64-byte v2 descriptor */
    uint8_t  blob[32];
};
struct cell_asset_catalog {
    const uint8_t* entries;
    const uint8_t* payload;
    uint64_t       size; /* through the last entry's bytes */
    uint32_t       count;
};
/* Where a catalog's bytes start: after its header and table. */
static inline uint64_t cell_asset_table_size(uint32_t count) {
    return 16 + (uint64_t)count * sizeof(struct cell_asset_entry);
}
static inline uint64_t cell_asset_memory_size(uint64_t bytes) {
    return bytes ? (bytes + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1) : SYS_PAGE_SIZE;
}
/* The catalog at bytes, every entry within size. Hashes nothing: whoever
 * hands the Memory out has (cell/system_assets.h). */
static inline int cell_asset_catalog_read(
    struct cell_asset_catalog* out, const uint8_t* bytes, uint64_t size) {
    uint64_t count;
    if (size < 16 || __builtin_memcmp(bytes, CELL_ASSET_CATALOG_MAGIC, 8))
        return 0;
    __builtin_memcpy(&count, bytes + 8, 8);
    if (count > SYS_ASSETS_MAX || count > (size - 16) / sizeof(struct cell_asset_entry))
        return 0;
    uint64_t start = cell_asset_table_size((uint32_t)count), offset = start;
    for (uint32_t i = 0; i < count; i++) { /* Bound: SYS_ASSETS_MAX */
        struct cell_asset_entry entry;
        __builtin_memcpy(&entry, bytes + 16 + i * sizeof entry, sizeof entry);
        uint64_t stored = entry.length & CELL_ASSET_DESCRIPTOR ? 64 : entry.length;
        if (stored > size - offset)
            return 0;
        offset += stored;
    }
    *out = (struct cell_asset_catalog){ bytes + 16, bytes + start, offset, (uint32_t)count };
    return 1;
}
/* A blob table: the magic, a u64 count, then a place a slot in slot order,
 * little-endian. Init makes one for a program with a blob the image's
 * catalog lacks, binds to it the objects the places name as it has each,
 * while it writes it (cell/sys.h, SYS_OP_ASSETS_BIND), and freezes it. A
 * cell opens them by number
 * (SYS_OP_ASSET_OPEN) and copies no byte of a blob. */
#define CELL_ASSET_TABLE_MAGIC "GRNBLT1"
/* With this bit set, object indexes a scoped pager and record is byte length. */
#define CELL_ASSET_PAGER     (UINT64_C(1) << 63)
#define CELL_ASSET_INSTALLED (UINT64_C(1) << 62) /* reserve its address at first use */
#define CELL_ASSET_EMPTY     UINT64_MAX
struct cell_asset_place {
    int64_t  record; /* record size for a Space, byte length for a pager, zero otherwise */
    uint64_t object; /* bound Space, catalog, tagged pager index, or CELL_ASSET_EMPTY */
};
_Static_assert(sizeof(struct cell_asset_place) == 16, "a blob table's place: two 64-bit words");
/* The least bytes of a Memory of count slots: a blob table's, and a
 * catalog's table is larger. */
static inline uint64_t cell_asset_least_size(uint32_t count) {
    return 16 + (uint64_t)count * sizeof(struct cell_asset_place);
}
/* The places of the blob table at bytes, of count slots, or NULL: another
 * magic or count, or a size that does not hold them. */
static inline const uint8_t* cell_asset_places(
    const uint8_t* bytes, uint64_t size, uint32_t count) {
    uint64_t stored;
    if (size < cell_asset_least_size(count) || __builtin_memcmp(bytes, CELL_ASSET_TABLE_MAGIC, 8))
        return NULL;
    __builtin_memcpy(&stored, bytes + 8, 8);
    return stored == count ? bytes + 16 : NULL;
}
/* The catalog's bytes of the blob id and their length, or NULL. */
static inline const uint8_t* cell_asset_find(
    const struct cell_asset_catalog* catalog,
    const uint8_t                    id[32],
    uint64_t*                        length,
    int                              descriptor) {
    const uint8_t* payload = catalog->payload;
    for (uint32_t i = 0; i < catalog->count; i++) { /* Bound: SYS_ASSETS_MAX */
        struct cell_asset_entry entry;
        __builtin_memcpy(&entry, catalog->entries + i * sizeof entry, sizeof entry);
        int range = (entry.length & CELL_ASSET_DESCRIPTOR) != 0;
        if (range == descriptor && !__builtin_memcmp(entry.blob, id, 32)) {
            *length = entry.length & ~CELL_ASSET_DESCRIPTOR;
            return payload;
        }
        payload += range ? 64 : entry.length;
    }
    return NULL;
}
static inline const uint8_t* cell_asset(
    const struct cell_asset_catalog* catalog, const uint8_t id[32], uint64_t* length) {
    return cell_asset_find(catalog, id, length, 0);
}
static inline int cell_assets(const uint8_t* image, uint64_t size, struct cell_asset_manifest* m) {
    *m = (struct cell_asset_manifest){ 0 };
    uint32_t flags;
    if (size < SYS_BINARY_FLAGS + sizeof flags)
        return 0;
    __builtin_memcpy(&flags, image + SYS_BINARY_FLAGS, sizeof flags);
    int marked = !!(flags & SYS_BINARY_ASSETS);
    if (size >= sizeof(struct sys_program)
        && !__builtin_memcmp(image + size - sizeof(struct sys_program), SYS_PROGRAM_MAGIC, 8))
        size -= sizeof(struct sys_program);
    struct sys_asset_footer f;
    if (size < sizeof f)
        return !marked;
    size -= sizeof f;
    __builtin_memcpy(&f, image + size, sizeof f);
    if (__builtin_memcmp(f.magic, SYS_ASSET_MAGIC, sizeof f.magic) || f.reserved || !f.count
        || f.count > SYS_ASSETS_MAX || f.count > size / sizeof(struct sys_asset_slot))
        return !marked;
    const uint8_t* slots = image + size - f.count * sizeof(struct sys_asset_slot);
    /* Distinct ids in bytewise order, as the compiler numbers the slots. */
    for (uint32_t i = 1; i < f.count; i++) /* Bound: SYS_ASSETS_MAX */
        if (__builtin_memcmp(
                slots + (i - 1) * sizeof(struct sys_asset_slot),
                slots + i * sizeof(struct sys_asset_slot),
                sizeof(struct sys_asset_slot))
            >= 0)
            return !marked;
    *m = (struct cell_asset_manifest){ .slots = slots, .count = f.count };
    return 1;
}
#endif
