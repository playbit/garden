/* The Pi trial has only a RAM disk. Run the same sequence of fresh PID 1
 * images in one kernel. A cold reset loses this disk. The Mac test also
 * boots each image on a separate kernel with a persistent disk. */
#include "bedrock/linux.h"

static int64_t advance(int64_t status);

#define linux_reboot_power_off() advance(code)
#include "bedrock/main.c"
#undef linux_reboot_power_off

static uint64_t step;
static bool     pi;

void __real_boot_start(const char** envp, const char* self);

void __wrap_boot_start(const char** envp, const char* self) {
    __real_boot_start(envp, self);
    pi = env_value(envp, "store=") != NULL;
    const char* phase = env_value(envp, "phase=");
    if (phase)
        step = parse_u64(phase, "phase");
    boot_self(auxv_get(envp, LINUX_AT_HWCAP));
#ifdef FAILED_TRIAL
    bedrock_die("trial failure before first cell");
#endif
}

static int64_t advance(int64_t status) {
    /* The first boot installs the records. Remove that one-time input
     * before the trial, then exercise both failures and the retained seed. */
    static const char* const phases[] = { "phase=1", "phase=2", "phase=3", "phase=4" };
    static const int64_t     expected[] = { 0, 0, BEDROCK_EXIT_BEDROCK_ERROR, 42 };
    if (step < 4 && status == expected[step]) {
        if (!step
            && linux_call6(
                   35 /* asm-generic/unistd.h: unlinkat */,
                   LINUX_AT_FDCWD,
                   (intptr_t)"/system-assets",
                   0,
                   0,
                   0,
                   0)
                   < 0)
            goto stop;
        const char* next = step == 1 ? "/failed" : "/init";
        const char* env[] = {
            "restart=1",
            phases[step],
            step == 3 ? "first=1" : "first=0",
            pi ? "store=/dev/ram0" : NULL,
            NULL
        };
        const char* argv[] = { next, "/seed", "/owner", NULL };
        if (step != 3) {
            argv[1] = "/owner";
            argv[2] = NULL;
        }
        struct linux_sched_param param = { .priority = 0 };
        if (linux_sched_setscheduler(0, LINUX_SCHED_OTHER, &param) >= 0)
            linux_execve(next, argv, env);
        print_str(2, "foundation: restart failed\n");
    }
stop:
    if (pi)
        return linux_call6(
            LINUX_NR_reboot,
            LINUX_REBOOT_MAGIC1,
            LINUX_REBOOT_MAGIC2,
            0x01234567 /* LINUX_REBOOT_CMD_RESTART */,
            0,
            0,
            0);
    return linux_reboot_power_off();
}
