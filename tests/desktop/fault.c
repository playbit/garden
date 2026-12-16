/* Link only the acceptance compositor with the event wrappers. Its
 * production program and driver queues run until the test presses F12. */
#include "cell/cell.h"

const struct sys_event* __real_cell_event_next(void);
const struct sys_event* __real_cell_event_peek(uint32_t k);

/* Mailbox import can collect a standing DISPLAY with peek before the
 * first receive. Send the two bad replies once on either delivery path. */
static void probe(const struct sys_event* e) {
    static int probed;
    if (!probed && e && e->kind == SYS_EVENT_MESSAGE && e->size == sizeof(struct sys_boot_message))
    {
        struct sys_boot_message m;
        memcpy(&m, e->payload, sizeof m);
        /* Direct Home receives DISPLAY on a receive-only control end.
         * Only the standalone owner replies on the same endpoint. */
        if (m.kind == 0 && m.display.tag && m.input.tag)
            probed = 1;
        else if (m.kind == SYS_BOOT_DISPLAY) {
            probed = 1;
            int64_t marker = cell_mem_create(123 * SYS_PAGE_SIZE);
            int64_t inbox = (int64_t)e->endpoint;
            if (marker < 0 || cell_msg_send(inbox, &m, sizeof m, NULL, 0, 0) < 0
                || cell_msg_send(inbox, "?", 1, &marker, 1, 0) < 0)
                cell_exit(1);
            static const char sent[] = "test: malformed compositor replies sent\n";
            cell_write(sent, sizeof sent - 1);
        }
    }
}

const struct sys_event* __wrap_cell_event_peek(uint32_t k) {
    const struct sys_event* e = __real_cell_event_peek(k);
    probe(e);
    return e;
}

const struct sys_event* __wrap_cell_event_next(void) {
    const struct sys_event* e = __real_cell_event_next();
    probe(e);
    if (e && e->kind == SYS_EVENT_INPUT && e->size == sizeof(struct sys_input)) {
        struct sys_input input;
        memcpy(&input, e->payload, sizeof input);
        if (input.kind == SYS_INPUT_KEY && input.code == 88 && input.value == 1) {
            __builtin_trap();
        }
    }
    return e;
}
