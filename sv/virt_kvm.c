/* sv/virt_kvm.c: sv/virt.h on Linux KVM. idea.md section 4, "sv", steps 2 to 7.
 *
 * The KVM definitions come from sv/kvm_abi.h, our mirror of the UAPI
 * headers; no host header is included. References: the KVM API document
 * (Documentation/virt/kvm/api.rst) sections KVM_CREATE_VM (arm64 IPA size),
 * KVM_SET_USER_MEMORY_REGION, KVM_ARM_PREFERRED_TARGET, KVM_ARM_VCPU_INIT,
 * KVM_SET_ONE_REG (arm64 core register ids), KVM_RUN and "The kvm_run
 * structure".
 */
#include "sv/virt.h"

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

static int64_t set_id_regs(struct virt* virt);

static int64_t set_reg(struct virt* virt, uint64_t id, uint64_t value) {
    struct kvm_one_reg reg = { .id = id, .addr = (uint64_t)(uintptr_t)&value };
    return linux_ioctl(virt->vcpu_fd, KVM_SET_ONE_REG, &reg);
}

static int64_t get_reg(struct virt* virt, uint64_t id, uint64_t* value) {
    struct kvm_one_reg reg = { .id = id, .addr = (uint64_t)(uintptr_t)value };
    return linux_ioctl(virt->vcpu_fd, KVM_GET_ONE_REG, &reg);
}

