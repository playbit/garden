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
#define FLUSH_WRITING 1                  /* begun: the core's flush is the writing thread's */
#define FLUSH_WRITTEN 2                  /* on the drive; the end is to come */
static volatile uint32_t flush_state;    /* a futex: store_flush sleeps on it while WRITING */
static uint64_t          flushed;        /* the generation on the drive */
static uint64_t          st_peak_blocks; /* most blocks in one transaction */
static uint64_t          st_shadowed;    /* the run's blocks a shadow told apart */
static uint64_t          st_steps;       /* steps of the walk that did something */
static uint64_t          st_births;      /* new spaces a commit named */

/* Time productive walk steps under the lock, and the last unlink through
 * the flush that frees the last pages. Report once at shutdown. */
static uint64_t step_ns, step_max_ns;
static uint64_t unlink_start_ns, reclaimed_ns;

/* The volume a new store is formatted with, 8 GiB, or the largest the
 * device holds when that is smaller. Its initial tables take up to 1 MiB. */
#ifdef BEDROCK_RING_TEST
    #define STORE_FIRST_PAGES OSTORE_DEVICE_MIN
struct ostore* store_test(void) {
    return &st;
}
#else
    #define STORE_FIRST_PAGES (UINT64_C(1) << 21)
#endif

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
    store_space_state(space)->write_wait = 0;
    store_space_state(space)->refusal = 0;
    if (++store_space_state(space)->incarnation == 0)
        bedrock_die("store: invalid space incarnation");
}

/* A delivery can take a message and drop a refused Space, reentering
 * the store. Finish the walk step or the whole admitted publication
 * before delivering SPACES. */
static bool notify_replicator;

/* One device, one raw reader. Keep observations here so neither an
 * owner nor a peer can supply a clock value in an ACK. */
static uint64_t relief = 1, expired;
static bool     disk_armed;

void store_refused(uint32_t space) {
    /* A second checked failure must not hide relief while the first
     * ACK or SPACES is in flight. Consume the mismatch on comparison. */
    struct store_space_state* state = store_space_state(space);
    if (bedrock_replicator_cell && state->refusal <= expired)
        state->refusal = relief;
}

void store_refund(void) {
    if (++relief == 0)
        bedrock_die("store: admission clock exhausted");
    if (disk_armed) {
        disk_armed = false;
        bedrock_replicator_cell->spaces = SPACES_PENDING;
        notify_replicator = true;
    }
}

/* A returned range can make the second node copy fit even if
 * resuming the write replaces every freed page with a credit. */
static void returned_runs(uint64_t before) {
    if (st.free_pages > before)
        store_refund();
}

void store_notify(void) {
    if (notify_replicator) {
        notify_replicator = false;
        cell_deliver(bedrock_replicator_cell);
    }
}

/* The first visible change after page zero consumes the arm. Membership
 * uses the flags after birth and before unlink (which clears NEW). */
static void spaces_changed(uint64_t flags) {
    struct cell* c = bedrock_replicator_cell;
    if (c && c->spaces == SPACES_ARMED
        && !(flags & (OSTORE_REC_PRIVATE | OSTORE_REC_NEW | OSTORE_REC_DELETING)))
    {
        c->spaces = SPACES_PENDING;
        notify_replicator = true;
    }
}

/* A role can be reassigned to a different cell slot. Cancel all its
 * outstanding waits without walking the collection on every exit. */
static uint32_t replicator_generation = 1;

void store_replicator_end(void) {
    notify_replicator = false;
    disk_armed = false;
    expired = relief;
    store_refund(); /* invalidate outstanding observations in constant time */
    if (++replicator_generation == 0) {
        uint32_t end = store_space_end();
        for (uint32_t i = 0; i < end; i++)
            store_space_state(i)->write_wait = 0;
        replicator_generation = 1;
    }
}

void store_wait_write(uint32_t space, bool busy) {
    store_space_state(space)->write_wait = busy ? replicator_generation : 0;
}

void ostore_host_unlinked(void* dev, uint64_t rec, uint64_t old_flags) {
    if (rec < 2 || rec >= st.table.head->count)
        bedrock_die("store: invalid unlinked record");
    store_space_expire((uint32_t)(rec - 2));
    spaces_changed(old_flags);
    (void)dev;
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
    if (st.tx_open) {
        bedrock_die("store: flush inside a transaction");
    }
    if (flush_state != FLUSH_IDLE) {
        bedrock_die("store: a flush begun while another is not ended");
    }
    uint64_t free = st.free_pages, owed = st.owed;
    uint64_t generation = ostore_flush_begin(&st);
    if (generation && free - st.free_pages < owed)
        store_refund();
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

/* Under the lock, every transaction up to the flush's generation is
 * durable. Earlier releases still pinned stay temporary until unpinned.
 * Releases since begin stay pending because this flush may reach them. */
uint64_t store_flush_end(void) {
    locked();
    if (__atomic_load_n(&flush_state, __ATOMIC_ACQUIRE) != FLUSH_WRITTEN) {
        bedrock_die("store: a flush ended that was not written");
    }
    uint64_t free = st.free_pages;
    flushed = ostore_flush_end(&st);
    returned_runs(free);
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
    bool     format_empty;
    device = host_store_open(path, hwcap, &size, &format_empty);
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
        if (!format_empty)
            bedrock_die("store: refusing to format an empty SD store");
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

/* A pair can fail on a mostly free volume. Only a refused page or
 * placement request can ask to grow, between flushes. */
static bool grow(void) {
    locked();
    if (st.tx_open || store_flush_target() != flushed || 2 * st.pages > st.largest)
        return false;
    uint64_t start_ns = bedrock_now_ns();
    int64_t  e = ostore_expand(&st, 2 * st.pages);
    if (e == OSTORE_E_FULL) {
        print_str(BEDROCK_STDERR, "bedrock: store: no memory for the tables of a volume of ");
        print_u64(BEDROCK_STDERR, 2 * st.pages);
        print_str(BEDROCK_STDERR, " pages: the volume stays\n");
        return false;
    }
    if (e < 0) {
        bedrock_die("store: a growth the core refused");
    }
    store_refund();
    print_str(BEDROCK_STDERR, "bedrock: store: the volume grown to ");
    print_u64(BEDROCK_STDERR, st.pages);
    print_str(BEDROCK_STDERR, " pages, ");
    print_u64(BEDROCK_STDERR, st.free_pages);
    print_str(BEDROCK_STDERR, " free, in ");
    print_u64(BEDROCK_STDERR, (bedrock_now_ns() - start_ns) / 1000u);
    print_str(BEDROCK_STDERR, " us\n");
    return true;
}

/* Drain both the in-flight flush and newer debt, retry the actual
 * request, then double at most once. Direct writers retain the lock. */
static bool retry_locked(struct store_pressure* p) {
    locked();
    if (st.tx_open || p->grew)
        return false;
    if (store_flush_target() != flushed) {
        if (p->flushed)
            return false;
        (void)bedrock_flush();
        p->flushed = true;
        return true;
    }
    p->grew = grow();
    return p->grew;
}

/* Only whole cell operations may drop the lock. Retry after each
 * productive batch, at most 16 batches of 64 walk steps. The last
 * flush and growth run locked so no new debt can intervene. */
bool store_recover(struct store_pressure* p) {
    locked();
    if (st.tx_open || p->grew)
        return false;
    if (!p->waited && store_flush_target() != flushed) {
        p->waited = true;
        (void)bedrock_flush_wait();
        return true;
    }
    if (p->batches < 16 && store_dying()) {
        p->batches++;
        if (!bedrock_reclaim_batch(&p->idle))
            p->batches = 16;
        /* Even an idle scan may have unlocked. Recheck before growing. */
        return true;
    }
    return retry_locked(p);
}

/* ---- Spaces ----------------------------------------------------------- */

/* A space's record: records 0 and 1 are the store's own. */
static uint64_t rec_of(uint32_t space) {
    return (uint64_t)space + 2;
}

/* The object may be gone and another opened before the scan. Only
 * observing zero holds consumes the wait, not posting the notice. */
void store_space_unheld(uint32_t space) {
    if (store_space_state(space)->write_wait == replicator_generation)
        spaces_changed(st.table.rec[rec_of(space)].flags);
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

int64_t store_arm_disk(const uint64_t id[2]) {
    locked();
    if (!(id[0] | id[1])) {
        disk_armed = false;
        return 0;
    }
    int64_t space = store_space_lookup(id);
    if (space < 0
        || (st.table.rec[rec_of((uint32_t)space)].flags
            & (OSTORE_REC_PRIVATE | OSTORE_REC_NEW | OSTORE_REC_DELETING)))
        return SYS_E_INVALID;
    struct store_space_state* state = store_space_state((uint32_t)space);
    if (state->refusal <= expired)
        return SYS_E_INVALID;
    if (state->refusal != relief) {
        state->refusal = 0;
        return 1;
    }
    disk_armed = true;
    return 0;
}

int64_t store_space_find(const uint64_t id[2]) {
    int64_t space = store_space_lookup(id);
    if (space < 0)
        return -1;
    const struct ostore_record* r = space_record((uint32_t)space, "store: bad indexed space");
    /* An anonymous fork needs a capability. An owned NEW Space ends
     * at last close even when its unlink must wait for a flush. */
    if ((r->flags & OSTORE_REC_NEW) && (!r->owner || object_find_space((uint32_t)space) < 0))
        return -1;
    return space;
}

int64_t store_try_create(const uint64_t id[2], uint64_t blocks, uint64_t flags, int64_t owner) {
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
    if (rec == OSTORE_E_DISK_FULL)
        return SYS_E_DISK_FULL;
    if (rec == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (rec == OSTORE_E_INVALID && owner != STORE_NO_OWNER) {
        return SYS_E_INVALID; /* the owner is being deleted */
    }
    if (rec < 0) {
        bedrock_die("store: space_create of an id the store has");
    }
    if (!(oflags & OSTORE_REC_NEW)) {
        spaces_changed(oflags);
        store_notify();
    }
    return rec - 2;
}

int64_t store_space_create(const uint64_t id[2], uint64_t blocks, uint64_t flags, int64_t owner) {
    struct store_pressure p = { 0 };
    int64_t               r;
    do {
        r = store_try_create(id, blocks, flags, owner);
    } while (r == SYS_E_DISK_FULL && retry_locked(&p));
    return r == SYS_E_DISK_FULL ? SYS_E_FULL : r;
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
    if (st.tx_open) {
        bedrock_die("store: a birth inside a transaction");
    }
    struct store_pressure p = { 0 };
    int64_t               e;
    do {
        e = ostore_born(&st, rec_of(space));
    } while (e == OSTORE_E_FULL && retry_locked(&p));
    if (e == OSTORE_E_FULL) {
        return SYS_E_FULL;
    }
    if (e < 0) {
        bedrock_die("store: space_born of a space that is not new");
    }
    spaces_changed(st.table.rec[rec_of(space)].flags);
    st_births++;
    return 0;
}

int store_commit_room(uint32_t births, uint32_t deletes) {
    locked();
    uint64_t marks = births * OSTORE_OWED(1) + deletes * OSTORE_OWED_DELETE;
    return st.free_pages >= OSTORE_FLOOR + st.owed + st.promised + marks;
}

bool store_start_room(uint32_t births) {
    struct store_pressure p = { 0 };
    while (!store_commit_room(births, 0)) {
        if (!retry_locked(&p))
            return false;
    }
    return true;
}

int64_t store_space_delete(uint32_t space) {
    locked();
    require_store();
    if (st.tx_open)
        bedrock_die("store: a delete inside a transaction");
    /* Never flush here or in store_step. COMMITTED delivery can drop
     * another Space and advance the walk past this unheld record.
     * On a pending flush, label_space rechecks the id and last close
     * leaves the record for the walk after the flush. */
    uint64_t start = bedrock_now_ns();
    int64_t  e = ostore_delete(&st, rec_of(space));
    if (e == OSTORE_E_FULL && grow())
        e = ostore_delete(&st, rec_of(space));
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
    if (st.tx_open) {
        bedrock_die("store: a step inside a transaction");
    }
    uint64_t start = bedrock_now_ns();
    int      r = ostore_step(&st);
    if (r == OSTORE_E_FULL && grow()) {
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
    store_notify();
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
    struct store_pressure p = { 0 };
    int                   r;
    do {
        r = ostore_room(&st, ids, n, owned);
    } while (r == OSTORE_E_DISK_FULL && retry_locked(&p));
    return r == 0;
}

int64_t store_space_fork(uint32_t parent, const uint64_t id[2]) {
    locked();
    require_store();
    (void)space_record(parent, "store: space_fork arguments not checked by the caller");
    if (id[0] == 0 && id[1] == 0) {
        bedrock_die("store: space_fork arguments not checked by the caller");
    }
    struct store_pressure p = { 0 };
    int64_t               rec;
    do {
        rec = ostore_clone(&st, rec_of(parent), id, 1);
    } while (rec == OSTORE_E_DISK_FULL && retry_locked(&p));
    if (rec == OSTORE_E_FULL || rec == OSTORE_E_DISK_FULL) {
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
    if (groups > 4 || nodes > sizeof state->path / sizeof state->path[0])
        bedrock_die("store: a working path past the Space limit");
    if (nodes > had || (groups && !state->groups)) {
        uint64_t credit = state->groups ? 0 : OSTORE_OWED(1);
        if (!ostore_reserve_work(&st, state->path + had, nodes - had, credit))
            return 0;
    } else if (nodes < had || (!groups && state->groups)) {
        ostore_return_work(&st, state->path + nodes, had - nodes, groups ? 0 : OSTORE_OWED(1));
    }
    state->paths = (uint16_t)nodes;
    state->groups = (uint16_t)groups;
    return 1;
}

bool store_paths(uint32_t space, uint32_t groups) {
    locked();
    struct store_space_state* state = store_space_state(space);
    uint32_t height = (uint32_t)space_record(space, "store: no Space for work")->height;
    return path_room(state, groups, height);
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

/* At most one edit at each lower position, even for direct writes. */
static struct store_edit** edit_at(struct store_space_state* state, uint32_t index) {
    struct store_edit** at = &state->edits;
    for (uint32_t i = 0; *at && (*at)->index < index; i++) {
        if (i >= index || i >= SYS_SPACE_BLOCKS_MAX)
            bedrock_die("store: invalid working list");
        at = &(*at)->next;
    }
    return at;
}

struct store_edit* store_edit(uint32_t space, uint32_t index) {
    struct store_edit* e = *edit_at(store_space_state(space), index);
    return e && e->index == index ? e : NULL;
}

int64_t store_try_admit(uint32_t space, uint32_t index, uint32_t groups) {
    locked();
    struct store_space_state* state = store_space_state(space);
    struct store_edit**       at = edit_at(state, index);
    bool                      fresh = !*at || (*at)->index != index;
    struct store_edit*        e = fresh ? edit_take() : *at;
    if (!e)
        return SYS_E_FULL;
    if (fresh)
        *e = (struct store_edit){ .index = index, .next = *at };
    /* Frozen eviction can leave an ordinary write with a complete
     * promise too. Recover it once, without upgrading future spills. */
    if (e->work.retained[0].pages) {
        uint64_t free = st.free_pages;
        if (!ostore_resume(&st, &e->work, &e->pair, NULL))
            return SYS_E_IO;
        returned_runs(free);
        return 0;
    }
    if (!ostore_reserve_work(&st, &e->pair, 1, OSTORE_RUN_PAGES))
        goto fail;
    if (!store_paths(space, groups)) {
        ostore_return_work(&st, &e->pair, 1, OSTORE_RUN_PAGES);
        goto fail;
    }
    if (fresh) {
        *at = e;
    } else {
        uint64_t free = st.free_pages;
        ostore_abandon(&st, &e->work);
        returned_runs(free);
    }
    return 0;
fail:
    if (fresh) {
        e->next = returned;
        returned = e;
    }
    return SYS_E_DISK_FULL;
}

int64_t store_admit(uint32_t space, uint32_t index, uint32_t groups) {
    struct store_pressure p = { 0 };
    int64_t               r;
    do {
        r = store_try_admit(space, index, groups);
    } while (r == SYS_E_DISK_FULL && retry_locked(&p));
    return r;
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

int64_t store_reload(const struct store_edit* e, uint8_t* dst, struct ostore_block* node) {
    locked();
    return ostore_reload(&st, &e->work, dst, node ? node : &st.scratch);
}

int64_t store_space_grow(uint32_t space, uint64_t blocks) {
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
    if (state->groups && height < to && !path_room(state, state->groups, to))
        return SYS_E_DISK_FULL;
    int64_t size = ostore_grow(&st, rec_of(space), blocks * STORE_PAGES);
    if (size == OSTORE_E_FULL) {
        (void)path_room(state, state->groups, height);
        return SYS_E_DISK_FULL;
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
    uint64_t free = st.free_pages;
    ostore_unpin(&st, pin);
    returned_runs(free);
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
    node->home[0] = node->home[1] = node->check = 0;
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

int64_t store_block_pages(
    uint32_t space, uint32_t index, uint64_t pages[STORE_PAGES / 64], struct ostore_scan* scan) {
    locked();
    require_store();
    int64_t e = ostore_block_pages(&st, rec_of(space), index, pages, scan);
    if (e == OSTORE_E_IO) {
        memset(pages, 0xff, STORE_PAGES / 8); /* reported; the load will refuse it */
    } else if (e < 0) {
        bedrock_die("store: block_pages arguments not checked by the caller");
    }
    return e < 0 ? SYS_E_IO : 0;
}

/* ---- Transactions ----------------------------------------------------- */

static struct ostore_plan plan;
_Static_assert(SYS_TX_SPACES_MAX <= OSTORE_PLAN_ROOTS, "a plan covers every publish handle");

void store_plan_begin(void) {
    locked();
    ostore_plan_begin(&st, &plan);
}

int64_t store_decide(bool publish, uint32_t births, uint32_t deletes) {
    locked();
    uint64_t marks = births * OSTORE_OWED(1) + deletes * OSTORE_OWED_DELETE;
    int64_t  e = ostore_decide(&st, publish, marks);
    if (e == OSTORE_E_IO)
        return SYS_E_IO;
    if (e)
        bedrock_die("store: admitted commit lost its metadata reservation");
    return 0;
}

/* The path writer borrows this Space's pairs through the next Space
 * or transaction end. The store lock excludes changes to the Space. */
void store_tx_space(uint32_t space) {
    locked();
    struct store_space_state* state = store_space_state(space);
    if (!state->groups)
        bedrock_die("store: no path reservation");
    if (!st.tx_open)
        ostore_tx_begin(&st);
    ostore_tx_object(&st, rec_of(space), state->path, state->paths);
    if (!st.plan)
        state->paths = state->groups = 0;
}

int64_t store_adopt(uint32_t index, struct store_edit* e, const struct ostore_block* cached) {
    locked();
    return ostore_tx_adopt(&st, index, &e->work, cached) < 0 ? SYS_E_IO : 0;
}

/* Keep the frame writable. Its node describes the abandoned proposal,
 * so refresh the committed base before the next diff, even on eviction. */
void store_restore(struct store_edit* e, const struct ostore_block* node) {
    locked();
    uint64_t free = st.free_pages;
    if (!ostore_resume(&st, &e->work, &e->pair, node))
        bedrock_die("store: failed to recover a cached reservation");
    returned_runs(free);
    e->refresh = true;
}

void store_consumed(struct store_edit* e) {
    locked();
    ostore_consumed(&st, &e->work);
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
static void changed_pages(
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

int64_t store_tx_discard(uint32_t space, uint32_t index) {
    locked();
    return ostore_tx_discard(&st, rec_of(space), index) < 0 ? SYS_E_IO : 0;
}

int64_t store_stage(
    uint32_t             space,
    uint32_t             index,
    const uint8_t*       src,
    struct ostore_block* node,
    const uint8_t*       shadow,
    const uint64_t*      held,
    struct store_edit*   edit) {
    locked();
    require_store();
    if (!edit || edit->index != index || edit->work.rec)
        bedrock_die("store: invalid write reservation");
    uint64_t        changed[STORE_PAGES / 64];
    const uint64_t* says = NULL; /* every page hashed */
    if (shadow != NULL || held != NULL) {
        changed_pages(src, shadow, held, changed);
        says = changed;
    }
    /* The direct boot and RAM writers run in a transaction. A live
     * frame stages privately before the publisher borrows its paths. */
    if (st.plan)
        bedrock_die("store: encoding inside publication");
    bool retain =
        edit->prepared || (!st.tx_open && object_at(store_space_state(space)->object)->freeze);
    struct ostore_target target = {
        .pair = &edit->pair,
        .work = st.tx_open ? NULL : &edit->work,
        .mode = retain ? OSTORE_RETAIN : OSTORE_SPILL
    };
    int64_t e = ostore_stage(&st, rec_of(space), index, src, says, node, target);
    if (e == OSTORE_E_IO)
        return SYS_E_IO;
    if (e < 0)
        bedrock_die("store: invalid stage");
    if (!retain)
        store_refund();
    if (shadow)
        st_shadowed++;
    return 0;
}

int64_t store_tx_end(void) {
    locked();
    require_store();
    if (!st.tx_open)
        return (int64_t)st.generation;
    if (st.plan) {
        /* At most one step per bitmap page, one per Space (at most
         * six pairs here), then one switch. Keep the lock throughout. */
        uint32_t left = st.bitmap_pages + plan.count;
        while (!ostore_plan_step(&st))
            if (!left--)
                bedrock_die("store: publication exceeded its bound");
        if (plan.state == OSTORE_CANCEL)
            return (int64_t)st.generation;
        if (plan.count)
            store_refund(); /* retained credits and unused path pages */
        /* Only changed roots got a new generation. A commit may name
         * clean visible Spaces alongside private writes. */
        const struct cell* c = bedrock_replicator_cell;
        for (uint32_t i = 0; c && c->spaces == SPACES_ARMED && i < plan.count; i++) {
            if (plan.roots[i].changed)
                spaces_changed(st.table.rec[plan.roots[i].rec].flags);
        }
    }
    if (st.tx_written > st_peak_blocks)
        st_peak_blocks = st.tx_written;
    if (st.tx_open) {
        /* Direct writes (boot attempts and RAM snapshots) name one Space. */
        uint64_t rec = st.tx_rec;
        (void)ostore_tx_end(&st);
        if (rec && st.tx_written)
            spaces_changed(st.table.rec[rec].flags);
        store_notify();
    }
    return (int64_t)st.generation;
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
    print_str(BEDROCK_STDERR, " blocks diffed by their shadow; peak transaction ");
    print_u64(BEDROCK_STDERR, st_peak_blocks);
    print_str(BEDROCK_STDERR, " blocks, ");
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
