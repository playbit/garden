/* Each cell is an exec of /cell, a single-threaded Linux task. The kernel
 * seals the launcher before Bedrock grants any app RAM. Every return from vm_run
 * leaves the task stopped or reaped: held in its call to Bedrock (cell/task.h),
 * or stopped by SIGSTOP after a kick. A doorbell is that call, which the
 * task's seccomp filter gives to Bedrock's listener (seccomp_unotify(2)): the
 * task waits in the kernel until Bedrock answers, so no program can ring and
 * go on mutating the ring during the drain.
 *
 * The listener wakes in synchronous mode (SECCOMP_USER_NOTIF_FD_SYNC_WAKE_UP,
 * Linux kernel/seccomp.c): the call wakes this thread on the task's CPU and
 * the answer wakes the task on this thread's, so a cell and the thread that
 * serves it trade one CPU while they talk, and Linux's balancing still
 * spreads two busy cells. A hand-off (bedrock/cell.c) brings the woken cell's
 * task to the lender's CPU the same way. docs/measurements/sync-doorbell.md */
#include "cell/sys.h"
#include "cell/task.h"
#include "bedrock/linux.h"
#include "bedrock/print.h"
#include "bedrock/mem.h"
#include "bedrock/sim.h"
#include "bedrock/bedrock.h"
#include "bedrock/vm.h"

#include "cell-runtime.h"

enum { SIGKILL_ = 9, SIGCONT_ = 18, SIGSTOP_ = 19 };
enum {
    NR_fcntl = 25,
    NR_pipe2 = 59,
    NR_wait4 = 260,
    NR_pidfd_send_signal = 424,
    NR_pidfd_open = 434,
    NR_pidfd_getfd = 438
};

/* Linux UAPI linux/seccomp.h: the listener's ioctls, _IOWR('!', 0 and 1)
 * and _IOW('!', 4) of the two structs and a __u64, and the struct of the
 * call that Bedrock receives and of its answer. */
#define SECCOMP_IOCTL_NOTIF_RECV           UINT64_C(0xc0502100)
#define SECCOMP_IOCTL_NOTIF_SEND           UINT64_C(0xc0182101)
#define SECCOMP_IOCTL_NOTIF_SET_FLAGS      UINT64_C(0x40082104)
#define SECCOMP_USER_NOTIF_FD_SYNC_WAKE_UP 1
struct seccomp_notif {
    uint64_t id;
    uint32_t pid, flags;
    int32_t  nr;
    uint32_t arch;
    uint64_t ip, args[6];
};
struct seccomp_notif_resp {
    uint64_t id;
    int64_t  val;
    int32_t  error;
    uint32_t flags;
};
_Static_assert(sizeof(struct seccomp_notif) == 80, "struct seccomp_notif is 80 bytes");
_Static_assert(sizeof(struct seccomp_notif_resp) == 24, "seccomp_notif_resp is 24 bytes");

/* A fresh shmem page, held read-only until Bedrock exits. Unlike recycled
 * binary pages, its first executable mapping follows its final write.
 * Linux arm64 __sync_icache_dcache handles aliasing I-caches on that
 * first mapping (arch/arm64/mm/flush.c). */
static uint8_t* runtime_page;
_Static_assert(sizeof runtime_code <= SYS_PAGE_SIZE, "runtime fits the smallest host page");

/* Starts and final destruction hold the Bedrock lock. At most 64
 * additional versions (4 MiB of virtual backing at SYS_MAP_ALIGN).
 * The bootstrap path never searches this table. */
static struct vm_runtime versions[64];

static struct vm_runtime* runtime_slot(const uint8_t id[32]) {
    struct vm_runtime* empty = NULL;
    for (uint32_t i = 0; i < sizeof versions / sizeof versions[0]; i++) {
        struct vm_runtime* v = &versions[i];
        if (!v->users)
            empty = v;
        else if (!memcmp(id, v->id, sizeof v->id))
            return v;
    }
    return empty;
}

bool vm_runtime_room(const uint8_t id[32]) {
    return runtime_slot(id) != NULL;
}

