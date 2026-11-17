/* cell/mmu_window.c: Memory objects in the window region. docs/m1.md 2.2, 2.5.
 *
 * The constant tables (cell/mmu.S) point level-0 entry 1 at cell_l1_window,
 * a zero level-1 table in .bss whose first 256 entries are the region, 1 GiB
 * each. cell_mem_map asks sv for the IPA and installs the mapping with the
 * rights sv reported: each whole 2 MiB of it that begins on a block as one
 * level-2 block entry, and the rest, a mapping of less than a block and
 * the edges of one that is not whole blocks, as 4 KiB pages. sv places a
 * mapping of a block or more where its blocks are the host's (cell/sys.h,
 * SYS_WINDOW_IPA), so a block entry here is a block at stage 2 too. The
 * level-2 and level-3 tables are pages of the page pool, taken and zeroed
 * when a mapping first needs one and never given back (cell/stack.c,
 * cell_pool_table): a cell that maps nothing has none, and one that maps
 * 64 GiB has 64 of 4 KiB. Then the TLB maintenance for the range.
 * Everything here runs with the MMU on.
 *
 * Arm ARM references: "Translation table walks" (a store to a descriptor is
 * made visible to the walker by DSB); TLBI VAAE1IS ("TLB maintenance
 * instructions": all ASIDs, EL1&0 regime, Inner Shareable, by VA, whatever
 * the size of the entry that maps it); "Ordering and completion of TLB
 * maintenance instructions" (DSB ISH then ISB after). The entries go from
 * invalid to valid, which needs no break-before-make. */
#include "cell/cell.h"
#include "cell/pgtable.h"

extern uint64_t cell_l1_window[512]; /* cell/mmu.S */

/* A descriptor's address: a table's, a block's or a page's (Arm ARM,
 * "VMSAv8-64 translation table descriptor formats", bits [47:12]). */
#define DESC_ADDR SYS_U64(0x0000FFFFFFFFF000)

/* sv writes MEM_MAP's report here: it has to be in the cell's RAM. */
static struct sys_mem_info map_info;

int64_t cell_mem_create(uint64_t size) {
    return hcall(SYS_OP_MEM_CREATE, size, 0, 0, 0, 0, 0);
}

/* What one entry maps of [at, end): a block, when at begins one and all of
 * it is inside, else a page. */
static uint64_t entry_span(uint64_t at, uint64_t end) {
    return at % SYS_BLOCK_SIZE == 0 && end - at >= SYS_BLOCK_SIZE ? SYS_BLOCK_SIZE : SYS_PAGE_SIZE;
}

/* The table *entry points at, a zero page of the pool first when the entry
 * is empty: NULL when the pool has none. Never a block's entry: a block is
 * inside one mapping, whole, and an address is in one mapping. */
static uint64_t* table_at(uint64_t* entry) {
    if (*entry == 0) {
        uint64_t table = cell_pool_table();
        if (table == 0) {
            return NULL;
        }
        *entry = table | PT_TABLE;
    }
    cell_assert((*entry & 0x3) == PT_TABLE);
    return (uint64_t*)(uintptr_t)(*entry & DESC_ADDR);
}

/* [ipa, ipa + size) inside the window region, with rights: 1, or 0 when
 * the pool had no page for a table, with the entries before it installed,
 * which a second map of the handle finds as it left them. */
static int install(uint64_t ipa, uint64_t size, uint64_t rights) {
    cell_assert(ipa % SYS_PAGE_SIZE == 0 && size % SYS_PAGE_SIZE == 0 && size != 0);
    cell_assert(ipa >= SYS_WINDOW_IPA && size <= SYS_WINDOW_IPA + SYS_WINDOW_SIZE - ipa);
    uint64_t attrs = PT_ATTR_NORMAL | PT_SH_INNER | PT_AF | PT_PXN | PT_UXN;
    attrs |= (rights & SYS_RIGHT_WRITE) ? PT_AP_RW_EL1 : PT_AP_RO_EL1;
    const uint64_t end = ipa + size;
    uint64_t       done = ipa; /* one past the last entry installed */
    /* Bound: an entry a round, a block's or a page's. */
    while (done < end) {
        uint64_t* e = table_at(&cell_l1_window[(done - SYS_WINDOW_IPA) >> 30]);
        if (e == NULL) {
            break;
        }
        e = &e[(done >> 21) & 511];
        uint64_t entry = done | attrs | PT_BLOCK;
        if (entry_span(done, end) == SYS_PAGE_SIZE) {
            e = table_at(e);
            if (e == NULL) {
                break;
            }
            e = &e[(done >> 12) & 511];
            entry = done | attrs | PT_PAGE;
        }
        /* Only a second MEM_MAP of the same handle lands on a filled entry. */
        cell_assert(*e == 0 || *e == entry);
        *e = entry;
        done += entry_span(done, end);
    }
    __asm__ volatile("dsb ishst" ::: "memory"); /* descriptors visible to the walker */
    for (uint64_t at = ipa; at < done; at += entry_span(at, end)) {
        __asm__ volatile("tlbi vaae1is, %0" : : "r"(at >> 12) : "memory");
    }
    __asm__ volatile("dsb ish\n\tisb" ::: "memory");
    return done == end;
}

void* cell_mem_map(int64_t handle, struct sys_mem_info* info) {
    int64_t r = hcall(SYS_OP_MEM_MAP, (uint64_t)handle, (uint64_t)(uintptr_t)&map_info, 0, 0, 0, 0);
    if (r < 0 || !install((uint64_t)r, map_info.size, map_info.rights)) {
        return NULL;
    }
    if (info != NULL) {
        *info = map_info;
    }
    return (void*)(uintptr_t)r;
}

/* ---- The Display's frame buffers (docs/m4.md 2) ------------------------ */

/* sv writes DISPLAY_INFO's report here: it has to be in the cell's RAM. */
static struct sys_display_info display_info;

int64_t cell_display_info(int64_t handle, struct sys_display_info* info) {
    int64_t r = hcall(
        SYS_OP_DISPLAY_INFO, (uint64_t)handle, (uint64_t)(uintptr_t)&display_info, 0, 0, 0, 0);
    if (r == 0) {
        *info = display_info;
    }
    return r;
}

/* A frame buffer is a Memory object in all but how it is asked for: the
 * same pages in the window region, installed the same way. */
void* cell_display_map(int64_t handle, uint32_t buffer, struct sys_mem_info* info) {
    int64_t r = hcall(
        SYS_OP_DISPLAY_MAP, (uint64_t)handle, buffer, (uint64_t)(uintptr_t)&map_info, 0, 0, 0);
    if (r < 0 || !install((uint64_t)r, map_info.size, map_info.rights)) {
        return NULL;
    }
    if (info != NULL) {
        *info = map_info;
    }
    return (void*)(uintptr_t)r;
}

int64_t cell_display_present(int64_t handle, uint32_t buffer) {
    return hcall(SYS_OP_DISPLAY_PRESENT, (uint64_t)handle, buffer, 0, 0, 0, 0);
}
