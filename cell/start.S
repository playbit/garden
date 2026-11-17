/* cell/start.S: cell entry. docs/project.md section 4, "_start".
 *
 * Entry state (sv sets it through KVM_ARM_VCPU_INIT and KVM_SET_ONE_REG):
 * EL1h, MMU and caches off, DAIF masked, x0 = SYS_BOOT_INFO_IPA,
 * pc = SYS_CELL_ENTRY_IPA.
 *
 * Nothing here touches memory before the MMU is on. With stage 1 disabled,
 * data accesses are Device-nGnRnE and bypass the caches (Arm ARM, "Behavior
 * of instruction fetches and data accesses when stage 1 address translation
 * is disabled"), so a location written then could be shadowed by a stale
 * cache line once caching is on ("Mismatched memory attributes"). The
 * translation tables are therefore constants in the binary (cell/mmu.S).
 *
 * Nothing here zeroes .bss: it is zero when the cell starts, because sv
 * gives a cell RAM whose every byte outside the binary and the boot state
 * is zero (cell/sys.h, SYS_CELL_RAM_SIZE). A loop over it would touch
 * every page of it, 2 MiB of tables and state in the smallest program,
 * which the host would then have to back for a cell that uses a few of
 * them (docs/measurements/cell-ram-small-pages.md). A page of .bss costs
 * the host nothing until the program first reads or writes it.
 */
#include "cell/sys.h"

  .section .text._start, "ax"
  .globl _start
  .type _start, %function
_start:
  b 1f                               // over the binary's flags and word
  // The binary's flags at byte SYS_BINARY_FLAGS (cell/sys.h): the value of
  // the absolute symbol cell_binary_flags, which the program defines when
  // it has a flag to give, as lang does for a program with a persistent
  // root (SYS_BINARY_ONE_WRITER); 0, a weak reference's value, when it does
  // not. sv reads them at every start. Nothing here touches them.
  .if (. - _start) != SYS_BINARY_FLAGS
  .error "the binary's flags are not at SYS_BINARY_FLAGS"
  .endif
  .weak cell_binary_flags
  .word cell_binary_flags
  // The binary's word at byte SYS_BINARY_RAM (cell/sys.h): the blocks of RAM
  // from its base that this binary and its .bss and the pool's first
  // SYS_POOL_MIN take, which sv reads and commits before the cell runs.
  // cell/cell.ld computes it. Nothing here touches it.
  .if (. - _start) != SYS_BINARY_RAM
  .error "the binary's word is not at SYS_BINARY_RAM"
  .endif
  .quad __ram_blocks
1:
  mov x19, x0                        // boot info, kept for cell_init and cell_main

  // Stack top as an immediate (one movz), not a literal-pool load.
  mov x1, #SYS_STACK_TOP
  mov sp, x1

  // CPACR_EL1.FPEN[21:20] = 0b11: FP/SIMD instructions do not trap at EL1
  // (Arm ARM, CPACR_EL1). The reset value traps them all; apps may use SIMD.
  mov x1, #0x300000
  msr cpacr_el1, x1
  isb

  // Exception vectors (cell/vectors.S). VBAR_EL1 bits [10:0] are RES0, so
  // the table is 2 KiB aligned (Arm ARM, VBAR_EL1).
  adrp x1, cell_vectors
  add x1, x1, :lo12:cell_vectors
  msr vbar_el1, x1
  isb

  bl cell_mmu_enable                 // cell/mmu.S: identity map, caches on

  mov x0, x19
  bl cell_init                       // cell/hcall.c: boot info and ring header checks
  // STARTED, the start is done (cell/hcall.c), unless the program rings it
  // itself once its own start is done: the language's cell_main does, after
  // the roots and the globals' initializers (cell/cell.h, cell_starts_itself).
  adrp x1, cell_starts_itself
  ldr w1, [x1, :lo12:cell_starts_itself]
  cbnz w1, 1f
  bl cell_started
1:
  mov x0, x19
  bl cell_main                       // the app
  mov x0, #0
  bl cell_exit                       // "If it returns, submit EXIT(0)"
3:
  wfi
  b 3b
  .size _start, . - _start
