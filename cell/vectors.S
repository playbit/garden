/* cell/vectors.S: the exception vector table, the data stacks' page-in and
 * the fault path.
 *
 * Arm ARM, "Exception vectors": VBAR_EL1 points at a 2 KiB-aligned table of
 * 16 entries of 0x80 bytes: four groups (current EL with SP_EL0, current EL
 * with SP_ELx, lower EL AArch64, lower EL AArch32), each with Synchronous,
 * IRQ, FIQ and SError entries. The cell runs EL1h, so the second group is the
 * live one. All 16 go to the same handler.
 *
 * Two exceptions continue the cell, each a Data Abort from the current EL
 * that is a translation fault at level 2 or 3: on a page of a declared data
 * stack (docs/stacks.md 4), and in the high half on a block of the space
 * slots (SYS_SPACE_VA), where a run that grows may want it (cell/mmu_space.c,
 * docs/lang.md 3, "Persistent roots"). The handler classifies it with x0
 * and x1 stashed in TPIDR_EL1 and TPIDR_EL0 and nothing else touched, saves
 * the caller-saved registers on the native stack, has cell_stack_fault
 * (cell/stack.c) map the page from the pool or cell_space_fault map the
 * block, restores them and returns with eret, so that the
 * instruction retries (Arm ARM, "Exception entry": ELR_EL1 holds the
 * address of the instruction that faulted; "Exception return": ERET
 * restores PC from ELR_EL1 and PSTATE, the flags included, from SPSR_EL1).
 * x19..x29 and sp are callee-saved and come back from C as they were; the
 * runtime is built with -mgeneral-regs-only, so the app's SIMD registers are
 * untouched.
 *
 * Every other exception ends the cell. The handler saves x0..x30, sp,
 * ESR_EL1, ELR_EL1, FAR_EL1 and SPSR_EL1 into cell_fault_record (a struct
 * sys_fault in .bss), moves to its own stack and calls cell_fault, which
 * submits SYS_OP_PANIC; sv prints the record and terminates the cell. The
 * record is written through adrp addresses before sp is used, since the
 * faulting code's stack may be the problem; the page-in's prologue uses sp,
 * and a fault there is a second exception outside the stacks that takes
 * this path.
 *
 * If the fault path itself faults (cell_fault_depth is already nonzero), the
 * ring may be unusable: the handler sets head = tail and rings an empty
 * doorbell, which sv treats as a protocol error and answers with a register
 * dump and termination. The first record is left intact. The page-in sets
 * cell_fault_depth while it runs, so a fault inside it ends here too, but
 * for an access sv refused, a unit of RAM or the guard below the native
 * stack handed back as an external abort (cell/sys.h, SYS_CELL_RAM_SIZE),
 * which takes the record path: the ring is not what failed, and sv ends
 * the cell at its next touch of RAM not committed, so it cannot loop.
 */
#include "cell/sys.h"

#define X(n) (SYS_FAULT_X_OFFSET + (n) * 8)

// The page-in's save area on the native stack: x0..x18 and x30, the
// registers C may clobber (x16 and x17 are the linker's scratch, x18 a
// temporary on this target, x30 what bl overwrites), 20 registers, 160
// bytes, 16-byte aligned as SCTLR_EL1.SA requires of sp.
#define SAVE_SIZE 160

// The page-in around fn: x0..x18 and x30 on the native stack, fn(FAR_EL1),
// then either eret, the registers restored, or with fn's nonzero result the
// restore and record path at 2 below. The flags need no saving: eret
// restores PSTATE from SPSR_EL1.
.macro page_in fn
  sub sp, sp, #SAVE_SIZE
  stp x2, x3, [sp, #16]
  stp x4, x5, [sp, #32]
  stp x6, x7, [sp, #48]
  stp x8, x9, [sp, #64]
  stp x10, x11, [sp, #80]
  stp x12, x13, [sp, #96]
  stp x14, x15, [sp, #112]
  stp x16, x17, [sp, #128]
  stp x18, x30, [sp, #144]
  mrs x0, tpidr_el1
  mrs x1, tpidr_el0
  stp x0, x1, [sp, #0]
  mrs x0, far_el1
  bl \fn                            // 0 with the page or block mapped, 1 with the
  cbnz x0, 2f                        // record path to take, its message written
  ldp x0, x1, [sp, #0]
  ldp x2, x3, [sp, #16]
  ldp x4, x5, [sp, #32]
  ldp x6, x7, [sp, #48]
  ldp x8, x9, [sp, #64]
  ldp x10, x11, [sp, #80]
  ldp x12, x13, [sp, #96]
  ldp x14, x15, [sp, #112]
  ldp x16, x17, [sp, #128]
  ldp x18, x30, [sp, #144]
  add sp, sp, #SAVE_SIZE
  eret                               // the instruction retries
.endm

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
  msr tpidr_el1, x0                  // stash x0 and x1: TPIDR_EL1 and TPIDR_EL0 are
  msr tpidr_el0, x1                  // otherwise unused (no EL0, no thread-local storage)

  adrp x0, cell_fault_depth
  ldr w0, [x0, :lo12:cell_fault_depth]
  cbnz w0, 1f                        // a fault inside the fault path

  // Is it a page-in? Arm ARM, "ESR_EL1": EC[31:26] = 0b100101 is a Data
  // Abort taken without a change in Exception level; "ISS encoding for an
  // exception from a Data Abort": DFSC[5:0] = 0b0001LL is a Translation
  // fault at level LL. A stack faults at level 2 (its 2 MiB has no level-3
  // table yet) or 3 (the page is not mapped); a guard faults at level 1.
  mrs x0, esr_el1
  lsr x1, x0, #26
  cmp x1, #0x25
  b.ne 3f
  and x1, x0, #0x3e                  // DFSC[5:1] = 0b00011: level 2 or 3
  cmp x1, #0x6
  b.ne 3f
  // "FAR_EL1": the faulting VA. Stack k is at 1 TiB + 4k GiB and its guard
  // is the 2 GiB after its own 2, so with x0 = FAR - 1 TiB, bit 31 set is
  // a guard and x0 >> 32 is k (cell/sys.h asserts the three numbers). An
  // address below 1 TiB wraps to a huge k and one above the last stack is
  // k >= 64, so one unsigned compare against cell_stack_count, at most 64
  // (cell_init asserts it), refuses both and every undeclared stack.
  mrs x0, far_el1
  tbnz x0, #63, 5f                   // the high half: the space slots, below
  mov x1, #SYS_DATA_STACK_VA
  sub x0, x0, x1
  tbnz x0, #31, 3f
  lsr x0, x0, #32
  adrp x1, cell_stack_count
  ldr w1, [x1, :lo12:cell_stack_count]
  cmp x0, x1
  b.hs 3f
  page_in cell_stack_fault           // cell/stack.c: 1 when the pool is empty

5:// The high half: a slot of the space region is SYS_SPACE_VA plus less than
  // SYS_SPACE_SLOTS blocks, 4 GiB (cell/sys.h asserts it), so with x0 = FAR -
  // SYS_SPACE_VA anything outside it, below wrapping to a huge value, has a
  // bit at 32 or above. Whether the slot is a run's is cell_space_fault's
  // to say. The heap's blocks are mapped at init and fault on no first
  // touch; a touch beyond them takes the record path from there too.
  movz x1, #((SYS_SPACE_VA >> 48) & 0xffff), lsl #48
  movk x1, #((SYS_SPACE_VA >> 32) & 0xffff), lsl #32
  sub x0, x0, x1
  lsr x0, x0, #32
  cbnz x0, 3f
  page_in cell_space_fault           // cell/mmu_space.c: 1 when no run may have it

2:                                   // the record path after a page-in that could not
  ldp x0, x1, [sp, #0]               // map: every register as it was at the fault.
  msr tpidr_el1, x0                  // ESR_EL1, ELR_EL1 and FAR_EL1 still hold the
  msr tpidr_el0, x1                  // fault: the message's doorbell store leaves the cell
  ldp x2, x3, [sp, #16]              // at stage 2 and takes no EL1 exception.
  ldp x4, x5, [sp, #32]
  ldp x6, x7, [sp, #48]
  ldp x8, x9, [sp, #64]
  ldp x10, x11, [sp, #80]
  ldp x12, x13, [sp, #96]
  ldp x14, x15, [sp, #112]
  ldp x16, x17, [sp, #128]
  ldp x18, x30, [sp, #144]
  add sp, sp, #SAVE_SIZE

3:                                   // the record path: the cell ends
  adrp x0, cell_fault_record
  add x0, x0, :lo12:cell_fault_record
  mrs x1, tpidr_el0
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
  // An access of a page-in's that sv refused (cell/sys.h,
  // SYS_CELL_RAM_SIZE): the zeroing of a level-3 table from a unit of RAM
  // it would not commit, or a frame of the page-in's C below the native
  // stack, in the guard; handed back as a synchronous external abort, EC
  // 0b100101 with DFSC 0b010000 (Arm ARM, "ISS encoding for an exception
  // from a Data Abort"), while the page-in runs. The ring is not what
  // failed, so the record path, where cell_stack_refused says the stack
  // and the byte from cell_paging_far for a stack's page-in (cell/stack.c).
  // The fault path's own code, the other that runs at depth 1, touches
  // only RAM the start committed.
  mrs x0, esr_el1
  lsr x1, x0, #26
  cmp x1, #0x25
  b.ne 6f
  and x1, x0, #0x3f
  cmp x1, #0x10
  b.eq 3b
6:
  mov x0, #SYS_RING_IPA
  ldr w1, [x0, #SYS_RING_TAIL_OFFSET]
  str w1, [x0, #SYS_RING_HEAD_OFFSET]   // nothing pending
  dmb ish
  mov x0, #SYS_DOORBELL_IPA
  str wzr, [x0]                      // empty doorbell: sv terminates the cell
4:
  wfi
  b 4b
  .size cell_fault_entry, . - cell_fault_entry

  .section .bss.cell_fault_stack, "aw", %nobits
  .balign 16
cell_fault_stack:
  .skip 4096
cell_fault_stack_top:
