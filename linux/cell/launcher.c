/* The kernel starts this fixed, statically linked ELF. Nothing supplied by
 * the app runs before its seccomp filter, including during signal setup. */
#include "cell/sys.h"
#include "cell/task.h"
#include "bedrock/linux.h"

extern void linux_sigreturn(void);

struct signal_machine {
    uint64_t fault, x[31], sp, pc, pstate;
    _Alignas(16) uint8_t records[4096];
};
struct signal_context {
    uint64_t              flags, link, stack[3];
    uint8_t               mask[128];
    struct signal_machine machine;
};

/* Linux arm64 UAPI asm/sigcontext.h: a sequence of aligned records after
 * the registers. Arm ARM 'ISS encoding for an exception from a Data Abort'
 * describes the read/write bit of the supplied ESR. Linux arm64's debug
 * trap reports SIGTRAP/TRAP_BRKPT without updating the saved ESR, which
 * can still describe a previous page fault. */
static uint64_t syndrome(const struct signal_machine* m, int sig, int code) {
    if (sig == 5 /* SIGTRAP */) {
        return code == 1 /* TRAP_BRKPT */ ? UINT64_C(0xf2000000) : 0;
    }
    for (uint32_t i = 0; i + 16 <= sizeof m->records;) {
        const uint32_t* h = (const uint32_t*)(const void*)&m->records[i];
        if (h[1] < 16 || (h[1] & 15) || h[1] > sizeof m->records - i) {
            break;
        }
        if (h[0] == 0x45535201 && h[1] == 16) {
            return ((const uint64_t*)(const void*)h)[1];
        }
        i += h[1];
    }
    return 0;
}

static void fault(int sig, const int* info, const struct signal_context* ctx) {
    const struct signal_machine* m = &ctx->machine;
    struct sys_fault f = { .elr = m->pc, .far = m->fault, .spsr = m->pstate, .sp = m->sp };
    f.esr = syndrome(m, sig, info[2]);
    for (uint32_t i = 0; i < 31; i++) {
        f.x[i] = m->x[i];
    }
    void (*entry)(struct sys_fault*) = (void*)(uintptr_t)(SYS_CELL_ENTRY_IPA + SYS_BINARY_FAULT);
    entry(&f);
}

static int install_signals(void) {
    static _Alignas(16) uint8_t signal_stack[64 * 1024];
    /* Linux UAPI stack_t and kernel sigaction on arm64. The restorer stays
     * mapped after removing vDSO. SA_ONSTACK also handles a bad app SP. */
    struct {
        void*    sp;
        int32_t  flags, pad;
        uint64_t size;
    } stack = { signal_stack, 0, 0, sizeof signal_stack };
    if (linux_call6(132 /* sigaltstack */, (intptr_t)&stack, 0, 0, 0, 0, 0) < 0) {
        return 0;
    }
    struct {
        void (*handler)(int, const int*, const struct signal_context*);
        uint64_t flags, restorer, mask;
    } act = { fault, 4 | 0x08000000 | LINUX_SA_RESTORER, (uintptr_t)linux_sigreturn, 0 };
    const int signals[] = { 4, 5, 7, 8, 11 }; /* ILL, TRAP, BUS, FPE, SEGV */
    for (uint32_t i = 0; i < sizeof signals / sizeof signals[0]; i++) {
        if (linux_call6(LINUX_NR_rt_sigaction, signals[i], (intptr_t)&act, 0, 8, 0, 0) < 0) {
            return 0;
        }
    }
    return 1;
}

/* Linux UAPI linux/filter.h (classic BPF) and linux/seccomp.h. The filter
 * allows exit, rt_sigreturn, close, a write to the seal's pipe, and the
 * cell's one call to Bedrock, which it sends to the listener
 * (SECCOMP_RET_USER_NOTIF) instead of to Linux. Any other call ends the
 * process. close lets the launcher drop its copy of the listener once Bedrock
 * holds one; a cell can close only what it holds, and after that it holds
 * nothing but the seal's pipe. struct seccomp_data: nr at 0, arch at 4,
 * args[0] at 16 (its low word, an fd, on little-endian arm64). */
