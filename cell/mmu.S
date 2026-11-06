/* cell/mmu.S: the stage-1 identity map and the MMU enable sequence.
 *
 * The map has exactly two things in it and nothing else:
 *   0x09000000..0x09000FFF  the doorbell page, Device-nGnRnE, no execute
 *   0x40000000..0x43FFFFFF  RAM, Normal write-back, RWX at EL1
 * Every other address is invalid and faults inside the cell, so a wild
 * access produces a fault record rather than an MMIO exit (acceptance 3).
 *
 * The tables are constants in the image, written by sv's image copy, never
 * by the cell. KVM cleans and invalidates each page to the point of
 * coherency when it first maps it at stage 2, so the walker (which uses the
 * cacheable attributes from TCR_EL1.IRGN0/ORGN0) and Device reads before
 * the MMU is on both see what sv wrote.
 *
 * Arm Architecture Reference Manual (DDI 0487) references:
 *   "VMSAv8-64 translation table descriptor formats": table descriptor
 *     bits[1:0] = 0b11 with the next-level address in bits[47:12]; block
 *     descriptor bits[1:0] = 0b01 (2 MiB at level 2 with a 4 KiB granule);
 *     page descriptor bits[1:0] = 0b11 at level 3.
 *   "Attribute fields in stage 1 VMSAv8-64 Block and Page descriptors":
 *     AttrIndx[4:2], NS[5], AP[7:6], SH[9:8], AF[10], nG[11],
 *     Contiguous[52], PXN[53], UXN[54].
 *   MAIR_EL1, TCR_EL1, TTBR0_EL1, SCTLR_EL1 register descriptions.
 */
#include "cell/sys.h"

#define D_TABLE 0x3                  // bits[1:0]: next-level table
#define D_BLOCK 0x1                  // bits[1:0]: block, levels 1 and 2
#define D_PAGE 0x3                   // bits[1:0]: page, level 3
#define D_ATTR_DEVICE (0 << 2)       // AttrIndx 0: MAIR Attr0, Device-nGnRnE
#define D_ATTR_NORMAL (1 << 2)       // AttrIndx 1: MAIR Attr1, Normal write-back
#define D_AP_RW_EL1 (0 << 6)         // AP[2:1] = 00: read/write at EL1, no EL0 access
#define D_SH_INNER (3 << 8)          // Inner Shareable (Device memory ignores SH)
#define D_AF (1 << 10)               // access flag set; no hardware updates (TCR.HA = 0)
#define D_PXN (1 << 53)              // no execute at EL1
#define D_UXN (1 << 54)              // no execute at EL0 (there is no EL0)

// 0x0040000000000705 plus the block address.
#define RAM_BLOCK (D_BLOCK | D_ATTR_NORMAL | D_AP_RW_EL1 | D_SH_INNER | D_AF | D_UXN)
// 0x0060000000000403 plus the page address.
#define DEV_PAGE (D_PAGE | D_ATTR_DEVICE | D_AP_RW_EL1 | D_AF | D_PXN | D_UXN)

// The table layout below hardcodes these indices.
.if SYS_DOORBELL_IPA != 72 * 0x200000
  .error "doorbell is not the first page of 2 MiB region 72"
.endif
.if SYS_DOORBELL_SIZE != 0x1000
  .error "doorbell is not one 4 KiB page"
.endif
.if SYS_CELL_RAM_IPA != 0x40000000 || SYS_CELL_RAM_SIZE != 32 * 0x200000
  .error "RAM is not 32 x 2 MiB at 1 GiB"
.endif

  .section .rodata.pgtable, "a"

  .balign 4096
cell_l0:                             // level 0, 512 GiB per entry
  .quad cell_l1 + D_TABLE            // [0]: 0..512 GiB
  .fill 511, 8, 0

  .balign 4096
