/* bedrock/space.h: spaces in memory: the block pool, the blocks loaded into it,
 * every cell's windows onto them, and the space ops (docs/m2.md 1, 3,
 * 4, 5). bedrock/store.c keeps the disk; this keeps what is mapped. */
#ifndef BEDROCK_SPACE_H
#define BEDROCK_SPACE_H

#include <stdbool.h>
#include <stdint.h>

#include "cell/sys.h"

struct cell;

/* One of a cell's SYS_SPACE_WINDOWS space windows: a block of a space at
 * its virtual address in the cell, with a grant onto the block's unit
 * while the block is loaded. They are the slot's, reached
 * through struct cell's windows (bedrock/cell.h) and read and written by
 * bedrock/space.c in the guest. Whoever makes a slot has their storage and so their
 * size, 24 bytes a window. */
struct window {
    uint64_t va;    /* granted VA; retained across a deferred revoke */
    uint32_t space; /* the store's index of the space; UINT32_MAX when the window is free */
    uint32_t index; /* the block of it the window maps */
    uint32_t unit;  /* the pool's unit it maps, through its grant; UINT32_MAX while it
                       has none: mapped and not touched since, or its unit evicted, and
                       the cell's next access exits and loads it (docs/project.md 10) */
    uint16_t cap;   /* the slot index of the capability that mapped it */
    uint16_t flags; /* WINDOW_* below */
};
/* A window's flags. */
#define WINDOW_WRITABLE 1u /* the capability has WRITE: a store opens the window */
#define WINDOW_OPEN     2u /* the grant is writable: a store came, no commit since */
#define WINDOW_SNAPSHOT 4u /* a snapshot window, read-only whatever the rights, onto the */
                           /* block's committed content (docs/snapshots.md 2) */
/* What the cell's VM has for the window, which is what the window's record
 * says but while the VM is busy (bedrock/cell.h, vm_busy): these two outlive
 * the window's release, being the VM's state and not the mapping's. */
#define WINDOW_SLOT      8u  /* the task has a grant at this window's VA */
#define WINDOW_UNSETTLED 16u /* the record changed while the VM was busy: the grant */
                             /* is not what the record says until the cell's thread */
                             /* settles it (space_vm_busy) */
#define WINDOW_VM (WINDOW_SLOT | WINDOW_UNSETTLED)

#ifdef BEDROCK_RING_TEST
extern uint32_t space_test_limit;
/* The host pages for a window whose unit still holds the right block. */
const uint8_t* space_window_pages(const struct window* win);
#endif

/* Maps the block pool. Terminates Bedrock if the host refuses. */
void space_init(void);
/* Held sparse units' missing backing, cached or counted again from Linux. */
uint64_t space_owed(void);
uint64_t space_recount(void);
/* The SYS_SPACE_WINDOWS windows of a slot that is being made, every one
 * free: before a cell of the slot maps a space or another's op walks the
 * slots. */
void space_windows_empty(struct window* windows);
/* At the end of a run: what the pool holds of the host's memory, and its
 * units in use by kind and by role (docs/snapshots.md 2). */
void space_report(void);

/* The ops, each validating its slot as cell/sys.h says: the result. */
int64_t space_op_create(struct cell* c, const struct sys_slot* s);
int64_t space_op_open(struct cell* c, const struct sys_slot* s);
int64_t space_op_prepare(struct cell* c, const struct sys_slot* s);
int64_t space_op_map(struct cell* c, const struct sys_slot* s);
int64_t space_op_discard(struct cell* c, const struct sys_slot* s);
int64_t space_op_grow(struct cell* c, const struct sys_slot* s);
int64_t space_op_commit(struct cell* c, const struct sys_slot* s);

/* What space_store and space_load answer. */
enum space_access {
    SPACE_ACCESS_AGAIN,      /* the window has memory now: the access runs again in the cell */
    SPACE_ACCESS_DEAD,       /* ipa is in no window of the cell's, or the cell may not store
                                there: the cell's death, which the caller declares */
    SPACE_ACCESS_NO_UNIT,    /* the block's first access found no unit of the pool to load
                                it into: the cell ends, the run goes on (space_access_say) */
    SPACE_ACCESS_UNREADABLE, /* the block cannot be read here, a page or a node of it
                                failing, which the store reported: likewise */
    SPACE_ACCESS_DISK,       /* no room for the next working leaf */
    SPACE_ACCESS_LIMIT,      /* a store would make a clean block dirty past the share of the
                                storing cell's slot (cell/sys.h, SYS_DIRTY_SHARE), or past
                                what one COMMIT writes of its space's, every slot's
                                together (bedrock/space.c, SPACE_DIRTY_MAX): likewise */
};

/* A store the cell made faulted at ipa, in the window region with no
 * writable memory behind it (docs/m2.md 3): the window of a capability
 * with WRITE that holds ipa opens, its block loaded first when the window
 * has no unit (docs/project.md 10) and dirty from now on, and the store
 * runs again in the cell (docs/m3.md 4). */
