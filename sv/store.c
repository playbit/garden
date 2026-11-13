/* sv/store.c: the store on a block device: the superblocks, the table, the
 * spaces and blocks in it, transactions and the flush. docs/store.md is the
 * format (version 2), docs/m2.md 2 and 3 and docs/revisions.md the reasons. */
#include "sv/store.h"

#include <stdbool.h>

#include "cell/sys.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sha256.h"
#include "sv/sv.h"

/* The table, a transaction and a flush's begin and end change under sv's
 * lock only (docs/m3.md 1). Not store_flush_write: that is the point. */
static void locked(void) {
    if (!sv_locked()) {
        sv_die("bug: the store changed without the lock");
    }
}

/* ---- The format, docs/revisions.md 2 ---------------------------------- */

#define SB_MAGIC   0x524F54534E445247ull /* "GRDNSTOR" */
#define SB_SIZE    4096
#define HEAD_MAGIC 0x454741504E445247ull /* "GRDNPAGE": a delta extent's first slot */

/* The block entry's flags (docs/revisions.md 2). */
#define ENTRY_DELTA        1 /* the current revision is a delta */
#define ENTRY_PARENT_DELTA 2 /* the parent is */

struct space_entry { /* 64 bytes */
    uint64_t id[2];
    uint64_t flags;
    uint64_t blocks;
    uint64_t generation;
    uint64_t zero[3];
};

struct block_entry { /* 128 bytes */
    uint32_t space;
    uint32_t index;
    uint64_t generation;
    uint64_t parent_generation;
    uint32_t extent; /* the current revision's: its manifest's for a delta, its pages' whole */
    uint32_t parent_extent;
    uint8_t  hash[SHA256_SIZE]; /* of the current revision's manifest: its 512 page hashes */
    uint8_t  parent_hash[SHA256_SIZE];
    uint16_t flags; /* ENTRY_* */
    uint16_t zero;
    uint16_t extents[STORE_SPREAD_MAX]; /* the current revision's, extent first, 0 after the last */
    uint16_t parent_extents[STORE_SPREAD_MAX]; /* the parent's, likewise */
    uint32_t zero2;
};

struct manifest_head { /* slot 0 of a delta extent (docs/revisions.md 2) */
    uint64_t magic;    /* HEAD_MAGIC */
    uint64_t version;  /* STORE_VERSION */
    uint32_t space;
    uint32_t index;
    uint64_t generation;
    uint32_t count; /* pages in this extent, from slot STORE_MANIFEST_SLOTS on */
    uint32_t zero;
    uint32_t loc[STORE_PAGES]; /* page i's extent << 16 | slot; 0 for the zero page */
};

struct table { /* one slot, hashed whole */
    struct space_entry spaces[STORE_SPACES_MAX];
    struct block_entry blocks[STORE_BLOCKS_MAX];
};

struct superblock { /* 4096 bytes */
    uint64_t magic;
    uint64_t version;
    uint64_t generation;
    uint64_t table_slot;
    uint64_t spaces;
    uint64_t blocks;
    uint8_t  table_hash[SHA256_SIZE];
    uint8_t  hash[SHA256_SIZE]; /* of the whole superblock with this field zero */
    uint64_t identity[2];       /* this store among stores: random, drawn at format */
    uint8_t  zero[SB_SIZE - 128];
};

_Static_assert(sizeof(struct space_entry) == 64, "a space entry is 64 bytes");
_Static_assert(sizeof(struct block_entry) == 128, "a block entry is 128 bytes");
_Static_assert(sizeof(struct table) == 540672, "a table slot is 540,672 bytes");
_Static_assert(sizeof(struct superblock) == SB_SIZE, "a superblock is 4 KiB");
_Static_assert(offsetof(struct block_entry, flags) == 96, "the entry's flags are at 96");
_Static_assert(offsetof(struct block_entry, extents) == 100, "the entry's extents are at 100");
_Static_assert(offsetof(struct manifest_head, loc) == 40, "a head's locations are at 40");
_Static_assert(sizeof(struct manifest_head) <= SYS_PAGE_SIZE, "a head is one slot");
_Static_assert(
    sizeof(((struct store_manifest*)0)->hash) == 4 * SYS_PAGE_SIZE, "the hashes are four slots");
_Static_assert(STORE_PAGES* SYS_PAGE_SIZE == SYS_BLOCK_SIZE, "a block is STORE_PAGES pages");
_Static_assert(STORE_EXTENTS_MAX <= 0xffff, "an extent fits the lists' and the locations' 16 bits");
_Static_assert(STORE_PAGES <= 0xffff, "a slot fits a location's 16 bits");
_Static_assert(
    2 * STORE_SPREAD_MAX * STORE_BLOCKS_MAX <= 0xffff,
    "every list of every entry referencing one extent fits extent_refs");
_Static_assert(offsetof(struct superblock, hash) == 80, "the superblock's hash is at 80");
_Static_assert(offsetof(struct superblock, identity) == 112, "the superblock's identity is at 112");
_Static_assert(0x100000 + sizeof(struct table) <= SYS_BLOCK_SIZE, "the metadata fits extent 0");
_Static_assert(
    STORE_EXTENTS_MAX >= 2 * STORE_BLOCKS_MAX, "a current and a parent revision for every entry");

static uint64_t sb_offset(uint32_t copy) {
    return (uint64_t)copy * SB_SIZE;
}

static uint64_t table_offset(uint32_t slot) {
    return slot == 0 ? 0x40000 : 0x100000;
}

static uint64_t extent_offset(uint32_t extent) {
    return (uint64_t)extent * SYS_BLOCK_SIZE;
}

/* ---- State ------------------------------------------------------------ */

static int64_t           fd = -1;
static struct table      table;   /* the truth while sv runs */
static struct superblock sb;      /* the newest copy on disk */
static uint32_t          sb_copy; /* 0 = A, 1 = B: the copy sb is */
static uint32_t          space_count;
static uint32_t          block_count;
static uint64_t          generation;  /* transactions so far; sb.generation is what is flushed */
static uint64_t          identity[2]; /* the store's, from its superblock or drawn at format */
static uint16_t          extent_refs[STORE_EXTENTS_MAX + 1]; /* entries naming each extent */
/* An extent nothing references any more, and the flush that makes its
 * release durable (docs/store.md, "Writing"): free at that flush's end and
 * not before, since until then a superblock on disk names a table that
 * names it. The distinction is TigerBeetle's (src/vsr/free_set.zig,
 * blocks_released against blocks_released_prior_checkpoint_durability). */
#define PENDING_NEXT  1 /* released since the last flush began: the next flush's */
#define PENDING_FLUSH 2 /* released before the flush in flight began: free at its end */
static uint8_t extent_pending[STORE_EXTENTS_MAX + 1]; /* 0, or PENDING_* */
/* A flush (docs/store.md, "Writing"; docs/m3.md 3) is three steps, so that
 * the drive is waited for outside sv's lock: store_flush_begin takes what
 * the flush writes, under the lock; store_flush_write writes it, holding
 * nothing; store_flush_end makes it the state on disk, under the lock. One
 * at a time. Between a begin and its end the table and the transactions
 * go on, into the next flush. */
