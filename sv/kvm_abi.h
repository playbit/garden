/* sv/kvm_abi.h: the KVM interface sv uses, mirrored from the Linux UAPI
 * headers <linux/kvm.h>, <asm/kvm.h> (arm64) and <asm-generic/ioctl.h>, and
 * from the KVM API document (Documentation/virt/kvm/api.rst). Interfaces are
 * not code (AGENTS.md section 1); with this file sv includes no host header.
 *
 * Only what sv uses is here. Every struct is laid out as the kernel defines
 * it. The static assertions pin the ioctl numbers to the values the UAPI
 * headers expand to on arm64 (read from a Linux 6.8 host while M0 was built)
 * and the struct offsets sv depends on, so a transcription slip fails the
 * build rather than an ioctl.
 */
#ifndef SV_KVM_ABI_H
#define SV_KVM_ABI_H

#include <stddef.h>
#include <stdint.h>

/* <asm-generic/ioctl.h>: nr in bits 0..7, type in 8..15, size in 16..29,
 * direction in 30..31 (1 = userspace writes the argument, 2 = reads it).
 * KVMIO, the type, is 0xAE. */
#define KVM_IOC(dir, nr, size) \
    (((uint64_t)(dir) << 30) | ((uint64_t)(size) << 16) | ((uint64_t)0xAE << 8) | (uint64_t)(nr))
#define KVM_IO(nr)        KVM_IOC(0, nr, 0)
#define KVM_IOR(nr, type) KVM_IOC(2, nr, sizeof(type))
#define KVM_IOW(nr, type) KVM_IOC(1, nr, sizeof(type))

/* api.rst 4.1: the stable API version. */
#define KVM_API_VERSION 12

/* api.rst 4.35 KVM_SET_USER_MEMORY_REGION. With KVM_MEM_READONLY in flags
 * the guest may read the slot and every write leaves: as KVM_EXIT_MMIO when
 * the host decoded the store, as KVM_EXIT_ARM_NISV otherwise (below). The
 * flag cannot change on an existing slot (virt/kvm/kvm_main.c,
 * kvm_set_memory_region: EINVAL), so sv deletes a slot and makes it again
 * to open or close a space window (sv/space.c). */
#define KVM_MEM_READONLY (1u << 1)
struct kvm_userspace_memory_region {
    uint32_t slot;
    uint32_t flags;
    uint64_t guest_phys_addr;
    uint64_t memory_size;    /* bytes */
    uint64_t userspace_addr; /* start of the userspace allocated memory */
};

/* api.rst 4.82 KVM_ARM_VCPU_INIT, 4.83 KVM_ARM_PREFERRED_TARGET. */
struct kvm_vcpu_init {
    uint32_t target;
    uint32_t features[7];
};

/* api.rst 4.68 KVM_SET_ONE_REG, 4.69 KVM_GET_ONE_REG. */
struct kvm_one_reg {
    uint64_t id;
    uint64_t addr;
};

/* api.rst 4.37 KVM_ENABLE_CAP, as a VM ioctl: the capability, flags zero,
 * no arguments for the one sv enables. KVM_CAP_ARM_NISV_TO_USER (api.rst
 * 5, KVM_EXIT_ARM_NISV): a data abort the host cannot decode leaves as that
 * exit instead of ending KVM_RUN with ENOSYS (api.rst 4.10). */
struct kvm_enable_cap {
    uint32_t cap;
    uint32_t flags;
    uint64_t args[4];
    uint8_t  pad[64];
};
#define KVM_CAP_ARM_NISV_TO_USER 177
/* api.rst 4.32 KVM_SET_VCPU_EVENTS, arm64: with ext_dabt_pending set after
 * a KVM_EXIT_MMIO or KVM_EXIT_ARM_NISV, the host gives the guest a
 * synchronous external abort in the access's place, FAR_EL1 the faulting
 * VA, and does not complete the access (Linux 7.3.3, arch/arm64/kvm/
 * guest.c, __kvm_arm_vcpu_set_events; mmio.c, kvm_handle_mmio_return).
 * Every other field zero. The host has it when KVM_CHECK_EXTENSION (api.rst
 * 4.4, on /dev/kvm) says KVM_CAP_ARM_INJECT_EXT_DABT. */
struct kvm_vcpu_events {
    struct {
        uint8_t  serror_pending;
        uint8_t  serror_has_esr;
        uint8_t  ext_dabt_pending;
        uint8_t  pad[5];
        uint64_t serror_esr;
    } exception;
    uint32_t reserved[12];
};
#define KVM_CAP_ARM_INJECT_EXT_DABT 178

