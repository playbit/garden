/* lib/ostore.h: the object store, format version 5: the core sv keeps its
 * store with (sv/store.c embeds it), and that lib/test/ostore_test.c tests
 * against a model on the Mac in every build. docs/store.md is the format's
 * contract. Freestanding and without I/O: the embedder owns the struct
 * ostore and defines the ostore_host_* functions below, the device among
 * them. Every table here is fixed, nothing
 * allocates, every loop is bounded by a constant below or by the device's
 * size, and no function recurses. Tier A: what stands between an app and
 * its data.
 *
 * The format, in brief (all integers little-endian, a hash SHA-256):
 *
 * - A page is 4,096 bytes; a place is a page number, 64 bits, 0 for none;
 *   an extent is 512 pages from a multiple of 512. The device is P pages,
 *   whole extents. Pages 0 and 1 are superblocks A and B, P-2 and P-1 their
 *   second copies; after page 1 and before page P-2 lie the two copies of
 *   the free-space area; between them every other page, given out by the
 *   bit.
 * - An object is a hash tree shaped like a page table: a node has 512
 *   children, a level-1 node's children are pages, a level-l node's are
 *   nodes of level l-1; height 1 to 4 covers 2 MiB, 1 GiB, 512 GiB,
 *   256 TiB. A node's hash is the hash of its 512 children's hashes, so a
 *   level-1 node's is version 2's revision hash. A child of zeros has its
 *   level's zero hash and no place. A pointer is a hash and one place, or
 *   two for a node and for a page of objects 0 and 1, the form of what it
 *   points to in the place's top four bits (OSTORE_FORM_*). A node's two
 *   copies are written in different extents; a block may instead be one
 *   whole extent, page i at page i, its page hashes made at a read.
 * - A pointer to a node also holds its check: the first 8 bytes of
 *   SHA-256 of the node's bytes as stored, which the two copies share. The
 *   hash covers no place; the check covers every byte, the places and the
 *   children's checks among them. A copy whose bytes give the check and
 *   whose children's hashes give the hash is the node; one that fails
 *   either is reported and the other copy read. So every node above level
 *   1 holds a check a child, and the record and the superblock one for the
 *   top. A pointer to a page or a whole extent has none: their hashes
 *   cover their bytes.
 * - Object 0 is the table of records, 256 bytes each (struct
 *   ostore_record), its root in the superblock; record 0 is the table's
 *   head (struct ostore_head), record 1 object 1's. Object 1 is the index
 *   from id to record: linear hashing, a bucket a page (struct
 *   ostore_bucket), the hash SHA-256 of the store's identity and the id.
 *   An object may have an owner, another object, which lists what it owns;
 *   a record that is new or being deleted is on the dying list, whose
 *   first is in the superblock; a record given back is on the free list,
 *   whose first is in record 0.
 *   Both are trees as any object's whose pages have two places, and they
 *   use of a level-1 node only its first 73 children and of a node above
 *   only its first 64, so that every node of theirs is one sparse page.
 * - Free space is one bit a page, 1 for in use. Each bitmap page and each
 *   page of the tree of hashes above them (102 entries of a hash and a
 *   home, struct ostore_entry) has two homes, and a flush writes the one
 *   that does not hold the current version, at both copies of the area;
 *   the top entry is in the superblock.
 *
 * Nodes, data and the free space are written by a transaction and by the
 * flush (docs/store.md, "Writing"): what a place was is free again at the
 * end of the flush that made its release durable, and a superblock names
 * nothing that was overwritten. */
#ifndef LIB_OSTORE_H
#define LIB_OSTORE_H

#include <stdint.h>

#define OSTORE_PAGE_SIZE   4096
#define OSTORE_BLOCK_PAGES 512 /* a block, 2 MiB: what a level-1 node covers */
#define OSTORE_HASH_SIZE   32
#define OSTORE_LEVELS      4            /* heights 1 to 4: 2 MiB, 1 GiB, 512 GiB, 256 TiB */
#define OSTORE_SIZE_MAX    (1ull << 36) /* an object's size in pages: what height 4 covers */
#define OSTORE_VERSION     5

/* The device: whole extents, 256 MiB to 64 GiB. The format has no largest
 * device; this is the core's, which holds the bitmap in RAM whole, 2 MiB
 * at the largest, twice more for the pages released, and a copy of the
 * pages a flush writes: 8 MiB of tables, sized for the largest device
 * whatever the device is (docs/store_plan.md 12 says what that costs and
 * the way out of it). */
#define OSTORE_DEVICE_MIN 65536u
#define OSTORE_DEVICE_MAX (1u << 24)
#define OSTORE_EXTENT_MAX (OSTORE_DEVICE_MAX / OSTORE_BLOCK_PAGES)

/* Objects 0 and 1 are held in RAM whole: 16,384 records, 1,024 pages, and
 * the buckets they need. Linear hashing splits a bucket once the index is
 * a quarter full, so that a bucket not yet split, which takes twice the
 * average, is at most half full: 516 buckets for 16,382 objects. The
 * format holds more (docs/store.md, "Object 0"); these are the core's,
 * 6 MiB and as much again for a flush's copies. */
#define OSTORE_RECORDS_MAX  16384
#define OSTORE_TABLE_PAGES  (OSTORE_RECORDS_MAX / 16)
#define OSTORE_BUCKET_SLOTS 127
#define OSTORE_BUCKETS_MAX \
    ((4 * OSTORE_RECORDS_MAX + OSTORE_BUCKET_SLOTS - 1) / OSTORE_BUCKET_SLOTS)