#define FLUSH_IDLE    0
#define FLUSH_WRITING 1               /* begun: flush_table and flush_sb are the writing thread's */
#define FLUSH_WRITTEN 2               /* on the drive; the end is to come */
static volatile uint32_t flush_state; /* a futex: store_flush sleeps on it while WRITING */
static struct table      flush_table; /* the table as the flush took it */
static struct superblock flush_sb;    /* the superblock the flush writes */
static uint32_t          flush_copy;  /* the copy it writes it to */
static uint64_t    flush_generation;  /* the newest a flush took: sb.generation once it ended */
static uint32_t    extent_next = 1;   /* where extent_alloc looks first */
static int         table_changed;     /* something for the flush to write */
static int         tx_open;           /* a transaction is being built */
static uint64_t    tx_generation;     /* its number: generation + 1 */
static uint32_t    tx_blocks;
static uint32_t    tx_first_extent;
static uint64_t    tx_start_ns;             /* the first write's time, for the line */
static uint32_t    tx_shadowed;             /* its blocks a shadow told apart */
static uint32_t    tx_unloaded;             /* its blocks the caller never loaded */
static uint8_t     zero_hash[SHA256_SIZE];  /* of a page of zeros, at open */
static uint8_t     scratch[SYS_BLOCK_SIZE]; /* a run of a delta's slots, read once */
static const char* device = "";             /* the path store_open was given */
static struct store_manifest tx_manifest;   /* for a write whose caller has none */
static uint32_t              tx_pages;      /* pages written in the transaction being built */
static uint64_t              st_commits;    /* the run's counts, for store_report */
static uint64_t              st_whole;
static uint64_t              st_deltas;
static uint64_t              st_pages;
static uint64_t              st_folds;
static uint64_t              st_shadowed; /* blocks whose pages a shadow told apart */
/* A delta in the making (docs/revisions.md 3): each page's hash at this
 * commit, what became of it, and the extent's image. */
#define PAGE_SAME 0 /* the parent's hash and place stay */
#define PAGE_OWN  1 /* changed: into the new extent */
#define PAGE_ZERO 2 /* changed to zeros: the zero page, stored nowhere */
static uint8_t new_hash[STORE_PAGES][SHA256_SIZE];
static uint8_t page_state[STORE_PAGES];
static union { /* a delta extent's image: slot 0 as the head's struct, the rest as bytes */
    struct manifest_head head;
    uint8_t              bytes[SYS_BLOCK_SIZE];
} delta_buf;
/* Zeros, never written: a whole revision's zero pages. Not const, so that
 * it is in .bss and not 2 MiB of sv's image. */
static uint8_t zero_block[SYS_BLOCK_SIZE];

static void require_store(void) {
    if (fd < 0) {
        sv_die("store: no store is open");
    }
}

/* ---- The device ------------------------------------------------------- */

/* Both loops are bounded by a count a working device never approaches: a
 * block device moves whole sectors per call. Beyond it, or on any error,
 * sv stops: a store it cannot read or write is not one it can keep. */
static void read_at(uint64_t offset, void* buf, uint64_t len) {
    uint8_t* p = buf;
    for (uint32_t i = 0; i < 1024 && len > 0; i++) {
        int64_t n = linux_pread64(fd, p, len, offset);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n <= 0) {
            sv_die("store: read failed");
        }
        p += n;
        offset += (uint64_t)n;
        len -= (uint64_t)n;
    }
    if (len != 0) {
        sv_die("store: read did not finish");
    }
}

static void write_at(uint64_t offset, const void* buf, uint64_t len) {
    const uint8_t* p = buf;
    for (uint32_t i = 0; i < 1024 && len > 0; i++) {
        int64_t n = linux_pwrite64(fd, p, len, offset);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n <= 0) {
            sv_die("store: write failed");
        }
        p += n;
        offset += (uint64_t)n;
        len -= (uint64_t)n;
    }
    if (len != 0) {
        sv_die("store: write did not finish");
    }
}

static void sync_device(void) {
    for (uint32_t i = 0; i < 1024; i++) { /* a tick may land in it */
        int64_t r = linux_fsync(fd);
        if (r != -LINUX_EINTR) {
            if (r < 0) {
                sv_die("store: fsync failed");
            }
            return;
        }
    }
    sv_die("store: fsync did not finish");
}

