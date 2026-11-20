/* Sparse data stacks. Each stack page aliases one page of cell-owned RAM.
 * sv installs and revokes those aliases in the Linux task. */
#include "cell/cell.h"
#include "cell/task.h"

extern uint8_t __bss_end[];

/* Decision: weak, so that a C app that declares no stacks defines nothing
 * and runs as before; an app, or the C the compiler emits, defines it
 * strong and the linker takes that one. One of the runtime's two weak
 * symbols, with cell_starts_itself (cell/hcall.c). */
__attribute__((weak)) const uint32_t cell_stack_count = 0;

/* One page of RAM holds the 512 backing addresses for each populated
 * 2 MiB range of a stack. Zero denotes a hole. sv owns the actual PTEs. */
#define PAGES_PER_STACK  (SYS_DATA_STACK_SIZE / SYS_PAGE_SIZE)
#define PAGES_PER_GROUP  (SYS_PAGE_SIZE / sizeof(uint64_t))
#define GROUPS_PER_STACK (PAGES_PER_STACK / PAGES_PER_GROUP)
_Static_assert(PAGES_PER_GROUP % SYS_STACK_GRANT_PAGES == 0, "a grant fits one directory");
static uint64_t* groups[SYS_DATA_STACKS_MAX][GROUPS_PER_STACK];
static uint64_t  ram_end; /* end of the last RAM unit known mapped by sv */
/* The pool: the pages never handed out, [pool_next, pool_end), handed
 * out upward; and the pages given back, a stack, the last given back the
 * next out. Page numbers are the page's index in RAM, in
 * [pool_first, pool_end), and never one of the boot state's block,
 * [POOL_BOOT_FIRST, POOL_BOOT_END), which the bump steps over (cell/sys.h,
 * SYS_BOOT_END). Upward, and no other way: sv commits RAM past the
 * binary's word a unit at its first touch and only the next unit, so a
 * page handed out of order would be refused as a stray store (cell/sys.h,
 * SYS_CELL_RAM_SIZE).
 *
 * The stack is kept in pages given back. A chunk is one such page: its
 * first word the address of the chunk under it, 0 for none, and the
 * next CHUNK_ENTRIES the addresses of pages given back. A page given back
 * when the top chunk is full, or when there is none, becomes the top
 * chunk, and a chunk whose entries are all taken is the next page out
 * itself. All chunks under the top are full. */
#define CHUNK_ENTRIES (SYS_PAGE_SIZE / 8 - 1)
static uint64_t pool_chunk;      /* the top chunk's address, 0 for none */
static uint32_t pool_chunk_used; /* the entries of the top chunk, 0 to CHUNK_ENTRIES */
static uint32_t pool_backs;      /* the pages given back and not taken, chunks among them */
static uint32_t pool_next;
static uint32_t pool_first; /* the first page after .bss */
static uint32_t pool_end;   /* RAM's end */
#define POOL_BOOT_FIRST ((uint32_t)((SYS_BOOT_BLOCK_IPA - SYS_CELL_RAM_IPA) / SYS_PAGE_SIZE))
#define POOL_BOOT_END   ((uint32_t)((SYS_BOOT_END - SYS_CELL_RAM_IPA) / SYS_PAGE_SIZE))

/* One past the highest mapped page of each stack bounds the trim scan. */
static uint32_t stack_high[SYS_DATA_STACKS_MAX];

static uint64_t page_ipa(uint32_t page) {
    return SYS_CELL_RAM_IPA + (uint64_t)page * SYS_PAGE_SIZE;
}

static uint32_t page_of(uint64_t ipa) {
    return (uint32_t)((ipa - SYS_CELL_RAM_IPA) / SYS_PAGE_SIZE);
}

/* The pages the pool has left: the boot state's block is none of them. */
static uint32_t pool_left(void) {
    uint32_t boot = pool_next <= POOL_BOOT_FIRST ? POOL_BOOT_END - POOL_BOOT_FIRST : 0;
    return pool_end - pool_next - boot + pool_backs;
}

