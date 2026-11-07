/* cell/mmu_window.c: Memory objects in the window region. docs/m1.md 2.2, 2.5.
 *
 * The constant tables (cell/mmu.S) point level-1 entry 2 at cell_l2_window,
 * a zero level-2 table in .bss, and cell_l3_window is a pool of one zero
 * level-3 table per 2 MiB of the window. cell_mem_map asks sv for the IPA
 * and installs 4 KiB Normal pages with the rights sv reported, then does the
 * TLB maintenance for the range. Everything here runs with the MMU on.
 *
 * Arm ARM references: "Translation table walks" (a store to a descriptor is
 * made visible to the walker by DSB); TLBI VAAE1IS ("TLB maintenance
 * instructions": all ASIDs, EL1&0 regime, Inner Shareable, by VA);
 * "Ordering and completion of TLB maintenance instructions" (DSB ISH then
 * ISB after). The entries go from invalid to valid, which needs no
 * break-before-make. */
#include "cell/cell.h"
#include "cell/pgtable.h"

extern uint64_t cell_l2_window[512];                    /* cell/mmu.S */
extern uint64_t cell_l3_window[SYS_WINDOW_TABLES][512]; /* cell/mmu.S */

/* sv writes MEM_MAP's report here: it has to be in the cell's RAM. */
static struct sys_mem_info map_info;

int64_t cell_mem_create(uint64_t size) {
    return hcall(SYS_OP_MEM_CREATE, size, 0, 0, 0, 0, 0);
}

/* [ipa, ipa + size) inside the window, as pages with rights. */
static void install_pages(uint64_t ipa, uint64_t size, uint64_t rights) {
    cell_assert(ipa % SYS_PAGE_SIZE == 0 && size % SYS_PAGE_SIZE == 0 && size != 0);
    cell_assert(ipa >= SYS_WINDOW_IPA && size <= SYS_WINDOW_IPA + SYS_WINDOW_SIZE - ipa);
    uint64_t attrs = PT_PAGE | PT_ATTR_NORMAL | PT_SH_INNER | PT_AF | PT_PXN | PT_UXN;
    attrs |= (rights & SYS_RIGHT_WRITE) ? PT_AP_RW_EL1 : PT_AP_RO_EL1;
    /* Bound: at most SYS_WINDOW_SIZE / SYS_PAGE_SIZE pages. */
    for (uint64_t off = 0; off < size; off += SYS_PAGE_SIZE) {
        uint64_t pa = ipa + off;
        uint64_t l2 = (pa - SYS_WINDOW_IPA) >> 21;
        uint64_t l3 = ((pa - SYS_WINDOW_IPA) >> 12) & 511;
        if (cell_l2_window[l2] == 0) {
            cell_l2_window[l2] = (uint64_t)(uintptr_t)cell_l3_window[l2] | PT_TABLE;
        }
        uint64_t entry = pa | attrs;
        /* Only a second MEM_MAP of the same handle lands on a filled entry. */
        cell_assert(cell_l3_window[l2][l3] == 0 || cell_l3_window[l2][l3] == entry);
        cell_l3_window[l2][l3] = entry;
    }
    __asm__ volatile("dsb ishst" ::: "memory"); /* descriptors visible to the walker */
    for (uint64_t off = 0; off < size; off += SYS_PAGE_SIZE) {
        __asm__ volatile("tlbi vaae1is, %0" : : "r"((ipa + off) >> 12) : "memory");
    }
    __asm__ volatile("dsb ish\n\tisb" ::: "memory");
}

void* cell_mem_map(int64_t handle, struct sys_mem_info* info) {
    int64_t r = hcall(SYS_OP_MEM_MAP, (uint64_t)handle, (uint64_t)(uintptr_t)&map_info, 0, 0, 0, 0);
    if (r < 0) {
        return NULL;
    }
    install_pages((uint64_t)r, map_info.size, map_info.rights);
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
    if (r < 0) {
        return NULL;
    }
    install_pages((uint64_t)r, map_info.size, map_info.rights);
    if (info != NULL) {
        *info = map_info;
    }
    return (void*)(uintptr_t)r;
}

int64_t cell_display_present(int64_t handle, uint32_t buffer) {
    return hcall(SYS_OP_DISPLAY_PRESENT, (uint64_t)handle, buffer, 0, 0, 0, 0);
}
