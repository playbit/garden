/* Run as first with the same device grants as tests.funded (tests/funded/run.sh).
 * UDP follows the Instance. The other ports each have a boot record. */
#include "cell/cell.h"

void cell_main(const struct sys_boot_info* boot) {
    static const uint32_t ports[] = {
        SYS_BOOT_INSTANCE, SYS_BOOT_AGENT, SYS_BOOT_PEER, SYS_BOOT_VAULT, SYS_BOOT_GPU
    };
    /* Transfer and duplication are independent. Try the move on a different
     * Channel so neither endpoint can be the capability being sent. */
    int64_t reader;
    int64_t writer = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &reader);
    cell_assert(writer > 0 && reader > 0);
    uint32_t next = 0;
    while (next < sizeof ports / sizeof ports[0]) {
        cell_msg_recv((int64_t)boot->boot_cap, 1);
        const struct sys_event* e = cell_event_wait();
        struct sys_boot_message m;
        cell_assert(e->kind == SYS_EVENT_MESSAGE && e->endpoint == boot->boot_cap);
        cell_assert(e->size == sizeof m);
        memcpy(&m, e->payload, sizeof m);
        cell_assert(m.kind != SYS_BOOT_WORDS);
        if (m.kind == ports[next]) {
            uint32_t slot = m.kind == SYS_BOOT_INSTANCE ? 1 : 0;
            cell_assert(e->ncaps == slot + 1);
            int64_t copy = cell_cap_clone((int64_t)e->caps[slot], SYS_RIGHT_SEND | SYS_RIGHT_RECV);
            cell_assert(copy > 0);
            cell_assert(cell_cap_clone(copy, SYS_RIGHT_SEND) == SYS_E_RIGHTS);
            cell_assert(cell_msg_send(writer, NULL, 0, &copy, 1, 0) == SYS_E_RIGHTS);
            cell_assert(cell_cap_drop(copy) == 0);
            next++;
        }
        cell_event_done();
    }
    cell_assert(cell_cap_drop(writer) == 0 && cell_cap_drop(reader) == 0);
    static const char ok[] = "bootports: five duplex clones without delegation\n";
    cell_write(ok, sizeof ok - 1);
}