/* Whether ipa is a page the pool has handed out: what a chunk may hold. */
static int pool_handed(uint64_t ipa) {
    return ipa % SYS_PAGE_SIZE == 0 && ipa >= page_ipa(pool_first) && ipa < page_ipa(pool_next)
        && (ipa < SYS_BOOT_BLOCK_IPA || ipa >= SYS_BOOT_END);
}

static uint32_t pool_take(void) {
    cell_assert(pool_left() > 0); /* the caller checked */
    if (pool_backs == 0) {
        if (pool_next == POOL_BOOT_FIRST) {
            pool_next = POOL_BOOT_END; /* over the boot state's block */
        }
        cell_assert(pool_chunk == 0 && pool_next < pool_end);
        return pool_next++;
    }
    cell_assert(pool_handed(pool_chunk));
    uint64_t* chunk = (uint64_t*)(uintptr_t)pool_chunk;
    uint64_t  ipa = pool_chunk; /* the chunk itself, when its entries are taken */
    if (pool_chunk_used > 0) {
        ipa = chunk[pool_chunk_used];
        pool_chunk_used--;
    } else {
        pool_chunk = chunk[0];
        pool_chunk_used = pool_chunk == 0 ? 0 : CHUNK_ENTRIES; /* every chunk under is full */
        cell_assert(pool_chunk == 0 || pool_handed(pool_chunk));
    }
    pool_backs--;
    cell_assert(pool_handed(ipa) && (pool_backs == 0) == (pool_chunk == 0));
    return page_of(ipa);
}

static void pool_give(uint32_t page) {
    cell_assert(page >= pool_first && page < pool_next);
    cell_assert(page < POOL_BOOT_FIRST || page >= POOL_BOOT_END);
    cell_assert(pool_backs < pool_next - pool_first);
    if (pool_chunk == 0 || pool_chunk_used == CHUNK_ENTRIES) {
        uint64_t* chunk = (uint64_t*)(uintptr_t)page_ipa(page);
        chunk[0] = pool_chunk;
        pool_chunk = page_ipa(page);
        pool_chunk_used = 0;
    } else {
        uint64_t* chunk = (uint64_t*)(uintptr_t)pool_chunk;
        pool_chunk_used++;
        chunk[pool_chunk_used] = page_ipa(page);
    }
    pool_backs++;
}

/* The page pool starts after the app's .bss. The binary header counts the
 * initial blocks that sv committed before it let the launcher run the app. */
