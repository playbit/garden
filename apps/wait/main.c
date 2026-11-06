/* apps/wait: a cell that only waits (docs/m1.md section 3, "WAIT cost", and
 * acceptance 6). It says so and calls WAIT for any endpoint; it holds none,
 * so nothing can ever arrive. Beside apps/hello it shows that a waiting cell
 * is not run (its exit count stays put while hello works); alone, or once
 * hello has exited, that sv reports the deadlock and stops. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

static struct sys_event event;

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    SAY("wait: waiting for a message that cannot come\n");
    int64_t n = cell_wait(0, &event);
    /* Not reached until Channels exist (M1 step 6). */
    SAY("wait: woke up\n");
    cell_exit(n < 0 ? 1 : 0);
}
