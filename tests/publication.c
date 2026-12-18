/* Run as init with first=0. Each attempt supplies a separate frozen Memory. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

static int64_t publish(uint64_t size, uint8_t value, bool corrupt) {
    int64_t writer = cell_mem_create(cell_asset_memory_size(size));
    cell_assert(writer > 0);
    uint8_t* bytes = cell_mem_map(writer, NULL);
    cell_assert(bytes != NULL);
    uint64_t blocks = (size + SYS_POOL_MIN + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    memcpy(bytes + SYS_BINARY_RAM, &blocks, sizeof blocks);
    memcpy(
        bytes + SYS_BINARY_RUNTIME,
        (const void*)(uintptr_t)(SYS_CELL_ENTRY_IPA + SYS_BINARY_RUNTIME),
        32);
    struct sys_program t = { .magic = SYS_PROGRAM_MAGIC, .key.code = { 7 } };
    bytes[size - sizeof t - 1] = value;
    memcpy(bytes + size - sizeof t, &t, sizeof t);
    struct sys_program_identity id = { .key = t.key };
    sha256(bytes, size, id.binary);
    if (corrupt)
        id.binary[31] ^= 1;

    int64_t frozen = cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    cell_assert(frozen > 0);
    drop(writer);
    struct sys_image_id image;
    memcpy(image.code, t.key.code, 32);
    memcpy(image.binary, id.binary, 32);
    int64_t h = hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&image, frozen, size, 0, 0);
    if (corrupt || size > SYS_PROGRAM_SIZE_MAX) {
        cell_assert(h == SYS_E_INVALID);
    } else {
        cell_assert(h > 0);
        int64_t again = hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&image, 0, 0, 0, 0);
        cell_assert(again > 0);
        drop(h);
        drop(again);
        cell_assert(!hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&image, 0, 0, 0, 0));
    }
    int64_t r = hcall(SYS_OP_PROGRAM_PUBLISH, instance_, frozen, size, (uintptr_t)&id, 0, 0);
    drop(frozen);
    return r;
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_assert(boot_cap > 0);
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    uint64_t size = SYS_PROGRAM_SIZE_MAX;
    cell_assert(publish(size + 1, 1, false) == SYS_E_INVALID);
    cell_assert(publish(size, 1, true) == SYS_E_INVALID);
    cell_assert(publish(size, 2, false) == 0);
    cell_assert(publish(size, 2, true) == SYS_E_INVALID);
    cell_assert(publish(size, 3, false) == SYS_E_INVALID);
    cell_assert(publish(size, 2, false) == 0);
    SAY("publication: limit, digest, conflict and exact duplicate passed\n");
}
