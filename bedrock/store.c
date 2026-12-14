/* bedrock/store.c: the store on a block device, format version 7
 * (docs/store.md): Bedrock's embedding of the core, lib/ostore.c, which keeps
 * the format. The host supplies the device (bedrock/store_device.c). Here: Bedrock's lock
 * around every change, the flush's three steps with the futex a flush
 * under the lock waits on, the volume's growth, the spaces as Bedrock names
 * them, the commit's diff of a block against its shadow
 * (docs/revisions.md 3), and Bedrock's lines. docs/store_plan.md and
 * docs/revisions.md are the reasons. */
#include "bedrock/store.h"

#include "bedrock/boot.h"

#include <stdbool.h>

#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/room.h"
#include "bedrock/sha256.h"
#include "bedrock/bedrock.h"

_Static_assert(STORE_PAGES* SYS_PAGE_SIZE == SYS_BLOCK_SIZE, "a block is STORE_PAGES pages");
_Static_assert(OSTORE_PAGE_SIZE == SYS_PAGE_SIZE, "the store's page is a cell's");
_Static_assert(
    (uint64_t)SYS_SPACE_BLOCKS_MAX* STORE_PAGES <= OSTORE_SIZE_MAX, "a space fits an object");

/* The records, a transaction and a flush's begin and end change under Bedrock's
 * lock only (docs/m3.md 1). Not store_flush_write: that is the point. */
static void locked(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: the store changed without the lock");
    }
}

#define SB_MAGIC 0x524F54534E445247ull /* "GRDNSTOR", every version's (docs/store.md) */

/* ---- State ------------------------------------------------------------ */

static void* device;
/* The record table and transaction buffers live here. The free-space
 * and flush tables are allocated from recorded geometry during open. */
static struct ostore      st;
static struct store_edit *edits, *returned;
static uint32_t           edit_count, edit_limit;
static uint64_t           edit_backed;
static uint8_t            zero_hash[SHA256_SIZE]; /* of a page of zeros, at open */
/* A flush (docs/store.md, "Writing"; docs/m3.md 3) is three steps, so that
 * the drive is waited for outside Bedrock's lock: store_flush_begin takes what
 * the flush writes, under the lock; store_flush_write writes it, holding
 * nothing; store_flush_end makes it the state on disk, under the lock. One
 * at a time. Between a begin and its end transactions and record changes
 * go on, into the next flush. The core keeps the flush; this is the futex
 * a flush under the lock sleeps on while another thread writes one. */
#define FLUSH_IDLE    0
#define FLUSH_WRITING 1               /* begun: the core's flush is the writing thread's */
#define FLUSH_WRITTEN 2               /* on the drive; the end is to come */
static volatile uint32_t flush_state; /* a futex: store_flush sleeps on it while WRITING */
static uint64_t          flushed;     /* the generation on the drive */
/* The transaction being built, for its line. */
static int                 tx_open;
static uint64_t            tx_start_ns;
static uint32_t            tx_blocks; /* written, changed or not */
static uint32_t            tx_hashed; /* of them, those hashed whole for want of a shadow */
static struct ostore_stats tx_before; /* the counts at its begin */
static int                 tx_first;  /* a block of it stored something: the line names it */
static uint32_t            tx_first_space;
static uint32_t            tx_first_index;
static struct ostore_ptr   tx_first_ptr;              /* where its node or its extent went */
static uint64_t            tx_first_page;             /* its lowest page written, 0 for none */
static uint64_t            tx_old_place[STORE_PAGES]; /* a block's places before its write */
static uint64_t            st_shadowed;               /* the run's blocks a shadow told apart */
static uint64_t            st_steps;                  /* steps of the walk that did something */
static uint64_t            st_births;                 /* new spaces a commit named */

/* Time productive walk steps under the lock, and the last unlink through
 * the flush that frees the last pages. Report once at shutdown. */
static uint64_t step_ns, step_max_ns;
static uint64_t unlink_start_ns, reclaimed_ns;

/* The volume a new store is formatted with, 8 GiB, or the largest the
 * device holds when that is smaller; it doubles as it fills (grown), to
 * the largest the device holds. Half of it is more than the reserve and
 * the largest transaction's pages (OSTORE_TX_PAGES of OSTORE_TX_BLOCKS_MAX
 * blocks), so a refusal for want of pages finds it at least half used.
 * Its tables are 1 MiB of Bedrock's memory. */
#define STORE_FIRST_PAGES (UINT64_C(1) << 21)
_Static_assert(
    STORE_FIRST_PAGES / 2
        > STORE_FIRST_PAGES / 64 + OSTORE_FLOOR + OSTORE_OWED(OSTORE_TX_BLOCKS_MAX)
              + (uint64_t)OSTORE_TX_BLOCKS_MAX
                    * (OSTORE_BLOCK_PAGES + 5 + 2 * OSTORE_NODE_PAGES * OSTORE_LEVELS),
    "half the first volume holds the reserve and the largest transaction");

static void require_store(void) {
    if (!device) {
        bedrock_die("store: no store is open");
    }
}

/* A copy that failed while another served, a page or a node that failed
 * its block, said with the page (docs/store.md, "Reading"). */
void ostore_host_report(void* dev, uint32_t kind, uint64_t place, const char* what) {
    (void)dev;
    print_str(BEDROCK_STDERR, "bedrock: store: ");
    print_str(BEDROCK_STDERR, what);
    if (place != 0 || kind == OSTORE_R_SUPER) { /* superblock A's front copy is page 0 */
        print_str(BEDROCK_STDERR, ", at page ");
        print_u64(BEDROCK_STDERR, place);
    }
    print_str(BEDROCK_STDERR, "\n");
}

const uint64_t ostore_host_record_size = sizeof(struct store_space_state);

/* The core's two reservations, its volume's tables and its records', each
 * once, for the device Bedrock opened: its largest volume is the device's for
 * as long as Bedrock runs. */
void* ostore_host_reserve(void* old, uint64_t old_size, uint64_t size) {
    if (old || old_size)
        bedrock_die("store: the store's tables reserved twice");
    int64_t p = host_reserve(size);
    return p < 0 ? NULL : (void*)(uintptr_t)p;
}

