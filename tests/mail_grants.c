/* Peer for tests.mail_grants.main. Each grant has traffic waiting before the
 * move, including a Memory and three attachments whose retirement is observable. */
#include "cell/cell.h"

static int64_t mailbox(int64_t* gift) {
    uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER;
    int64_t  port = cell_channel_create(4, rights, rights, gift);
    cell_assert(port > 0 && *gift > 0);
    return port;
}

static const struct sys_event* message(int64_t h) {
    cell_msg_recv(h, 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)h)
            return e;
        cell_event_done();
    }
}

/* Give three aliases to a reader that has already pulled and a separate
 * mailbox for a full prefetch. The peer signals after testing both. */
static void duplicate(int64_t control, int64_t signal) {
    const uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER;
    int64_t        first;
    int64_t        port = cell_channel_create(
        SYS_CHANNEL_DEPTH, rights, rights | SYS_RIGHT_DUPLICATE, &first);
    cell_assert(port > 0 && first > 0);
    int64_t grants[4];
    for (uint32_t i = 0; i < 3; i++) {
        grants[i] = hcall(SYS_OP_CAP_CLONE, (uint64_t)first, rights, 0, 0, 0, 0);
        cell_assert(grants[i] > 0);
    }
    int64_t independent = mailbox(&grants[3]);
    int64_t pair[] = { hcall(SYS_OP_CAP_CLONE, (uint64_t)first, rights, 0, 0, 0, 0), first };
    cell_assert(pair[0] > 0);
    static const struct sys_cap_slot stream[6] = { [1] = { .tag = 1 }, [5] = { .tag = 1 } };
    cell_assert(cell_msg_send(control, stream, sizeof stream, pair, 2, 0) >= 0);
    static const uint8_t    bytes[] = { 73, 74 };
    static const int64_t    ready = 42;
    const struct sys_event* e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == 'E');
    cell_event_done();
    static uint8_t packet[SYS_MSG_MAX];
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        memset(packet, (int)(i + 1), sizeof packet);
        cell_assert(cell_msg_send(port, packet, sizeof packet, NULL, 0, 0) == 0);
    }
    cell_assert(cell_msg_send(signal, &ready, sizeof ready, NULL, 0, 0) >= 0);
    e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == 'F');
    cell_event_done();
    /* The peer has prefetched once and has yet to read either handle. Every
     * slot must be free for this second batch. A pending send returns its seq. */
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        uint8_t later = (uint8_t)(32 + i);
        cell_assert(cell_msg_send(port, &later, 1, NULL, 0, 0) == 0);
    }
    cell_assert(cell_msg_send(signal, &ready, sizeof ready, NULL, 0, 0) >= 0);
    e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == 'P');
    cell_event_done();
    static const struct sys_cap_slot slots[6] = {
        [0] = { .tag = 1 }, [1] = { .tag = 1 }, [2] = { .tag = 1 }, [5] = { .tag = 1 }
    };
    cell_assert(cell_msg_send(control, slots, sizeof slots, grants, 4, 0) >= 0);
    e = message(port);
    cell_assert(e->size == 1 && e->payload[0] == 'W');
    cell_event_done();
    e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == 'Q');
    cell_event_done();
    cell_assert(cell_msg_send(port, bytes, 1, NULL, 0, 0) == 0);
    cell_assert(cell_msg_send(independent, bytes + 1, 1, NULL, 0, 0) == 0);
}

/* The first handle has a receive outstanding by the time the peer asks
 * for the second. Wait for its next request before sending the data. */
