/* Used only when compiling sv/space.c for the process-cell experiment.
 * MADV_DONTNEED drops private anonymous bytes on the KVM backend. On the
 * ramfs mapping it drops PTEs but leaves the file's bytes intact. */
#include "sv/linux.h"

int64_t el0_pool_madvise(void* addr, uint64_t size, int64_t advice);
#define linux_madvise el0_pool_madvise
