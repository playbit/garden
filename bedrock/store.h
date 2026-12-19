/* bedrock/store.h: the store, Bedrock's own layout on a block device: format
 * version 7 (docs/store.md), kept by the core, lib/ostore.c, which
 * bedrock/store.c embeds over a host device, under Bedrock's lock.
 * docs/store_plan.md and docs/revisions.md are the reasons. A space is an
 * object of the store, named here by its index, its record's number less
 * the two of the store's own, stable while Bedrock holds the space: a record
 * given back by the walk (docs/store_plan.md 13) is one Bedrock holds nothing
 * of, and its index is a new space's once a create takes the record
 * again, so an index below store_space_end may be no space's. Every function here
 * terminates Bedrock on a device error: a store Bedrock cannot read or write is not
 * one it can keep consistent. */
#ifndef BEDROCK_STORE_H
#define BEDROCK_STORE_H

#include <stdbool.h>
#include <stdint.h>

#include "lib/ostore_private.h"
#include "bedrock/sha256.h"

#define STORE_PAGES OSTORE_BLOCK_PAGES /* pages of a block: SYS_BLOCK_SIZE / SYS_PAGE_SIZE */

/* Opens the device at path read-write, checks the SHA-256 instructions are
 * there (hwcap: AT_HWCAP from the auxiliary vector), formats a device
 * whose superblock pages are zero, and opens the store. Prints what it
 * found. Any failure is fatal: the Garden image always has a store. */
void store_open(const char* path, uint64_t hwcap);
#ifdef BEDROCK_RING_TEST
struct ostore* store_test(void);
#endif
/* The store's identity: 16 random bytes drawn when it was formatted, never
 * changed; every cell of a run gets them in its boot info. Nonzero. */
void store_identity(uint64_t id[2]);
/* 16 random bytes from the kernel, nonzero: an id for a space or a store. */
void store_random_id(uint64_t id[2]);

/* ---- Spaces (docs/m2.md 1) -------------------------------------------- */

/* The space with this id: its index, or -1. */
int64_t store_space_find(const uint64_t id[2]);
/* Includes hidden ownerless or unheld NEW records for collision and pending-birth checks. */
int64_t store_space_lookup(const uint64_t id[2]);
/* One pending data block in index order. A resident writer holds a
 * reserved pair. A spill exchanges it for a verified working leaf. */
struct store_edit {
    struct store_edit*    next;
    uint32_t              index;
    bool                  prepared;
    bool                  refresh; /* reload base after cancellation or on eviction */
    struct ostore_pair    pair;
    struct ostore_private work;
};
struct store_space_state {
    struct space_pin*  pins;
    uint64_t           incarnation;
    uint64_t           refusal; /* outstanding physical refusal, volatile */
    uint32_t           units, dirty, discarded;
    uint32_t           object; /* pending bitmap row while dirty or discarded is nonzero */
    struct store_edit* edits;
    uint16_t           groups, paths; /* at most four groups and six nodes */
    uint32_t           write_wait;    /* raw replicator generation, zero when idle */
    struct ostore_pair path[6];       /* four groups of 512 blocks, two higher levels */
};
struct store_space_state* store_space_state(uint32_t space);
/* Unlink expires admitted grants before the record can be reused. */
uint64_t store_space_incarnation(uint32_t space);
void     store_space_expire(uint32_t space);
/* A cell retries the whole operation on SYS_E_DISK_FULL. Recovery
 * may drop the lock. Direct callers use store_space_create, store_admit
 * and store_start_room to flush and grow without dropping it. */
struct store_pressure {
    uint64_t idle;
    uint32_t batches;
    bool     waited, flushed, grew;
};
bool    store_recover(struct store_pressure* p);
int64_t store_try_create(const uint64_t id[2], uint64_t blocks, uint64_t flags, int64_t owner);
int64_t store_try_admit(uint32_t space, uint32_t index, uint32_t groups);
bool    store_start_room(uint32_t births);
/* A new space of blocks blocks with this id (nonzero, the caller's) and
 * flags (SYNCED, PRIVATE or 0 with optional DELETABLE, or NEW for a
 * pending start root), owned by the space owner, or by none for
 * STORE_NO_OWNER: its index, or SYS_E_FULL: the store's records or the
 * id's bucket of the index full, or fewer pages free than the store's
 * reserve and what its next flush is owed, this record's pages among them
 * (lib/ostore.h, ostore_create); SYS_E_INVALID for an owner being deleted.
 * Its blocks read as zero. One with an owner is a cell's, and new: it
 * exists from its birth (store_space_born), and the walk deletes it
 * once Bedrock holds nothing of it before (store_step). One without is Bedrock's,
 * a heap, a default store, the boot space, a snapshot, and stays. */
