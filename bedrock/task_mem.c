/* Bedrock sees the same shmem pages it grants to its cells. In its
 * single sparse file, a byte's offset is its address in Bedrock. An aligned mmap
 * reservation therefore identifies both a backing range and its lifetime. */
#include "cell/sys.h"
#include "linux/task-map.h"
#include "bedrock/linux.h"
#include "bedrock/gpu.h"
#include "bedrock/print.h"
#include "bedrock/bedrock.h"
#include "bedrock/vm.h"

_Static_assert(TASK_E_NOMEM == -LINUX_ENOMEM, "task_map's refusal for memory is the host's");

static int64_t  pages_fd = -1;
static uint64_t refuse_left;

static void report(const char* what, int64_t err) {
    print_str(BEDROCK_STDERR, "bedrock: ");
    print_str(BEDROCK_STDERR, what);
    print_str(BEDROCK_STDERR, " failed: errno ");
    print_i64(BEDROCK_STDERR, -err);
    print_str(BEDROCK_STDERR, "\n");
}

int64_t task_memory_init(void) {
    if (pages_fd != -1) {
        bedrock_die("cell memory initialized twice");
    }
    int64_t fd = linux_call6(
        279 /* memfd_create */,
        (intptr_t)"cell pages",
        0x11 /* MFD_CLOEXEC | MFD_EXEC */ | (gpu_local ? 2 /* MFD_ALLOW_SEALING */ : 0),
        0,
        0,
        0,
        0);
    if (fd < 0) {
        report("memfd_create for cell pages", fd);
        return fd;
    }
    /* The file has an offset for every address the 48-bit host can map.
     * Its holes consume no RAM. shmem accounts a page when it is allocated. */
    int64_t r = linux_call6(46 /* ftruncate */, fd, UINT64_C(1) << 48, 0, 0, 0, 0);
    if (r < 0) {
        report("size of the cell pages file", r);
        if (linux_close(fd) < 0) {
            bedrock_die("close of cell pages file after failed initialization");
        }
        return r;
    }
    pages_fd = fd;
    return 0;
}

int64_t task_memory_fd(void) {
    return pages_fd;
}

void vm_refuse_arm(uint64_t n) {
    refuse_left = n;
}

int vm_refuse(void) {
    if (refuse_left == 0) {
        return 0;
    }
    return --refuse_left == 0;
}

void vm_refusal_print(const struct vm_refusal* why) {
    report(why->call, why->err);
}

static void release(void* at, uint64_t size) {
    if (size && linux_munmap(at, size) < 0) {
        bedrock_die("munmap of Bedrock cell memory");
    }
}

static int64_t allocate(uint64_t size, uint8_t** host) {
    if (!size || size % SYS_MAP_ALIGN || size > (UINT64_C(1) << 48) - SYS_BLOCK_SIZE
        || pages_fd < 0)
    {
        bedrock_die("invalid Bedrock cell memory allocation");
    }
    uint64_t total = size + SYS_BLOCK_SIZE;
    int64_t  base = linux_mmap(total, 0, LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS, -1);
    if (base < 0) {
        return base;
    }
    uintptr_t addr = ((uintptr_t)base + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1);
    int64_t   mapped = linux_call6(
        LINUX_NR_mmap,
        addr,
        size,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_SHARED | 0x10 /* MAP_FIXED, our own reservation */ | LINUX_MAP_NORESERVE,
        pages_fd,
        addr);
    if (mapped != (int64_t)addr) {
        release((void*)(uintptr_t)base, total);
        if (mapped >= 0) {
            bedrock_die("fixed mapping of Bedrock cell memory moved");
        }
        return mapped;
    }
    uint64_t prefix = addr - (uintptr_t)base;
    release((void*)(uintptr_t)base, prefix);
    release((void*)(addr + size), SYS_BLOCK_SIZE - prefix);
    *host = (uint8_t*)addr;
    return 0;
}

int64_t vm_alloc_host(uint64_t size, uint8_t** host) {
    int64_t r = allocate(size, host);
    if (r < 0) {
        report("shared allocation for cells", r);
    }
    return r;
}

int64_t vm_extent_alloc(uint64_t size, uint8_t** host, uint8_t** mapping) {
    int64_t r = allocate(size, host);
    if (r == 0) {
        *mapping = *host;
    }
    return r;
}

int64_t vm_view(uint8_t* at, uint64_t size, const uint8_t* source) {
    if (!size || pages_fd < 0) {
        bedrock_die("invalid view of a cell's RAM");
    }
    if (source != NULL && vm_refuse()) {
        return -LINUX_ENOMEM;
    }
    const uint8_t* pages = source != NULL ? source : at;
    int64_t        mapped = linux_call6(
        LINUX_NR_mmap,
        (intptr_t)at,
        size,
        source != NULL ? LINUX_PROT_READ : LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_SHARED | 0x10 /* MAP_FIXED, over the slot's own mapping */ | LINUX_MAP_NORESERVE,
        pages_fd,
        (intptr_t)pages);
    if (mapped >= 0 && mapped != (int64_t)(uintptr_t)at) {
        bedrock_die("fixed view of a cell's RAM moved");
    }
    return mapped < 0 ? mapped : 0;
}