/* A fresh shmem page for each distinct image, as for the embedded runtime. */
static int64_t runtime_hold(struct vm* vm, const struct vm_runtime* image) {
    struct vm_runtime* v = runtime_slot(image->id);
    if (!v)
        return -LINUX_ENOMEM;
    if (!v->users) {
        uint8_t* page;
        if (!room_has(room_page(), ROOM_CELL) || vm_alloc_host(SYS_MAP_ALIGN, &page) < 0)
            return -LINUX_ENOMEM;
        memcpy(page, image->code, image->size);
        vm_code_sync(page, image->size);
        int64_t r = vm_view(page, SYS_MAP_ALIGN, page);
        if (r < 0) {
            vm_extent_free(page, SYS_MAP_ALIGN);
            return r;
        }
        *v = *image;
        v->code = page;
    }
    if (v->users >= SYS_CELL_INDEX_LIMIT)
        bedrock_die("bug: runtime has more users than cells");
    v->users++;
    vm->runtime = v;
    return 0;
}

int64_t vm_init(void) {
    /* A write whose reader is gone fails with EPIPE instead of ending Bedrock,
     * including when Bedrock runs as PID 1. */
    struct linux_sigaction act = { .handler = (void (*)(int32_t))(uintptr_t)1 };
    if (linux_rt_sigaction(13 /* SIGPIPE */, &act) < 0) {
        bedrock_die("cannot ignore SIGPIPE");
    }
    if (room_page() > SYS_MAP_ALIGN)
        bedrock_die("host page too large for the shared runtime");
    if (task_memory_init() < 0 || vm_alloc_host(SYS_MAP_ALIGN, &runtime_page) < 0)
        return -1;
    memcpy(runtime_page, runtime_code, sizeof runtime_code);
    vm_code_sync(runtime_page, sizeof runtime_code);
    int64_t r = vm_view(runtime_page, SYS_MAP_ALIGN, runtime_page);
    if (r < 0) {
        const struct vm_refusal why = {
            .part = VM_PART_RAM, .call = "read-only remap of shared runtime", .err = r
        };
        vm_refusal_print(&why);
    }
    return r;
}

static void close_fd(int fd) {
    if (fd >= 0 && linux_close(fd) < 0) {
        bedrock_die("could not close a cell descriptor");
    }
}

static void exec_cell(void* arg) {
    const int* pipe = arg;
    /* Bedrock's FD numbers can include TASK_SEAL_FD. Copy the description out
     * of the destination before replacing it. */
    int64_t wr = linux_call6(
        NR_fcntl, pipe[1], 1030 /* F_DUPFD_CLOEXEC */, TASK_SEAL_FD + 1, 0, 0, 0);
    if (wr >= 0
        && linux_call6(436 /* close_range */, 0, UINT32_MAX, 4 /* CLOSE_RANGE_CLOEXEC */, 0, 0, 0)
               == 0
        && linux_dup3(wr, TASK_SEAL_FD, 0) == TASK_SEAL_FD)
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
        bedrock_die("cannot kill a cell task");
    }
}

/* Warm restart killed every old task before exec. The new Bedrock inherits its
 * children, including those whose old runners had yet to collect them. */
void vm_reap_previous(void) {
    for (;;) {
        int     status;
        int64_t r = linux_call6(NR_wait4, -1, (intptr_t)&status, 0, 0, 0, 0);
        if (r == -10 /* ECHILD */) {
            return;
        }
        if (r < 0 && r != -LINUX_EINTR) {
            bedrock_die("cannot reap previous cell tasks");
        }
    }
}

/* SIGSTOP is unmaskable. A successful kill only queued it; WUNTRACED
 * establishes that all user instructions stopped before the caller returns.
 * Never for a task held in its call: the stop would wait for the answer
 * (WAIT_KILLABLE_RECV, linux/cell/launcher.c), which only this thread can
 * send, so wait4 would never return. A call the task had
 * made and Bedrock had not yet received is taken back that way, and the task
 * makes it again when continued (kernel/seccomp.c, -ERESTARTSYS). */
static int stop_child(struct vm* vm) {
    if (vm->held) {
        bedrock_die("bug: a stop of a task held in its call");
    }
    if (vm->stopped || vm->reaped) {
        return !vm->reaped;
    }
    int64_t r = signal_child(vm, SIGSTOP_);
    if (r < 0 && r != -3 /* ESRCH */) {
        bedrock_die("cannot stop a cell task");
    }
    int status;
    if (wait_child(vm, 2 /* WUNTRACED */, &status) != vm->pid) {
        bedrock_die("cannot wait for a cell task to stop");
    }
    if (status == (SIGSTOP_ << 8 | 0x7f)) {
        vm->stopped = 1;
        return 1;
    }
    vm->reaped = 1;
    print_str(BEDROCK_STDERR, "bedrock: cell task ended, wait status ");
    print_u64(BEDROCK_STDERR, (unsigned)status);
    print_str(BEDROCK_STDERR, "\n");
    return 0;
}

void vm_reap(struct vm* vm) {
    if (vm->pid > 0 && !vm->reaped) {
        vm_terminate(vm);
        int status;
        if (wait_child(vm, 0, &status) != vm->pid) {
            bedrock_die("cannot reap a cell task");
        }
        vm->reaped = 1;
    }
}

void vm_destroy(struct vm* vm) {
    vm_reap(vm);
    struct vm_runtime* v = vm->runtime;
    if (v) {
        if (!v->users)
            bedrock_die("bug: dropped unused runtime");
        if (--v->users == 0) {
            vm_extent_free((uint8_t*)v->code, SYS_MAP_ALIGN);
            *v = (struct vm_runtime){ 0 };
        }
    }
    close_fd(vm->seal);
    close_fd(vm->listener);
    close_fd(vm->interrupt);
    close_fd(vm->pidfd);
    *vm = (struct vm){ .seal = -1, .listener = -1, .interrupt = -1, .pidfd = -1 };
}

static int64_t spawn(struct vm* vm, const char** why) {
    /* One start at a time under Bedrock's lock. CLONE_VFORK releases this stack
     * and the caller's pipe array only once exec or exit detached the child.
     * CLONE_FILES is deliberately clear, giving the child its own FD table. */
    static _Alignas(16) uint8_t child_stack[8192];
    int                         p[2] = { -1, -1 };
    *why = "pipe2 for a cell";
    int64_t r = vm_refuse() ? -LINUX_ENOMEM
                            : linux_call6(NR_pipe2, (intptr_t)p, LINUX_O_CLOEXEC, 0, 0, 0, 0);
    if (r < 0) {
        return r;
    }
    vm->seal = p[0];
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
    close_fd(p[1]);
    return r;
}

/* The task's call, taken from the listener: the task is held in it from
 * here until vm_run answers it (resume). 0 where there is none to take
 * (ENOENT): the task ended, or a kick's SIGSTOP took the call back. Any
 * other error is Bedrock's or the kernel's, not the cell's. */
static int receive(struct vm* vm, uint64_t args[3]) {
    struct seccomp_notif call = { 0 };
    int64_t              r;
    do {
        r = linux_call6(
            LINUX_NR_ioctl,
            vm->listener,
            (int64_t)SECCOMP_IOCTL_NOTIF_RECV,
            (int64_t)(uintptr_t)&call,
            0,
            0,
            0);
    } while (r == -LINUX_EINTR);
    if (r == -LINUX_ENOENT) {
        return 0;
    }
    if (r < 0) {
        bedrock_die("SECCOMP_IOCTL_NOTIF_RECV failed on a cell's listener");
    }
    if (call.nr != TASK_CALL || call.pid != (uint32_t)vm->pid) {
        bedrock_die("a cell's listener gave a call its filter does not send");
    }
    vm->held = 1;
    vm->stopped = 1;
    vm->call = call.id;
    for (uint32_t i = 0; i < 3; i++) {
        args[i] = call.args[i];
    }
    return 1;
}

/* The child cannot reach its app before this record. A failing exec or
 * bootstrap closes the only writer, which makes read return EOF. After it
 * the launcher waits in its first call, which vm_run answers. */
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
    uint8_t msg = 0;
    *why = "the sealed /cell launcher";
    do {
        r = linux_read(vm->seal, &msg, 1);
    } while (r == -LINUX_EINTR);
    close_fd(vm->seal);
    vm->seal = -1;
    if (r != 1 || msg != TASK_SEALED) {
        return r < 0 ? r : -LINUX_ENOEXEC;
    }
    *why = "pidfd_getfd of a cell's seccomp listener";
    r = vm_refuse()
          ? -LINUX_ENOMEM
          : linux_call6(NR_pidfd_getfd, vm->pidfd, TASK_LISTENER_FD, 0, 0, 0, 0);
    if (r < 0) {
        return r;
    }
    vm->listener = (int)r;
    *why = "SECCOMP_IOCTL_NOTIF_SET_FLAGS on a cell's listener";
    r = linux_call6(
        LINUX_NR_ioctl,
        vm->listener,
        (int64_t)SECCOMP_IOCTL_NOTIF_SET_FLAGS,
        SECCOMP_USER_NOTIF_FD_SYNC_WAKE_UP,
        0,
        0,
        0);
    if (r < 0) {
        return r;
    }
    /* The pidfd as well, for a launcher that ends before its call: since
     * Linux 6.11 the listener hangs up as the task begins to exit (do_exit,
     * seccomp_filter_release), but before that only at the reap
     * (release_task). The pidfd is readable once the task has exited. */
    struct linux_pollfd fds[] = {
        { .fd = vm->listener, .events = LINUX_POLLIN }, { .fd = vm->pidfd, .events = LINUX_POLLIN }
    };
    *why = "ppoll for a sealed cell's first call";
    do {
        r = linux_ppoll(fds, 2, NULL);
    } while (r == -LINUX_EINTR);
    if (r < 0) {
        return r;
    }
    uint64_t args[3];
    *why = "the sealed /cell launcher";
    if (!(fds[0].revents & LINUX_POLLIN) || !receive(vm, args) || args[0] != TASK_SEALED
        || args[1] != 0 || args[2] != 0)
    {
        return -LINUX_ENOEXEC;
    }
    vm->reply = TASK_RESUME;
    return 0;
}

