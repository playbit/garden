/* sv/space.h: spaces in memory: the block pool, the blocks loaded into it,
 * every cell's windows onto them, and the five space ops (docs/m2.md 1, 3,
 * 4, 5). sv/store.c keeps the disk; this keeps what is mapped. */
#ifndef SV_SPACE_H
#define SV_SPACE_H

#include <stdint.h>

#include "cell/sys.h"

struct cell;

/* Maps the block pool. Terminates sv if the host refuses. */
void space_init(void);

/* The ops, each validating its slot as cell/sys.h says: the result. */
int64_t space_op_create(struct cell* c, const struct sys_slot* s);
int64_t space_op_open(struct cell* c, const struct sys_slot* s);
int64_t space_op_map(struct cell* c, const struct sys_slot* s);
int64_t space_op_grow(struct cell* c, const struct sys_slot* s);
int64_t space_op_commit(struct cell* c, const struct sys_slot* s);

/* Unmaps every window the capability in slot cap_index of c mapped (for
 * CAP_DROP), or every window of c (when it is done). Writes through them
 * stay with their blocks until a commit. */
void space_release_cap(struct cell* c, uint32_t cap_index);
void space_release_cell(struct cell* c);

/* The heap of the image at path: the space whose id sv derives from the
 * path, created with one block the first time; with fork, a copy-on-write
 * fork of it under a new id instead (docs/m2.md 1). Its handle, READ and
 * WRITE, goes into the cell's boot info. Terminates sv when the store has
 * no room. */
void space_heap(struct cell* c, const char* path, int fork);

/* snapshot=<cell> (docs/m2.md 1, 5): the cell's RAM is a space of 32
 * blocks under an id derived from the image path and the cell's index.
 * space_snapshot_check, at boot: the space from the previous run, if any,
 * every block read and verified, reported. space_snapshot, at the cell's
 * exit: every block of its RAM as one transaction, flushed, reported; a
 * store without room reports that instead. Registers are not in it and
 * nothing restores it in M2. */
void space_snapshot_check(struct cell* c);
void space_snapshot(struct cell* c);

#endif /* SV_SPACE_H */