/* Arm ARM, "Concurrent modification and execution of instructions" and
 * the cache maintenance instructions: DC CVAU over the data, DSB ISH, IC
 * IVAU over it, DSB ISH, ISB; the sequence of Linux's
 * caches_clean_inval_pou. CTR_EL0 gives the smallest line of each cache
 * (DminLine, bits 19:16; IminLine, bits 3:0, log2 of words) and whether
 * a step is needed at all: IDC, bit 28, no clean for coherence; DIC, bit
 * 29, no invalidation. Linux lets EL0 read CTR_EL0 and run both
 * (SCTLR_EL1.UCT and UCI). Bound: size / the smaller line, each. */
void vm_code_sync(const uint8_t* at, uint64_t size) {
    uint64_t ctr;
    __asm__ volatile("mrs %0, ctr_el0" : "=r"(ctr));
    uintptr_t start = (uintptr_t)at;
    uintptr_t end = start + size;
    if (((ctr >> 28) & 1) == 0) {
        uint64_t line = UINT64_C(4) << ((ctr >> 16) & 0xf);
        for (uintptr_t p = start & ~(uintptr_t)(line - 1); p < end; p += line) {
            __asm__ volatile("dc cvau, %0" : : "r"(p) : "memory");
        }
    }
    __asm__ volatile("dsb ish" : : : "memory");
    if (((ctr >> 29) & 1) == 0) {
        uint64_t line = UINT64_C(4) << (ctr & 0xf);
        for (uintptr_t p = start & ~(uintptr_t)(line - 1); p < end; p += line) {
            __asm__ volatile("ic ivau, %0" : : "r"(p) : "memory");
        }
    }
    __asm__ volatile("dsb ish\n\tisb" : : : "memory");
}

/* CTR_EL0.L1Ip, bits 15:14: 3 is PIPT, where IC IVAU of one address
 * invalidates the line for all of them. 2 is VIPT, which Linux takes as
 * aliasing (arch/arm64/kernel/cpuinfo.c, ICACHEF_ALIASING) and for which
 * it invalidates the whole cache (IC IALLU), which EL0 cannot. */
bool vm_code_shareable(void) {
    uint64_t ctr;
    __asm__ volatile("mrs %0, ctr_el0" : "=r"(ctr));
    return ((ctr >> 14) & 3) == 3;
}

int64_t task_discard(uint8_t* at, uint64_t size) {
    return linux_call6(
        47 /* fallocate */, pages_fd, 3 /* PUNCH_HOLE | KEEP_SIZE */, (intptr_t)at, size, 0, 0);
}

void vm_extent_free(uint8_t* mapping, uint64_t size) {
    /* Delete the backing before releasing the virtual address. A concurrent
     * allocation may reuse it as soon as munmap returns. */
    if (task_discard(mapping, size) < 0) {
        bedrock_die("could not discard a released cell extent");
    }
    release(mapping, size);
}

int64_t vm_ram_alloc(uint64_t size, uint8_t** host, struct vm_refusal* why) {
    uint8_t* base = NULL;
    int64_t  r = vm_refuse() ? -LINUX_ENOMEM : allocate(size, &base);
    if (r < 0) {
        *why = (struct vm_refusal){ .part = VM_PART_RAM, .call = "mmap of a cell's RAM", .err = r };
        return -1;
    }
    *host = base;
    return 0;
}

int64_t task_map(int pidfd, uint64_t va, uint64_t size, const uint8_t* host, int prot) {
    struct garden_task_range r = { pidfd, (unsigned int)prot, va, size, (uintptr_t)host };
    int64_t                  result = linux_ioctl(pages_fd, GARDEN_TASK_MAP, &r);
    /* The task may have called exit before Bedrock saw it end. Its
     * mm vanished with it, so no grant remains for another cell to see. */
    return result == -3 /* ESRCH */ ? 1 : result;
}

int64_t task_unmap(int pidfd, uint64_t va, uint64_t size) {
    struct garden_task_range r = { .pidfd = pidfd, .addr = va, .size = size };
    int64_t                  result = linux_ioctl(pages_fd, GARDEN_TASK_UNMAP, &r);
    if (result < 0 && result != -3 /* ESRCH */) {
        /* A partial VMA split can need memory even on revoke. End the task
         * and wait for exit_mm before the caller can recycle the backing. */
        int64_t r = linux_call6(424 /* pidfd_send_signal */, pidfd, 9, 0, 0, 0, 0);
        if (r < 0 && r != -3) {
            bedrock_die("could not end a task after a failed revocation");
        }
        struct linux_pollfd ended = { .fd = pidfd, .events = LINUX_POLLIN };
        do {
            r = linux_ppoll(&ended, 1, NULL);
        } while (r == -LINUX_EINTR);
        if (r != 1 || !(ended.revents & (LINUX_POLLIN | 0x10 /* POLLHUP */))) {
            bedrock_die("could not confirm task exit after a failed revocation");
        }
    }
    return result == -3 /* ESRCH */ ? 0 : result;
}
