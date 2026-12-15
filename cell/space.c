/* The cell chooses VAs for its spaces. Bedrock validates every request and
 * installs its own mappings at those addresses. */
#include "cell/cell.h"
#include "cell/task.h"

#define IPA(p) ((uint64_t)(uintptr_t)(p))

/* Bedrock writes SPACE_MAP's report into RAM. A fault copying the report to
 * its caller can itself map a growing run, so it needs a separate report. */
static struct sys_space_info map_info[2];

/* The handle each slot serves; 0 when free. A mapping is a run of slots. */
static int64_t slot_handle[SYS_SPACE_SLOTS];
static uint8_t slot_mapped[SYS_SPACE_SLOTS];

/* A run reserves address space and asks Bedrock for each block at its first
 * touch. Guard slots stay unassigned. */
struct grow_run {
    int64_t     handle;
    uint64_t    first;  /* its first slot */
    uint64_t    slots;  /* the slots its blocks may take */
    uint64_t    guard;  /* the slots after those, never mapped */
    uint64_t    blocks; /* the space's size, as the last map or grow said */
    const char* name;   /* what a line about the run begins with */
    uint64_t    name_len;
};
static struct grow_run runs[CELL_RUNS_MAX];
static uint32_t        run_count;

/* Enabled for one synchronous record primitive. Only its caller can
 * reclaim from this owner's inventory and repeat the refused operation. */
static uint32_t disk_report;
static bool     refused_grow;
bool            cell_space_grow_refused(void) {
    return refused_grow;
}
int64_t cell_record_retry(int64_t enable) {
    int64_t prior = disk_report != 0;
    refused_grow = false;
    disk_report = enable ? SYS_REPORT_DISK_FULL : 0;
    return prior;
}

int64_t cell_space_create(int64_t owner, uint64_t blocks, uint64_t flags, uint64_t id[2]) {
    return hcall_flags(
        SYS_OP_SPACE_CREATE, disk_report, blocks, flags, IPA(id), (uint64_t)owner, 0, 0);
}

int64_t cell_space_prepare(const void* block) {
    return hcall_flags(SYS_OP_SPACE_PREPARE, disk_report, IPA(block), 0, 0, 0, 0, 0);
}

int64_t cell_space_open(int64_t owner, const uint64_t id[2]) {
    return hcall(SYS_OP_SPACE_OPEN, (uint64_t)owner, id[0], id[1], 0, 0, 0);
}

int64_t cell_space_grow(int64_t handle, uint64_t blocks) {
    /* A growing run can fault with a batch pending. Leave both that batch
     * and the interrupted record operation's disk report alone. */
    if (cell_handling_fault)
        return hcall_fault(SYS_OP_SPACE_GROW, (uint64_t)handle, blocks, 0, 0, 0, 0);
    int64_t r = hcall_flags(SYS_OP_SPACE_GROW, disk_report, (uint64_t)handle, blocks, 0, 0, 0, 0);
    refused_grow = r == SYS_E_DISK_FULL;
    return r;
}

int64_t cell_space_discard(int64_t handle, const struct sys_block_range* ranges, uint32_t count) {
    return hcall(SYS_OP_SPACE_DISCARD, (uint64_t)handle, IPA(ranges), count, 0, 0, 0);
}

int64_t cell_commit(const int64_t* handles, uint64_t count, uint32_t flags) {
    return hcall_flags(SYS_OP_COMMIT, flags | disk_report, IPA(handles), count, 0, 0, 0, 0);
}

/* The first slot of the first free run of count slots, or SYS_SPACE_SLOTS. */
static uint64_t slots_run(uint64_t count) {
    uint64_t run = 0;
    for (uint64_t s = 0; s < SYS_SPACE_SLOTS; s++) {
        run = slot_handle[s] == 0 ? run + 1 : 0;
        if (run == count) {
            return s + 1 - count;
        }
    }
    return SYS_SPACE_SLOTS;
}

