/* bedrock/linux.h: raw aarch64 Linux system calls and the few constants Bedrock needs.
 *
 * Everything here mirrors the Linux UAPI header named next to it; nothing is
 * included from the host. Interfaces are not code (AGENTS.md section 1).
 * Every call returns the kernel's result: >= 0 on success, -errno on error.
 */
#ifndef BEDROCK_LINUX_H
#define BEDROCK_LINUX_H

#include <stdint.h>

/* <asm-generic/unistd.h>: the arm64 system call numbers. */
#define LINUX_NR_epoll_create1          20
#define LINUX_NR_epoll_ctl              21
#define LINUX_NR_epoll_pwait            22
#define LINUX_NR_dup3                   24
#define LINUX_NR_ioctl                  29
#define LINUX_NR_umount2                39
#define LINUX_NR_mount                  40
#define LINUX_NR_openat                 56
#define LINUX_NR_close                  57
#define LINUX_NR_lseek                  62
#define LINUX_NR_read                   63
#define LINUX_NR_write                  64
#define LINUX_NR_pread64                67
#define LINUX_NR_pwrite64               68
#define LINUX_NR_ppoll                  73
#define LINUX_NR_fsync                  82
#define LINUX_NR_timerfd_create         85
#define LINUX_NR_timerfd_settime        86
#define LINUX_NR_exit                   93
#define LINUX_NR_exit_group             94
#define LINUX_NR_futex                  98
#define LINUX_NR_clock_settime          112
#define LINUX_NR_clock_gettime          113
#define LINUX_NR_sched_setscheduler     119
#define LINUX_NR_sched_get_priority_max 125
#define LINUX_NR_tgkill                 131
#define LINUX_NR_rt_sigaction           134
#define LINUX_NR_reboot                 142
#define LINUX_NR_getpid                 172
#define LINUX_NR_socket                 198
#define LINUX_NR_bind                   200
#define LINUX_NR_sendto                 206
#define LINUX_NR_recvfrom               207
#define LINUX_NR_setsockopt             208
#define LINUX_NR_clone                  220 /* bedrock/start.S, linux_clone_thread */
#define LINUX_NR_execve                 221
#define LINUX_NR_munmap                 215
#define LINUX_NR_mmap                   222
#define LINUX_NR_mincore                232
#define LINUX_NR_madvise                233
#define LINUX_NR_prlimit64              261
#define LINUX_NR_getrandom              278
#define LINUX_NR_statx                  291

#define LINUX_AT_FDCWD      (-100)  /* <linux/fcntl.h> */
#define LINUX_O_RDONLY      0       /* <asm-generic/fcntl.h> */
#define LINUX_O_RDWR        2       /* <asm-generic/fcntl.h> */
#define LINUX_O_WRONLY      1       /* <asm-generic/fcntl.h> */
#define LINUX_O_CREAT       0x40    /* <asm-generic/fcntl.h>, 0100 octal */
#define LINUX_O_TRUNC       0x200   /* <asm-generic/fcntl.h>, 01000 octal */
#define LINUX_O_CLOEXEC     0x80000 /* <asm-generic/fcntl.h>, 02000000 octal */
#define LINUX_O_NOFOLLOW    0x8000  /* arm64 <asm/fcntl.h> */
#define LINUX_O_NONBLOCK    0x800   /* <asm-generic/fcntl.h>, 04000 octal */
#define LINUX_PROT_READ     1       /* <asm-generic/mman-common.h> */
#define LINUX_PROT_WRITE    2       /* <asm-generic/mman-common.h> */
#define LINUX_MAP_SHARED    1       /* <linux/mman.h> */
#define LINUX_MAP_PRIVATE   2       /* <linux/mman.h> */
#define LINUX_MAP_ANONYMOUS 0x20    /* <asm-generic/mman-common.h> */
#define LINUX_MAP_NORESERVE \
    0x4000 /* <asm-generic/mman.h>; bedrock/cap.c, cap_tables_init, and the */
           /* Memory pool (bedrock/vm.h, vm_alloc_host_wide) */
