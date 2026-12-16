/* tests/entry.py supplies the key of the separately built tests.entry_note.
 * Wrong attachment type after a valid transfer must fault before READY. */
#include "cell/cell.h"
#include "target.h"

static struct sys_cell_spawn start;
static struct sys_attachment ends[2];
static uint8_t               note[40]; /* two empty slices and a writer slot */

static int64_t admit(void) {
    return hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&start, sizeof start, 0, 0, 0, 0);
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t writer;
    int64_t reader = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND, &writer);
    cell_assert(reader > 0);
    start.key = target;
    start.slot = SYS_CELL_ANY;
    cell_assert(admit() == SYS_E_INVALID);
    start.payload = (uintptr_t)note;
    start.bytes = sizeof note;
    start.caps = (uintptr_t)ends;
    ends[0] = (struct sys_attachment){ (uint64_t)reader, SYS_RIGHT_RECV, SYS_CAP_MOVE };
    ends[1] = ends[0];
    start.ncaps = SYS_MSG_CAPS + 1;
    cell_assert(admit() == SYS_E_INVALID);
    start.ncaps = 2;
    cell_assert(admit() == SYS_E_INVALID);
    start.ncaps = 1;
    ends[0].rights = SYS_RIGHT_SEND;
    cell_assert(admit() == SYS_E_RIGHTS);
    ends[0].rights = SYS_RIGHT_RECV;
    ends[0].disposition = SYS_CAP_LEND;
    cell_assert(admit() == SYS_E_INVALID);
    cell_assert(!start.index && !start.incarnation);
    cell_assert(cell_msg_send(writer, NULL, 0, NULL, 0, 0) == 0);

    /* Every refusal left the reader usable. This move of RECV is legal,
     * but the nested field requires SEND. The program must reject it. */
    ends[0].disposition = SYS_CAP_MOVE;
    int64_t child = admit();
    cell_assert(child > 0 && start.incarnation);
    cell_assert(cell_cap_drop(reader) == SYS_E_INVALID);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->endpoint == (uint64_t)child) {
            struct sys_ended ended;
            cell_assert(e->kind == SYS_EVENT_ENDED && e->size == sizeof ended);
            memcpy(&ended, e->payload, sizeof ended);
            cell_assert(ended.code == SYS_EXIT_FAULTED && !ended.flags);
            cell_event_done();
            break;
        }
        cell_event_done();
    }
    cell_assert(cell_msg_send(writer, NULL, 0, NULL, 0, 0) == SYS_E_CLOSED);
    /* A raw port preserves RECV and TRANSFER through both a separate
     * program start and a same-binary fork. No SEND right is required. */
    reader = cell_channel_create(1, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER, SYS_RIGHT_SEND, &writer);
    cell_assert(reader > 0);
    start.key = port;
    start.index = start.incarnation = 0;
    start.bytes = sizeof(uint64_t);
    ends[0] = (struct sys_attachment){ (uint64_t)reader, SYS_RIGHT_SAME, SYS_CAP_MOVE };
    child = admit();
    cell_assert(child > 0 && cell_cap_drop(reader) == SYS_E_INVALID);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->endpoint == (uint64_t)child && e->kind == SYS_EVENT_ENDED) {
            struct sys_ended ended;
            cell_assert(e->size == sizeof ended);
            memcpy(&ended, e->payload, sizeof ended);
            cell_assert(ended.code == 0);
            cell_event_done();
            break;
        }
        cell_event_done();
    }
    cell_assert(cell_msg_send(writer, NULL, 0, NULL, 0, 0) == SYS_E_CLOSED);
    static const char ok[] = "entry: refusal retained, receiver fault released\n";
    cell_write(ok, sizeof ok - 1);
}
