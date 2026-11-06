/* cell/vectors.S: the exception vector table and the fault path.
 *
 * Arm ARM, "Exception vectors": VBAR_EL1 points at a 2 KiB-aligned table of
 * 16 entries of 0x80 bytes: four groups (current EL with SP_EL0, current EL
 * with SP_ELx, lower EL AArch64, lower EL AArch32), each with Synchronous,
 * IRQ, FIQ and SError entries. The cell runs EL1h, so the second group is the
 * live one. All 16 go to the same handler: any exception ends the cell.
 *
 * The handler saves x0..x30, sp, ESR_EL1, ELR_EL1, FAR_EL1 and SPSR_EL1 into
 * cell_fault_record (a struct sys_fault in .bss), moves to its own stack and
 * calls cell_fault, which submits SYS_OP_PANIC; sv prints the record and
 * terminates the cell.
 *
 * If the fault path itself faults (cell_fault_depth is already nonzero), the
 * ring may be unusable: the handler sets head = tail and rings an empty
 * doorbell, which sv treats as a protocol error and answers with a register
 * dump and termination. The first record is left intact.
 */
#include "cell/sys.h"

#define X(n) (SYS_FAULT_X_OFFSET + (n) * 8)

  .section .text.vectors, "ax"
  .balign 2048
  .globl cell_vectors
cell_vectors:
  .rept 16
  .balign 0x80
  b cell_fault_entry
  .endr

  .balign 0x80
  .type cell_fault_entry, %function
cell_fault_entry:
  msr tpidr_el1, x0                  // stash x0; TPIDR_EL1 is otherwise unused

  adrp x0, cell_fault_depth
  ldr w0, [x0, :lo12:cell_fault_depth]
  cbnz w0, 1f                        // a fault inside the fault path

  adrp x0, cell_fault_record
  add x0, x0, :lo12:cell_fault_record
  stp x1, x2, [x0, #X(1)]
  stp x3, x4, [x0, #X(3)]
  stp x5, x6, [x0, #X(5)]
  stp x7, x8, [x0, #X(7)]
  stp x9, x10, [x0, #X(9)]
  stp x11, x12, [x0, #X(11)]
  stp x13, x14, [x0, #X(13)]
  stp x15, x16, [x0, #X(15)]
  stp x17, x18, [x0, #X(17)]
  stp x19, x20, [x0, #X(19)]
  stp x21, x22, [x0, #X(21)]
  stp x23, x24, [x0, #X(23)]
  stp x25, x26, [x0, #X(25)]
  stp x27, x28, [x0, #X(27)]
  stp x29, x30, [x0, #X(29)]
  mrs x1, tpidr_el1
  str x1, [x0, #X(0)]
  mov x1, sp                         // SP_EL1, the stack at the fault
  str x1, [x0, #SYS_FAULT_SP_OFFSET]
  mrs x1, esr_el1
  mrs x2, elr_el1
  stp x1, x2, [x0, #SYS_FAULT_ESR_OFFSET]
  mrs x1, far_el1
  mrs x2, spsr_el1
  stp x1, x2, [x0, #SYS_FAULT_FAR_OFFSET]

  adrp x1, cell_fault_stack_top      // the faulting code's stack may be the problem
  add x1, x1, :lo12:cell_fault_stack_top
  mov sp, x1
  bl cell_fault                      // cell/hcall.c, never returns

1:
  mov x0, #SYS_RING_IPA
  ldr w1, [x0, #SYS_RING_TAIL_OFFSET]
  str w1, [x0, #SYS_RING_HEAD_OFFSET]   // nothing pending
  dmb ish
  mov x0, #SYS_DOORBELL_IPA
  str wzr, [x0]                      // empty doorbell: sv terminates the cell
2:
  wfi
  b 2b
  .size cell_fault_entry, . - cell_fault_entry

  .section .bss.cell_fault_stack, "aw", %nobits
  .balign 16
cell_fault_stack:
  .skip 4096
cell_fault_stack_top:
