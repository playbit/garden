/* A role's cell that holds its grants and exits 0 after the last message init
 * has for it, so that a boot whose other roles ended early ends too. A
 * filesystem has no such message. See tests/start/check.py. */
#include "cell/cell.h"
#include "cell/quic.h"

static const char QUITTER[] = "/garden/quitter";

/* Init's messages to the vault, struct vault_grant. */
#define VAULT_GRANT_SIZE 296
#define VAULT_GRANT_END  4

/* Home got the Channel of a cell that had already ended. */
static void closed(const struct sys_event* e) {
    uint64_t word = 0;
    cell_assert(
        e->ncaps && cell_msg_send((int64_t)e->caps[0], &word, 8, NULL, 0, 0) == SYS_E_CLOSED);
}

void cell_main(const struct sys_boot_info* boot) {
    bool    home = false, direct = false, display = false, agent = false, last = false;
    int64_t clients = 0;
    int     messages = 0, named = 0, granted = 0;
    cell_msg_recv((int64_t)boot->boot_cap, SYS_CQ_ENTRIES);
    while (!last) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != boot->boot_cap) {
            cell_event_done();
            continue;
        }
        struct sys_boot_message m = { 0 };
        if (e->size == sizeof(struct quic_grants)) {
            last = true;
        } else if (e->size == VAULT_GRANT_SIZE) {
            int64_t kind;
            memcpy(&kind, e->payload, sizeof kind);
            last = kind == VAULT_GRANT_END;
        } else if (e->size == sizeof m) {
            memcpy(&m, e->payload, sizeof m);
            home |= ++messages == 1 && m.kind == SYS_BOOT_CLIENT;
            switch (m.kind) {
                case 0:                home = direct = true; break; /* struct init_home_control */
                case SYS_BOOT_DISPLAY: display = true; break;
                case SYS_BOOT_PEER:    last = true; break; /* source */
                case SYS_BOOT_GPU:     clients = m.code; break;
                case SYS_BOOT_GONE:    last = --clients == 0; break;
                case SYS_BOOT_AGENT:
                    agent = true;
                    last = e->ncaps != 0;
                    break;
                case SYS_BOOT_CLIENT:
                    last = agent; /* the gateway's Home */
                    clients += display && !home;
                    /* Home's first are its display, when it is not Home itself, and the gateway. */
                    if (home && (m.flags || ++named > (direct ? 1 : 2))) {
                        cell_assert(
                            m.flags || (direct && !memcmp(m.path, QUITTER, sizeof QUITTER - 1)));
                        closed(e);
                        last = ++granted == (direct ? 3 : 1);
                    }
                    break;
            }
        }
        cell_event_done();
    }
    if (granted == 3)
        cell_write("standin: Home's account, vault and llm Channels are closed\n", 59);
    else if (granted)
        cell_write("standin: Home got the vault's Channel and no account\n", 53);
    cell_exit(0);
}
