/* Boot on the image made by ostoretest --start-backlog. */
#include "cell/cell.h"
#include "lib/sha256.h"

void cell_main(const struct sys_boot_info* boot) {
    static const char label[] = "garden store\0/garden/recovered.bin";
    uint8_t           digest[SHA256_SIZE];
    sha256(label, sizeof label - 1, digest);
    int64_t               store = (int64_t)boot->store;
    uint64_t              va = cell_space_reserve(store, 1);
    struct sys_space_info info;
    cell_assert(va && !cell_space_map_at(store, 0, 1, va, &info));
    cell_assert(info.blocks == 1 && !memcmp(info.id, digest, sizeof info.id));
    const uint8_t* bytes = (const uint8_t*)(uintptr_t)va;
    for (uint32_t i = 0; i < SYS_BLOCK_SIZE; i++)
        cell_assert(bytes[i] == 0);
    const uint64_t old_child[2] = { 0xa4, 0xb1 };
    cell_assert(cell_space_open(store, old_child) == SYS_E_INVALID);
    static const char passed[] = "recovered: fresh zero block at the label id, old child gone\n";
    cell_write(passed, sizeof passed - 1);
}