/* A run of count slots for handle, with no block in them yet: its
 * address, or 0 when no run is free. cell_space_map_at puts blocks in it,
 * one at a time if need be, so a mapping can grow in place (cell/kv.c). */
uint64_t cell_space_reserve(int64_t handle, uint64_t count) {
    if (handle <= 0 || count == 0 || count > SYS_SPACE_SLOTS) {
        return 0;
    }
    uint64_t s0 = slots_run(count);
    if (s0 == SYS_SPACE_SLOTS) {
        return 0;
    }
    for (uint64_t i = 0; i < count; i++) {
        slot_handle[s0 + i] = handle;
    }
    return SYS_SPACE_VA + s0 * SYS_BLOCK_SIZE;
}

/* Blocks [first, first + count) of the handle's space at va, inside a run
 * reserved for the handle, with the handle's rights: 0, or Bedrock's error,
 * with nothing mapped. info, when not NULL, receives Bedrock's report. */
/* The map, live (flags 0) or a snapshot (SYS_SPACE_MAP_SNAPSHOT), whose
 * entries are read-only whatever the rights, as Bedrock's windows are. */
static int64_t map_at(
    int64_t                handle,
    uint64_t               first,
    uint64_t               count,
    uint64_t               va,
    struct sys_space_info* info,
    uint64_t               flags) {
    cell_assert(count != 0 && va >= SYS_SPACE_VA && va % SYS_BLOCK_SIZE == 0);
    uint64_t s0 = (va - SYS_SPACE_VA) / SYS_BLOCK_SIZE;
    cell_assert(s0 + count <= SYS_SPACE_SLOTS);
    for (uint64_t i = 0; i < count; i++) {
        cell_assert(slot_handle[s0 + i] == handle && slot_mapped[s0 + i] == 0);
    }
    struct sys_space_info* report = &map_info[cell_handling_fault];
    int64_t r = hcall(SYS_OP_SPACE_MAP, (uint64_t)handle, first, count, IPA(report), flags, va);
    if (r < 0) {
        return r;
    }
    cell_assert((uint64_t)r == va);
    for (uint64_t i = 0; i < count; i++) {
        slot_mapped[s0 + i] = 1;
    }
    if (info != NULL) {
        *info = *report;
    }
    return 0;
}

int64_t cell_space_map_at(
    int64_t handle, uint64_t first, uint64_t count, uint64_t va, struct sys_space_info* info) {
    return map_at(handle, first, count, va, info, 0);
}

int64_t cell_space_snapshot_at(
    int64_t handle, uint64_t first, uint64_t count, uint64_t va, struct sys_space_info* info) {
    return map_at(handle, first, count, va, info, SYS_SPACE_MAP_SNAPSHOT);
}

static bool reserved(int64_t handle) {
    for (uint32_t i = 0; i < SYS_SPACE_SLOTS; i++)
        if (slot_handle[i] == handle)
            return true;
    return false;
}

int64_t cell_space_read(int64_t handle, int64_t block, uint8_t* dst, int64_t size) {
    if (handle <= 0 || block < 0 || block >= SYS_SPACE_BLOCKS_MAX || size <= 0
        || (uint64_t)size > SYS_BLOCK_SIZE)
        return SYS_E_INVALID;
    /* Unmap releases every slot on this handle. Preserve existing views. */
    if (reserved(handle))
        return SYS_E_BUSY;
    uint64_t va = cell_space_reserve(handle, 1);
    if (!va)
        return SYS_E_FULL;
    struct sys_space_info info;
    int64_t               r = cell_space_snapshot_at(handle, (uint64_t)block, 1, va, &info);
    if (!r) {
        memcpy(dst, (const void*)(uintptr_t)va, (size_t)size);
        r = (int64_t)info.blocks;
    }
    cell_space_unmap(handle);
    return r;
}

