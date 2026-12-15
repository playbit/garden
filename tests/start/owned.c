/* An ordinary SPACE_CREATE grant passed as the default store. Reuse this
 * binary as the enrolled, unnamed program so its heap owner is observable. */
#include "cell/cell.h"

static const struct sys_program target __attribute__((used, section(".garden.program"))) = {
    .magic = SYS_PROGRAM_MAGIC,
    .direction = SYS_RIGHT_SEND,
    .key = { { 1 }, { 2 } },
};
static const char word[SYS_SPAWN_WORD_MAX] = "branch";

/* "garden spawned table\0", "branch" or "#", then the two little-endian
 * words 11 and 22. For the program, hash the "#" key and target.key.code,
 * print that digest after '#', then hash under "garden heap\0". */
static const uint64_t table_id[2] = { 0xbbe356a88ddbdd73ull, 0x76fe2870a1947046ull };
static const uint64_t program_id[2] = { 0xb6dd3faf2235ba86ull, 0xed67d922f37a5a62ull };

static struct sys_space_info info(int64_t h) {
    int64_t               reader = cell_cap_clone(h, SYS_RIGHT_READ);
    struct sys_space_info result = { 0 };
    uint64_t              va = cell_space_reserve(reader, 1);
    cell_assert(reader > 0 && va && cell_space_map_at(reader, 0, 1, va, &result) == 0);
    cell_assert(cell_space_close(reader) == 0);
    return result;
}

static void ended(int64_t child) {
    cell_assert(child > 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)child) {
            struct sys_ended exit;
            memcpy(&exit, e->payload, sizeof exit);
            cell_event_done();
            cell_assert(!exit.code && cell_cap_drop(child) == 0);
            return;
        }
        cell_event_done();
    }
}

static int64_t named(int64_t h) {
    struct sys_attachment a = { .handle = (uint64_t)h, .rights = SYS_RIGHT_SAME };
    return hcall(SYS_OP_CELL_FORK, 2, 0, 0, (uintptr_t)&a, 1, (uintptr_t)word);
}

static int64_t program(int64_t h) {
    return cell_spawn(&target.key, NULL, NULL, 0, h, SYS_RIGHT_SEND);
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t               store = (int64_t)boot->store;
    struct sys_space_info s = info(store);
    if (!boot->entry && cell_event_next()
        && !cell_event_next()->endpoint) { /* the separately enrolled program */
        struct sys_space_info heap = info((int64_t)boot->heap);
        cell_assert(!memcmp(heap.id, program_id, sizeof heap.id));
        return;
    }
    if (boot->entry == 1) {
        cell_assert(s.flags & SYS_SPACE_NEW);
        return;
    }
    if (boot->entry == 2) {
        cell_assert(!memcmp(s.id, table_id, sizeof s.id));
        const struct sys_event* e = cell_event_wait();
        cell_assert(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 1);
        return;
    }
    uint8_t* byte = cell_space_map(store, 0, 1);
    cell_assert(byte != NULL);
    if (!(s.flags & SYS_SPACE_NEW) && !*byte) {
        cell_assert(cell_space_open(store, table_id) > 0 && cell_space_open(store, program_id) > 0);
        cell_write("owned: both children reopened\n", 30);
        return;
    }
    int64_t peer;
    int64_t first = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV, &peer);
    int64_t second = cell_cap_clone(first, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER);
    cell_assert(first > 0 && second > 0);
    if (s.flags & SYS_SPACE_NEW)
        ended(cell_fork(1, NULL, 0, NULL, 0));
    cell_assert(named(first) == SYS_E_INVALID && program(second) == SYS_E_INVALID);
    cell_assert(cell_space_open(store, table_id) == SYS_E_INVALID);
    cell_assert(cell_space_open(store, program_id) == SYS_E_INVALID);
    if (*byte) {
        cell_assert(cell_cap_drop(first) == 0 && cell_cap_drop(second) == 0);
        cell_write("owned: wrong owners refused\n", 28);
        return;
    }
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
    ended(named(first));
    ended(program(second));
    cell_assert(cell_space_open(store, table_id) > 0 && cell_space_open(store, program_id) > 0);
    cell_write("owned: birth and both retries passed\n", 37);
}
