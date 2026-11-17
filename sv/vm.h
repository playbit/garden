/* sv/vm.h: the thin layer over the host's virtualization API (docs/project.md
 * decision 2). Everything KVM-specific is in sv/vm_kvm.c; nothing else in sv
 * names KVM. One vCPU per VM in M0.
 *
 * Every function that fails prints why (stderr) and returns -1; 0 otherwise.
 * The two a cell's start calls at run time, vm_ram_alloc and vm_make,
 * describe the refusal instead of printing the call, since a host that
 * refuses a cell is a result for whoever asked (docs/m6.md 5), not the end
 * of sv. One line they do print: an ID register the host cannot set to
 * the ISA baseline, with the values, which no errno says; that refusal's
 * errno is EINVAL when the host took the write and kept another value.
 */
#ifndef SV_VM_H
#define SV_VM_H

#include <stdint.h>

struct vm {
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

/* The host's virtualization, once, before any VM: its descriptor, which
 * every VM is made through, its API's version checked, the size of a
 * vCPU's exit record. */
int64_t vm_init(void);
/* size bytes of zeroed host memory aligned to a block, SYS_BLOCK_SIZE, for memslots. */
int64_t vm_alloc_host(uint64_t size, uint8_t** host);
/* The same for a range that may be wider than the machine's memory, of
 * which sv promises only the parts it puts something in (sv/room.h). The
 * host refuses one mapping larger than the memory it has when it counts
 * the mapping against it (Linux 7.3.3, mm/util.c:972, __vm_enough_memory
 * under OVERCOMMIT_GUESS), and does not count one made with MAP_NORESERVE
 * (mm/vma.c:2463, accountable_mapping): sv's own count is the one that
 * refuses. */
int64_t vm_alloc_host_wide(uint64_t size, uint8_t** host);

/* What of a cell the host refused, and by which call with which errno,
 * negative: for the caller to print (vm_refusal_print) or to count. */
enum vm_part {
    VM_PART_RAM,  /* the memory, or its place in the VM */
    VM_PART_VM,   /* the VM itself */
    VM_PART_VCPU, /* its vCPU: the descriptor, the exit record, the registers */
};
struct vm_refusal {
    enum vm_part part;
    const char*  call;
    int64_t      err;
};
/* "sv: <call> failed: errno <n>". */
void vm_refusal_print(const struct vm_refusal* why);
/* vm_alloc_host for a VM's RAM, with its first small_head bytes and its
 * last small_tail on the host's small pages, whatever the host's policy
 * for huge ones: what a guest touches there costs the host a page and one
 * stage-2 fault each, and what it touches between them a huge page, 2 MiB
 * and one fault, where the host has them. Both are whole blocks that do
 * not overlap; or both are 0, for the host's policy throughout. 0, or -1
 * with *why and nothing mapped. */
int64_t vm_ram_alloc(
    uint64_t           size,
    uint64_t           small_head,
    uint64_t           small_tail,
    uint8_t**          host,
    struct vm_refusal* why);
/* A part of a VM's memory, a memslot: host, size bytes of memory from
 * vm_ram_alloc or a SYS_MEMSLOT_ALIGN aligned part of it, at ipa,
 * writable, as memslot number slot. */
struct vm_region {
    uint32_t slot;
    uint64_t ipa;
    uint64_t size;
    uint8_t* host;
};
/* Host memory for an extent of a cell's RAM past its first GiB (sv/cell.c,
 * ram_extent_of), and for a Memory object of a block or more (sv/cap.c,
 * object_create_memory): size bytes, a multiple of SYS_BLOCK_SIZE, at *host,
 * block-aligned so that the host maps its blocks as stage-2 blocks, in a
 * mapping that begins at *mapping, which vm_extent_free takes with the
 * same size and gives back, pages and addresses. No page of it is backed
 * until a cell touches it. 0, or the negative errno when the host refuses
 * the mapping; a refused unmapping is no result: sv ends. */
int64_t vm_extent_alloc(uint64_t size, uint8_t** host, uint8_t** mapping);
void    vm_extent_free(uint8_t* mapping, uint64_t size);
/* A VM, whole: the VM, with a data abort the host cannot decode reported
 * as VM_EXIT_FAULT; the count regions of its memory, each a memslot; and
 * its vCPU, with the ISA baseline (cell/sys.h), at pc with x0. 0; or -1
 * with *why, and nothing of it left: every descriptor it opened closed,
 * the exit record unmapped, *vm with no record and no descriptor. The memory is the caller's either
 * way. */
int64_t vm_make(
    struct vm*              vm,
    const struct vm_region* regions,
    uint32_t                count,
    uint64_t                pc,
    uint64_t                x0,
    struct vm_refusal*      why);
/* refuse=<n>, a test's word (sv/main.c): the n-th host call that the
 * starts of cells make from here on is refused with ENOMEM in place of
 * being made, once; n is not 0. vm_refuse says whether the call about to
 * be made is that one: asked before each host call of vm_ram_alloc and
 * vm_make, and by sv/cell.c before the two a start makes itself, a slot's
 * thread and the madvise that drops its RAM, so that each call's refusal, and
 * what it leaves to give back, can be had in a run (tests/refuse.c). */
void vm_refuse_arm(uint64_t n);
int  vm_refuse(void);
/* Memslot number slot: host memory from vm_alloc_host (or a SYS_MEMSLOT_ALIGN
 * aligned part of it) visible at ipa, writable or read-only to the guest; a
 * store to a read-only slot leaves as VM_EXIT_MMIO or VM_EXIT_FAULT. ipa and
 * size are multiples of SYS_MEMSLOT_ALIGN. The host maps a 2 MiB of it as
 * one stage-2 entry where host and IPA are aligned to 2 MiB and a huge page
 * backs it (docs/measurements/m2-step-8-huge-pages.md). A slot's read-only
 * flag does not change in place: vm_unmap and vm_map again. */
int64_t vm_map(
    struct vm* vm, uint32_t slot, uint64_t ipa, uint64_t size, uint8_t* host, int writable);
/* Removes memslot slot: the guest faults on its IPAs from now on.
 * vm_unmap_unlocked is the same call for a caller that has given sv's
 * lock up for it, the VM's cell being in its doorbell on the calling
 * thread: deleting a memslot the guest touched is 40 to 110 ms a GiB of
 * it, the host taking its stage-2 entries away one by one
 * (docs/measurements/memory-large.md), and no other call may be made on
 * the VM meanwhile, which would wait in the host for this one. It is made
 * at the thread's own policy: nobody waits for the lock through it. */
int64_t vm_unmap(struct vm* vm, uint32_t slot);
int64_t vm_unmap_unlocked(struct vm* vm, uint32_t slot);
/* Ends the VM: its vCPU, its memslots, its descriptors. The host memory
 * behind the memslots is the caller's and stays. *vm is left with no
 * record and no descriptor, and every other function here but vm_make
 * ends sv when handed it: a slot keeps such a VM for as long as it is
 * free after a cell whose VM ended with it (sv/cell.c, cell_ended). The next cell in a slot
 * gets a VM made afresh (docs/m6.md 5): a vCPU re-initialized in place
 * came up with x0 zero on this host, and a new VM costs a few
 * milliseconds. */
int64_t vm_destroy(struct vm* vm);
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
/* After a VM_EXIT_MMIO or a VM_EXIT_FAULT, before the vCPU is run again:
 * the access is not completed, and the guest takes a synchronous external
 * abort in its place when it runs next, FAR_EL1 the address it touched
 * (sv/kvm_abi.h, KVM_SET_VCPU_EVENTS): how sv refuses a cell an access it
 * may not have, for the cell's own vectors to report. 0, or -1 when the
 * host refused it, said. */
int64_t vm_inject_abort(struct vm* vm);
/* pc, x0..x30, sp_el1 and pstate to stderr. */
void vm_dump_regs(struct vm* vm);

#endif /* SV_VM_H */
