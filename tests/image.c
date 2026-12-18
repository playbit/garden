/* Run as init with first=0. Each attempt supplies a separate frozen Memory. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

static void check_image(uint64_t size, bool corrupt) {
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
    memcpy(bytes + size - sizeof t, &t, sizeof t);
    struct sys_image_id image;
    memcpy(image.code, t.key.code, 32);
    sha256(bytes, size, image.binary);
    if (corrupt)
        image.binary[31] ^= 1;

    int64_t frozen = cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    cell_assert(frozen > 0);
    drop(writer);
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
    drop(frozen);
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_assert(boot_cap > 0);
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    uint64_t size = SYS_PROGRAM_SIZE_MAX;
    check_image(size + 1, false);
    check_image(size, true);
    check_image(size, false);
    SAY("image: limit, digest, live reuse and release passed\n");
}
