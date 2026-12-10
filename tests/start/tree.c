#include "cell/cell.h"

static const char branch[SYS_SPAWN_WORD_MAX] = "branch";
static const char leaf[SYS_SPAWN_WORD_MAX] = "leaf";

void cell_main(const struct sys_boot_info* boot) {
#ifdef SYS_RIGHT_SAME
    if (boot->entry == 3) {
        for (;;) { /* The holder ends this child by dropping its Cell handle. */
            cell_event_wait();
            cell_event_done();
        }
    }
    if (boot->boot_cap && (boot->boot_rights & SYS_RIGHT_RECV)) {
        int64_t child = hcall(SYS_OP_CELL_FORK, 3, 0, 0, 0, 0, (uintptr_t)branch);
        cell_assert(child > 0);
        int64_t peer = (int64_t)boot->boot_cap;
        cell_msg_recv(peer, 1);
        cell_assert(cell_msg_send(peer, NULL, 0, NULL, 0, 0) == 0);
        for (;;) {
            const struct sys_event* e = cell_event_wait();
            int released = e->kind == SYS_EVENT_MESSAGE && e->endpoint == boot->boot_cap;
            cell_event_done();
            if (released)
                break;
        }
        cell_assert(cell_cap_drop(child) == 0);
        return;
    }
#endif
    if (boot->entry) {
        int64_t               store = (int64_t)boot->store;
        static const uint64_t ids[2][2] = {
            { 0x29ef24df5e243faeull, 0xe81d1882e592cb3eull },
            { 0x8e6ccaafd55a52a4ull, 0xd444d5bafd357d26ull },
        };
        struct sys_space_info info;
        uint64_t              va = cell_space_reserve(store, 1);
        cell_assert(boot->entry <= 2 && va && !cell_space_map_at(store, 0, 1, va, &info));
        cell_assert(!memcmp(info.id, ids[boot->entry - 1], sizeof info.id));
        uint8_t* count = (uint8_t*)(uintptr_t)va;
        cell_assert(*count < 9);
        ++*count;
        cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
        char line[] = "level 0 value 0\n";
        line[6] = (char)('0' + boot->entry);
        line[14] = (char)('0' + *count);
        cell_write(line, sizeof line - 1);
    }
    if (boot->entry == 2)
        return;
    const char* word = boot->entry ? leaf : branch;
#ifdef SYS_RIGHT_SAME     /* The pre-owner image also builds this fixture to populate the disk. */
    if (boot->boot_cap) { /* an unrelated data store with the historical key */
        struct sys_attachment a = { .handle = boot->boot_cap, .rights = SYS_RIGHT_SAME };
        cell_assert(
            hcall(SYS_OP_CELL_FORK, 1, 0, 0, (uintptr_t)&a, 1, (uintptr_t)word) == SYS_E_INVALID);
        cell_assert(cell_cap_drop((int64_t)boot->boot_cap) == 0);
        cell_write("tree: unrelated store refused\n", 30);
        return;
    }
#endif
    int64_t child = hcall(SYS_OP_CELL_FORK, boot->entry + 1, 0, 0, 0, 0, (uintptr_t)word);
    if (child == SYS_E_INVALID) {
        cell_write("named spawn returned INVALID\n", 29);
        cell_exit(1);
    }
    cell_assert(child > 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)child) {
            struct sys_ended end;
            memcpy(&end, e->payload, sizeof end);
            cell_assert(!end.code);
            return;
        }
        cell_event_done();
    }
}
