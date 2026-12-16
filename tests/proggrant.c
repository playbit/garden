/* Raw CELL_SPAWN rights and durable ownership. Run this fixture as both
 * the caller and an operator-enrolled target. */
#include "cell/cell.h"
#include <stdbool.h>

static const struct sys_program target __attribute__((used, section(".garden.program"))) = {
    .magic = SYS_PROGRAM_MAGIC,
    .direction = SYS_RIGHT_SEND,
    .key = { { 1 }, { 2 } },
    .named = 1,
    .word = "worker"
};

struct spaces {
    uint64_t table[2], heap[2];
};

static void space_id(int64_t handle, uint64_t block, uint64_t id[2]) {
    struct sys_space_info info;
    uint64_t              va = cell_space_reserve(handle, 1);
    cell_assert(va && cell_space_map_at(handle, block, 1, va, &info) == 0);
    memcpy(id, info.id, sizeof info.id);
}

static int64_t spawn(int64_t endpoint, uint64_t rights) {
    return cell_spawn(&target.key, NULL, NULL, 0, endpoint, (uint32_t)rights);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t                 peer;
    const struct sys_event* first = cell_event_next();
    if (first && first->kind == SYS_EVENT_MESSAGE && !first->endpoint) {
        cell_assert(first->ncaps == 1 && first->size == 8);
        cell_assert(first->entry_kinds == SYS_ENTRY_WRITER);
        int64_t out = (int64_t)first->caps[0];
        cell_event_done();
        cell_assert(cell_cap_clone(out, SYS_RIGHT_SEND) == SYS_E_RIGHTS);
        int64_t other = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &peer);
        cell_assert(other > 0 && cell_msg_send(other, NULL, 0, &out, 1, 0) == SYS_E_RIGHTS);
        struct spaces spaces;
        space_id((int64_t)boot->store, 0, spaces.table);
        /* The runtime already maps the heap's existing blocks. */
        int64_t blocks = cell_space_grow((int64_t)boot->heap, 1);
        cell_assert(blocks > 1);
        space_id((int64_t)boot->heap, (uint64_t)(blocks - 1), spaces.heap);
        cell_assert(cell_msg_send(out, &spaces, sizeof spaces, NULL, 0, 0) == 0);
        return;
    }
    int64_t end = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV, &peer);
    cell_assert(end > 0);
    int64_t fixed = cell_cap_clone(end, SYS_RIGHT_SEND);
    cell_assert(fixed > 0 && spawn(fixed, SYS_RIGHT_SEND) == SYS_E_RIGHTS);
    int64_t movable = cell_cap_clone(end, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER);
    cell_assert(
        movable > 0 && spawn(movable, SYS_RIGHT_SEND | SYS_RIGHT_DUPLICATE) == SYS_E_RIGHTS);
    cell_assert(spawn(end, SYS_RIGHT_SEND | SYS_RIGHT_RECV) == SYS_E_INVALID);
    cell_assert(spawn(end, SYS_RIGHT_RECV) == SYS_E_INVALID);
    cell_msg_recv(peer, 1);
    int64_t child = spawn(end, SYS_RIGHT_SEND);
    cell_assert(child > 0);
    bool replied = false, finished = false;
    while (!replied || !finished) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE) {
            struct spaces spaces;
            cell_assert(e->endpoint == (uint64_t)peer && e->size == sizeof spaces);
            memcpy(&spaces, e->payload, sizeof spaces);
            int64_t table = cell_space_open((int64_t)boot->store, spaces.table);
            cell_assert(table > 0);
            int64_t heap = cell_space_open(table, spaces.heap);
            cell_assert(heap > 0);
            /* These are Bedrock-created spaces in the ownership tree. */
            cell_assert(cell_commit_delete(NULL, 0, &heap, 1, 0) == SYS_E_INVALID);
            cell_assert(cell_commit_delete(NULL, 0, &table, 1, 0) == SYS_E_INVALID);
            cell_assert(cell_space_open((int64_t)boot->store, spaces.heap) == SYS_E_INVALID);
            replied = true;
        }
        if (e->kind == SYS_EVENT_ENDED) {
            struct sys_ended ended;
            cell_assert(e->endpoint == (uint64_t)child && e->size == sizeof ended);
            memcpy(&ended, e->payload, sizeof ended);
            cell_assert(ended.code == 0 && ended.flags == SYS_ENDED_READY);
            finished = true;
        }
        cell_event_done();
    }
    static const char ok[] = "proggrant: SEND alone, child heap opened through its table\n";
    cell_write(ok, sizeof ok - 1);
}
