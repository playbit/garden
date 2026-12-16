/* tests/neighbour: the cell beside tests/hog. It waits for the hog's knock
 * on the boot Channel, which comes once Bedrock has refused the hog, then
 * creates a Memory object of 1 MiB, maps it and writes it, and answers
 * whether it could: what one cell took must not be what another needed. */
#include "cell/cell.h"

#define SIZE   (1024 * 1024)
#define SAY(s) cell_write(s, sizeof s - 1)

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_cap == 0) {
        SAY("neighbour: no hog beside me\n");
        cell_exit(1);
    }
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE) {
        SAY("neighbour: an event that is no knock\n");
        cell_exit(1);
    }
    cell_event_done();
    int64_t        h = cell_mem_create(SIZE);
    volatile char* p = h > 0 ? cell_mem_map(h, NULL) : NULL;
    int            got = p != NULL;
    if (got) {
        p[0] = 1;
        p[SIZE - 1] = 1;
        SAY("neighbour: 1 MiB made, mapped and written\n");
    } else if (h == SYS_E_FULL) {
        SAY("neighbour: MEM_CREATE refused with SYS_E_FULL\n");
    } else {
        SAY("neighbour: refused\n");
    }
    (void)cell_msg_send((int64_t)boot->boot_cap, got ? "y" : "n", 1, NULL, 0, 0);
    cell_exit(got ? 0 : 1);
}
