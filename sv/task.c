/* Each cell is an exec of /cell, a single-threaded Linux task. The kernel
 * seals the launcher before sv grants any app RAM. Every return from vm_run
 * leaves the task stopped or reaped. Even a program that sends a doorbell
 * and continues mutating the ring cannot race the supervisor's drain. */
#include "cell/sys.h"
#include "cell/task.h"
#include "sv/linux.h"
#include "sv/print.h"
#include "sv/sv.h"
#include "sv/vm.h"

enum { SIGKILL_ = 9, SIGCONT_ = 18, SIGSTOP_ = 19 };
enum {
    NR_fcntl = 25,
    NR_pipe2 = 59,
    NR_wait4 = 260,
    NR_pidfd_send_signal = 424,
    NR_pidfd_open = 434
};

int64_t vm_init(void) {
    /* A dying cell can leave the command pipe without a reader. Account for
     * that cell's death from write's EPIPE, including when sv runs as PID 1. */
    struct linux_sigaction act = { .handler = (void (*)(int32_t))(uintptr_t)1 };
    if (linux_rt_sigaction(13 /* SIGPIPE */, &act) < 0) {
        sv_die("cannot ignore SIGPIPE");
    }
    return task_memory_init();
}

static void close_fd(int fd) {
    if (fd >= 0 && linux_close(fd) < 0) {
        sv_die("could not close a cell descriptor");
    }
}

static void exec_cell(void* arg) {
    const int* pipes = arg;
    /* sv's FD numbers can include 100 and 101. Copy the two input
     * descriptions out of both destinations before replacing either one. */
    int64_t rd = linux_call6(
        NR_fcntl, pipes[0], 1030 /* F_DUPFD_CLOEXEC */, TASK_RESPONSE_FD + 1, 0, 0, 0);
    int64_t wr = linux_call6(NR_fcntl, pipes[3], 1030, TASK_RESPONSE_FD + 1, 0, 0, 0);
    if (rd >= 0 && wr >= 0
        && linux_call6(436 /* close_range */, 0, UINT32_MAX, 4 /* CLOSE_RANGE_CLOEXEC */, 0, 0, 0)
               == 0
        && linux_dup3(rd, TASK_COMMAND_FD, 0) == TASK_COMMAND_FD
        && linux_dup3(wr, TASK_RESPONSE_FD, 0) == TASK_RESPONSE_FD)
    {
        const char* const args[] = { "/cell", NULL };
        const char* const env[] = { NULL };
        (void)linux_execve(args[0], args, env);
    }
    linux_exit_thread(1);
}

static int64_t wait_child(struct vm* vm, int options, int* status) {
    int64_t r;
    do {
        r = linux_call6(NR_wait4, vm->pid, (intptr_t)status, options, 0, 0, 0);
    } while (r == -LINUX_EINTR);
    return r;
}

static int64_t signal_child(const struct vm* vm, int sig) {
    if (vm->pidfd >= 0) {
        return linux_call6(NR_pidfd_send_signal, vm->pidfd, sig, 0, 0, 0, 0);
    }
    /* A failed pidfd_open leaves the unreaped child PID owned by vm_make. */
    return linux_tgkill(vm->pid, vm->pid, sig);
}

void vm_terminate(const struct vm* vm) {
    int64_t r = signal_child(vm, SIGKILL_);
    if (r < 0 && r != -3 /* ESRCH */) {
        sv_die("cannot kill a cell task");
    }
}

/* Warm restart killed every old task before exec. The new sv inherits its
 * children, including those whose old runners had yet to collect them. */
void vm_reap_previous(void) {
    for (;;) {
        int     status;
        int64_t r = linux_call6(NR_wait4, -1, (intptr_t)&status, 0, 0, 0, 0);
        if (r == -10 /* ECHILD */) {
            return;
        }
        if (r < 0 && r != -LINUX_EINTR) {
            sv_die("cannot reap previous cell tasks");
        }
    }
}

/* SIGSTOP is unmaskable. A successful kill only queued it; WUNTRACED
 * establishes that all user instructions stopped before the caller returns. */
static int stop_child(struct vm* vm) {
    if (vm->stopped || vm->reaped) {
        return !vm->reaped;
    }
    int64_t r = signal_child(vm, SIGSTOP_);
    if (r < 0 && r != -3 /* ESRCH */) {
        sv_die("cannot stop a cell task");
    }
    int status;
    if (wait_child(vm, 2 /* WUNTRACED */, &status) != vm->pid) {
        sv_die("cannot wait for a cell task to stop");
    }
    if (status == (SIGSTOP_ << 8 | 0x7f)) {
        vm->stopped = 1;
        return 1;
    }
    vm->reaped = 1;
    print_str(SV_STDERR, "sv: cell task ended, wait status ");
    print_u64(SV_STDERR, (unsigned)status);
    print_str(SV_STDERR, "\n");
    return 0;
}