int ostore_host_room(uint64_t bytes) {
    return room_has(bytes, ROOM_STORE);
}

void ostore_host_back(void* at, uint64_t bytes) {
    /* Give every admitted private page physical backing before releasing
     * the lock. MemAvailable then includes the entire cost. */
    volatile uint8_t* p = at;
    uint64_t          page = room_page();
    for (uint64_t i = 0; i < bytes; i += page)
        p[i] = p[i];
}

/* A rule of the core broken: a bug in Bedrock or the core, or a node on a
 * written block's path gone since the block was read. Its messages begin
 * with "store:". */
_Noreturn void ostore_host_fail(void* dev, const char* what) {
    (void)dev;
    bedrock_die(what);
}

/* A spawn remembers its admitted record without holding a capability.
 * Unlink invalidates that identity even when the index and id are reused. */
struct store_space_state* store_space_state(uint32_t space) {
    if ((uint64_t)space + 2 >= st.table.head->count)
        bedrock_die("store: invalid space state index");
    return &((struct store_space_state*)st.table.host)[space];
}

uint64_t store_space_incarnation(uint32_t space) {
    return store_space_state(space)->incarnation;
}

void store_space_expire(uint32_t space) {
    if (++store_space_state(space)->incarnation == 0)
        bedrock_die("store: invalid space incarnation");
}

void ostore_host_unlinked(void* dev, uint64_t rec) {
    if (rec < 2 || rec >= st.table.head->count)
        bedrock_die("store: invalid unlinked record");
    store_space_expire((uint32_t)(rec - 2));
    (void)dev;
    if (bedrock_replicator_cell != NULL)
        space_watch_unlinked((uint32_t)(rec - 2));
}

/* Whether Bedrock holds the object of record rec, asked by ostore_step of a
 * record that is new or being deleted: Bedrock has an object for its space, a
 * capability in a cell's table or in a message in transit, which is what
 * the object is while one does (docs/store_plan.md 13, "What Bedrock does").
 * Once it has none, nothing of Bedrock names the space's number: its units and
 * windows went with its last capability (space_discard). A walk of the
 * object table, for each record the step looks at that is not born. */
int ostore_host_held(void* dev, uint64_t rec) {
    (void)dev;
    if (rec < 2 || rec - 2 > UINT32_MAX) {
        bedrock_die("store: held asked of a record that is no space's");
    }
    return object_find_space((uint32_t)(rec - 2)) >= 0;
}

/* ---- The flush -------------------------------------------------------- */

uint64_t store_flush_begin(void) {
    locked();
    if (!device) {
        return 0;
    }
    if (tx_open) {
        bedrock_die("store: flush inside a transaction");
    }
    if (flush_state != FLUSH_IDLE) {
        bedrock_die("store: a flush begun while another is not ended");
    }
    uint64_t generation = ostore_flush_begin(&st);
    if (generation != 0) {
        flush_state = FLUSH_WRITING;
    }
    return generation;
}

/* The part that waits for the drive, with no lock: the core writes what
 * its begin took, which nothing else touches between a begin and its end;
 * the transactions the flush makes durable wrote their pages and nodes
 * before the begin, so the first fsync has them on the drive too. */
void store_flush_write(void) {
    if (flush_state != FLUSH_WRITING) {
        bedrock_die("store: a flush written that was not begun");
    }
    ostore_flush_write(&st);
    __atomic_store_n(&flush_state, FLUSH_WRITTEN, __ATOMIC_RELEASE);
    host_wake(&flush_state); /* store_flush, at most one: it holds the lock */
}

/* The end, under the lock: every transaction up to the flush's generation
 * is durable, and the places released before the begin are free. Those
 * released since stay pending: the records this flush wrote reach them. */
uint64_t store_flush_end(void) {
    locked();
    if (__atomic_load_n(&flush_state, __ATOMIC_ACQUIRE) != FLUSH_WRITTEN) {
        bedrock_die("store: a flush ended that was not written");
    }
    flushed = ostore_flush_end(&st);
    flush_state = FLUSH_IDLE;
    if (unlink_start_ns && !st.dying_count && !st.changed) {
        reclaimed_ns = bedrock_now_ns() - unlink_start_ns;
        unlink_start_ns = 0;
    }
    return flushed;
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
    while (__atomic_load_n(&flush_state, __ATOMIC_ACQUIRE) == FLUSH_WRITING) {
        host_wait(&flush_state, FLUSH_WRITING);
    }
    if (flush_state == FLUSH_WRITTEN) {
        (void)store_flush_end();
    }
    if (store_flush_begin() != 0) {
        store_flush_write();
        (void)store_flush_end();
    }
    return flushed;
}

uint64_t store_flushed(void) {
    locked();
    return flushed;
}

uint64_t store_flush_target(void) {
    locked();
    struct ostore_stats s;
    ostore_stats(&st, &s);
    return s.target;
}

/* ---- Opening ---------------------------------------------------------- */

/* No superblock copy verifies, or the free space or the records the newest
 * names fail in both their copies: a store of another version says so by
 * its magic and version and is refused by name; anything else is refused
 * as corrupt. */
static _Noreturn void refuse(const char* path) {
    static uint64_t front[2][SYS_PAGE_SIZE / 8]; /* superblock A's and B's front pages */
    ostore_host_read(device, 0, front, 2);
    for (uint32_t c = 0; c < 2; c++) {
        if (front[c][0] == SB_MAGIC && front[c][1] != OSTORE_VERSION) {
            print_str(BEDROCK_STDERR, "bedrock: store: ");
            print_str(BEDROCK_STDERR, path);
            print_str(BEDROCK_STDERR, " is a format version ");
            print_u64(BEDROCK_STDERR, front[c][1]);
            print_str(
                BEDROCK_STDERR,
                " image; this Bedrock reads version 7 only (docs/store.md): delete the image, "
                "which "
                "wipes the store, and the Makefile or garden boot makes a new one\n");
            bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
        }
    }
    bedrock_die(
        "store: no superblock verifies, or the store's own records fail in both copies: not "
        "formatting");
}

