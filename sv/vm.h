/* One sealed, single-threaded Linux task per Garden cell.
 * The supervisor owns the task's mappings and execution state. */
#ifndef SV_VM_H
#define SV_VM_H
#include <stdint.h>

struct vm {
    int      pid, pidfd, command, response, interrupt;
    uint32_t kicked, stopped, reaped, reply;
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
struct vm_region {
    uint64_t ipa, size;
    uint8_t* host;
};

int64_t vm_init(void);
void    vm_refuse_arm(uint64_t n);
int     vm_refuse(void);
void    vm_refusal_print(const struct vm_refusal* why);
int64_t vm_alloc_host(uint64_t size, uint8_t** host);
int64_t vm_extent_alloc(uint64_t size, uint8_t** host, uint8_t** mapping);
void    vm_extent_free(uint8_t* mapping, uint64_t size);
int64_t vm_ram_alloc(uint64_t size, uint8_t** host, struct vm_refusal* why);

int64_t task_memory_init(void);
/* The file of every cell's pages, in which a byte's offset is its address
 * in sv: for sv/gpu.c, which exports the ring's range of it to a host
 * that cannot map guest memory by address. */
int64_t task_memory_fd(void);
/* MAP returns 0 for a new grant and 1 if the task has exited. UNMAP
 * returns the number of mapped host pages removed. Both return <0 on error. */
int64_t task_map(int pidfd, uint64_t va, uint64_t size, const uint8_t* host, int prot);
int64_t task_unmap(int pidfd, uint64_t va, uint64_t size);
int64_t task_discard(uint8_t* host, uint64_t size);

int64_t vm_make(
    struct vm*              vm,
    const struct vm_region* regions,
    uint32_t                count,
    uint64_t                pc,
    uint64_t                x0,
    struct vm_refusal*      why);
void vm_reap(struct vm* vm);
void vm_destroy(struct vm* vm);
void vm_terminate(const struct vm* vm);
void vm_reap_previous(void);
void vm_run(struct vm* vm, struct vm_exit* exit);
void vm_kick(struct vm* vm);
void vm_unkick(struct vm* vm);
void vm_deny_fault(struct vm* vm);
#endif
