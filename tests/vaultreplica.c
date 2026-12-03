/* A refused open leaves no live owner. Replacing one sealed row reuses
 * physical pages, bounds the committed extent and preserves the last value. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t id[2];
    uint8_t  logical[16] = { 1 };
    int64_t  h = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    cell_assert(h > 0);
    uint8_t* bad = cell_space_map(h, 0, 1);
    cell_assert(bad && !cell_space_prepare(bad));
    bad[0] = 0xff;
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0 && !cell_space_close(h));

    uint8_t* physical = (uint8_t*)id;
    for (unsigned i = 0; i < 2; i++)
        cell_assert(cell_replica_open(logical, 16, physical, 16, 0) == KV_E_FORMAT);
    cell_assert(cell_replica_retire(physical, 16) >= 0);

    cell_assert(!cell_replica_open(logical, 16, physical, 16, 1));
    uint8_t key[48] = { 1 }, value[1074] = { 1 }, readback[1074];
    for (uint32_t n = 0; n < 4096; n++) {
        memcpy(value, &n, sizeof n);
        cell_assert(cell_replica_write(key, sizeof key, value, sizeof value) >= 0);
    }
    h = cell_space_open(cell_store_handle(), id);
    cell_assert(h > 0);
    struct sys_space_info info;
    uint64_t              va = cell_space_reserve(h, 1);
    cell_assert(va && !cell_space_snapshot_at(h, 0, 1, va, &info));
    cell_assert(info.blocks >= 4 && info.blocks <= 5 && !cell_space_close(h));
    cell_assert(cell_replica_read(key, sizeof key, readback, sizeof readback) == sizeof value);
    cell_assert(!memcmp(readback, value, sizeof value));
    cell_assert(cell_replica_write(key, sizeof key, NULL, 0) >= 0);
    cell_assert(cell_replica_retire(physical, 16) >= 0);
    cell_write("vaultreplica: passed\n", sizeof("vaultreplica: passed\n") - 1);
}
