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
 * translation tables are therefore constants in the image (cell/mmu.S) and
 * .bss is zeroed after the MMU is on.
 */
#include "cell/sys.h"

  .section .text._start, "ax"
  .globl _start
  .type _start, %function
_start:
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

  // Zero .bss, now that stores are cacheable. Both symbols are 16-byte
  // aligned by cell/cell.ld.
  adrp x1, __bss_start
  add x1, x1, :lo12:__bss_start
  adrp x2, __bss_end
  add x2, x2, :lo12:__bss_end
1:
  cmp x1, x2
  b.hs 2f
  stp xzr, xzr, [x1], #16
  b 1b
2:
  mov x0, x19
  bl cell_init                       // cell/hcall.c: boot info and ring header checks
  mov x0, x19
  bl cell_main                       // the app
  mov x0, #0
  bl cell_exit                       // "If it returns, submit EXIT(0)"
3:
  wfi
  b 3b
  .size _start, . - _start
