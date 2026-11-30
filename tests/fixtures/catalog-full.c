/* tests/resource-start.py writes the registered target's key from its G interface. */
#include "cell/cell.h"
#include "target.h"

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t peer;
    int64_t end = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV, &peer);
    cell_assert(end > 0);
    int64_t status = hcall(SYS_OP_SPAWN_PROG, (uintptr_t)&target, 0, 0, end, SYS_RIGHT_SEND, 0);
    cell_assert(status == SYS_E_FULL);
    cell_assert(cell_msg_send(end, NULL, 0, NULL, 0, 0) == 0);
    static const char ok[] = "catalog: named spawn returned FULL and kept its endpoint\n";
    cell_write(ok, sizeof ok - 1);
}
