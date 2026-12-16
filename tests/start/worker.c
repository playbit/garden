/* Started with all four grants. Return the Instance handle after checking
 * which operations it permits outside the booted init. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    static const char label[] = "delegate";
    int64_t           peer = (int64_t)boot->boot_cap;
    cell_assert(boot->sync && boot->heap && boot->store);
    if (!peer) {
        const struct sys_event* first = cell_event_wait();
        cell_assert(first->kind == SYS_EVENT_MESSAGE && !first->endpoint && !first->size);
        cell_assert(first->ncaps == SYS_MSG_CAPS);
        for (uint32_t i = 0; i < SYS_MSG_CAPS; i++) {
            cell_assert(((first->entry_kinds >> (4 * i)) & 15) == SYS_ENTRY_WRITER);
            cell_assert(cell_cap_drop((int64_t)first->caps[i]) == 0);
        }
        cell_event_done();
        cell_assert(cell_cap_drop((int64_t)boot->sync) == 0);
        return;
    }
    cell_msg_recv(peer, 1);
    const struct sys_event* e = cell_event_wait();
    cell_assert(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 1);
    int64_t instance = (int64_t)e->caps[0];
    cell_event_done();
    cell_assert(
        hcall(
            SYS_OP_SPACE_OPEN,
            instance,
            (uintptr_t)label,
            sizeof label - 1,
            SYS_SPACE_OPEN_HEAP,
            0,
            0)
        == SYS_E_INVALID);
    uint8_t* value = cell_space_map((int64_t)boot->store, 0, 1);
    cell_assert(value && *value == 41);
    *value = 42;
    int64_t store = (int64_t)boot->store;
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) > 0);
    cell_assert(cell_msg_send(peer, NULL, 0, &instance, 1, 0) == 0);
}
