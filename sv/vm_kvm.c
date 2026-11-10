/* sv/vm_kvm.c: sv/vm.h on Linux KVM. docs/project.md section 4, "sv", steps 2 to 7.
 *
 * The KVM definitions come from sv/kvm_abi.h, our mirror of the UAPI
 * headers; no host header is included. References: the KVM API document
 * (Documentation/virt/kvm/api.rst) sections KVM_CREATE_VM (arm64 IPA size),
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
#include "sv/linux.h"

static void fail(const char* what, int64_t err) {
    print_str(SV_STDERR, "sv: ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, " failed: errno ");
    print_i64(SV_STDERR, -err);
    print_str(SV_STDERR, "\n");
}

static int64_t set_id_regs(struct vm* vm);
static int64_t vcpu_init(struct vm* vm);

static int64_t set_reg(struct vm* vm, uint64_t id, uint64_t value) {
    struct kvm_one_reg reg = { .id = id, .addr = (uint64_t)(uintptr_t)&value };
    return linux_ioctl(vm->vcpu_fd, KVM_SET_ONE_REG, &reg);
}

static int64_t get_reg(struct vm* vm, uint64_t id, uint64_t* value) {
    struct kvm_one_reg reg = { .id = id, .addr = (uint64_t)(uintptr_t)value };
    return linux_ioctl(vm->vcpu_fd, KVM_GET_ONE_REG, &reg);
}

int64_t vm_create(struct vm* vm) {
    vm->kvm_fd = linux_openat(LINUX_AT_FDCWD, "/dev/kvm", LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (vm->kvm_fd < 0) {
        fail("open /dev/kvm", vm->kvm_fd);
        return -1;
    }
    int64_t version = linux_ioctl(vm->kvm_fd, KVM_GET_API_VERSION, 0);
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
    /* Machine type 0: the default 40-bit IPA space; the cell map ends at 2 GiB. */
    vm->vm_fd = linux_ioctl(vm->kvm_fd, KVM_CREATE_VM, 0);
    if (vm->vm_fd < 0) {
        fail("KVM_CREATE_VM", vm->vm_fd);
        return -1;
    }
    /* api.rst 4.37 and 5, KVM_EXIT_ARM_NISV: a data abort the host cannot
     * decode, every store that is not a single register's, reaches sv as
     * VM_EXIT_FAULT instead of ending KVM_RUN with ENOSYS. A cell's first
     * store to a space window is such an abort as often as not (sv/space.c). */
    struct kvm_enable_cap cap;
    memset(&cap, 0, sizeof cap);
    cap.cap = KVM_CAP_ARM_NISV_TO_USER;
    int64_t r = linux_ioctl(vm->vm_fd, KVM_ENABLE_CAP, &cap);
    if (r < 0) {
        fail("KVM_ENABLE_CAP KVM_CAP_ARM_NISV_TO_USER", r);
        return -1;
    }
    return 0;
}

int64_t vm_alloc_host(uint64_t size, uint8_t** host) {
    if (size == 0 || size % SYS_MEMSLOT_ALIGN != 0) {
        print_str(SV_STDERR, "sv: host allocation is not whole 64 KiB units\n");
        return -1;
    }
    /* mmap returns host-page-aligned memory; over-allocate and round up to a
     * block, 2 MiB: a multiple of SYS_MEMSLOT_ALIGN on 4 KiB, 16 KiB and 64
     * KiB host kernels, and the alignment at which KVM maps a 2 MiB-aligned
     * IPA as one stage-2 block when the host backs it with a huge page
     * (docs/measurements/m2-step-8-huge-pages.md). */
    int64_t p = linux_mmap(
        size + SYS_BLOCK_SIZE,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS,
        -1);
    if (p < 0) {
        fail("mmap", p);
        return -1;
    }
    *host = (uint8_t*)(uintptr_t)(((uint64_t)p + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1));
    return 0;
}

int64_t vm_map(
    struct vm* vm, uint32_t slot, uint64_t ipa, uint64_t size, uint8_t* host, int writable) {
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
    int64_t r = linux_ioctl(vm->vm_fd, KVM_SET_USER_MEMORY_REGION, &region);
    if (r < 0) {
        fail("KVM_SET_USER_MEMORY_REGION", r);
        return -1;
    }
    return 0;
}

