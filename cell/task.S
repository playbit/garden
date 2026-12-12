/* No libc. The one call to Bedrock (cell/task.h, TASK_CALL), exit and
 * rt_sigreturn are the whole Linux interface of a sealed app, with the
 * launcher's close and seal write (linux/cell/launcher.c). The syscall
 * numbers are arm64 UAPI asm-generic/unistd.h. Linux preserves x1..x30
 * across svc. */
#include "cell/task.h"
.text
.globl task_doorbell
.type task_doorbell,%function
task_doorbell:
    mov x3, #TASK_DOORBELL
    mov w1, #0
    mov x2, #0
    b 1f
.globl task_fault_call
.type task_fault_call,%function
task_fault_call:
    mov x3, #TASK_FAULT_CALL
    mov w1, #0
    mov x2, #0
    b 1f
.globl task_page_fault
.type task_page_fault,%function
task_page_fault:
    mov x2, x0
    mov w1, w1                       // the write flag, zero-extended to x1
    mov x3, #TASK_PAGE_FAULT
1:
    mov x8, #TASK_CALL
2:
    mov x0, x3                       // the kind, again after EINTR
    svc #0
    cmn x0, #4                       // EINTR: a handled signal ended the wait
    b.eq 2b
    cmp x0, #TASK_RESUME
    b.eq 3f
    cmp x0, #TASK_DENIED
    b.ne 4f                          // any other reply ends the cell
3:
    cmp x0, #TASK_RESUME
    cset w0, eq                      // 1 for TASK_RESUME, 0 for TASK_DENIED
    ret
4:
    mov x0, #1
    mov x8, #93                      // exit
    svc #0
    brk #0
