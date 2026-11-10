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
/* At the end of a run: the pool's units in use, by role (docs/snapshots.md 2). */
void space_report(void);

/* The ops, each validating its slot as cell/sys.h says: the result. */
int64_t space_op_create(struct cell* c, const struct sys_slot* s);
int64_t space_op_open(struct cell* c, const struct sys_slot* s);
int64_t space_op_map(struct cell* c, const struct sys_slot* s);
int64_t space_op_grow(struct cell* c, const struct sys_slot* s);
int64_t space_op_commit(struct cell* c, const struct sys_slot* s);

/* A store the cell made faulted at ipa, in the window region with no
 * writable memory behind it (docs/m2.md 3): the window of a capability
 * with WRITE that holds ipa opens, its block dirty from now on, and the
 * store runs again in the cell (docs/m3.md 4). -1 when ipa is not in such
 * a window: the cell's death, which the caller declares. */
int64_t space_store(struct cell* c, uint64_t ipa);
/* A load the cell made faulted at ipa: 0 when ipa is in a window the cell
 * maps, which another cell's commit was remapping at that moment and which
 * is back by now (docs/m3.md 4), so that the load runs again in the cell.
 * -1 when it is not. */
int64_t space_load(struct cell* c, uint64_t ipa);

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
/* The cell's default store (docs/kv.md 5): the space whose id sv derives
 * from the path under another salt, created with one block the first
 * time; with fork, a copy-on-write fork of it, as the heap's. Its handle,
 * READ and WRITE, goes into the cell's boot info; the runtime maps it when
 * the app first asks for it. */
void space_default_store(struct cell* c, const char* path, int fork);
/* Whether the replicator maps the heap or the default store of the image
 * at path with WRITE (docs/kvr.md 2): a cell of it cannot start now. */
int space_boot_busy(const char* path);
/* How many objects space_heap and space_default_store would create for a
 * cell of the image at path without fork: one for each of the two spaces
 * that has no object yet (docs/mailbox.md 6: a spawn is refused up front). */
uint32_t space_boot_objects(const char* path);
/* How many entries of the store's table they would create: one for each
 * of the two spaces the store does not have yet. */
uint32_t space_boot_spaces(const char* path);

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
