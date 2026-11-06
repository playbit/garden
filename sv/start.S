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
