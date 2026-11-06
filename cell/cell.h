/* cell/cell.h: the cell runtime API for apps. See idea.md section 4.
 *
 * Every pointer handed to the runtime is a plain pointer into the cell's RAM;
 * the identity map makes it the IPA that crosses to sv.
 */
#ifndef CELL_H
#define CELL_H

#include <stdint.h>

#include "cell/sys.h"

/* One slot, one doorbell. Returns the slot's result (cell/sys.h). */
int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);

/* Enqueue without ringing. If the ring is full (1022 pending) it rings first. */
void hcall_push(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);

/* One doorbell for everything queued. Nothing queued, nothing rung. */
void hcall_flush(void);

void           cell_write(const void* p, uint64_t n); /* SYS_OP_WRITE: n bytes to sv's stdout */
_Noreturn void cell_exit(int64_t code);               /* SYS_OP_EXIT */
uint64_t       cell_ticks(void);                      /* CNTVCT_EL0, with an isb before the read */
uint64_t       cell_ticks_per_second(void);           /* CNTFRQ_EL0 */

/* Every app defines this. Runs once after the runtime is up; if it returns
 * the cell exits with code 0. */
void cell_main(const struct sys_boot_info* boot);

/* Internal, called from cell/start.S and cell/vectors.S. */
void           cell_init(const struct sys_boot_info* boot);
_Noreturn void cell_fault(const struct sys_fault* fault);

#endif /* CELL_H */
