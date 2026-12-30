/* Init, except that its first grant to the display's owner waits until that
 * owner has ended. See tests/start/check.py and quitter.c. */
#include "cell/cell.h"

static bool ended(void) {
    for (uint32_t k = 0; k < SYS_CQ_ENTRIES; k++) {
        const struct sys_event* e = cell_event_peek(k);
        if (!e)
            return false;
        if (e->kind == SYS_EVENT_ENDED)
            return true;
    }
    return false;
}

static int64_t send(
    int64_t                      endpoint,
    const void*                  payload,
    uint64_t                     size,
    const struct sys_attachment* handles,
    uint64_t                     count,
    uint32_t                     flags) {
    static bool waited;
    uint32_t    kind = 0;
    if (size == sizeof(struct sys_boot_message))
        memcpy(&kind, payload, sizeof kind);
    if (kind == SYS_BOOT_DISPLAY && !waited) {
        waited = true;
        uint64_t until = cell_ticks() + 10 * cell_ticks_per_second();
        while (!ended())
            cell_assert(cell_ticks() < until);
    }
    return cell_msg_send_attached(endpoint, payload, size, handles, count, flags);
}

#define cell_msg_send_attached send
#include "apps/init.c"
