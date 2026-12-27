/* Sparse data stacks. Each stack page aliases one page of cell-owned RAM.
 * Bedrock installs and revokes those aliases in the Linux task. */
#include "cell/cell.h"
#include "cell/task.h"

extern uint8_t __bss_end[];

/* Decision: weak, so that a C app that declares no stacks defines nothing
 * and runs as before; an app, or the C the compiler emits, defines it
 * strong and the linker takes that one. One of the runtime's two weak
 * symbols, with cell_starts_itself (cell/hcall.c). */
__attribute__((weak)) const uint32_t cell_stack_count = 0;

/* One page of RAM holds the 512 backing addresses for each populated
 * 2 MiB range of a stack. Zero denotes a hole. Bedrock owns the actual PTEs. */
#define PAGES_PER_STACK  (SYS_DATA_STACK_SIZE / SYS_PAGE_SIZE)
#define PAGES_PER_GROUP  (SYS_PAGE_SIZE / sizeof(uint64_t))
#define GROUPS_PER_STACK (PAGES_PER_STACK / PAGES_PER_GROUP)
_Static_assert(PAGES_PER_GROUP % SYS_STACK_GRANT_PAGES == 0, "a grant fits one directory");
static uint64_t* groups[SYS_DATA_STACKS_MAX][GROUPS_PER_STACK];
static uint64_t  ram_end; /* end of the last RAM unit known mapped by Bedrock */
/* The pool: the pages never handed out, [pool_next, pool_end), handed
 * out upward; and the pages given back, a stack, the last given back the
 * next out. Page numbers are the page's index in RAM, in
 * [pool_first, pool_end), and never one of the boot state's block,
 * [POOL_BOOT_FIRST, POOL_BOOT_END), which the bump steps over (cell/sys.h,
 * SYS_BOOT_END). Upward, and no other way: Bedrock commits RAM past the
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

/* A buffer whose elements keep slices puts them in the stack's second half
 * (lang/emit.c, G_HELD_SPLIT), so a stack can have pages at the start of
 * both. For each half, one past its highest mapped page, counted from the
 * half's start. They bound the scans, show where each half grows, and tell a
 * few pages in both from a large value. */
#define PAGES_PER_HALF (PAGES_PER_STACK / 2)
static uint32_t        half_high[SYS_DATA_STACKS_MAX][2];
static uint32_t* const offers = ((struct sys_ring*)(uintptr_t)SYS_RING_IPA)->stack_offer;

/* A program that does not claim its stacks holds all of them. */
__attribute__((weak)) uint64_t cell_stack_used = UINT64_MAX;
uint64_t                       cell_stack_stale;
/* The stacks with a page that is not offered. */
static uint64_t mapped;

/* A stack with no more pages than these comes back as it is, with no call,
 * so small values over the tails of large ones hold at most 4 MiB. */
#define WARM_PAGES ((uint32_t)(CELL_STACK_WARM / SYS_PAGE_SIZE))

static uint32_t stack_offer(uint32_t k) {
    return __atomic_load_n(&offers[k], __ATOMIC_ACQUIRE);
}

static uint32_t keep_pages(uint32_t offer) {
    uint32_t word = offer & ~SYS_STACK_EVICTED;
    cell_assert(word > 0 && word <= PAGES_PER_STACK);
    return word - 1;
}

/* One past the highest mapped page of stack k. */
static uint32_t stack_high(uint32_t k) {
    return half_high[k][1] != 0 ? PAGES_PER_HALF + half_high[k][1] : half_high[k][0];
}

/* After every change to stack k's pages or to its offer. A buffer that
 * reuses a stack offers only the last value's tail, so a stack is done
 * with offering once its offer starts at the first page. */
static void note_pages(uint32_t k) {
    uint64_t bit = UINT64_C(1) << k;
    uint32_t offer = stack_offer(k);
    int      stale = offer != 0 || half_high[k][0] + half_high[k][1] > WARM_PAGES;
    int      kept = offer != 0 ? keep_pages(offer) != 0 : stack_high(k) != 0;
    cell_stack_stale = stale ? cell_stack_stale | bit : cell_stack_stale & ~bit;
    mapped = kept ? mapped | bit : mapped & ~bit;
}

