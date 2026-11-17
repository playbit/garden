/* sv/vm_kvm.c: sv/vm.h on Linux KVM. docs/project.md section 4, "sv", steps 2 to 7.
 *
 * The KVM definitions come from sv/kvm_abi.h, our mirror of the UAPI
 * headers; no host header is included. References: the KVM API document
 * (Documentation/virt/kvm/api.rst) sections 1, "General description", and
 * 2, "File descriptors" (the three classes of ioctl and the descriptor
 * each is issued on), KVM_CREATE_VM (arm64 IPA size),
 * KVM_SET_USER_MEMORY_REGION, KVM_ENABLE_CAP, KVM_ARM_PREFERRED_TARGET,
 * KVM_ARM_VCPU_INIT, KVM_SET_ONE_REG (arm64 core register ids), KVM_RUN and
 * "The kvm_run structure" (immediate_exit, KVM_EXIT_MMIO and the note after
 * it on when such an exit's operation is complete, KVM_EXIT_ARM_NISV).
 */
#include "sv/vm.h"

#include "cell/sys.h"
#include "sv/kvm_abi.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sv.h"
#include "sv/linux.h"

static void fail(const char* what, int64_t err) {
    print_str(SV_STDERR, "sv: ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, " failed: errno ");
    print_i64(SV_STDERR, -err);
    print_str(SV_STDERR, "\n");
}

static int64_t set_id_regs(struct vm* vm);

static int64_t set_reg(struct vm* vm, uint64_t id, uint64_t value) {
    struct kvm_one_reg reg = { .id = id, .addr = (uint64_t)(uintptr_t)&value };
    return linux_ioctl(vm->vcpu_fd, KVM_SET_ONE_REG, &reg);
}

static int64_t get_reg(struct vm* vm, uint64_t id, uint64_t* value) {
    struct kvm_one_reg reg = { .id = id, .addr = (uint64_t)(uintptr_t)value };
    return linux_ioctl(vm->vcpu_fd, KVM_GET_ONE_REG, &reg);
}

/* api.rst 1 and 2: system ioctls, which "query and set global attributes
 * which affect the whole kvm subsystem" and create VMs, are issued on the
 * descriptor an open of /dev/kvm gives; a VM's on the one KVM_CREATE_VM
 * returns, a vCPU's on KVM_CREATE_VCPU's. So one open serves every VM, and
 * a cell costs two descriptors, its VM's and its vCPU's. The three system
 * ioctls sv uses are KVM_GET_API_VERSION (4.1), KVM_CREATE_VM (4.2) and
 * KVM_GET_VCPU_MMAP_SIZE (4.5), whose answer is the host's and is asked
 * once. O_CLOEXEC: a restart's execve closes it (sv/boot.h). */
static int64_t  kvm_fd = -1;
static uint64_t run_size; /* of a vCPU's exit record, KVM_GET_VCPU_MMAP_SIZE */

int64_t vm_init(void) {
    if (kvm_fd >= 0) {
        print_str(SV_STDERR, "sv: bug: the host's virtualization opened twice\n");
        return -1;
    }
    kvm_fd = linux_openat(LINUX_AT_FDCWD, "/dev/kvm", LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (kvm_fd < 0) {
        fail("open /dev/kvm", kvm_fd);
        return -1;
    }
    int64_t version = linux_ioctl(kvm_fd, KVM_GET_API_VERSION, 0);
    if (version < 0) {
        fail("KVM_GET_API_VERSION", version);
        return -1;
    }
    if (version != KVM_API_VERSION) {
        print_str(SV_STDERR, "sv: KVM API version is ");
        print_i64(SV_STDERR, version);
        print_str(SV_STDERR, ", need 12\n");
        return -1;
    }
    int64_t size = linux_ioctl(kvm_fd, KVM_GET_VCPU_MMAP_SIZE, 0);
    if (size < 0) {
        fail("KVM_GET_VCPU_MMAP_SIZE", size);
        return -1;
    }
    if ((uint64_t)size < sizeof(struct kvm_run)) {
        print_str(SV_STDERR, "sv: vCPU mmap size is smaller than struct kvm_run\n");
        return -1;
    }
    run_size = (uint64_t)size;
    /* A cell refused an access is given an external abort in its place
     * (vm_inject_abort); a host that cannot is one sv does not run on. */
    int64_t inject = linux_ioctl(
        kvm_fd, KVM_CHECK_EXTENSION, (void*)(uintptr_t)KVM_CAP_ARM_INJECT_EXT_DABT);
    if (inject <= 0) {
        print_str(
            SV_STDERR,
            "sv: the host cannot inject an external abort (KVM_CAP_ARM_INJECT_EXT_DABT)\n");
        return -1;
    }
    return 0;
}

/* ---- refuse=<n> (sv/vm.h) ------------------------------------------------ */

static uint64_t refuse_left; /* host calls of starts until the one refused; 0: none is */

void vm_refuse_arm(uint64_t n) {
    refuse_left = n;
}

int vm_refuse(void) {
    if (refuse_left == 0) {
        return 0;
    }
    refuse_left--;
    return refuse_left == 0;
}

void vm_refusal_print(const struct vm_refusal* why) {
    fail(why->call, why->err);
}

/* -1, with why the call was refused. */
static int64_t refused(struct vm_refusal* why, enum vm_part part, const char* call, int64_t err) {
    why->part = part;
    why->call = call;
    why->err = err;
    return -1;
}

/* An ioctl of a VM's making: its result, or ENOMEM without the call when
 * it is the one a test refuses. */
static int64_t make_ioctl(int64_t fd, uint64_t request, void* arg) {
    return vm_refuse() ? -LINUX_ENOMEM : linux_ioctl(fd, request, arg);
}

/* Host memory for memslots: mmap returns host-page-aligned memory, so
 * over-allocate and round up to a block, 2 MiB: a multiple of
 * SYS_MEMSLOT_ALIGN on 4 KiB, 16 KiB and 64 KiB host kernels, and the
 * alignment at which KVM maps a 2 MiB-aligned IPA as one stage-2 block
 * when the host backs it with a huge page
 * (docs/measurements/m2-step-8-huge-pages.md). The address, or the
 * negative errno; *mapping is where the mapping it is in begins, size +
 * SYS_BLOCK_SIZE bytes, for a caller that gives it back. */
static int64_t host_alloc(uint64_t size, uint8_t** mapping, int64_t flags) {
    int64_t p = linux_mmap(
        size + SYS_BLOCK_SIZE,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS | flags,
        -1);
    if (p < 0) {
        return p;
    }
    *mapping = (uint8_t*)(uintptr_t)p;
    return (int64_t)(((uint64_t)p + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1));
}

int64_t vm_alloc_host(uint64_t size, uint8_t** host) {
    if (size == 0 || size % SYS_MEMSLOT_ALIGN != 0) {
        print_str(SV_STDERR, "sv: host allocation is not whole 64 KiB units\n");
        return -1;
    }
    uint8_t* mapping; /* kept for the run */
    int64_t  p = host_alloc(size, &mapping, 0);
    if (p < 0) {
        fail("mmap", p);
        return -1;
    }
    *host = (uint8_t*)(uintptr_t)p;
    return 0;
}

int64_t vm_alloc_host_wide(uint64_t size, uint8_t** host) {
    if (size == 0 || size % SYS_MEMSLOT_ALIGN != 0) {
        print_str(SV_STDERR, "sv: host allocation is not whole 64 KiB units\n");
        return -1;
    }
    uint8_t* mapping; /* kept for the run */
    int64_t  p = host_alloc(size, &mapping, LINUX_MAP_NORESERVE);
    if (p < 0) {
        fail("mmap of a range wider than the machine", p);
        return -1;
    }
    *host = (uint8_t*)(uintptr_t)p;
    return 0;
}

int64_t vm_extent_alloc(uint64_t size, uint8_t** host, uint8_t** mapping) {
    if (size == 0 || size % SYS_BLOCK_SIZE != 0) {
        sv_die("bug: an extent of a cell's RAM that is not whole blocks");
    }
    int64_t p = host_alloc(size, mapping, 0);
    if (p < 0) {
        return p;
    }
    *host = (uint8_t*)(uintptr_t)p;
    return 0;
}

/* In steps. Before the host takes a range's pages it tells every VM of
 * the process (the MMU notifier), and a memslot set on any VM waits for
 * the telling to end, whether or not that VM maps the range (Linux
 * 7.3.3, virt/kvm/kvm_main.c: mn_active_invalidate_count, which
 * invalidate_range_start raises, and kvm_swap_active_memslots, which
 * sleeps on it). sv sets memslots under its lock, so the set waits with
 * every cell behind it: 0.4 to 0.6 ms beside an unmapping of 4 GiB in
 * one call (docs/measurements/memory-large.md). The telling is for the
 * entries' going; the pages are freed after it, the longer part. So a
 * step at a time: a set waits for one step's entries at the most, and
 * finds the gap in which that step's pages are freed. 256 MiB: 128 of
 * the host's 2 MiB pages a step. */
#define EXTENT_FREE_STEP (SYS_U64(256) << 20)

void vm_extent_free(uint8_t* mapping, uint64_t size) {
    uint64_t left = size + SYS_BLOCK_SIZE;
    while (left != 0) { /* Bound: the largest mapping in steps, 2,045 */
        uint64_t step = left < EXTENT_FREE_STEP ? left : EXTENT_FREE_STEP;
        int64_t  r = linux_munmap(mapping, step);
        if (r < 0) {
            fail("munmap of an extent of a cell's RAM", r);
            sv_exit(SV_EXIT_SV_ERROR);
        }
        mapping += step;
        left -= step;
    }
}

/* vm_ram_alloc's host calls in order, each one a test can have refused:
 * the mapping, and the two madvises of a RAM with small-page ends. The
 * advice is on whole blocks from a block's boundary, so no huge page
 * there would have lain across an edge of it. */
static int64_t ram_alloc_steps(
    uint64_t           size,
    uint64_t           small_head,
    uint64_t           small_tail,
    uint8_t**          mapping,
    uint8_t**          host,
    struct vm_refusal* why) {
    int64_t p = vm_refuse() ? -LINUX_ENOMEM : host_alloc(size, mapping, 0);
    if (p < 0) {
        return refused(why, VM_PART_RAM, "mmap of a cell's RAM", p);
    }
    uint8_t* ram = (uint8_t*)(uintptr_t)p;
    if (small_head == 0) {
        *host = ram; /* the host's policy throughout */
        return 0;
    }
    int64_t r = -LINUX_ENOMEM;
    if (!vm_refuse()) {
        r = linux_madvise(ram, small_head, LINUX_MADV_NOHUGEPAGE);
    }
    if (r < 0) {
        const char* call = "madvise of the start of a cell's RAM (CONFIG_TRANSPARENT_HUGEPAGE?)";
        return refused(why, VM_PART_RAM, call, r);
    }
    r = -LINUX_ENOMEM;
    if (!vm_refuse()) {
        r = linux_madvise(ram + size - small_tail, small_tail, LINUX_MADV_NOHUGEPAGE);
    }
    if (r < 0) {
        const char* call = "madvise of the end of a cell's RAM (CONFIG_TRANSPARENT_HUGEPAGE?)";
        return refused(why, VM_PART_RAM, call, r);
    }
    *host = ram; /* only now: a RAM refused its advice is unmapped, and nobody's */
    return 0;
}

int64_t vm_ram_alloc(
    uint64_t           size,
    uint64_t           small_head,
    uint64_t           small_tail,
    uint8_t**          host,
    struct vm_refusal* why) {
    if (size == 0 || size % SYS_MEMSLOT_ALIGN != 0) {
        print_str(SV_STDERR, "sv: bug: a VM's RAM is not whole 64 KiB units\n");
        linux_exit_group(2);
    }
    if ((small_head == 0) != (small_tail == 0) || small_head % SYS_BLOCK_SIZE != 0
        || small_tail % SYS_BLOCK_SIZE != 0 || small_head > size || small_tail > size - small_head)
    {
        print_str(SV_STDERR, "sv: bug: the small-page parts of a VM's RAM are not blocks of it\n");
        linux_exit_group(2);
    }
    uint8_t* mapping = NULL;
    if (ram_alloc_steps(size, small_head, small_tail, &mapping, host, why) == 0) {
        return 0;
    }
    /* What was mapped goes back whole: a start that was refused leaves
     * nothing, and the next one maps again. */
    if (mapping != NULL && linux_munmap(mapping, size + SYS_BLOCK_SIZE) < 0) {
        print_str(SV_STDERR, "sv: munmap of a cell's RAM that was refused its advice failed\n");
        linux_exit_group(2);
    }
    return -1;
}

/* KVM_SET_USER_MEMORY_REGION (api.rst 4.35), with the calling thread on
 * the real-time policy from the call until it gives sv's lock up when it
 * is on the default one (sv/main.c, sv_hold_realtime). The ioctl's
 * result.
 *
 * The call ends in a grace period of the VM's SRCU (Linux 7.3.3,
 * virt/kvm/kvm_main.c, kvm_swap_active_memslots,
 * synchronize_srcu_expedited): the thread queues a callback and sleeps,
 * and a kernel worker bound to its CPU ends the grace period and calls
 * the callback, which wakes it (kernel/rcu/srcutree.c, process_srcu,
 * srcu_invoke_callbacks; its CPU and not CPU 0 by
 * srcutree.convert_to_big=1 on the kernel's line, run.sh). The worker is
 * a thread of the default policy, as a cell's is, and on one policy the
 * two take turns badly (docs/measurements/memslot-wait.md):
 *
 * - the worker can be given the CPU while the thread is still inside the
 *   read-side section in which it starts the grace period
 *   (srcu_gp_start_if_needed). It then finds that reader at every turn
 *   and queues itself again without a delay, so the thread does not run
 *   there: 0.6 to 1 ms until another CPU takes the thread, 13 or 17 ms
 *   when none does;
 * - once woken, the thread waits behind whatever thread of sv was given
 *   its CPU while it slept, 0.5 to 1.2 ms.
 *
 * Both under sv's lock. A SCHED_FIFO thread is not preempted by one of
 * the default policy, so the first does not happen, and it has its CPU
 * the moment it wakes, from the thread that was given it. It steps back
 * once the lock is free and not after the call: the kernel reschedules a
 * thread that changes to the default class (kernel/sched/fair.c,
 * switched_to_fair), and the thread it took the CPU from is there to be
 * picked, which in the step back after the call kept the lock 0.3 to
 * 1 ms in one call of 130 under three trees of tests/cells
 * (docs/measurements/hold-realtime.md).
 *
 * The lowest real-time priority, one below the Display's holder's
 * (sv/main.c, sv_thread_policy), so the holder is above every cell in
 * this too. That matters for what the hold does after the call, which
 * is the thread's own work at this priority: deleting a memslot unmaps
 * what the cell touched of it, 75 us for a window of one block and 13 to
 * 15 ms for a mapping of 256, and a commit closes its windows and then
 * hashes the blocks, 47 to 61 ms for 32 and 0.39 to 0.45 s for 256. A
 * thread that is real time already, the holder's or the main thread, is
 * left as it is. */
static int64_t memslot_set(int64_t vm_fd, struct kvm_userspace_memory_region* region) {
    sv_hold_realtime();
    return linux_ioctl(vm_fd, KVM_SET_USER_MEMORY_REGION, region);
}

/* A VM that is made: its exit record and its two descriptors, which are
 * never the console's three. One never made is all zero, and one that
 * ended is left with no record and no descriptor (unmake), for as long as
 * its slot is free when it ended with its cell (sv/cell.c, cell_ended).
 * Nothing may use such a VM: a kick would store through no record, and a
 * memslot call would be an ioctl on a descriptor that is not a VM's. Every
 * use of a VM outside its making and its end checks here. */
static void vm_whole(const struct vm* vm, const char* what) {
    if (vm->run == NULL || vm->vm_fd <= 2 || vm->vcpu_fd <= 2) {
        print_str(SV_STDERR, "sv: bug: ");
        print_str(SV_STDERR, what);
        print_str(SV_STDERR, " of a VM that is not made, or has ended\n");
        linux_exit_group(2);
    }
}

int64_t vm_map(
    struct vm* vm, uint32_t slot, uint64_t ipa, uint64_t size, uint8_t* host, int writable) {
    vm_whole(vm, "a memslot");
    if (ipa % SYS_MEMSLOT_ALIGN != 0 || size % SYS_MEMSLOT_ALIGN != 0 || size == 0
        || (uint64_t)(uintptr_t)host % SYS_MEMSLOT_ALIGN != 0)
    {
        print_str(SV_STDERR, "sv: memslot is not 64 KiB aligned\n");
        return -1;
    }
    struct kvm_userspace_memory_region region = {
        .slot = slot,
        .flags = writable ? 0 : KVM_MEM_READONLY,
        .guest_phys_addr = ipa,
        .memory_size = size,
        .userspace_addr = (uint64_t)(uintptr_t)host,
    };
    int64_t r = memslot_set(vm->vm_fd, &region);
    if (r < 0) {
        fail("KVM_SET_USER_MEMORY_REGION", r);
        return -1;
    }
    return 0;
}

int64_t vm_unmap(struct vm* vm, uint32_t slot) {
    vm_whole(vm, "a memslot's end");
    /* api.rst 4.35: a region of size 0 deletes the slot. */
    struct kvm_userspace_memory_region region = {
        .slot = slot,
        .flags = 0,
        .guest_phys_addr = 0,
        .memory_size = 0,
        .userspace_addr = 0,
    };
    int64_t r = memslot_set(vm->vm_fd, &region);
    if (r < 0) {
        fail("KVM_SET_USER_MEMORY_REGION (delete)", r);
        return -1;
    }
    return 0;
}

int64_t vm_unmap_unlocked(struct vm* vm, uint32_t slot) {
    vm_whole(vm, "a memslot's end, the lock given up");
    if (sv_locked()) {
        print_str(SV_STDERR, "sv: bug: a memslot's slow end under the lock\n");
        linux_exit_group(2);
    }
    struct kvm_userspace_memory_region region = {
        .slot = slot,
        .flags = 0,
        .guest_phys_addr = 0,
        .memory_size = 0,
        .userspace_addr = 0,
    };
    int64_t r = linux_ioctl(vm->vm_fd, KVM_SET_USER_MEMORY_REGION, &region);
    if (r < 0) {
        fail("KVM_SET_USER_MEMORY_REGION (delete, the lock given up)", r);
        return -1;
    }
    return 0;
}

static int64_t set_entry(struct vm* vm, uint64_t pc, uint64_t x0);
static int64_t make_vcpu(struct vm* vm, uint64_t pc, uint64_t x0, struct vm_refusal* why);

/* vm_make's steps in order, each a host call a test can have refused
 * (make_ioctl, vm_refuse); what was made before the one that fails is
 * vm_make's to give back, by the three fields: vm_fd and vcpu_fd are -1
 * and run NULL until each exists. Machine type 0: the default 40-bit IPA
 * space, all of which the cell map uses: RAM to 512 GiB, the window
 * regions from there to 520 GiB (cell/sys.h). KVM_CAP_ARM_NISV_TO_USER (api.rst
 * 4.37 and 5, KVM_EXIT_ARM_NISV): a data abort the host cannot decode,
 * every store that is not a single register's, reaches sv as VM_EXIT_FAULT
 * instead of ending KVM_RUN with ENOSYS; a cell's first store to a space
 * window is such an abort as often as not (sv/space.c). The vCPU (api.rst,
 * KVM_ARM_VCPU_INIT): the host's preferred CPU type and no optional
 * features: EL1, AArch64, powered on, PSCI 0.1; the reset state is EL1h
 * with DAIF masked, all general registers zero, SCTLR_EL1 with the MMU
 * and caches off. */
static int64_t make_steps(
    struct vm*              vm,
    const struct vm_region* regions,
    uint32_t                count,
    uint64_t                pc,
    uint64_t                x0,
    struct vm_refusal*      why) {
    vm->vm_fd = make_ioctl(kvm_fd, KVM_CREATE_VM, 0);
    if (vm->vm_fd < 0) {
        return refused(why, VM_PART_VM, "KVM_CREATE_VM", vm->vm_fd);
    }
    struct kvm_enable_cap cap;
    memset(&cap, 0, sizeof cap);
    cap.cap = KVM_CAP_ARM_NISV_TO_USER;
    int64_t r = make_ioctl(vm->vm_fd, KVM_ENABLE_CAP, &cap);
    if (r < 0) {
        return refused(why, VM_PART_VM, "KVM_ENABLE_CAP KVM_CAP_ARM_NISV_TO_USER", r);
    }
    for (uint32_t i = 0; i < count; i++) { /* Bound: the caller's regions */
        struct kvm_userspace_memory_region region = {
            .slot = regions[i].slot,
            .flags = 0,
            .guest_phys_addr = regions[i].ipa,
            .memory_size = regions[i].size,
            .userspace_addr = (uint64_t)(uintptr_t)regions[i].host,
        };
        r = vm_refuse() ? -LINUX_ENOMEM : memslot_set(vm->vm_fd, &region);
        if (r < 0) {
            return refused(why, VM_PART_RAM, "KVM_SET_USER_MEMORY_REGION of a cell's RAM", r);
        }
    }
    return make_vcpu(vm, pc, x0, why);
}

static int64_t make_vcpu(struct vm* vm, uint64_t pc, uint64_t x0, struct vm_refusal* why) {
    vm->vcpu_fd = make_ioctl(vm->vm_fd, KVM_CREATE_VCPU, 0);
    if (vm->vcpu_fd < 0) {
        return refused(why, VM_PART_VCPU, "KVM_CREATE_VCPU", vm->vcpu_fd);
    }
    int64_t p = -LINUX_ENOMEM;
    if (!vm_refuse()) {
        p = linux_mmap(run_size, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_SHARED, vm->vcpu_fd);
    }
    if (p < 0) {
        return refused(why, VM_PART_VCPU, "mmap kvm_run", p);
    }
    vm->run = (void*)(uintptr_t)p;
    vm->run_size = run_size;
    struct kvm_vcpu_init init;
    memset(&init, 0, sizeof init);
    int64_t r = make_ioctl(vm->vm_fd, KVM_ARM_PREFERRED_TARGET, &init);
    if (r < 0) {
        return refused(why, VM_PART_VCPU, "KVM_ARM_PREFERRED_TARGET", r);
    }
    memset(init.features, 0, sizeof init.features);
    r = make_ioctl(vm->vcpu_fd, KVM_ARM_VCPU_INIT, &init);
    if (r < 0) {
        return refused(why, VM_PART_VCPU, "KVM_ARM_VCPU_INIT", r);
    }
    r = vm_refuse() ? -LINUX_ENOMEM : set_id_regs(vm);
    if (r < 0) {
        return refused(why, VM_PART_VCPU, "the ISA baseline's ID registers", r);
    }
    r = vm_refuse() ? -LINUX_ENOMEM : set_entry(vm, pc, x0);
    if (r < 0) {
        return refused(why, VM_PART_VCPU, "KVM_SET_ONE_REG pc and x0", r);
    }
    return 0;
}

/* What exists of a VM goes: the exit record, the vCPU's descriptor, the
 * VM's, which takes its memslots with it. -1 when the host refuses to
 * take one back. */
static int64_t unmake(struct vm* vm) {
    int bad = 0;
    if (vm->run != NULL) {
        bad |= linux_munmap(vm->run, vm->run_size) < 0;
    }
    if (vm->vcpu_fd >= 0) {
        bad |= linux_close(vm->vcpu_fd) < 0;
    }
    if (vm->vm_fd >= 0) {
        bad |= linux_close(vm->vm_fd) < 0;
    }
    memset(vm, 0, sizeof *vm);
    vm->vm_fd = -1; /* no descriptor, as before vm_make's steps: 0 is the console's */
    vm->vcpu_fd = -1;
    return bad ? -1 : 0;
}

int64_t vm_make(
    struct vm*              vm,
    const struct vm_region* regions,
    uint32_t                count,
    uint64_t                pc,
    uint64_t                x0,
    struct vm_refusal*      why) {
    if (kvm_fd < 0 || count == 0) {
        print_str(SV_STDERR, "sv: bug: a VM made before vm_init, or with no memory\n");
        linux_exit_group(2);
    }
    for (uint32_t i = 0; i < count; i++) { /* Bound: the caller's regions */
        const struct vm_region* g = &regions[i];
        if (g->ipa % SYS_MEMSLOT_ALIGN != 0 || g->size % SYS_MEMSLOT_ALIGN != 0 || g->size == 0
            || g->host == NULL || (uint64_t)(uintptr_t)g->host % SYS_MEMSLOT_ALIGN != 0)
        {
            print_str(SV_STDERR, "sv: bug: a VM made on memory that is not aligned\n");
            linux_exit_group(2);
        }
    }
    vm->vm_fd = -1;
    vm->vcpu_fd = -1;
    vm->run = NULL;
    vm->run_size = 0;
    if (make_steps(vm, regions, count, pc, x0, why) == 0) {
        return 0;
    }
    if (unmake(vm) < 0) {
        /* A descriptor the host does not take back is one sv cannot count
         * on from here: not a refusal to report, the end (AGENTS.md 2.4). */
        print_str(SV_STDERR, "sv: cannot give back what was made of a refused VM\n");
        linux_exit_group(2);
    }
    return -1;
}

int64_t vm_destroy(struct vm* vm) {
    if (vm->run == NULL || vm->vcpu_fd <= 2 || vm->vm_fd <= 2) {
        print_str(SV_STDERR, "sv: bug: the end of a VM that is not whole\n");
        return -1;
    }
    if (unmake(vm) < 0) {
        print_str(SV_STDERR, "sv: cannot end a VM\n");
        return -1;
    }
    return 0;
}

/* The store is in memory before the caller's signal goes out: the thread
 * it is for may take the signal outside KVM_RUN and then enter, on another
 * CPU, where only this field stops it (api.rst, "The kvm_run structure"). */
void vm_kick(struct vm* vm) {
    vm_whole(vm, "a kick");
    ((struct kvm_run*)vm->run)->immediate_exit = 1;
    __asm__ volatile("dmb ish" ::: "memory");
}

void vm_unkick(struct vm* vm) {
    vm_whole(vm, "a kick taken back");
    ((struct kvm_run*)vm->run)->immediate_exit = 0;
}

/* The ID registers a cell sees are the baseline (cell/sys.h, docs/m1.md
 * 2.6): each is written as (host & ~mask) | value before the vCPU runs
 * (writable since Linux 6.7, api.rst 4.68: a VM may lower a feature, never
 * raise one), and read back to be sure the host took it. */
static int64_t set_id_regs(struct vm* vm) {
    static const struct {
        const char* name;
        uint64_t    id;
        uint64_t    mask;
        uint64_t    value;
    } regs[] = {
        { "ID_AA64PFR0_EL1", KVM_REG_ID_AA64PFR0_EL1, SYS_ID_AA64PFR0_MASK, SYS_ID_AA64PFR0_VALUE },
        { "ID_AA64PFR1_EL1", KVM_REG_ID_AA64PFR1_EL1, SYS_ID_AA64PFR1_MASK, SYS_ID_AA64PFR1_VALUE },
        { "ID_AA64ISAR0_EL1",
          KVM_REG_ID_AA64ISAR0_EL1,
          SYS_ID_AA64ISAR0_MASK,
          SYS_ID_AA64ISAR0_VALUE },
        { "ID_AA64ISAR1_EL1",
          KVM_REG_ID_AA64ISAR1_EL1,
          SYS_ID_AA64ISAR1_MASK,
          SYS_ID_AA64ISAR1_VALUE },
        { "ID_AA64ISAR2_EL1",
          KVM_REG_ID_AA64ISAR2_EL1,
          SYS_ID_AA64ISAR2_MASK,
          SYS_ID_AA64ISAR2_VALUE },
        { "ID_AA64MMFR0_EL1",
          KVM_REG_ID_AA64MMFR0_EL1,
          SYS_ID_AA64MMFR0_MASK,
          SYS_ID_AA64MMFR0_VALUE },
        { "ID_AA64MMFR1_EL1",
          KVM_REG_ID_AA64MMFR1_EL1,
          SYS_ID_AA64MMFR1_MASK,
          SYS_ID_AA64MMFR1_VALUE },
        { "ID_AA64MMFR2_EL1",
          KVM_REG_ID_AA64MMFR2_EL1,
          SYS_ID_AA64MMFR2_MASK,
          SYS_ID_AA64MMFR2_VALUE },
    };
    for (uint64_t i = 0; i < sizeof regs / sizeof regs[0]; i++) {
        uint64_t host = 0;
        int64_t  r = get_reg(vm, regs[i].id, &host);
        if (r < 0) {
            return r;
        }
        uint64_t want = (host & ~regs[i].mask) | regs[i].value;
        if (want == host) {
            continue;
        }
        r = set_reg(vm, regs[i].id, want);
        uint64_t got = 0;
        if (r >= 0) {
            r = get_reg(vm, regs[i].id, &got);
        }
        if (r < 0 || got != want) {
            print_str(SV_STDERR, "sv: the host cannot give a cell the ISA baseline: ");
            print_str(SV_STDERR, regs[i].name);
            print_str(SV_STDERR, " is ");
            print_hex(SV_STDERR, host);
            print_str(SV_STDERR, ", wanted ");
            print_hex(SV_STDERR, want);
            if (r < 0) {
                print_str(SV_STDERR, ", KVM_SET_ONE_REG errno ");
                print_i64(SV_STDERR, -r);
            } else {
                print_str(SV_STDERR, ", got ");
                print_hex(SV_STDERR, got);
            }
            print_str(SV_STDERR, "\n");
            return r < 0 ? r : -LINUX_EINVAL; /* the host took another value */
        }
    }
    return 0;
}

/* The vCPU's first instruction and its argument: 0, or the negative errno. */
static int64_t set_entry(struct vm* vm, uint64_t pc, uint64_t x0) {
    int64_t r = set_reg(vm, KVM_REG_ARM_CORE_PC, pc);
    if (r < 0) {
        return r;
    }
    return set_reg(vm, KVM_REG_ARM_CORE_X(0), x0);
}

static void print_run_error(int64_t err) {
    print_str(SV_STDERR, "sv: KVM_RUN failed: errno ");
    print_i64(SV_STDERR, -err);
    switch (-err) {
        case LINUX_ENOEXEC:
            print_str(SV_STDERR, " (instruction fetch from an IPA with no memory)");
            break;
        case LINUX_EFAULT: print_str(SV_STDERR, " (host translation fault)"); break;
        default:           break;
    }
    print_str(SV_STDERR, "\n");
}

void vm_run(struct vm* vm, struct vm_exit* exit) {
    vm_whole(vm, "a run");
    struct kvm_run* run = vm->run;
    memset(exit, 0, sizeof *exit);
    int64_t r = linux_ioctl(vm->vcpu_fd, KVM_RUN, 0);
    if (r < 0) {
        if (r == -LINUX_EINTR) {
            exit->kind = VM_EXIT_INTR;
            return;
        }
        print_run_error(r);
        exit->kind = VM_EXIT_FAILED;
        return;
    }
    switch (run->exit_reason) {
        case KVM_EXIT_MMIO:
            exit->kind = VM_EXIT_MMIO;
            exit->addr = run->mmio.phys_addr;
            exit->len = run->mmio.len;
            exit->is_write = run->mmio.is_write;
            if (!run->mmio.is_write) {
                memset(run->mmio.data, 0, sizeof run->mmio.data); /* loads read as zero */
            }
            return;
        case KVM_EXIT_ARM_NISV:
            /* Arm ARM, ESR_EL2, "ISS encoding for an exception from a Data
             * Abort": WnR, bit 6, is 1 for a write. */
            exit->kind = VM_EXIT_FAULT;
            exit->addr = run->arm_nisv.fault_ipa;
            exit->is_write = (uint32_t)((run->arm_nisv.esr_iss >> 6) & 1);
            return;
        case KVM_EXIT_INTR: exit->kind = VM_EXIT_INTR; return;
        case KVM_EXIT_SYSTEM_EVENT:
            print_str(SV_STDERR, "sv: KVM_EXIT_SYSTEM_EVENT type ");
            print_u64(SV_STDERR, run->system_event.type);
            print_str(SV_STDERR, " (1 shutdown, 2 reset, 3 crash)\n");
            exit->kind = VM_EXIT_SYSTEM_EVENT;
            return;
        case KVM_EXIT_FAIL_ENTRY:
            print_str(SV_STDERR, "sv: KVM_EXIT_FAIL_ENTRY hardware_entry_failure_reason ");
            print_hex(SV_STDERR, run->fail_entry.hardware_entry_failure_reason);
            print_str(SV_STDERR, "\n");
            exit->kind = VM_EXIT_FAILED;
            return;
        case KVM_EXIT_INTERNAL_ERROR:
            print_str(SV_STDERR, "sv: KVM_EXIT_INTERNAL_ERROR suberror ");
            print_u64(SV_STDERR, run->internal.suberror);
            print_str(SV_STDERR, "\n");
            exit->kind = VM_EXIT_FAILED;
            return;
        default:
            print_str(SV_STDERR, "sv: unexpected KVM exit_reason ");
            print_u64(SV_STDERR, run->exit_reason);
            print_str(SV_STDERR, "\n");
            exit->kind = VM_EXIT_FAILED;
            return;
    }
}

/* The registers the host changes when it completes a decoded access: the
 * PC and PSTATE, which it steps past the instruction (PSTATE's SS and
 * BTYPE cleared), and for a load the general register loaded, one of x0 to
 * x30 that the exit does not name. */
#define AGAIN_REGS_STORE 2u
#define AGAIN_REGS_LOAD  (2u + 31u)

static uint64_t again_reg_id(uint32_t i) {
    switch (i) {
        case 0:  return KVM_REG_ARM_CORE_PC;
        case 1:  return KVM_REG_ARM_CORE_PSTATE;
        default: return KVM_REG_ARM_CORE_X(i - 2);
    }
}

/* api.rst 5, the note after KVM_EXIT_MMIO: the operation is complete and
 * the guest's state consistent only once KVM_RUN is entered again, and an
 * entry with immediate_exit set completes it without running an
 * instruction. The document names no way to have the host leave the
 * instruction to run again: what it offers, an external abort injected by
 * KVM_SET_VCPU_EVENTS, gives the cell that abort in the access's place.
 * (This host decides by reading exit_reason back from the record it
 * shares with sv, arch/arm64/kvm/arm.c, so another value written there
 * would do it; nothing says that holds, and on a host where it did not
 * the instruction would be skipped and a store lost without a sign.) So sv
 * reads the registers the completion changes, has the host complete the
 * access (a store goes nowhere, a load puts zero in its register), and
 * writes them back, the PC at the instruction again. The host steps the PC
 * in that entry and not at the exit (arch/arm64/kvm/mmio.c,
 * kvm_handle_mmio_return, called at the top of KVM_RUN, and arm.c's "PC
 * adjustment" before it returns), which the document does not say: the PC
 * read after is checked against the one read before, so that a host that
 * stepped it earlier is refused and not run from the wrong instruction. */
int64_t vm_access_again(struct vm* vm) {
    vm_whole(vm, "an access run again");
    struct kvm_run* run = vm->run;
    if (run->exit_reason != KVM_EXIT_MMIO) {
        print_str(SV_STDERR, "sv: bug: an access to run again after an exit that was none\n");
        linux_exit_group(2);
    }
    uint64_t regs[AGAIN_REGS_LOAD];
    uint32_t count = run->mmio.is_write ? AGAIN_REGS_STORE : AGAIN_REGS_LOAD;
    for (uint32_t i = 0; i < count; i++) {
        int64_t r = get_reg(vm, again_reg_id(i), &regs[i]);
        if (r < 0) {
            fail("KVM_GET_ONE_REG before an access runs again", r);
            return -1;
        }
    }
    uint8_t kicked = run->immediate_exit; /* vm_kick's, kept: the next vm_run sees it */
    run->immediate_exit = 1;
    int64_t r = linux_ioctl(vm->vcpu_fd, KVM_RUN, 0);
    run->immediate_exit = kicked;
    if (r != -LINUX_EINTR) {
        fail("KVM_RUN to complete an access", r);
        return -1;
    }
    uint64_t pc = 0;
    r = get_reg(vm, KVM_REG_ARM_CORE_PC, &pc);
    if (r < 0) {
        fail("KVM_GET_ONE_REG pc", r);
        return -1;
    }
    if (pc == regs[0]) {
        print_str(SV_STDERR, "sv: the host did not step the pc when it completed an access\n");
        return -1;
    }
    for (uint32_t i = 0; i < count; i++) {
        r = set_reg(vm, again_reg_id(i), regs[i]);
        if (r < 0) {
            fail("KVM_SET_ONE_REG before an access runs again", r);
            return -1;
        }
    }
    return 0;
}

int64_t vm_inject_abort(struct vm* vm) {
    vm_whole(vm, "an abort");
    struct kvm_run* run = vm->run;
    if (run->exit_reason != KVM_EXIT_MMIO && run->exit_reason != KVM_EXIT_ARM_NISV) {
        print_str(SV_STDERR, "sv: bug: an abort injected after an exit that was no access\n");
        linux_exit_group(2);
    }
    struct kvm_vcpu_events events;
    memset(&events, 0, sizeof events);
    events.exception.ext_dabt_pending = 1;
    int64_t r = linux_ioctl(vm->vcpu_fd, KVM_SET_VCPU_EVENTS, &events);
    if (r < 0) {
        fail("KVM_SET_VCPU_EVENTS ext_dabt_pending", r);
        return -1;
    }
    return 0;
}

static void dump_one(struct vm* vm, const char* name, uint64_t id) {
    uint64_t value = 0;
    print_str(SV_STDERR, name);
    print_str(SV_STDERR, "=");
    if (get_reg(vm, id, &value) < 0) {
        print_str(SV_STDERR, "?");
    } else {
        print_hex(SV_STDERR, value);
    }
}

void vm_dump_regs(struct vm* vm) {
    vm_whole(vm, "a dump of the registers");
    static const char* const names[31] = {
        "x0",  "x1",  "x2",  "x3",  "x4",  "x5",  "x6",  "x7",  "x8",  "x9",  "x10",
        "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x18", "x19", "x20", "x21",
        "x22", "x23", "x24", "x25", "x26", "x27", "x28", "x29", "x30"
    };
    print_str(SV_STDERR, "sv: registers:\n  ");
    dump_one(vm, "pc", KVM_REG_ARM_CORE_PC);
    print_str(SV_STDERR, " ");
    dump_one(vm, "sp_el1", KVM_REG_ARM_CORE_SP_EL1);
    print_str(SV_STDERR, " ");
    dump_one(vm, "pstate", KVM_REG_ARM_CORE_PSTATE);
    print_str(SV_STDERR, "\n");
    for (uint64_t i = 0; i < 31; i++) {
        print_str(SV_STDERR, i % 4 == 0 ? "  " : " ");
        dump_one(vm, names[i], KVM_REG_ARM_CORE_X(i));
        if (i % 4 == 3 || i == 30) {
            print_str(SV_STDERR, "\n");
        }
    }
}
