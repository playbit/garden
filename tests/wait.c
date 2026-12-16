/* tests/wait: a cell that only waits (docs/m1.md section 3, "WAIT cost", and
 * acceptance 6). It says so and WAITs for an event; it holds no endpoint,
 * so none can come unless another cell has the other end of its boot
 * Channel. Beside tests/hello it shows that a waiting cell is not run (its
 * exit count stays put while hello works); alone, or once hello has exited,
 * that Bedrock reports the deadlock and stops. Beside tests/channel, the knock on
 * the boot Channel wakes it. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_rights & SYS_RIGHT_RECV)
        cell_msg_recv((int64_t)boot->boot_cap, 1);
    SAY("wait: waiting for an event that cannot come\n");
    int64_t n = cell_wait();
    /* A pull also reports the silent peer's exit. Only a knock wakes this test. */
    const struct sys_event* e = cell_event_next();
    if (e && e->kind == SYS_EVENT_CLOSED && e->endpoint == boot->boot_cap) {
        cell_event_done();
        n = cell_wait();
    }
    SAY("wait: woke up\n");
    cell_exit(n > 0 ? 0 : 1);
}