/* An object and its relatives, a relative being deleted among them until
 * the walk frees its record: a 17th clone is refused (ostore_clone). */
#define OSTORE_FAMILY_MAX 16

/* The trees of objects 0 and 1 keep every node sparse, one page: of a
 * level-1 node only children 0 to 72 are used (OSTORE_SPARSE2_MAX), of a
 * node above only children 0 to 63 (OSTORE_UPPER_SPARSE_MAX). So a flush
 * needs no run of free pages longer than one and cannot fail for the free
 * space's fragmentation. The nodes of a tree of pages pages, level by
 * level, and all of them at the most (a level 3 of one node is counted
 * whether the tree has it or not). */
#define OSTORE_OWN_FAN1      73
#define OSTORE_OWN_FAN       64
#define OSTORE_OWN_L1(pages) (((pages) + OSTORE_OWN_FAN1 - 1) / OSTORE_OWN_FAN1)
#define OSTORE_OWN_UP(nodes) (((nodes) + OSTORE_OWN_FAN - 1) / OSTORE_OWN_FAN)
#define OSTORE_OWN_NODES(pages)                                 \
    (OSTORE_OWN_L1(pages) + OSTORE_OWN_UP(OSTORE_OWN_L1(pages)) \
     + OSTORE_OWN_UP(OSTORE_OWN_UP(OSTORE_OWN_L1(pages))))

/* A single transaction can name at most this many blocks. */
#define OSTORE_TX_BLOCKS_MAX 1024
#define OSTORE_NODE_PAGES    7 /* the longest node, OSTORE_FORM_UPPER_DENSE */
/* A commit's allocation bound. Each nonzero write can take a whole block
 * and a level-1 node in its run. Each node needs a pair of reserved ranges.
 * The last record and block locate the previous path when counting a sorted list. */
struct ostore_tx_size {
    uint32_t blocks, data, nodes, records;
    uint64_t last_rec, last_block;
};
#define OSTORE_TX_PAGES(size) \
    ((size).data * (OSTORE_BLOCK_PAGES + 5) + (size).nodes * (2 * OSTORE_NODE_PAGES))
/* The pages a flush takes at the most: every page of objects 0 and 1 and
 * every node of theirs, each at two places, 3,136. */
#define OSTORE_FLUSH_PAGES_MAX                                                         \
    (2                                                                                 \
     * (OSTORE_TABLE_PAGES + OSTORE_OWN_NODES(OSTORE_TABLE_PAGES) + OSTORE_BUCKETS_MAX \
        + OSTORE_OWN_NODES(OSTORE_BUCKETS_MAX)))
/* What the next flush is owed for an operation that changes n pages of
 * object 0, or of object 1, at the most: two places for each page and for
 * a level-1 node of its own, and for one node at each level above, which
 * is all the nodes they have there (lib/ostore.c asserts it).
 * Operations are refused by it (lib/ostore.c, "What the next flush
 * owes"): a create by OSTORE_OWED_CREATE, 28 pages (record 0's page and
 * the new record's; the id's bucket and the two a split changes), one
 * under an owner by OSTORE_OWED_OWNED, 36 (its owner's record and the
 * record that was the owner's first), a clone by 32 (its original's
 * record too), a grow by OSTORE_OWED(1), 8, and a transaction changing r object
 * records by OSTORE_OWED(r). A birth changes its record. A
 * delete, and a step that marks a record as one does, changes the record,
 * record 1 for the index's top, its owner's or the one before it among
 * its owner's, and the one after it, and its id's bucket:
 * OSTORE_OWED_DELETE, 28. A step that takes a
 * born record off the dying list changes it and the one before it there;
 * one that lets go of blocks, the record; one that frees a record, the
 * record, record 0, the one before it in its family's ring and the one
 * before it on the dying list. OSTORE_OWED_STEP is the most of these. */
#define OSTORE_OWED(n)     (2 * (2 * (uint64_t)(n) + OSTORE_LEVELS - 2))
#define OSTORE_OWED_CREATE (OSTORE_OWED(2) + OSTORE_OWED(3))
#define OSTORE_OWED_OWNED  (OSTORE_OWED(4) + OSTORE_OWED(3))
#define OSTORE_OWED_CLONE  (OSTORE_OWED(3) + OSTORE_OWED(3))
#define OSTORE_OWED_DELETE (OSTORE_OWED(4) + OSTORE_OWED(1))
#define OSTORE_OWED_STEP   OSTORE_OWED_DELETE

/* What a delete, a birth and a step leave free beside what the next flush
 * is owed, where a cell's other operations leave the reserve, a
 * sixty-fourth of the device: an extent and a page, which is what puts a
 * flush's second copies in another extent than its first (lib/ostore.c,
 * "What the next flush owes"). So a delete does not fail for room that
 * other operations took (docs/store_plan.md decision 27). */
#define OSTORE_FLOOR (OSTORE_BLOCK_PAGES + 1)