static int is_zero(const void* p, uint64_t n) {
    const uint8_t* b = p;
    for (uint64_t i = 0; i < n; i++) {
        if (b[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* ---- The superblocks and the flush ------------------------------------ */

/* docs/store.md, "Reading" 1: magic, version, every range, and the hash. */
static int sb_verifies(const struct superblock* s) {
    if (s->magic != SB_MAGIC || s->version != STORE_VERSION || s->generation == 0
        || s->table_slot > 1 || s->spaces > STORE_SPACES_MAX || s->blocks > STORE_BLOCKS_MAX
        || (s->identity[0] == 0 && s->identity[1] == 0) || !is_zero(s->zero, sizeof s->zero))
    {
        return 0; /* version 2 always has an identity: format() draws it */
    }
    struct superblock copy;
    memcpy(&copy, s, sizeof copy);
    memset(copy.hash, 0, sizeof copy.hash);
    uint8_t h[SHA256_SIZE];
    sha256(&copy, sizeof copy, h);
    return memcmp(h, s->hash, SHA256_SIZE) == 0;
}

/* docs/store.md, "Writing", the part under the lock: what the flush writes
 * is taken, the table whole and the superblock but for its two hashes, and
 * the extents released so far are this flush's to free. The generation it
 * takes, or 0 when nothing changed since the last flush and there is
 * nothing to write. */
uint64_t store_flush_begin(void) {
    locked();
    if (fd < 0 || !table_changed) {
        return 0;
    }
    if (tx_open) {
        sv_die("store: flush inside a transaction");
    }
    if (flush_state != FLUSH_IDLE) {
        sv_die("store: a flush begun while another is not ended");
    }
    if (generation == flush_generation) { /* table changes alone: a generation of their own */
        generation++;
    }
    flush_generation = generation;
    memcpy(&flush_table, &table, sizeof flush_table);
    memset(&flush_sb, 0, sizeof flush_sb);
    flush_sb.magic = SB_MAGIC;
    flush_sb.version = STORE_VERSION;
    flush_sb.generation = generation;
    flush_sb.table_slot = sb.table_slot ^ 1;
    flush_sb.spaces = space_count;
    flush_sb.blocks = block_count;
    flush_sb.identity[0] = identity[0];
    flush_sb.identity[1] = identity[1];
    flush_copy = sb_copy ^ 1;
    for (uint32_t e = 1; e <= STORE_EXTENTS_MAX; e++) {
        if (extent_pending[e] == PENDING_NEXT) {
            extent_pending[e] = PENDING_FLUSH;
        }
    }
    table_changed = 0;
    flush_state = FLUSH_WRITING;
    return generation;
}

/* The part that waits for the drive, with no lock: the table to the slot
 * the superblock on disk does not name, fsync, the superblock, its own
 * hash last over the record with the hash field still zero, to the copy
 * that is not current, fsync. It touches flush_table, flush_sb and the
 * device, and nothing else does between a begin and its end; the
 * revisions the table names were written before the begin, so the first
 * fsync has them on the drive too. */
void store_flush_write(void) {
    if (flush_state != FLUSH_WRITING) {
        sv_die("store: a flush written that was not begun");
    }
    sha256(&flush_table, sizeof flush_table, flush_sb.table_hash);
    sha256(&flush_sb, sizeof flush_sb, flush_sb.hash);
    write_at(table_offset((uint32_t)flush_sb.table_slot), &flush_table, sizeof flush_table);
    sync_device();
    write_at(sb_offset(flush_copy), &flush_sb, sizeof flush_sb);
    sync_device();
    __atomic_store_n(&flush_state, FLUSH_WRITTEN, __ATOMIC_RELEASE);
    if (linux_futex_wake(&flush_state, 1) < 0) { /* store_flush, at most one: it holds the lock */
        sv_die("futex wake failed");
    }
}

/* The end, under the lock: sb is what is on disk, every transaction up to
 * its generation is durable, and the extents released before the begin
 * are free. Those released since stay pending: the table this flush wrote
 * names them. The generation on the drive. */
uint64_t store_flush_end(void) {
    locked();
    if (flush_state != FLUSH_WRITTEN) {
        sv_die("store: a flush ended that was not written");
    }
    memcpy(&sb, &flush_sb, sizeof sb);
    sb_copy = flush_copy;
    for (uint32_t e = 1; e <= STORE_EXTENTS_MAX; e++) {
        if (extent_pending[e] == PENDING_FLUSH) {
            extent_pending[e] = 0;
        }
    }
    flush_state = FLUSH_IDLE;
    return sb.generation;
}

/* Everything so far on the drive before this returns, in one hold of the
 * lock: for the ways out and for a caller that cannot let go of it. A
 * flush another thread is writing is waited for with the lock held, which
 * that thread does not need to write, and ended here: that thread finds
 * it ended when the lock is its own (store_flushed). Then what changed
 * since, the three steps in a row. */
uint64_t store_flush(void) {
    locked();
    /* Bound: each turn is one sleep that store_flush_write's wake ends. */
    while (flush_state == FLUSH_WRITING) {
        (void)linux_futex_wait(&flush_state, FLUSH_WRITING); /* 0, -EAGAIN or -EINTR: look */
    }
    if (flush_state == FLUSH_WRITTEN) {
        (void)store_flush_end();
    }
    if (store_flush_begin() != 0) {
        store_flush_write();
        (void)store_flush_end();
    }
    return sb.generation;
}

uint64_t store_flushed(void) {
    locked();
    return sb.generation;
}

/* The generation the drive has once everything so far is on it: the one a
 * flush begun now would take, or with nothing changed the newest one a
 * flush took, on the drive already or on its way there. */
uint64_t store_flush_target(void) {
    locked();
    if (!table_changed) {
        return flush_generation;
    }
    return generation == flush_generation ? generation + 1 : generation;
}

/* An all-zero device: an empty table in slot 0, both superblock copies at
 * generation 1. Set up so that the flush lands on slot 0 and copy A; then
 * copy B gets the same, and the next flush goes to slot 1 and copy B. */
void store_random_id(uint64_t id[2]) {
    uint8_t* p = (uint8_t*)id;
    uint64_t got = 0;
    for (uint32_t i = 0; i < 16 && got < 16; i++) { /* Bound: 16 turns, a byte each at least */
        int64_t n = linux_getrandom(p + got, 16 - got);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n <= 0) {
            sv_die("getrandom failed");
        }
        got += (uint64_t)n;
    }
    if (got != 16 || (id[0] == 0 && id[1] == 0)) {
        sv_die("getrandom did not give 16 bytes");
    }
}

static void format(void) {
    memset(&table, 0, sizeof table);
    space_count = 0;
    block_count = 0;
    generation = 1;
    store_random_id(identity);
    sb.table_slot = 1;
    sb_copy = 1;
    table_changed = 1;
    (void)store_flush();
    write_at(sb_offset(1), &sb, sizeof sb);
    sync_device();
}

/* ---- Opening ---------------------------------------------------------- */

static _Noreturn void die_entry(const char* kind, uint32_t i) {
    print_str(SV_STDERR, "sv: store: ");
    print_str(SV_STDERR, kind);
    print_str(SV_STDERR, " entry ");
    print_u64(SV_STDERR, i);
    print_str(SV_STDERR, " is out of range\n");
    sv_exit(SV_EXIT_SV_ERROR);
}

static uint32_t free_extent_count(void) {
    uint32_t n = 0;
    for (uint32_t e = 1; e <= STORE_EXTENTS_MAX; e++) {
        if (extent_refs[e] == 0 && !extent_pending[e]) {
            n++;
        }
    }
    return n;
}

/* A revision's extent list (docs/revisions.md 2): its first extent first,
 * every one in range, none twice, none after a zero; empty when there is
 * no revision; one extent, the first, when delta is 0. */
static int list_ok(const uint16_t* list, uint32_t first, int delta) {
    if (list[0] != first || (!delta && list[1] != 0)) {
        return 0;
    }
    uint32_t n = 0;
    for (uint32_t k = 0; k < STORE_SPREAD_MAX; k++) {
        if (list[k] == 0) {
            continue;
        }
        if (list[k] > STORE_EXTENTS_MAX || n != k) {
            return 0; /* out of range, or an extent after a zero */
        }
        for (uint32_t j = 0; j < k; j++) {
            if (list[j] == list[k]) {
                return 0; /* twice */
            }
        }
        n++;
    }
    return 1;
}

static void extent_release(uint32_t e);

/* One reference more (+1) or fewer (-1) for every extent of the list. */
static void list_reference(const uint16_t* list, int delta) {
    for (uint32_t k = 0; k < STORE_SPREAD_MAX && list[k] != 0; k++) {
        if (delta > 0) {
            extent_refs[list[k]]++;
        } else {
            extent_release(list[k]);
        }
    }
}

/* docs/store.md, "Reading" 3: every entry in range, the unused ones zero,
 * and the extents in use counted, since the free set is not on disk. A
 * failure here is a store sv did not write, or a bug: either way sv stops. */
static void table_check(void) {
    for (uint32_t i = 0; i < space_count; i++) {
        const struct space_entry* s = &table.spaces[i];
        if ((s->id[0] == 0 && s->id[1] == 0) || s->blocks == 0 || (s->flags & ~1ull) != 0
            || !is_zero(s->zero, sizeof s->zero))
        {
            die_entry("space", i);
        }
    }
    memset(extent_refs, 0, sizeof extent_refs);
    for (uint32_t i = 0; i < block_count; i++) {
        const struct block_entry* b = &table.blocks[i];
        if (b->space >= space_count || b->index >= table.spaces[b->space].blocks
            || b->generation == 0 || b->extent == 0 || b->extent > STORE_EXTENTS_MAX
            || b->parent_extent > STORE_EXTENTS_MAX || (b->flags & ~3u) != 0 || b->zero != 0
            || b->zero2 != 0 || !list_ok(b->extents, b->extent, (b->flags & ENTRY_DELTA) != 0)
            || !list_ok(b->parent_extents, b->parent_extent, (b->flags & ENTRY_PARENT_DELTA) != 0)
            || (b->parent_extent == 0 && (b->flags & ENTRY_PARENT_DELTA) != 0))
        {
            die_entry("block", i);
        }
        list_reference(b->extents, 1);
        list_reference(b->parent_extents, 1);
    }
    if (!is_zero(
            &table.spaces[space_count],
            (STORE_SPACES_MAX - space_count) * sizeof(struct space_entry))
        || !is_zero(
            &table.blocks[block_count],
            (STORE_BLOCKS_MAX - block_count) * sizeof(struct block_entry)))
    {
        sv_die("store: an unused table entry is not zero");
    }
}

/* The table a verified superblock names, checked against its hash. */
static int load(const struct superblock* s, uint32_t copy) {
    read_at(table_offset((uint32_t)s->table_slot), &table, sizeof table);
    uint8_t h[SHA256_SIZE];
    sha256(&table, sizeof table, h);
    if (memcmp(h, s->table_hash, SHA256_SIZE) != 0) {
        print_str(SV_STDERR, "sv: store: the table that superblock ");
        print_str(SV_STDERR, copy == 0 ? "A" : "B");
        print_str(SV_STDERR, " names fails its hash\n");
        return 0;
    }
    memcpy(&sb, s, sizeof sb);
    sb_copy = copy;
    space_count = (uint32_t)s->spaces;
    block_count = (uint32_t)s->blocks;
    generation = s->generation;
    flush_generation = s->generation;
    identity[0] = s->identity[0];
    identity[1] = s->identity[1];
    return 1;
}

/* No copy verifies: a version 1 image, which this sv does not read, says
 * so by its magic and version; anything else is refused as corrupt. */
static _Noreturn void refuse(const struct superblock copies[2]) {
    for (uint32_t c = 0; c < 2; c++) {
        if (copies[c].magic == SB_MAGIC && copies[c].version == 1) {
            print_str(SV_STDERR, "sv: store: ");
            print_str(SV_STDERR, device);
            print_str(
                SV_STDERR,
                " is a format version 1 image; this sv writes version 2 (docs/revisions.md): "
                "delete the image, which wipes the store, and the Makefile or garden boot makes a "
                "new one\n");
            sv_exit(SV_EXIT_SV_ERROR);
        }
    }
    sv_die("store: no superblock verifies, not formatting");
}

/* docs/store.md, "Reading" 1 and 2: the copies that verify, the newer one,
 * its table or the other's. */
static void open_tables(const struct superblock copies[2]) {
    int ok[2];
    for (uint32_t c = 0; c < 2; c++) {
        ok[c] = sb_verifies(&copies[c]);
        if (!ok[c]) {
            print_str(SV_STDERR, "sv: store: superblock ");
            print_str(SV_STDERR, c == 0 ? "A" : "B");
            print_str(SV_STDERR, " does not verify\n");
        }
    }
    uint32_t pick;
    if (ok[0] && ok[1]) {
        pick = copies[1].generation > copies[0].generation ? 1 : 0;
    } else if (ok[0] || ok[1]) {
        pick = ok[0] ? 0 : 1;
    } else {
        refuse(copies); /* a verified copy is read whatever the other says */
    }
    if (!load(&copies[pick], pick) && !(ok[pick ^ 1] && load(&copies[pick ^ 1], pick ^ 1))) {
        sv_die("store: no table verifies");
    }
    table_check();
}

void store_open(const char* path, uint64_t hwcap) {
    if (!sha256_supported(hwcap)) {
        sv_die("store: this CPU has no SHA-256 instructions (HWCAP_SHA2)");
    }
    sha256_selftest();
    device = path;
    fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (fd < 0) {
        print_str(SV_STDERR, "sv: store: cannot open ");
        print_str(SV_STDERR, path);
        print_str(SV_STDERR, "\n");
        sv_exit(SV_EXIT_SV_ERROR);
    }
    uint64_t size = 0;
    if (linux_ioctl(fd, LINUX_BLKGETSIZE64, &size) < 0) {
        sv_die("store: BLKGETSIZE64 failed: not a block device?");
    }
    print_str(SV_STDERR, "sv: store: ");
    print_str(SV_STDERR, path);
    print_str(SV_STDERR, ", ");
    print_u64(SV_STDERR, size);
    print_str(SV_STDERR, " bytes\n");
    if (size < (1 + STORE_EXTENTS_MAX) * SYS_BLOCK_SIZE) {
        sv_die("store: the device is smaller than the format's 8193 extents");
    }
    sha256(scratch, SYS_PAGE_SIZE, zero_hash); /* scratch is zero before any read */
    static struct superblock copies[2];
    read_at(sb_offset(0), &copies[0], sizeof copies[0]);
    read_at(sb_offset(1), &copies[1], sizeof copies[1]);
    if (is_zero(copies, sizeof copies)) {
        format();
        table_check();
        print_str(SV_STDERR, "sv: store: formatted\n");
        return;
    }
    open_tables(copies);
    print_str(SV_STDERR, "sv: store: generation ");
    print_u64(SV_STDERR, generation);
    print_str(SV_STDERR, ", ");
    print_u64(SV_STDERR, space_count);
    print_str(SV_STDERR, " spaces, ");
    print_u64(SV_STDERR, block_count);
    print_str(SV_STDERR, " blocks, ");
    print_u64(SV_STDERR, free_extent_count());
    print_str(SV_STDERR, " extents free\n");
}

void store_identity(uint64_t id[2]) {
    require_store();
    id[0] = identity[0];
    id[1] = identity[1];
}

/* ---- Spaces ----------------------------------------------------------- */

int64_t store_space_find(const uint64_t id[2]) {
    require_store();
    for (uint32_t i = 0; i < space_count; i++) {
        if (table.spaces[i].id[0] == id[0] && table.spaces[i].id[1] == id[1]) {
            return (int64_t)i;
        }
    }
    return -1;
}

int64_t store_space_create(const uint64_t id[2], uint64_t blocks, uint64_t flags) {
    locked();
    require_store();
    if ((id[0] == 0 && id[1] == 0) || blocks == 0 || blocks > SYS_SPACE_BLOCKS_MAX
        || (flags & ~(uint64_t)SYS_SPACE_SYNCED) != 0)
    {
        sv_die("store: space_create arguments not checked by the caller");
    }
    if (space_count == STORE_SPACES_MAX) {
        return SYS_E_FULL;
    }
    struct space_entry* s = &table.spaces[space_count];
    memset(s, 0, sizeof *s);
    s->id[0] = id[0];
    s->id[1] = id[1];
    s->flags = flags;
    s->blocks = blocks;
    table_changed = 1;
    return (int64_t)space_count++;
}

int64_t store_space_fork(uint32_t parent, const uint64_t id[2]) {
    locked();
    require_store();
    if (parent >= space_count || (id[0] == 0 && id[1] == 0)) {
        sv_die("store: space_fork arguments not checked by the caller");
    }
    uint32_t n = 0;
    for (uint32_t i = 0; i < block_count; i++) {
        n += table.blocks[i].space == parent;
    }
    if (space_count == STORE_SPACES_MAX || n > STORE_BLOCKS_MAX - block_count) {
        return SYS_E_FULL;
    }
    const struct space_entry* p = &table.spaces[parent];
    struct space_entry*       s = &table.spaces[space_count];
    memset(s, 0, sizeof *s);
    s->id[0] = id[0];
    s->id[1] = id[1];
    s->flags = p->flags;
    s->blocks = p->blocks;
    s->generation = p->generation;
    uint32_t child = space_count++;
    uint32_t end = block_count; /* the entries before the copies */
    for (uint32_t i = 0; i < end; i++) {
        const struct block_entry* b = &table.blocks[i];
        if (b->space != parent) {
            continue;
        }
        struct block_entry* f = &table.blocks[block_count++];
        memset(f, 0, sizeof *f);
        f->space = child;
        f->index = b->index;
        f->generation = b->generation;
        f->extent = b->extent;
        memcpy(f->hash, b->hash, SHA256_SIZE);
        f->flags = b->flags & ENTRY_DELTA;
        memcpy(f->extents, b->extents, sizeof f->extents);
        list_reference(f->extents, 1);
    }
    table_changed = 1;
    return (int64_t)child;
}

int64_t store_space_grow(uint32_t space, uint64_t blocks) {
    locked();
    require_store();
    if (space >= space_count || blocks == 0) {
        sv_die("store: space_grow arguments not checked by the caller");
    }
    struct space_entry* s = &table.spaces[space];
    if (blocks > SYS_SPACE_BLOCKS_MAX - s->blocks) {
        return SYS_E_FULL;
    }
    s->blocks += blocks;
    table_changed = 1;
    return (int64_t)s->blocks;
}

uint32_t store_space_count(void) {
    require_store();
    return space_count;
}

void store_space_info(
    uint32_t space, uint64_t id[2], uint64_t* blocks, uint64_t* generation_out, uint64_t* flags) {
    require_store();
    if (space >= space_count) {
        sv_die("store: space_info of no such space");
    }
    const struct space_entry* s = &table.spaces[space];
    id[0] = s->id[0];
    id[1] = s->id[1];
    *blocks = s->blocks;
    *generation_out = s->generation;
    *flags = s->flags;
}

/* ---- Blocks ----------------------------------------------------------- */

static struct block_entry* block_find(uint32_t space, uint32_t index) {
    for (uint32_t i = 0; i < block_count; i++) {
        if (table.blocks[i].space == space && table.blocks[i].index == index) {
            return &table.blocks[i];
        }
    }
    return NULL;
}

int store_block_has(uint32_t space, uint32_t index) {
    require_store();
    return block_find(space, index) != NULL;
}

static const char* fail_why; /* why the last revision_read failed, for the report */

/* A block's pages hashed into m, and the hash of those hashes into out:
 * a revision's name (docs/revisions.md decision 1). */
static void pages_hash(const uint8_t* content, struct store_manifest* m, uint8_t out[SHA256_SIZE]) {
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        sha256(content + (uint64_t)i * SYS_PAGE_SIZE, SYS_PAGE_SIZE, m->hash[i]);
    }
    sha256(m->hash, sizeof m->hash, out);
}

/* A whole revision at extent e: 2 MiB read, every page there. */
static int whole_read(
    uint32_t e, const uint8_t hash[SHA256_SIZE], uint8_t* dst, struct store_manifest* m) {
    read_at(extent_offset(e), dst, SYS_BLOCK_SIZE);
    uint8_t h[SHA256_SIZE];
    pages_hash(dst, m, h);
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        m->loc[i] = e << 16 | i;
    }
    fail_why = "fails its hash";
    return memcmp(h, hash, SHA256_SIZE) == 0;
}

/* A delta's locations against its head and the entry's list: every one a
 * slot of a listed extent, and those of the delta's own extent its pages,
 * at the slots after the manifest in page order, as many as the head
 * says (docs/revisions.md 2). */
static int locations_ok(const struct manifest_head* head, uint32_t e, const uint16_t* list) {
    uint32_t own = 0;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        uint32_t x = head->loc[i] >> 16;
        uint32_t slot = head->loc[i] & 0xffff;
        if (head->loc[i] == 0) {
            continue; /* the zero page */
        }
        uint32_t k = 0;
        while (k < STORE_SPREAD_MAX && list[k] != 0 && list[k] != x) {
            k++;
        }
        if (x == 0 || slot >= STORE_PAGES || k == STORE_SPREAD_MAX || list[k] != x) {
            fail_why = "has a location outside its extents";
            return 0;
        }
        if (x == e) {
            if (slot != STORE_MANIFEST_SLOTS + own) {
                fail_why = "has its own pages out of order";
                return 0;
            }
            own++;
        }
    }
    fail_why = "has a count that is not its pages";
    return own == head->count;
}

