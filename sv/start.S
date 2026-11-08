/* sv/start.S: process entry. The AArch64 Linux process ABI leaves argc at
 * [sp], argv at sp + 8 (NULL-terminated), then envp; sp is 16-byte aligned.
 * sv_main never returns (it exits through exit_group).
 */
  .text
  .globl _start
  .type _start, %function
_start:
  mov x0, sp
  bl sv_main
  brk #0
  .size _start, . - _start

/* linux_clone_thread(flags, stack_top, tls, fn, arg): sv/linux.h. The arm64
 * clone takes flags, stack, parent tid, tls, child tid (<asm-generic/unistd.h>
 * 220; the kernel's copy_thread for arm64: the child starts after the svc
 * with x0 = 0 on the stack given, and TPIDR_EL0 = tls with CLONE_SETTLS).
 * fn and arg ride at the top of the child's stack. The parent gets the
 * child's id, or -errno. */
  .globl linux_clone_thread
  .type linux_clone_thread, %function
linux_clone_thread:
  stp x3, x4, [x1, #-16]!            // fn, arg: the child pops them
  mov x3, x2                         // tls
  mov x2, #0                         // parent tid: not wanted
  mov x4, #0                         // child tid: not wanted
  mov x8, #220                       // LINUX_NR_clone
  svc #0
  cbz x0, 1f
  ret                                // the parent
1:
  mov x29, #0                        // the child: no frame above this one
  mov x30, #0
  ldp x1, x0, [sp], #16              // fn, arg
  blr x1
  mov x8, #93                        // LINUX_NR_exit: this thread, should fn return
  svc #0
  brk #0
  .size linux_clone_thread, . - linux_clone_thread

/* linux_sigreturn: where a signal handler returns to (SA_RESTORER, sv/linux.h):
 * the rt_sigreturn call restores the interrupted context from the frame the
 * kernel left on the stack. */
  .globl linux_sigreturn
  .type linux_sigreturn, %function
linux_sigreturn:
  mov x8, #139                       // LINUX_NR_rt_sigreturn
  svc #0
  brk #0
  .size linux_sigreturn, . - linux_sigreturn