#define STORE_NO_OWNER (-1)
int64_t store_space_create(const uint64_t id[2], uint64_t blocks, uint64_t flags, int64_t owner);
/* The space's owner's index, or STORE_NO_OWNER: for a space Bedrock made and
 * for one being deleted. */
int64_t store_space_owner(uint32_t space);
/* Whether store_space_create of n spaces under ids, two words an id, none
 * of them the store's, owned of them under an owner, has room for every
 * one: the pages its next flush would owe for them free above the store's
 * reserve, the records, and the slots of the index's buckets the ids fall
 * in (ostore_room), and for one under an owner its birth after. Of no
 * spaces, yes. */
int store_space_room(const uint64_t* ids, uint32_t n, uint32_t owned);
/* A clone of space parent under a new id (docs/store_plan.md 6): its
 * index, or SYS_E_FULL: the family full, or what refuses a create. The
 * clone shares every node and page of the parent until one of them
 * commits. */
int64_t store_space_fork(uint32_t parent, const uint64_t id[2]);
/* Adds blocks zero blocks to a space: the new size, or SYS_E_FULL past
 * SYS_SPACE_BLOCKS_MAX, SYS_E_DISK_FULL without room for the nodes a taller tree
 * needs. */
int64_t store_space_grow(uint32_t space, uint64_t blocks);
/* How many spaces the store has, those being deleted among them. */
uint64_t store_space_count(void);
/* Past the store's last record: every space's index is below it, and an
 * index below it is a space, or a record given back, which
 * store_space_used says. */
uint32_t store_space_end(void);
int      store_space_used(uint32_t space);
/* A space's record: id, size in blocks, generation and flags
 * (SYS_SPACE_* state, including PRIVATE). */
void store_space_info(
    uint32_t space, uint64_t id[2], uint64_t* blocks, uint64_t* generation, uint64_t* flags);

/* ---- The walk (docs/store_plan.md 13) ---------------------------------- */

/* Whether the space is on the store's dying list: new, being deleted, or
 * born and not yet passed by the walk. */
int store_space_listed(uint32_t space);
/* A new space exists from now on, outside a transaction, under the lock:
 * the record changes, which the next flush makes durable. 0, or
 * SYS_E_FULL when the free pages do not cover the store's floor, what its
 * next flush is owed and the record's pages (ostore_born). A space that
 * is not new ends Bedrock: the caller asks. */
int64_t store_space_born(uint32_t space);
/* A refused direct map waits through reacquisition until the raw reader
 * observes zero holds, maps successfully or loses its role. */
void    store_wait_write(uint32_t space, bool busy);
void    store_space_unheld(uint32_t space);
void    store_replicator_end(void);
void    store_refused(uint32_t space);
int64_t store_arm_disk(const uint64_t id[2]);
void    store_refund(void);
/* Finish publication or capability cleanup before delivering SPACES. */
void store_notify(void);
/* Room for every metadata change in one COMMIT, including a blockless one. */
int                store_commit_room(uint32_t births, uint32_t deletes);
bool               store_paths(uint32_t space, uint32_t groups);
uint64_t           store_available(void);
struct store_edit* store_edit(uint32_t space, uint32_t index);
int64_t            store_admit(uint32_t space, uint32_t index, uint32_t groups);
void               store_forget(uint32_t space, struct store_edit* e);
/* Pass NULL for both outputs to verify without retaining a frame. */
int64_t store_reload(const struct store_edit* e, uint8_t* dst, struct ostore_block* node);
/* The single plan borrows the Spaces' reservations. Decide once, then
 * store_tx_end finishes cancellation or publication without reading. */
void    store_plan_begin(void);
int64_t store_decide(bool publish, uint32_t births, uint32_t deletes);
int64_t store_adopt(uint32_t index, struct store_edit* e, const struct ostore_block* cached);
void    store_restore(struct store_edit* e, const struct ostore_block* node);
void    store_consumed(struct store_edit* e);
/* Unlink under the lock. The walk waits for the remaining capabilities. */
int64_t store_space_delete(uint32_t space);
/* One step of the walk (ostore_step), under the lock and outside a
 * transaction: 1 when it did something, which changed a record for the
 * next flush; 0 when it could do nothing to the records it looked at;
 * SYS_E_FULL when the floor leaves too little room for the step. */
