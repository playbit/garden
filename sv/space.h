/* sv/space.h: spaces in memory: the block pool, the blocks loaded into it,
 * every cell's windows onto them, and the five space ops (docs/m2.md 1, 3,
 * 4, 5). sv/store.c keeps the disk; this keeps what is mapped. */
#ifndef SV_SPACE_H
#define SV_SPACE_H

#include <stdbool.h>
#include <stdint.h>

#include "cell/sys.h"

struct cell;

/* One of a cell's SYS_SPACE_WINDOWS space windows: a block of a space at
 * its IPA in the cell, and while the block is loaded for it a memslot of
 * the cell's VM onto the block's unit. They are the slot's, reached
 * through struct cell's windows (sv/cell.h) and read and written by
 * sv/space.c alone; whoever makes a slot has their storage and so their
 * size, 16 bytes a window. */
struct window {
    uint32_t space; /* the store's index of the space; UINT32_MAX when the window is free */
    uint32_t index; /* the block of it the window maps */
    uint32_t unit;  /* the pool's unit it maps, through its memslot; UINT32_MAX while it
                       has none: mapped and not touched since, or its unit evicted, and
                       the cell's next access exits and loads it (docs/project.md 10) */
    uint16_t cap;   /* the slot index of the capability that mapped it */
    uint16_t flags; /* WINDOW_* below */
};
/* A window's flags. */
#define WINDOW_WRITABLE 1u /* the capability has WRITE: a store opens the window */
#define WINDOW_OPEN     2u /* the memslot is writable: a store came, no commit since */
#define WINDOW_SNAPSHOT 4u /* a snapshot window, read-only whatever the rights, onto the */
                           /* block's committed content (docs/snapshots.md 2) */
/* What the cell's VM has for the window, which is what the window's record
 * says but while the VM is busy (sv/cell.h, vm_busy): these two outlive
 * the window's release, being the VM's state and not the mapping's. */
#define WINDOW_SLOT      8u  /* the VM has a memslot with the window's id */
#define WINDOW_UNSETTLED 16u /* the record changed while the VM was busy: the memslot */
                             /* is not what the record says until the cell's thread */
                             /* settles it (space_vm_busy) */
#define WINDOW_VM (WINDOW_SLOT | WINDOW_UNSETTLED)

/* Maps the block pool. Terminates sv if the host refuses. */
void space_init(void);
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
int64_t space_op_map(struct cell* c, const struct sys_slot* s);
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
    SPACE_ACCESS_LIMIT,      /* a store would make a clean block dirty past the share of the
                                storing cell's slot (cell/sys.h, SYS_DIRTY_SHARE), or past
                                what one COMMIT writes of its space's, every slot's
                                together (sv/space.c, SPACE_DIRTY_MAX): likewise */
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
 * the block's kind, for the last, what the slot's cells hold dirty. */
void space_access_say(const struct cell* c, uint64_t ipa, enum space_access why);

/* Unmaps every window the capability in slot cap_index of c mapped (for
 * CAP_DROP), or every window of c (when it is done). Writes through them
 * stay with their blocks until a commit, or until space_discard or
 * space_cap_gone. */
void space_release_cap(struct cell* c, uint32_t cap_index);
/* A capability to the Space object was destroyed and the object is still
 * held: when every capability left is the replicator's, the space's
 * writes not yet committed are discarded, as with its last capability. */
void space_cap_gone(uint32_t object);
void space_release_cell(struct cell* c);
/* How many of c's windows its VM has a memslot for: the windows with a
 * unit, and those released or detached while the VM was busy and not
 * settled since. A cell whose VM has ended has its windows released with
 * no call to the host (sv/cell.c, cell_finish). */
uint32_t space_memslots(const struct cell* c);
/* c's VM is busy from here, in a call to the host that sv's lock is given
 * up for (sv/cell.h, vm_busy), or busy no longer: then every window whose
 * record changed meanwhile gets the memslot its record says, before the
 * cell runs again. A small unit that such a window left is cleared in
 * place where it is freed, and given to no block, until every VM has
 * been idle once more (sv/space.c, unit_release). Under the lock, on the
 * thread that serves the cell. */
void space_vm_busy(struct cell* c, bool busy);
/* The last capability to the space went, from a table or a message
 * (sv/cell.c, cap_release): its writes not yet committed go with it, its
 * units free and no longer charged to any share, so that the next to open
 * it, by id or by a binary's name, reads what was committed, as the next
 * boot would (docs/m2.md 1: uncommitted writes are lost with the cell). */
