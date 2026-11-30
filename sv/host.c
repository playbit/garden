/* The Linux host operations private to the supervisor core. The shell
 * supplies the rest of sv/host.h in the modules that own them. */
#include "sv/host.h"
#include "sv/linux.h"

int64_t host_reserve(uint64_t size) {
    return linux_mmap(
        size,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS | LINUX_MAP_NORESERVE,
        -1);
}

int64_t host_discard(void* addr, uint64_t size) {
    return linux_madvise(addr, size, LINUX_MADV_DONTNEED);
}

_Noreturn void host_exit_group(int64_t code) {
    linux_exit_group(code);
}