#define LINUX_CLOCK_REALTIME    0 /* <linux/time.h> */
#define LINUX_CLOCK_MONOTONIC   1
#define LINUX_EPOLL_CLOEXEC     LINUX_O_CLOEXEC /* <linux/eventpoll.h> */
#define LINUX_EPOLL_CTL_ADD     1               /* <linux/eventpoll.h> */
#define LINUX_EPOLL_CTL_DEL     2               /* <linux/eventpoll.h> */
#define LINUX_EPOLL_CTL_MOD     3               /* <linux/eventpoll.h> */
#define LINUX_EPOLLIN           1               /* <linux/eventpoll.h>: readable */
#define LINUX_EPOLLOUT          4               /* <linux/eventpoll.h>: writable */
#define LINUX_TFD_CLOEXEC       LINUX_O_CLOEXEC /* <linux/timerfd.h> */
#define LINUX_SCHED_OTHER       0               /* <linux/sched.h>: the default policy */
#define LINUX_SCHED_FIFO        1          /* <linux/sched.h>: first in, first out, real time */
#define LINUX_SEEK_SET          0          /* <linux/fs.h> */
#define LINUX_SEEK_END          2          /* <linux/fs.h> */
#define LINUX_SEEK_DATA         3          /* <linux/fs.h> */
#define LINUX_FUTEX_WAIT        0          /* <linux/futex.h> */
#define LINUX_FUTEX_WAKE        1          /* <linux/futex.h> */
#define LINUX_FUTEX_WAIT_BITSET 9          /* <linux/futex.h> */
#define LINUX_FUTEX_BITSET_ANY  0xffffffff /* <linux/futex.h>: FUTEX_BITSET_MATCH_ANY */
#define LINUX_FUTEX_PRIVATE     128   /* <linux/futex.h>: FUTEX_PRIVATE_FLAG, this process only */
#define LINUX_CLONE_VM          0x100 /* <linux/sched.h>: the flags that make a thread */
#define LINUX_CLONE_FS          0x200
#define LINUX_CLONE_FILES       0x400
#define LINUX_CLONE_SIGHAND     0x800
#define LINUX_CLONE_THREAD      0x10000
#define LINUX_CLONE_SYSVSEM     0x40000
#define LINUX_CLONE_SETTLS      0x80000 /* TPIDR_EL0 of the child = the tls argument */
#define LINUX_THREAD_FLAGS                                                     \
    (LINUX_CLONE_VM | LINUX_CLONE_FS | LINUX_CLONE_FILES | LINUX_CLONE_SIGHAND \
     | LINUX_CLONE_THREAD | LINUX_CLONE_SYSVSEM | LINUX_CLONE_SETTLS)
#define LINUX_ENOENT        2  /* <asm-generic/errno-base.h> */
#define LINUX_ENXIO         6  /* <asm-generic/errno-base.h>: a console port that is the console */
#define LINUX_EAGAIN        11 /* <asm-generic/errno-base.h> */
#define LINUX_EPIPE         32 /* <asm-generic/errno-base.h> */
#define LINUX_MADV_DONTNEED 4  /* <asm-generic/mman-common.h>: the pages go, zero next time */
#define LINUX_SA_RESTORER   0x04000000 /* <asm-generic/signal.h>: sa_restorer is set */
#define LINUX_EINTR         4          /* <asm-generic/errno-base.h> */
#define LINUX_ENOEXEC       8          /* <asm-generic/errno-base.h> */
#define LINUX_EBADF         9          /* <asm-generic/errno-base.h> */
#define LINUX_EFAULT        14         /* <asm-generic/errno-base.h> */
#define LINUX_EBUSY         16         /* <asm-generic/errno-base.h>: mounted already */
#define LINUX_ENODEV        19         /* <asm-generic/errno-base.h>: device removed */
#define LINUX_ENOSYS        38         /* <asm-generic/errno.h> */
#define LINUX_ENOBUFS       105        /* <asm-generic/errno.h> */
#define LINUX_ECANCELED     125        /* <asm-generic/errno.h> */
#define LINUX_ENOMEM        12         /* <asm-generic/errno-base.h> */
#define LINUX_EINVAL        22         /* <asm-generic/errno-base.h> */
/* <linux/fs.h>: _IOR(0x12, 114, size_t), a block device's size in bytes. */
#define LINUX_BLKGETSIZE64 0x80081272
/* The auxiliary vector after envp's NULL: (type, value) pairs ending at
 * AT_NULL. <linux/auxvec.h>, and <asm/hwcap.h> for the HWCAP bits. */
#define LINUX_AT_NULL    0
#define LINUX_AT_PAGESZ  6 /* the host's page size */
#define LINUX_AT_HWCAP   16
#define LINUX_AT_EXECFN  31       /* the path the program was executed by */
#define LINUX_HWCAP_SHA2 (1 << 6) /* FEAT_SHA256: the SHA256H family */