/* A delta's manifest from its extent's first slots, against the entry:
 * the head says which block and generation it is (not which space: a
 * fork shares it under another), the rest of its slot is zero, the hashes
 * hash to the revision's name, and the locations are as locations_ok
 * says. */
static int delta_manifest(const struct block_entry* b, int parent, struct store_manifest* m) {
    uint32_t        e = parent ? b->parent_extent : b->extent;
    const uint8_t*  hash = parent ? b->parent_hash : b->hash;
    const uint16_t* list = parent ? b->parent_extents : b->extents;
    static union { /* the head's slot, as the head's struct and as bytes */
        struct manifest_head head;
        uint8_t              bytes[SYS_PAGE_SIZE];
    } slot0;
    const struct manifest_head* head = &slot0.head;
    read_at(extent_offset(e), slot0.bytes, sizeof slot0.bytes);
    fail_why = "has no manifest head";
    if (head->magic != HEAD_MAGIC || head->version != STORE_VERSION || head->index != b->index
        || head->generation != (parent ? b->parent_generation : b->generation)
        || head->count > STORE_DELTA_PAGES || head->zero != 0
        || !is_zero(slot0.bytes + sizeof *head, sizeof slot0.bytes - sizeof *head))
    {
        return 0;
    }
    read_at(extent_offset(e) + SYS_PAGE_SIZE, m->hash, sizeof m->hash);
    uint8_t h[SHA256_SIZE];
    sha256(m->hash, sizeof m->hash, h);
    fail_why = "has a manifest that fails the entry's hash";
    if (memcmp(h, hash, SHA256_SIZE) != 0) {
        return 0;
    }
    if (!locations_ok(head, e, list)) {
        return 0; /* it said why */
    }
    memcpy(m->loc, head->loc, sizeof m->loc);
    return 1;
}