void vm_reap(struct vm* vm) {
    if (vm->pid > 0 && !vm->reaped) {
        vm_terminate(vm);
        int status;
        if (wait_child(vm, 0, &status) != vm->pid) {
            sv_die("cannot reap a cell task");
        }
        vm->reaped = 1;
    }
}

void vm_destroy(struct vm* vm) {
    vm_reap(vm);
    close_fd(vm->command);
    close_fd(vm->response);
    close_fd(vm->interrupt);
    close_fd(vm->pidfd);
    *vm = (struct vm){ .command = -1, .response = -1, .interrupt = -1, .pidfd = -1 };
}

static int64_t spawn(struct vm* vm, const char** why) {
    /* One start at a time under sv's lock. CLONE_VFORK releases this stack
     * and the caller's pipe array only once exec or exit detached the child.
     * CLONE_FILES is deliberately clear, giving the child its own FD table. */
    static _Alignas(16) uint8_t child_stack[8192];
    int                         p[4] = { -1, -1, -1, -1 };
    *why = "pipe2 for a cell";
    int64_t r = vm_refuse() ? -LINUX_ENOMEM
                            : linux_call6(NR_pipe2, (intptr_t)p, LINUX_O_CLOEXEC, 0, 0, 0, 0);
    if (r < 0) {
        return r;
    }
    vm->command = p[1];
    r = vm_refuse()
          ? -LINUX_ENOMEM
          : linux_call6(NR_pipe2, (intptr_t)(p + 2), LINUX_O_CLOEXEC, 0, 0, 0, 0);
    if (r >= 0) {
        vm->response = p[2];
        *why = "clone for a cell";
        r = vm_refuse()
              ? -LINUX_ENOMEM
              : linux_clone_thread(
                    LINUX_CLONE_VM | 0x4000 /* VFORK */ | 17 /* SIGCHLD */,
                    child_stack + sizeof child_stack,
                    0,
                    exec_cell,
                    p);
        if (r >= 0) {
            vm->pid = (int)r;
        }
    }
    close_fd(p[0]);
    close_fd(p[3]);
    return r;
}

/* The child cannot reach its app before this record. A failing exec or
 * bootstrap closes the only writer, which makes read return EOF. */
static int64_t seal(struct vm* vm, const char** why) {
    *why = "pidfd_open for a cell";
    int64_t r = vm_refuse() ? -LINUX_ENOMEM : linux_call6(NR_pidfd_open, vm->pid, 0, 0, 0, 0, 0);
    if (r < 0) {
        return r;
    }
    vm->pidfd = (int)r;
    *why = "eventfd2 for a cell";
    r = vm_refuse()
          ? -LINUX_ENOMEM
          : linux_call6(19 /* eventfd2 */, 0, LINUX_O_NONBLOCK | LINUX_O_CLOEXEC, 0, 0, 0, 0);
    if (r < 0) {
        return r;
    }
    vm->interrupt = (int)r;
    *why = "fcntl of the cell command pipe";
    r = linux_call6(NR_fcntl, vm->command, 4 /* F_SETFL */, LINUX_O_NONBLOCK, 0, 0, 0);
    if (r < 0) {
        return r;
    }
    uint8_t msg = 0;
    *why = "the sealed /cell launcher";
    do {
        r = linux_read(vm->response, &msg, 1);
    } while (r == -LINUX_EINTR);
    if (r != 1 || msg != TASK_SEALED || !stop_child(vm)) {
        return r < 0 ? r : -LINUX_ENOEXEC;
    }
    vm->reply = TASK_RESUME;
    return 0;
}

