/* cell/mmu_space.c: spaces in the high half (docs/m2.md 4, 5). The heap's
 * level-2 table and the four of the space slots (cell/mmu.S) take one
 * block entry per mapped block: sv maps a block's pages at a 2 MiB window
 * (SYS_SPACE_WINDOW_IPA) and the entry points the block's address at the
 * window. cell/heap.c installs the heap's blocks at SYS_HEAP_VA; other
 * spaces take a run of slots from SYS_SPACE_VA, chosen here, first fit
 * over the table of the handle each slot serves. Everything here runs with
 * the MMU on.
 *
 * Arm ARM references: "Translation table walks" (a store to a descriptor is
 * made visible to the walker by DSB); TLBI VAAE1IS ("TLB maintenance
 * instructions": all ASIDs, EL1&0 regime, Inner Shareable, by VA, with
 * VA[55:12] in register bits [43:0] and the rest zero); "Ordering and
 * completion of TLB maintenance instructions" (DSB ISH then ISB after).
 * Entries go from invalid to valid at a map, which needs no
 * break-before-make, and from valid to invalid at a close, which is the
 * break with no make after it. */
#include "cell/cell.h"
#include "cell/pgtable.h"

#define IPA(p) ((uint64_t)(uintptr_t)(p))

extern uint64_t cell_l2_heap[512];     /* cell/mmu.S */
extern uint64_t cell_l2_space[4][512]; /* cell/mmu.S */

/* sv writes SPACE_MAP's report here: it has to be in the cell's RAM. */
static struct sys_space_info map_info;

/* The handle each slot serves; 0 when free. A mapping is a run of slots. */
static int64_t slot_handle[SYS_SPACE_SLOTS];

/* The level-2 entry for the block at va, in the heap or a slot. */
static uint64_t* entry_at(uint64_t va) {
    cell_assert(va % SYS_BLOCK_SIZE == 0);
    if (va >= SYS_HEAP_VA && va - SYS_HEAP_VA < SYS_HEAP_BLOCKS_MAX * SYS_BLOCK_SIZE) {
        return &cell_l2_heap[(va - SYS_HEAP_VA) / SYS_BLOCK_SIZE];
    }
    cell_assert(va >= SYS_SPACE_VA && va - SYS_SPACE_VA < SYS_SPACE_SLOTS * SYS_BLOCK_SIZE);
    uint64_t slot = (va - SYS_SPACE_VA) / SYS_BLOCK_SIZE;
    return &cell_l2_space[slot / 512][slot % 512];
}

/* Written descriptors reach the walker, then no TLB holds the blocks. */
static void tlb_invalidate(uint64_t va, uint64_t count) {
    __asm__ volatile("dsb ishst" ::: "memory");
    for (uint64_t i = 0; i < count; i++) {
        uint64_t arg = ((va + i * SYS_BLOCK_SIZE) >> 12) & ((SYS_U64(1) << 44) - 1);
        __asm__ volatile("tlbi vaae1is, %0" : : "r"(arg) : "memory");
    }
    __asm__ volatile("dsb ish\n\tisb" ::: "memory");
}

void cell_space_install(uint64_t va, uint64_t ipa, uint64_t count, uint64_t rights) {
    cell_assert(count != 0 && ipa % SYS_BLOCK_SIZE == 0 && ipa >= SYS_SPACE_WINDOW_IPA);
    cell_assert(count <= SYS_SPACE_WINDOWS - (ipa - SYS_SPACE_WINDOW_IPA) / SYS_BLOCK_SIZE);
    uint64_t attrs = PT_BLOCK | PT_ATTR_NORMAL | PT_SH_INNER | PT_AF | PT_PXN | PT_UXN;
    attrs |= (rights & SYS_RIGHT_WRITE) ? PT_AP_RW_EL1 : PT_AP_RO_EL1;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t* e = entry_at(va + i * SYS_BLOCK_SIZE);
        cell_assert(*e == 0); /* the caller maps a block once */
        *e = (ipa + i * SYS_BLOCK_SIZE) | attrs;
    }
    tlb_invalidate(va, count);
}

int64_t cell_space_create(uint64_t blocks, uint64_t flags, uint64_t id[2]) {
    return hcall(SYS_OP_SPACE_CREATE, blocks, flags, IPA(id), 0, 0, 0);
}

int64_t cell_space_open(const uint64_t id[2]) {
    return hcall(SYS_OP_SPACE_OPEN, id[0], id[1], 0, 0, 0, 0);
}

int64_t cell_space_grow(int64_t handle, uint64_t blocks) {
    return hcall(SYS_OP_SPACE_GROW, (uint64_t)handle, blocks, 0, 0, 0, 0);
}

int64_t cell_commit(const int64_t* handles, uint64_t count, uint32_t flags) {
    return hcall_flags(SYS_OP_COMMIT, flags, IPA(handles), count, 0, 0, 0, 0);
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
 * reserved for the handle, with the handle's rights: 0, or sv's error,
 * with nothing mapped. info, when not NULL, receives sv's report. */
/* The map, live (flags 0) or a snapshot (SYS_SPACE_MAP_SNAPSHOT), whose
 * entries are read-only whatever the rights, as sv's windows are. */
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
        cell_assert(slot_handle[s0 + i] == handle && *entry_at(va + i * SYS_BLOCK_SIZE) == 0);
    }
    int64_t r = hcall(SYS_OP_SPACE_MAP, (uint64_t)handle, first, count, IPA(&map_info), flags, 0);
    if (r < 0) {
        return r;
    }
    uint64_t rights = flags != 0 ? map_info.rights & ~(uint64_t)SYS_RIGHT_WRITE : map_info.rights;
    cell_space_install(va, (uint64_t)r, count, rights);
    if (info != NULL) {
        *info = map_info;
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
void cell_space_unmap(int64_t handle) {
    cell_assert(handle > 0 && handle != cell_heap); /* the heap is for the cell's life */
    for (uint64_t s = 0; s < SYS_SPACE_SLOTS; s++) {
        if (slot_handle[s] == handle) {
            *entry_at(SYS_SPACE_VA + s * SYS_BLOCK_SIZE) = 0;
        }
    }
    __asm__ volatile("dsb ishst" ::: "memory"); /* the invalid entries reach the walker */
    for (uint64_t s = 0; s < SYS_SPACE_SLOTS; s++) {
        if (slot_handle[s] == handle) {
            uint64_t arg = ((SYS_SPACE_VA + s * SYS_BLOCK_SIZE) >> 12) & ((SYS_U64(1) << 44) - 1);
            __asm__ volatile("tlbi vaae1is, %0" : : "r"(arg) : "memory");
            slot_handle[s] = 0;
        }
    }
    __asm__ volatile("dsb ish\n\tisb" ::: "memory");
}

int64_t cell_space_close(int64_t handle) {
    cell_space_unmap(handle);
    return cell_cap_drop(handle); /* sv removes the windows */
}