int64_t vm_make(
    struct vm*               vm,
    const struct vm_runtime* runtime,
    const struct vm_region*  regions,
    uint32_t                 count,
    uint64_t                 pc,
    uint64_t                 x0,
    struct vm_refusal*       why) {
    if (count < 2 || count > 3 || pc != SYS_CELL_ENTRY_IPA || x0 != SYS_BOOT_INFO_IPA
        || regions[0].ipa != pc || regions[count - 1].ipa != SYS_STACK_BOTTOM)
    {
        bedrock_die("invalid cell entry or initial RAM");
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
            bedrock_die("invalid cell entry or initial RAM");
        }
    }
    *vm = (struct vm){ .seal = -1, .listener = -1, .interrupt = -1, .pidfd = -1 };
    const char* call;
    int64_t     r = spawn(vm, &call);
    if (r >= 0) {
        r = seal(vm, &call);
    }
    if (r >= 0 && runtime) {
        call = "shared cell runtime backing";
        r = runtime_hold(vm, runtime);
    }
    /* linux/task-map.h GARDEN_TASK_MAP uses MAP_FIXED_NOREPLACE
     * (linux/task-map.inc). Linux UAPI asm-generic/mman-common.h:
     * PROT_READ | PROT_EXEC, never PROT_WRITE. */
    if (r >= 0) {
        call = "shared cell runtime mapping";
        r = vm_refuse()
              ? -LINUX_ENOMEM
              : task_map(
                    vm->pidfd,
                    SYS_RUNTIME_IPA,
                    room_page(),
                    vm->runtime ? vm->runtime->code : runtime_page,
                    5);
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
 * serialized by Bedrock's lock, while the running thread only loads kicked. */
void vm_kick(struct vm* vm) {
    if (!__atomic_exchange_n(&vm->kicked, 1u, __ATOMIC_ACQ_REL)) {
        const uint64_t one = 1;
        if (linux_write(vm->interrupt, &one, sizeof one) != sizeof one) {
            bedrock_die("cannot interrupt a cell runner");
        }
    }
}
void vm_unkick(struct vm* vm) {
    if (__atomic_load_n(&vm->kicked, __ATOMIC_ACQUIRE)) {
        uint64_t one;
        if (linux_read(vm->interrupt, &one, sizeof one) != sizeof one || one != 1) {
            bedrock_die("cannot clear a cell interrupt");
        }
        __atomic_store_n(&vm->kicked, 0u, __ATOMIC_RELEASE);
    }
}

void vm_deny_fault(struct vm* vm) {
    if (!vm->held || vm->reply != TASK_RESUME) {
        bedrock_die("a refused fault has no held task");
    }
    vm->reply = TASK_DENIED;
}

static void classify(struct vm* vm, const uint64_t args[3], struct vm_exit* exit) {
    uint64_t kind = args[0], write = args[1], address = args[2];
    if (kind == TASK_DOORBELL && address == 0 && write == 0) {
        exit->kind = VM_EXIT_DOORBELL;
    } else if (kind == TASK_PAGE_FAULT && address < (UINT64_C(1) << 48) && write <= 1) {
        exit->kind = VM_EXIT_FAULT;
        exit->addr = address;
        exit->is_write = (uint32_t)write;
    } else if (kind == TASK_FAULT_CALL && address == 0 && write == 0) {
        exit->kind = VM_EXIT_FAULT_CALL;
    } else {
        return;
    }
    vm->reply = TASK_RESUME;
}

/* The task out of its stop: the answer to the call it is held in, which
 * wakes it on this thread's CPU, or SIGCONT after a kick. 0 where it
 * cannot run again: SEND fails, with ENOENT, only for a task that SIGKILL
 * ended, since a received call holds the task until a fatal signal
 * (SECCOMP_FILTER_FLAG_WAIT_KILLABLE_RECV, linux/cell/launcher.c). */
static int resume(struct vm* vm) {
    if (vm->held) {
        const struct seccomp_notif_resp answer = { .id = vm->call, .val = vm->reply };
        int64_t                         r;
        do {
            r = linux_call6(
                LINUX_NR_ioctl,
                vm->listener,
                (int64_t)SECCOMP_IOCTL_NOTIF_SEND,
                (int64_t)(uintptr_t)&answer,
                0,
                0,
                0);
        } while (r == -LINUX_EINTR);
        vm->held = 0;
        vm->reply = 0;
        if (r < 0 && r != -LINUX_ENOENT) {
            bedrock_die("SECCOMP_IOCTL_NOTIF_SEND failed on a cell's listener");
        }
        if (r < 0) {
            vm->stopped = 0;
            (void)stop_child(vm);
            return 0;
        }
    } else if (vm->reply != 0) {
        bedrock_die("a reply for a task that is not held in its call");
    } else if (signal_child(vm, SIGCONT_) < 0) {
        return 0;
    }
    vm->stopped = 0;
    return 1;
}

/* until is a reading of bedrock_now_ns, 0 for none: the task is then stopped
 * there as a kick stops it, by this thread, and not resumed at all past
 * it. ppoll's timeout is relative, and the kernel writes what is left of
 * it back for the retry after a signal (ppoll(2), NOTES). */
void vm_run(struct vm* vm, struct vm_exit* exit, uint64_t until) {
    *exit = (struct vm_exit){ .kind = VM_EXIT_FAILED };
    if (vm->reaped) {
        return;
    }
    if (!vm->stopped) {
        bedrock_die("a cell task was running before its turn");
    }
    if (__atomic_load_n(&vm->kicked, __ATOMIC_ACQUIRE)) {
        exit->kind = VM_EXIT_INTR;
        return;
    }
    struct linux_timespec  left;
    struct linux_timespec* timeout = NULL;
    if (until != 0 && !bedrock_sim) { /* a virtual clock stands while a task runs */
        uint64_t now = bedrock_now_ns();
        if (now >= until) {
            exit->kind = VM_EXIT_INTR;
            return;
        }
        uint64_t ns = until - now;
        left = (struct linux_timespec){ (int64_t)(ns / 1000000000u), (int64_t)(ns % 1000000000u) };
        timeout = &left;
    }
    if (!resume(vm)) {
        return;
    }
    /* The pidfd as well as the listener tells that the task ended: the
     * listener hangs up at do_exit since Linux 6.11, at the reap before
     * (see seal). */
    struct linux_pollfd fds[] = {
        { .fd = vm->listener, .events = LINUX_POLLIN },
        { .fd = vm->interrupt, .events = LINUX_POLLIN },
        { .fd = vm->pidfd, .events = LINUX_POLLIN }
    };
    int64_t r;
    do {
        r = linux_ppoll(fds, 3, timeout);
    } while (r == -LINUX_EINTR);
    if (r < 0) {
        bedrock_die("could not wait for a cell event");
    }
    uint64_t args[3];
    if ((fds[0].revents & LINUX_POLLIN) && receive(vm, args)) {
        classify(vm, args, exit);
    } else if (stop_child(vm) && (r == 0 || (fds[1].revents & LINUX_POLLIN))) {
        exit->kind = VM_EXIT_INTR; /* kicked, or at until */
    }
}