int64_t vm_make(
    struct vm*              vm,
    const struct vm_region* regions,
    uint32_t                count,
    uint64_t                pc,
    uint64_t                x0,
    struct vm_refusal*      why) {
    if (count < 2 || count > 3 || pc != SYS_CELL_ENTRY_IPA || x0 != SYS_BOOT_INFO_IPA
        || regions[0].ipa != pc || regions[count - 1].ipa != SYS_STACK_BOTTOM)
    {
        sv_die("invalid cell entry or initial RAM");
    }
    /* The parts of the start's RAM follow each other from its base, the
     * first alone without write (the binary's shared pages) when there are
     * three, and every part is readable. */
    for (uint32_t i = 0; i < count; i++) {
        const struct vm_region* p = &regions[i];
        int                     ro = count == 3 && i == 0;
        if ((p->prot & ~7) || !(p->prot & 1) || ro != !(p->prot & 2)
            || (i + 2 < count && p->ipa + p->size != regions[i + 1].ipa))
        {
            sv_die("invalid cell entry or initial RAM");
        }
    }
    *vm = (struct vm){ .command = -1, .response = -1, .interrupt = -1, .pidfd = -1 };
    const char* call;
    int64_t     r = spawn(vm, &call);
    if (r >= 0) {
        r = seal(vm, &call);
    }
    for (uint32_t i = 0; r >= 0 && i < count; i++) {
        const struct vm_region* p = &regions[i];
        call = "initial cell RAM mapping";
        r = vm_refuse() ? -LINUX_ENOMEM : task_map(vm->pidfd, p->ipa, p->size, p->host, p->prot);
    }
    if (r < 0) {
        *why = (struct vm_refusal){ .part = VM_PART_TASK, .call = call, .err = r };
        vm_destroy(vm);
        return -1;
    }
    return 0;
}

/* The counter stays readable for as long as the kick holds, including
 * when it came between entering vm_run and its wait. Kick and unkick are
 * serialized by sv's lock, while the running thread only loads kicked. */
void vm_kick(struct vm* vm) {
    if (!__atomic_exchange_n(&vm->kicked, 1u, __ATOMIC_ACQ_REL)) {
        const uint64_t one = 1;
        if (linux_write(vm->interrupt, &one, sizeof one) != sizeof one) {
            sv_die("cannot interrupt a cell runner");
        }
    }
}
void vm_unkick(struct vm* vm) {
    if (__atomic_load_n(&vm->kicked, __ATOMIC_ACQUIRE)) {
        uint64_t one;
        if (linux_read(vm->interrupt, &one, sizeof one) != sizeof one || one != 1) {
            sv_die("cannot clear a cell interrupt");
        }
        __atomic_store_n(&vm->kicked, 0u, __ATOMIC_RELEASE);
    }
}

void vm_deny_fault(struct vm* vm) {
    if (!vm->stopped || vm->reply != TASK_RESUME) {
        sv_die("a refused fault has no stopped task");
    }
    vm->reply = TASK_DENIED;
}

static void read_event(struct vm* vm, struct vm_exit* exit) {
    struct task_event event;
    int64_t           r;
    do {
        r = linux_read(vm->response, &event, sizeof event);
    } while (r == -LINUX_EINTR);
    if (r != sizeof event) {
        return;
    }
    if (event.kind == TASK_DOORBELL && event.address == 0 && event.write == 0) {
        exit->kind = VM_EXIT_DOORBELL;
    } else if (
        event.kind == TASK_PAGE_FAULT && event.address < (UINT64_C(1) << 48) && event.write <= 1)
    {
        exit->kind = VM_EXIT_FAULT;
        exit->addr = event.address;
        exit->is_write = event.write;
    } else if (event.kind == TASK_FAULT_CALL && event.address == 0 && event.write == 0) {
        exit->kind = VM_EXIT_FAULT_CALL;
    } else {
        return;
    }
    vm->reply = TASK_RESUME;
}

void vm_run(struct vm* vm, struct vm_exit* exit) {
    *exit = (struct vm_exit){ .kind = VM_EXIT_FAILED };
    if (vm->reaped) {
        return;
    }
    if (!vm->stopped) {
        sv_die("a cell task was running before its turn");
    }
    if (__atomic_load_n(&vm->kicked, __ATOMIC_ACQUIRE)) {
        exit->kind = VM_EXIT_INTR;
        return;
    }
    if (vm->reply) {
        uint8_t msg = (uint8_t)vm->reply;
        /* A dishonest cell may send events without reading its releases.
         * A full command pipe ends that cell; the runner must never block. */
        if (linux_write(vm->command, &msg, 1) != 1) {
            return;
        }
        vm->reply = 0;
    }
    if (signal_child(vm, SIGCONT_) < 0) {
        return;
    }
    vm->stopped = 0;
    struct linux_pollfd fds[] = {
        { .fd = vm->response, .events = LINUX_POLLIN },
        { .fd = vm->interrupt, .events = LINUX_POLLIN }
    };
    int64_t r;
    do {
        r = linux_ppoll(fds, 2, NULL);
    } while (r == -LINUX_EINTR);
    if (r < 0) {
        sv_die("could not wait for a cell event");
    }
    if (!stop_child(vm)) {
        return;
    }
    if (fds[0].revents & LINUX_POLLIN) {
        read_event(vm, exit);
    } else if (fds[1].revents & LINUX_POLLIN) {
        exit->kind = VM_EXIT_INTR;
    }
}