/* System ioctls, on the /dev/kvm descriptor. */
#define KVM_GET_API_VERSION    KVM_IO(0x00)
#define KVM_CREATE_VM          KVM_IO(0x01)
#define KVM_CHECK_EXTENSION    KVM_IO(0x03)
#define KVM_GET_VCPU_MMAP_SIZE KVM_IO(0x04)
/* VM ioctls. */
#define KVM_CREATE_VCPU            KVM_IO(0x41)
#define KVM_SET_USER_MEMORY_REGION KVM_IOW(0x46, struct kvm_userspace_memory_region)
#define KVM_ENABLE_CAP             KVM_IOW(0xa3, struct kvm_enable_cap)
#define KVM_ARM_PREFERRED_TARGET   KVM_IOR(0xaf, struct kvm_vcpu_init)
/* vCPU ioctls. */
#define KVM_RUN             KVM_IO(0x80)
#define KVM_GET_ONE_REG     KVM_IOW(0xab, struct kvm_one_reg) /* _IOW in the kernel too */
#define KVM_SET_ONE_REG     KVM_IOW(0xac, struct kvm_one_reg)
#define KVM_ARM_VCPU_INIT   KVM_IOW(0xae, struct kvm_vcpu_init)
#define KVM_SET_VCPU_EVENTS KVM_IOW(0xa0, struct kvm_vcpu_events)

_Static_assert(KVM_GET_API_VERSION == 0xAE00, "KVM_GET_API_VERSION");
_Static_assert(KVM_CREATE_VM == 0xAE01, "KVM_CREATE_VM");
_Static_assert(KVM_CHECK_EXTENSION == 0xAE03, "KVM_CHECK_EXTENSION");
_Static_assert(KVM_GET_VCPU_MMAP_SIZE == 0xAE04, "KVM_GET_VCPU_MMAP_SIZE");
_Static_assert(KVM_CREATE_VCPU == 0xAE41, "KVM_CREATE_VCPU");
_Static_assert(KVM_SET_USER_MEMORY_REGION == 0x4020AE46, "KVM_SET_USER_MEMORY_REGION");
_Static_assert(KVM_ENABLE_CAP == 0x4068AEA3, "KVM_ENABLE_CAP");
_Static_assert(KVM_ARM_PREFERRED_TARGET == 0x8020AEAF, "KVM_ARM_PREFERRED_TARGET");
_Static_assert(KVM_RUN == 0xAE80, "KVM_RUN");
_Static_assert(KVM_GET_ONE_REG == 0x4010AEAB, "KVM_GET_ONE_REG");
_Static_assert(KVM_SET_ONE_REG == 0x4010AEAC, "KVM_SET_ONE_REG");
_Static_assert(KVM_ARM_VCPU_INIT == 0x4020AEAE, "KVM_ARM_VCPU_INIT");
_Static_assert(KVM_SET_VCPU_EVENTS == 0x4040AEA0, "KVM_SET_VCPU_EVENTS");
_Static_assert(
    sizeof(struct kvm_vcpu_events) == 64
        && offsetof(struct kvm_vcpu_events, exception.ext_dabt_pending) == 2,
    "kvm_vcpu_events");

/* api.rst 5, "The kvm_run structure": exit reasons sv handles by name. */
#define KVM_EXIT_MMIO           6
#define KVM_EXIT_FAIL_ENTRY     9
#define KVM_EXIT_INTR           10
#define KVM_EXIT_INTERNAL_ERROR 17
#define KVM_EXIT_SYSTEM_EVENT   24
#define KVM_EXIT_ARM_NISV       28

/* The part of struct kvm_run that sv reads. The kernel's struct goes on
 * after the union (register copies, 2352 bytes in all); sv maps the size
 * KVM_GET_VCPU_MMAP_SIZE reports and touches only these fields. */
struct kvm_run {
    uint8_t  request_interrupt_window;
    uint8_t  immediate_exit;
    uint8_t  padding1[6];
    uint32_t exit_reason;
    uint8_t  ready_for_interrupt_injection;
    uint8_t  if_flag;
    uint16_t flags;
    uint64_t cr8;
    uint64_t apic_base;
    union {
        struct {
            uint64_t hardware_entry_failure_reason;
            uint32_t cpu;
        } fail_entry;
        struct {
            uint64_t phys_addr;
            uint8_t  data[8]; /* a store's bytes, len of them, in memory order */
            uint32_t len;
            uint8_t  is_write;
        } mmio;
        struct { /* KVM_EXIT_ARM_NISV: ESR_EL2's ISS, the bits valid without a syndrome */
            uint64_t esr_iss;
            uint64_t fault_ipa;
        } arm_nisv;
        struct {
            uint32_t suberror;
            uint32_t ndata;
            uint64_t data[16];
        } internal;
        struct {
            uint32_t type;
            uint32_t ndata;
            uint64_t data[16];
        } system_event;
        uint8_t padding[256];
    };
};

