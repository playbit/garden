/* sv/linux.h: raw aarch64 Linux system calls and the few constants sv needs.
 *
 * Everything here mirrors the Linux UAPI header named next to it; nothing is
 * included from the host. Interfaces are not code (AGENTS.md section 1).
 * Every call returns the kernel's result: >= 0 on success, -errno on error.
 */
#ifndef SV_LINUX_H
#define SV_LINUX_H

#include <stdint.h>

/* <asm-generic/unistd.h>: the arm64 system call numbers. */
#define LINUX_NR_ioctl          29
#define LINUX_NR_mount          40
#define LINUX_NR_openat         56
#define LINUX_NR_read           63
#define LINUX_NR_write          64
#define LINUX_NR_pread64        67
#define LINUX_NR_pwrite64       68
#define LINUX_NR_fsync          82
#define LINUX_NR_exit           93
#define LINUX_NR_exit_group     94
#define LINUX_NR_futex          98
#define LINUX_NR_timer_create   107
#define LINUX_NR_timer_settime  110
#define LINUX_NR_clock_gettime  113
#define LINUX_NR_rt_sigsuspend  133
#define LINUX_NR_rt_sigaction   134
#define LINUX_NR_rt_sigprocmask 135
#define LINUX_NR_reboot         142
#define LINUX_NR_getpid         172
#define LINUX_NR_clone          220 /* sv/start.S, linux_clone_thread */
#define LINUX_NR_mmap           222
#define LINUX_NR_getrandom      278

#define LINUX_AT_FDCWD        (-100)  /* <linux/fcntl.h> */
#define LINUX_O_RDONLY        0       /* <asm-generic/fcntl.h> */
#define LINUX_O_RDWR          2       /* <asm-generic/fcntl.h> */
#define LINUX_O_CLOEXEC       0x80000 /* <asm-generic/fcntl.h>, 02000000 octal */
#define LINUX_PROT_READ       1       /* <asm-generic/mman-common.h> */
#define LINUX_PROT_WRITE      2       /* <asm-generic/mman-common.h> */
#define LINUX_MAP_SHARED      1       /* <linux/mman.h> */
#define LINUX_MAP_PRIVATE     2       /* <linux/mman.h> */
#define LINUX_MAP_ANONYMOUS   0x20    /* <asm-generic/mman-common.h> */
#define LINUX_MAP_FIXED       0x10    /* <asm-generic/mman-common.h>: exactly at addr */
#define LINUX_CLOCK_MONOTONIC 1       /* <linux/time.h> */
#define LINUX_SIGALRM         14      /* <asm-generic/signal.h> */
#define LINUX_SIGEV_SIGNAL    0       /* <asm-generic/siginfo.h>: notify by signal */
#define LINUX_SIG_BLOCK       0       /* <asm-generic/signal-defs.h>: rt_sigprocmask's how */
#define LINUX_FUTEX_WAIT      0       /* <linux/futex.h> */
#define LINUX_FUTEX_WAKE      1       /* <linux/futex.h> */
#define LINUX_FUTEX_PRIVATE   128     /* <linux/futex.h>: FUTEX_PRIVATE_FLAG, this process only */
#define LINUX_CLONE_VM        0x100   /* <linux/sched.h>: the flags that make a thread */
#define LINUX_CLONE_FS        0x200
#define LINUX_CLONE_FILES     0x400
#define LINUX_CLONE_SIGHAND   0x800
#define LINUX_CLONE_THREAD    0x10000
#define LINUX_CLONE_SYSVSEM   0x40000
#define LINUX_CLONE_SETTLS    0x80000 /* TPIDR_EL0 of the child = the tls argument */
#define LINUX_ENOENT          2       /* <asm-generic/errno-base.h> */
#define LINUX_EINTR           4       /* <asm-generic/errno-base.h> */
#define LINUX_ENOEXEC         8       /* <asm-generic/errno-base.h> */
#define LINUX_EFAULT          14      /* <asm-generic/errno-base.h> */
#define LINUX_ENOSYS          38      /* <asm-generic/errno.h> */
/* <linux/fs.h>: _IOR(0x12, 114, size_t), a block device's size in bytes. */
#define LINUX_BLKGETSIZE64 0x80081272
/* The auxiliary vector after envp's NULL: (type, value) pairs ending at
 * AT_NULL. <linux/auxvec.h>, and <asm/hwcap.h> for the HWCAP bits. */
#define LINUX_AT_NULL    0
#define LINUX_AT_HWCAP   16
#define LINUX_HWCAP_SHA2 (1 << 6) /* FEAT_SHA256: the SHA256H family */

/* <linux/reboot.h>: the two magic words every reboot call carries (the
 * kernel rejects the call without them) and the one command sv uses. */
