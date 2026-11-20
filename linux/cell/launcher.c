/* The kernel starts this fixed, statically linked ELF. Nothing supplied by
 * the app runs before strict seccomp, including during signal setup. */
#include "cell/sys.h"
#include "cell/task.h"
#include "sv/linux.h"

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
        || linux_call6(436 /* close_range */, 0, TASK_COMMAND_FD - 1, 0, 0, 0, 0) < 0
        || linux_call6(436, TASK_RESPONSE_FD + 1, UINT32_MAX, 0, 0, 0, 0) < 0
        || linux_call6(277 /* seccomp, SET_MODE_STRICT */, 0, 0, 0, 0, 0, 0) < 0)
    {
        linux_exit_thread(1);
    }
    uint8_t msg = TASK_SEALED;
    if (linux_write(TASK_RESPONSE_FD, &msg, 1) != 1 || linux_read(TASK_COMMAND_FD, &msg, 1) != 1
        || msg != TASK_RESUME)
    {
        linux_exit_thread(1);
    }
    void (*start)(const struct sys_boot_info*) = (void*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    start((const struct sys_boot_info*)(uintptr_t)SYS_BOOT_INFO_IPA);
    linux_exit_thread(1);
}
