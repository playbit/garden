/* The supervisor sees the same shmem pages it grants to its cells. In its
 * single sparse file, a byte's offset is its address in sv. An aligned mmap
 * reservation therefore identifies both a backing range and its lifetime. */
#include "cell/sys.h"
#include "linux/task-map.h"
#include "sv/linux.h"
#include "sv/print.h"
#include "sv/sv.h"
#include "sv/vm.h"

static int64_t  pages_fd = -1;
static uint64_t refuse_left;

static void report(const char* what, int64_t err) {
    print_str(SV_STDERR, "sv: ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, " failed: errno ");
    print_i64(SV_STDERR, -err);
    print_str(SV_STDERR, "\n");
}

int64_t task_memory_init(void) {
    if (pages_fd != -1) {
        sv_die("cell memory initialized twice");
    }
    int64_t fd = linux_call6(
        279 /* memfd_create */,
        (intptr_t)"cell pages",
        0x11 /* MFD_CLOEXEC | MFD_EXEC */,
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
            sv_die("close of cell pages file after failed initialization");
        }
        return r;
    }
    pages_fd = fd;
    return 0;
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
        sv_die("munmap of supervisor cell memory");
    }
}

static int64_t allocate(uint64_t size, uint8_t** host) {
    if (!size || size % SYS_MAP_ALIGN || size > (UINT64_C(1) << 48) - SYS_BLOCK_SIZE
        || pages_fd < 0)
    {
        sv_die("invalid supervisor cell memory allocation");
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
            sv_die("fixed mapping of supervisor cell memory moved");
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

int64_t task_discard(uint8_t* at, uint64_t size) {
    return linux_call6(
        47 /* fallocate */, pages_fd, 3 /* PUNCH_HOLE | KEEP_SIZE */, (intptr_t)at, size, 0, 0);
}

void vm_extent_free(uint8_t* mapping, uint64_t size) {
    /* Delete the backing before releasing the virtual address. A concurrent
     * allocation may reuse it as soon as munmap returns. */
    if (task_discard(mapping, size) < 0) {
        sv_die("could not discard a released cell extent");
    }
    release(mapping, size);
}

int64_t vm_ram_alloc(
    uint64_t           size,
    uint64_t           small_head,
    uint64_t           small_tail,
    uint8_t**          host,
    struct vm_refusal* why) {
    if ((small_head == 0) != (small_tail == 0) || small_head % SYS_BLOCK_SIZE
        || small_tail % SYS_BLOCK_SIZE || small_head > size || small_tail > size - small_head)
    {
        sv_die("invalid small-page cell RAM regions");
    }
    uint8_t*    base = NULL;
    const char* call = "mmap of a cell's RAM";
    int64_t     r = vm_refuse() ? -LINUX_ENOMEM : allocate(size, &base);
    if (r == 0 && small_head) {
        call = "small pages at the start of a cell's RAM";
        r = vm_refuse() ? -LINUX_ENOMEM : linux_madvise(base, small_head, LINUX_MADV_NOHUGEPAGE);
        if (r == 0) {
            call = "small pages at the end of a cell's RAM";
            r = vm_refuse()
                  ? -LINUX_ENOMEM
                  : linux_madvise(base + size - small_tail, small_tail, LINUX_MADV_NOHUGEPAGE);
        }
    }
    if (r < 0) {
        if (base) {
            release(base, size); /* No page of the fresh slot has been touched. */
        }
        *why = (struct vm_refusal){ .part = VM_PART_RAM, .call = call, .err = r };
        return -1;
    }
    *host = base;
    return 0;
}

int64_t task_map(int pidfd, uint64_t va, uint64_t size, const uint8_t* host, int prot) {
    struct garden_task_range r = { pidfd, (unsigned int)prot, va, size, (uintptr_t)host };
    int64_t                  result = linux_ioctl(pages_fd, GARDEN_TASK_MAP, &r);
    /* The task may have called exit before sv heard its pipe close. Its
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
            sv_die("could not end a task after a failed revocation");
        }
        struct linux_pollfd ended = { .fd = pidfd, .events = LINUX_POLLIN };
        do {
            r = linux_ppoll(&ended, 1, NULL);
        } while (r == -LINUX_EINTR);
        if (r != 1 || !(ended.revents & (LINUX_POLLIN | 0x10 /* POLLHUP */))) {
            sv_die("could not confirm task exit after a failed revocation");
        }
    }
    return result == -3 /* ESRCH */ ? 0 : result;
}