#define LINUX_REBOOT_MAGIC1        0xfee1dead
#define LINUX_REBOOT_MAGIC2        672274793
#define LINUX_REBOOT_CMD_POWER_OFF 0x4321FEDC

struct linux_timespec { /* struct __kernel_timespec, <linux/time_types.h> */
    int64_t sec;
    int64_t nsec;
};

struct linux_itimerspec { /* struct __kernel_itimerspec, <linux/time_types.h> */
    struct linux_timespec interval;
    struct linux_timespec value;
};

/* struct sigaction, <asm-generic/signal.h>. arm64 defines SA_RESTORER, so
 * the restorer field is present; with the flag clear the kernel returns
 * from the handler through its own vDSO trampoline. The mask is one 64-bit
 * word (_NSIG 64), and that is the sigsetsize rt_sigaction takes. */
struct linux_sigaction {
    void (*handler)(int);
    uint64_t flags;
    void (*restorer)(void);
    uint64_t mask;
};

struct linux_sigevent { /* sigevent_t, <asm-generic/siginfo.h>: 64 bytes */
    uint64_t value;     /* sigval_t */
    int32_t  signo;
    int32_t  notify;  /* LINUX_SIGEV_* */
    int32_t  pad[12]; /* the thread and thread-id members, unused */
};

_Static_assert(sizeof(struct linux_sigaction) == 32, "sigaction is 32 bytes on arm64");
_Static_assert(sizeof(struct linux_sigevent) == 64, "sigevent is 64 bytes");
_Static_assert(sizeof(struct linux_itimerspec) == 32, "itimerspec is 32 bytes");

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

/* mmap with every argument: at addr (exactly there with LINUX_MAP_FIXED,
 * over whatever was mapped) and from offset into fd. */
static inline int64_t linux_mmap_at(
    uint64_t addr, uint64_t len, int64_t prot, int64_t flags, int64_t fd, uint64_t offset) {
    return linux_call6(
        LINUX_NR_mmap, (int64_t)addr, (int64_t)len, prot, flags, fd, (int64_t)offset);
}

static inline int64_t linux_clock_gettime(int64_t clock, struct linux_timespec* ts) {
    return linux_call6(LINUX_NR_clock_gettime, clock, (int64_t)(uintptr_t)ts, 0, 0, 0, 0);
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

/* Installs act for sig; the old action is not wanted. */
static inline int64_t linux_rt_sigaction(int64_t sig, const struct linux_sigaction* act) {
    return linux_call6(
        LINUX_NR_rt_sigaction, sig, (int64_t)(uintptr_t)act, 0, sizeof(uint64_t), 0, 0);
}

/* A per-process timer on clock, notifying as ev says; its id is written at id. */
static inline int64_t linux_timer_create(int64_t clock, struct linux_sigevent* ev, int32_t* id) {
    return linux_call6(
        LINUX_NR_timer_create, clock, (int64_t)(uintptr_t)ev, (int64_t)(uintptr_t)id, 0, 0, 0);
}

/* Arms timer id with relative times; the old setting is not wanted. */
static inline int64_t linux_timer_settime(int32_t id, const struct linux_itimerspec* its) {
    return linux_call6(LINUX_NR_timer_settime, id, 0, (int64_t)(uintptr_t)its, 0, 0, 0);
}

static inline int64_t linux_getpid(void) {
    return linux_call6(LINUX_NR_getpid, 0, 0, 0, 0, 0, 0);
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

/* The calling thread's signal mask: one 64-bit word, bit sig - 1, which is
 * the sigsetsize 8 both calls take (_NSIG 64). rt_sigsuspend sleeps with
 * mask as the thread's mask until a handled signal arrives: -EINTR. */
static inline int64_t linux_rt_sigprocmask(int64_t how, const uint64_t* set, uint64_t* old) {
    return linux_call6(
        LINUX_NR_rt_sigprocmask, how, (int64_t)(uintptr_t)set, (int64_t)(uintptr_t)old, 8, 0, 0);
}

static inline int64_t linux_rt_sigsuspend(const uint64_t* mask) {
    return linux_call6(LINUX_NR_rt_sigsuspend, (int64_t)(uintptr_t)mask, 8, 0, 0, 0, 0);
}

/* Ends the calling thread only; linux_exit_group below ends them all. */
static inline _Noreturn void linux_exit_thread(int64_t code) {
    (void)linux_call6(LINUX_NR_exit, code, 0, 0, 0, 0, 0);
    for (;;) {}
}

/* sv/start.S: clone with flags (the LINUX_CLONE_* above), a thread of this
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

static inline _Noreturn void linux_exit_group(int64_t code) {
    (void)linux_call6(LINUX_NR_exit_group, code, 0, 0, 0, 0, 0);
    for (;;) {}
}

#endif /* SV_LINUX_H */