int64_t store_step(void);
/* The records on the dying list: the walk has run out when as many steps
 * in a row as look through them, store_dying() / OSTORE_STEP_RECORDS + 1,
 * did nothing. */
uint64_t store_dying(void);

/* ---- Blocks ----------------------------------------------------------- */

/* The window owns the pin until close. Its leaf survives publication. */
int64_t store_pin(
    uint32_t space, uint32_t index, struct ostore_pin* pin, struct ostore_hold* words);
int64_t store_pin_read(const struct ostore_pin* pin, uint8_t* dst, struct ostore_block* node);
void    store_unpin(struct ostore_pin* pin);
/* The block's content into dst (SYS_BLOCK_SIZE bytes) and its level-1
 * node into node, every page checked against its hash; zero, with the
 * zero page's hashes, when the block holds only zeros. -1 when it cannot
 * be read here, a page or a node on its path failing, which the store
 * reported (docs/store.md, "Reading"). */
int64_t store_block_read(uint32_t space, uint32_t index, uint8_t* dst, struct ostore_block* node);
/* Initialize the level-1 node for a committed zero block. */
void store_zero_node(struct ostore_block* node);
/* The pages of node's block that are not zeros, a bit each in pages (bit
 * i % 64 of word i / 64). */
void store_node_pages(const struct ostore_block* node, uint64_t pages[STORE_PAGES / 64]);
/* The same for the block as the drive holds it, by its node alone, for a
 * count of what loading it will take: every page of a block written whole,
 * and every page when its node cannot be read, which the load will find
 * and refuse. */
int64_t store_block_pages(
    uint32_t space, uint32_t index, uint64_t pages[STORE_PAGES / 64], struct ostore_scan* scan);

/* ---- Transactions (docs/m2.md 3) -------------------------------------- */

/* The first Space opens the transaction. Each later Space finishes the previous path. */
void    store_tx_space(uint32_t space);
int64_t store_tx_discard(uint32_t space, uint32_t index);
/* A frozen writer retains its reservation for rollback. A direct
 * transaction consumes it. Outside a transaction, stage privately. An unreadable base leaves the
 * reservation intact. Write the changed pages of src (SYS_BLOCK_SIZE bytes) and refill node with
 * their hashes and places. The transaction's blocks come space by space, each space's blocks in
 * increasing order. The pages that changed are found against shadow, the block's bytes as node
 * describes them (docs/revisions.md 3), or by hashing every page when it is NULL. held, when not
 * NULL, has a bit per page (bit i % 64 of word i / 64) set where src or shadow may hold other than
 * zeros; a page without it is zero in both and neither is read there, which on memory the host
 * backs a page at a time spares a fault for each page it has none for. */
int64_t store_stage(
    uint32_t             space,
    uint32_t             index,
    const uint8_t*       src,
    struct ostore_block* node,
    const uint8_t*       shadow,
    const uint64_t*      held,
    struct store_edit*   edit);
/* Closes the transaction, if one was begun: the generation now current,
 * durable at the end of the next flush to begin. */
int64_t store_tx_end(void);

/* ---- The flush (docs/store.md, "Writing"; docs/m3.md 3) --------------- */

/* A flush makes every transaction and record change before its begin
 * durable, in three steps, one flush at a time. store_flush_begin, under
 * the lock: what the flush writes is taken; the generation it takes, or 0
 * with nothing changed since the last flush or no store open, and then
 * there is no flush. store_flush_write, by the thread that began, holding
 * no lock: the records and the free space, fsync, the superblock, fsync.
 * store_flush_end, under the lock, by whoever finds the flush written: the
 * places released before the begin are free unless pinned. Returns the
 * generation on the drive.
 * Transactions and record changes go on between a begin and its end, into
 * the next flush. */
uint64_t store_flush_begin(void);
void     store_flush_write(void);
uint64_t store_flush_end(void);
/* Everything so far on the drive, in one hold of the lock: a flush another
 * thread is writing is waited for and ended here, then what changed since
 * is flushed. The generation on the drive after it. For the ways out, and
 * for a caller that cannot let go of the lock. */
uint64_t store_flush(void);
/* The generation on the drive: the last flush ended. Under the lock. */
uint64_t store_flushed(void);
/* The generation the drive has once everything so far is on it: what a
 * caller that waits for the drive waits for store_flushed to reach. Under
 * the lock. */
uint64_t store_flush_target(void);
/* At the end of a run: commit count, peak blocks per transaction,
 * blocks written whole, nodes, pages written, folds, blocks a shadow
 * told apart, new spaces born, steps of the walk and records on its list. */
void store_report(void);

#endif /* BEDROCK_STORE_H */
