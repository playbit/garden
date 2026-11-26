/* The acceptance replicator holds UI demo's heap across its restart. This
 * exercises the real writer exclusion checked by CELL_START. */
#include "cell/cell.h"
#include "lib/sha256.h"

const struct sys_event* __real_cell_event_wait(void);

const struct sys_event* __wrap_cell_event_wait(void) {
    const struct sys_event* e = __real_cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof(struct sys_boot_message))
        return e;
    struct sys_boot_message m;
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_EXITED || m.cell != 0 || m.code != SYS_EXIT_FAULTED)
        return e;

    /* The test's named, private heap; the space ID is derived from the
     * boot heap salt and cell label (sv/space.c, boot_space_id). */
    static const char name[] = "garden heap\0/garden/_build/tests/uidemo.g.bin";
    uint8_t           digest[SHA256_SIZE];
    uint64_t          id[2];
    sha256(name, sizeof name - 1, digest);
    memcpy(id, digest, sizeof id);
    int64_t heap = cell_space_open(0, id);
    if (heap < 0 || cell_space_grow(heap, 1) < 0)
        cell_exit(1);
    uint64_t until = cell_ticks() + cell_ticks_per_second();
    while (!cell_space_map(heap, 0, 1)) {
        if (cell_ticks() >= until)
            cell_exit(1);
    }
    static const char acquired[] = "test: replicator acquired UI demo heap\n";
    cell_write(acquired, sizeof acquired - 1);
    until = cell_ticks() + cell_ticks_per_second() / 2;
    while (cell_ticks() < until) {}
    if (cell_space_close(heap) < 0)
        cell_exit(1);
    return e;
}