/* A delta revision's pages gathered into dst by its manifest: for each
 * extent the entry lists, the run of slots that holds its pages, read
 * once; zero pages zeroed; every page checked against its hash. */
static int delta_read(
    const struct block_entry* b, int parent, uint8_t* dst, struct store_manifest* m) {
    if (!delta_manifest(b, parent, m)) {
        return 0;
    }
    const uint16_t* list = parent ? b->parent_extents : b->extents;
    for (uint32_t k = 0; k < STORE_SPREAD_MAX && list[k] != 0; k++) { /* Bound: the spread */
        uint32_t x = list[k];
        uint32_t lo = STORE_PAGES;
        uint32_t hi = 0;
        for (uint32_t i = 0; i < STORE_PAGES; i++) {
            if (m->loc[i] != 0 && (m->loc[i] >> 16) == x) {
                uint32_t slot = m->loc[i] & 0xffff;
                lo = slot < lo ? slot : lo;
                hi = slot > hi ? slot : hi;
            }
        }
        if (lo > hi) {
            continue; /* the manifest's extent may hold no page */
        }
        read_at(
            extent_offset(x) + (uint64_t)lo * SYS_PAGE_SIZE,
            scratch,
            (uint64_t)(hi - lo + 1) * SYS_PAGE_SIZE);
        for (uint32_t i = 0; i < STORE_PAGES; i++) {
            if (m->loc[i] != 0 && (m->loc[i] >> 16) == x) {
                uint32_t slot = m->loc[i] & 0xffff;
                memcpy(
                    dst + (uint64_t)i * SYS_PAGE_SIZE,
                    scratch + (uint64_t)(slot - lo) * SYS_PAGE_SIZE,
                    SYS_PAGE_SIZE);
            }
        }
    }
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        uint8_t* page = dst + (uint64_t)i * SYS_PAGE_SIZE;
        if (m->loc[i] == 0) {
            memset(page, 0, SYS_PAGE_SIZE);
        }
        uint8_t h[SHA256_SIZE];
        sha256(page, SYS_PAGE_SIZE, h);
        if (memcmp(h, m->hash[i], SHA256_SIZE) != 0) {
            fail_why = "has a page that fails its hash";
            return 0;
        }
    }
    return 1;
}