/* A step of the walk (ostore_step) looks at this many records of the
 * dying list at the most, and lets go of positions of one object's tree
 * until it has read OSTORE_STEP_READS nodes or passed OSTORE_STEP_MOVES
 * positions: the embedder runs it under its lock. A position is a block,
 * or a child of a node that is passed whole. A step passes one at the
 * least and finishes the one in hand,
 * so it reads OSTORE_STEP_READS nodes and what one position takes at
 * the most: the object's nodes on its path, four, and each relative's
 * path once for each level the position is asked at. Numbers to start
 * from; docs/store_plan.md 13 says what measures them. */
#define OSTORE_STEP_RECORDS 16
#define OSTORE_STEP_READS   8
#define OSTORE_STEP_MOVES   64

/* A block's node is read in one read with the pages in use after it, up to
 * this many pages in all where the extent has them: a small object's last
 * commit put its pages there, so that it loads in that read
 * (docs/store_plan.md 5). Eight: a sparse node and seven pages, a dense one
 * and three. A thousand objects of one page loaded in a scattered order
 * took 256 us each under sv's lock as two reads, 70 in one read of eight
 * pages and 74 to 77 of 32 (docs/measurements/store-v3.md). */
#define OSTORE_PREFETCH 8

/* A block's pages lie in at most this many runs of consecutive places when
 * the free space allows it (the fold); a block in more is read run by run.
 * A block of more changed pages than OSTORE_WHOLE_PAGES is written whole
 * when a wholly free extent exists. */
#define OSTORE_FOLD_RUNS   8
#define OSTORE_WHOLE_PAGES 256

/* The free-space area: a bitmap page covers 32,768 pages; a hash page has
 * 102 entries. 512 bitmap pages at the largest device, 6 pages of hashes
 * above them and one above those: 519 items. */
#define OSTORE_BITMAP_BITS (OSTORE_PAGE_SIZE * 8)
#define OSTORE_FREE_FANOUT 102
#define OSTORE_BITMAP_MAX  (OSTORE_DEVICE_MAX / OSTORE_BITMAP_BITS)
#define OSTORE_ITEMS_MAX   (OSTORE_BITMAP_MAX + OSTORE_BITMAP_MAX / OSTORE_FREE_FANOUT + 3)
#define OSTORE_FREE_LEVELS 4

/* A pointer's form, the top four bits of each of its places. A level-1
 * node is of form 1 or 2 in a cell's object, one place a child, and of
 * form 5 in object 0 or 1, whose pages have two; a node above level 1 is
 * of form 6 or 3, two places and a check a child. */
#define OSTORE_FORM_PAGE         0 /* a data page; or nothing, when the place is 0 */
#define OSTORE_FORM_SPARSE1      1 /* one page: 85 entries of 48 bytes */
#define OSTORE_FORM_DENSE1       2 /* five pages */
#define OSTORE_FORM_UPPER_DENSE  3 /* seven pages */
#define OSTORE_FORM_WHOLE        4 /* a block in one extent, no node stored: level 1's only */
#define OSTORE_FORM_SPARSE2      5 /* one page: 73 entries of 56 bytes */
#define OSTORE_FORM_UPPER_SPARSE 6 /* one page: 64 entries of 64 bytes */
#define OSTORE_SPARSE1_MAX       85
#define OSTORE_SPARSE2_MAX       73
#define OSTORE_UPPER_SPARSE_MAX  64
#define OSTORE_PLACE_PAGE        ((1ull << 60) - 1)

/* Errors: negative. */
#define OSTORE_E_INVALID                                                    \
    (-1) /* arguments out of range: no such object, a block past it, a size \
          */
/* No room: the device's free pages, above what the next flush is owed and
 * the reserve, or the floor for a birth, a delete and a step
 * (OSTORE_FLOOR); the records, a bucket, a family. */
#define OSTORE_E_FULL (-2)
#define OSTORE_E_IO   (-3) /* a block that cannot be read here: a page failed, a node's copies */
#define OSTORE_E_NOTFOUND (-4) /* no object with that id; no block after the one asked */
#define OSTORE_E_EXISTS   (-5) /* an object with that id exists */
#define OSTORE_E_EMPTY    (-6) /* open: every superblock page is zero; format the device */
#define OSTORE_E_CORRUPT  (-7) /* open: no superblock or none of the store's records verify */

/* What ostore_host_report names: a copy that failed while another served,
 * a page that failed, or (CHECK) a rule of the format that ostore_verify
 * found broken. */
#define OSTORE_R_SUPER  1 /* a superblock copy that does not verify */
#define OSTORE_R_FREE   2 /* a copy of a free-space home that fails its hash */
#define OSTORE_R_NODE   3 /* a node's copy: its check, its hash or its shape */
#define OSTORE_R_RECORD 4 /* a copy of a page of object 0 or 1 */
#define OSTORE_R_PAGE   5 /* a data page: its block cannot be read */
#define OSTORE_R_WHOLE  6 /* a block written whole that fails its hash: it cannot be read */
#define OSTORE_R_CHECK  7 /* ostore_verify: the store breaks a rule of the format */

/* The embedder's. dev is what ostore_open or ostore_format was given.
 * Reads and writes are whole pages; a device that fails one is the
 * embedder's to end, and these return only when they succeeded. */
void           ostore_host_read(void* dev, uint64_t page, void* buf, uint64_t pages);
void           ostore_host_write(void* dev, uint64_t page, const void* buf, uint64_t pages);
void           ostore_host_sync(void* dev);
void           ostore_host_report(void* dev, uint32_t kind, uint64_t place, const char* what);
_Noreturn void ostore_host_fail(void* dev, const char* what);
/* Whether the embedder holds the object of record rec: something of its
 * own names the record and may read or write the object again. ostore_step
 * asks it of a record that is new or being deleted, and leaves one that is
 * held as it is. A record being deleted is found by no id, so once this is
 * 0 for one it stays 0, and the embedder passes the record's number to
 * nothing until a create returns it again. */
int ostore_host_held(void* dev, uint64_t rec);
/* Wake a watcher when removal from the id index makes reopening impossible. */
void ostore_host_unlinked(void* dev, uint64_t rec);

struct ostore_ptr {
    uint8_t  hash[OSTORE_HASH_SIZE];
    uint64_t place[2]; /* form << 60 | page; the second 0 when there is one */
    uint64_t check;    /* a node's, of its bytes as stored; 0 for a page or a whole block */
};

/* A node as the core holds it: every child's pointer, zero ones too. */
struct ostore_node {
    struct ostore_ptr child[OSTORE_BLOCK_PAGES];
};

/* A loaded block's level-1 node as the embedder keeps it beside the
 * block's bytes, what version 2 kept as a manifest: ostore_block_read fills it,
 * ostore_tx_write reads and refills it. 20 KiB. */
struct ostore_block {
    uint8_t  hash[OSTORE_BLOCK_PAGES][OSTORE_HASH_SIZE];
    uint64_t place[OSTORE_BLOCK_PAGES]; /* 0 for a page of zeros */
};

/* A record of object 0, 256 bytes. A record in use is an object's: one
 * that is new exists until its first birth (ostore_born) and is given up
 * when nothing holds it before; one being deleted is found by no id, and
 * is let go of once nothing holds it: what it owns marked, its tree from
 * progress on, then the record, which is free. New, being deleted, or
 * born and not yet passed by the walk, it is on the dying list. A free
 * record has flags 0 and every field zero but next, the next free one. */
#define OSTORE_REC_USED     1
#define OSTORE_REC_SYNCED   2  /* the embedder's, kept as given */
#define OSTORE_REC_DELETING 4  /* being deleted */
#define OSTORE_REC_NEW      8  /* made and not yet born */
#define OSTORE_REC_PRIVATE  64 /* excluded from general replication, including clones */
#define OSTORE_REC_CELL     32 /* explicit cell create, eligible for deletion by a writer */
#define OSTORE_REC_LISTED   16 /* on the dying list */
struct ostore_record {
    uint64_t          id[2];      /* never zero */
    uint64_t          flags;      /* OSTORE_REC_* */
    uint64_t          size;       /* pages, 1 to OSTORE_SIZE_MAX */
    uint64_t          generation; /* the transaction that last changed its pages, 0 for none */
    uint64_t          height;     /* 1 to 4: the lowest that covers size */
    struct ostore_ptr top;
    uint64_t          owner; /* record numbers, 0 for none: 0 in a record being deleted */
    uint64_t          first; /* the first record it owns */
    uint64_t          next;  /* its neighbours among its owner's; of a free record, the next */
    uint64_t          prev;
    uint64_t          relative; /* the next of its family, a ring; 0 alone */
    uint64_t          progress; /* of one being deleted: the blocks let go of so far */
    uint64_t          dying;    /* the next record of the dying list, 0 at its end */
    uint8_t           zero[96];
};

/* Record 0: the table's head. */
struct ostore_head {
    uint64_t free;  /* the first free record, 0 for none */
    uint64_t count; /* records in the table, 2 and up: object 0 is count / 16 pages, rounded
                       up */
    uint64_t used;  /* records of objects in use: the index's entries and those being deleted */
    uint8_t  zero[232];
};

struct ostore_slot {
    uint64_t id[2];
    uint64_t record;
    uint64_t zero;
};

struct ostore_bucket {
    uint64_t           count; /* slots in use, packed from 0 */
    uint64_t           zero[3];
    struct ostore_slot slot[OSTORE_BUCKET_SLOTS];
};

struct ostore_entry { /* a free-space hash page's: a child's hash and the home holding it */
    uint8_t  hash[OSTORE_HASH_SIZE];
    uint64_t home;
};

/* What ostore_verify found at each page of the device. */
#define OSTORE_AT_FIXED  1 /* a superblock or free-space page that holds nothing current */
#define OSTORE_AT_SUPER  2
#define OSTORE_AT_FREE   3 /* a current free-space home */
#define OSTORE_AT_NODE   4
#define OSTORE_AT_RECORD 5 /* a page of object 0 or 1 */
#define OSTORE_AT_PAGE   6 /* a data page, of a block written whole too */
struct ostore_reach {
    uint32_t kind;   /* OSTORE_AT_*, 0 for a page nothing reaches */
    uint32_t record; /* the object the walk reached it from first */
    uint32_t level;  /* 0 a page, 1 to 4 a node */
    uint32_t copy;   /* which of the pointer's places */
    uint64_t pos;    /* its position at its level: the page, the block, ... */
};

/* A range of pages taken for nodes at a transaction's begin. */
struct ostore_range {
    uint64_t page;
    uint32_t pages;
    uint32_t used;
};

struct ostore_write {
    uint64_t       page;
    const uint8_t* buf;
};

/* The tree being changed by a transaction: one node at each level above 1
 * on the path to the block written last. */
struct ostore_path {
    uint32_t           valid;
    uint32_t           dirty;
    uint64_t           pos;
    struct ostore_ptr  old; /* as the parent named it when the transaction began */
    struct ostore_node node;
};

struct ostore_sort {
    uint64_t place;
    uint32_t page;
    uint32_t zero;
};

/* What ostore_stats says, for the embedder's lines. */
struct ostore_stats {
    uint64_t identity[2];
    uint64_t generation; /* the newest transaction's or flush's */
    uint64_t flushed;    /* on the drive: the last flush ended */
    uint64_t target;     /* what flushed is once everything so far is on the drive */
    uint64_t pages;      /* P */
    uint64_t free_pages;
    uint64_t objects; /* records of objects, the cells', those being deleted among them */
    uint64_t records; /* the table's count: records 2 to records - 1 are objects' or free */
    uint64_t dying;   /* records on the dying list */
    uint64_t commits; /* the counts since open or format */
    uint64_t whole;   /* blocks written whole */
    uint64_t nodes;   /* nodes written, each twice */
    uint64_t node_pages;
    uint64_t data_pages; /* pages of data written, whole blocks' too */
    uint64_t folds;
    uint64_t flushes;
};

/* Object 0's or object 1's tree as memory holds it: each page's pointer
 * and each node's, a level each, page q's at ptr[0][q] and node i of level
 * l at ptr[l][i], which holds children i * fan to i * fan + fan - 1 of the
 * level below (OSTORE_OWN_FAN1 at level 1, OSTORE_OWN_FAN above). */
struct ostore_own {
    struct ostore_ptr ptr[OSTORE_LEVELS][OSTORE_TABLE_PAGES];
    uint8_t           dirty[OSTORE_TABLE_PAGES]; /* a page changed since a flush last took it */
};

/* The store. Every field is the core's; the embedder allocates it, zeros
 * the first time, and reads nothing but through the functions below. Its
 * tables are sized for the largest device and the most records, and an
 * open or a format touches them as far as the device and the records
 * reach. */
struct ostore {
    void*    dev;
    uint64_t pages;       /* P */
    uint64_t extents;     /* P / 512 */
    uint64_t identity[2]; /* drawn by the embedder at format */
    uint64_t area_first;  /* pages given out by the bit: [area_first, area_end) */
    uint64_t area_end;
    uint64_t end_area;     /* the free-space area's second copy */
    uint32_t bitmap_pages; /* B */
    uint32_t items;        /* B and the hash pages above */
    uint32_t free_levels;
    uint32_t level_first[OSTORE_FREE_LEVELS];
    uint32_t level_count[OSTORE_FREE_LEVELS];
    uint32_t letter;     /* the current superblock: 0 A, 1 B */
    uint64_t generation; /* the newest transaction's or flush's */
    uint64_t flushed;    /* on the drive: the last flush ended */
    uint64_t flush_gen;  /* the last flush begun */
    uint32_t changed;    /* anything for the next flush */
    uint8_t  zero_hash[OSTORE_LEVELS + 1][OSTORE_HASH_SIZE]; /* a page; a block; ... */

    /* Free space: the counts, and by the bitmap's page what a flush has to
     * look at. */
    uint64_t free_pages; /* live zeros */
    uint64_t next_pages; /* bits set in next, and in prior */
    uint64_t prior_pages;
    uint64_t reserve;    /* what a cell's operation leaves free (layout) */
    uint64_t owed;       /* the pages the next flush takes at the most (own_mark) */
    uint64_t run_cursor; /* extents: where a run, and a second copy, are looked for */
    uint64_t copy_cursor;
    uint8_t  bitmap_dirty[OSTORE_BITMAP_MAX];
    uint8_t  released[OSTORE_BITMAP_MAX]; /* REL_*: bits set in next, in prior */
    uint8_t  item_home[OSTORE_ITEMS_MAX]; /* the home holding each item's current version */
    uint8_t  item_hash[OSTORE_ITEMS_MAX][OSTORE_HASH_SIZE];

    /* Objects 0 and 1: object 0's top, the superblock's, and its size in
     * pages; object 1's are in record 1. */
    struct ostore_ptr table_top;
    uint64_t          table_size;

    /* The dying list: its first, the superblock's; how many records are on
     * it; and where the walk stopped, the record it looks after next, 0
     * for the list's first. */
    uint64_t dying;
    uint64_t dying_count;
    uint64_t step_after;
    uint64_t reads; /* nodes read from the device, a copy each: a step's bound */

    /* A transaction. */
    uint32_t            tx_open;
    uint32_t            tx_obj; /* a block of the object being written changed */
    uint32_t            tx_nranges;
    uint32_t            tx_pair; /* the next pair of tx_range a node takes */
    uint64_t            tx_owed; /* what owed may be at its end: the begin's, and its records */
    uint64_t            tx_gen;
    uint64_t            tx_blocks; /* the begin's */
    uint64_t            tx_written;
    uint64_t            tx_data_left; /* how many changed blocks may still write nonzero content */
    uint32_t            tx_records_left; /* the record changes admitted for the flush */
    uint64_t            tx_rec;          /* the object being written, 0 for none yet */
    uint64_t            tx_block;
    struct ostore_ptr   tx_top;                  /* its new top so far */
    struct ostore_ptr   tx_last;                 /* the level-1 pointer the last write stored */
    struct ostore_path  path[OSTORE_LEVELS + 1]; /* levels 2 to 4 */
    struct ostore_range tx_range[OSTORE_TX_BLOCKS_MAX * 8];

