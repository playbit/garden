/* Garden image acceptance for handle delivery, loan teardown and slot reuse. */
#include "cell/cell.h"

#define REQUIRE(x)                                                                    \
    do {                                                                              \
        if (!(x)) {                                                                   \
            cell_write("loan: FAILED " #x "\n", sizeof("loan: FAILED " #x "\n") - 1); \
            cell_exit(1);                                                             \
        }                                                                             \
    } while (0)

static int64_t take(uint64_t endpoint) {
    const struct sys_event* e = cell_event_wait();
    REQUIRE(e->kind == SYS_EVENT_MESSAGE && e->endpoint == endpoint && e->ncaps == 1);
    int64_t h = (int64_t)e->caps[0];
    cell_event_done();
    return h;
}

static void returned(int64_t original) {
    const struct sys_event* e = cell_event_wait();
    REQUIRE(e->kind == SYS_EVENT_RETURNED && e->endpoint == (uint64_t)original && e->ncaps == 0);
    cell_event_done();
}

static int64_t attach(int64_t tx, int64_t h, uint32_t rights, uint32_t how) {
    struct sys_attachment cap = { (uint64_t)h, rights, how };
    return cell_msg_send_attached(tx, NULL, 0, &cap, 1, 0);
}

static void local(void) {
    int64_t             rx;
    int64_t             tx = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &rx);
    int64_t             m = cell_mem_create(SYS_BLOCK_SIZE);
    struct sys_mem_info info;
    volatile uint32_t*  before = cell_mem_map(m, &info);
    REQUIRE(tx > 0 && rx > 0 && before != NULL);
    *before = 41;
    int64_t ro = cell_cap_clone(m, SYS_RIGHT_READ);
    REQUIRE(ro > 0 && cell_cap_clone(ro, SYS_RIGHT_READ) == SYS_E_RIGHTS);
    struct sys_attachment both[] = {
        { (uint64_t)m, SYS_RIGHT_SAME, SYS_CAP_LEND },
        { (uint64_t)ro, SYS_RIGHT_SAME, SYS_CAP_MOVE }
    };
    REQUIRE(cell_msg_send_attached(tx, NULL, 0, both, 2, 0) == SYS_E_RIGHTS);
    REQUIRE(cell_fork_attached(1, NULL, 0, both, 2, NULL) == SYS_E_RIGHTS);
    REQUIRE(cell_mem_map(m, &info) == before && *before == 41);
    cell_msg_recv(rx, 1);
    REQUIRE(attach(tx, m, SYS_RIGHT_SAME, SYS_CAP_LEND) == 0);
    REQUIRE(cell_cap_clone(m, SYS_RIGHT_READ) == SYS_E_INVALID);
    int64_t            h = take((uint64_t)rx);
    volatile uint32_t* during = cell_mem_map(h, &info);
    REQUIRE(during != NULL && during != before && *during == 41);
    REQUIRE(attach(tx, h, SYS_RIGHT_SAME, SYS_CAP_MOVE) == SYS_E_RIGHTS);
    REQUIRE(attach(tx, h, SYS_RIGHT_SAME, SYS_CAP_LEND) == SYS_E_RIGHTS);
    REQUIRE(cell_cap_clone(h, SYS_RIGHT_READ) == SYS_E_RIGHTS);
    *during = 42;
    REQUIRE(cell_cap_drop(h) == 0);
    returned(m);
    volatile uint32_t* after = cell_mem_map(m, &info);
    REQUIRE(after != NULL && after != before && *after == 42);
    REQUIRE(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)rx, 0, 0, 0, 0, 0) == 0);
    REQUIRE(attach(tx, m, SYS_RIGHT_READ, SYS_CAP_LEND) == 0);
    REQUIRE(cell_cap_drop(rx) == 0);
    returned(m);
    REQUIRE(cell_cap_drop(tx) == 0 && cell_cap_drop(ro) == 0);
    tx = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &rx);
    REQUIRE(tx > 0 && rx > 0);
    cell_msg_recv(rx, 1);
    REQUIRE(attach(tx, m, SYS_RIGHT_READ, SYS_CAP_MOVE) == 0);
    h = take((uint64_t)rx);
    REQUIRE(cell_cap_drop(m) == SYS_E_INVALID && cell_mem_map(h, &info) != NULL);
    REQUIRE(
        info.rights == SYS_RIGHT_READ
        && attach(tx, h, SYS_RIGHT_SAME, SYS_CAP_MOVE) == SYS_E_RIGHTS);
    REQUIRE(cell_cap_drop(h) == 0);
    m = cell_mem_create(SYS_PAGE_SIZE);
    cell_msg_recv(rx, 1);
    REQUIRE(attach(tx, m, SYS_RIGHT_SAME, SYS_CAP_LEND) == 0);
    h = take((uint64_t)rx);
    REQUIRE(cell_cap_drop(m) == 0);
    int64_t replacement = cell_mem_create(SYS_PAGE_SIZE);
    REQUIRE(replacement > 0 && replacement != m);
    REQUIRE(SYS_HANDLE_INDEX((uint64_t)replacement) == SYS_HANDLE_INDEX((uint64_t)m));
    REQUIRE(cell_cap_drop(h) == 0);
    REQUIRE(cell_mem_map(m, &info) == NULL && cell_mem_map(replacement, &info) != NULL);
    REQUIRE(cell_event_peek(0) == NULL);
    REQUIRE(cell_cap_drop(replacement) == 0 && cell_cap_drop(tx) == 0 && cell_cap_drop(rx) == 0);
}

