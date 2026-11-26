/* tests/readonly: the deliberate write through a READ-only capability. The
 * cell clones a Memory capability with READ alone (CAP_CLONE, docs/mailbox.md
 * 5), maps the clone, reads through it, then writes to it. The cell runtime
 * installed those pages read-only, so the write is a stage-1 permission
 * fault inside the cell: a fault record with FAR in the window region, and
 * the run ends. (Stage 2 would refuse too; it is the backstop for a runtime
 * that lies.) A fault test like tests/fault. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t mem = cell_mem_create(SYS_PAGE_SIZE);
    if (mem <= 0) {
        SAY("readonly: setup failed\n");
        cell_exit(1);
    }
    volatile uint64_t* rw = cell_mem_map(mem, NULL);
    if (rw == NULL) {
        SAY("readonly: MEM_MAP failed\n");
        cell_exit(1);
    }
    rw[0] = 42;
    int64_t rc = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (rc <= 0) {
        SAY("readonly: cloning the capability failed\n");
        cell_exit(1);
    }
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