struct sock_filter {
    uint16_t code;
    uint8_t  jt, jf;
    uint32_t k;
};
#define BPF_LD_ABS(off)  { 0x20, 0, 0, (off) }   /* BPF_LD | BPF_W | BPF_ABS */
#define BPF_JEQ(k, t, f) { 0x15, (t), (f), (k) } /* BPF_JMP | BPF_JEQ | BPF_K */
#define BPF_RET(k)       { 0x06, 0, 0, (k) }     /* BPF_RET | BPF_K */
static const struct sock_filter cell_filter[] = {
    /* 0 */ BPF_LD_ABS(4),
    /* 1 */ BPF_JEQ(0xc00000b7u /* AUDIT_ARCH_AARCH64 */, 0, 8),
    /* 2 */ BPF_LD_ABS(0),
    /* 3 */ BPF_JEQ(TASK_CALL, 7, 0),
    /* 4 */ BPF_JEQ(93 /* exit */, 7, 0),
    /* 5 */ BPF_JEQ(139 /* rt_sigreturn */, 6, 0),
    /* 6 */ BPF_JEQ(57 /* close */, 5, 0),
    /* 7 */ BPF_JEQ(64 /* write */, 0, 2),
    /* 8 */ BPF_LD_ABS(16),
    /* 9 */ BPF_JEQ(TASK_SEAL_FD, 2, 0),
    /* 10 */ BPF_RET(0x80000000u /* SECCOMP_RET_KILL_PROCESS */),
    /* 11 */ BPF_RET(0x7fc00000u /* SECCOMP_RET_USER_NOTIF */),
    /* 12 */ BPF_RET(0x7fff0000u /* SECCOMP_RET_ALLOW */),
};

/* Every descriptor but the seal's pipe is closed, so the listener the
 * filter makes is TASK_LISTENER_FD, where Bedrock takes it (pidfd_getfd). With
 * WAIT_KILLABLE_RECV, a call Bedrock has received is held until Bedrock answers it:
 * only a fatal signal ends the wait (Linux 5.19). Without it, any signal
 * with a handler, or a stop, would take the call back while Bedrock drains the
 * ring. A call Bedrock has not received yet is still taken back by a kick's
 * SIGSTOP and made again after SIGCONT. */
static int seal(void) {
    const struct {
        uint16_t                  len;
        const struct sock_filter* filter;
    } prog = { sizeof cell_filter / sizeof cell_filter[0], cell_filter };
    return linux_call6(167 /* prctl */, 38 /* PR_SET_NO_NEW_PRIVS */, 1, 0, 0, 0, 0) == 0
        && linux_call6(
               277 /* seccomp */,
               1 /* SECCOMP_SET_MODE_FILTER */,
               8 | 32 /* SECCOMP_FILTER_FLAG_NEW_LISTENER | _WAIT_KILLABLE_RECV */,
               (intptr_t)&prog,
               0,
               0,
               0)
               == TASK_LISTENER_FD;
}

_Noreturn void launch(uintptr_t linux_sp) {
    const struct linux_sched_param ordinary = { 0 };
    const uint64_t                 unblocked = 0;
    if (linux_call6(
            135 /* rt_sigprocmask */,
            2 /* SIG_SETMASK */,
            (intptr_t)&unblocked,
            0,
            sizeof unblocked,
            0,
            0)
            < 0
        || linux_sched_setscheduler(0, 0, &ordinary) < 0 || linux_sp < SYS_HEAP_VA
        || linux_sp >= UINT64_C(1) << 48 || !install_signals()
        || linux_munmap((void*)(uintptr_t)SYS_HEAP_VA, SYS_HEAP_VA) < 0
        || linux_call6(436 /* close_range */, 0, TASK_SEAL_FD - 1, 0, 0, 0, 0) < 0
        || linux_call6(436, TASK_SEAL_FD + 1, UINT32_MAX, 0, 0, 0, 0) < 0 || !seal())
    {
        linux_exit_thread(1);
    }
    /* Bedrock takes the listener once the byte is read, then answers this call
     * when the app's RAM is in place. The answer means Bedrock holds its own
     * copy of the listener, so the cell's copy can go. */
    const uint8_t msg = TASK_SEALED;
    if (linux_write(TASK_SEAL_FD, &msg, 1) != 1
        || linux_call6(TASK_CALL, TASK_SEALED, 0, 0, 0, 0, 0) != TASK_RESUME
        || linux_close(TASK_LISTENER_FD) != 0)
    {
        linux_exit_thread(1);
    }
    void (*start)(const struct sys_boot_info*) = (void*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    start((const struct sys_boot_info*)(uintptr_t)SYS_BOOT_INFO_IPA);
    linux_exit_thread(1);
}
