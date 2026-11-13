/* sv/store.h: the store, sv's own layout on a block device. docs/store.md is
 * the format and the contract (version 2); docs/m2.md 2 and 3 and
 * docs/revisions.md are the reasons. Spaces
 * and blocks are named by their table indices, stable for a run. Every
 * function here terminates sv on a device error: a store sv cannot read or
 * write is not one it can keep consistent. */
#ifndef SV_STORE_H
#define SV_STORE_H

#include <stdint.h>

#include "sv/sha256.h"

/* The format's numbers (docs/store.md, docs/revisions.md 2). No cell sees them. */
#define STORE_VERSION        2
#define STORE_SPACES_MAX     256  /* space entries in a table slot */
#define STORE_BLOCKS_MAX     4096 /* block entries in a table slot: 8 GiB of blocks */
#define STORE_EXTENTS_MAX    8192 /* revision extents: a current and a parent for every block */
#define STORE_PAGES          512  /* pages of a block: SYS_BLOCK_SIZE / SYS_PAGE_SIZE */
#define STORE_SPREAD_MAX     6    /* extents a revision may name (docs/revisions.md decision 4) */
#define STORE_MANIFEST_SLOTS 5    /* a delta extent's first slots: the head, four of hashes */
#define STORE_DELTA_PAGES    (STORE_PAGES - STORE_MANIFEST_SLOTS) /* pages a delta extent holds */
#define STORE_DELTA_MAX                                                      \
    256 /* changed pages past which a revision is written whole (decision 7) \
         */

/* A revision's manifest (docs/revisions.md 2): the hash of each of its
 * pages, and where each lies, extent << 16 | slot, 0 for the zero page.
 * The hash of the 512 hashes is the revision's. The embedder keeps one
 * per loaded block: store_block_read fills it, store_tx_write reads and
 * refills it. */
struct store_manifest {
    uint8_t  hash[STORE_PAGES][SHA256_SIZE];
    uint32_t loc[STORE_PAGES];
};

/* Opens the device at path read-write, checks the SHA-256 instructions are
 * there (hwcap: AT_HWCAP from the auxiliary vector), formats an all-zero
 * device, and loads the newest table that verifies. Prints what it found.
 * Any failure is fatal: the Garden image always has a store. */
void store_open(const char* path, uint64_t hwcap);
/* The store's identity: 16 random bytes drawn when it was formatted, never
 * changed; every cell of a run gets them in its boot info. Nonzero. */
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
/* The block's content into dst (SYS_BLOCK_SIZE bytes) and its manifest into
 * m: its current revision if that verifies page by page, else its parent,
 * reported; zero, with the zero page's manifest, when it has none. -1
 * when both revisions fail, reported. */
int64_t store_block_read(uint32_t space, uint32_t index, uint8_t* dst, struct store_manifest* m);
/* The pages of m's revision that are not the zero page, a bit each in
 * pages (bit i % 64 of word i / 64): what a block holds that a page of
 * zeros does not. */
void store_manifest_pages(const struct store_manifest* m, uint64_t pages[STORE_PAGES / 64]);
/* The same for the block's current revision as the drive says it before a
 * read, for a count of what loading the block will take: no page without
 * a revision, every page of a whole one, a delta's located pages from its
 * head, one page read. Unverified: the read that loads the block may find
 * the revision broken and take its parent, so the count is an estimate. */
void store_block_pages(uint32_t space, uint32_t index, uint64_t pages[STORE_PAGES / 64]);

/* ---- Transactions (docs/m2.md 3) -------------------------------------- */

/* Whether the store has room for a transaction of revisions revisions, of
 * which new_entries are of blocks with no entry yet. Checked before the
 * first write, so that a transaction never stops halfway. */
int store_tx_room(uint32_t new_entries, uint32_t revisions);
/* A new revision of block index of a space, from src (SYS_BLOCK_SIZE bytes):
 * a delta against m, its manifest as loaded, when STORE_DELTA_MAX pages or
 * fewer differ from it, else whole; m refilled with the new revision's.
 * NULL for a block the caller never loaded, whose revision is whole, and
 * then shadow and held are NULL too. The pages that differ are found
 * against shadow, the block's bytes as m describes them
 * (docs/revisions.md 3), or by hashing every page when it is NULL. held,
 * when not NULL, has a bit per page (bit i % 64 of word i / 64) set where
 * src or shadow may hold other than zeros; a page without it is zero in
 * both and neither is read there, which on memory the host backs a page
 * at a time spares a fault for each page it has none for. The revision is
 * written to a free extent, hashed by the page, its entry moved on, in
 * the transaction being built (opened by the first write). 0, or
 * SYS_E_FULL. */
int64_t store_tx_write(
    uint32_t               space,
    uint32_t               index,
    const uint8_t*         src,
    struct store_manifest* m,
    const uint8_t*         shadow,
    const uint64_t*        held);
/* Closes the transaction, if one was opened: the generation now current,
 * printed as one line with the time since its first write. Durable at the
 * end of the next flush to begin. */
int64_t store_tx_end(void);

/* ---- The flush (docs/store.md, "Writing"; docs/m3.md 3) --------------- */

/* A flush makes every transaction and table change before its begin
 * durable, in three steps, one flush at a time. store_flush_begin, under
 * the lock: what the flush writes is taken; the generation it takes, or 0
 * with nothing changed since the last flush or no store open, and then
 * there is no flush. store_flush_write, by the thread that began, holding
 * no lock: the table, fsync, the superblock, fsync. store_flush_end, under
 * the lock, by whoever finds the flush written: the extents released
 * before the begin are free; the generation on the drive. Transactions and
 * table changes go on between a begin and its end, into the next flush. */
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
/* At the end of a run: the commits, the revisions written whole and as
 * deltas, the pages written, the folds. */
void store_report(void);

#endif /* SV_STORE_H */
