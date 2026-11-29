/* The launcher enters this flat binary at EL0 with x0 pointing to boot info.
 * sv maps the binary, zeroed RAM and the fixed native stack before entry.
 * The branch at SYS_BINARY_FAULT is called on the launcher's signal stack.
 */
#include "cell/sys.h"
.section .text._start, "ax"
.globl _start
.type _start, %function
_start:
  b 1f
  .if (. - _start) != SYS_BINARY_FLAGS
  .error "binary flags offset"
  .endif
  .weak cell_binary_flags
  .word cell_binary_flags
  .if (. - _start) != SYS_BINARY_RAM
  .error "binary RAM size offset"
  .endif
  .quad __ram_blocks
  .if (. - _start) != SYS_BINARY_FAULT
  .error "binary fault entry offset"
  .endif
  b cell_handle_fault
  .if (. - _start) != SYS_BINARY_ISA
  .error "binary ISA word offset"
  .endif
#ifndef CELL_ISA
#error "CELL_ISA: the AT_HWCAP bits of the target's -march (Makefile)"
#endif
  .word CELL_ISA
1:
  mov x19, x0
  mov x1, #SYS_STACK_TOP
  mov sp, x1
  bl cell_init
  adrp x1, cell_starts_itself
  ldr w1, [x1, :lo12:cell_starts_itself]
  cbnz w1, 2f
  bl cell_started
2:
  mov x0, x19
  bl cell_main
  mov x0, #0
  b cell_exit
.size _start, . - _start