int64_t cell_space_write(int64_t handle, int64_t block, const uint8_t* src, int64_t size) {
    if (handle <= 0 || block < 0 || block >= SYS_SPACE_BLOCKS_MAX || size <= 0
        || (uint64_t)size % SYS_BLOCK_SIZE)
        return SYS_E_INVALID;
    uint64_t count = (uint64_t)size / SYS_BLOCK_SIZE;
    if (count > SYS_SPACE_BLOCKS_MAX - (uint64_t)block)
        return SYS_E_BOUNDS;
    if (reserved(handle))
        return SYS_E_BUSY;
    uint64_t va = cell_space_reserve(handle, count);
    if (!va)
        return SYS_E_FULL;
    uint8_t* dst = (uint8_t*)(uintptr_t)va;
    int64_t  r = cell_space_map_at(handle, (uint64_t)block, count, va, NULL);
    for (uint64_t i = 0; i < count && !r; i++)
        r = cell_space_prepare(dst + i * SYS_BLOCK_SIZE);
    if (!r) {
        memcpy(dst, src, (size_t)size);
        r = cell_commit(&handle, 1, SYS_COMMIT_SYNC);
    }
    cell_space_unmap(handle);
    return r;
}

void* cell_space_map(int64_t handle, uint64_t first, uint64_t count) {
    uint64_t va = cell_space_reserve(handle, count);
    if (va == 0) {
        return NULL;
    }
    if (cell_space_map_at(handle, first, count, va, NULL) < 0) {
        uint64_t s0 = (va - SYS_SPACE_VA) / SYS_BLOCK_SIZE;
        for (uint64_t i = 0; i < count; i++) {
            slot_handle[s0 + i] = 0; /* the run is free again */
        }
        return NULL;
    }
    return (void*)(uintptr_t)va;
}

/* Every block the handle has in the slots unmapped, every slot of its
 * freed, a reserved slot with no block among them; the handle stays. */
static int release_slots(int64_t handle) {
    cell_assert(handle > 0 && handle != cell_heap);
    for (uint32_t i = 0; i < run_count; i++) {
        cell_assert(runs[i].handle != handle); /* a growable run lives with the cell */
    }
    int mapped = 0;
    for (uint32_t s = 0; s < SYS_SPACE_SLOTS; s++) {
        if (slot_handle[s] == handle) {
            mapped |= slot_mapped[s];
            slot_mapped[s] = 0;
            slot_handle[s] = 0;
        }
    }
    return mapped;
}

int64_t cell_commit_delete(
    const int64_t* handles,
    uint64_t       count,
    const int64_t* deletes,
    uint64_t       delete_count,
    uint32_t       flags) {
    if (delete_count > SYS_TX_DELETES_MAX)
        return SYS_E_INVALID;
    if (!deletes && delete_count)
        return SYS_E_BOUNDS;
    int64_t consumed[SYS_TX_DELETES_MAX];
    for (uint32_t k = 0; k < delete_count; k++) {
        consumed[k] = deletes[k];
        for (uint32_t i = 0; i < run_count; i++) {
            if (runs[i].handle == consumed[k])
                return SYS_E_INVALID;
        }
    }
    int64_t r = hcall_flags(
        SYS_OP_COMMIT, flags, IPA(handles), count, IPA(consumed), delete_count, 0, 0);
    if (r >= 0) {
        for (uint64_t i = 0; i < delete_count; i++) {
            release_slots(consumed[i]);
        }
    }
    return r;
}

void cell_space_unmap(int64_t handle) {
    if (release_slots(handle)) {
        cell_assert(hcall(SYS_OP_SPACE_UNMAP, (uint64_t)handle, 0, 0, 0, 0, 0) == 0);
    }
}

int64_t cell_space_close(int64_t handle) {
    release_slots(handle);
    return cell_cap_drop(handle); /* Bedrock revokes every grant from this handle */
}

/* ---- Runs that grow (docs/lang.md 3, "Persistent roots"; lang/croot.c) ---- */