    /* The flush. */
    uint32_t flush_state;
    uint32_t version;    /* smallest format needed by the opened image and new records */
    uint32_t fence;      /* replace every older superblock pair on the next sync */
    uint32_t fl_upgrade; /* this flush replaces every older-format superblock */
    uint32_t fl_letter;
    uint64_t fl_gen;
    uint32_t fl_writes;
    uint32_t fl_data_used;
    uint8_t  fl_item_written[OSTORE_ITEMS_MAX];
    uint8_t  fl_item_hash[OSTORE_ITEMS_MAX][OSTORE_HASH_SIZE];
    uint64_t fl_super[OSTORE_PAGE_SIZE / 8];
    /* The nodes above level 1 of object 0 or 1 that a flush writes again,
     * a child of each having changed: [l][i], levels 2 and 3. */
    uint8_t own_touch[OSTORE_LEVELS][OSTORE_OWN_L1(OSTORE_TABLE_PAGES)];
    /* The nodes of object 0 and of object 1 counted in owed, a page under
     * each marked changed since the last flush began: [w][l][i], levels 1
     * to 3. */
    uint8_t own_due[2][OSTORE_LEVELS][OSTORE_OWN_L1(OSTORE_TABLE_PAGES)];

    /* Scratch, a buffer each for what uses it. */
    uint8_t  run[OSTORE_BLOCK_PAGES][OSTORE_PAGE_SIZE]; /* a run, a block at most with its node */
    uint8_t  pre[OSTORE_PREFETCH][OSTORE_PAGE_SIZE];    /* a node and the pages after it */
    uint8_t  nbuf[2][OSTORE_NODE_PAGES * OSTORE_PAGE_SIZE]; /* a node's copies */
    uint8_t  nenc[OSTORE_NODE_PAGES * OSTORE_PAGE_SIZE];    /* a node encoded */
    uint8_t  hbuf[OSTORE_PAGE_SIZE];                        /* a page checked */
    uint8_t  page_hash[OSTORE_BLOCK_PAGES][OSTORE_HASH_SIZE];
    uint8_t  hashes[OSTORE_BLOCK_PAGES][OSTORE_HASH_SIZE]; /* a node's, to hash */
    uint8_t  page_state[OSTORE_BLOCK_PAGES];
    uint64_t page_new[OSTORE_BLOCK_PAGES];
    struct ostore_sort   sort[OSTORE_BLOCK_PAGES];
    struct ostore_node   walk[OSTORE_LEVELS + 1];      /* reads and ostore_block_next */
    struct ostore_node   rel[OSTORE_LEVELS + 1];       /* a relative's path */
    struct ostore_node   ver[OSTORE_LEVELS + 1];       /* ostore_verify's */
    struct ostore_node   l1;                           /* a node being made */
    struct ostore_node   alt;                          /* a node's second copy, verify's */
    uint64_t             rel_page[OSTORE_BLOCK_PAGES]; /* a relative's places of a block's pages */
    uint64_t             cand[OSTORE_BLOCK_PAGES];     /* the old places a write may release */
    struct ostore_range  seg[OSTORE_BLOCK_PAGES + 1]; /* a block's runs: used is the node's pages */
    uint32_t             run_at[OSTORE_BLOCK_PAGES];  /* the fold's runs of kept pages */
    uint32_t             run_len[OSTORE_BLOCK_PAGES];
    uint8_t              mark[OSTORE_RECORDS_MAX]; /* the records a check of the table has seen */
    struct ostore_reach* reach;                    /* ostore_verify's, the caller's */
    uint64_t             problems;

    /* The counts, for a person. */
    uint64_t st_commits;
    uint64_t st_whole;
    uint64_t st_nodes;
    uint64_t st_node_pages;
    uint64_t st_pages;
    uint64_t st_folds;
    uint64_t st_flushes;

    /* The tables, from live on: an open and a format zero what is before
     * them whole, and of them what the device's bitmap pages and the
     * records reach. In
     * use (1) by the bit; released, free at the end of the next flush to
     * begin; released before the flush in flight began, free at its end;
     * live zeros an extent. */
    uint64_t live[OSTORE_DEVICE_MAX / 64];
    uint64_t next[OSTORE_DEVICE_MAX / 64];
    uint64_t prior[OSTORE_DEVICE_MAX / 64];
    uint16_t efree[OSTORE_EXTENT_MAX];
    /* Objects 0 and 1, whole: a page past their size holds nothing, and is
     * zeroed when they grow into it. */
    union {
        struct ostore_record rec[OSTORE_RECORDS_MAX];
        struct ostore_head   head;
        uint8_t              page[OSTORE_TABLE_PAGES][OSTORE_PAGE_SIZE];
    } table;
    union {
        struct ostore_bucket bucket[OSTORE_BUCKETS_MAX];
        uint8_t              page[OSTORE_BUCKETS_MAX][OSTORE_PAGE_SIZE];
    } index;
    struct ostore_own own[2];
    /* What a flush writes, copied at its begin for the thread that writes
     * it: the changed pages of objects 0 and 1 and their nodes, and the
     * changed items of the free-space area. */
    struct ostore_write fl_write[OSTORE_FLUSH_PAGES_MAX + 2 * OSTORE_ITEMS_MAX];
    uint8_t             fl_data[OSTORE_FLUSH_PAGES_MAX / 2][OSTORE_PAGE_SIZE];
    uint64_t            fl_item[OSTORE_ITEMS_MAX][OSTORE_PAGE_SIZE / 8];
};

