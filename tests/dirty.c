/* One writer holds 320 small and 600 huge edits at once. Verify every
 * tag before publication and through reopened handles afterwards. */
#include "cell/cell.h"

#define SMALL (5 * SYS_TX_SPACES_MAX)
#define HUGE  600

static int64_t            spaces[SMALL];
static uint64_t           ids[SMALL][2];
static volatile uint32_t* tags[SMALL];

void cell_main(const struct sys_boot_info* boot) {
    int64_t            store = (int64_t)boot->store;
    uint64_t           id[2];
    int64_t            big = cell_space_create(store, HUGE + 1, 0, id);
    volatile uint32_t* data = cell_space_map(big, 1, HUGE);
    cell_assert(big > 0 && data);
    for (uint32_t b = 0; b < HUGE; b++)
        data[b * (SYS_BLOCK_SIZE / sizeof *data)] = b + 1;
    for (uint32_t i = 0; i < SMALL; i++) {
        spaces[i] = cell_space_create(store, 1, 0, ids[i]);
        tags[i] = cell_space_map(spaces[i], 0, 1);
        cell_assert(spaces[i] > 0 && tags[i]);
        *tags[i] = i + 1;
    }
    for (uint32_t pass = 0; pass < 2; pass++) {
        for (uint32_t i = 0; i < SMALL; i++)
            cell_assert(*tags[i] == i + 1);
        for (uint32_t b = 0; b < HUGE; b++)
            cell_assert(data[b * (SYS_BLOCK_SIZE / sizeof *data)] == b + 1);
        if (pass)
            break;
        cell_assert(cell_commit(&big, 1, SYS_COMMIT_SYNC) > 0);
        cell_assert(!cell_space_close(big));
        big = cell_space_open(store, id);
        data = cell_space_map(big, 1, HUGE);
        cell_assert(data != NULL);
        for (uint32_t i = 0; i < SMALL; i += SYS_TX_SPACES_MAX)
            cell_assert(cell_commit(spaces + i, SYS_TX_SPACES_MAX, SYS_COMMIT_SYNC) > 0);
        for (uint32_t i = 0; i < SMALL; i++) {
            cell_assert(!cell_space_close(spaces[i]));
            spaces[i] = cell_space_open(store, ids[i]);
            tags[i] = cell_space_map(spaces[i], 0, 1);
            cell_assert(tags[i] != NULL);
        }
    }
    const char ok[] = "dirty: verified 320 small and 600 huge blocks live and reopened\n";
    cell_write(ok, sizeof ok - 1);
}