static int64_t blocked_alias(int64_t control, uint8_t request) {
    const uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER;
    int64_t        first;
    int64_t        port = cell_channel_create(
        SYS_CHANNEL_DEPTH, rights, rights | SYS_RIGHT_DUPLICATE, &first);
    cell_assert(port > 0 && first > 0);
    int64_t alias = hcall(SYS_OP_CAP_CLONE, (uint64_t)first, rights, 0, 0, 0, 0);
    cell_assert(alias > 0);
    static const struct sys_cap_slot slots[6] = { [5] = { .tag = 1 } };
    cell_assert(cell_msg_send(control, slots, sizeof slots, &first, 1, 0) >= 0);
    const struct sys_event* e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == 'B');
    cell_event_done();
    cell_assert(cell_msg_send(control, slots, sizeof slots, &alias, 1, 0) >= 0);
    e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == request);
    cell_event_done();
    return port;
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t                 control = (int64_t)boot->boot_cap;
    const struct sys_event* e = message(control);
    cell_assert(e->ncaps == 1 && e->size == 1 && e->payload[0] == 'A');
    int64_t signal = (int64_t)e->caps[0];
    cell_event_done();
    int64_t ports[6], gifts[6], probes[3];
    for (uint32_t i = 0; i < 6; i++)
        ports[i] = mailbox(&gifts[i]);
    static const uint8_t bytes[] = { 11, 12, 21, 31, 41, 51, 42, 61 };
    cell_assert(cell_msg_send(ports[0], bytes, 1, NULL, 0, 0) == 0);
    cell_assert(cell_msg_send(ports[0], bytes + 1, 1, NULL, 0, 0) == 0);
    int64_t mem = cell_mem_create(SYS_PAGE_SIZE);
    cell_assert(mem > 0 && cell_msg_send(ports[1], bytes + 2, 1, &mem, 1, 0) == 0);
    /* The queued message holds a reader with two values of its own. A second chain is dropped
     * unopened. */
    int64_t inner[3], probe, unused;
    int64_t leaf = mailbox(&probe);
    probes[0] = mailbox(&inner[0]);
    /* The second duplex grant will be imported as only a writer. Its
     * reverse traffic and the attachment on it must be retired. */
    int64_t writer = mailbox(&inner[1]);
    int64_t reverse = mailbox(&unused);
    cell_assert(cell_msg_send(writer, bytes, 1, &unused, 1, 0) == 0);
    static const int64_t values[] = { 17, 23 };
    for (uint32_t i = 0; i < 2; i++)
        cell_assert(cell_msg_send(probes[0], &values[i], sizeof values[i], NULL, 0, 0) == 0);
    /* The last reader field has no RECV right. Forwarding a clone must keep it closed. */
    int64_t refused = cell_channel_create(
        1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &inner[2]);
    cell_assert(refused > 0);
    static const int64_t slots[3] = { 0 };
    cell_assert(cell_msg_send(ports[2], slots, sizeof slots, inner, 3, 0) == 0);
    for (uint32_t i = 1; i < 3; i++) {
        int64_t attached;
        probes[i] = mailbox(&attached);
        if (i == 1)
            cell_assert(cell_msg_send(probes[i], bytes, 1, &probe, 1, 0) == 0);
        cell_assert(cell_msg_send(ports[2 + i], bytes + 3 + i, 1, &attached, 1, 0) == 0);
    }
    cell_assert(cell_msg_send(ports[4], bytes + 6, 1, NULL, 0, 0) == 0);
    cell_assert(cell_msg_send(ports[5], bytes + 7, 1, NULL, 0, 0) == 0);
    static const struct sys_cap_slot payload[] = {
        { .tag = 1 }, { .tag = 1 }, { .tag = 1 }, { .tag = 1 }, { .tag = 1 }, { .tag = 1 }
    };
    /* The byte stream is receive-only. Dropping its writer view must keep it live. */
    struct sys_attachment grants[6];
    for (uint32_t i = 0; i < 6; i++)
        grants[i] = (struct sys_attachment){ (uint64_t)gifts[i], SYS_RIGHT_SAME, SYS_CAP_MOVE };
    grants[5].rights = SYS_RIGHT_RECV;
    cell_assert(cell_msg_send_attached(control, payload, sizeof payload, grants, 6, 0) >= 0);
    static const int64_t ready = 42;
    cell_assert(cell_msg_send(signal, &ready, sizeof ready, NULL, 0, 0) >= 0);
    /* The grant has arrived and its first Memory message has been read.
     * Queue fresh data for the packet poll before waking its receiver. */
    e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == 'D');
    cell_event_done();
    static const uint8_t fresh = 22;
    cell_assert(cell_msg_send(ports[1], &fresh, 1, NULL, 0, 0) == 0);
    cell_assert(cell_msg_send(signal, &ready, sizeof ready, NULL, 0, 0) >= 0);
    e = message(control);
    cell_assert(e->size == sizeof payload && e->ncaps == 1);
    int64_t returned = (int64_t)e->caps[0];
    cell_event_done();
    e = message(control); /* the move and its local cleanup have both finished */
    cell_assert(e->size == 1 && e->ncaps == 0 && e->payload[0] == 'Z');
    cell_event_done();
    /* The still-queued attachment survives the second move. */
    e = message(returned);
    cell_assert(e->ncaps == 1 && e->size == 1 && e->payload[0] == 51);
    cell_assert(cell_cap_drop((int64_t)e->caps[0]) == 0);
    cell_event_done();
    e = message(returned);
    cell_assert(e->ncaps == 0 && e->size == 1 && e->payload[0] == 42);
    cell_event_done();
    for (uint32_t i = 0; i < 3; i++)
        cell_assert(cell_msg_send(probes[i], bytes, 1, NULL, 0, 0) == SYS_E_CLOSED);
    cell_assert(cell_msg_send(ports[5], bytes, 1, NULL, 0, 0) == SYS_E_CLOSED);
    cell_assert(cell_msg_send(leaf, bytes, 1, NULL, 0, 0) == SYS_E_CLOSED);
    cell_assert(cell_msg_send(reverse, bytes, 1, NULL, 0, 0) == SYS_E_CLOSED);
    cell_assert(cell_cap_drop(refused) == 0);
    duplicate(control, signal);
    int64_t              inherited = blocked_alias(control, 'R');
    static const uint8_t late = 75;
    mem = cell_mem_create(SYS_PAGE_SIZE);
    cell_assert(mem > 0 && cell_msg_send(inherited, &late, 1, &mem, 1, 0) == 0);
    cell_assert(cell_msg_send(signal, &ready, sizeof ready, NULL, 0, 0) >= 0);
    int64_t shared = blocked_alias(control, 'N');
    for (uint8_t i = 0; i < SYS_CQ_ENTRIES + 1; i++)
        cell_assert(cell_msg_send(shared, &i, 1, NULL, 0, 0) >= 0);
    e = message(control);
    cell_assert(e->size == 1 && e->payload[0] == 'Z');
    cell_event_done();
    static const char ok[] =
        "mail_grants peer: moved mailbox works, discarded attachments closed\n";
    cell_write(ok, sizeof ok - 1);
}
