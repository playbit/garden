/* sv/vm.h: the thin layer over the host's virtualization API (idea.md
 * decision 2). Everything KVM-specific is in sv/vm_kvm.c; nothing else in sv
 * names KVM. One vCPU per VM in M0.
 *
 * Every function that fails prints why (stderr) and returns -1; 0 otherwise.
 */
#ifndef SV_VM_H
#define SV_VM_H

#include <stdint.h>

struct vm {
    int64_t  kvm_fd;
    int64_t  vm_fd;
    int64_t  vcpu_fd;
    void*    run; /* the host's per-vCPU exit record (struct kvm_run) */
    uint64_t run_size;
};

enum vm_exit_kind {
    VM_EXIT_MMIO,         /* a load or store to an IPA with no memory behind it */
    VM_EXIT_INTR,         /* interrupted by a signal; run again */
    VM_EXIT_SYSTEM_EVENT, /* the cell asked the host to shut down or reset; detail printed */
    VM_EXIT_FAILED,       /* the host could not run the vCPU; detail printed */
};

struct vm_exit {
    enum vm_exit_kind kind;
    uint64_t          addr;     /* MMIO: the IPA */
    uint32_t          len;      /* MMIO: width in bytes */
    uint32_t          is_write; /* MMIO: 1 for a store, 0 for a load */
};

int64_t vm_create(struct vm* vm);
/* size bytes of zeroed host memory aligned to a block, SYS_BLOCK_SIZE, for memslots. */
int64_t vm_alloc_host(uint64_t size, uint8_t** host);
/* Memslot number slot: host memory from vm_alloc_host (or a SYS_MEMSLOT_ALIGN
 * aligned part of it) visible at ipa, writable or read-only to the guest,
 * with the host keeping a log of the pages the guest writes when log_dirty
 * (writable only). ipa and size are multiples of SYS_MEMSLOT_ALIGN. */
int64_t vm_map(
    struct vm* vm,
    uint32_t   slot,
    uint64_t   ipa,
    uint64_t   size,
    uint8_t*   host,
    int        writable,
    int        log_dirty);
/* Removes memslot slot: the guest faults on its IPAs from now on. A logged
 * slot's dirty log goes with it, so the caller reads it first. */
int64_t vm_unmap(struct vm* vm, uint32_t slot);
/* RAM: slot 0, fresh host memory, writable, logged: a cell's RAM is a space
 * (docs/m2.md 1). *host receives the host mapping. */
int64_t vm_map_ram(struct vm* vm, uint64_t ipa, uint64_t size, uint8_t** host);
/* The pages of a logged memslot the guest wrote since it was mapped or last
 * asked, one bit per SYS_PAGE_SIZE page from the slot's first page, into
 * bitmap, which holds size bytes: the slot's pages rounded up to 64, over
 * 8. The host's record is cleared, so the next answer is the writes after
 * this one. Writes by sv itself through the host mapping are not in it. */
int64_t vm_dirty_pages(struct vm* vm, uint32_t slot, uint64_t* bitmap, uint64_t size);
int64_t vm_vcpu_create(struct vm* vm);
int64_t vm_set_entry(struct vm* vm, uint64_t pc, uint64_t x0);
/* Runs the vCPU until it exits and describes the exit. MMIO loads read as
 * zero (M0 policy: idea.md section 4, step 7). */
void vm_run(struct vm* vm, struct vm_exit* exit);
/* pc, x0..x30, sp_el1 and pstate to stderr. */
void vm_dump_regs(struct vm* vm);

#endif /* SV_VM_H */