_Static_assert(offsetof(struct kvm_run, exit_reason) == 8, "kvm_run.exit_reason");
_Static_assert(offsetof(struct kvm_run, mmio) == 32, "kvm_run union");
_Static_assert(sizeof(struct kvm_run) == 32 + 256, "the prefix of kvm_run sv uses");

/* Register ids for KVM_GET_ONE_REG and KVM_SET_ONE_REG (api.rst 4.68, "arm64
 * core/FP-SIMD registers"): KVM_REG_ARM64 | KVM_REG_SIZE_U64 | KVM_REG_ARM_CORE
 * | the register's offset in struct kvm_regs in 32-bit units. X0 is ...0000
 * and each Xn is 2 units further; PC is ...0040, PSTATE ...0042, SP_EL1
 * ...0044. */
#define KVM_REG_ARM64           0x6000000000000000ULL
#define KVM_REG_SIZE_U64        0x0030000000000000ULL
#define KVM_REG_ARM_CORE        0x0000000000100000ULL /* coproc 0x0010 << 16 */
#define KVM_REG_ARM_CORE_BASE   (KVM_REG_ARM64 | KVM_REG_SIZE_U64 | KVM_REG_ARM_CORE)
#define KVM_REG_ARM_CORE_X(n)   (KVM_REG_ARM_CORE_BASE | (2 * (uint64_t)(n)))
#define KVM_REG_ARM_CORE_PC     (KVM_REG_ARM_CORE_BASE | 0x40)
#define KVM_REG_ARM_CORE_PSTATE (KVM_REG_ARM_CORE_BASE | 0x42)
#define KVM_REG_ARM_CORE_SP_EL1 (KVM_REG_ARM_CORE_BASE | 0x44)

/* System registers (api.rst 4.68, "arm64 system registers"): KVM_REG_ARM64 |
 * KVM_REG_SIZE_U64 | KVM_REG_ARM64_SYSREG | op0 << 14 | op1 << 11 | crn << 7
 * | crm << 3 | op2. The ID registers sv writes to the baseline are the
 * op0 = 3, op1 = 0, crn = 0 group: crm 4 (PFR), 6 (ISAR), 7 (MMFR). */
#define KVM_REG_ARM64_SYSREG 0x0000000000130000ULL /* coproc 0x0013 << 16 */
#define KVM_REG_ARM64_SYS(op0, op1, crn, crm, op2)                                     \
    (KVM_REG_ARM64 | KVM_REG_SIZE_U64 | KVM_REG_ARM64_SYSREG | ((uint64_t)(op0) << 14) \
     | ((uint64_t)(op1) << 11) | ((uint64_t)(crn) << 7) | ((uint64_t)(crm) << 3)       \
     | (uint64_t)(op2))
#define KVM_REG_ID_AA64PFR0_EL1  KVM_REG_ARM64_SYS(3, 0, 0, 4, 0)
#define KVM_REG_ID_AA64PFR1_EL1  KVM_REG_ARM64_SYS(3, 0, 0, 4, 1)
#define KVM_REG_ID_AA64ISAR0_EL1 KVM_REG_ARM64_SYS(3, 0, 0, 6, 0)
#define KVM_REG_ID_AA64ISAR1_EL1 KVM_REG_ARM64_SYS(3, 0, 0, 6, 1)
#define KVM_REG_ID_AA64ISAR2_EL1 KVM_REG_ARM64_SYS(3, 0, 0, 6, 2)
#define KVM_REG_ID_AA64MMFR0_EL1 KVM_REG_ARM64_SYS(3, 0, 0, 7, 0)
#define KVM_REG_ID_AA64MMFR1_EL1 KVM_REG_ARM64_SYS(3, 0, 0, 7, 1)
#define KVM_REG_ID_AA64MMFR2_EL1 KVM_REG_ARM64_SYS(3, 0, 0, 7, 2)

_Static_assert(KVM_REG_ID_AA64PFR0_EL1 == 0x603000000013C020ULL, "ID_AA64PFR0_EL1 id");
_Static_assert(KVM_REG_ID_AA64MMFR2_EL1 == 0x603000000013C03AULL, "ID_AA64MMFR2_EL1 id");
_Static_assert(KVM_REG_ARM_CORE_X(0) == 0x6030000000100000ULL, "X0 id");
_Static_assert(KVM_REG_ARM_CORE_X(30) == 0x603000000010003CULL, "X30 id");
_Static_assert(KVM_REG_ARM_CORE_PC == 0x6030000000100040ULL, "PC id");

#endif /* SV_KVM_ABI_H */