int64_t cell_space_run(
    int64_t                handle,
    uint64_t               slots,
    uint64_t               guard,
    const char*            name,
    uint64_t               name_len,
    uint64_t*              va,
    struct sys_space_info* info) {
    cell_assert(handle > 0 && slots != 0 && guard != 0 && name != NULL);
    if (run_count == CELL_RUNS_MAX || slots > SYS_SPACE_SLOTS || guard > SYS_SPACE_SLOTS - slots) {
        return SYS_E_FULL;
    }
    uint64_t base = cell_space_reserve(handle, slots + guard);
    if (base == 0) {
        return SYS_E_FULL;
    }
    int64_t r = map_at(handle, 0, 1, base, info, 0); /* block 0: the report's size */
    if (r < 0) {
        cell_space_unmap(handle);
        return r;
    }
    struct grow_run* g = &runs[run_count++];
    g->handle = handle;
    g->first = (base - SYS_SPACE_VA) / SYS_BLOCK_SIZE;
    g->slots = slots;
    g->guard = guard;
    g->blocks = info->blocks;
    g->name = name;
    g->name_len = name_len;
    *va = base;
    return 0;
}

uint64_t cell_space_run_unmap(int64_t handle) {
    for (uint32_t i = 0; i < run_count; i++) {
        if (runs[i].handle == handle) {
            uint64_t blocks = runs[i].blocks;
            runs[i] = runs[--run_count];
            cell_space_unmap(handle);
            return blocks;
        }
    }
    cell_assert(0);
    return 0;
}

