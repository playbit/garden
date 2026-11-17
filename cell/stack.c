/* cell/stack.c: the data stacks (docs/lang.md 3, docs/stacks.md). The page
 * pool, every free page of RAM from the end of .bss to RAM's end but the
 * boot state's block, whose units past the binary's word sv commits at
 * their first touch, in the order the pool hands them out
 * (cell/sys.h, SYS_CELL_RAM_SIZE); the page-in that cell/vectors.S calls for a translation
 * fault inside a declared stack, which maps a page from the pool at the
 * touched address, with a level-3 table first when its 2 MiB has none;
 * trim, which unmaps a stack above a byte and gives the pages back; and the
 * declaration symbol. The stacks' level-2 tables are in .bss (cell/mmu.S),
 * two per possible stack, and a constant level-1 table points at them.
 * Everything here runs with the MMU on; the page-in runs with exceptions
 * masked, on the native stack, and calls sv only to say the pool is empty.
 *
 * Arm ARM references: "VMSAv8-64 translation table descriptor formats" (a
 * table descriptor is bits[1:0] = 0b11 with the next table's address in
 * bits[47:12]; a level-3 page descriptor is bits[1:0] = 0b11 with the
 * output address in bits[47:12] and the attributes of cell/pgtable.h);
 * "Translation table walks" (a store to a descriptor reaches the walker
 * after a DSB); "General TLB maintenance requirements" (a TLB never holds
 * an entry that would generate a Translation fault, so an invalid entry
 * becoming valid needs no invalidation) and "Using break-before-make when
 * updating translation table entries" (the sequence is for a valid entry
 * changing, never for an invalid one becoming valid); TLBI VAAE1IS ("TLB
 * maintenance instructions": by VA, all ASIDs, EL1&0 regime, Inner
 * Shareable, every level of lookup, so a cached entry of a freed level-3
 * table goes too) and "Ordering and completion of TLB maintenance
 * instructions" (DSB ISH, then ISB). */
#include "cell/cell.h"
#include "cell/pgtable.h"

/* A stack's level-2 entries, one for each 2 MiB of it: two tables, side by
 * side (cell/mmu.S). */
#define STACK_L2_ENTRIES (SYS_DATA_STACK_SIZE / SYS_BLOCK_SIZE)
extern uint64_t cell_l2_stack[SYS_DATA_STACKS_MAX][STACK_L2_ENTRIES];
extern uint8_t  __bss_end[]; /* cell/cell.ld */

/* Decision: weak, so that a C app that declares no stacks defines nothing
 * and runs as before; an app, or the C the compiler emits, defines it
 * strong and the linker takes that one. One of the runtime's two weak
 * symbols, with cell_starts_itself (cell/hcall.c). */
__attribute__((weak)) const uint32_t cell_stack_count = 0;

/* A stack page: RAM's attributes (cell/mmu.S, RAM_BLOCK) as a page
 * descriptor, with execute never, since a data stack holds data. */
#define STACK_PAGE (PT_PAGE | PT_ATTR_NORMAL | PT_AP_RW_EL1 | PT_SH_INNER | PT_AF | PT_PXN | PT_UXN)
#define DESC_ADDR \
    SYS_U64(0x0000FFFFFFFFF000) /* bits[47:12]: the next table's or the page's address */
#define PAGES_PER_STACK (SYS_DATA_STACK_SIZE / SYS_PAGE_SIZE)
/* Live level-3 tables at most: one per entry of every stack's level-2
 * tables, 1,024 a stack, a table for each 2 MiB of the stack that holds a
 * page, which is the most there can be. Not fewer: a program that
 * touches a page in each 2 MiB of a stack makes a table for each, which
 * maps one page: 512 MiB of the pool for a table and a page for every
 * 2 MiB of all 64 stacks. */
#define L3_TABLES_MAX (SYS_DATA_STACKS_MAX * STACK_L2_ENTRIES)
_Static_assert(
    STACK_L2_ENTRIES % 64 == 0, "a bit a level-2 entry fills whole words (cell_stack_trim)");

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
 * itself; so every chunk under the top one is full. Every word a chunk
 * is given is a page's address or 0, whose low twelve bits are zero: an
 * invalid descriptor (bit 0 clear), for the level-3 table a trim gives
 * back, which a walker may hold until the trim's TLB maintenance
 * completes.
 *
 * Decision: a stack of the pages given back, kept in those pages, in
 * place of an array of every free page, which the start filled: 32 KiB
 * of 16-bit numbers for 64 MiB written by every cell, eight faults of the
 * host's at 29 us each where a slot's pages are small (sv/cell.c,
 * CELL_RAM_SMALL_HEAD), and 32-bit numbers past 256 MiB. Nothing here is
 * written before a trim, and no .bss but these words. Last in, first
 * out, as the array was: tests/stack grows a stack by 1 MiB after a trim
 * of 4,096 pages in 24 to 27 us this way, as with the array, and in 33
 * to 42 when the pool gave the lowest page back first. Not an array of
 * the pages given back, four bytes a page of RAM, which starts the pool
 * that much later, out of the small pages at the start of RAM; and not a
 * list through every page given back, which stores into each, a cache
 * miss each, and made a trim of 4,096 pages 1.5 to 1.9 ms where it is
 * 0.5: a chunk takes a store into a new page for 511 given back. */
