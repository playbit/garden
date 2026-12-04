/* Two boots of the same private archive. The first leaves a checkpoint in
 * slot 7. The next runs out of mapping windows during its first sweep. */
#include "cell/record_internal.h"

static const uint8_t key[32] = { 42 };
static const int64_t end = RECORD_PREFIX + RECORD_EXTENT_SIZE;
enum { SLOT = 7 };

static void seed(void) {
    uint8_t byte = 42;
    cell_assert(cell_record_edit(SLOT, end - 1, &byte, 1) == 0);
    cell_assert(cell_record_edit(SLOT, 0, &byte, 1) == 0);
    cell_assert(cell_record_adopt(SLOT, RECORD_PREFIX) == SYS_E_BOUNDS);
    cell_assert(cell_record_adopt(SLOT, end - 1) == SYS_E_BOUNDS);
    cell_assert(cell_record_edit(SLOT, end + 10, &byte, 0) == 0);
    uint8_t tail[2] = { 1, 1 };
    cell_assert(cell_record_edit_read(SLOT, end - 2, tail, 2) == 0);
    cell_assert(tail[0] == 0 && tail[1] == 42);
    cell_assert(cell_record_edit_read(SLOT, end - 1, tail, 2) == SYS_E_BOUNDS);
    cell_assert(cell_record_adopt(SLOT, end) == 0);
    cell_assert(cell_record_edit_read(SLOT, end - 2, tail, 2) == KV_E_BUSY);
    cell_assert(cell_record_finish(key, sizeof key, SYS_COMMIT_SYNC) >= 0);
    cell_assert(cell_record_edit(SLOT, end - 1, &byte, 1) == 0);
    cell_assert(cell_record_edit(RECORD_BASE_DRAFTS + SLOT, end - 1, &byte, 1) == 0);
    cell_write("abandoned checkpoint ready\n", sizeof "abandoned checkpoint ready\n" - 1);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t dir_id[2];
    int64_t  r = record_journal_id(dir_id);
    if (r == KV_E_NOTFOUND) {
        seed();
        return;
    }
    cell_assert(r == 0);
    int64_t store = cell_store_handle();
    int64_t dir = cell_space_open(store, dir_id);
    cell_assert(dir > 0);
    uint64_t* journal = cell_space_map(dir, 0, 1);
    cell_assert(journal && !memcmp(journal, "GRDNJNL1", 8));
    uint64_t draft[2];
    memcpy(draft, journal + 1 + 2 * SLOT, sizeof draft);
    cell_assert(draft[0] || draft[1]);
    uint64_t seal[2];
    cell_assert(!memcmp(journal + 1 + 2 * RECORD_BASE_DRAFTS, "GRDNSEL1", 8));
    memcpy(seal, journal + 2 + 2 * (RECORD_BASE_DRAFTS + SLOT), sizeof seal);
    cell_assert(seal[0] || seal[1]);
    cell_assert(cell_space_close(dir) == 0);

    int64_t hold = cell_cap_clone(store, SYS_RIGHT_READ);
    cell_assert(hold > 0);
    while (cell_space_reserve(hold, 1)) {}
    uint8_t byte = 0;
    cell_assert(cell_record_read(key, sizeof key, end - 1, &byte, 1) == SYS_E_FULL);
    cell_assert(cell_space_close(hold) == 0);
    cell_assert(cell_record_read(key, sizeof key, end - 1, &byte, 1) == end && byte == 42);
    cell_assert(cell_space_open(store, draft) == SYS_E_INVALID);
    cell_assert(cell_space_open(store, seal) == SYS_E_INVALID);
    cell_write(
        "recovery retried after window pressure\n",
        sizeof "recovery retried after window pressure\n" - 1);
}
