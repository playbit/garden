/* cell/stack.c: the data stacks (docs/lang.md 3, docs/stacks.md). The page
 * pool, every free page of RAM from the end of .bss to the bottom of the
 * native stack; the page-in that cell/vectors.S calls for a translation
 * fault inside a declared stack, which maps a page from the pool at the
 * touched address, with a level-3 table first when its 2 MiB has none;
 * trim, which unmaps a stack above a byte and gives the pages back; and the
 * declaration symbol. The stacks' level-2 tables are in .bss (cell/mmu.S),
 * one per possible stack, and the constant level-1 table points at them.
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

extern uint64_t cell_l2_stack[SYS_DATA_STACKS_MAX][512]; /* cell/mmu.S */
extern uint8_t  __bss_end[];                             /* cell/cell.ld */

/* Decision: weak, so that a C app that declares no stacks defines nothing
 * and runs as before; an app, or the C the compiler emits, defines it
 * strong and the linker takes that one. The runtime's one weak symbol. */
__attribute__((weak)) const uint32_t cell_stack_count = 0;

/* A stack page: RAM's attributes (cell/mmu.S, RAM_BLOCK) as a page
 * descriptor, with execute never, since a data stack holds data. */
#define STACK_PAGE (PT_PAGE | PT_ATTR_NORMAL | PT_AP_RW_EL1 | PT_SH_INNER | PT_AF | PT_PXN | PT_UXN)
#define DESC_ADDR \
    SYS_U64(0x0000FFFFFFFFF000) /* bits[47:12]: the next table's or the page's address */
#define PAGES_PER_STACK (SYS_DATA_STACK_SIZE / SYS_PAGE_SIZE)
/* Live level-3 tables at most: one per stack for its first 2 MiB, and one
 * more per block of RAM, since every further table maps 2 MiB of pool. */
#define L3_TABLES_MAX (SYS_DATA_STACKS_MAX + SYS_CELL_RAM_SIZE / SYS_BLOCK_SIZE)

/* The pool as a stack of page numbers: pool[pool_free - 1] is the next page
 * out, and a page given back is the next page out. Page numbers are the
 * page's index in RAM, in [pool_first, pool_end). */
static uint16_t pool[SYS_POOL_PAGES_MAX];
static uint32_t pool_free;
static uint32_t pool_first; /* the first page after .bss */
static uint32_t pool_end;   /* the native stack's bottom */
_Static_assert(
    sizeof pool == 2 * SYS_POOL_PAGES_MAX, "the pool array is 32 KiB of 16-bit page numbers");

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

static uint32_t pool_take(void) {
    cell_assert(pool_free > 0); /* the caller checked */
    uint32_t page = pool[--pool_free];
    cell_assert(page >= pool_first && page < pool_end);
    return page;
}

static void pool_give(uint32_t page) {
    cell_assert(page >= pool_first && page < pool_end);
    cell_assert(pool_free < pool_end - pool_first);
    pool[pool_free++] = (uint16_t)page;
}

/* Called from cell_init: what the handler relies on. The count is within
 * the tables, .bss ended inside RAM with room for the pool, and the pool
 * lists every free page once. The level-2 tables are zero because .bss is. */