/* The current (or parent) revision of an entry into dst and m, whichever
 * kind it is: 1 when it verifies. */
static int revision_read(
    const struct block_entry* b, int parent, uint8_t* dst, struct store_manifest* m) {
    if ((b->flags & (parent ? ENTRY_PARENT_DELTA : ENTRY_DELTA)) != 0) {
        return delta_read(b, parent, dst, m);
    }
    return whole_read(
        parent ? b->parent_extent : b->extent, parent ? b->parent_hash : b->hash, dst, m);
}

static void say_block(uint32_t space, uint32_t index) {
    print_str(SV_STDERR, "sv: store: space ");
    print_u64(SV_STDERR, space);
    print_str(SV_STDERR, " block ");
    print_u64(SV_STDERR, index);
}

int64_t store_block_read(uint32_t space, uint32_t index, uint8_t* dst, struct store_manifest* m) {
    locked();
    require_store();
    if (space >= space_count || index >= table.spaces[space].blocks) {
        sv_die("store: block_read arguments not checked by the caller");
    }
    const struct block_entry* b = block_find(space, index);
    if (b == NULL) {
        memset(dst, 0, SYS_BLOCK_SIZE);
        for (uint32_t i = 0; i < STORE_PAGES; i++) { /* every page the zero page */
            memcpy(m->hash[i], zero_hash, SHA256_SIZE);
        }
        memset(m->loc, 0, sizeof m->loc);
        return 0;
    }
    if (revision_read(b, 0, dst, m)) {
        return 0;
    }
    say_block(space, index);
    print_str(SV_STDERR, ": the revision at extent ");
    print_u64(SV_STDERR, b->extent);
    print_str(SV_STDERR, " ");
    print_str(SV_STDERR, fail_why);
    print_str(
        SV_STDERR, b->parent_extent != 0 ? ", using the parent\n" : " and it has no parent\n");
    if (b->parent_extent != 0 && revision_read(b, 1, dst, m)) {
        return 0;
    }
    say_block(space, index);
    print_str(SV_STDERR, ": no revision verifies\n");
    return -1;
}

void store_manifest_pages(const struct store_manifest* m, uint64_t pages[STORE_PAGES / 64]) {
    memset(pages, 0, STORE_PAGES / 8);
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (memcmp(m->hash[i], zero_hash, SHA256_SIZE) != 0) {
            pages[i / 64] |= SYS_U64(1) << (i % 64);
        }
    }
}

void store_block_pages(uint32_t space, uint32_t index, uint64_t pages[STORE_PAGES / 64]) {
    locked();
    require_store();
    if (space >= space_count || index >= table.spaces[space].blocks) {
        sv_die("store: block_pages arguments not checked by the caller");
    }
    const struct block_entry* b = block_find(space, index);
    memset(pages, 0, STORE_PAGES / 8);
    if (b == NULL) {
        return;
    }
    static union { /* the head's slot, as the head's struct and as bytes */
        struct manifest_head head;
        uint8_t              bytes[SYS_PAGE_SIZE];
    } slot0;
    if ((b->flags & ENTRY_DELTA) != 0) {
        read_at(extent_offset(b->extent), slot0.bytes, sizeof slot0.bytes);
    }
    int head = (b->flags & ENTRY_DELTA) != 0 && slot0.head.magic == HEAD_MAGIC;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (!head || slot0.head.loc[i] != 0) { /* a broken head: every page */
            pages[i / 64] |= SYS_U64(1) << (i % 64);
        }
    }
}

/* ---- Transactions ----------------------------------------------------- */

/* A free extent, round robin so that a freed one is not rewritten at once:
 * its number, or SYS_E_FULL. */
static int64_t extent_alloc(void) {
    for (uint32_t n = 0; n < STORE_EXTENTS_MAX; n++) {
        uint32_t e = extent_next;
        extent_next = extent_next == STORE_EXTENTS_MAX ? 1 : extent_next + 1;
        if (extent_refs[e] == 0 && !extent_pending[e]) {
            return (int64_t)e;
        }
    }
    return SYS_E_FULL;
}

/* One reference fewer; the last one makes the extent pending until the end
 * of the next flush to begin, so that no superblock on disk, the current
 * one or the one a flush in flight is writing, names an overwritten one. */
static void extent_release(uint32_t e) {
    if (extent_refs[e] == 0) {
        sv_die("store: releasing an extent nothing references");
    }
    if (--extent_refs[e] == 0) {
        extent_pending[e] = PENDING_NEXT;
    }
}

int store_tx_room(uint32_t new_entries, uint32_t revisions) {
    locked();
    require_store();
    return new_entries <= STORE_BLOCKS_MAX - block_count && revisions <= free_extent_count();
}

/* The current revision becomes the parent, the parent's extents released. */
static void entry_retire(struct block_entry* b) {
    if (b->extent == 0) {
        return;
    }
    if (b->parent_extent != 0) {
        list_reference(b->parent_extents, -1);
    }
    b->parent_extent = b->extent;
    b->parent_generation = b->generation;
    memcpy(b->parent_hash, b->hash, SHA256_SIZE);
    memcpy(b->parent_extents, b->extents, sizeof b->parent_extents);
    b->flags = (uint16_t)((b->flags & ENTRY_DELTA) != 0 ? ENTRY_PARENT_DELTA : 0);
}

/* ---- Deltas (docs/revisions.md 3) ------------------------------------ */

/* Whether held (store_tx_write) has no bit for page i: zero in src and in
 * the shadow, and read in neither. */
static bool page_unheld(const uint64_t* held, uint32_t i) {
    return held != NULL && ((held[i / 64] >> (i % 64)) & 1) == 0;
}

/* Every page hashed and set against the manifest, the parent's: the zero
 * page, which a whole revision stored at its slot and a delta leaves
 * unlocated (decision 5); the same page as the parent's; or its own. A
 * page held does not have (store_tx_write) is the zero page, unread. The
 * count of its own. */