/* <linux/reboot.h>: the two magic words every reboot call carries (the
 * kernel rejects the call without them) and the one command Bedrock uses. */
#define LINUX_REBOOT_MAGIC1        0xfee1dead
#define LINUX_REBOOT_MAGIC2        672274793
#define LINUX_REBOOT_CMD_POWER_OFF 0x4321FEDC

/* IPv4 UDP, <linux/in.h>, <linux/socket.h>, <asm-generic/socket.h>. */
#define LINUX_AF_INET    2
#define LINUX_SOCK_DGRAM 2
#define LINUX_MSG_TRUNC  0x20
struct linux_sockaddr_in {
    uint16_t family, port;
    uint32_t ip;
    uint8_t  pad[8];
};
_Static_assert(sizeof(struct linux_sockaddr_in) == 16, "Linux sockaddr_in");

struct linux_timespec { /* struct __kernel_timespec, <linux/time_types.h> */
    int64_t sec;
    int64_t nsec;
};

struct linux_pollfd { /* struct pollfd, <asm-generic/poll.h> */
    int32_t fd;
    int16_t events; /* LINUX_POLLIN */
    int16_t revents;
};
#define LINUX_POLLIN  1 /* <asm-generic/poll.h> */
#define LINUX_POLLOUT 4 /* <asm-generic/poll.h> */

struct linux_itimerspec { /* struct __kernel_itimerspec, <linux/time_types.h> */
    struct linux_timespec interval;
    struct linux_timespec value;
};

/* struct epoll_event, <linux/eventpoll.h>: packed on x86-64 only, so on
 * arm64 the data word is naturally aligned and the struct is 16 bytes. */
struct linux_epoll_event {
    uint32_t events; /* LINUX_EPOLLIN and the rest */
    uint32_t pad;
    uint64_t data; /* whatever the registration said: a descriptor here */
};

struct linux_sched_param { /* <linux/sched/types.h> */
    int32_t priority;
};

/* struct rlimit64, <linux/resource.h>, and the one resource Bedrock asks about. */
struct linux_rlimit {
    uint64_t cur; /* the soft limit: what the kernel enforces */
    uint64_t max; /* the hard limit: the ceiling of the soft one */
};
#define LINUX_RLIMIT_NOFILE                                               \
    7 /* <asm-generic/resource.h>: open descriptors, one past the highest \
       */

_Static_assert(sizeof(struct linux_rlimit) == 16, "rlimit64 is 16 bytes");
_Static_assert(sizeof(struct linux_itimerspec) == 32, "itimerspec is 32 bytes");
_Static_assert(sizeof(struct linux_epoll_event) == 16, "epoll_event is 16 bytes on arm64");

/* The AArch64 Linux syscall convention: number in x8, arguments in x0..x5,
 * result in x0, nothing else clobbered. */
static inline int64_t linux_call6(
    int64_t nr, int64_t a0, int64_t a1, int64_t a2, int64_t a3, int64_t a4, int64_t a5) {
    register int64_t x8 __asm__("x8") = nr;
    register int64_t x0 __asm__("x0") = a0;
    register int64_t x1 __asm__("x1") = a1;
    register int64_t x2 __asm__("x2") = a2;
    register int64_t x3 __asm__("x3") = a3;
    register int64_t x4 __asm__("x4") = a4;
    register int64_t x5 __asm__("x5") = a5;
    __asm__ volatile(
        "svc #0"
        : "+r"(x0)
        : "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5), "r"(x8)
        : "memory", "cc");
    return x0;
}

static inline int64_t linux_openat(int64_t dirfd, const char* path, int64_t flags) {
    return linux_call6(LINUX_NR_openat, dirfd, (int64_t)(uintptr_t)path, flags, 0, 0, 0);
}

/* A file made anew at path, for writing, with mode: its descriptor. */
static inline int64_t linux_openat_create(const char* path, int64_t mode) {
    return linux_call6(
        LINUX_NR_openat,
        LINUX_AT_FDCWD,
        (int64_t)(uintptr_t)path,
        LINUX_O_WRONLY | LINUX_O_CREAT | LINUX_O_TRUNC | LINUX_O_CLOEXEC,
        mode,
        0,
        0);
}

