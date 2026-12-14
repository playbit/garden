/* Test-only adapter for first=2. Give the two untagged grants optional
 * fields in tests.funded.Boot. Keep the real handles, rights and order. */
#include "cell/cell.h"

const struct sys_event* __real_cell_event_next(void);

const struct sys_event* __wrap_cell_event_next(void) {
    const struct sys_event* e = __real_cell_event_next();
    if (!e || e->kind != SYS_EVENT_MESSAGE || e->size != sizeof(struct sys_boot_message)
        || e->ncaps != 1)
        return e;
    struct sys_boot_message m;
    memcpy(&m, e->payload, sizeof m);
    if (m.kind == SYS_BOOT_INSTANCE)
        m.send.tag = 1;
    else if (m.kind == SYS_BOOT_WORDS)
        m.recv.tag = 1;
    else
        return e;
    static struct sys_event tagged;
    tagged = *e;
    memcpy(tagged.payload, &m, sizeof m);
    return &tagged;
}