int64_t virt_create(struct virt* virt) {
    virt->kvm_fd = linux_openat(LINUX_AT_FDCWD, "/dev/kvm", LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (virt->kvm_fd < 0) {
        fail("open /dev/kvm", virt->kvm_fd);
        return -1;
    }
    int64_t version = linux_ioctl(virt->kvm_fd, KVM_GET_API_VERSION, 0);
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
    virt->vm_fd = linux_ioctl(virt->kvm_fd, KVM_CREATE_VM, 0);
    if (virt->vm_fd < 0) {
        fail("KVM_CREATE_VM", virt->vm_fd);
        return -1;
    }
    return 0;
}

int64_t virt_alloc_host(uint64_t size, uint8_t** host) {
    if (size == 0 || size % SYS_MEMSLOT_ALIGN != 0) {
        print_str(SV_STDERR, "sv: host allocation is not whole 64 KiB units\n");
        return -1;
    }
    /* mmap returns host-page-aligned memory; over-allocate and round up so the
     * result is 64 KiB aligned on 4 KiB, 16 KiB and 64 KiB host kernels. */
    int64_t p = linux_mmap(
        size + SYS_MEMSLOT_ALIGN,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS,
        -1);
    if (p < 0) {
        fail("mmap", p);
        return -1;
    }
    *host = (uint8_t*)(uintptr_t)(((uint64_t)p + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1));
    return 0;
}

int64_t virt_map(
    struct virt* virt,
    uint32_t     slot,
    uint64_t     ipa,
    uint64_t     size,
    uint8_t*     host,
    int          writable,
    int          log_dirty) {
    if (ipa % SYS_MEMSLOT_ALIGN != 0 || size % SYS_MEMSLOT_ALIGN != 0 || size == 0
        || (uint64_t)(uintptr_t)host % SYS_MEMSLOT_ALIGN != 0)
    {
        print_str(SV_STDERR, "sv: memslot is not 64 KiB aligned\n");
        return -1;
    }
    if (log_dirty && !writable) {
        print_str(SV_STDERR, "sv: a read-only memslot has no writes to log\n");
        return -1;
    }
    struct kvm_userspace_memory_region region = {
        .slot = slot,
        .flags = (writable ? 0 : KVM_MEM_READONLY) | (log_dirty ? KVM_MEM_LOG_DIRTY_PAGES : 0),
        .guest_phys_addr = ipa,
        .memory_size = size,
        .userspace_addr = (uint64_t)(uintptr_t)host,
    };
    int64_t r = linux_ioctl(virt->vm_fd, KVM_SET_USER_MEMORY_REGION, &region);
    if (r < 0) {
        fail("KVM_SET_USER_MEMORY_REGION", r);
        return -1;
    }
    return 0;
}

int64_t virt_map_ram(struct virt* virt, uint64_t ipa, uint64_t size, uint8_t** host) {
    if (virt_alloc_host(size, host) < 0) {
        return -1;
    }
    return virt_map(virt, 0, ipa, size, *host, 1, 1);
}

int64_t virt_unmap(struct virt* virt, uint32_t slot) {
    /* api.rst 4.35: a region of size 0 deletes the slot. */
    struct kvm_userspace_memory_region region = {
        .slot = slot,
        .flags = 0,
        .guest_phys_addr = 0,
        .memory_size = 0,
        .userspace_addr = 0,
    };
    int64_t r = linux_ioctl(virt->vm_fd, KVM_SET_USER_MEMORY_REGION, &region);
    if (r < 0) {
        fail("KVM_SET_USER_MEMORY_REGION (delete)", r);
        return -1;
    }
    return 0;
}

int64_t virt_dirty_pages(struct virt* virt, uint32_t slot, uint64_t* bitmap, uint64_t size) {
    memset(bitmap, 0, size);
    struct kvm_dirty_log log = {
        .slot = slot,
        .padding1 = 0,
        .dirty_bitmap = (uint64_t)(uintptr_t)bitmap,
    };
    int64_t r = linux_ioctl(virt->vm_fd, KVM_GET_DIRTY_LOG, &log);
    if (r < 0) {
        fail("KVM_GET_DIRTY_LOG", r);
        return -1;
    }
    return 0;
}

int64_t virt_vcpu_create(struct virt* virt) {
    virt->vcpu_fd = linux_ioctl(virt->vm_fd, KVM_CREATE_VCPU, 0);
    if (virt->vcpu_fd < 0) {
        fail("KVM_CREATE_VCPU", virt->vcpu_fd);
        return -1;
    }
    int64_t size = linux_ioctl(virt->kvm_fd, KVM_GET_VCPU_MMAP_SIZE, 0);
    if (size < 0) {
        fail("KVM_GET_VCPU_MMAP_SIZE", size);
        return -1;
    }
    if ((uint64_t)size < sizeof(struct kvm_run)) {
        print_str(SV_STDERR, "sv: vCPU mmap size is smaller than struct kvm_run\n");
        return -1;
    }
    virt->run_size = (uint64_t)size;
    int64_t p = linux_mmap(
        virt->run_size, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_SHARED, virt->vcpu_fd);
    if (p < 0) {
        fail("mmap kvm_run", p);
        return -1;
    }
    virt->run = (void*)(uintptr_t)p;

    /* The host's preferred CPU type, and no optional features: EL1, AArch64,
     * powered on, PSCI 0.1 (api.rst, KVM_ARM_VCPU_INIT). The reset state is
     * EL1h with DAIF masked, all general registers zero, SCTLR_EL1 with the
     * MMU and caches off. */
    struct kvm_vcpu_init init;
    memset(&init, 0, sizeof init);
    int64_t r = linux_ioctl(virt->vm_fd, KVM_ARM_PREFERRED_TARGET, &init);
    if (r < 0) {
        fail("KVM_ARM_PREFERRED_TARGET", r);
        return -1;
    }
    memset(init.features, 0, sizeof init.features);
    r = linux_ioctl(virt->vcpu_fd, KVM_ARM_VCPU_INIT, &init);
    if (r < 0) {
        fail("KVM_ARM_VCPU_INIT", r);
        return -1;
    }
    return set_id_regs(virt);
}

/* The ID registers a cell sees are the baseline (cell/sys.h, docs/m1.md
 * 2.6): each is written as (host & ~mask) | value before the vCPU runs
 * (writable since Linux 6.7, api.rst 4.68: a VM may lower a feature, never
 * raise one), and read back to be sure the host took it. */
static int64_t set_id_regs(struct virt* virt) {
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
        int64_t  r = get_reg(virt, regs[i].id, &host);
        if (r < 0) {
            fail(regs[i].name, r);
            return -1;
        }
        uint64_t want = (host & ~regs[i].mask) | regs[i].value;
        if (want == host) {
            continue;
        }
        r = set_reg(virt, regs[i].id, want);
        uint64_t got = 0;
        if (r >= 0) {
            r = get_reg(virt, regs[i].id, &got);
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

int64_t virt_set_entry(struct virt* virt, uint64_t pc, uint64_t x0) {
    int64_t r = set_reg(virt, KVM_REG_ARM_CORE_PC, pc);
    if (r < 0) {
        fail("KVM_SET_ONE_REG pc", r);
        return -1;
    }
    r = set_reg(virt, KVM_REG_ARM_CORE_X(0), x0);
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
        case LINUX_ENOSYS:
            print_str(
                SV_STDERR,
                " (data abort outside memslots without a syndrome: not a single-register access)");
            break;
        case LINUX_ENOEXEC:
            print_str(SV_STDERR, " (instruction fetch from an IPA with no memory)");
            break;
        case LINUX_EFAULT: print_str(SV_STDERR, " (host translation fault)"); break;
        default:           break;
    }
    print_str(SV_STDERR, "\n");
}

void virt_run(struct virt* virt, struct virt_exit* exit) {
    struct kvm_run* run = virt->run;
    exit->addr = 0;
    exit->len = 0;
    exit->is_write = 0;
    int64_t r = linux_ioctl(virt->vcpu_fd, KVM_RUN, 0);
    if (r < 0) {
        if (r == -LINUX_EINTR) {
            exit->kind = VIRT_EXIT_INTR;
            return;
        }
        print_run_error(r);
        exit->kind = VIRT_EXIT_FAILED;
        return;
    }
    switch (run->exit_reason) {
        case KVM_EXIT_MMIO:
            exit->kind = VIRT_EXIT_MMIO;
            exit->addr = run->mmio.phys_addr;
            exit->len = run->mmio.len;
            exit->is_write = run->mmio.is_write;
            if (!run->mmio.is_write) {
                memset(run->mmio.data, 0, sizeof run->mmio.data); /* loads read as zero */
            }
            return;
        case KVM_EXIT_INTR: exit->kind = VIRT_EXIT_INTR; return;
        case KVM_EXIT_SYSTEM_EVENT:
            print_str(SV_STDERR, "sv: KVM_EXIT_SYSTEM_EVENT type ");
            print_u64(SV_STDERR, run->system_event.type);
            print_str(SV_STDERR, " (1 shutdown, 2 reset, 3 crash)\n");
            exit->kind = VIRT_EXIT_SYSTEM_EVENT;
            return;
        case KVM_EXIT_FAIL_ENTRY:
            print_str(SV_STDERR, "sv: KVM_EXIT_FAIL_ENTRY hardware_entry_failure_reason ");
            print_hex(SV_STDERR, run->fail_entry.hardware_entry_failure_reason);
            print_str(SV_STDERR, "\n");
            exit->kind = VIRT_EXIT_FAILED;
            return;
        case KVM_EXIT_INTERNAL_ERROR:
            print_str(SV_STDERR, "sv: KVM_EXIT_INTERNAL_ERROR suberror ");
            print_u64(SV_STDERR, run->internal.suberror);
            print_str(SV_STDERR, "\n");
            exit->kind = VIRT_EXIT_FAILED;
            return;
        default:
            print_str(SV_STDERR, "sv: unexpected KVM exit_reason ");
            print_u64(SV_STDERR, run->exit_reason);
            print_str(SV_STDERR, "\n");
            exit->kind = VIRT_EXIT_FAILED;
            return;
    }
}

static void dump_one(struct virt* virt, const char* name, uint64_t id) {
    uint64_t value = 0;
    print_str(SV_STDERR, name);
    print_str(SV_STDERR, "=");
    if (get_reg(virt, id, &value) < 0) {
        print_str(SV_STDERR, "?");
    } else {
        print_hex(SV_STDERR, value);
    }
}

void virt_dump_regs(struct virt* virt) {
    static const char* const names[31] = {
        "x0",  "x1",  "x2",  "x3",  "x4",  "x5",  "x6",  "x7",  "x8",  "x9",  "x10",
        "x11", "x12", "x13", "x14", "x15", "x16", "x17", "x18", "x19", "x20", "x21",
        "x22", "x23", "x24", "x25", "x26", "x27", "x28", "x29", "x30"
    };
    print_str(SV_STDERR, "sv: registers:\n  ");
    dump_one(virt, "pc", KVM_REG_ARM_CORE_PC);
    print_str(SV_STDERR, " ");
    dump_one(virt, "sp_el1", KVM_REG_ARM_CORE_SP_EL1);
    print_str(SV_STDERR, " ");
    dump_one(virt, "pstate", KVM_REG_ARM_CORE_PSTATE);
    print_str(SV_STDERR, "\n");
    for (uint64_t i = 0; i < 31; i++) {
        print_str(SV_STDERR, i % 4 == 0 ? "  " : " ");
        dump_one(virt, names[i], KVM_REG_ARM_CORE_X(i));
        if (i % 4 == 3 || i == 30) {
            print_str(SV_STDERR, "\n");
        }
    }
}
