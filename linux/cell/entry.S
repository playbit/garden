/* Enter the launcher on a fixed ELF BSS stack before it drops the Linux
 * grow-down stack; receive the old sp so the launcher can check its range. */
.text
.globl _start
.type _start,%function
_start:
    mov x0, sp
    adrp x1, launch_stack_top
    add x1, x1, :lo12:launch_stack_top
    mov sp, x1
    bl launch
    brk #0

.globl linux_sigreturn
.type linux_sigreturn,%function
linux_sigreturn:
    mov x8, #139                      // Linux arm64 __NR_rt_sigreturn
    svc #0
    brk #0

.bss
.balign 16
    .skip 8192
launch_stack_top:
