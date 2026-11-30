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
static inline int cell_assets(const uint8_t* image, uint64_t size, struct cell_asset_manifest* m) {
    *m = (struct cell_asset_manifest){ 0 };
    if (size >= sizeof(struct sys_program)
        && !__builtin_memcmp(image + size - sizeof(struct sys_program), SYS_PROGRAM_MAGIC, 8))
        size -= sizeof(struct sys_program);
    struct sys_asset_footer f;
    if (size < sizeof f)
        return 1;
    size -= sizeof f;
    __builtin_memcpy(&f, image + size, sizeof f);
    if (__builtin_memcmp(f.magic, SYS_ASSET_MAGIC, sizeof f.magic))
        return 1;
    if (f.reserved || !f.count || f.count > SYS_ASSETS_MAX
        || f.count > size / sizeof(struct sys_asset_slot))
        return 0;
    m->slots = image + size - f.count * sizeof(struct sys_asset_slot);
    m->count = f.count;
    for (uint32_t i = 0; i < m->count; i++) {
        struct sys_asset_slot slot;
        __builtin_memcpy(&slot, m->slots + i * sizeof slot, sizeof slot);
        if (slot.size > SYS_MEMORY_SIZE_MAX - m->bytes)
            return 0;
        m->bytes += slot.size;
    }
    return 1;
}
#endif