void cell_stack_init(void) {
    cell_assert(cell_stack_count <= SYS_DATA_STACKS_MAX);
    uint64_t bss_end = (uint64_t)(uintptr_t)__bss_end;
    cell_assert(bss_end > SYS_CELL_RAM_IPA && bss_end + SYS_POOL_MIN <= SYS_BOOT_BLOCK_IPA);
    /* The binary's word, the blocks sv committed at the start (cell/sys.h,
     * SYS_BINARY_RAM), which cell/cell.ld computes from numbers it mirrors:
     * the blocks the binary, .bss and SYS_POOL_MIN of the pool take. One
     * too small would leave part of .bss outside the initial mapping. */
    uint64_t word = *(const volatile uint64_t*)(uintptr_t)(SYS_CELL_RAM_IPA + SYS_BINARY_RAM);
    uint64_t taken =
        (bss_end + SYS_POOL_MIN - SYS_CELL_RAM_IPA + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    cell_assert(word == taken && word <= SYS_RAM_BLOCKS_MAX);
    /* Zero as .bss is, which no code here made it: sv's RAM for a cell is
     * zero outside the binary (cell/sys.h). RAM that held a last cell's
     * runtime would have its counts here. */
    cell_assert(pool_next == 0 && pool_backs == 0 && pool_chunk == 0);
    pool_first = (uint32_t)((bss_end - SYS_CELL_RAM_IPA + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    pool_end = (uint32_t)(SYS_CELL_RAM_SIZE / SYS_PAGE_SIZE);
    cell_assert(pool_first + SYS_POOL_MIN / SYS_PAGE_SIZE <= POOL_BOOT_FIRST);
    /* Decision: handed out from the lowest page up, so that a growing
     * stack walks RAM upward through blocks the cell has not touched,
     * which is what the first-touch number measures. */
    pool_next = pool_first;
    uint64_t blocks = word > SYS_RAM_START_LEAST ? word : SYS_RAM_START_LEAST;
    ram_end = SYS_CELL_RAM_IPA + blocks * SYS_BLOCK_SIZE;
}

/* A data page or a directory page used by the fault handler itself must
 * have backing before it is touched. New pages leave the pool in increasing
 * order. Reused pages are always in an already committed unit. */
static uint64_t take_backed(void) {
    uint32_t page = pool_take();
    uint64_t ipa = page_ipa(page);
    if (ipa >= ram_end) {
        uint32_t unit = sys_ram_unit_of(ipa - SYS_CELL_RAM_IPA);
        if (!task_page_fault(ipa, 1)) {
            return 0; /* a refused RAM unit ends this cell */
        }
        ram_end = SYS_CELL_RAM_IPA + sys_ram_unit_offset(unit) + sys_ram_unit_size(unit);
    }
    return ipa;
}

/* Extend the demanded page within its already committed RAM unit. A trim
 * returns adjacent pages in either order. Take just a contiguous run;
 * assign the lowest backing address to the lowest stack address. */
static uint32_t take_neighbors(uint32_t* first_page, uint32_t limit) {
    uint32_t first = *first_page;
    uint32_t end = first + 1;
    uint32_t unit = sys_ram_unit_of((uint64_t)first * SYS_PAGE_SIZE);
    uint32_t unit_first = (uint32_t)(sys_ram_unit_offset(unit) / SYS_PAGE_SIZE);
    uint32_t unit_end = unit_first + (uint32_t)(sys_ram_unit_size(unit) / SYS_PAGE_SIZE);
    while (end - first < limit && pool_backs != 0) { /* Bound: SYS_STACK_GRANT_PAGES */
        uint32_t page = pool_take();
        if (page + 1 == first && page >= unit_first) {
            first = page;
        } else if (page == end && page < unit_end) {
            end++;
        } else {
            pool_give(page);
            break;
        }
    }
    if (pool_backs == 0 && pool_next == end) {
        uint32_t more = limit - (end - first);
        if (more > unit_end - end) {
            more = unit_end - end;
        }
        pool_next += more;
        end += more;
    }
    *first_page = first;
    return end - first;
}

enum map_result { MAPPED, POOL_EMPTY, REFUSED };

static enum map_result map_page(uint32_t k, uint32_t p) {
    uint64_t** group = &groups[k][p / PAGES_PER_GROUP];
    if (pool_left() < (*group == NULL ? 2u : 1u)) {
        return POOL_EMPTY;
    }
    if (*group == NULL) {
        uint64_t backing = take_backed();
        if (!backing) {
            return REFUSED;
        }
        *group = (void*)(uintptr_t)backing;
        memset(*group, 0, SYS_PAGE_SIZE);
    }
    uint64_t* entry = &(*group)[p % PAGES_PER_GROUP];
    if (*entry != 0) {
        return REFUSED; /* a second fault on a page already mapped */
    }
    uint64_t backing = take_backed();
    if (!backing) {
        return REFUSED;
    }
    uint32_t first = page_of(backing);
    uint32_t count = 1;
    if (p == stack_high[k] && p % PAGES_PER_GROUP != 0 && entry[-1] != 0) {
        count = take_neighbors(&first, SYS_STACK_GRANT_PAGES - p % SYS_STACK_GRANT_PAGES);
    }
    uint64_t va =
        SYS_DATA_STACK_VA + (uint64_t)k * SYS_DATA_STACK_STRIDE + (uint64_t)p * SYS_PAGE_SIZE;
    int64_t r = hcall(SYS_OP_STACK_MAP, va, page_ipa(first), count, 0, 0, 0);
    cell_assert(r <= (int64_t)count);
    uint32_t granted = r > 0 ? (uint32_t)r : 0;
    for (uint32_t i = count; i > granted; i--) {
        pool_give(first + i - 1);
    }
    if (granted == 0) {
        return REFUSED;
    }
    for (uint32_t i = 0; i < granted; i++) {
        cell_assert(entry[i] == 0);
        entry[i] = page_ipa(first + i);
    }
    if (p + granted > stack_high[k]) {
        stack_high[k] = p + granted;
    }
    return MAPPED;
}

static uint64_t put_u64(char* buf, uint64_t v) {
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

static uint64_t put_str(char* buf, const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        buf[n] = s[n];
        n++;
    }
    return n;
}

/* Report the original stack access before the fault record. */
static void say_refused(uint32_t k, uint64_t byte, enum map_result why) {
    char     line[96];
    uint64_t n = put_str(line, "cell: stack ");
    n += put_u64(line + n, k);
    n += put_str(
        line + n, why == POOL_EMPTY ? ": the pool is empty at byte " : ": sv has no RAM for byte ");
    n += put_u64(line + n, byte);
    n += put_str(line + n, "\n");
    cell_write(line, n);
}

int64_t cell_stack_fault(uint64_t far) {
    uint64_t off = far - SYS_DATA_STACK_VA;
    uint32_t k = (uint32_t)(off / SYS_DATA_STACK_STRIDE);
    uint64_t in = off % SYS_DATA_STACK_STRIDE;
    cell_assert(k < cell_stack_count && in < SYS_DATA_STACK_SIZE);
    uint32_t        page = (uint32_t)(in / SYS_PAGE_SIZE);
    enum map_result r = map_page(k, page);
    if (r != MAPPED) {
        say_refused(k, in, r);
        return 1;
    }
    return 0;
}

void* cell_stack_base(uint32_t k) {
    cell_assert(k < cell_stack_count);
    return (void*)(uintptr_t)(SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE);
}

uint64_t cell_pool_free(void) {
    return pool_left();
}

static int table_empty(const uint64_t* table) {
    for (uint32_t i = 0; i < PAGES_PER_GROUP; i++) {
        if (table[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* Keep the page containing byte top - 1. Revoke the range before the pool
 * reuses any page, skipping holes in the cell's own directory. */
void cell_stack_trim(uint32_t k, uint64_t top) {
    cell_assert(k < cell_stack_count && top <= SYS_DATA_STACK_SIZE);
    uint32_t first = (uint32_t)((top + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    uint32_t high = stack_high[k];
    if (first >= high) {
        return;
    }
    uint64_t base = (uintptr_t)cell_stack_base(k) + (uint64_t)first * SYS_PAGE_SIZE;
    cell_assert(
        hcall(SYS_OP_STACK_UNMAP, base, (uint64_t)(high - first) * SYS_PAGE_SIZE, 0, 0, 0, 0) == 0);
    for (uint32_t p = first; p < high; p++) {
        uint64_t** group = &groups[k][p / PAGES_PER_GROUP];
        if (*group == NULL) {
            p |= PAGES_PER_GROUP - 1;
            continue;
        }
        uint64_t* entry = &(*group)[p % PAGES_PER_GROUP];
        if (*entry != 0) {
            pool_give(page_of(*entry));
            *entry = 0;
        }
        if ((p % PAGES_PER_GROUP == PAGES_PER_GROUP - 1 || p + 1 == high) && table_empty(*group)) {
            uint32_t page = page_of((uintptr_t)*group);
            *group = NULL;
            pool_give(page);
        }
    }
    stack_high[k] = first;
}