static inline int64_t linux_close(int64_t fd) {
    return linux_call6(LINUX_NR_close, fd, 0, 0, 0, 0, 0);
}

/* dup3(2): newfd made a second descriptor of oldfd's file, closing what it
 * was; newfd, or -EBADF when it is at or past the limit of descriptors. */
static inline int64_t linux_dup3(int64_t oldfd, int64_t newfd, int64_t flags) {
    return linux_call6(LINUX_NR_dup3, oldfd, newfd, flags, 0, 0, 0);
}

static inline int64_t linux_lseek(int64_t fd, int64_t offset, int32_t whence) {
    return linux_call6(LINUX_NR_lseek, fd, offset, whence, 0, 0, 0);
}

static inline int64_t linux_read(int64_t fd, void* buf, uint64_t n) {
    return linux_call6(LINUX_NR_read, fd, (int64_t)(uintptr_t)buf, (int64_t)n, 0, 0, 0);
}

static inline int64_t linux_write(int64_t fd, const void* buf, uint64_t n) {
    return linux_call6(LINUX_NR_write, fd, (int64_t)(uintptr_t)buf, (int64_t)n, 0, 0, 0);
}

static inline int64_t linux_pread64(int64_t fd, void* buf, uint64_t n, uint64_t offset) {
    return linux_call6(
        LINUX_NR_pread64, fd, (int64_t)(uintptr_t)buf, (int64_t)n, (int64_t)offset, 0, 0);
}

static inline int64_t linux_pwrite64(int64_t fd, const void* buf, uint64_t n, uint64_t offset) {
    return linux_call6(
        LINUX_NR_pwrite64, fd, (int64_t)(uintptr_t)buf, (int64_t)n, (int64_t)offset, 0, 0);
}

/* Random bytes from the kernel's generator; blocks until it is seeded. */
static inline int64_t linux_getrandom(void* buf, uint64_t n) {
    return linux_call6(LINUX_NR_getrandom, (int64_t)(uintptr_t)buf, (int64_t)n, 0, 0, 0, 0);
}

static inline int64_t linux_fsync(int64_t fd) {
    return linux_call6(LINUX_NR_fsync, fd, 0, 0, 0, 0, 0);
}

static inline int64_t linux_ioctl(int64_t fd, uint64_t request, void* arg) {
    return linux_call6(LINUX_NR_ioctl, fd, (int64_t)request, (int64_t)(uintptr_t)arg, 0, 0, 0);
}

/* Returns the address (never negative for user mappings) or -errno. */
static inline int64_t linux_mmap(uint64_t len, int64_t prot, int64_t flags, int64_t fd) {
    return linux_call6(LINUX_NR_mmap, 0, (int64_t)len, prot, flags, fd, 0);
}

static inline int64_t linux_clock_gettime(int64_t clock, struct linux_timespec* ts) {
    return linux_call6(LINUX_NR_clock_gettime, clock, (int64_t)(uintptr_t)ts, 0, 0, 0, 0);
}

/* clock_settime(2): the clock steps to ts; CLOCK_REALTIME needs CAP_SYS_TIME,
 * which init has. */
static inline int64_t linux_clock_settime(int64_t clock, const struct linux_timespec* ts) {
    return linux_call6(LINUX_NR_clock_settime, clock, (int64_t)(uintptr_t)ts, 0, 0, 0, 0);
}

/* ppoll(2) with no signal mask: waits until a descriptor of fds has one of
 * its events, or for timeout; with no descriptors, a sleep. The count
 * ready, 0 at the timeout. */
static inline int64_t linux_ppoll(
    struct linux_pollfd* fds, uint64_t count, const struct linux_timespec* timeout) {
    return linux_call6(
        LINUX_NR_ppoll,
        (int64_t)(uintptr_t)fds,
        (int64_t)count,
        (int64_t)(uintptr_t)timeout,
        0,
        0,
        0);
}

/* mount(2): source, target, file system type, flags, type-specific data. */
static inline int64_t linux_mount(
    const char* source, const char* target, const char* fstype, uint64_t flags, const void* data) {
    return linux_call6(
        LINUX_NR_mount,
        (int64_t)(uintptr_t)source,
        (int64_t)(uintptr_t)target,
        (int64_t)(uintptr_t)fstype,
        (int64_t)flags,
        (int64_t)(uintptr_t)data,
        0);
}

