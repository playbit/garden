/* The sequential host of the capability test. The room admits memory
 * and reports it resident. Only the share can run out. Extents can go
 * back immediately while there is only this thread. */
#define _DEFAULT_SOURCE  1
#define _DARWIN_C_SOURCE 1
#include "sv/cap.h"
#include "sv/host.h"

#include <assert.h>
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

void print_str(int64_t fd, const char* s) {
    assert(fd == SV_STDERR);
    fputs(s, stderr);
}

void print_u64(int64_t fd, uint64_t v) {
    assert(fd == SV_STDERR);
    fprintf(stderr, "%" PRIu64, v);
}

_Noreturn void host_exit_group(int64_t code) {
    exit((int)code);
}

int64_t host_reserve(uint64_t size) {
    void* p = mmap(
        NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    return p == MAP_FAILED ? -errno : (int64_t)(uintptr_t)p;
}

int64_t host_discard(void* at, uint64_t size) {
    void* p = mmap(
        at,
        size,
        PROT_READ | PROT_WRITE,
        MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE | MAP_FIXED,
        -1,
        0);
    return p == MAP_FAILED ? -errno : 0;
}

uint64_t room_page(void) {
    long page = sysconf(_SC_PAGESIZE);
    assert(page > 0);
    return (uint64_t)page;
}

uint64_t room_shared_absent(const uint8_t* at, uint64_t size) {
    (void)at;
    (void)size;
    return 0;
}

int room_has(uint64_t bytes, enum room_use use) {
    (void)bytes;
    assert(use == ROOM_MEMORY);
    return 1;
}

int64_t vm_alloc_host(uint64_t size, uint8_t** host) {
    int64_t p = host_reserve(size + SYS_BLOCK_SIZE);
    if (p < 0)
        return p;
    uintptr_t base = (uintptr_t)p;
    uintptr_t at = (base + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1);
    if (at != base && munmap((void*)base, at - base) < 0)
        abort();
    if (munmap((void*)(at + size), SYS_BLOCK_SIZE - (at - base)) < 0)
        abort();
    *host = (uint8_t*)at;
    return 0;
}

int64_t vm_extent_alloc(uint64_t size, uint8_t** host, uint8_t** mapping) {
    int64_t err = vm_alloc_host(size, host);
    if (err == 0)
        *mapping = *host;
    return err;
}

void sv_unmap_later(uint8_t* mapping, uint64_t size) {
    if (munmap(mapping, size) < 0)
        abort();
}

int64_t task_discard(uint8_t* at, uint64_t size) {
    return host_discard(at, size);
}

int sv_locked(void) {
    return 1;
}

bool cell_share_fits(const struct share* share, uint64_t limit, uint64_t bytes) {
    return bytes <= limit && share_held(share) <= limit - bytes;
}