int64_t vm_map_ram(struct vm* vm, uint64_t ipa, uint64_t size, uint8_t** host) {
    if (vm_alloc_host(size, host) < 0) {
        return -1;
    }
    return vm_map(vm, 0, ipa, size, *host, 1);
}

int64_t vm_unmap(struct vm* vm, uint32_t slot) {
    /* api.rst 4.35: a region of size 0 deletes the slot. */
    struct kvm_userspace_memory_region region = {
        .slot = slot,
        .flags = 0,
        .guest_phys_addr = 0,
        .memory_size = 0,
        .userspace_addr = 0,
    };
    int64_t r = linux_ioctl(vm->vm_fd, KVM_SET_USER_MEMORY_REGION, &region);
    if (r < 0) {
        fail("KVM_SET_USER_MEMORY_REGION (delete)", r);
        return -1;
    }
    return 0;
}

int64_t vm_vcpu_create(struct vm* vm) {
    vm->vcpu_fd = linux_ioctl(vm->vm_fd, KVM_CREATE_VCPU, 0);
    if (vm->vcpu_fd < 0) {
        fail("KVM_CREATE_VCPU", vm->vcpu_fd);
        return -1;
    }
    int64_t size = linux_ioctl(vm->kvm_fd, KVM_GET_VCPU_MMAP_SIZE, 0);
    if (size < 0) {
        fail("KVM_GET_VCPU_MMAP_SIZE", size);
        return -1;
    }
    if ((uint64_t)size < sizeof(struct kvm_run)) {
        print_str(SV_STDERR, "sv: vCPU mmap size is smaller than struct kvm_run\n");
        return -1;
    }
    vm->run_size = (uint64_t)size;
    int64_t p = linux_mmap(
        vm->run_size, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_SHARED, vm->vcpu_fd);
    if (p < 0) {
        fail("mmap kvm_run", p);
        return -1;
    }
    vm->run = (void*)(uintptr_t)p;

    if (vcpu_init(vm) < 0) {
        return -1;
    }
    return set_id_regs(vm);
}

/* The host's preferred CPU type, and no optional features: EL1, AArch64,
 * powered on, PSCI 0.1 (api.rst, KVM_ARM_VCPU_INIT). The reset state is
 * EL1h with DAIF masked, all general registers zero, SCTLR_EL1 with the
 * MMU and caches off. */
static int64_t vcpu_init(struct vm* vm) {
    struct kvm_vcpu_init init;
    memset(&init, 0, sizeof init);
    int64_t r = linux_ioctl(vm->vm_fd, KVM_ARM_PREFERRED_TARGET, &init);
    if (r < 0) {
        fail("KVM_ARM_PREFERRED_TARGET", r);
        return -1;
    }
    memset(init.features, 0, sizeof init.features);
    r = linux_ioctl(vm->vcpu_fd, KVM_ARM_VCPU_INIT, &init);
    if (r < 0) {
        fail("KVM_ARM_VCPU_INIT", r);
        return -1;
    }
    return 0;
}

int64_t vm_destroy(struct vm* vm) {
    if (linux_munmap(vm->run, vm->run_size) < 0 || linux_close(vm->vcpu_fd) < 0
        || linux_close(vm->vm_fd) < 0 || linux_close(vm->kvm_fd) < 0)
    {
        print_str(SV_STDERR, "sv: cannot end a VM\n");
        return -1;
    }
    memset(vm, 0, sizeof *vm);
    return 0;
}

/* The store is in memory before the caller's signal goes out: the thread
 * it is for may take the signal outside KVM_RUN and then enter, on another
 * CPU, where only this field stops it (api.rst, "The kvm_run structure"). */
void vm_kick(struct vm* vm) {
    ((struct kvm_run*)vm->run)->immediate_exit = 1;
    __asm__ volatile("dmb ish" ::: "memory");
}

void vm_unkick(struct vm* vm) {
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
            fail(regs[i].name, r);
            return -1;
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
            return -1;
        }
    }
    return 0;
}

int64_t vm_set_entry(struct vm* vm, uint64_t pc, uint64_t x0) {
    int64_t r = set_reg(vm, KVM_REG_ARM_CORE_PC, pc);
    if (r < 0) {
        fail("KVM_SET_ONE_REG pc", r);
        return -1;
    }
    r = set_reg(vm, KVM_REG_ARM_CORE_X(0), x0);
    if (r < 0) {
        fail("KVM_SET_ONE_REG x0", r);
        return -1;
    }
    return 0;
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
