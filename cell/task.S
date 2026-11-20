/* No libc. The two pipe operations, exit and rt_sigreturn are the whole
 * Linux interface of a sealed app. The syscall numbers are arm64 UAPI
 * asm-generic/unistd.h. Linux preserves x1..x30 across svc. */
#include "cell/task.h"
.text
.globl task_doorbell
.type task_doorbell,%function
task_doorbell:
    mov x0, #0
    mov w1, #0
    mov w2, #TASK_DOORBELL
    b 1f
.globl task_fault_call
.type task_fault_call,%function
task_fault_call:
    mov x0, #0
    mov w1, #0
    mov w2, #TASK_FAULT_CALL
    b 1f
.globl task_page_fault
.type task_page_fault,%function
task_page_fault:
    mov w2, #TASK_PAGE_FAULT
1:
    sub sp, sp, #TASK_EVENT_SIZE
    stp w2, w1, [sp]
    str x0, [sp, #8]
2:
    mov x0, #TASK_RESPONSE_FD
    mov x1, sp
    mov x2, #TASK_EVENT_SIZE
    mov x8, #64                      // write
    svc #0
    cmn x0, #4                       // EINTR before any bytes
    b.eq 2b
    cmp x0, #TASK_EVENT_SIZE
    b.ne 4f
3:
    mov x0, #TASK_COMMAND_FD
    mov x1, sp
    mov x2, #1
    mov x8, #63                      // read
    svc #0
    cmn x0, #4
    b.eq 3b
    cmp x0, #1
    b.ne 4f
    ldrb w1, [sp]
    add sp, sp, #TASK_EVENT_SIZE
    cmp w1, #TASK_RESUME
    cset w0, eq
    ret
4:
    mov x0, #1
    mov x8, #93                      // exit
    svc #0
    brk #0
