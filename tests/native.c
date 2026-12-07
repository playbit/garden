/* Native code may make sv's call itself (cell/task.h) and act as if it
 * did not wait for the answer. This cell sends a message and WAIT together
 * and then would execute a store loop: the recipient must see it held
 * before the message reaches it. Further children exercise Linux syscall
 * confinement, a malformed call, a write to the seal's pipe and the close
 * of a listener the launcher already closed. */
#include "cell/cell.h"
#include "cell/task.h"
#include "sv/linux.h" /* deliberate raw Linux syscalls in the test children */

static void check_at(int ok, const char* condition, uint32_t length) {
    if (!ok) {
        cell_write(condition, length);
        cell_exit(1);
    }
}
#define check(x) check_at((x), "native: failed: " #x "\n", sizeof("native: failed: " #x "\n") - 1)

static void expect_exit(int64_t child, int64_t code) {
    check(child > 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        check(e->endpoint == (uint64_t)child);
        if (e->kind == SYS_EVENT_STARTED) {
            cell_event_done();
            continue;
        }
        check(e->kind == SYS_EVENT_ENDED && e->size == sizeof(struct sys_ended));
        struct sys_ended end;
        memcpy(&end, e->payload, sizeof end);
        cell_event_done();
        check(end.code == code && (end.flags & SYS_ENDED_STARTED));
        check(cell_cap_drop(child) == 0);
        return;
    }
}

static void run_child(uint64_t entry) {
    expect_exit(
        cell_spawn(entry, NULL, 0, NULL, 0),
        entry == 4 || entry == 7 || entry == 8 ? 0 : SYS_EXIT_FAULTED);
}

/* The first delivery after the child's CQ becomes invalid is made on the
 * sender's thread while the child executes. Its own thread must reap it. */
static void invalid_receiver(void) {
    const struct sys_event* e = cell_event_wait();
    check(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 2);
    int64_t mem = (int64_t)e->caps[0], recv = (int64_t)e->caps[1];
    cell_event_done();
    volatile uint32_t* ready = cell_mem_map(mem, NULL);
    check(ready != NULL);
    cell_msg_recv(recv, 1);
    hcall_flush();
    volatile struct sys_ring* ring = (void*)(uintptr_t)SYS_RING_IPA;
    ring->cq_tail = ring->cq_head + 1;
    __atomic_store_n(ready, 1, __ATOMIC_RELEASE);
    for (;;) {}
}

static void send_to_invalid_receiver(void) {
    int64_t                  mem = cell_mem_create(SYS_PAGE_SIZE);
    int64_t                  read = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    volatile const uint32_t* ready = cell_mem_map(read, NULL);
    int64_t                  recv,
        send = cell_channel_create(
            1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &recv);
    check(ready != NULL && send > 0);
    int64_t caps[] = { mem, recv };
    int64_t child = cell_spawn(6, NULL, 0, caps, 2);
    check(child > 0);
    uint64_t until = cell_ticks() + 2 * cell_ticks_per_second();
    while (!__atomic_load_n(ready, __ATOMIC_ACQUIRE)) {
        check(cell_ticks() < until);
    }
    check(cell_msg_send(send, NULL, 0, NULL, 0, 0) == 0);
    expect_exit(child, SYS_EXIT_FAULTED);
    check(cell_cap_drop(read) == 0 && cell_cap_drop(send) == 0);
}

static void dishonest(void) {
    const struct sys_event* e = cell_event_wait();
    check(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 3);
    int64_t command = (int64_t)e->caps[0], status = (int64_t)e->caps[1], send = (int64_t)e->caps[2];
    cell_event_done();
    volatile uint64_t* go = cell_mem_map(command, NULL);
    volatile uint64_t* changed = cell_mem_map(status, NULL);
    check(go != NULL && changed != NULL);
    hcall_push(SYS_OP_MSG_SEND, (uint64_t)send, 0, 0, 0, 0, 0);
    hcall_push(SYS_OP_WAIT, 0, 0, 0, 0, 0, 0);
    /* A conforming cell would check the answer: this one goes on. */
    (void)linux_call6(TASK_CALL, TASK_DOORBELL, 0, 0, 0, 0, 0);
    while (!__atomic_load_n(go, __ATOMIC_ACQUIRE)) {}
    __atomic_store_n(changed, 1, __ATOMIC_RELEASE);
    for (;;) {}
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        dishonest();
    } else if (boot->entry == 2) {
        (void)linux_mmap(
            SYS_PAGE_SIZE, LINUX_PROT_READ, LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS, -1);
        cell_exit(1); /* Even returning an errno here violates the confinement. */
    } else if (boot->entry == 3) {
        (void)linux_call6(TASK_CALL, 0xffffffff, 0, 0, 0, 0, 0);
        for (;;) {}
    } else if (boot->entry == 4) {
        return;
    } else if (boot->entry == 5) {
        volatile struct sys_ring* ring = (void*)(uintptr_t)SYS_RING_IPA;
        ring->head = SYS_RING_SLOT_COUNT;
        task_doorbell();
        cell_exit(1);
    } else if (boot->entry == 6) {
        invalid_receiver();
    } else if (boot->entry == 7) {
        /* sv closed the seal's pipe; SIGPIPE stays ignored, as sv left it
         * across the exec, so the write fails and the cell goes on. */
        const uint8_t late = TASK_SEALED;
        cell_exit(linux_write(TASK_SEAL_FD, &late, 1) == -LINUX_EPIPE ? 0 : 1);
    } else if (boot->entry == 8) {
        /* The filter allows close, and the launcher closed the listener
         * before the app began. */
        cell_exit(
            linux_call6(57 /* close */, TASK_LISTENER_FD, 0, 0, 0, 0, 0) == -LINUX_EBADF ? 0 : 1);
    }
    check(boot->entry == 0);
    int64_t command = cell_mem_create(SYS_PAGE_SIZE), status = cell_mem_create(SYS_PAGE_SIZE);
    volatile uint64_t* go = cell_mem_map(command, NULL);
    volatile uint64_t* changed = cell_mem_map(
        cell_cap_clone(status, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE), NULL);
    int64_t send,
        recv = cell_channel_create(
            1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &send);
    check(go != NULL && changed != NULL && recv > 0);
    int64_t caps[] = { cell_cap_clone(command, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE), status, send };
    cell_msg_recv(recv, 1);
    int64_t waiting = cell_spawn(1, NULL, 0, caps, 3);
    check(waiting > 0);
    const struct sys_event* e = cell_event_wait();
    if (e->kind == SYS_EVENT_STARTED && e->endpoint == (uint64_t)waiting) {
        cell_event_done();
        e = cell_event_wait();
    }
    check(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)recv);
    cell_event_done();
    __atomic_store_n(go, 1, __ATOMIC_RELEASE);
    run_child(2);
    run_child(3);
    run_child(5);
    run_child(7);
    run_child(8);
    send_to_invalid_receiver();
    run_child(4);
    check(!__atomic_load_n(changed, __ATOMIC_ACQUIRE));
    check(cell_cap_drop(waiting) == 0);
    cell_write("native: ok\n", 11);
}
