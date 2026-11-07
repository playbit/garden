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
/* The same with the slot's flags set: COMMIT's SYS_COMMIT_SYNC. */
int64_t hcall_flags(
    uint32_t op,
    uint32_t flags,
    uint64_t a,
    uint64_t b,
    uint64_t c,
    uint64_t d,
    uint64_t e,
    uint64_t f);

/* Enqueue without ringing. If the ring is full (1022 pending) it rings first. */
void hcall_push(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);

/* One doorbell for everything queued. Nothing queued, nothing rung. */
void hcall_flush(void);

void           cell_write(const void* p, uint64_t n); /* SYS_OP_WRITE: n bytes to sv's stdout */
_Noreturn void cell_exit(int64_t code);               /* SYS_OP_EXIT */
uint64_t       cell_ticks(void);                      /* CNTVCT_EL0, with an isb before the read */
uint64_t       cell_ticks_per_second(void);           /* CNTFRQ_EL0 */

/* Memory objects (docs/m1.md 2.2, 2.5; cell/mmu_window.c). cell_mem_create: a
 * Memory object of size bytes, a multiple of SYS_PAGE_SIZE; its handle, or
 * a negative SYS_E_* error. cell_mem_map: the object appears in the window
 * region with the capability's rights and its pages are installed; the
 * address, or NULL when sv refused the handle. The same handle maps to the
 * same address every time. info, when not NULL, receives the size and
 * rights sv reported. */
int64_t cell_mem_create(uint64_t size);
void*   cell_mem_map(int64_t handle, struct sys_mem_info* info);

/* Channels (docs/m1.md 2.2, 2.3), each one hcall; results as cell/sys.h
 * says. cell_channel_create: endpoint 0's handle, endpoint 1's at
 * *endpoint1, both with SEND and RECV. cell_msg_send: size payload bytes
 * and, with cap, a copy of that capability with rights (a nonzero subset
 * of the sender's), to the peer of endpoint. cell_cap_drop: retires the
 * handle. */
int64_t cell_channel_create(int64_t* endpoint1);
int64_t cell_msg_send(
    int64_t endpoint, const void* payload, uint64_t size, int64_t cap, uint64_t rights);
int64_t cell_cap_drop(int64_t handle);

/* Events (cell/sys.h, "Protocol"): messages for the cell arrive on its
 * completion queue, in send order, one page each, read in place.
 * cell_event_next: the oldest unread event, or NULL. cell_event_done:
 * releases the oldest unread event, so that sv may reuse its page; the
 * pointer from cell_event_next is dead after it. cell_wait: stops the cell
 * until at least one unread event exists and returns how many there are.
 * cell_event_wait: the oldest unread event, waiting for one if needed. */
const struct sys_event* cell_event_next(void);
void                    cell_event_done(void);
int64_t                 cell_wait(void);
const struct sys_event* cell_event_wait(void);

/* Every app defines this. Runs once after the runtime is up; if it returns
 * the cell exits with code 0. */
void cell_main(const struct sys_boot_info* boot);

/* Internal, called from cell/start.S and cell/vectors.S. */
void           cell_init(const struct sys_boot_info* boot);
_Noreturn void cell_fault(const struct sys_fault* fault);

/* Internal. A failed runtime assertion is a fault: brk #0 enters
 * cell_vectors with ELR at this instruction, and the record reaches sv as
 * SYS_OP_PANIC. */
static inline void cell_assert(int ok) {
    if (!ok) {
        __asm__ volatile("brk #0");
    }
}

#endif /* CELL_H */