/* An all-zero device of pages pages, a whole number of extents within the
 * limits above, formatted with this identity (nonzero, drawn by the
 * embedder) and flushed: both superblocks at generation 1. 0 or
 * OSTORE_E_INVALID. */
int64_t ostore_format(struct ostore* s, void* dev, uint64_t pages, const uint64_t identity[2]);
/* The store on dev, a device of pages pages: the newest superblock copy
 * that verifies, its free space and objects 0 and 1, each read from its
 * second copy where the first fails, reported. 0, OSTORE_E_EMPTY when the
 * four superblock pages are zero, or OSTORE_E_CORRUPT. Writes nothing. */
int64_t ostore_open(struct ostore* s, void* dev, uint64_t pages);

/* The object with this id: its record, or OSTORE_E_NOTFOUND, which one
 * being deleted is too. */
int64_t ostore_find(const struct ostore* s, const uint64_t id[2]);
/* A record in use, or NULL: one being deleted too, until it is free. */
const struct ostore_record* ostore_record(const struct ostore* s, uint64_t rec);
/* A new object of pages pages of zeros, owned by the object of record
 * owner, or by none when that is 0: its record, or OSTORE_E_EXISTS,
 * OSTORE_E_FULL (every record in use, the id's bucket full, or fewer
 * pages free than the reserve, what the next flush is owed already and
 * OSTORE_OWED_CREATE for this record, OSTORE_OWED_OWNED under an owner) or
 * OSTORE_E_INVALID (an owner that is no record in use, or being deleted).
 * flags: optional NEW and CELL, and at most one of SYNCED and PRIVATE. With NEW the object
 * exists from its birth (ostore_born) and is deleted when nothing holds
 * it before. Its record is written at the flush, a free one before a
 * fresh one. */
int64_t ostore_create(
    struct ostore* s, const uint64_t id[2], uint64_t pages, uint64_t flags, uint64_t owner);
/* A new object is new no longer: it stays when nothing holds it. 0,
 * OSTORE_E_INVALID for a record that is not new, or OSTORE_E_FULL when
 * the free pages do not cover OSTORE_FLOOR, what the next flush is owed
 * and OSTORE_OWED(1). */
int64_t ostore_born(struct ostore* s, uint64_t rec);
/* An object deleted: found by no id from now, so that its id can be made
 * again; off its owner's list; on the dying list. It is whole while the
 * embedder holds it (ostore_host_held), read and written as before, and
 * what it owns is as it was until then. After that ostore_step marks what
 * it owns as this marks it, lets go of its tree and frees its record. 0,
 * OSTORE_E_INVALID for no record in use or one being deleted, or
 * OSTORE_E_FULL when the free pages do not cover OSTORE_FLOOR, what the
 * next flush is owed and OSTORE_OWED_DELETE. */
int64_t ostore_delete(struct ostore* s, uint64_t rec);
/* One bounded piece of the walk: up to OSTORE_STEP_RECORDS records of the
 * dying list looked at, from where the last step stopped, and one thing
 * done to the first that allows it. A record born since is taken off the
 * list. One that is new or being deleted and held is left. A new one not
 * held is marked as ostore_delete marks it. One being deleted has the
 * first record it owns marked so, held or not; else its tree let go of
 * from its progress on, in block order, each page and node unless a
 * relative has it at its position, a bounded part a step (lib/ostore.h,
 * OSTORE_STEP_READS); else its record freed. What is let go of is free at
 * the end of the next flush to begin, which makes the progress durable
 * with it. 1 when it did something. 0 when it could do nothing to any
 * record it looked at: each is held, or the list is empty. OSTORE_E_FULL
 * when it came to a record it would do something to and the free pages do
 * not cover OSTORE_FLOOR, what the next flush is owed and
 * OSTORE_OWED_STEP: a flush's end cures that, and the step stands at the
 * record still. A 0 does not say that nothing is left, since a step looks
 * at a part of the list: the walk has run out when as many steps in a row
 * as look through the whole list, ostore_stats' dying at
 * OSTORE_STEP_RECORDS a step and one more, returned 0. */
int ostore_step(struct ostore* s);
/* Whether ostore_create of n objects under ids, two words an id, none of
 * them the store's, owned of them under an owner, has room for each in
 * turn: the free pages a create asks for, what each may owe the flush,
 * OSTORE_OWED_CREATE or under an owner OSTORE_OWED_OWNED, the table, and
 * each id's bucket of the index with the others that fall in it. A
 * birth's room after such a create is there: the create leaves the
 * reserve free, which is more than the floor by more than OSTORE_OWED(1).
 * A split moves a
 * bucket's ids out of it and none in, so a yes holds through the creates'
 * splits, and through a flush's begin and end, while no other operation
 * comes between; a no may be one a create would have taken. Of no
 * objects, yes, whatever is free. */
int ostore_room(const struct ostore* s, const uint64_t* ids, uint32_t n, uint32_t owned);
/* pages more pages of zeros at the object's end: its new size, or
 * OSTORE_E_FULL (past OSTORE_SIZE_MAX, or fewer pages free than the
 * reserve, what the next flush is owed already, OSTORE_OWED(1) for this
 * record and the nodes a taller tree needs, which are written now). */
