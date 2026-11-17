/* cell/mmu.S: the stage-1 map and the MMU enable sequence.
 *
 * The low half, TTBR0, has exactly four things in it and nothing else:
 *   0x09000000..0x09000FFF  the doorbell page, Device-nGnRnE, no execute
 *   1 GiB..512 GiB          RAM, Normal write-back, RWX at EL1: its first
 *                           GiB in blocks of 2 MiB, each GiB after it a
 *                           level-1 block entry
 *   512 GiB..512.5 GiB      the window region: Memory objects, installed as
 *                           4 KiB Normal pages at run time by cell/mmu_window.c
 *   1 TiB + 4k GiB          data stack k, k < SYS_DATA_STACKS_MAX, 2 GiB of
 *                           RAM pages mapped a second time, 4 KiB at a time
 *                           on first touch by cell/stack.c (docs/stacks.md);
 *                           the 2 GiB above each is its guard, never mapped
 * The high half, TTBR1, is the persistent half (docs/project.md 5, docs/m2.md 4):
 *   SYS_HEAP_VA   the heap, SYS_HEAP_BLOCKS_MAX blocks of 2 MiB, one
 *                 level-2 block entry each, installed by cell/heap.c
 *   SYS_SPACE_VA  SYS_SPACE_SLOTS slots of one block for other spaces,
 *                 installed by cell/mmu_space.c
 * Every other address is invalid and faults inside the cell, so a wild
 * access produces a fault record rather than an MMIO exit (acceptance 3).
 *
 * The tables down to each level-2 table that is filled at run time are
 * constants in the binary, written by sv's copy of it, never by the cell.
 * The window's level-2 table and its pool of level-3 tables, the heap's
 * level-2 table, the four of the space slots and the 128 of the data stacks
 * are zero in .bss (sv's RAM is zero-filled and nothing in those regions is
 * touched before the runtime fills them). KVM cleans and invalidates each page to the point of
 * coherency when it first maps it at stage 2, so the walker (which uses the
 * cacheable attributes from TCR_EL1.IRGN0/ORGN0) and Device reads before the
 * MMU is on both see what sv wrote.
 *
 * Arm Architecture Reference Manual (DDI 0487) references:
 *   "VMSAv8-64 translation table descriptor formats": table descriptor
 *     bits[1:0] = 0b11 with the next-level address in bits[47:12]; block
 *     descriptor bits[1:0] = 0b01 (1 GiB at level 1 and 2 MiB at level 2
 *     with a 4 KiB granule);
 *     page descriptor bits[1:0] = 0b11 at level 3.
 *   "Translation table walks" and "VMSAv8-64 address translation": with a
 *     4 KiB granule and T1SZ = 16, TTBR1 covers 0xFFFF_0000_0000_0000 up
 *     and bits [47:39], [38:30], [29:21] of the VA index levels 0, 1, 2.
 *   The attribute bits are in cell/pgtable.h.
 *   MAIR_EL1, TCR_EL1, TTBR0_EL1, TTBR1_EL1, SCTLR_EL1 register descriptions.
 */
#include "cell/pgtable.h"
#include "cell/sys.h"

// 0x0040000000000705 plus the block address.
#define RAM_BLOCK (PT_BLOCK | PT_ATTR_NORMAL | PT_AP_RW_EL1 | PT_SH_INNER | PT_AF | PT_UXN)
// 0x0060000000000403 plus the page address.
#define DEV_PAGE (PT_PAGE | PT_ATTR_DEVICE | PT_AP_RW_EL1 | PT_AF | PT_PXN | PT_UXN)

// The table layout below hardcodes these indices.
.if SYS_DOORBELL_IPA != 72 * 0x200000
  .error "doorbell is not the first page of 2 MiB region 72"
.endif
.if SYS_DOORBELL_SIZE != 0x1000
  .error "doorbell is not one 4 KiB page"
.endif
.if SYS_CELL_RAM_IPA != 0x40000000 || SYS_CELL_RAM_SIZE != 511 * 0x40000000 \
    || SYS_BOOT_END != 0x80000000
  .error "RAM is not 511 x 1 GiB at 1 GiB, its first GiB ending at SYS_BOOT_END"
.endif
.if SYS_WINDOW_IPA != 0x8000000000 || SYS_WINDOW_SIZE != SYS_WINDOW_TABLES * 0x200000
  .error "window is not SYS_WINDOW_TABLES x 2 MiB at 512 GiB"
.endif
.if SYS_HEAP_VA != 0xFFFF000000000000 || SYS_HEAP_BLOCKS_MAX != 512
  .error "the heap is not 512 x 2 MiB at the start of the high half"
.endif
.if SYS_SPACE_VA != 0xFFFF010000000000 || SYS_SPACE_SLOTS != 4 * 512
  .error "the space slots are not 4 x 512 x 2 MiB at 1 TiB above the heap"