static uint64_t put_dec(char* buf, uint64_t v) {
    char     digits[20];
    uint64_t n = 0;
    do {
        digits[n++] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    for (uint64_t i = 0; i < n; i++) {
        buf[i] = digits[n - 1 - i];
    }
    return n;
}

/* One line through WRITE, before the record path: the run's name, why,
 * and the number the limit is. */
static void say_run(const struct grow_run* g, const char* why, uint64_t v, const char* unit) {
    char     line[160];
    uint64_t n = 0;
    for (const char* s = why; *s != 0 && n < 100; s++) { /* Bound: 100 bytes */
        line[n++] = *s;
    }
    n += put_dec(line + n, v);
    for (const char* s = unit; *s != 0 && n < sizeof line - 1; s++) { /* Bound: the line */
        line[n++] = *s;
    }
    line[n++] = '\n';
    cell_write(g->name, g->name_len);
    cell_write(line, n);
}

/* Bedrock refused the map of block b of the run: the line, then the record
 * path (cell_space_fault's 1). */
static int64_t run_refused(const struct grow_run* g, uint64_t b, int64_t r) {
    if (r == SYS_E_FULL) {
        say_run(g, ": the cell has no window left for its block ", b, "");
    } else {
        say_run(g, ": Bedrock refused the map of its block ", b, "");
    }
    return 1;
}

/* The space grown to at least count blocks, from a size below count that
 * this cell does not know: one block, whose grow says the size, then the
 * rest. Another cell that holds the space growing it between the two
 * calls grows it further, past the run even when both grow it at the
 * run's end: the blocks past the run are never mapped, and the root's open
 * takes such a space while its value fits the run (lang/croot.c).
 * The new size, or Bedrock's error. */
static int64_t grow_to(struct grow_run* g, uint64_t count) {
    int64_t r = cell_space_grow(g->handle, 1);
    if (r >= 0 && (uint64_t)r < count) {
        r = cell_space_grow(g->handle, count - (uint64_t)r);
    }
    if (r >= 0) {
        cell_assert((uint64_t)r >= count);
        g->blocks = (uint64_t)r;
    }
    return r;
}

/* An assigned slot is demand loaded or reopened after commit by Bedrock.
 * An unassigned slot can belong to a growing run, which must first
 * request the backing block and its address. */
int64_t cell_space_fault(uint64_t far, uint32_t write) {
    uint64_t slot = (far - SYS_SPACE_VA) / SYS_BLOCK_SIZE;
    cell_assert(slot < SYS_SPACE_SLOTS);
    if (slot_mapped[slot]) {
        return !task_page_fault(far, write);
    }
    struct grow_run* g = NULL;
    for (uint32_t i = 0; i < run_count; i++) { /* Bound: CELL_RUNS_MAX */
        if (slot >= runs[i].first && slot - runs[i].first < runs[i].slots + runs[i].guard) {
            g = &runs[i];
        }
    }
    if (g == NULL) {
        return !task_page_fault(far, write); /* a raw SPACE_MAP can grant this VA */
    }
    cell_assert(slot_handle[slot] == g->handle);
    uint64_t b = slot - g->first;
    int64_t  r = 0;
    if (b >= g->slots) {
        say_run(g, ": grew past its run of ", g->slots, " blocks of 2 MiB");
        return 1;
    }
    if (b >= g->blocks) {
        /* Past the count this cell last saw, which another cell that maps
         * the space may have grown since: Bedrock's map says whether the block
         * is in the space now, and the space is grown only when it is not,
         * to the touched block: a cell that reads what another grew grows
         * nothing. */
        struct sys_space_info info;
        r = map_at(g->handle, b, 1, SYS_SPACE_VA + slot * SYS_BLOCK_SIZE, &info, 0);
        if (r == 0) {
            g->blocks = info.blocks;
            return 0;
        }
        if (r != SYS_E_INVALID) { /* else outside the space: the entry is unmapped */
            return run_refused(g, b, r);
        }
        r = grow_to(g, b + 1);
        if (r < 0) {
            say_run(g, ": its space holds no more blocks than ", SYS_SPACE_BLOCKS_MAX, "");
            return 1;
        }
    }
    r = map_at(g->handle, b, 1, SYS_SPACE_VA + slot * SYS_BLOCK_SIZE, NULL, 0);
    if (r < 0) {
        return run_refused(g, b, r);
    }
    return 0;
}

/* ---- A body of many spaces side by side (cell/cell.h, cell_space_extents) ---- */

struct extent_run {
    const uint8_t*  range_id; /* a scoped pager instead of local extent ids */
    uint64_t        length;
    int64_t         owner;
    const uint64_t* ids;    /* two words an extent */
    uint64_t        one[2]; /* the id of a body of one space */
    uint64_t        first;  /* its first block of the extent range */
    uint64_t        blocks; /* the body's */
    uint64_t        each;   /* the blocks of one of its spaces */
};
static struct extent_run extent_runs[CELL_EXTENT_RUNS_MAX];
static uint32_t          extent_run_count;
static uint64_t          extent_next; /* the first block of the range that no run has */

/* The extents open now, in the order opened: the oldest at extent_oldest. */
struct extent_open {
    uint64_t run;
    uint64_t index;
    int64_t  handle;
};
static struct extent_open extents_open[CELL_EXTENTS_OPEN_MAX];
static uint32_t           extent_oldest;
static uint32_t           extent_count;

int64_t cell_space_extents(
    int64_t         owner,
    const uint64_t* ids,
    uint64_t        count,
    uint64_t        each,
    uint64_t        blocks,
    uint64_t*       va) {
    cell_assert(owner > 0 && ids != NULL && count != 0 && each != 0);
    if (extent_run_count == CELL_EXTENT_RUNS_MAX
        || count > (SYS_EXTENT_BLOCKS - extent_next) / each)
    {
        return SYS_E_FULL;
    }
    cell_assert(blocks > (count - 1) * each && blocks <= count * each);
    struct extent_run* r = &extent_runs[extent_run_count];
    r->owner = owner;
    r->ids = ids;
    if (count == 1) {
        r->one[0] = ids[0];
        r->one[1] = ids[1];
        r->ids = r->one;
    }
    r->first = extent_next;
    r->blocks = blocks;
    r->each = each;
    *va = SYS_EXTENT_VA + extent_next * SYS_BLOCK_SIZE;
    extent_next += count * each;
    extent_run_count++; /* last: a fault finds a whole run or none */
    return 0;
}

static int64_t extent_open(const struct extent_run* r, uint64_t run, uint64_t index);

int64_t cell_space_pager(
    uint64_t object, const uint8_t id[32], uint64_t length, bool first, uint64_t* va) {
    if (!length || object >= SYS_ASSET_OBJECTS_MAX)
        return SYS_E_INVALID;
    uint64_t blocks = 1 + (length - 1) / SYS_BLOCK_SIZE;
    if (extent_run_count == CELL_EXTENT_RUNS_MAX || blocks > SYS_EXTENT_BLOCKS - extent_next)
        return SYS_E_FULL;
    const struct extent_run candidate = {
        .range_id = id,
        .length = length,
        .owner = (int64_t)object,
        .first = extent_next,
        .blocks = blocks,
        .each = 1
    };
    /* An installed range is optional before it has an address. Acquire and
     * map its first verified chunk before publishing the run to faults. */
    if (first) {
        int64_t r = extent_open(&candidate, extent_run_count, 0);
        if (r < 0)
            return r;
    }
    *va = SYS_EXTENT_VA + extent_next * SYS_BLOCK_SIZE;
    extent_next += blocks;
    extent_runs[extent_run_count++] = candidate;
    return 0;
}

static void extent_close_oldest(void) {
    cell_assert(extent_count != 0);
    cell_assert(cell_cap_drop(extents_open[extent_oldest].handle) == 0); /* and its windows */
    extent_oldest = (extent_oldest + 1) % CELL_EXTENTS_OPEN_MAX;
    extent_count--;
}

bool cell_space_extent_shed(void) {
    if (extent_count == 0) {
        return false;
    }
    extent_close_oldest();
    return true;
}

/* Extent index of run r open and its blocks mapped: 0, or Bedrock's error with
 * nothing of it kept. Bedrock's SYS_E_FULL, no object for the space or no
 * window for its blocks, closes the oldest and asks again, while that
 * leaves another open: an access that lies across two extents needs both
 * at once, and a cell with room for one would open each in turn for
 * ever. */
static int64_t extent_open(const struct extent_run* r, uint64_t run, uint64_t index) {
    static struct sys_space_info info; /* Bedrock writes the report into RAM */
    if (extent_count == CELL_EXTENTS_OPEN_MAX) {
        extent_close_oldest();
    }
    int64_t h;
    for (;;) { /* Bound: CELL_EXTENTS_OPEN_MAX. Keep two neighbors for a split load. */
        h = r->range_id
              ? hcall_fault(
                    SYS_OP_ASSET_PAGE, (uint64_t)r->owner, index * SYS_BLOCK_SIZE, 0, 0, 0, 0)
              : cell_space_open(r->owner, r->ids + 2 * index);
        if (h != SYS_E_FULL || extent_count <= 1)
            break;
        extent_close_oldest();
    }
    if (h < 0) {
        return h;
    }
    uint64_t at = index * r->each;
    uint64_t n = r->blocks - at < r->each ? r->blocks - at : r->each;
    uint64_t va = SYS_EXTENT_VA + (r->first + at) * SYS_BLOCK_SIZE;
    int64_t  m = hcall(SYS_OP_SPACE_MAP, (uint64_t)h, 0, n, IPA(&info), 0, va);
    while (m == SYS_E_FULL && extent_count > 1) { /* Bound: CELL_EXTENTS_OPEN_MAX */
        extent_close_oldest();
        m = hcall(SYS_OP_SPACE_MAP, (uint64_t)h, 0, n, IPA(&info), 0, va);
    }
    cell_assert(m < 0 || (uint64_t)m == va);
    if (m >= 0 && info.blocks != r->each) {
        m = SYS_E_INVALID; /* not a space of this body's */
    }
    if (m < 0) {
        cell_assert(cell_cap_drop(h) == 0);
        return m;
    }
    struct extent_open* o = &extents_open[(extent_oldest + extent_count) % CELL_EXTENTS_OPEN_MAX];
    o->run = run;
    o->index = index;
    o->handle = h;
    extent_count++;
    return 0;
}

/* Bedrock did not open or map extent index of a body: the line, before the
 * fault record. */
static void extent_refused(uint64_t index, int64_t r) {
    static const char name[] = "cell: a mapped body";
    const char*       text =
        r == SYS_E_FULL
            ? ": the cell has no object or window left for its extent "
            : ": Bedrock refused its extent ";
    char     line[80];
    uint64_t n = 0;
    for (const char* s = text; *s != 0; s++) { /* Bound: the text */
        line[n++] = *s;
    }
    n += put_dec(line + n, index);
    line[n++] = '\n';
    cell_write(name, sizeof name - 1);
    cell_write(line, n);
}

static void page_refused(const struct extent_run* r, uint64_t offset, int64_t result) {
    static const char digits[] = "0123456789abcdef";
    char              line[144] = "cell: remote blob ";
    uint64_t          n = sizeof("cell: remote blob ") - 1;
    for (unsigned i = 0; i < 32; i++) {
        line[n++] = digits[r->range_id[i] >> 4];
        line[n++] = digits[r->range_id[i] & 15];
    }
    memcpy(line + n, " offset ", 8);
    n += 8;
    n += put_dec(line + n, offset);
    const char* cause =
        result == SYS_ASSET_PAGE_DAMAGED || result == SYS_E_IO ? " Damaged"
        : result == SYS_E_FULL || result == SYS_ASSET_PAGE_FULL
            ? " Full"
            : " Unavailable";
    while (*cause)
        line[n++] = *cause++;
    line[n++] = '\n';
    cell_write(line, n);
}

static int extent_is_open(uint64_t run, uint64_t index) {
    for (uint32_t i = 0; i < extent_count; i++) { /* Bound: CELL_EXTENTS_OPEN_MAX */
        const struct extent_open* o = &extents_open[(extent_oldest + i) % CELL_EXTENTS_OPEN_MAX];
        if (o->run == run && o->index == index) {
            return 1;
        }
    }
    return 0;
}

/* A fault in the extent range. In a run, at an extent that is not open:
 * the extent opened, or the line and the record path (1). Then, as for a
 * slot, Bedrock gives the window its block, or denies an address in no run and
 * a store. */
int64_t cell_extent_fault(uint64_t far, uint32_t write) {
    uint64_t block = (far - SYS_EXTENT_VA) / SYS_BLOCK_SIZE;
    cell_assert(block < SYS_EXTENT_BLOCKS);
    for (uint32_t i = 0; i < extent_run_count; i++) { /* Bound: CELL_EXTENT_RUNS_MAX */
        const struct extent_run* r = &extent_runs[i];
        if (block < r->first || block - r->first >= r->blocks) {
            continue;
        }
        uint64_t offset = far - (SYS_EXTENT_VA + r->first * SYS_BLOCK_SIZE);
        if (r->range_id && (write || offset >= r->length))
            return 1;
        uint64_t index = (block - r->first) / r->each;
        if (!extent_is_open(i, index)) {
            int64_t opened = extent_open(r, i, index);
            if (opened < 0) {
                if (r->range_id)
                    page_refused(r, offset, opened);
                else
                    extent_refused(index, opened);
                return 1;
            }
        }
        /* Linux arm64 UAPI asm/sigcontext.h: sigreturn restores the saved
         * PC. Retry only after Bedrock has installed the verified read mapping. */
        if (r->range_id) {
            int64_t loaded = hcall(
                SYS_OP_SPACE_PREPARE, far & ~(SYS_BLOCK_SIZE - 1), SYS_RIGHT_READ, 0, 0, 0, 0);
            if (loaded < 0)
                page_refused(r, offset, loaded);
            return loaded < 0;
        }
        break;
    }
    return !task_page_fault(far, write);
}