static void trim_pages(uint32_t k, uint32_t first, int private_slot);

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
 * initial blocks that Bedrock committed before it let the launcher run the app. */
void cell_stack_init(void) {
    cell_assert(cell_stack_count <= SYS_DATA_STACKS_MAX);
    uint64_t bss_end = (uint64_t)(uintptr_t)__bss_end;
    cell_assert(bss_end > SYS_CELL_RAM_IPA && bss_end + SYS_POOL_MIN <= SYS_BOOT_BLOCK_IPA);
    /* The binary's word, the blocks Bedrock committed at the start (cell/sys.h,
     * SYS_BINARY_RAM), which cell/cell.ld computes from numbers it mirrors:
     * the blocks the binary, .bss and SYS_POOL_MIN of the pool take. One
     * too small would leave part of .bss outside the initial mapping. */
    uint64_t word = *(const volatile uint64_t*)(uintptr_t)(SYS_CELL_RAM_IPA + SYS_BINARY_RAM);
    uint64_t taken =
        (bss_end + SYS_POOL_MIN - SYS_CELL_RAM_IPA + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    cell_assert(word == taken && word <= SYS_RAM_BLOCKS_MAX);
    /* Zero as .bss is, which no code here made it: Bedrock's RAM for a cell is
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

/* Use idle backing before asking Bedrock to commit another RAM unit. A stack
 * evicted while the cell slept already has its aliases revoked. */
static void make_pool_room(uint32_t need) {
    uint32_t next = pool_next == POOL_BOOT_FIRST ? POOL_BOOT_END : pool_next;
    uint32_t end = page_of(ram_end);
    if (pool_backs >= need || (next < end && end - next >= need - pool_backs)) {
        return;
    }
    cell_stack_offer_free();
    for (uint32_t n = 0; n < cell_stack_count && pool_backs < need; n++) {
        uint32_t victim = cell_stack_count;
        for (uint32_t k = 0; k < cell_stack_count; k++) {
            uint32_t offer = stack_offer(k);
            if (offer & SYS_STACK_EVICTED) {
                victim = k; /* already revoked: no Bedrock call */
                break;
            }
            if (offer && victim == cell_stack_count) {
                victim = k;
            }
        }
        if (victim == cell_stack_count) {
            break;
        }
        trim_pages(victim, keep_pages(stack_offer(victim)), 1);
    }
}

static enum map_result map_page(uint32_t k, uint32_t p) {
    uint64_t** group = &groups[k][p / PAGES_PER_GROUP];
    uint32_t   need = *group == NULL ? 2 : 1;
    make_pool_room(need);
    if (pool_left() < need) {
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
    uint32_t  first = page_of(backing);
    uint32_t  count = 1;
    uint32_t* high = &half_high[k][p / PAGES_PER_HALF];
    if (p % PAGES_PER_HALF == *high && p % PAGES_PER_GROUP != 0 && entry[-1] != 0) {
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
    uint32_t end = p % PAGES_PER_HALF + granted; /* a grant stays in one directory */
    if (end > *high) {
        *high = end;
        note_pages(k);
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
        line + n,
        why == POOL_EMPTY ? ": the pool is empty at byte " : ": Bedrock has no RAM for byte ");
    n += put_u64(line + n, byte);
    n += put_str(line + n, "\n");
    cell_write(line, n);
}

int64_t cell_stack_fault(uint64_t far) {
    uint64_t off = far - SYS_DATA_STACK_VA;
    uint32_t k = (uint32_t)(off / SYS_DATA_STACK_STRIDE);
    uint64_t in = off % SYS_DATA_STACK_STRIDE;
    cell_assert(k < cell_stack_count && in < SYS_DATA_STACK_SIZE);
    uint32_t page = (uint32_t)(in / SYS_PAGE_SIZE);
    /* Withdraw the old offer before a new range grant. Otherwise a stop
     * between the grant and recording its pages could revoke the old suffix
     * and leave new aliases at addresses the runtime is about to recycle. */
    cell_stack_withdraw(k);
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

/* Fresh pages from the pool's frontier, never ones given back, which lie
 * apart: zero, as RAM no one has handed out is (cell/sys.h,
 * SYS_CELL_RAM_SIZE), and committed before they are returned, every unit
 * up to the run's end asked of Bedrock in order. A run that would reach the
 * boot state's block begins after it, and the pages it steps over below
 * the block are no one's: at most a run's, once a cell. Unlike a stack's
 * page, a run takes nothing given back, which lies apart: at its slot's
 * share it is refused where a stack fault would be served from them.
 * Bound: the units from ram_end to the run's end. */
void* cell_pool_run(uint32_t pages) {
    cell_assert(pages > 0 && pages <= pool_end - pool_first);
    uint32_t first = pool_next;
    if (first < POOL_BOOT_END && first + pages > POOL_BOOT_FIRST) {
        first = POOL_BOOT_END;
    }
    if (pages > pool_end - first) {
        return NULL;
    }
    uint64_t end = page_ipa(first + pages);
    while (ram_end < end) {
        if (ram_end == SYS_BOOT_BLOCK_IPA) {
            ram_end = SYS_BOOT_END; /* the boot state's, committed at the start */
            continue;
        }
        uint32_t unit = sys_ram_unit_of(ram_end - SYS_CELL_RAM_IPA);
        if (!task_page_fault(ram_end, 1)) {
            return NULL; /* a refused RAM unit ends this cell */
        }
        ram_end = SYS_CELL_RAM_IPA + sys_ram_unit_offset(unit) + sys_ram_unit_size(unit);
    }
    pool_next = first + pages;
    cell_assert(pool_next <= pool_end && ram_end >= end);
    cell_assert(first >= POOL_BOOT_END || pool_next <= POOL_BOOT_FIRST);
    return (void*)(uintptr_t)page_ipa(first);
}

static int table_empty(const uint64_t* table) {
    for (uint32_t i = 0; i < PAGES_PER_GROUP; i++) {
        if (table[i] != 0) {
            return 0;
        }
    }
    return 1;
}

/* Recycle backing only after Bedrock has revoked the aliases: in one half
 * of stack k, from its page first on. Skip holes in the cell's own
 * directory. Data pages keep their same-cell contents. */
static void recycle_half(uint32_t k, uint32_t half, uint32_t first) {
    uint32_t start = half * PAGES_PER_HALF;
    uint32_t high = start + half_high[k][half];
    for (uint32_t p = start + first; p < high; p++) {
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
    if (first < half_high[k][half]) {
        half_high[k][half] = first;
    }
}

/* The same for all of stack k from page first on. */
static void recycle(uint32_t k, uint32_t first) {
    recycle_half(k, 0, first < PAGES_PER_HALF ? first : PAGES_PER_HALF);
    recycle_half(k, 1, first > PAGES_PER_HALF ? first - PAGES_PER_HALF : 0);
}

/* Publish the new boundary before the first write it protects. The only
 * competing transition is Bedrock tagging the previous word while we are stopped.
 * On that race, consume the exact cut before offering any surviving tail. */
static void offer_tail(uint32_t k, uint32_t old, uint32_t first) {
    cell_assert(k < cell_stack_count && first <= PAGES_PER_STACK);
    uint32_t next = first < stack_high(k) ? first + 1 : 0;
    if (!(old & SYS_STACK_EVICTED)
        && (old == next
            || __atomic_compare_exchange_n(
                &offers[k], &old, next, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)))
    {
        note_pages(k);
        return;
    }
    cell_assert(old & SYS_STACK_EVICTED);
    uint32_t cut = keep_pages(old);
    if (cut < stack_high(k)) {
        recycle(k, cut);
    }
    __atomic_store_n(&offers[k], first < stack_high(k) ? first + 1 : 0, __ATOMIC_RELEASE);
    note_pages(k);
}

void cell_stack_idle(uint32_t k) {
    cell_assert(k < cell_stack_count);
    offer_tail(k, stack_offer(k), 0);
}

void cell_stack_offer_free(void) {
    uint64_t idle = mapped & ~cell_stack_used;
    while (idle != 0) { /* Bound: SYS_DATA_STACKS_MAX */
        cell_stack_idle((uint32_t)__builtin_ctzll(idle));
        idle &= idle - 1;
    }
}

/* The range operation preserves queued application calls on internal trims.
 * Keep the old offer published until the kernel answers. A stopped-task
 * eviction can then cut below our requested page, including all the way to 0. */
static void trim_pages(uint32_t k, uint32_t first, int private_slot) {
    cell_assert(k < cell_stack_count && first <= PAGES_PER_STACK);
    uint32_t old = stack_offer(k);
    uint32_t high = old & SYS_STACK_EVICTED ? keep_pages(old) : stack_high(k);
    if (first < high) {
        uint64_t base = (uintptr_t)cell_stack_base(k) + (uint64_t)first * SYS_PAGE_SIZE;
        uint64_t size = (uint64_t)(high - first) * SYS_PAGE_SIZE;
        int64_t  r = private_slot ? hcall_fault(SYS_OP_STACK_UNMAP, base, size, 0, 0, 0, 0)
                                  : hcall(SYS_OP_STACK_UNMAP, base, size, 0, 0, 0, 0);
        cell_assert(r == 0);
    }
    if (old) {
        old = __atomic_exchange_n(&offers[k], 0, __ATOMIC_ACQ_REL);
        if ((old & SYS_STACK_EVICTED) && keep_pages(old) < first) {
            first = keep_pages(old);
        }
    }
    if (first < stack_high(k)) {
        recycle(k, first);
    }
    note_pages(k);
}

static uint32_t warm_pages(uint64_t size) {
    uint32_t pages = WARM_PAGES + (uint32_t)((size + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE);
    return pages < PAGES_PER_STACK ? pages : PAGES_PER_STACK;
}

void* cell_stack_activate(uint32_t k, uint64_t size) {
    cell_assert(k < cell_stack_count && size <= SYS_DATA_STACK_SIZE);
    offer_tail(k, stack_offer(k), warm_pages(size));
    return cell_stack_base(k);
}

/* Unmap one half of stack k from its page first on. Nothing is on offer. */
static void trim_half(uint32_t k, uint32_t half, uint32_t first) {
    uint32_t high = half_high[k][half];
    if (first >= high) {
        return;
    }
    uint64_t start = (uint64_t)half * PAGES_PER_HALF + first;
    int64_t  r = hcall_fault(
        SYS_OP_STACK_UNMAP,
        (uintptr_t)cell_stack_base(k) + start * SYS_PAGE_SIZE,
        (uint64_t)(high - first) * SYS_PAGE_SIZE,
        0,
        0,
        0,
        0);
    cell_assert(r == 0);
    recycle_half(k, half, first);
}

/* Take the offer back first, so that no page can go under the new value.
 * What Bedrock has not evicted by then is still mapped, and needs no call.
 * The second half keeps at most half of the warm pages, and the first the
 * rest, so that a small buffer of values with slices keeps both parts. */
void* cell_stack_held(uint32_t k, uint64_t size) {
    cell_assert(k < cell_stack_count && size <= SYS_DATA_STACK_SIZE);
    uint32_t old = __atomic_exchange_n(&offers[k], 0, __ATOMIC_ACQ_REL);
    if (old & SYS_STACK_EVICTED) {
        recycle(k, keep_pages(old));
    }
    uint32_t second = half_high[k][1] < WARM_PAGES / 2 ? half_high[k][1] : WARM_PAGES / 2;
    trim_half(k, 0, warm_pages(size) - second);
    trim_half(k, 1, second);
    note_pages(k);
    return cell_stack_base(k);
}

void cell_stack_withdraw(uint32_t k) {
    cell_assert(k < cell_stack_count);
    uint32_t offer = stack_offer(k);
    if (offer) {
        trim_pages(k, keep_pages(offer), 1);
    }
}

void cell_stack_claim(const void* end) {
    uint64_t off = (uintptr_t)end - 1 - SYS_DATA_STACK_VA;
    uint64_t k = off / SYS_DATA_STACK_STRIDE;
    uint64_t byte = off % SYS_DATA_STACK_STRIDE;
    if (k < cell_stack_count && byte < SYS_DATA_STACK_SIZE) {
        uint32_t offer = stack_offer((uint32_t)k);
        uint32_t first = (uint32_t)(byte / SYS_PAGE_SIZE) + 1;
        if (offer && keep_pages(offer) < first) {
            offer_tail((uint32_t)k, offer, first);
        }
    }
}

void cell_stack_trim(uint32_t k, uint64_t top) {
    cell_assert(k < cell_stack_count && top <= SYS_DATA_STACK_SIZE);
    trim_pages(k, (uint32_t)((top + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE), 0);
}