#define CHUNK_ENTRIES (SYS_PAGE_SIZE / 8 - 1)
static uint64_t pool_chunk;      /* the top chunk's address, 0 for none */
static uint32_t pool_chunk_used; /* the entries of the top chunk, 0 to CHUNK_ENTRIES */
static uint32_t pool_backs;      /* the pages given back and not taken, chunks among them */
static uint32_t pool_next;
static uint32_t pool_first; /* the first page after .bss */
static uint32_t pool_end;   /* RAM's end */
#define POOL_BOOT_FIRST ((uint32_t)((SYS_BOOT_BLOCK_IPA - SYS_CELL_RAM_IPA) / SYS_PAGE_SIZE))
#define POOL_BOOT_END   ((uint32_t)((SYS_BOOT_END - SYS_CELL_RAM_IPA) / SYS_PAGE_SIZE))

/* Per stack, one past the highest page mapped since its last trim: the
 * bound of trim's scan. And the live level-3 tables of every stack. */
static uint32_t stack_high[SYS_DATA_STACKS_MAX];
static uint32_t l3_tables;

static uint64_t page_ipa(uint32_t page) {
    return SYS_CELL_RAM_IPA + (uint64_t)page * SYS_PAGE_SIZE;
}

static uint32_t page_of(uint64_t desc) {
    return (uint32_t)(((desc & DESC_ADDR) - SYS_CELL_RAM_IPA) / SYS_PAGE_SIZE);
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

/* A zero page of the pool for a table of the window region
 * (cell/mmu_window.c), which keeps it: its address, or 0 when the pool has
 * none. Zeroed as a stack's table is (map_page), and at once, so that the
 * pool's pages are touched in the order they leave it (cell/sys.h,
 * SYS_CELL_RAM_SIZE). Not from the page-in: nothing here touches a data
 * stack, so no stack's fault is taken inside it. sv may refuse the page's
 * unit of RAM at the zeroing, past the slot's share or the machine's
 * room, which ends the cell with sv's line and a fault record. */
uint64_t cell_pool_table(void) {
    if (pool_left() == 0) {
        return 0;
    }
    uint64_t ipa = page_ipa(pool_take());
    memset((void*)(uintptr_t)ipa, 0, SYS_PAGE_SIZE);
    return ipa;
}

/* Called from cell_init: what the handler relies on. The count is within
 * the tables, .bss ended inside RAM with room for the pool, and the pool
 * is every page between them, none handed out. The level-2 tables are
 * zero because .bss is. */
void cell_stack_init(void) {
    cell_assert(cell_stack_count <= SYS_DATA_STACKS_MAX);
    uint64_t bss_end = (uint64_t)(uintptr_t)__bss_end;
    cell_assert(bss_end > SYS_CELL_RAM_IPA && bss_end + SYS_POOL_MIN <= SYS_BOOT_BLOCK_IPA);
    /* The binary's word, the blocks sv committed at the start (cell/sys.h,
     * SYS_BINARY_RAM), which cell/cell.ld computes from numbers it mirrors:
     * the blocks the binary, .bss and SYS_POOL_MIN of the pool take. One
     * too small would leave tables in .bss outside every memslot, where
     * the walker's read of one is an abort the host makes with no exit. */
    uint64_t word = *(const volatile uint64_t*)(uintptr_t)(SYS_CELL_RAM_IPA + SYS_BINARY_RAM);
    uint64_t taken =
        (bss_end + SYS_POOL_MIN - SYS_CELL_RAM_IPA + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    cell_assert(word == taken && word <= SYS_RAM_BLOCKS_MAX);
    /* Zero as .bss is, which no code here made it: sv's RAM for a cell is
     * zero outside the binary (cell/sys.h). RAM that held a last cell's
     * runtime would have its counts here. */
    cell_assert(pool_next == 0 && pool_backs == 0 && pool_chunk == 0 && l3_tables == 0);
    pool_first = (uint32_t)((bss_end - SYS_CELL_RAM_IPA + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    pool_end = (uint32_t)(SYS_CELL_RAM_SIZE / SYS_PAGE_SIZE);
    cell_assert(pool_first + SYS_POOL_MIN / SYS_PAGE_SIZE <= POOL_BOOT_FIRST);
    /* Decision: handed out from the lowest page up, so that a growing
     * stack walks RAM upward through blocks the cell has not touched,
     * which is what the first-touch number measures. */
    pool_next = pool_first;
}

/* Page p of stack k from the pool, with its level-3 table first when the
 * 2 MiB has none. The faulting page's entry must be invalid (the fault said
 * so); a page after it may be mapped already, and is left alone. Returns 0
 * when the pool cannot supply the pages, with nothing changed. */
static int map_page(uint32_t k, uint32_t p, int faulting) {
    uint64_t* l2 = &cell_l2_stack[k][p / 512];
    cell_assert(*l2 == 0 || (*l2 & 0x3) == PT_TABLE);
    uint32_t need = *l2 == 0 ? 2 : 1;
    if (pool_left() < need) {
        return 0;
    }
    if (*l2 == 0) {
        uint32_t t = pool_take();
        /* Decision: a page taken for a table is zeroed, since the walker
         * reads all of it and a page from the pool holds what its last user
         * left; a data page is not, since nothing reads a stack above its
         * top. */
        memset((void*)(uintptr_t)page_ipa(t), 0, SYS_PAGE_SIZE);
        l3_tables++;
        cell_assert(l3_tables <= L3_TABLES_MAX);
        *l2 = page_ipa(t) | PT_TABLE;
    }
    uint64_t* l3 = (uint64_t*)(uintptr_t)(*l2 & DESC_ADDR);
    uint64_t* e = &l3[p % 512];
    if (*e != 0) {
        cell_assert(!faulting && (*e & 0x3) == PT_PAGE);
        return 1;
    }
    *e = page_ipa(pool_take()) | STACK_PAGE;
    if (p + 1 > stack_high[k]) {
        stack_high[k] = p + 1;
    }
    return 1;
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

/* The pool is empty: one line through WRITE, before the record path. */
static void say_empty(uint32_t k, uint64_t byte) {
    char     line[96];
    uint64_t n = put_str(line, "cell: stack ");
    n += put_u64(line + n, k);
    n += put_str(line + n, ": the pool is empty at byte ");
    n += put_u64(line + n, byte);
    n += put_str(line + n, "\n");
    cell_write(line, n);
}

/* Called from cell/vectors.S for a translation fault at level 2 or 3 at far,
 * inside the usable 2 GiB of a declared stack (the assembly checked the
 * syndrome, the guard bit and the count). Maps the touched page and up to
 * SYS_DATA_STACK_PAGES_PER_FAULT - 1 after it that are unmapped and inside
 * the stack. Returns 0 with the page mapped; or 1, with the message
 * written, when the pool is empty, and the caller takes the record path. */
/* The address the page-in is paging in, 0 when it runs not: read by the
 * vectors and cell_stack_refused when sv refuses a unit of RAM the
 * page-in's own store reaches, a level-3 table's (cell/vectors.S). */
uint64_t cell_paging_far;

/* A unit of RAM sv refused a stack, said before the fault record
 * (cell/sys.h, SYS_CELL_RAM_SIZE): sv handed the store back as a
 * synchronous external abort, Arm ARM "ISS encoding for an exception from
 * a Data Abort", EC 0b100101 with DFSC 0b010000, whose FAR_EL1 is the
 * stack's address the program touched, or a level-3 table's when the
 * page-in was storing it, whose stack's address is cell_paging_far. Any
 * other fault, one outside every declared stack, and one in the guard
 * below the native stack, a frame of the page-in's that overflowed it,
 * which sv's line names, say nothing here. */
void cell_stack_refused(const struct sys_fault* fault) {
    if ((fault->esr >> 26) != 0x25 || (fault->esr & 0x3f) != 0x10) {
        return;
    }
    if (fault->far >= SYS_BOOT_BLOCK_IPA && fault->far < SYS_STACK_BOTTOM) {
        return;
    }
    uint64_t at = cell_paging_far != 0 ? cell_paging_far : fault->far;
    uint64_t off = at - SYS_DATA_STACK_VA;
    if (at < SYS_DATA_STACK_VA || off / SYS_DATA_STACK_STRIDE >= cell_stack_count
        || off % SYS_DATA_STACK_STRIDE >= SYS_DATA_STACK_SIZE)
    {
        return;
    }
    char     line[96];
    uint64_t n = put_str(line, "cell: stack ");
    n += put_u64(line + n, off / SYS_DATA_STACK_STRIDE);
    n += put_str(line + n, ": sv has no RAM for byte ");
    n += put_u64(line + n, off % SYS_DATA_STACK_STRIDE);
    n += put_str(line + n, "\n");
    cell_write(line, n);
}

int64_t cell_stack_fault(uint64_t far) {
    cell_fault_depth = 1; /* a fault in here takes the last-resort path */
    cell_paging_far = far;
    uint64_t off = far - SYS_DATA_STACK_VA;
    uint32_t k = (uint32_t)(off / SYS_DATA_STACK_STRIDE);
    uint64_t in = off % SYS_DATA_STACK_STRIDE;
    cell_assert(k < cell_stack_count && k < SYS_DATA_STACKS_MAX && in < SYS_DATA_STACK_SIZE);
    uint32_t page = (uint32_t)(in / SYS_PAGE_SIZE);
    if (!map_page(k, page, 1)) {
        say_empty(k, in);
        cell_paging_far = 0;
        cell_fault_depth = 0;
        return 1;
    }
    /* Bound: SYS_DATA_STACK_PAGES_PER_FAULT - 1 more. */
    for (uint32_t i = 1; i < SYS_DATA_STACK_PAGES_PER_FAULT && page + i < PAGES_PER_STACK; i++) {
        if (!map_page(k, page + i, 0)) {
            break; /* the touched page is mapped; the rest were a favor */
        }
    }
    __asm__ volatile("dsb ishst" ::: "memory"); /* the descriptors reach the walker */
    cell_paging_far = 0;
    cell_fault_depth = 0;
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
    for (uint32_t i = 0; i < 512; i++) {
        if (table[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* Decision: top is a byte offset and the page holding byte top - 1 stays,
 * so that a program trims to its stack's top and keeps what it holds. The
 * scan runs to the high-water mark, not the stack's end. A level-3 table left with
 * no page goes back to the pool, so that a stack holds the tables its
 * pages need and no more pool than that.
 *
 * Decision: the TLB is invalidated only in the 2 MiB of the stack that had
 * a level-3 table when the trim came (had, a bit each), since a TLB holds
 * an entry only of a page that was mapped. By every page of the span
 * instead, a stack with its first page and its last mapped took 62 ms to
 * trim, as long as one with every page of its 2 GiB
 * (docs/measurements/trim-span.md). */
void cell_stack_trim(uint32_t k, uint64_t top) {
    cell_assert(k < cell_stack_count && top <= SYS_DATA_STACK_SIZE);
    uint32_t first = (uint32_t)((top + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    uint32_t high = stack_high[k];
    if (first >= high) {
        return;
    }
    uint64_t had[STACK_L2_ENTRIES / 64];
    memset(had, 0, sizeof had);
    /* Bound: high - first pages, at most PAGES_PER_STACK. */
    for (uint32_t p = first; p < high; p++) {
        uint64_t* l2 = &cell_l2_stack[k][p / 512];
        if (*l2 == 0) {
            p |= 511; /* no table: on to the next 2 MiB */
            continue;
        }
        had[p / 512 / 64] |= UINT64_C(1) << (p / 512 % 64);
        cell_assert((*l2 & 0x3) == PT_TABLE);
        uint64_t* l3 = (uint64_t*)(uintptr_t)(*l2 & DESC_ADDR);
        uint64_t* e = &l3[p % 512];
        if (*e != 0) {
            cell_assert((*e & 0x3) == PT_PAGE);
            uint32_t page = page_of(*e);
            *e = 0;
            pool_give(page);
        }
        if ((p % 512 == 511 || p + 1 == high) && table_empty(l3)) {
            uint32_t table = page_of(*l2);
            *l2 = 0;
            pool_give(table);
            cell_assert(l3_tables > 0);
            l3_tables--;
        }
    }
    stack_high[k] = first;
    /* Valid to invalid: the zeroed entries reach the walker, then no TLB
     * holds the pages or the freed tables' entries. */
    __asm__ volatile("dsb ishst" ::: "memory");
    uint64_t base = SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE;
    for (uint32_t p = first; p < high; p++) { /* Bound: as the scan's */
        if (((had[p / 512 / 64] >> (p / 512 % 64)) & 1) == 0) {
            p |= 511; /* it had no table, so no page: no entry to invalidate */
            continue;
        }
        uint64_t arg = ((base + (uint64_t)p * SYS_PAGE_SIZE) >> 12) & ((SYS_U64(1) << 44) - 1);
        __asm__ volatile("tlbi vaae1is, %0" : : "r"(arg) : "memory");
    }
    __asm__ volatile("dsb ish\n\tisb" ::: "memory");
}