static uint32_t tx_classify(
    const uint8_t* src, const struct store_manifest* m, const uint64_t* held) {
    uint32_t own = 0;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (page_unheld(held, i)) {
            memcpy(new_hash[i], zero_hash, SHA256_SIZE);
            page_state[i] = PAGE_ZERO;
            continue;
        }
        sha256(src + (uint64_t)i * SYS_PAGE_SIZE, SYS_PAGE_SIZE, new_hash[i]);
        if (memcmp(new_hash[i], zero_hash, SHA256_SIZE) == 0) {
            page_state[i] = PAGE_ZERO;
        } else if (memcmp(new_hash[i], m->hash[i], SHA256_SIZE) == 0) {
            page_state[i] = PAGE_SAME;
        } else {
            page_state[i] = PAGE_OWN;
            own++;
        }
    }
    return own;
}

/* Whether two pages differ. Every byte is looked at, no early return, so
 * that the loop vectorizes: sv is built with SIMD, and its memcmp is a
 * byte loop. */
static int page_differs(const uint8_t* a, const uint8_t* b) {
    uint8_t d = 0;
    for (uint32_t i = 0; i < SYS_PAGE_SIZE; i++) {
        d |= (uint8_t)(a[i] ^ b[i]);
    }
    return d != 0;
}

/* tx_classify by the shadow (docs/revisions.md 3): a page that is its
 * shadow's is what the manifest says it is, the zero page or the parent's
 * page, and only the pages that differ are hashed; a page held does not
 * have (store_tx_write) is zero in both, and is not read. The states and
 * the hashes come out as tx_classify's would. The count of its own. */
static uint32_t tx_classify_shadow(
    const uint8_t*               src,
    const uint8_t*               shadow,
    const struct store_manifest* m,
    const uint64_t*              held) {
    uint32_t own = 0;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        uint64_t off = (uint64_t)i * SYS_PAGE_SIZE;
        if (page_unheld(held, i) || !page_differs(src + off, shadow + off)) {
            memcpy(new_hash[i], m->hash[i], SHA256_SIZE);
            page_state[i] = memcmp(m->hash[i], zero_hash, SHA256_SIZE) == 0 ? PAGE_ZERO : PAGE_SAME;
            continue;
        }
        sha256(src + off, SYS_PAGE_SIZE, new_hash[i]);
        if (memcmp(new_hash[i], zero_hash, SHA256_SIZE) == 0) {
            page_state[i] = PAGE_ZERO;
        } else {
            page_state[i] = PAGE_OWN;
            own++;
        }
    }
    st_shadowed++;
    tx_shadowed++;
    return own;
}

/* The extents the unchanged pages lie in, with the count of pages in
 * each: at most STORE_SPREAD_MAX, since they are the parent's (checked
 * against its list in store_tx_write). */
static uint32_t same_extents(const struct store_manifest* m, uint32_t* exts, uint32_t* cnt) {
    uint32_t k = 0;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (page_state[i] != PAGE_SAME) {
            continue;
        }
        uint32_t x = m->loc[i] >> 16;
        uint32_t j = 0;
        while (j < k && exts[j] != x) {
            j++;
        }
        if (j == k) {
            if (k == STORE_SPREAD_MAX) {
                sv_die("store: a manifest names more extents than the spread");
            }
            exts[k] = x;
            cnt[k] = 0;
            k++;
        }
        cnt[j]++;
    }
    return k;
}

/* The fold (docs/revisions.md decision 4): when the revision would name
 * more than STORE_SPREAD_MAX extents, the new one among them, the listed
 * extent holding the fewest of its pages gives them to the new one, from
 * the block in memory, where an unchanged page is the parent's page. One
 * fold is enough: the parent names at most the spread, so the new list
 * is at most one too long, and the fewest of six is at most a sixth of
 * the pages, which keeps a delta within its extent (docs/revisions.md 3).
 * The count of own pages after. */
static uint32_t tx_fold(const struct store_manifest* m, uint32_t own) {
    uint32_t exts[STORE_SPREAD_MAX];
    uint32_t cnt[STORE_SPREAD_MAX];
    uint32_t k = same_extents(m, exts, cnt);
    if (1 + k <= STORE_SPREAD_MAX) {
        return own;
    }
    uint32_t f = 0;
    for (uint32_t j = 1; j < k; j++) {
        if (cnt[j] < cnt[f]) {
            f = j;
        }
    }
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (page_state[i] == PAGE_SAME && (m->loc[i] >> 16) == exts[f]) {
            page_state[i] = PAGE_OWN;
            own++;
        }
    }
    st_folds++;
    if (own > STORE_DELTA_PAGES) {
        sv_die("store: a delta past its extent after the fold");
    }
    return own;
}

/* The delta's extent image into delta_buf and the new manifest into m:
 * the head, the hashes, the own pages packed in page order from slot
 * STORE_MANIFEST_SLOTS. The bytes to write. */
static uint64_t tx_build_delta(
    uint32_t               space,
    uint32_t               index,
    uint32_t               e,
    const uint8_t*         src,
    struct store_manifest* m,
    uint32_t               own) {
    struct manifest_head* head = &delta_buf.head;
    memset(delta_buf.bytes, 0, STORE_MANIFEST_SLOTS * SYS_PAGE_SIZE);
    head->magic = HEAD_MAGIC;
    head->version = STORE_VERSION;
    head->space = space;
    head->index = index;
    head->generation = tx_generation;
    head->count = own;
    uint32_t slot = STORE_MANIFEST_SLOTS;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (page_state[i] == PAGE_OWN) {
            memcpy(m->hash[i], new_hash[i], SHA256_SIZE);
            m->loc[i] = e << 16 | slot;
            memcpy(
                delta_buf.bytes + (uint64_t)slot * SYS_PAGE_SIZE,
                src + (uint64_t)i * SYS_PAGE_SIZE,
                SYS_PAGE_SIZE);
            slot++;
        } else if (page_state[i] == PAGE_ZERO) {
            memcpy(m->hash[i], zero_hash, SHA256_SIZE);
            m->loc[i] = 0;
        }
        head->loc[i] = m->loc[i];
    }
    if (slot != STORE_MANIFEST_SLOTS + own) {
        sv_die("store: a delta's pages are not its count");
    }
    memcpy(delta_buf.bytes + SYS_PAGE_SIZE, m->hash, sizeof m->hash);
    return (uint64_t)slot * SYS_PAGE_SIZE;
}

/* The entry's list for a delta: e first, then the extents its unchanged
 * pages lie in, which the fold kept within the spread. */
static void tx_list(struct block_entry* b, uint32_t e, const struct store_manifest* m) {
    memset(b->extents, 0, sizeof b->extents);
    b->extents[0] = (uint16_t)e;
    uint32_t k = 1;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (page_state[i] != PAGE_SAME) {
            continue;
        }
        uint32_t x = m->loc[i] >> 16;
        uint32_t j = 0;
        while (j < k && b->extents[j] != x) {
            j++;
        }
        if (j == k) {
            if (k == STORE_SPREAD_MAX) {
                sv_die("store: the spread after the fold");
            }
            b->extents[k++] = (uint16_t)x;
        }
    }
}

/* Whether the list names extent x. */
static int list_names(const uint16_t* list, uint32_t x) {
    for (uint32_t k = 0; k < STORE_SPREAD_MAX && list[k] != 0; k++) {
        if (list[k] == x) {
            return 1;
        }
    }
    return 0;
}

