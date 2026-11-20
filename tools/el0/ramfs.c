/* The EL0 backend's shared ramfs pool. Link sv with --wrap=room_present
 * and compile its space.c with pages.h. KVM uses its anonymous pool. */
#include "cell/sys.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/room.h"
#include "sv/sv.h"

/* A child's write fills a file page even when sv's own mapping has no PTE.
 * Linux mincore consults the page cache for a missing file PTE. A written
 * ramfs page stays in RAM until its backing file is shortened or removed.
 * This inference is specific to ramfs; an evictable file can have data on
 * disk even when mincore would report none. */
void __wrap_room_present(const uint8_t* at, uint64_t size, uint64_t* present) {
    uint8_t  resident[SYS_BLOCK_SIZE / SYS_PAGE_SIZE];
    uint64_t host = room_page();
    if (!sv_locked() || !size || size > SYS_BLOCK_SIZE || size % host || (uintptr_t)at % host) {
        sv_die("bug: shared ramfs pages outside a block or without the supervisor lock");
    }
    if (linux_mincore(at, size, resident) < 0) {
        sv_die("cannot read the residency of the shared ramfs pool");
    }
    uint64_t count = size / host;
    memset(present, 0, (count + 63) / 64 * sizeof present[0]);
    for (uint64_t i = 0; i < count; i++) {
        present[i / 64] |= (uint64_t)(resident[i] & 1) << (i % 64);
    }
}

/* MADV_DONTNEED on ramfs drops translations while the file retains the
 * bytes. Before reusing a small unit, zero every resident host page. The
 * cleared pages remain allocated in the file; holes stay holes. */
int64_t el0_pool_madvise(void* at, uint64_t size, int64_t advice) {
    if (advice != LINUX_MADV_DONTNEED) {
        return linux_madvise(at, size, advice);
    }
    uint64_t present[SYS_BLOCK_SIZE / SYS_PAGE_SIZE / 64];
    __wrap_room_present(at, size, present);
    uint64_t host = room_page();
    for (uint64_t i = 0; i < size / host; i++) {
        if ((present[i / 64] >> (i % 64)) & 1) {
            memset((uint8_t*)at + i * host, 0, host);
        }
    }
    return 0;
}