void store_open(const char* path, uint64_t hwcap) {
    uint64_t size = 0;
    device = host_store_open(path, hwcap, &size);
    print_str(BEDROCK_STDERR, "bedrock: store: ");
    print_str(BEDROCK_STDERR, path);
    print_str(BEDROCK_STDERR, ", ");
    print_u64(BEDROCK_STDERR, size);
    print_str(BEDROCK_STDERR, " bytes\n");
    uint64_t pages = size / SYS_BLOCK_SIZE * STORE_PAGES;
    if (pages < OSTORE_DEVICE_MIN) {
        bedrock_die("store: the device is smaller than the format's 268435456 bytes");
    }
    if (!edits) {
        /* Retained metadata, even after abandonment. Budget 1% of startup
         * room, comparable to the decoded nodes per resident block. Cap
         * at one edit per device page even for unchanged or zero leaves
         * that spill without allocating a page. Admit backing separately. */
        uint64_t page = room_page();
        uint64_t limit = (room_now() / 100 / page * page) / sizeof *edits;
        if (limit > pages)
            limit = pages;
        if (limit > UINT32_MAX)
            limit = UINT32_MAX;
        edit_limit = (uint32_t)limit;
        uint64_t bytes = (limit * sizeof *edits + page - 1) / page * page;
        if (bytes)
            edits = ostore_host_reserve(NULL, 0, bytes);
        if (!edits)
            bedrock_die("store: cannot reserve working leaf descriptors");
    }
    uint8_t zero[SYS_PAGE_SIZE];
    memset(zero, 0, sizeof zero);
    sha256(zero, sizeof zero, zero_hash);
    uint64_t start_ns = bedrock_now_ns();
    int64_t  e = ostore_open(&st, device, pages);
    if (e == OSTORE_E_EMPTY) {
        uint64_t id[2];
        store_random_id(id);
        uint64_t volume = STORE_FIRST_PAGES;
        while (volume > pages) { /* Bound: 5 turns, to OSTORE_DEVICE_MIN */
            volume /= 2;
        }
        e = ostore_format(&st, device, pages, volume, id);
        if (e == OSTORE_E_FULL)
            bedrock_die("store: insufficient RAM for initial store tables");
        if (e < 0) {
            bedrock_die("store: the format refused the device");
        }
        flushed = 1;
        print_str(BEDROCK_STDERR, "bedrock: store: formatted, ");
        print_u64(BEDROCK_STDERR, volume);
        print_str(BEDROCK_STDERR, " pages of ");
        print_u64(BEDROCK_STDERR, st.largest);
        print_str(BEDROCK_STDERR, "\n");
        return;
    }
    if (e == OSTORE_E_FULL)
        bedrock_die("store: insufficient RAM for the recorded object table");
    if (e == OSTORE_E_CORRUPT) {
        refuse(path);
    }
    if (e < 0) {
        bedrock_die("store: the device's size is not one the format takes");
    }
    struct ostore_stats s;
    ostore_stats(&st, &s);
    flushed = s.flushed;
    print_str(BEDROCK_STDERR, "bedrock: store: generation ");
    print_u64(BEDROCK_STDERR, s.generation);
    print_str(BEDROCK_STDERR, ", ");
    print_u64(BEDROCK_STDERR, s.objects);
    print_str(BEDROCK_STDERR, " spaces, ");
    print_u64(BEDROCK_STDERR, s.free_pages);
    print_str(BEDROCK_STDERR, " of ");
    print_u64(BEDROCK_STDERR, s.pages);
    print_str(BEDROCK_STDERR, " pages free, the volume grows to ");
    print_u64(BEDROCK_STDERR, st.largest);
    print_str(BEDROCK_STDERR, ", opened in ");
    print_u64(BEDROCK_STDERR, (bedrock_now_ns() - start_ns) / 1000u);
    print_str(BEDROCK_STDERR, " us\n");
}

void store_identity(uint64_t id[2]) {
    require_store();
    struct ostore_stats s;
    ostore_stats(&st, &s);
    id[0] = s.identity[0];
    id[1] = s.identity[1];
}

/* ---- The volume's growth --------------------------------------------- */

/* What an operation the core refused for room asks for: the volume
 * doubled, where the device holds a larger one and at least half of the
 * volume is in use (docs/store.md, "The device"). A refusal for want of
 * pages leaves less than half of a volume of STORE_FIRST_PAGES or more
 * free, more than the reserve and the largest transaction's pages
 * (OSTORE_TX_PAGES), once the flush a refusal is retried after has
 * paid what the last one owed; a refusal with half free is for something
 * else, the records' memory, and grows nothing. A volume grows between
 * flushes: everything so far flushed first, the flush in flight's end
 * told the cells (bedrock_flush). Whether it grew, for the caller to ask
 * again; a refusal of the tables' memory said and the volume left. */
static bool grown(void) {
    locked();
    if (tx_open || st.free_pages - st.promised >= st.pages / 2 || 2 * st.pages > st.largest) {
        return false;
    }
    uint64_t start_ns = bedrock_now_ns();
    (void)bedrock_flush();
    int64_t e = ostore_expand(&st, 2 * st.pages);
    if (e == OSTORE_E_FULL) {
        print_str(BEDROCK_STDERR, "bedrock: store: no memory for the tables of a volume of ");
        print_u64(BEDROCK_STDERR, 2 * st.pages);
        print_str(BEDROCK_STDERR, " pages: the volume stays\n");
        return false;
    }
    if (e < 0) {
        bedrock_die("store: a growth the core refused");
    }
    print_str(BEDROCK_STDERR, "bedrock: store: the volume grown to ");
    print_u64(BEDROCK_STDERR, st.pages);
    print_str(BEDROCK_STDERR, " pages, ");
    print_u64(BEDROCK_STDERR, st.free_pages);
    print_str(BEDROCK_STDERR, " free, in ");
    print_u64(BEDROCK_STDERR, (bedrock_now_ns() - start_ns) / 1000u);
    print_str(BEDROCK_STDERR, " us\n");
    return true;
}

/* ---- Spaces ----------------------------------------------------------- */

/* A space's record: records 0 and 1 are the store's own. */
static uint64_t rec_of(uint32_t space) {
    return (uint64_t)space + 2;
}

static const struct ostore_record* space_record(uint32_t space, const char* what) {
    const struct ostore_record* r = ostore_record(&st, rec_of(space));
    if (r == NULL) {
        bedrock_die(what);
    }
    return r;
}

int64_t store_space_lookup(const uint64_t id[2]) {
    require_store();
    int64_t rec = ostore_find(&st, id);
    return rec < 0 ? -1 : rec - 2;
}

int64_t store_space_find(const uint64_t id[2]) {
    int64_t space = store_space_lookup(id);
    if (space < 0)
        return -1;
    const struct ostore_record* r = space_record((uint32_t)space, "store: bad indexed space");
    /* A run's anonymous fork is reachable only by a capability. */
    return (r->flags & OSTORE_REC_NEW) && r->owner == 0 ? -1 : space;
}

bool store_owned_create_room(void) {
    return store_available() >= OSTORE_OWED_OWNED;
}

int64_t store_space_create(const uint64_t id[2], uint64_t blocks, uint64_t flags, int64_t owner) {
    locked();
    require_store();
    if ((id[0] == 0 && id[1] == 0) || blocks == 0 || blocks > SYS_SPACE_BLOCKS_MAX
        || (flags
            & ~(uint64_t)(SYS_SPACE_SYNCED | SYS_SPACE_DELETABLE | SYS_SPACE_PRIVATE
                          | SYS_SPACE_NEW))
               != 0
        || owner < STORE_NO_OWNER || owner > UINT32_MAX)
    {
        bedrock_die("store: space_create arguments not checked by the caller");
    }
    uint64_t oflags = (flags & SYS_SPACE_SYNCED) != 0 ? OSTORE_REC_SYNCED : 0;
    if (flags & SYS_SPACE_NEW)
        oflags |= OSTORE_REC_NEW;
    if (flags & SYS_SPACE_PRIVATE)
        oflags |= OSTORE_REC_PRIVATE;
    if (flags & SYS_SPACE_DELETABLE)
        oflags |= OSTORE_REC_CELL;
    uint64_t orec = 0;
    if (owner != STORE_NO_OWNER) { /* a cell's: new until a commit names it */
        (void)space_record((uint32_t)owner, "store: space_create under no space");
        oflags |= OSTORE_REC_NEW;
        orec = rec_of((uint32_t)owner);
    }
    int64_t rec = ostore_create(&st, id, blocks * STORE_PAGES, oflags, orec);
    if (rec == OSTORE_E_FULL && grown()) {
        rec = ostore_create(&st, id, blocks * STORE_PAGES, oflags, orec);
    }
    if (rec == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (rec == OSTORE_E_INVALID && owner != STORE_NO_OWNER) {
        return SYS_E_INVALID; /* the owner is being deleted */
    }
    if (rec < 0) {
        bedrock_die("store: space_create of an id the store has");
    }
    return rec - 2;
}

int64_t store_space_owner(uint32_t space) {
    require_store();
    const struct ostore_record* r = space_record(space, "store: space_owner of no such space");
    return r->owner == 0 ? STORE_NO_OWNER : (int64_t)r->owner - 2;
}

int store_space_used(uint32_t space) {
    require_store();
    return ostore_record(&st, rec_of(space)) != NULL;
}

uint64_t store_space_count(void) {
    require_store();
    struct ostore_stats s;
    ostore_stats(&st, &s);
    return s.objects;
}

uint32_t store_space_end(void) {
    require_store();
    struct ostore_stats s;
    ostore_stats(&st, &s);
    return (uint32_t)(s.records - 2);
}

int store_space_listed(uint32_t space) {
    require_store();
    const struct ostore_record* r = space_record(space, "store: space_listed of no such space");
    return (r->flags & OSTORE_REC_LISTED) != 0;
}

int64_t store_space_born(uint32_t space) {
    locked();
    require_store();
    if (tx_open) {
        bedrock_die("store: a birth inside a transaction");
    }
    int64_t e = ostore_born(&st, rec_of(space));
    if (e == OSTORE_E_FULL && grown()) {
        e = ostore_born(&st, rec_of(space));
    }
    if (e == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (e < 0) {
        bedrock_die("store: space_born of a space that is not new");
    }
    st_births++;
    return 0;
}

int store_commit_room(uint32_t births, uint32_t deletes) {
    locked();
    uint64_t marks = births * OSTORE_OWED(1) + deletes * OSTORE_OWED_DELETE;
    if (!marks || st.free_pages >= OSTORE_FLOOR + st.owed + st.promised + marks)
        return 1;
    return grown() && st.free_pages >= OSTORE_FLOOR + st.owed + st.promised + marks;
}

int64_t store_space_delete(uint32_t space) {
    locked();
    require_store();
    if (tx_open)
        bedrock_die("store: a delete inside a transaction");
    uint64_t start = bedrock_now_ns();
    int64_t  e = ostore_delete(&st, rec_of(space));
    if (e == OSTORE_E_FULL && grown()) {
        e = ostore_delete(&st, rec_of(space));
    }
    if (e == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (e < 0) {
        bedrock_die("store: a delete the core refused");
    }
    unlink_start_ns = start;
    return 0;
}

int64_t store_step(void) {
    locked();
    require_store();
    if (tx_open) {
        bedrock_die("store: a step inside a transaction");
    }
    uint64_t start = bedrock_now_ns();
    int      r = ostore_step(&st);
    if (r == OSTORE_E_FULL && grown()) {
        start = bedrock_now_ns();
        r = ostore_step(&st);
    }
    if (r > 0) {
        uint64_t ns = bedrock_now_ns() - start;
        step_ns += ns;
        if (ns > step_max_ns)
            step_max_ns = ns;
    }
    if (r == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (r < 0) {
        bedrock_die("store: a step the core refused");
    }
    st_steps += (uint64_t)r;
    return r;
}

uint64_t store_dying(void) {
    require_store();
    struct ostore_stats s;
    ostore_stats(&st, &s);
    return s.dying;
}

int store_space_room(const uint64_t* ids, uint32_t n, uint32_t owned) {
    locked();
    require_store();
    for (uint32_t i = 0; i < n; i++) {
        if ((ids[2 * i] == 0 && ids[2 * i + 1] == 0) || ostore_find(&st, ids + 2 * i) >= 0) {
            bedrock_die("store: space_room arguments not checked by the caller");
        }
    }
    if (owned > n) {
        bedrock_die("store: space_room arguments not checked by the caller");
    }
    return ostore_room(&st, ids, n, owned) || (grown() && ostore_room(&st, ids, n, owned));
}

int64_t store_space_fork(uint32_t parent, const uint64_t id[2]) {
    locked();
    require_store();
    (void)space_record(parent, "store: space_fork arguments not checked by the caller");
    if (id[0] == 0 && id[1] == 0) {
        bedrock_die("store: space_fork arguments not checked by the caller");
    }
    int64_t rec = ostore_clone(&st, rec_of(parent), id, 1);
    if (rec == OSTORE_E_FULL && grown()) {
        rec = ostore_clone(&st, rec_of(parent), id, 1);
    }
    if (rec == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (rec < 0) {
        bedrock_die("store: space_fork of an id the store has");
    }
    return rec - 2;
}

/* One pair per touched level-two group and one per level above it.
 * The Space limit is four groups. A taller on-disk object can still
 * name the same prefix. One record promise covers every pending block. */
static int path_room(struct store_space_state* state, uint32_t groups, uint32_t height) {
    uint32_t nodes = groups && height > 1 ? groups + height - 2 : 0;
    uint32_t had = state->paths;
    if (nodes > sizeof state->path / sizeof state->path[0])
        bedrock_die("store: a working path past the Space limit");
    if (nodes > had || (groups && !state->groups)) {
        uint64_t credit = state->groups ? 0 : OSTORE_OWED(1);
        if (!ostore_reserve_work(&st, state->path + had, nodes - had, credit))
            return 0;
    } else if (nodes < had || (!groups && state->groups)) {
        ostore_return_work(&st, state->path + nodes, had - nodes, groups ? 0 : OSTORE_OWED(1));
    }
    state->paths = nodes;
    state->groups = groups;
    return 1;
}

bool store_paths(uint32_t space, uint32_t groups) {
    locked();
    struct store_space_state* state = store_space_state(space);
    uint32_t height = (uint32_t)space_record(space, "store: no Space for work")->height;
    return path_room(state, groups, height) || (grown() && path_room(state, groups, height));
}

uint64_t store_available(void) {
    uint64_t held = st.reserve + st.owed + st.promised;
    return st.free_pages < held ? 0 : st.free_pages - held;
}

/* Reuse returned entries before admitting another host page. */
static struct store_edit* edit_take(void) {
    if (returned) {
        struct store_edit* edit = returned;
        returned = edit->next;
        return edit;
    }
    if (edit_count == edit_limit)
        return NULL;
    uint64_t end = (uint64_t)(edit_count + 1) * sizeof *edits;
    if (end > edit_backed) {
        uint64_t page = room_page();
        if (!ostore_host_room(page))
            return NULL;
        ostore_host_back((uint8_t*)edits + edit_backed, page);
        edit_backed += page;
    }
    return &edits[edit_count++];
}

/* At most OSTORE_TX_BLOCKS_MAX entries in one Space. */
static struct store_edit** edit_at(struct store_space_state* state, uint32_t index) {
    struct store_edit** at = &state->edits;
    for (uint32_t i = 0; *at && (*at)->index < index; i++) {
        if (i == OSTORE_TX_BLOCKS_MAX)
            bedrock_die("store: invalid working list");
        at = &(*at)->next;
    }
    return at;
}

struct store_edit* store_edit(uint32_t space, uint32_t index) {
    struct store_edit* e = *edit_at(store_space_state(space), index);
    return e && e->index == index ? e : NULL;
}

int64_t store_admit(uint32_t space, uint32_t index, uint32_t groups) {
    locked();
    struct store_space_state* state = store_space_state(space);
    struct store_edit**       at = edit_at(state, index);
    bool                      fresh = !*at || (*at)->index != index;
    struct store_edit*        e = fresh ? edit_take() : *at;
    if (!e)
        return SYS_E_FULL;
    if (fresh)
        *e = (struct store_edit){ .index = index, .next = *at };
    if (e->prepared) {
        if (!ostore_resume(&st, &e->work, &e->pair))
            return SYS_E_IO;
        return 0;
    }
    if (!ostore_reserve_work(&st, &e->pair, 1, OSTORE_RUN_PAGES)
        && !(grown() && ostore_reserve_work(&st, &e->pair, 1, OSTORE_RUN_PAGES)))
        goto fail;
    if (!store_paths(space, groups)) {
        ostore_return_work(&st, &e->pair, 1, OSTORE_RUN_PAGES);
        goto fail;
    }
    if (fresh)
        *at = e;
    else
        ostore_abandon(&st, &e->work);
    return 0;
fail:
    if (fresh) {
        e->next = returned;
        returned = e;
    }
    return SYS_E_DISK_FULL;
}

void store_forget(uint32_t space, struct store_edit* e) {
    struct store_edit** at = edit_at(store_space_state(space), e->index);
    if (*at != e)
        bedrock_die("store: edit not found");
    if (e->work.rec)
        ostore_abandon(&st, &e->work);
    if (e->pair.page[0])
        ostore_return_work(&st, &e->pair, 1, OSTORE_RUN_PAGES);
    *at = e->next;
    e->next = returned;
    returned = e;
}

int64_t store_stage(uint32_t space, struct store_edit* e, const uint8_t* src) {
    locked();
    return ostore_stage(&st, &e->work, rec_of(space), e->index, src, &e->pair, e->prepared);
}

int64_t store_reload(struct store_edit* e, uint8_t* dst, struct ostore_block* node) {
    locked();
    return ostore_reload(&st, &e->work, dst, node);
}

int64_t store_space_grow(uint32_t space, uint64_t blocks, uint32_t flags) {
    locked();
    require_store();
    const struct ostore_record* r = space_record(
        space, "store: space_grow arguments not checked by the caller");
    if (blocks == 0) {
        bedrock_die("store: space_grow arguments not checked by the caller");
    }
    if (r->size / STORE_PAGES > SYS_SPACE_BLOCKS_MAX
        || blocks > SYS_SPACE_BLOCKS_MAX - r->size / STORE_PAGES)
    {
        return SYS_E_FULL;
    }
    struct store_space_state* state = store_space_state(space);
    uint32_t                  height = (uint32_t)r->height;
    uint32_t                  to = blocks + r->size / STORE_PAGES > STORE_PAGES ? 3 : 2;
    if (state->groups && height < to && !path_room(state, state->groups, to)
        && !(grown() && path_room(state, state->groups, to)))
        return flags & SYS_REPORT_DISK_FULL ? SYS_E_DISK_FULL : SYS_E_FULL;
    int64_t size = ostore_grow(&st, rec_of(space), blocks * STORE_PAGES);
    if (size == OSTORE_E_FULL && grown()) {
        size = ostore_grow(&st, rec_of(space), blocks * STORE_PAGES);
    }
    if (size == OSTORE_E_FULL) {
        (void)path_room(state, state->groups, height);
        return flags & SYS_REPORT_DISK_FULL ? SYS_E_DISK_FULL : SYS_E_FULL;
    }
    if (size < 0) {
        bedrock_die("store: a grow the core refused");
    }
    return size / STORE_PAGES;
}

void store_space_info(
    uint32_t space, uint64_t id[2], uint64_t* blocks, uint64_t* generation, uint64_t* flags) {
    require_store();
    const struct ostore_record* r = space_record(space, "store: space_info of no such space");
    id[0] = r->id[0];
    id[1] = r->id[1];
    *blocks = r->size / STORE_PAGES;
    *generation = r->generation;
    *flags = ((r->flags & OSTORE_REC_SYNCED) != 0 ? SYS_SPACE_SYNCED : 0)
           | ((r->flags & OSTORE_REC_PRIVATE) != 0 ? SYS_SPACE_PRIVATE : 0)
           | ((r->flags & OSTORE_REC_CELL) != 0 ? SYS_SPACE_DELETABLE : 0)
           | ((r->flags & OSTORE_REC_NEW) != 0 ? SYS_SPACE_NEW : 0)
           | ((r->flags & OSTORE_REC_DELETING) != 0 ? SYS_SPACE_DELETING : 0);
}

/* ---- Blocks ----------------------------------------------------------- */

static void say_block(uint32_t space, uint32_t index) {
    print_str(BEDROCK_STDERR, "bedrock: store: space ");
    print_u64(BEDROCK_STDERR, space);
    print_str(BEDROCK_STDERR, " block ");
    print_u64(BEDROCK_STDERR, index);
}

int64_t store_pin(
    uint32_t space, uint32_t index, struct ostore_pin* pin, struct ostore_hold* words) {
    locked();
    int64_t e = ostore_pin(&st, rec_of(space), index, pin, words, OSTORE_PIN_WORDS_MAX);
    if (e && e != OSTORE_E_IO)
        bedrock_die("store: invalid snapshot position or insufficient pin storage");
    return e ? SYS_E_IO : 0;
}

int64_t store_pin_read(const struct ostore_pin* pin, uint8_t* dst, struct ostore_block* node) {
    locked();
    return ostore_pin_read(&st, pin, dst, node);
}

void store_unpin(struct ostore_pin* pin) {
    locked();
    ostore_unpin(&st, pin);
}

int64_t store_block_read(uint32_t space, uint32_t index, uint8_t* dst, struct ostore_block* node) {
    locked();
    require_store();
    int64_t e = ostore_block_read(&st, rec_of(space), index, dst, node);
    if (e == 0) {
        return 0;
    }
    if (e != OSTORE_E_IO) {
        bedrock_die("store: block_read arguments not checked by the caller");
    }
    say_block(space, index);
    print_str(BEDROCK_STDERR, " cannot be read here\n");
    return -1;
}

void store_zero_node(struct ostore_block* node) {
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        memcpy(node->hash[i], zero_hash, SHA256_SIZE);
        node->place[i] = 0;
    }
}

void store_node_pages(const struct ostore_block* node, uint64_t pages[STORE_PAGES / 64]) {
    memset(pages, 0, STORE_PAGES / 8);
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        if (memcmp(node->hash[i], zero_hash, SHA256_SIZE) != 0) {
            pages[i / 64] |= SYS_U64(1) << (i % 64);
        }
    }
}

int64_t store_block_pages(uint32_t space, uint32_t index, uint64_t pages[STORE_PAGES / 64]) {
    locked();
    require_store();
    int64_t e = ostore_block_pages(&st, rec_of(space), index, pages);
    if (e == OSTORE_E_IO) {
        memset(pages, 0xff, STORE_PAGES / 8); /* reported; the load will refuse it */
    } else if (e < 0) {
        bedrock_die("store: block_pages arguments not checked by the caller");
    }
    return e < 0 ? SYS_E_IO : 0;
}

/* ---- Transactions ----------------------------------------------------- */

static void tx_started(void) {
    tx_open = 1;
    tx_start_ns = bedrock_now_ns();
    tx_blocks = 0;
    tx_hashed = 0;
    tx_first = 0;
    ostore_stats(&st, &tx_before);
}

/* Verify every spilled leaf before a single path, charge or reservation
 * changes. Then hand the existing allocator its own ranges back. */
int64_t store_publish(const uint32_t* spaces, uint32_t n, uint32_t blocks) {
    locked();
    struct ostore_tx_size size = { .blocks = blocks };
    for (uint32_t i = 0; i < n; i++) {
        struct store_space_state* state = store_space_state(spaces[i]);
        if (!state->groups)
            continue;
        size.records++;
        size.nodes += state->paths;
        uint32_t left = state->dirty;
        for (struct store_edit* e = state->edits; e; e = e->next) {
            if (!left--)
                bedrock_die("store: too many edits");
            if (e->work.rec) {
                if (ostore_check_work(&st, &e->work) < 0)
                    return SYS_E_IO;
            } else {
                size.nodes++;
                size.data++;
            }
        }
        if (left)
            bedrock_die("store: missing edits");
    }
    for (uint32_t i = 0; i < n; i++) {
        struct store_space_state* state = store_space_state(spaces[i]);
        if (!state->groups)
            continue;
        ostore_use_work(&st, state->path, state->paths, OSTORE_OWED(1));
        state->paths = state->groups = 0;
        struct store_edit* e = state->edits;
        for (uint32_t j = 0; j < state->dirty; j++, e = e->next)
            if (!e->work.rec)
                ostore_use_work(&st, &e->pair, 1, OSTORE_RUN_PAGES);
    }
    ostore_tx_reserved(&st, size);
    tx_started();
    return 0;
}

void store_adopt(struct store_edit* e) {
    locked();
    if (!tx_open || ostore_tx_adopt(&st, &e->work) < 0)
        bedrock_die("store: working leaf lost after verification");
    tx_blocks++;
}

int64_t store_tx_begin(struct ostore_tx_size size) {
    locked();
    require_store();
    if (tx_open)
        bedrock_die("store: a transaction begun inside another");
    int64_t e = ostore_tx_begin(&st, size);
    if (e == OSTORE_E_FULL && grown()) {
        e = ostore_tx_begin(&st, size);
    }
    if (e == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (e < 0) {
        bedrock_die("store: a transaction the core refused");
    }
    tx_started();
    return 0;
}

/* Whether two pages differ. Every byte is looked at, no early return, so
 * that the loop vectorizes: Bedrock is built with SIMD, and its memcmp is a
 * byte loop. */
static bool page_differs(const uint8_t* a, const uint8_t* b) {
    uint8_t d = 0;
    for (uint32_t i = 0; i < SYS_PAGE_SIZE; i++) {
        d |= (uint8_t)(a[i] ^ b[i]);
    }
    return d != 0;
}

/* The pages that may have changed (docs/revisions.md 3), a bit each: those
 * held has a bit for, or every page without it, and of those the ones that
 * differ from the shadow, or every one without it. A page that is its
 * shadow's is the node's, and a page held has no bit for is zero in both. */
static void tx_changed(
    const uint8_t*  src,
    const uint8_t*  shadow,
    const uint64_t* held,
    uint64_t        changed[STORE_PAGES / 64]) {
    memset(changed, 0, STORE_PAGES / 8);
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        uint64_t off = (uint64_t)i * SYS_PAGE_SIZE;
        if (held != NULL && ((held[i / 64] >> (i % 64)) & 1) == 0) {
            continue;
        }
        if (shadow != NULL && !page_differs(src + off, shadow + off)) {
            continue;
        }
        changed[i / 64] |= SYS_U64(1) << (i % 64);
    }
}

/* The first block of the transaction that stored something, for the line:
 * where its node or its extent went, and the lowest of its pages written,
 * a place a page did not have before. */
static void tx_name_first(uint32_t space, uint32_t index, const struct ostore_block* node) {
    struct ostore_ptr last;
    ostore_tx_last(&st, &last);
    if (tx_first || last.place[0] == 0) {
        return;
    }
    tx_first = 1;
    tx_first_space = space;
    tx_first_index = index;
    tx_first_ptr = last;
    tx_first_page = 0;
    for (uint32_t i = 0; i < STORE_PAGES; i++) {
        uint64_t p = node->place[i];
        if (p != 0 && p != tx_old_place[i] && (tx_first_page == 0 || p < tx_first_page)) {
            tx_first_page = p;
        }
    }
}

void store_tx_discard(uint32_t space, uint32_t index) {
    locked();
    if (!tx_open || ostore_tx_write(&st, rec_of(space), index, NULL, NULL, NULL) < 0)
        bedrock_die("store: discard outside its admitted transaction");
    tx_blocks++;
}

void store_tx_write(
    uint32_t             space,
    uint32_t             index,
    const uint8_t*       src,
    struct ostore_block* node,
    const uint8_t*       shadow,
    const uint64_t*      held) {
    locked();
    require_store();
    if (!tx_open) {
        bedrock_die("store: a write outside a transaction");
    }
    uint64_t        changed[STORE_PAGES / 64];
    const uint64_t* says = NULL; /* every page hashed */
    if (shadow != NULL || held != NULL) {
        tx_changed(src, shadow, held, changed);
        says = changed;
    }
    if (shadow != NULL) {
        st_shadowed++;
    } else {
        tx_hashed++;
    }
    if (!tx_first) {
        memcpy(tx_old_place, node->place, sizeof tx_old_place);
    }
    if (ostore_tx_write(&st, rec_of(space), index, src, says, node) < 0) {
        bedrock_die("store: tx_write arguments not checked by the caller");
    }
    tx_blocks++;
    tx_name_first(space, index, node);
}

/* The commit's line, built here and written once: a write to the console
 * is an exit to the host, and the line in two dozen writes was 250 us of
 * every commit of tests/pages, under the lock (docs/measurements/
 * store-v3.md). Bound: each append stops at the buffer's end. */
struct line {
    char     buf[256];
    uint32_t n;
};

static void line_str(struct line* l, const char* s) {
    for (; *s != 0 && l->n < sizeof l->buf; s++) {
        l->buf[l->n++] = *s;
    }
}

static void line_u64(struct line* l, uint64_t v) {
    char     d[20]; /* 2^64 - 1 has 20 digits */
    uint32_t i = sizeof d;
    do {
        d[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0 && i > 0);
    for (; i < sizeof d && l->n < sizeof l->buf; i++) {
        l->buf[l->n++] = d[i];
    }
}

/* What the commit wrote and where its first block that stored something
 * went, which tools/corrupt.sh takes (docs/store.md). */
static void tx_say(uint64_t generation) {
    struct ostore_stats s;
    struct line         l = { .n = 0 };
    ostore_stats(&st, &s);
    uint64_t data = s.data_pages - tx_before.data_pages;
    uint64_t nodes = s.node_pages - tx_before.node_pages;
    line_str(&l, "bedrock: commit ");
    line_u64(&l, generation);
    line_str(&l, ": ");
    line_u64(&l, tx_blocks);
    line_str(&l, tx_blocks == 1 ? " block, " : " blocks, ");
    line_u64(&l, data);
    line_str(&l, data == 1 ? " page and " : " pages and ");
    line_u64(&l, nodes);
    line_str(&l, nodes == 1 ? " page of nodes, " : " pages of nodes, ");
    line_u64(&l, (data + nodes) * SYS_PAGE_SIZE);
    line_str(&l, " bytes, in ");
    line_u64(&l, (bedrock_now_ns() - tx_start_ns) / 1000u);
    line_str(&l, " us");
    if (tx_hashed != 0) { /* the pool had no unit for a shadow, or the caller has none */
        line_str(&l, ", ");
        line_u64(&l, tx_hashed);
        line_str(&l, " hashed without a shadow");
    }
    if (tx_first) {
        line_str(&l, "; space ");
        line_u64(&l, tx_first_space);
        line_str(&l, " block ");
        line_u64(&l, tx_first_index);
        uint64_t p0 = tx_first_ptr.place[0] & OSTORE_PLACE_PAGE;
        if (tx_first_ptr.place[0] >> 60 == OSTORE_FORM_WHOLE) {
            line_str(&l, " whole at page ");
            line_u64(&l, p0);
        } else {
            line_str(&l, ": node at page ");
            line_u64(&l, p0);
            line_str(&l, " and ");
            line_u64(&l, tx_first_ptr.place[1] & OSTORE_PLACE_PAGE);
            if (tx_first_page != 0) {
                line_str(&l, ", pages from ");
                line_u64(&l, tx_first_page);
            }
        }
    }
    line_str(&l, "\n");
    if (write_record(BEDROCK_STDERR, l.buf, l.n) < 0) {
        bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
    }
}

int64_t store_tx_end(void) {
    locked();
    require_store();
    if (!tx_open) {
        struct ostore_stats s;
        ostore_stats(&st, &s);
        return (int64_t)s.generation;
    }
    int64_t generation = ostore_tx_end(&st);
    tx_open = 0;
    if (tx_blocks != 0) {
        tx_say((uint64_t)generation);
    }
    return generation;
}

void store_report(void) {
    if (!device) {
        return;
    }
    struct ostore_stats s;
    ostore_stats(&st, &s);
    if (edit_backed || st.temporary_pages || st.promised) {
        print_str(BEDROCK_STDERR, "bedrock: store pages: ");
        print_u64(BEDROCK_STDERR, st.temporary_pages);
        print_str(BEDROCK_STDERR, " temporary, ");
        print_u64(BEDROCK_STDERR, st.promised);
        print_str(BEDROCK_STDERR, " promised, ");
        print_u64(BEDROCK_STDERR, st.next_pages + st.prior_pages);
        print_str(BEDROCK_STDERR, " pending release, ");
        print_u64(BEDROCK_STDERR, store_available());
        print_str(BEDROCK_STDERR, " available, edit RAM bytes ");
        print_u64(BEDROCK_STDERR, edit_backed);
        print_str(BEDROCK_STDERR, ", edit high water ");
        print_u64(BEDROCK_STDERR, edit_count);
        print_str(BEDROCK_STDERR, " of ");
        print_u64(BEDROCK_STDERR, edit_limit);
        print_str(BEDROCK_STDERR, "\n");
    }
    if (s.commits == 0 && st_births == 0 && st_steps == 0 && s.dying == 0) {
        return;
    }
    if (st_steps) {
        print_str(BEDROCK_STDERR, "bedrock: store walk: mean ");
        print_u64(BEDROCK_STDERR, step_ns / st_steps);
        print_str(BEDROCK_STDERR, " ns, longest ");
        print_u64(BEDROCK_STDERR, step_max_ns);
        print_str(BEDROCK_STDERR, " ns");
        if (reclaimed_ns) {
            print_str(BEDROCK_STDERR, ", last unlink to free pages ");
            print_u64(BEDROCK_STDERR, reclaimed_ns / 1000);
            print_str(BEDROCK_STDERR, " us");
        }
        print_str(BEDROCK_STDERR, "\n");
    }
    print_str(BEDROCK_STDERR, "bedrock: store: ");
    print_u64(BEDROCK_STDERR, s.commits);
    print_str(BEDROCK_STDERR, " commits: ");
    print_u64(BEDROCK_STDERR, s.whole);
    print_str(BEDROCK_STDERR, " blocks written whole, ");
    print_u64(BEDROCK_STDERR, s.nodes);
    print_str(BEDROCK_STDERR, " nodes in ");
    print_u64(BEDROCK_STDERR, s.node_pages);
    print_str(BEDROCK_STDERR, " pages, ");
    print_u64(BEDROCK_STDERR, s.data_pages);
    print_str(BEDROCK_STDERR, " pages of data, ");
    print_u64(BEDROCK_STDERR, s.folds);
    print_str(BEDROCK_STDERR, " folds, ");
    print_u64(BEDROCK_STDERR, st_shadowed);
    print_str(BEDROCK_STDERR, " blocks diffed by their shadow; ");
    print_u64(BEDROCK_STDERR, s.flushes);
    print_str(BEDROCK_STDERR, " flushes, ");
    print_u64(BEDROCK_STDERR, s.free_pages);
    print_str(BEDROCK_STDERR, " pages free; ");
    print_u64(BEDROCK_STDERR, st_births);
    print_str(BEDROCK_STDERR, " new spaces born, ");
    print_u64(BEDROCK_STDERR, st_steps);
    print_str(BEDROCK_STDERR, " steps of the walk, ");
    print_u64(BEDROCK_STDERR, s.dying);
    print_str(
        BEDROCK_STDERR,
        s.dying == 1 ? " record on the dying list\n" : " records on the dying list\n");
}
