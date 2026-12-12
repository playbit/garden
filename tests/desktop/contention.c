/* Hold a writable window, or just a watch, across UI demo's restart. */
#include "cell/cell.h"
#include "lib/sha256.h"

const struct sys_event* __real_cell_event_next(void);

static int64_t open_id(const char* name, size_t len) {
    uint8_t  digest[SHA256_SIZE];
    uint64_t id[2];
    sha256(name, len, digest);
    memcpy(id, digest, sizeof id);
    int64_t h = cell_space_open(0, id);
    cell_assert(h > 0);
    return h;
}

const struct sys_event* __wrap_cell_event_next(void) {
    const struct sys_event* e = __real_cell_event_next();
    if (!e || e->kind != SYS_EVENT_MESSAGE || e->size != sizeof(struct sys_boot_message))
        return e;
    struct sys_boot_message m;
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_EXITED || m.cell != 0 || m.code != SYS_EXIT_FAULTED)
        return e;

    static const char heap[] = "garden heap\0/garden/_build/tests/ui_demo.g.bin";
    static const char store[] = "garden store\0/garden/_build/tests/ui_demo.g.bin";
    int64_t h = CONTENTION == 0 ? open_id(heap, sizeof heap - 1) : open_id(store, sizeof store - 1);
    if (CONTENTION == 2) {
        uint64_t va = cell_space_reserve(h, 1);
        cell_assert(va && !cell_space_snapshot_at(h, 0, 1, va, NULL));
        static const char msg[] = "test: replicator kept its watch across restart\n";
        cell_write(msg, sizeof msg - 1);
        return e; /* keep the watch live after the replacement presents */
    }
    uint64_t until = cell_ticks() + cell_ticks_per_second();
    while (!cell_space_map(h, 0, 1))
        cell_assert(cell_ticks() < until);
    static const char acquired[] = "test: replicator acquired UI demo window\n";
    cell_write(acquired, sizeof acquired - 1);
    until = cell_ticks() + cell_ticks_per_second() / 2;
    while (cell_ticks() < until) {}
    if (CONTENTION == 1) {
        int64_t first = open_id(heap, sizeof heap - 1);
        until = cell_ticks() + cell_ticks_per_second();
        while (!cell_space_map(first, 0, 1))
            cell_assert(cell_ticks() < until);
        cell_assert(!cell_space_close(first));
        static const char msg[] = "test: replicator mapped heap while store stayed busy\n";
        cell_write(msg, sizeof msg - 1);
    }
    cell_assert(!cell_space_close(h));
    return e;
}
