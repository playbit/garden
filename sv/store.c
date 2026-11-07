/* sv/store.c: the store on a block device: the superblocks, the table and
 * the flush. docs/store.md is the format, docs/m2.md 2 and 3 the reasons.
 * M2 step 2: format, open and flush. Spaces, blocks and commits come with
 * the ops (step 4); until then the table stays empty. */
#include "sv/store.h"

#include "cell/sys.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sha256.h"
#include "sv/sv.h"

/* ---- The format, docs/store.md ---------------------------------------- */

#define SB_MAGIC 0x524F54534E445247ull /* "GRDNSTOR" */
#define SB_SIZE  4096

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
    uint32_t extent;
    uint32_t parent_extent;
    uint8_t  hash[SHA256_SIZE];
    uint8_t  parent_hash[SHA256_SIZE];
    uint64_t zero[4];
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
    uint8_t  zero[SB_SIZE - 112];
};

_Static_assert(sizeof(struct space_entry) == 64, "a space entry is 64 bytes");
_Static_assert(sizeof(struct block_entry) == 128, "a block entry is 128 bytes");
_Static_assert(sizeof(struct table) == 540672, "a table slot is 540,672 bytes");
_Static_assert(sizeof(struct superblock) == SB_SIZE, "a superblock is 4 KiB");
_Static_assert(offsetof(struct superblock, hash) == 80, "the superblock's hash is at 80");
_Static_assert(0x100000 + sizeof(struct table) <= SYS_BLOCK_SIZE, "the metadata fits extent 0");
_Static_assert(
    STORE_EXTENTS_MAX >= 2 * STORE_BLOCKS_MAX, "a current and a parent revision for every entry");

static uint64_t sb_offset(uint32_t copy) {
    return (uint64_t)copy * SB_SIZE;
}

static uint64_t table_offset(uint32_t slot) {
    return slot == 0 ? 0x40000 : 0x100000;
}

/* ---- State ------------------------------------------------------------ */

static int64_t           fd = -1;
static struct table      table;   /* the truth while sv runs */
static struct superblock sb;      /* the newest copy on disk */
static uint32_t          sb_copy; /* 0 = A, 1 = B: the copy sb is */
static uint32_t          space_count;
static uint32_t          block_count;
static uint64_t          generation; /* transactions so far; sb.generation is what is flushed */
static uint16_t          extent_refs[STORE_EXTENTS_MAX + 1]; /* entries naming each extent */
static uint32_t          free_extents;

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
    if (linux_fsync(fd) < 0) {
        sv_die("store: fsync failed");
    }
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
        || !is_zero(s->zero, sizeof s->zero))
    {
        return 0;
    }
    struct superblock copy;
    memcpy(&copy, s, sizeof copy);
    memset(copy.hash, 0, sizeof copy.hash);
    uint8_t h[SHA256_SIZE];
    sha256(&copy, sizeof copy, h);
    return memcmp(h, s->hash, SHA256_SIZE) == 0;
}

/* The superblock for the state in memory, naming slot; its own hash last,
 * over the record with the hash field still zero. */
static void sb_fill(struct superblock* s, uint32_t slot) {
    memset(s, 0, sizeof *s);
    s->magic = SB_MAGIC;
    s->version = STORE_VERSION;
    s->generation = generation;
    s->table_slot = slot;
    s->spaces = space_count;
    s->blocks = block_count;
    sha256(&table, sizeof table, s->table_hash);
    sha256(s, sizeof *s, s->hash);
}

/* docs/store.md, "Writing": the table to the slot the superblock does not
 * name, fsync, the superblock to the copy that is not current, fsync. After
 * it sb is what is on disk and every transaction so far is durable. */
static void flush(void) {
    uint32_t slot = (uint32_t)(sb.table_slot ^ 1);
    uint32_t copy = sb_copy ^ 1;
    write_at(table_offset(slot), &table, sizeof table);
    sync_device();
    struct superblock next;
    sb_fill(&next, slot);
    write_at(sb_offset(copy), &next, sizeof next);
    sync_device();
    memcpy(&sb, &next, sizeof sb);
    sb_copy = copy;
}

/* An all-zero device: an empty table in slot 0, both superblock copies at
 * generation 1. Set up so that the flush lands on slot 0 and copy A; then
 * copy B gets the same, and the next flush goes to slot 1 and copy B. */
static void format(void) {
    memset(&table, 0, sizeof table);
    space_count = 0;
    block_count = 0;
    generation = 1;
    sb.table_slot = 1;
    sb_copy = 1;
    flush();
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
            || b->parent_extent > STORE_EXTENTS_MAX || !is_zero(b->zero, sizeof b->zero))
        {
            die_entry("block", i);
        }
        extent_refs[b->extent]++;
        if (b->parent_extent != 0) {
            extent_refs[b->parent_extent]++;
        }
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
    free_extents = 0;
    for (uint32_t e = 1; e <= STORE_EXTENTS_MAX; e++) {
        if (extent_refs[e] == 0) {
            free_extents++;
        }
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
    return 1;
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
        sv_die("store: no superblock verifies, not formatting");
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
    print_u64(SV_STDERR, free_extents);
    print_str(SV_STDERR, " extents free\n");
}