/* epoll (docs/m4.md 2): the set, a descriptor added to it with what to
 * wait for and the data to report, and the wait for up to count events,
 * forever with timeout_ms -1; -EINTR when a signal cut it short. */
static inline int64_t linux_epoll_create1(int64_t flags) {
    return linux_call6(LINUX_NR_epoll_create1, flags, 0, 0, 0, 0, 0);
}

static inline int64_t linux_epoll_ctl(
    int64_t epfd, int64_t op, int64_t fd, const struct linux_epoll_event* ev) {
    return linux_call6(LINUX_NR_epoll_ctl, epfd, op, fd, (int64_t)(uintptr_t)ev, 0, 0);
}

static inline int64_t linux_epoll_pwait(
    int64_t epfd, struct linux_epoll_event* events, int64_t count, int64_t timeout_ms) {
    return linux_call6(
        LINUX_NR_epoll_pwait, epfd, (int64_t)(uintptr_t)events, count, timeout_ms, 0, 0);
}

/* A timer as a descriptor: readable, with an 8-byte count of expiries,
 * when it fires. timerfd_settime with flags 0 takes a relative time;
 * every field zero disarms it. */
static inline int64_t linux_timerfd_create(int64_t clock, int64_t flags) {
    return linux_call6(LINUX_NR_timerfd_create, clock, flags, 0, 0, 0, 0);
}

static inline int64_t linux_timerfd_settime(int64_t fd, const struct linux_itimerspec* its) {
    return linux_call6(LINUX_NR_timerfd_settime, fd, 0, (int64_t)(uintptr_t)its, 0, 0, 0);
}

/* The scheduler: the policy and priority of thread tid (0: the caller), and
 * the highest priority a policy has (99 for the real-time ones). */
static inline int64_t linux_sched_setscheduler(
    int64_t tid, int64_t policy, const struct linux_sched_param* param) {
    return linux_call6(
        LINUX_NR_sched_setscheduler, tid, policy, (int64_t)(uintptr_t)param, 0, 0, 0);
}

static inline int64_t linux_sched_get_priority_max(int64_t policy) {
    return linux_call6(LINUX_NR_sched_get_priority_max, policy, 0, 0, 0, 0, 0);
}

static inline int64_t linux_getpid(void) {
    return linux_call6(LINUX_NR_getpid, 0, 0, 0, 0, 0, 0);
}

/* prlimit64(2) on this process: its limit of a resource into *old when old
 * is not NULL, and set from *new when new is not NULL. Raising the hard
 * limit needs CAP_SYS_RESOURCE, -EPERM without; past the kernel's ceiling
 * for descriptors (fs.nr_open) it is -EPERM for anyone. */
static inline int64_t linux_prlimit(
    int64_t resource, const struct linux_rlimit* new, struct linux_rlimit* old) {
    return linux_call6(
        LINUX_NR_prlimit64, 0, resource, (int64_t)(uintptr_t)new, (int64_t)(uintptr_t)old, 0, 0);
}

/* A futex on word (docs/m3.md 1, 2). Wait: sleeps while *word == value;
 * 0 when woken, -EAGAIN when the word already differed, -EINTR on a
 * signal. Wake: wakes up to count sleepers; how many it woke. Private:
 * the word is this process's. */
static inline int64_t linux_futex_wait(volatile uint32_t* word, uint32_t value) {
    return linux_call6(
        LINUX_NR_futex,
        (int64_t)(uintptr_t)word,
        LINUX_FUTEX_WAIT | LINUX_FUTEX_PRIVATE,
        value,
        0,
        0,
        0);
}

/* The same wait, no later than until, a reading of CLOCK_MONOTONIC in ns:
 * -ETIMEDOUT when the clock reached it first. futex(2): FUTEX_WAIT's
 * timeout is relative and FUTEX_WAIT_BITSET's absolute, on CLOCK_MONOTONIC
 * without FUTEX_CLOCK_REALTIME (kernel/futex/syscalls.c,
 * futex_init_timeout), so that the time between reading the clock and
 * sleeping is not added to the sleep. A FUTEX_WAKE wakes a sleeper of any
 * bit set, which every bit is here. */
static inline int64_t linux_futex_wait_until(
    volatile uint32_t* word, uint32_t value, uint64_t until) {
    struct linux_timespec ts = { (int64_t)(until / 1000000000u), (int64_t)(until % 1000000000u) };
    return linux_call6(
        LINUX_NR_futex,
        (int64_t)(uintptr_t)word,
        LINUX_FUTEX_WAIT_BITSET | LINUX_FUTEX_PRIVATE,
        value,
        (int64_t)(uintptr_t)&ts,
        0,
        (int64_t)LINUX_FUTEX_BITSET_ANY);
}