/* Activation and its notification are one CQ operation. Between the close
 * and a free CQ slot the lender can still abandon its reserved slot. */
static void full_cq(int abandon) {
    int64_t rx;
    int64_t tx = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &rx);
    int64_t mem = cell_mem_create(SYS_PAGE_SIZE);
    REQUIRE(tx > 0 && rx > 0 && mem > 0);
    cell_msg_recv(rx, 1);
    REQUIRE(attach(tx, mem, SYS_RIGHT_SAME, SYS_CAP_LEND) == 0);
    int64_t loan = take((uint64_t)rx);
    cell_msg_recv(rx, SYS_CQ_ENTRIES);
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        REQUIRE(cell_msg_send(tx, NULL, 0, NULL, 0, 0) == 0);
    }
    REQUIRE(cell_event_peek(SYS_CQ_ENTRIES - 1) != NULL);
    REQUIRE(cell_cap_drop(loan) == 0);
    REQUIRE(cell_cap_clone(mem, SYS_RIGHT_READ) == SYS_E_INVALID);
    if (abandon) {
        REQUIRE(cell_cap_drop(mem) == 0);
    }
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        REQUIRE(cell_event_next()->kind == SYS_EVENT_MESSAGE);
        cell_event_done();
    }
    REQUIRE(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0);
    if (abandon) {
        REQUIRE(cell_event_next() == NULL);
    } else {
        returned(mem);
        REQUIRE(cell_cap_drop(mem) == 0);
    }
    REQUIRE(cell_cap_drop(tx) == 0 && cell_cap_drop(rx) == 0);
}

/* Keep a live receiver claim while two queues hold each other's receivers.
 * Abandonment lets the normal cell-exit collection break the cycle. */
static void abandoned_cycle(void) {
    int64_t rx0, rx1;
    int64_t tx0 = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER, &rx0);
    int64_t tx1 = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER, &rx1);
    REQUIRE(tx0 > 0 && tx1 > 0);
    REQUIRE(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)rx1, 0, 0, 0, 0, 0) == 0);
    REQUIRE(attach(tx1, rx0, SYS_RIGHT_RECV, SYS_CAP_LEND) == 0);
    REQUIRE(attach(tx0, rx1, SYS_RIGHT_RECV, SYS_CAP_MOVE) == 0);
    REQUIRE(cell_cap_drop(rx0) == 0);
    int64_t kid = cell_fork(4, NULL, 0, NULL, 0);
    REQUIRE(kid > 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        REQUIRE(e->endpoint == (uint64_t)kid);
        int ended = e->kind == SYS_EVENT_ENDED;
        REQUIRE(ended || e->kind == SYS_EVENT_READY);
        cell_event_done();
        if (ended)
            break;
    }
    REQUIRE(cell_msg_send(tx0, NULL, 0, NULL, 0, 0) == SYS_E_CLOSED);
    REQUIRE(cell_msg_send(tx1, NULL, 0, NULL, 0, 0) == SYS_E_CLOSED);
    REQUIRE(cell_cap_drop(kid) == 0 && cell_cap_drop(tx0) == 0 && cell_cap_drop(tx1) == 0);
}

