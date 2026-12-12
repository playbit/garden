/* The launcher enters this flat binary at EL0 with x0 pointing to boot info.
 * Bedrock maps the binary, zeroed RAM and the fixed native stack before entry.
 * The branch at SYS_BINARY_FAULT is called on the launcher's signal stack.
 */
#include "cell/sys.h"
.section .text._start, "ax"
#ifdef CELL_RUNTIME_LINK
  /* In the guest SDK only, a runtime build supplies its own entry. */
  .weak _start
#else
  .globl _start
#endif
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
  .if (. - _start) != SYS_BINARY_RUNTIME
  .error "binary runtime digest offset"
  .endif
#ifdef CELL_RUNTIME_LINK
  /* Four relocations and the three calls bind to the same selection.
   * The guest linker script supplies bootstrap defaults. */
  .quad garden_digest0, garden_digest1, garden_digest2, garden_digest3
#else
#include "cell-runtime.h"
#endif
  .if (. - _start) != SYS_BINARY_SHARED
  .error "binary shared word offset"
  .endif
  .quad __binary_shared
1:
  mov x19, x0
  mov x1, #SYS_STACK_TOP
  mov sp, x1
  bl cell_init
  adrp x1, cell_starts_itself
  ldr w1, [x1, :lo12:cell_starts_itself]
  cbnz w1, 2f
  bl cell_ready
2:
  mov x0, x19
  bl cell_main
  mov x0, #0
  b cell_exit
.size _start, . - _start

/* AAPCS64 6.4.5, The Stack: SP is 16-byte aligned and grows down. C arguments
 * are borrowed from a live frame above this boundary. The opaque blr
 * keeps all body/compiler spills and transitive calls below it. Erase
 * the entire available interval; a compiler's estimated frame size
 * cannot bound transitive calls or cover compiler-created copies.
 * The fault handler runs on a separate stack and must never enter here. */
.section .text.cell_scrub_call, "ax"
.globl cell_scrub_call
.type cell_scrub_call, %function
cell_scrub_call:
    mov x2, sp
    tst x2, #15
    b.ne .Lbad_scrub_stack
    mov x3, #SYS_STACK_BOTTOM
    cmp x2, x3
    b.ls .Lbad_scrub_stack
    mov x3, #SYS_STACK_TOP
    cmp x2, x3
    b.hi .Lbad_scrub_stack
    stp x29, x30, [sp, #-16]!
    mov x29, sp
    mov x16, x0
    mov x0, x1
    blr x16
    ldp x29, x30, [sp], #16
    mov x2, sp
    mov x3, #SYS_STACK_BOTTOM
.Lscrub_frames:
    stp xzr, xzr, [sp, #-16]!
    cmp sp, x3
    b.hi .Lscrub_frames
    mov sp, x2
    ret
.Lbad_scrub_stack:
    brk #0
.size cell_scrub_call, . - cell_scrub_call