enum space_access space_store(struct cell* c, uint64_t ipa);
/* A load the cell made faulted at ipa, in a window the cell maps: the
 * block loaded when the window has no unit; else another cell's commit was
 * remapping it at that moment and it is back by now (docs/m3.md 4). */
enum space_access space_load(struct cell* c, uint64_t ipa);
/* The rest of the line that says why the access at ipa ended cell c, for
 * SPACE_ACCESS_NO_UNIT, SPACE_ACCESS_UNREADABLE and SPACE_ACCESS_LIMIT:
 * the block, the space and, for the first, what holds the pool's units of
 * the block's kind, for the last, what the slot's cells hold dirty. Returns
 * the short reason for the retained cell log. */
const char* space_access_say(const struct cell* c, uint64_t ipa, enum space_access why);

/* Unmaps every window the capability in slot cap_index of c mapped (for
 * CAP_DROP), or every window of c (when it is done). Writes through them
 * stay with their blocks until a commit, or until space_discard or
 * space_cap_gone. */
void space_release_cap(struct cell* c, uint32_t cap_index);
/* A capability to the Space object was destroyed and the object is still
 * held: when only snapshot readers and the replicator remain,
 * discard uncommitted writes as on the last live capability's close. */
void space_cap_gone(uint32_t object);
void space_release_cell(struct cell* c);
/* c's VM is busy from here, in a call to the host that Bedrock's lock is given
 * up for (bedrock/cell.h, vm_busy), or busy no longer: then every window whose
 * record changed meanwhile gets the grant its record says, before the
 * cell runs again. A small unit that such a window left is cleared in
 * place where it is freed, and given to no block, until every VM has
 * been idle once more (bedrock/space.c, unit_release). Under the lock, on the
 * thread that serves the cell. */
void space_vm_busy(struct cell* c, bool busy);
/* The last capability to the space went, from a table or a message
 * (bedrock/mailbox.c, cap_release): its writes not yet committed go with it, its
 * units free and no longer charged to any share, so that the next to open
 * it, by id or by a binary's name, reads what was committed, as the next
 * boot would (docs/m2.md 1: uncommitted writes are lost with the cell). */
void space_discard(uint32_t space);
/* After space_discard, once the space's object is freed: Bedrock holds nothing
 * of the space, and when it is on the store's dying list, new or being
 * deleted, one step of the walk runs, which may let go of it; the rest
 * after the next flush's end (docs/store_plan.md 13, "The walk"). */
void space_unheld(uint32_t space);
void space_watch_unlinked(uint32_t space);

/* The heap of the binary at path: the space whose id Bedrock derives from the
 * path, created with one block the first time; with fork, a copy-on-write
 * fork of it under a new id instead (docs/m2.md 1). Its handle, READ and
 * WRITE, goes into the cell's boot info. Terminates Bedrock when the store has
 * no room. */
void space_heap(struct cell* c, const char* path, int fork);
/* Bootstrap's default store under the store salt, forked together with
 * the heap on a bare fork. Descendants keep the original identities. */
void space_default_store(struct cell* c, const char* path, int fork);
/* Two checked spaces, installed together after host admission. An absent
 * index names a derived child to create under the checked owner. */
struct spawn_space {
    uint64_t id[2];
    int64_t  index;
    uint32_t rights;
    bool     charged;
};
struct spawn_data {
    struct spawn_space heap, store;
    uint64_t           default_id[2];
    int64_t            owner;
};
struct cap;
void    space_table_id(const uint64_t parent[2], const char* word, uint64_t id[2]);
int64_t space_spawn_check(
    struct cell*       parent,
    const uint64_t     table[2],
    const char*        program,
    bool               one_writer,
    struct spawn_data* data);
void space_spawn(
    struct cell* c, const struct cell* parent, struct spawn_data* data, const char* program);
int64_t  space_start_check(uint32_t heap, uint32_t store, const char* name);
void     space_start_move(struct cell* parent, struct cell* c, struct cap* heap, struct cap* store);
uint64_t space_heap_fresh(int64_t space);
int64_t  space_boot_heap_find(const char* path);
int64_t  space_default_store_object(const char* path);
bool     space_has_writer(
    uint32_t obj, const struct cell* starter, const struct cap* incoming, int64_t* holder);

/* snapshot=<cell> (docs/m2.md 1, 5): the cell's RAM is a space of 32
 * blocks under an id derived from the binary path and the cell's index.
 * space_snapshot_check, at boot: the space from the previous run, if any,
 * every block read and verified, reported; a space a cell grew past 32
 * blocks is reported and not read. space_snapshot, at the cell's exit:
 * every block of its RAM as one transaction, flushed, reported; a store
 * without room, or a unit that holds a block of the space, reports that
 * instead. Registers are not in it and nothing restores it in M2. */
void space_snapshot_check(struct cell* c);
void space_snapshot(struct cell* c);

#endif /* BEDROCK_SPACE_H */