static inline int64_t linux_futex_wake(volatile uint32_t* word, uint32_t count) {
    return linux_call6(
        LINUX_NR_futex,
        (int64_t)(uintptr_t)word,
        LINUX_FUTEX_WAKE | LINUX_FUTEX_PRIVATE,
        count,
        0,
        0,
        0);
}

static inline int64_t linux_munmap(void* addr, uint64_t len) {
    return linux_call6(LINUX_NR_munmap, (int64_t)(uintptr_t)addr, (int64_t)len, 0, 0, 0, 0);
}

/* mincore(2): one byte per host page, bit zero set when resident. */
static inline int64_t linux_mincore(const void* addr, uint64_t len, uint8_t* resident) {
    return linux_call6(LINUX_NR_mincore, (intptr_t)addr, (int64_t)len, (intptr_t)resident, 0, 0, 0);
}

/* Linux madvise(2). DONTNEED gives a private range's pages back.
 * COLLAPSE requests a contiguous transparent huge page for the GPU ring. */
static inline int64_t linux_madvise(void* addr, uint64_t len, int64_t advice) {
    return linux_call6(LINUX_NR_madvise, (int64_t)(uintptr_t)addr, (int64_t)len, advice, 0, 0, 0);
}

/* struct sigaction as the kernel takes it on arm64 (<asm-generic/signal.h>,
 * <uapi/asm-generic/signal-defs.h>): the handler, the flags, the restorer
 * (LINUX_SA_RESTORER: a stub that makes the rt_sigreturn call, bedrock/start.S),
 * and the mask of signals held while the handler runs. */
struct linux_sigaction {
    void (*handler)(int32_t);
    uint64_t flags;
    void (*restorer)(void);
    uint64_t mask;
};

static inline int64_t linux_rt_sigaction(int64_t sig, const struct linux_sigaction* act) {
    return linux_call6(
        LINUX_NR_rt_sigaction, sig, (int64_t)(uintptr_t)act, 0, sizeof(uint64_t), 0, 0);
}

/* Sends sig to thread tid of thread group tgid. */
static inline int64_t linux_tgkill(int64_t tgid, int64_t tid, int64_t sig) {
    return linux_call6(LINUX_NR_tgkill, tgid, tid, sig, 0, 0, 0);
}

/* bedrock/start.S: the rt_sigreturn call, the restorer of every handler. */

/* Ends the calling thread only; linux_exit_group below ends them all. */
static inline _Noreturn void linux_exit_thread(int64_t code) {
    (void)linux_call6(LINUX_NR_exit, code, 0, 0, 0, 0, 0);
    for (;;) {}
}

/* bedrock/start.S: clone with flags (the LINUX_CLONE_* above), a thread of this
 * process on stack_top (16-byte aligned) with TPIDR_EL0 = tls, running
 * fn(arg) and ending when fn returns. The thread's id, or -errno. */
int64_t linux_clone_thread(
    uint64_t flags, void* stack_top, uint64_t tls, void (*fn)(void*), void* arg);

/* Powers the machine off; returns only on failure, with -errno. */
static inline int64_t linux_reboot_power_off(void) {
    return linux_call6(
        LINUX_NR_reboot,
        LINUX_REBOOT_MAGIC1,
        LINUX_REBOOT_MAGIC2,
        LINUX_REBOOT_CMD_POWER_OFF,
        0,
        0,
        0);
}

/* execve(2): this process runs the program at path with argv and envp,
 * each NULL-terminated, every other thread ended; returns only on
 * failure, with -errno. Descriptors opened close-on-exec close. */
static inline int64_t linux_execve(
    const char* path, const char* const* argv, const char* const* envp) {
    return linux_call6(
        LINUX_NR_execve,
        (int64_t)(uintptr_t)path,
        (int64_t)(uintptr_t)argv,
        (int64_t)(uintptr_t)envp,
        0,
        0,
        0);
}

static inline _Noreturn void linux_exit_group(int64_t code) {
    (void)linux_call6(LINUX_NR_exit_group, code, 0, 0, 0, 0, 0);
    for (;;) {}
}

#endif /* BEDROCK_LINUX_H */
