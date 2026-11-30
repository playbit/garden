/* The resource section ends immediately before the optional G interface.
 * A parser can read an unaligned cache row or a private executable image. */
#ifndef CELL_ASSETS_H
#define CELL_ASSETS_H
#include "cell/sys.h"
struct cell_asset_manifest {
    const uint8_t* slots;
    uint32_t       count;
    uint64_t       bytes;
};
static inline uint64_t cell_asset_memory_size(uint64_t bytes) {
    return bytes ? (bytes + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1) : SYS_PAGE_SIZE;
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
    uint64_t       bytes = 0;
    for (uint32_t i = 0; i < f.count; i++) {
        struct sys_asset_slot slot;
        __builtin_memcpy(&slot, slots + i * sizeof slot, sizeof slot);
        if (slot.size > SYS_MEMORY_SIZE_MAX - bytes)
            return !marked;
        bytes += slot.size;
    }
    /* Previously emitted G binaries carry this same manifest without the header bit. */
    *m = (struct cell_asset_manifest){ .slots = slots, .count = f.count, .bytes = bytes };
    return 1;
}
#endif
