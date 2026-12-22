/* Only the exported ring is visible here. Linux UAPI linux/dma-buf.h,
 * linux/udmabuf.h: a shared CPU mapping of Bedrock's pinned shmem range.
 * The service keeps this mapping for the life of the process. */
#include "bedrock/linux.h"
#include "cell/gpu.h"
#include <node_api.h>

NAPI_MODULE_INIT() {
    (void)exports;
    int64_t at = linux_mmap(GPU_RING_SIZE, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_SHARED, 4);
    napi_value ring;
    if (linux_close(4) < 0 || at < 0
        || napi_create_external_arraybuffer(
               env, (void*)(uintptr_t)at, GPU_RING_SIZE, NULL, NULL, &ring)
               != napi_ok)
        napi_fatal_error("gpu", NAPI_AUTO_LENGTH, "cannot map the ring", NAPI_AUTO_LENGTH);
    return ring;
}
