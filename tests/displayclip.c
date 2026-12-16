/* The standalone display receives its clipboard session on its own boot endpoint.
 * Run with compositor=0 clipboard=1 and tests/displayclip.bin, apps/clipboard.g.bin. */
#include "cell/cell.h"

static void private_handle(int64_t handle, uint32_t rights, int64_t loopback) {
    uint8_t marker = 0;
    cell_assert(cell_cap_clone(handle, rights) == SYS_E_RIGHTS);
    cell_assert(cell_msg_send(loopback, &marker, sizeof marker, &handle, 1, 0) == SYS_E_RIGHTS);
}

static void request_clipboard(int64_t control) {
    const uint32_t request = SYS_BOOT_CLIENT_CLIPBOARD;
    cell_assert(cell_msg_send(control, &request, sizeof request, NULL, 0, 0) >= 0);
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t peer;
    int64_t loopback = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &peer);
    cell_assert(loopback > 0 && peer > 0);
    cell_assert(boot->boot_cap != 0);
    const int64_t control = (int64_t)boot->boot_cap;
    private_handle(control, SYS_RIGHT_RECV, loopback);

    int64_t inbox = 0;
    cell_msg_recv(control, 1);
    bool wait_for_client = false;
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE) {
            cell_event_done();
            continue;
        }
        cell_assert(e->size == sizeof(struct sys_boot_message));
        struct sys_boot_message m;
        memcpy(&m, e->payload, sizeof m);
        if (m.kind == SYS_BOOT_DISPLAY) {
            cell_assert(e->endpoint == (uint64_t)control && (m.flags & SYS_BOOT_DISPLAY_CLIPBOARD));
            /* The admission test starts a scene client after filling all 14 ports. */
            wait_for_client = (m.flags & SYS_BOOT_DISPLAY_STAY) != 0;
            if (!wait_for_client)
                request_clipboard(control);
        } else if (m.kind == SYS_BOOT_CLIENT && m.flags == 0 && wait_for_client) {
            cell_assert(e->endpoint == (uint64_t)control);
            request_clipboard(control);
        } else if (m.kind == SYS_BOOT_CLIENT && m.flags == SYS_BOOT_CLIENT_CLIPBOARD) {
            if (wait_for_client) {
                cell_assert(e->endpoint == (uint64_t)control && !e->ncaps);
                cell_assert(m.code == SYS_E_FULL && !m.clipboard_grant.tag);
                cell_event_done();
                static const char refused[] = "displayclip: full session refused without handles\n";
                cell_write(refused, sizeof refused - 1);
                cell_exit(0);
            }
            if (e->endpoint == (uint64_t)control) {
                cell_assert(!inbox && e->ncaps == 1 && m.clipboard_grant.tag == 1);
                inbox = (int64_t)e->caps[0];
                private_handle(inbox, SYS_RIGHT_RECV, loopback);
            } else {
                cell_assert(inbox > 0 && e->endpoint == (uint64_t)inbox && e->ncaps == 2);
                cell_assert(m.gpu_send.tag == 1 && m.gpu_recv.tag == 1);
                private_handle((int64_t)e->caps[0], SYS_RIGHT_SEND, loopback);
                private_handle((int64_t)e->caps[1], SYS_RIGHT_RECV, loopback);
                cell_event_done();
                break;
            }
        }
        cell_event_done();
        cell_msg_recv(inbox ? inbox : control, 1);
    }
    static const char passed[] =
        "displayclip: boot, grant inbox and both clipboard directions belong to this incarnation\n";
    cell_write(passed, sizeof passed - 1);
    cell_exit(0);
}
