/* M6. ./run.sh incognito=1 first=0 _build/tests/live_cells.bin
 * The first cell closes the boot reader. No exit broadcast participates. */
#include "cell/cell.h"

static uint64_t                instance;
static struct sys_inspect_cell page;

static int64_t inspect(uint64_t start, uint64_t flags) {
    return hcall(
        SYS_OP_INSTANCE_INSPECT,
        instance,
        (uintptr_t)&page,
        sizeof page,
        SYS_INSPECT_CELLS,
        start,
        flags);
}

static void event(uint32_t kind) {
    const struct sys_event* e = cell_event_wait();
    cell_assert(e->kind == kind);
    if (kind == SYS_EVENT_CELLS)
        cell_assert(!e->endpoint && !e->size && !e->ncaps && !e->seq);
    cell_event_done();
}

static void fill(void) {
    int64_t rx;
    int64_t tx = cell_channel_create(SYS_CQ_ENTRIES, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &rx);
    cell_assert(tx > 0);
    cell_msg_recv(rx, SYS_CQ_ENTRIES);
    for (unsigned i = 0; i < SYS_CQ_ENTRIES; i++)
        cell_assert(!cell_msg_send(tx, NULL, 0, NULL, 0, 0));
    cell_assert(cell_event_peek(SYS_CQ_ENTRIES - 1) != NULL);
    cell_assert(!cell_cap_drop(rx) && !cell_cap_drop(tx));
}

static void controls(int64_t worker) {
    cell_assert(inspect(0, SYS_INSPECT_ARM_CELLS) == 1 && page.index == 0);
    fill();
    /* The only changed record is behind the cursor. Finish the scan
     * and read page zero normally before giving back any CQ room. */
    cell_assert(!hcall(SYS_OP_CELL_PAUSE, worker, 0, SYS_PAUSE, 0, 0, 0));
    cell_assert(!hcall(SYS_OP_CELL_PAUSE, worker, 0, SYS_RESUME, 0, 0, 0));
    cell_assert(!hcall(SYS_OP_CELL_PAUSE, worker, 0, SYS_PAUSE, 0, 0, 0));
    cell_assert(inspect(1, 0) == 1 && page.index != 0);
    cell_assert(!inspect(page.index + 1, 0));
    cell_assert(inspect(0, 0) == 1 && page.state == SYS_CELL_STATE_PAUSED);
    for (unsigned i = 0; i < SYS_CQ_ENTRIES; i++)
        event(SYS_EVENT_MESSAGE);
    event(SYS_EVENT_CELLS);
    cell_assert(inspect(0, SYS_INSPECT_ARM_CELLS) == 1 && page.state == SYS_CELL_STATE_PAUSED);
    cell_assert(hcall(SYS_OP_CELL_PAUSE, worker, 0, SYS_PAUSE, 0, 0, 0) == 1);
    cell_assert(!cell_event_next());
    cell_assert(!hcall(SYS_OP_CELL_PAUSE, worker, 0, SYS_RESUME, 0, 0, 0));
    event(SYS_EVENT_CELLS);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        event(SYS_EVENT_MESSAGE);
        cell_wait();
        cell_exit(1);
    }
    int64_t reader = (int64_t)boot->boot_cap;
    while (!instance) {
        cell_msg_recv(reader, 1);
        const struct sys_event* e = cell_event_wait();
        cell_assert(e->kind == SYS_EVENT_MESSAGE && e->size == sizeof(struct sys_boot_message));
        struct sys_boot_message m;
        memcpy(&m, e->payload, sizeof m);
        if (m.kind == SYS_BOOT_INSTANCE)
            instance = e->caps[0];
        cell_event_done();
    }
    cell_assert(!cell_cap_drop(reader));
    cell_assert(inspect(1, SYS_INSPECT_ARM_CELLS) == SYS_E_INVALID);
    cell_assert(inspect(0, 3) == SYS_E_INVALID);
    cell_assert(inspect(0, SYS_INSPECT_ARM_CLIENTS) == 1);
    int64_t a = cell_fork(1, NULL, 0, NULL, 0);
    cell_assert(a > 0);
    event(SYS_EVENT_READY);
    cell_assert(!cell_event_next());
    controls(a);
    cell_assert(inspect(0, SYS_INSPECT_ARM_CELLS) == 1);
    uint64_t first = page.incarnation;
    cell_assert(!hcall(SYS_OP_CELL_STOP, instance, page.index, first, 0, 0, 0));
    event(SYS_EVENT_ENDED);
    event(SYS_EVENT_CELLS);
    cell_assert(inspect(0, SYS_INSPECT_ARM_CELLS) == 1 && page.state == SYS_CELL_STATE_FREE);
    int64_t b = cell_fork(1, NULL, 0, NULL, 0);
    cell_assert(b > 0);
    event(SYS_EVENT_CELLS);
    event(SYS_EVENT_READY);
    cell_assert(inspect(0, 0) == 1 && page.index == 0 && page.incarnation > first);
    cell_assert(hcall(SYS_OP_CELL_STOP, instance, 0, first, 0, 0, 0) == SYS_E_INVALID);
    cell_assert(!cell_cap_drop(a) && !cell_cap_drop(b));
    static const char ok[] = "live cells: ok\n";
    cell_write(ok, sizeof ok - 1);
    cell_exit(0);
}