.endif
.if SYS_DATA_STACK_VA != 2 * 0x8000000000 || SYS_DATA_STACK_STRIDE != 4 * 0x40000000 \
    || SYS_DATA_STACK_SIZE != 2 * 0x40000000 || SYS_DATA_STACKS_MAX != 64
  .error "the data stacks are not 64 x (2 GiB + a 2 GiB guard) from 1 TiB"
.endif

  .section .rodata.pgtable, "a"

  .balign 4096
cell_l0:                             // level 0, 512 GiB per entry
  .quad cell_l1 + PT_TABLE            // [0]: 0..512 GiB
  .quad cell_l1_window + PT_TABLE    // [1]: 512 GiB..1 TiB, holds the window region
  .quad cell_l1_stack + PT_TABLE     // [2]: 1 TiB..1.5 TiB, the data stacks
  .fill 509, 8, 0

  .balign 4096
cell_l1:                             // level 1, 1 GiB per entry
  .quad cell_l2_dev + PT_TABLE       // [0]: 0..1 GiB, holds the doorbell
  // RAM. What of it a cell may touch is not these tables' to say: sv
  // commits it a part at a time at stage 2, and an access to a part not
  // committed leaves the cell (cell/sys.h, SYS_CELL_RAM_SIZE).
  //
  // Decision: the first GiB, where the binary, its static data and the
  // native stack are, in blocks of 2 MiB, as when it was all of RAM, so
  // that the map of everything a cell under 1 GiB touches is the one it
  // was; and every GiB after it a block entry of its own (Arm ARM,
  // "VMSAv8-64 translation table descriptor formats": with a 4 KiB
  // granule a block descriptor at level 1 maps 1 GiB, its output address
  // in bits[47:30]). Past the first GiB RAM is the page pool, whose pages
  // a program reaches by a data stack's 4 KiB mappings: these entries are
  // read for the pool's own tables and chunks. The first GiB as a level-1
  // block too was built and measured, and showed no difference that the
  // machine's load did not (docs/measurements/ram-511g.md); it would save
  // one table.
  .quad cell_l2_ram + PT_TABLE       // [1]: 1..2 GiB, RAM's first GiB
  .set gib, SYS_CELL_RAM_IPA + 0x40000000
  .rept 510                          // [2..511]: 510 x 1 GiB, to SYS_CELL_RAM_END
  .quad gib + RAM_BLOCK
  .set gib, gib + 0x40000000
  .endr

  .balign 4096
cell_l1_window:                      // level 1 for 512 GiB..1 TiB, 1 GiB per entry
  .quad cell_l2_window + PT_TABLE    // [0]: 512..513 GiB, the window region (below, in .bss)
  .fill 511, 8, 0                    // [1..511]: invalid: the space windows, at 516 GiB,
                                     // are guest-physical only, the high half's to map

  .balign 4096
cell_l1_stack:                       // level 1 for 1 TiB..1.5 TiB, 1 GiB per entry
  // Decision: the data stacks' level-2 tables are in .bss (below), two per
  // possible stack, so that this table stays a constant and the page-in
  // handler knows the tables of stack k by address (docs/stacks.md 2). A
  // touch in an undeclared stack faults at level 2 and the handler refuses
  // it by the count; a touch in a guard faults at level 1 here.
  .set stack, 0
  .rept SYS_DATA_STACKS_MAX
  .quad cell_l2_stack + (2 * stack) * 4096 + PT_TABLE      // [4k]: stack k's first GiB (below, in .bss)
  .quad cell_l2_stack + (2 * stack + 1) * 4096 + PT_TABLE  // [4k + 1]: its second
  .quad 0                                                  // [4k + 2]: its guard, never mapped
  .quad 0                                                  // [4k + 3]: the guard's second GiB
  .set stack, stack + 1
  .endr
  .fill 512 - 4 * SYS_DATA_STACKS_MAX, 8, 0      // [256..511]: invalid

  .balign 4096
cell_l2_dev:                         // level 2 for 0..1 GiB, 2 MiB per entry
  .fill 72, 8, 0                     // [0..71]: invalid, 0..0x08FFFFFF (address 0 faults here)
  .quad cell_l3_dev + PT_TABLE       // [72]: 0x09000000..0x091FFFFF
  .fill 439, 8, 0                    // [73..511]: invalid

  .balign 4096
cell_l3_dev:                         // level 3 for region 72, 4 KiB per entry
  .quad SYS_DOORBELL_IPA + DEV_PAGE  // [0]: the doorbell page
  .fill 511, 8, 0

  .balign 4096
