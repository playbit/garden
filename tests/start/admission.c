/* Init starts this one-writer program with a chosen heap and store. */
#include "cell/cell.h"

__asm__(".globl cell_binary_flags\n.set cell_binary_flags, 1\n");
static const struct sys_program target __attribute__((used, section(".garden.program"))) = {
    .magic = SYS_PROGRAM_MAGIC,
    .direction = SYS_RIGHT_SEND,
    .key = { { 1 }, { 2 } },
    .named = 1,
    .word = "fred"
};

static void ended(int64_t child) {
    cell_assert(child > 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)child) {
            struct sys_ended end;
            memcpy(&end, e->payload, sizeof end);
            cell_event_done();
            cell_assert(!end.code && end.flags == SYS_ENDED_READY);
            cell_assert(hcall(SYS_OP_CELL_TAKE, child, 0, 0, 0, 0, 0) == -SYS_EXIT_FAULTED);
            cell_assert(!cell_cap_drop(child));
            return;
        }
        cell_event_done();
    }
}

static void queued_store(int64_t store) {
    int64_t receiver;
    int64_t sender = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &receiver);
    cell_assert(sender > 0);
    cell_assert(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, receiver, 0, 0, 0, 0, 0) == 0);
    cell_assert(cell_msg_send(sender, NULL, 0, &store, 1, 0) == 0);
    ended(cell_fork(1, NULL, 0, NULL, 0));
    cell_assert(cell_cap_drop(receiver) == 0);
    cell_assert(cell_fork(1, NULL, 0, NULL, 0) == SYS_E_INVALID);
    static const char ok[] = "start: queued NEW store admitted until last close\n";
    cell_write(ok, sizeof ok - 1);
}

static void named(int64_t expected) {
    for (int program = 0; program < 2; program++) {
        int64_t peer;
        int64_t end = cell_channel_create(
            1, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, SYS_RIGHT_RECV, &peer);
        cell_assert(end > 0);
        struct sys_attachment cap = { .handle = (uint64_t)end, .rights = SYS_RIGHT_SAME };
        int64_t child = program ? cell_spawn(&target.key, NULL, NULL, 0, end, SYS_RIGHT_SEND)
                                : cell_fork_attached(1, NULL, 0, &cap, 1, target.word);
        if (expected == 0) {
            ended(child);
        } else {
            cell_assert(child == expected && cell_cap_drop(end) == 0);
        }
        cell_assert(cell_cap_drop(peer) == 0);
        if (expected == SYS_E_INVALID)
            break; /* Only a same-binary child inherits this heap. */
    }
}

/* The child leaves its WRITE grant in a message. Only discarding the
 * unread message admits another writer of the same named table. */
static void queued_writer(void) {
    int64_t peer;
    int64_t end = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, SYS_RIGHT_RECV, &peer);
    cell_assert(end > 0);
    cell_assert(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, peer, 0, 0, 0, 0, 0) == 0);
    struct sys_attachment cap = { .handle = (uint64_t)end, .rights = SYS_RIGHT_SAME };
    ended(cell_fork_attached(2, NULL, 0, &cap, 1, target.word));
    cell_assert(cell_fork_attached(1, NULL, 0, NULL, 0, target.word) == SYS_E_BUSY);
    cell_assert(!cell_cap_drop(peer));
    ended(cell_fork_attached(1, NULL, 0, NULL, 0, target.word));
    static const char ok[] = "start: queued writer excluded replacement until discard\n";
    cell_write(ok, sizeof ok - 1);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 2) {
        const struct sys_event* e = cell_event_wait();
        cell_assert(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 1);
        int64_t sender = (int64_t)e->caps[0], store = (int64_t)boot->store;
        cell_event_done();
        cell_assert(!cell_msg_send(sender, NULL, 0, &store, 1, 0));
        return;
    }
    if (boot->entry || (cell_event_next() && !cell_event_next()->endpoint))
        return;
    if (!boot->boot_cap) {
        queued_store((int64_t)boot->store);
        return;
    }
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == boot->boot_cap) {
            if (e->size) {
                int64_t expected;
                cell_assert(e->size == sizeof expected);
                memcpy(&expected, e->payload, sizeof expected);
                cell_event_done();
                named(expected);
                if (!expected)
                    queued_writer();
            } else {
                cell_event_done(); /* release the direct writer */
            }
            return;
        }
        cell_event_done();
    }
}