cell_l1:                             // level 1, 1 GiB per entry
  .quad cell_l2_dev + D_TABLE        // [0]: 0..1 GiB, holds the doorbell
  .quad cell_l2_ram + D_TABLE        // [1]: 1..2 GiB, holds RAM
  .fill 510, 8, 0

  .balign 4096
cell_l2_dev:                         // level 2 for 0..1 GiB, 2 MiB per entry
  .fill 72, 8, 0                     // [0..71]: invalid, 0..0x08FFFFFF (address 0 faults here)
  .quad cell_l3_dev + D_TABLE        // [72]: 0x09000000..0x091FFFFF
  .fill 439, 8, 0                    // [73..511]: invalid

  .balign 4096
cell_l3_dev:                         // level 3 for region 72, 4 KiB per entry
  .quad SYS_DOORBELL_IPA + DEV_PAGE  // [0]: the doorbell page
  .fill 511, 8, 0

  .balign 4096
cell_l2_ram:                         // level 2 for 1..2 GiB, 2 MiB per entry
  .set block, SYS_CELL_RAM_IPA
  .rept 32                           // [0..31]: 32 x 2 MiB = SYS_CELL_RAM_SIZE
  .quad block + RAM_BLOCK
  .set block, block + 0x200000
  .endr
  .fill 480, 8, 0                    // [32..511]: invalid, nothing above RAM

  .text
  .globl cell_mmu_enable
  .type cell_mmu_enable, %function
// void cell_mmu_enable(void). Leaf: no stack, no memory access.
cell_mmu_enable:
  // MAIR_EL1: Attr0 = 0x00 Device-nGnRnE; Attr1 = 0xFF Normal, Outer and
  // Inner Write-Back non-transient, Read-Allocate, Write-Allocate.
  mov x1, #0xFF00
  msr mair_el1, x1

  // TCR_EL1 = 0x0000000280903510:
  //   T0SZ[5:0]    = 16   48-bit VA through TTBR0, walk from level 0
  //   EPD0[7]      = 0    TTBR0 walks enabled
  //   IRGN0[9:8]   = 01   walks Inner Write-Back Read-Allocate Write-Allocate
  //   ORGN0[11:10] = 01   walks Outer Write-Back Read-Allocate Write-Allocate
  //   SH0[13:12]   = 11   Inner Shareable
  //   TG0[15:14]   = 00   4 KiB granule
  //   T1SZ[21:16]  = 16   unused (EPD1 = 1), kept self-consistent
  //   A1[22]       = 0    ASID from TTBR0
  //   EPD1[23]     = 1    TTBR1 walks disabled: the upper half faults
  //   TG1[31:30]   = 10   4 KiB (0b00 is a reserved TG1 encoding)
  //   IPS[34:32]   = 010  40-bit IPA, KVM's limit
  //   AS, TBI0, TBI1, HA, HD, HPD0, HPD1 and above = 0
  movz x1, #0x3510
  movk x1, #0x8090, lsl #16
  movk x1, #0x0002, lsl #32
  msr tcr_el1, x1

  // TTBR0_EL1: BADDR = cell_l0 (4 KiB aligned), ASID = 0, CnP = 0.
  adrp x1, cell_l0
  add x1, x1, :lo12:cell_l0
  msr ttbr0_el1, x1
  isb                                // the register writes complete before any walk

  tlbi vmalle1                       // EL1&0 regime, all ASIDs, this VMID
  dsb sy
  isb

  // SCTLR_EL1 |= M (bit 0, stage-1 MMU) | C (bit 2, data cacheable)
  // | I (bit 12, instruction cacheable). Everything else keeps its reset
  // value: A = 0 (no alignment checking), WXN = 0, EE = 0, RES1 bits set.
  mrs x1, sctlr_el1
  orr x1, x1, #(1 << 0)
  orr x1, x1, #(1 << 2)
  orr x1, x1, #(1 << 12)
  msr sctlr_el1, x1
  isb
  ret
  .size cell_mmu_enable, . - cell_mmu_enable
