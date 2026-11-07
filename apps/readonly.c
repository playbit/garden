/* apps/readonly: the deliberate write through a READ-only capability. The
 * cell sends itself a Memory capability masked to READ over a Channel, maps
 * the copy, reads through it, then writes to it. The cell runtime installed
 * those pages read-only, so the write is a stage-1 permission fault inside
 * the cell: a fault record with FAR in the window region, and the run ends.
 * (Stage 2 would refuse too; it is the backstop for a runtime that lies.)
 * A fault test like apps/fault. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t b;
    int64_t a = cell_channel_create(&b);
    int64_t mem = cell_mem_create(SYS_PAGE_SIZE);
    if (a <= 0 || b <= 0 || mem <= 0) {
        SAY("readonly: setup failed\n");
        cell_exit(1);
    }
    volatile uint64_t* rw = cell_mem_map(mem, NULL);
    if (rw == NULL) {
        SAY("readonly: MEM_MAP failed\n");
        cell_exit(1);
    }
    rw[0] = 42;
    if (cell_msg_send(a, NULL, 0, mem, SYS_RIGHT_READ) != 0) {
        SAY("readonly: sending the capability failed\n");
        cell_exit(1);
    }
    const struct sys_event* e = cell_event_wait();
    int64_t                 rc = (int64_t)e->cap;
    cell_event_done();
    struct sys_mem_info info;
    volatile uint64_t*  ro = cell_mem_map(rc, &info);
    if (ro == NULL || info.rights != SYS_RIGHT_READ || ro[0] != 42) {
        SAY("readonly: the read-only mapping is wrong\n");
        cell_exit(1);
    }
    SAY("readonly: read 42 through the read-only mapping; now writing to it\n");
    ro[0] = 43;
    SAY("readonly: not reached\n");
    cell_exit(1);
}