/* The caller's manifest against the entry: store_block_read filled it
 * from the current revision, or from the parent when the current failed
 * to verify, so every extent its locations name is in one of the two
 * lists. The pair of the reader's check (locations_ok). */
static void manifest_check(const struct store_manifest* m, const struct block_entry* b) {
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        uint32_t x = m->loc[i] >> 16;
        if (m->loc[i] != 0 && !list_names(b->extents, x) && !list_names(b->parent_extents, x)) {
            sv_die("store: a manifest names an extent its entry does not");
        }
    }
}

/* The block's entry, made when it has none. NULL when the table is full. */
static struct block_entry* tx_entry(uint32_t space, uint32_t index) {
    struct block_entry* b = block_find(space, index);
    if (b == NULL) {
        if (block_count == STORE_BLOCKS_MAX) {
            return NULL;
        }
        b = &table.blocks[block_count++];
        memset(b, 0, sizeof *b);
        b->space = space;
        b->index = index;
    }
    return b;
}

/* A whole revision: every page in extent e at its slot, its manifest
 * implied, from new_hash when the classification hashed the pages. A page
 * held has no bit for is written from zero_block and not read in src, as
 * store_tx_write promises: a read there would map the host's zero page
 * under src, and a cell's next store to the page would have the host copy
 * it, an invalidation every VM hears and a second stage-2 fault
 * (docs/measurements/whole-revision-zero-pages.md). */
static void tx_write_whole(
    uint32_t e, const uint8_t* src, const uint64_t* held, struct store_manifest* m, uint8_t* hash) {
    if (m == &tx_manifest) {
        pages_hash(src, m, hash);
    } else {
        memcpy(m->hash, new_hash, sizeof m->hash);
        sha256(m->hash, sizeof m->hash, hash);
    }
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        m->loc[i] = e << 16 | i;
    }
    uint32_t j = 0;
    for (uint32_t i = 0; i < STORE_PAGES; i = j) { /* a write per run of pages unheld or not */
        bool zero = page_unheld(held, i);
        for (j = i + 1; j < STORE_PAGES && page_unheld(held, j) == zero; j++) {}
        write_at(
            extent_offset(e) + (uint64_t)i * SYS_PAGE_SIZE,
            zero ? zero_block : src + (uint64_t)i * SYS_PAGE_SIZE,
            (uint64_t)(j - i) * SYS_PAGE_SIZE);
    }
    st_whole++;
}

int64_t store_tx_write(
    uint32_t               space,
    uint32_t               index,
    const uint8_t*         src,
    struct store_manifest* m,
    const uint8_t*         shadow,
    const uint64_t*        held) {
    locked();
    require_store();
    if (space >= space_count || index >= table.spaces[space].blocks) {
        sv_die("store: tx_write arguments not checked by the caller");
    }
    int64_t e = extent_alloc();
    if (e < 0) {
        return SYS_E_FULL;
    }
    struct block_entry* b = tx_entry(space, index);
    if (b == NULL) {
        return SYS_E_FULL;
    }
    if (!tx_open) {
        tx_open = 1;
        tx_generation = generation + 1;
        tx_blocks = 0;
        tx_pages = 0;
        tx_first_extent = (uint32_t)e;
        tx_start_ns = sv_now_ns();
        tx_shadowed = 0;
        tx_unloaded = 0;
    }
    /* A delta when the caller loaded the block, so that m is the parent's
     * manifest, and the changed pages are STORE_DELTA_MAX or fewer before
     * the fold (decision 7); else whole. */
    int      delta = 0;
    uint32_t own = STORE_PAGES;
    uint8_t  hash[SHA256_SIZE];
    if (m != NULL) {
        manifest_check(m, b);
        own = shadow != NULL ? tx_classify_shadow(src, shadow, m, held) : tx_classify(src, m, held);
        delta = own <= STORE_DELTA_MAX;
    } else if (shadow != NULL || held != NULL) { /* pages_hash reads every page */
        sv_die("store: a shadow or held pages of a block the caller never loaded");
    } else {
        m = &tx_manifest; /* a block the caller never loaded: its manifest kept here */
        tx_unloaded++;
    }
    if (delta) {
        own = tx_fold(m, own);
        uint64_t bytes = tx_build_delta(space, index, (uint32_t)e, src, m, own);
        sha256(m->hash, sizeof m->hash, hash);
        write_at(extent_offset((uint32_t)e), delta_buf.bytes, bytes);
        st_deltas++;
    } else {
        tx_write_whole((uint32_t)e, src, held, m, hash);
        own = STORE_PAGES;
    }
    entry_retire(b);
    b->extent = (uint32_t)e;
    b->generation = tx_generation;
    memcpy(b->hash, hash, SHA256_SIZE);
    b->flags = (uint16_t)((b->flags & ENTRY_PARENT_DELTA) | (delta ? ENTRY_DELTA : 0));
    if (delta) {
        tx_list(b, (uint32_t)e, m);
    } else {
        memset(b->extents, 0, sizeof b->extents);
        b->extents[0] = (uint16_t)e;
    }
    list_reference(b->extents, 1);
    table.spaces[space].generation = tx_generation;
    tx_blocks++;
    tx_pages += own;
    st_pages += own;
    table_changed = 1;
    return 0;
}

void store_report(void) {
    if (fd < 0 || st_commits == 0) {
        return;
    }
    print_str(SV_STDERR, "sv: store: ");
    print_u64(SV_STDERR, st_commits);
    print_str(SV_STDERR, " commits: ");
    print_u64(SV_STDERR, st_whole);
    print_str(SV_STDERR, " revisions whole, ");
    print_u64(SV_STDERR, st_deltas);
    print_str(SV_STDERR, " deltas, ");
    print_u64(SV_STDERR, st_pages);
    print_str(SV_STDERR, " pages written, ");
    print_u64(SV_STDERR, st_folds);
    print_str(SV_STDERR, " folds, ");
    print_u64(SV_STDERR, st_shadowed);
    print_str(SV_STDERR, " blocks diffed by their shadow\n");
}

int64_t store_tx_end(void) {
    locked();
    require_store();
    if (tx_open) {
        generation = tx_generation;
        tx_open = 0;
        st_commits++;
        print_str(SV_STDERR, "sv: commit ");
        print_u64(SV_STDERR, generation);
        print_str(SV_STDERR, ": ");
        print_u64(SV_STDERR, tx_blocks);
        print_str(SV_STDERR, tx_blocks == 1 ? " block, " : " blocks, ");
        print_u64(SV_STDERR, tx_pages);
        print_str(SV_STDERR, tx_pages == 1 ? " page, " : " pages, ");
        print_str(SV_STDERR, tx_blocks == 1 ? "at extent " : "the first at extent ");
        print_u64(SV_STDERR, tx_first_extent);
        print_str(SV_STDERR, ", in ");
        print_u64(SV_STDERR, (sv_now_ns() - tx_start_ns) / 1000u);
        print_str(SV_STDERR, " us");
        if (tx_shadowed + tx_unloaded < tx_blocks) { /* the pool had no unit for a shadow */
            print_str(SV_STDERR, ", ");
            print_u64(SV_STDERR, tx_blocks - tx_shadowed - tx_unloaded);
            print_str(SV_STDERR, " hashed without a shadow");
        }
        print_str(SV_STDERR, "\n");
    }
    return (int64_t)generation;
}
