/* The two ends of ordinary Linux pipes retained by a sealed cell. Each
 * event is one atomic write. The supervisor stops the task in the kernel
 * before serving even a syntactically valid event. */
#ifndef CELL_TASK_H
#define CELL_TASK_H

#define TASK_COMMAND_FD  100
#define TASK_RESPONSE_FD 101
#define TASK_SEALED      0x73
#define TASK_RESUME      1
#define TASK_DENIED      2
#define TASK_DOORBELL    1
#define TASK_PAGE_FAULT  2
#define TASK_FAULT_CALL  3
#define TASK_EVENT_SIZE  16

#ifndef __ASSEMBLER__
    #include <stdint.h>
struct task_event {
    uint32_t kind;
    uint32_t write; /* TASK_PAGE_FAULT: 0 for a read, 1 for a write */
    uint64_t address;
};
_Static_assert(sizeof(struct task_event) == TASK_EVENT_SIZE, "cell event");
void task_doorbell(void);
void task_fault_call(void);
/* Use the fault slot for runtime memory operations that must leave a
 * pending application batch alone, including first use of a stack. */
int64_t hcall_fault(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);
int task_page_fault(uint64_t address, uint32_t write);
#endif
#endif