cell_l2_ram:                         // level 2 for 1..2 GiB, 2 MiB per entry
  .set block, SYS_CELL_RAM_IPA
  .rept 512                          // [0..511]: 512 x 2 MiB, RAM's first GiB
  .quad block + RAM_BLOCK
  .set block, block + 0x200000
  .endr

  // The high half. Level 0 entry 0 is the heap's 512 GiB, of which the first
  // GiB is mapped; entry 2 is the space slots' 512 GiB, 1 TiB up, of which
  // the first 4 GiB are mapped.
  .balign 4096
cell_l0_high:                        // level 0, 512 GiB per entry
  .quad cell_l1_heap + PT_TABLE      // [0]: the heap at SYS_HEAP_VA
  .fill 1, 8, 0                      // [1]: invalid, reserved for a bigger heap
  .quad cell_l1_space + PT_TABLE     // [2]: the space slots at SYS_SPACE_VA
  .fill 509, 8, 0

  .balign 4096
cell_l1_heap:                        // level 1, 1 GiB per entry
  .quad cell_l2_heap + PT_TABLE      // [0]: SYS_HEAP_BLOCKS_MAX blocks (below, in .bss)
  .fill 511, 8, 0

  .balign 4096
cell_l1_space:                       // level 1, 1 GiB per entry
  .quad cell_l2_space + PT_TABLE           // [0]: slots 0..511 (below, in .bss)
  .quad cell_l2_space + 4096 + PT_TABLE    // [1]: slots 512..1023
  .quad cell_l2_space + 8192 + PT_TABLE    // [2]: slots 1024..1535
  .quad cell_l2_space + 12288 + PT_TABLE   // [3]: slots 1536..2047
  .fill 508, 8, 0

  // The tables filled at run time, zero until then. The window's level 2
  // covers 512..513 GiB; entries [0..SYS_WINDOW_TABLES) each get one table from
  // the level-3 pool, the rest stay invalid. The heap's level 2 and the four
  // of the space slots take one block entry per mapped block. The data
  // stacks' level-2 tables, two per stack, one for each GiB of it, get a
  // level-3 table from the page pool per 2 MiB touched (cell/stack.c).
  .section .bss.pgtable, "aw", %nobits
  .balign 4096
  .globl cell_l2_window
cell_l2_window:
  .skip 4096
  .globl cell_l3_window
cell_l3_window:
  .skip SYS_WINDOW_TABLES * 4096
  .globl cell_l2_heap
cell_l2_heap:
  .skip 4096
  .globl cell_l2_space
cell_l2_space:
  .skip 4 * 4096
  .globl cell_l2_stack
cell_l2_stack:
  .skip SYS_DATA_STACKS_MAX * 2 * 4096

  .text
  .globl cell_mmu_enable
  .type cell_mmu_enable, %function
// void cell_mmu_enable(void). Leaf: no stack, no memory access.
cell_mmu_enable:
  // MAIR_EL1: Attr0 = 0x00 Device-nGnRnE; Attr1 = 0xFF Normal, Outer and
  // Inner Write-Back non-transient, Read-Allocate, Write-Allocate.
  mov x1, #0xFF00
  msr mair_el1, x1

  // TCR_EL1 = 0x00000002B5103510:
  //   T0SZ[5:0]    = 16   48-bit VA through TTBR0, walk from level 0
  //   EPD0[7]      = 0    TTBR0 walks enabled
  //   IRGN0[9:8]   = 01   walks Inner Write-Back Read-Allocate Write-Allocate
  //   ORGN0[11:10] = 01   walks Outer Write-Back Read-Allocate Write-Allocate
  //   SH0[13:12]   = 11   Inner Shareable
  //   TG0[15:14]   = 00   4 KiB granule
  //   T1SZ[21:16]  = 16   48-bit VA through TTBR1, walk from level 0
  //   A1[22]       = 0    ASID from TTBR0
  //   EPD1[23]     = 0    TTBR1 walks enabled: the high half (docs/m2.md 4)
  //   IRGN1[25:24] = 01   as IRGN0
  //   ORGN1[27:26] = 01   as ORGN0
  //   SH1[29:28]   = 11   Inner Shareable
  //   TG1[31:30]   = 10   4 KiB granule (0b00 is a reserved TG1 encoding)
  //   IPS[34:32]   = 010  40-bit IPA, KVM's limit
  //   AS, TBI0, TBI1, HA, HD, HPD0, HPD1 and above = 0
  movz x1, #0x3510
  movk x1, #0xB510, lsl #16
  movk x1, #0x0002, lsl #32
  msr tcr_el1, x1

  // TTBR0_EL1: BADDR = cell_l0 (4 KiB aligned), ASID = 0, CnP = 0.
  adrp x1, cell_l0
  add x1, x1, :lo12:cell_l0
  msr ttbr0_el1, x1
  // TTBR1_EL1: BADDR = cell_l0_high, likewise.
  adrp x1, cell_l0_high
  add x1, x1, :lo12:cell_l0_high
  msr ttbr1_el1, x1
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
