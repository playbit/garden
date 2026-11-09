/* sv/store.h: the store, sv's own layout on a block device. docs/store.md is
 * the format and the contract; docs/m2.md 2 and 3 are the reasons. Spaces
 * and blocks are named by their table indices, stable for a run. Every
 * function here terminates sv on a device error: a store sv cannot read or
 * write is not one it can keep consistent. */
#ifndef SV_STORE_H
#define SV_STORE_H

#include <stdint.h>

/* The format's numbers (docs/store.md). No cell sees them. */
#define STORE_VERSION     1
#define STORE_SPACES_MAX  256  /* space entries in a table slot */
#define STORE_BLOCKS_MAX  4096 /* block entries in a table slot: 8 GiB of blocks */
#define STORE_EXTENTS_MAX 8192 /* revision extents: a current and a parent for every block */

/* Opens the device at path read-write, checks the SHA-256 instructions are
 * there (hwcap: AT_HWCAP from the auxiliary vector), formats an all-zero
 * device, and loads the newest table that verifies. Prints what it found.
 * Any failure is fatal: the Garden image always has a store. */
void store_open(const char* path, uint64_t hwcap);
/* The store's identity: 16 random bytes drawn when it was formatted (or at
 * its first open since the field exists), never changed; every cell of a
 * run gets them in its boot info. Nonzero. */
void store_identity(uint64_t id[2]);
/* 16 random bytes from the kernel, nonzero: an id for a space or a store. */
void store_random_id(uint64_t id[2]);

/* ---- Spaces (docs/m2.md 1) -------------------------------------------- */

/* The space with this id: its index, or -1. */
int64_t store_space_find(const uint64_t id[2]);
/* A new space of blocks blocks with this id (nonzero, the caller's) and
 * flags (SYS_SPACE_*): its index, or SYS_E_FULL. Its blocks have no
 * revision and read as zero. */
int64_t store_space_create(const uint64_t id[2], uint64_t blocks, uint64_t flags);
/* A copy-on-write fork of space parent under a new id: its index, or
 * SYS_E_FULL. The fork's blocks are the parent's current revisions until it
 * commits its own; the extents are shared and counted. */
int64_t store_space_fork(uint32_t parent, const uint64_t id[2]);
/* Adds blocks zero blocks to a space: the new size, or SYS_E_FULL past
 * SYS_SPACE_BLOCKS_MAX. */
int64_t store_space_grow(uint32_t space, uint64_t blocks);
/* How many spaces the store has: the indices below it are spaces. */
uint32_t store_space_count(void);
/* A space's entry: id, size in blocks, generation and flags. */
void store_space_info(
    uint32_t space, uint64_t id[2], uint64_t* blocks, uint64_t* generation, uint64_t* flags);

/* ---- Blocks ----------------------------------------------------------- */

/* Whether block index of a space has a revision (an entry). */
int store_block_has(uint32_t space, uint32_t index);
/* The block's content into dst (SYS_BLOCK_SIZE bytes): its current revision
 * if that verifies, else its parent, reported; zero when it has none. -1
 * when both revisions fail their hash, reported. */
int64_t store_block_read(uint32_t space, uint32_t index, uint8_t* dst);

/* ---- Transactions (docs/m2.md 3) -------------------------------------- */

/* Whether the store has room for a transaction of revisions revisions, of
 * which new_entries are of blocks with no entry yet. Checked before the
 * first write, so that a transaction never stops halfway. */
int store_tx_room(uint32_t new_entries, uint32_t revisions);
/* A new revision of block index of a space, from src (SYS_BLOCK_SIZE bytes):
 * written to a free extent, hashed, its entry moved on, in the transaction
 * being built (opened by the first write). 0, or SYS_E_FULL. */
int64_t store_tx_write(uint32_t space, uint32_t index, const uint8_t* src);
/* Closes the transaction, if one was opened: the generation now current,
 * printed as one line. Durable at the next store_flush. */
int64_t store_tx_end(void);
/* Makes every transaction and table change so far durable (docs/store.md,
 * "Writing"); nothing to do when nothing changed or no store is open. The
 * generation on the drive after it. */
uint64_t store_flush(void);

#endif /* SV_STORE_H */
