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
                          /* that the guest may access that way: the host completes it, */
                          /* a store dropped and a load zero, and the guest goes on */
                          /* after it, unless vm_access_again says otherwise */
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
 * backs it (docs/measurements/m2-step-8-huge-pages.md). A slot's read-only
 * flag does not change in place: vm_unmap and vm_map again. */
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
 * running or about to: with a signal to the thread that runs it, how a
 * running cell is stopped (docs/m6.md 5) and how a thread is taken out of
 * a vCPU it borrowed (docs/m3.md 2). It stays so until vm_unkick. Not
 * called while vm_access_again runs, which uses the same field of the
 * host's record. */
void vm_kick(struct vm* vm);
/* Takes a kick back, for a vCPU that is to run on: the next vm_run enters
 * the cell again. The same rule about vm_access_again. */
void vm_unkick(struct vm* vm);
/* Runs the vCPU until it exits and describes the exit. An MMIO load reads
 * as zero (M0 policy: docs/project.md section 4, step 7) and an MMIO store
 * is dropped, unless vm_access_again is called before the next run. */
void vm_run(struct vm* vm, struct vm_exit* exit);
/* After a VM_EXIT_MMIO, before the vCPU is run again: the access is not
 * completed. The vCPU's registers are as they were before the instruction,
 * which runs again when the vCPU is run next, as after a VM_EXIT_FAULT:
 * for the caller that gave the IPA memory meanwhile (docs/m3.md 4). */
int64_t vm_access_again(struct vm* vm);
/* pc, x0..x30, sp_el1 and pstate to stderr. */
void vm_dump_regs(struct vm* vm);

#endif /* SV_VM_H */