void cell_stack_init(void) {
    cell_assert(cell_stack_count <= SYS_DATA_STACKS_MAX);
    uint64_t bss_end = (uint64_t)(uintptr_t)__bss_end;
    cell_assert(bss_end > SYS_CELL_RAM_IPA && bss_end + SYS_POOL_MIN <= SYS_STACK_BOTTOM);
    pool_first = (uint32_t)((bss_end - SYS_CELL_RAM_IPA + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    pool_end = (uint32_t)((SYS_STACK_BOTTOM - SYS_CELL_RAM_IPA) / SYS_PAGE_SIZE);
    cell_assert(pool_end <= SYS_POOL_PAGES_MAX);
    cell_assert(pool_end - pool_first >= SYS_POOL_MIN / SYS_PAGE_SIZE);
    /* Zero as .bss is, which no code here made it: sv's RAM for a cell is
     * zero outside the image (cell/sys.h). RAM that held a last cell's
     * runtime would have its counts here. */
    cell_assert(pool_free == 0 && l3_tables == 0);
    /* Decision: the highest page goes in first, so that pages come out
     * lowest first and a growing stack walks RAM upward through blocks the
     * cell has not touched, which is what the first-touch number measures.
     * Bound: pool_end - pool_first, at most SYS_POOL_PAGES_MAX. */
    for (uint32_t page = pool_end; page > pool_first; page--) {
        pool[pool_free++] = (uint16_t)(page - 1);
    }
}

/* Decision: a page taken for a table is zeroed, since the walker reads all
 * of it and a page from the pool holds what its last user left; a data page
 * is not, since nothing reads a stack above its top. 512 stores, not the
 * runtime's memset, which is a byte loop. */
static void zero_table(uint64_t* table) {
    for (uint32_t i = 0; i < 512; i++) {
        table[i] = 0;
    }
}

/* Page p of stack k from the pool, with its level-3 table first when the
 * 2 MiB has none. The faulting page's entry must be invalid (the fault said
 * so); a page after it may be mapped already, and is left alone. Returns 0
 * when the pool cannot supply the pages, with nothing changed. */
static int map_page(uint32_t k, uint32_t p, int faulting) {
    uint64_t* l2 = &cell_l2_stack[k][p / 512];
    cell_assert(*l2 == 0 || (*l2 & 0x3) == PT_TABLE);
    uint32_t need = *l2 == 0 ? 2 : 1;
    if (pool_free < need) {
        return 0;
    }
    if (*l2 == 0) {
        uint32_t  t = pool_take();
        uint64_t* table = (uint64_t*)(uintptr_t)page_ipa(t);
        zero_table(table);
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
 * inside the usable GiB of a declared stack (the assembly checked the
 * syndrome, the guard bit and the count). Maps the touched page and up to
 * SYS_DATA_STACK_PAGES_PER_FAULT - 1 after it that are unmapped and inside
 * the stack. Returns 0 with the page mapped; or 1, with the message
 * written, when the pool is empty, and the caller takes the record path. */
int64_t cell_stack_fault(uint64_t far) {
    cell_fault_depth = 1; /* a fault in here takes the last-resort path */
    uint64_t off = far - SYS_DATA_STACK_VA;
    uint32_t k = (uint32_t)(off / SYS_DATA_STACK_STRIDE);
    uint64_t in = off % SYS_DATA_STACK_STRIDE;
    cell_assert(k < cell_stack_count && k < SYS_DATA_STACKS_MAX && in < SYS_DATA_STACK_SIZE);
    uint32_t page = (uint32_t)(in / SYS_PAGE_SIZE);
    if (!map_page(k, page, 1)) {
        say_empty(k, in);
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
    cell_fault_depth = 0;
    return 0;
}

void* cell_stack_base(uint32_t k) {
    cell_assert(k < cell_stack_count);
    return (void*)(uintptr_t)(SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE);
}

uint64_t cell_pool_free(void) {
    return pool_free;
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
 * scan runs to the high-water mark, not the GiB. A level-3 table left with
 * no page goes back to the pool, so that the live tables stay within
 * L3_TABLES_MAX whatever a program does. */
void cell_stack_trim(uint32_t k, uint64_t top) {
    cell_assert(k < cell_stack_count && top <= SYS_DATA_STACK_SIZE);
    uint32_t first = (uint32_t)((top + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    uint32_t high = stack_high[k];
    if (first >= high) {
        return;
    }
    /* Bound: high - first pages, at most PAGES_PER_STACK. */
    for (uint32_t p = first; p < high; p++) {
        uint64_t* l2 = &cell_l2_stack[k][p / 512];
        if (*l2 == 0) {
            p |= 511; /* no table: on to the next 2 MiB */
            continue;
        }
        cell_assert((*l2 & 0x3) == PT_TABLE);
        uint64_t* l3 = (uint64_t*)(uintptr_t)(*l2 & DESC_ADDR);
        uint64_t* e = &l3[p % 512];
        if (*e != 0) {
            cell_assert((*e & 0x3) == PT_PAGE);
            pool_give(page_of(*e));
            *e = 0;
        }
        if ((p % 512 == 511 || p + 1 == high) && table_empty(l3)) {
            pool_give(page_of(*l2));
            *l2 = 0;
            cell_assert(l3_tables > 0);
            l3_tables--;
        }
    }
    stack_high[k] = first;
    /* Valid to invalid: the zeroed entries reach the walker, then no TLB
     * holds the pages or the freed tables' entries. */
    __asm__ volatile("dsb ishst" ::: "memory");
    uint64_t base = SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE;
    for (uint32_t p = first; p < high; p++) {
        uint64_t arg = ((base + (uint64_t)p * SYS_PAGE_SIZE) >> 12) & ((SYS_U64(1) << 44) - 1);
        __asm__ volatile("tlbi vaae1is, %0" : : "r"(arg) : "memory");
    }
    __asm__ volatile("dsb ish\n\tisb" ::: "memory");
}
