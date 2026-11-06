/* cell/pgtable.h: stage-1 descriptor bits, shared by cell/mmu.S (the constant
 * tables) and cell/mmu_window.c (the pages installed at run time) so that the
 * two cannot disagree. Usable from assembly and C.
 *
 * Arm Architecture Reference Manual (DDI 0487), "VMSAv8-64 translation table
 * descriptor formats" and "Attribute fields in stage 1 VMSAv8-64 Block and
 * Page descriptors": AttrIndx[4:2], NS[5], AP[7:6], SH[9:8], AF[10], nG[11],
 * Contiguous[52], PXN[53], UXN[54]. */
#ifndef CELL_PGTABLE_H
#define CELL_PGTABLE_H

#include "cell/sys.h"

#define PT_TABLE       SYS_U64(0x3)       /* bits[1:0]: next-level table                   */
#define PT_BLOCK       SYS_U64(0x1)       /* bits[1:0]: block, levels 1 and 2              */
#define PT_PAGE        SYS_U64(0x3)       /* bits[1:0]: page, level 3                      */
#define PT_ATTR_DEVICE (SYS_U64(0) << 2)  /* AttrIndx 0: MAIR Attr0, Device-nGnRnE         */
#define PT_ATTR_NORMAL (SYS_U64(1) << 2)  /* AttrIndx 1: MAIR Attr1, Normal write-back     */
#define PT_AP_RW_EL1   (SYS_U64(0) << 6)  /* AP[2:1] = 00: read/write at EL1, no EL0       */
#define PT_AP_RO_EL1   (SYS_U64(2) << 6)  /* AP[2:1] = 10: read-only at EL1, no EL0        */
#define PT_SH_INNER    (SYS_U64(3) << 8)  /* Inner Shareable (Device memory ignores SH)    */
#define PT_AF          (SYS_U64(1) << 10) /* access flag set; no hardware updates (HA = 0) */
#define PT_PXN         (SYS_U64(1) << 53) /* no execute at EL1                             */
#define PT_UXN         (SYS_U64(1) << 54) /* no execute at EL0 (there is no EL0)           */

#endif /* CELL_PGTABLE_H */