int64_t ostore_grow(struct ostore* s, uint64_t rec, uint64_t pages);
/* A clone of an object under a new id: the same pages, sharing every node,
 * a relative of it, with no owner and not new. Its record, or
 * OSTORE_E_FULL (the family has OSTORE_FAMILY_MAX, or what refuses a
 * create), OSTORE_E_EXISTS. A relative being deleted is one of the family,
 * held or not, until the walk frees its record, which is two steps after
 * its delete at the least: so at the limit a clone is refused until then,
 * and the caller waits for the walk or answers full (docs/store_plan.md
 * 13 leaves which to 3c). */
int64_t ostore_clone(struct ostore* s, uint64_t rec, const uint64_t id[2], int temporary);

/* Block block of an object into dst (OSTORE_BLOCK_PAGES pages) and its
 * level-1 node into node, every page checked against its hash. 0, or
 * OSTORE_E_IO, reported, when a page fails or both copies of a node on its
 * path do. */
int64_t ostore_block_read(
    struct ostore* s, uint64_t rec, uint64_t block, uint8_t* dst, struct ostore_block* node);
/* The first block at or after from that holds a page that is not zero,
 * or OSTORE_E_NOTFOUND. */
int64_t ostore_block_next(struct ostore* s, uint64_t rec, uint64_t from);
/* The pages of block block that are not zeros, a bit each (bit i % 64 of
 * word i / 64), by its level-1 node alone, its pages unread: every page of
 * a block written whole. 0, or OSTORE_E_IO when a node on its path or its
 * own is lost, reported. */
int64_t ostore_block_pages(
    struct ostore* s, uint64_t rec, uint64_t block, uint64_t pages[OSTORE_BLOCK_PAGES / 64]);

/* The worst case for up to blocks writes, or a tighter bound made from
 * zero by counting the writes in transaction order. A zero result needs
 * no data or level-1 node. Shared ancestors and records count once. */
struct ostore_tx_size ostore_tx_full(uint32_t blocks);
void                  ostore_tx_count(
    const struct ostore* s, struct ostore_tx_size* size, uint64_t rec, uint64_t block, int data);
/* Reserve the transaction's nodes before any write. OSTORE_E_FULL if the
 * ranges, data pages, disk reserve or flush debt cannot all be covered. */
int64_t ostore_tx_begin(struct ostore* s, struct ostore_tx_size size);
/* Block block of an object from src, against node, its level-1 node as
 * read: the pages that changed are written, as one run with the node's
 * first copy at its start, or the block whole; the replaced places that
 * no relative holds at the same position are released; node refilled.
 * With src, changed and node all NULL, discard the complete leaf, including
 * a known hash with no local pages. Its ancestor nodes must be readable.
 * changed, when not NULL, has a bit for each page that may differ from
 * the node's (bit i % 64 of word i / 64): a page without it is the node's
 * page, its hash taken from node, and where the node has zeros src is not
 * read there; only a page with it is hashed. An object's blocks come in
 * increasing order, an object's writes together. 0, or OSTORE_E_INVALID (a
 * page past the size not zero). */
int64_t ostore_tx_write(
    struct ostore*       s,
    uint64_t             rec,
    uint64_t             block,
    const uint8_t*       src,
    const uint64_t*      changed,
    struct ostore_block* node);
/* The level-1 pointer the last ostore_tx_write stored: its node's two
 * places, or its whole extent; zero when it stored nothing, a block
 * unchanged or of zeros. For a person's line. */
void ostore_tx_last(const struct ostore* s, struct ostore_ptr* out);
/* The nodes above the blocks written, twice, and the records: the
 * transaction's generation, a new one when a block was written, changed
 * or not, so that a commit of what was dirty is followed by a flush as
 * every commit is (cell/sys.h, SYS_OP_COMMIT). Durable at the end of the
 * next flush to begin. */
int64_t ostore_tx_end(struct ostore* s);

/* A flush makes everything before its begin durable, in three steps, one
 * flush at a time: begin, under the embedder's lock, takes what it writes
 * and returns its generation, or 0 when nothing changed; write, holding no
 * lock, writes objects 0 and 1 and the free space, syncs, writes the
 * superblock at both its places, syncs; end, under the lock, frees what was
 * released before the begin. The store goes on between begin and end. */
uint64_t ostore_flush_begin(struct ostore* s);
void     ostore_flush_write(struct ostore* s);
uint64_t ostore_flush_end(struct ostore* s);

/* The store's generations, size and counts. */
void ostore_stats(const struct ostore* s, struct ostore_stats* out);

/* Every page the store reaches read and checked, and every rule of the
 * format: the bitmap is exactly what is reached, an object being deleted
 * reaching what lies at or after its progress; nothing is reached twice
 * but by relatives at one position, both copies of every node read and
 * equal, and every copy of a record page and a home equal to its twin.
 * With pages 0 the objects' data pages are reached and not read: the
 * store's own records checked without the time of reading everything.
 * reach is the caller's, an entry a page, filled with what each is. The
 * problems found, each reported. Only on a store as the drive holds it:
 * open, or flushed with nothing since. */
uint64_t ostore_verify(struct ostore* s, struct ostore_reach* reach, int pages);

#endif /* LIB_OSTORE_H */
