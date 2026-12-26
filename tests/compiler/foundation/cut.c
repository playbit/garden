/* Stop the VM at a real store barrier. The loader and launched Bedrock
 * are separate processes. Count only syncs before handoff to
 * Bedrock, or only the sync that would confirm the owner's result. */
#include "bedrock/bedrock.h"
#include "bedrock/linux.h"
#include "bedrock/print.h"
#include "bedrock/host.h"
#include "bedrock/store.h"

static uint32_t remaining;

void __real_boot_start(const char** envp, const char* self);
void __wrap_boot_start(const char** envp, const char* self) {
    __real_boot_start(envp, self);
    for (uint32_t i = 0; i < 64 && envp[i]; i++) {
        const char* p = envp[i];
        if (p[0] == 'c' && p[1] == 'u' && p[2] == 't' && p[3] == '=' && p[4] >= '1' && p[4] <= '9'
            && !p[5])
            remaining = (uint32_t)(p[4] - '0');
    }
}

void __real_boot_confirm_foundation(void);
void __wrap_boot_confirm_foundation(void) {
    (void)store_flush();
    __atomic_store_n(&remaining, 1, __ATOMIC_RELEASE);
    __real_boot_confirm_foundation();
}

void __real_ostore_host_sync(void* dev);
void __wrap_ostore_host_sync(void* dev) {
    __real_ostore_host_sync(dev);
    if (__atomic_load_n(&remaining, __ATOMIC_ACQUIRE)
        && __atomic_sub_fetch(&remaining, 1, __ATOMIC_ACQ_REL) == 0)
    {
        print_str(BEDROCK_STDERR, "foundation: cut at store barrier\n");
        (void)linux_reboot_power_off();
        linux_exit_group(1);
    }
}
