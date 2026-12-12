/* A sealed cell's one way to Bedrock: a system call that its seccomp
 * filter hands to Bedrock (seccomp user notification, linux/cell/launcher.c).
 * The task waits inside the call, running nothing, until Bedrock answers with
 * the call's return value. The pipe end is only for the seal itself. */
#ifndef CELL_TASK_H
#define CELL_TASK_H

/* The write end of the pipe on which the launcher reports, once, that the
 * filter is in place (TASK_SEALED). Bedrock closes the read end after it. */
#define TASK_SEAL_FD 101
/* The filter's listener: the lowest free descriptor once the launcher has
 * closed all others (Linux allocates the lowest, fs/file.c alloc_fd). The
 * launcher closes it once Bedrock has answered TASK_SEALED, by which Bedrock holds
 * its own copy. */
#define TASK_LISTENER_FD 0
/* The call's number, far past the last that asm-generic/unistd.h assigns,
 * so that it names no Linux system call: the filter sends it to Bedrock before
 * Linux looks it up. Its arguments are x0 the event kind, x1 the write
 * flag (TASK_PAGE_FAULT: 0 for a read, 1 for a write) and x2 the address.
 * Its return value is Bedrock's reply. */
#define TASK_CALL       4095
#define TASK_SEALED     0x73
#define TASK_RESUME     1
#define TASK_DENIED     2
#define TASK_DOORBELL   1
#define TASK_PAGE_FAULT 2
#define TASK_FAULT_CALL 3

#ifndef __ASSEMBLER__
    #include <stdint.h>
void task_doorbell(void);
void task_fault_call(void);
/* Use the fault slot for runtime memory operations that must leave a
 * pending application batch alone, including first use of a stack. */
int64_t hcall_fault(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);
int task_page_fault(uint64_t address, uint32_t write);
#endif
#endif