void space_discard(uint32_t space);
/* After space_discard, once the space's object is freed: sv holds nothing
 * of the space, and when it is on the store's dying list, new or being
 * deleted, one step of the walk runs, which may let go of it; the rest
 * after the next flush's end (docs/store_plan.md 13, "The walk"). */
void space_unheld(uint32_t space);

/* The heap of the binary at path: the space whose id sv derives from the
 * path, created with one block the first time; with fork, a copy-on-write
 * fork of it under a new id instead (docs/m2.md 1). Its handle, READ and
 * WRITE, goes into the cell's boot info. Terminates sv when the store has
 * no room. */
void space_heap(struct cell* c, const char* path, int fork);
/* The cell's default store (docs/kv.md 5): the space whose id sv derives
 * from the path, the cell's binary's or a named spawn's own name, under
 * another salt, created with one block the first
 * time; with fork, a copy-on-write fork of it, as the heap's. Its handle,
 * READ and WRITE, goes into the cell's boot info; the runtime maps it when
 * the app first asks for it. */
void space_default_store(struct cell* c, const char* path, int fork);
/* The same with READ alone, never forked: what a cell spawned without a
 * word gets of the store of a binary whose store has one writer
 * (cell/sys.h, SYS_BINARY_ONE_WRITER), so that the program's own cell is
 * the store's one writer and its end is the store's release: such a cell
 * reaches no persistent root and writes no table (docs/lang.md 4). */
void space_default_store_read(struct cell* c, const char* path);
/* A cell spawned with a word (docs/mailbox.md 6): the id of its table,
 * chained from its spawner's key and the word, the spawner's key its own
 * table's id when it was spawned with a word, else derived from start,
 * the name it was started under; and the table, the space of that id,
 * created with one block the first time, owned by the spawner's store,
 * the default store of a started one or the table of a named one, and
 * born at once, since no commit of a cell's names it (docs/store_plan.md
 * 13), and never forked, its handle in the boot info's store as a
 * default store's is (docs/kv.md 5), its Space object charged to the
 * cell's share, which is its spawner's, when the handle is its first. */
void space_table_id(const char* start, const uint64_t parent[2], const char* word, uint64_t id[2]);
void space_table(struct cell* c, const struct cell* parent, const uint64_t table[2]);
/* The bytes of the machine's memory that the heap of the binary at path
 * takes before the cell's main: the pages of its block 0 that are not
 * zero, when no unit holds the block, since the runtime reads the heap's
 * header there at start. Its later blocks are loaded at their first
 * access, which evicts a clean block's unit when the machine is short. */
uint64_t space_boot_fresh(const char* path);
/* Whether the replicator maps the heap of the binary or label at path,
 * or its default store, or with table not NULL the table, a named
 * spawn's, whose heap is its binary's (docs/mailbox.md 6), with WRITE
 * (docs/kvr.md 2): a cell on them cannot start now. */
int space_boot_busy(const char* path, const uint64_t table[2]);
/* Whether a capability with WRITE to the default store of the binary or
 * label at path is held other than the replicator's, in a live cell's
 * table or in a message in transit, which a start of a program whose
 * store has one writer may not meet (cell/sys.h, SYS_BINARY_ONE_WRITER;
 * docs/kv.md 5). The replicator's own is left out: the exclusion rule
 * governs it (space_boot_busy). */
int space_store_held(const char* path);
/* The slot of a live cell started under path whose table holds a
 * capability with WRITE to that store, the holder a person would stop, or
 * -1: a cell under the name on a fork= copy holds another space, and one
 * the started cell gave its handle to is no cell started under the name.
 * A walk of the slots, and of the tables of the cells started under the
 * name alone, for the line of a refused start. */
int64_t space_store_holder(const char* path);
/* How many objects space_heap and, when table is NULL, space_default_store
 * would create without fork, charged to no slot: one for each that has no
 * object yet (docs/mailbox.md 6: a spawn is refused up front). */
uint32_t space_boot_objects(const char* path, const uint64_t table[2]);
/* The same of space_table: 1 when the table has no Space object now. Its
 * object is charged to the share of the cell that gets it, its spawner's,
 * as a SPACE_CREATE's is, since a cell names as many tables as it has
 * words (cell/sys.h, SYS_OBJECTS_SHARE). */
uint32_t space_table_objects(const uint64_t table[2]);
/* Whether the store has room for the spaces they would create, those of
 * the two the store does not have yet: its records and its index's slots
 * (store_space_room), the table's under an owner. */
int space_boot_room(const char* path, const uint64_t table[2]);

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

#endif /* SV_SPACE_H */