static void child(uint64_t entry) {
    int64_t             h = take(0);
    struct sys_mem_info info;
    if (entry == 1) {
        REQUIRE(cell_mem_map(h, &info) != NULL);
        cell_exit(0); /* teardown returns h */
    }
    int64_t m = cell_mem_create(SYS_PAGE_SIZE);
    REQUIRE(attach(h, m, SYS_RIGHT_READ, SYS_CAP_LEND) == 0);
    if (entry == 3) {
        returned(m);
        REQUIRE(cell_mem_map(m, &info) != NULL);
    }
    cell_exit(0);
}

static void borrower_death(void) {
    int64_t               m = cell_mem_create(SYS_PAGE_SIZE);
    struct sys_attachment cap = { (uint64_t)m, SYS_RIGHT_READ, SYS_CAP_LEND };
    int64_t               kid = cell_fork_attached(1, NULL, 0, &cap, 1, NULL);
    REQUIRE(kid > 0);
    int ended = 0, back = 0;
    while (!ended || !back) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_RETURNED) {
            REQUIRE(!back && e->endpoint == (uint64_t)m);
            back = 1;
        } else {
            REQUIRE(e->endpoint == (uint64_t)kid);
            if (e->kind == SYS_EVENT_ENDED) {
                struct sys_ended end;
                memcpy(&end, e->payload, sizeof end);
                REQUIRE(end.code == 0);
                ended = 1;
            } else {
                REQUIRE(e->kind == SYS_EVENT_READY);
            }
        }
        cell_event_done();
    }
    REQUIRE(cell_cap_drop(kid) == 0 && cell_cap_drop(m) == 0);
}

/* Keep the first lender's borrowed handle across a reuse of its cell slot.
 * Both incarnations allocate the same Memory slot. Closing the old handle
 * cannot return the second loan. */
static int64_t lender(int entry, int64_t* borrowed) {
    int64_t tx;
    int64_t rx = cell_channel_create(1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &tx);
    REQUIRE(rx > 0 && tx > 0);
    cell_msg_recv(rx, 1);
    int64_t kid = cell_fork((uint64_t)entry, NULL, 0, &tx, 1);
    REQUIRE(kid > 0);
    int ended = 0;
    while (*borrowed == 0 || (entry == 2 && !ended)) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE) {
            REQUIRE(e->endpoint == (uint64_t)rx && e->ncaps == 1);
            *borrowed = (int64_t)e->caps[0];
        } else if (e->kind == SYS_EVENT_ENDED) {
            REQUIRE(entry == 2 && e->endpoint == (uint64_t)kid);
            ended = 1;
        } else {
            REQUIRE(e->kind == SYS_EVENT_READY && e->endpoint == (uint64_t)kid);
        }
        cell_event_done();
    }
    REQUIRE(cell_cap_drop(rx) == 0);
    return kid;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 4)
        cell_exit(0);
    if (boot->entry != 0) {
        child(boot->entry);
    }
    local();
    abandoned_cycle();
    full_cq(0);
    full_cq(1);
    borrower_death();
    int64_t first = 0, second = 0;
    int64_t old = lender(2, &first);
    REQUIRE(cell_cap_drop(old) == 0);
    int64_t live = lender(3, &second);
    REQUIRE(cell_cap_drop(first) == 0 && cell_cap_drop(second) == 0);
    const struct sys_event* e = cell_event_wait();
    REQUIRE(e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)live);
    struct sys_ended end;
    memcpy(&end, e->payload, sizeof end);
    REQUIRE(end.code == 0);
    cell_event_done();
    REQUIRE(cell_cap_drop(live) == 0);
    cell_write("loan: all cases passed\n", sizeof("loan: all cases passed\n") - 1);
}
