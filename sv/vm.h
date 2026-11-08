/* sv/vm.h: the thin layer over the host's virtualization API (docs/project.md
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
    VM_EXIT_MMIO,         /* a load or store, decoded, to an IPA with no memory behind it */
                          /* that the guest may access that way: the host completes it */
                          /* with what sv did, and the guest goes on after it */
    VM_EXIT_FAULT,        /* a data abort the host could not decode, to such an IPA: the */
                          /* instruction runs again when the vCPU is run */
    VM_EXIT_INTR,         /* interrupted by a signal; run again */
    VM_EXIT_SYSTEM_EVENT, /* the cell asked the host to shut down or reset; detail printed */
    VM_EXIT_FAILED,       /* the host could not run the vCPU; detail printed */
};

struct vm_exit {
    enum vm_exit_kind kind;
    uint64_t          addr;     /* MMIO, FAULT: the IPA */
    uint32_t          len;      /* MMIO: width in bytes, 1 to 8 */
    uint32_t          is_write; /* MMIO, FAULT: 1 for a store, 0 for a load */
    uint8_t           data[8];  /* MMIO store: the bytes stored, len of them, in memory order */
};

/* The VM, with a data abort the host cannot decode reported as VM_EXIT_FAULT. */
int64_t vm_create(struct vm* vm);
/* size bytes of zeroed host memory aligned to a block, SYS_BLOCK_SIZE, for memslots. */
int64_t vm_alloc_host(uint64_t size, uint8_t** host);
/* Memslot number slot: host memory from vm_alloc_host (or a SYS_MEMSLOT_ALIGN
 * aligned part of it) visible at ipa, writable or read-only to the guest; a
 * store to a read-only slot leaves as VM_EXIT_MMIO or VM_EXIT_FAULT. ipa and
 * size are multiples of SYS_MEMSLOT_ALIGN. The host maps a 2 MiB of it as
 * one stage-2 entry where host and IPA are aligned to 2 MiB and a huge page
 * backs it (docs/measurements.md, M2 step 8). A slot's read-only flag does
 * not change in place: vm_unmap and vm_map again. */
int64_t vm_map(
    struct vm* vm, uint32_t slot, uint64_t ipa, uint64_t size, uint8_t* host, int writable);
/* Removes memslot slot: the guest faults on its IPAs from now on. */
int64_t vm_unmap(struct vm* vm, uint32_t slot);
/* RAM: slot 0, fresh host memory, writable. *host receives the host mapping. */
int64_t vm_map_ram(struct vm* vm, uint64_t ipa, uint64_t size, uint8_t** host);
int64_t vm_vcpu_create(struct vm* vm);
/* Ends the VM: its vCPU, its memslots, its descriptors. The host memory
 * behind the memslots is the caller's and stays. The next cell in a slot
 * gets a VM made afresh (docs/m6.md 5): a vCPU re-initialized in place
 * came up with x0 zero on this host, and a new VM costs a few
 * milliseconds. */
int64_t vm_destroy(struct vm* vm);
int64_t vm_set_entry(struct vm* vm, uint64_t pc, uint64_t x0);
/* The next vm_run returns at once with VM_EXIT_INTR, whether the vCPU is
 * running or about to: with a signal to its thread, how a running cell is
 * stopped (docs/m6.md 5). Cleared by vm_vcpu_reset. */
void vm_kick(struct vm* vm);
/* Runs the vCPU until it exits and describes the exit. MMIO loads read as
 * zero (M0 policy: docs/project.md section 4, step 7) unless vm_load_reply says
 * otherwise before the next run; an MMIO store's bytes are in the exit,
 * for the caller to store where it decides. */
void vm_run(struct vm* vm, struct vm_exit* exit);
/* After a VM_EXIT_MMIO load: the len bytes (the exit's len) the load
 * completes with when the vCPU runs next, in memory order. */
void vm_load_reply(struct vm* vm, const uint8_t* data, uint32_t len);
/* pc, x0..x30, sp_el1 and pstate to stderr. */
void vm_dump_regs(struct vm* vm);

#endif /* SV_VM_H */
