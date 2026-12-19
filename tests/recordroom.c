/* Two boots on 256 MiB. Exhaust write admission with a separate Space
 * while an extent is open, then before reopening an archive and a replica. */
#include "cell/record_internal.h"
#include "tests/store_pressure.h"

struct ids {
    uint64_t archive[2];
    uint8_t  replica[16];
};

static const uint8_t key[32] = { 42 }, logical[16] = { 1 };

static void retry_write(void) {
    uint8_t b = 17;
    cell_assert(!cell_record_edit(0, 0, &b, 0));
    cell_assert(!cell_record_edit(1, RECORD_PREFIX, &b, 1));
    int64_t h = store_pressure(128, NULL);
    int64_t off = RECORD_PREFIX + SYS_BLOCK_SIZE;
    cell_assert(cell_record_edit(0, 0, &b, 1) == SYS_E_DISK_FULL);
    cell_assert(cell_record_edit(1, off, &b, 1) == SYS_E_DISK_FULL);
    cell_assert(!cell_space_close(h));
    cell_assert(!cell_record_edit(0, 0, &b, 1));
    cell_assert(!cell_record_edit(1, off, &b, 1));
    cell_assert(cell_record_retry(0) == 1);
    h = store_pressure(128, NULL);
    off += SYS_BLOCK_SIZE;
    cell_assert(cell_record_edit(1, off, &b, 1) == SYS_E_DISK_FULL);
    cell_assert(cell_record_retry(0) == 1);
    cell_assert(cell_record_edit(1, off, &b, 1) == SYS_E_FULL);
    cell_assert(!cell_space_close(h));
    cell_assert(!cell_record_adopt(0, 0) && !cell_record_adopt(1, 0));
}

/* Move both frontiers beyond block zero. The last grant can admit
 * metadata but no new leaf. After each refusal a different writer
 * must get it back with both owners and the pressure still live. */
static void index_refusals(void) {
    static uint8_t payload[800 * 1024];
    uint8_t        other[32] = { 1 };
    for (uint8_t i = 1; i <= 3; i++) {
        other[0] = i;
        cell_assert(cell_replica_write(other, sizeof other, payload, sizeof payload) >= 0);
    }
    /* Each record commits separately, copying the leaf and then its parent. */
    uint8_t name[32] = { 9 };
    for (uint32_t i = 0; i < 320; i++) {
        memcpy(name + 1, &i, sizeof i);
        cell_assert(!cell_record_stage(1));
        cell_assert(cell_record_finish(name, sizeof name, 0) >= 0);
    }
    name[0]++;
    cell_assert(!cell_record_stage(1));
    uint64_t id[2];
    int64_t  h = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, id);
    cell_assert(h > 0);
    uint8_t* spare = cell_space_map(h, 0, 1);
    cell_assert(spare && !cell_space_prepare(spare));
    int64_t full = store_pressure(128, NULL);
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    cell_assert(cell_replica_write(key, sizeof key, other, sizeof other) == SYS_E_DISK_FULL);
    cell_assert(!cell_space_prepare(spare));
    cell_assert(cell_commit(&h, 1, SYS_COMMIT_SYNC) > 0);
    cell_assert(cell_record_retry(0) == 1);
    cell_assert(cell_record_finish(name, sizeof name, 0) == SYS_E_FULL);
    cell_assert(!cell_space_prepare(spare));
    cell_assert(!cell_space_close(h) && !cell_space_close(full));
    cell_assert(!cell_record_stage(1));
    cell_assert(cell_record_finish(name, sizeof name, SYS_COMMIT_SYNC) >= 0);
}

void cell_main(const struct sys_boot_info* boot) {
    /* Only the stimulus uses a deadline. Return the promises while
     * keeping the app, its private Space and its writer alive. */
    if (boot->sync) {
        uint32_t count;
        int64_t  h = store_pressure(128, &count);
        cell_assert(count && count < 128 && cell_record_retry(0));
        cell_write("recordroom: holding\n", sizeof "recordroom: holding\n" - 1);
        uint64_t deadline = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0) + 6000000000;
        while (cell_wait_until(deadline) > 0) {
            while (cell_event_next())
                cell_event_done();
        }
        struct sys_block_range all = { 0, count };
        cell_assert(!cell_space_discard(h, &all, 1));
        cell_write("recordroom: cancelled\n", sizeof "recordroom: cancelled\n" - 1);
        for (;;) { /* until STOP */
            (void)cell_event_wait();
            cell_event_done();
        }
    }
    struct ids* ids = cell_root();
    uint8_t     value[1074] = { 37 };
    if (!ids) {
        ids = cell_set_root(cell_palloc(sizeof *ids));
        uint64_t archive[2];
        int64_t  h = cell_space_create(cell_store_handle(), 1, SYS_SPACE_PRIVATE, archive);
        cell_assert(h > 0 && cell_commit(&h, 1, 0) > 0 && !cell_record_mount(h));
        memcpy(ids->archive, archive, sizeof archive);
        cell_assert(!cell_record_stage(1) && !cell_record_write(0, value, 1));
        cell_assert(cell_record_finish(key, sizeof key, SYS_COMMIT_SYNC) >= 0);
        cell_assert(!cell_replica_open(logical, 16, ids->replica, 16, 1));
        cell_assert(cell_commit(&cell_heap, 1, SYS_COMMIT_SYNC) > 0);
        cell_assert(cell_replica_write(key, sizeof key, value, sizeof value) >= 0);
        index_refusals();
        retry_write();
        cell_write("recordroom: retry ok\n", sizeof "recordroom: retry ok\n" - 1);
        return;
    }
    int64_t h = store_pressure(128, NULL);
    int64_t archive = cell_space_open(cell_store_handle(), ids->archive);
    /* The same checked view used by direct pulls can open a populated
     * index here. Starting a merge must return the refusal to the caller. */
    static struct kv checked;
    cell_assert(archive > 0 && !cell_kv_open_prepared(archive, &checked));
    cell_assert(kv_begin_write(&checked, 0) == SYS_E_DISK_FULL);
    cell_assert(!cell_kv_close(&checked));
    archive = cell_space_open(cell_store_handle(), ids->archive);
    cell_assert(archive > 0 && !cell_record_mount(archive));
    uint8_t bytes[sizeof value];
    cell_assert(cell_record_read(key, sizeof key, 0, bytes, 1) == 1 && bytes[0] == value[0]);
    cell_assert(!cell_replica_open(logical, 16, ids->replica, 16, 0));
    cell_assert(cell_replica_read(key, sizeof key, bytes, sizeof bytes) == sizeof bytes);
    cell_assert(!memcmp(value, bytes, sizeof bytes));
    cell_assert(cell_record_retry(0) == 1 && !cell_space_close(h));
    cell_write("recordroom: reopen ok\n", sizeof "recordroom: reopen ok\n" - 1);
}
