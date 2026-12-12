/* One sealed, single-threaded Linux task per Garden cell.
 * Bedrock owns the task's mappings and execution state. */
#ifndef BEDROCK_VM_H
#define BEDROCK_VM_H
#include "bedrock/host.h"

/* stopped: the task runs no instruction of its own, either held in its
 * call to Bedrock (held, call names the notification that Bedrock answers) or
 * stopped by SIGSTOP after a kick. */
struct vm {
    struct vm_runtime* runtime; /* NULL for the bootstrap page */
    int                pid, pidfd, seal, listener, interrupt;
    uint32_t           kicked, stopped, held, reaped, reply;
    uint64_t           call;
};

enum vm_exit_kind {
    VM_EXIT_DOORBELL,
    VM_EXIT_FAULT,
    VM_EXIT_FAULT_CALL,
    VM_EXIT_INTR,
    VM_EXIT_FAILED
};
struct vm_exit {
    enum vm_exit_kind kind;
    uint64_t          addr;
    uint32_t          is_write;
};

enum vm_part { VM_PART_RAM, VM_PART_TASK };
struct vm_refusal {
    enum vm_part part;
    const char*  call;
    int64_t      err;
};
/* A part of a cell's RAM at its start: size bytes at ipa, the pages of
 * the cells' file at host (bedrock/task_mem.c), with prot (Linux UAPI
 * asm-generic/mman-common.h: PROT_READ 1, PROT_WRITE 2, PROT_EXEC 4). */
struct vm_region {
    uint64_t ipa, size;
    uint8_t* host;
    int      prot;
};

/* During admission code points into frozen Memory. Each live version
 * instead points at its own immutable executable backing until last reap. */
struct vm_runtime {
    uint8_t        id[32];
    const uint8_t* code;
    uint32_t       size, isa, users;
};
bool vm_runtime_room(const uint8_t id[32]);
/* The selected Bedrock supplies the bootstrap version. */
extern const uint8_t vm_runtime_id[32];

int64_t vm_init(void);
void    vm_refuse_arm(uint64_t n);
int     vm_refuse(void);
void    vm_refusal_print(const struct vm_refusal* why);
void    vm_extent_free(uint8_t* mapping, uint64_t size);
int64_t vm_ram_alloc(uint64_t size, uint8_t** host, struct vm_refusal* why);

int64_t task_memory_init(void);
/* The file of every cell's pages, in which a byte's offset is its address
 * in Bedrock: for bedrock/gpu.c, which exports the ring's range of it to a host
 * that cannot map guest memory by address. */
int64_t task_memory_fd(void);
/* MAP returns 0 for a new grant and 1 if the task has exited. UNMAP
 * returns the number of mapped host pages removed. Both return <0 on error,
 * the host's negative errno: TASK_E_NOMEM where it has no memory for the
 * grant (Linux UAPI asm-generic/errno-base.h, ENOMEM). */
#define TASK_E_NOMEM (-12)
int64_t task_map(int pidfd, uint64_t va, uint64_t size, const uint8_t* host, int prot);
int64_t task_unmap(int pidfd, uint64_t va, uint64_t size);

/* Bedrock's own view of size bytes at at, a slot's RAM: the pages of the
 * cells' file at source, read-only, so that Bedrock reads what the cell runs
 * and a write of Bedrock's there faults; or with source NULL, the slot's own
 * pages again, read-write. 0, or the host's negative errno. */
int64_t vm_view(uint8_t* at, uint64_t size, const uint8_t* source);

/* The instruction cache made to hold size bytes at at as they are in
 * memory, before a task maps them to execute: their data cache lines
 * cleaned to the point of unification, then their instruction cache lines
 * invalidated. Linux does it for a page only at its first executable
 * mapping, and a Memory object's pages are reused for the next object
 * without being given back (bedrock/cap.c, pool_give). */
void vm_code_sync(const uint8_t* at, uint64_t size);
/* Whether vm_code_sync through Bedrock's address of a page reaches every
 * address of it: an instruction cache indexed and tagged by the physical
 * address, as CTR_EL0 says. */
bool vm_code_shareable(void);

/* A sealed task with the runtime and 2 or 3 more regions: the start's RAM from its
 * base, the binary's shared pages first when there are any, then the boot
 * state at SYS_STACK_BOTTOM. */
int64_t vm_make(
    struct vm*               vm,
    const struct vm_runtime* runtime,
    const struct vm_region*  regions,
    uint32_t                 count,
    uint64_t                 pc,
    uint64_t                 x0,
    struct vm_refusal*       why);
void vm_reap(struct vm* vm);
void vm_destroy(struct vm* vm);
void vm_terminate(const struct vm* vm);
void vm_reap_previous(void);
/* The task resumed until its next exit, or until the clock (bedrock_now_ns)
 * reads until when that is not 0: VM_EXIT_INTR then, as for a kick. */
void vm_run(struct vm* vm, struct vm_exit* exit, uint64_t until);
void vm_kick(struct vm* vm);
void vm_unkick(struct vm* vm);
void vm_deny_fault(struct vm* vm);
#endif
