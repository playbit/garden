/* A program's blob constants (docs/lang.md, "Slots"): where the bytes of
 * each slot are, read-only, with no copy made. A store blob is mapped where
 * the cell first uses a constant of it, so that a cell pays its slot's
 * objects for the blobs it uses alone. */
#include "cell/assets.h"
#include "cell/cell.h"

/* The blob table cell_blobs read, for cell_blob_map: the cell's handle to
 * it and its places, frozen for the cell's life. */
static struct {
    const struct sys_asset_slot* slots;
    uint64_t                     handle;
    const uint8_t*               places;
    uint32_t                     count;
} table_kept;

/* The catalog in the Memory handle, mapped read-only, or the cell exits. */
static void catalog_map(int64_t handle, struct cell_asset_catalog* catalog) {
    struct sys_mem_info info;
    const uint8_t*      bytes = cell_mem_map(handle, &info);
    if (!bytes || (info.rights & SYS_RIGHT_WRITE))
        cell_exit(SYS_E_RIGHTS);
    if (!cell_asset_catalog_read(catalog, bytes, info.size))
        cell_exit(SYS_E_BOUNDS);
}

static const uint8_t* catalog_blob(
    const struct cell_asset_catalog* catalog, const uint8_t id[32], uint64_t* length) {
    const uint8_t* bytes = cell_asset(catalog, id, length);
    if (!bytes) {
        /* A bootstrap program has the image catalog but no scoped pager. */
        if (!cell_asset_find(catalog, id, length, 1))
            cell_exit(SYS_E_BOUNDS);
        *length = 0;
        return catalog->payload;
    }
    return bytes;
}

void cell_blobs(
    uint64_t                     assets,
    const struct sys_asset_slot* slots,
    uint32_t                     count,
    const uint8_t**              bytes,
    uint64_t*                    length) {
    struct sys_mem_info info;
    const uint8_t*      table = cell_mem_map((int64_t)assets, &info);
    if (!table || (info.rights & SYS_RIGHT_WRITE))
        cell_exit(SYS_E_RIGHTS);
    struct cell_asset_catalog catalog;
    const uint8_t*            places = cell_asset_places(table, info.size, count);
    if (!places) { /* the image's catalog, which holds every slot */
        catalog_map((int64_t)assets, &catalog);
        for (uint32_t i = 0; i < count; i++) /* Bound: SYS_ASSETS_MAX */
            bytes[i] = catalog_blob(&catalog, slots[i].blob, &length[i]);
        return;
    }
    table_kept.slots = slots;
    table_kept.handle = assets;
    table_kept.places = places;
    table_kept.count = count;
    uint64_t mapped = CELL_ASSET_EMPTY;    /* the bound object catalog is of */
    for (uint32_t i = 0; i < count; i++) { /* Bound: SYS_ASSETS_MAX */
        struct cell_asset_place place;
        __builtin_memcpy(&place, places + i * sizeof place, sizeof place);
        if (place.object != CELL_ASSET_EMPTY && (place.object & CELL_ASSET_PAGER)
            && !(place.object & CELL_ASSET_INSTALLED))
        {
            uint64_t va;
            int64_t  r = cell_space_pager(
                place.object ^ CELL_ASSET_PAGER, slots[i].blob, (uint64_t)place.record, false, &va);
            if (r < 0)
                cell_exit(r);
            bytes[i] = (const uint8_t*)(uintptr_t)va;
            length[i] = (uint64_t)place.record;
            continue;
        }
        if (place.record) { /* a store blob: cell_blob_map, at its first use */
            bytes[i] = NULL;
            length[i] = 0;
            continue;
        }
        if (place.object == CELL_ASSET_EMPTY) {
            bytes[i] = table;
            length[i] = 0;
            continue;
        }
        if (place.object != mapped) {
            int64_t object = hcall(SYS_OP_ASSET_OPEN, assets, place.object, 0, 0, 0, 0);
            if (object < 0)
                cell_exit(object);
            catalog_map(object, &catalog);
            mapped = place.object;
        }
        bytes[i] = catalog_blob(&catalog, slots[i].blob, &length[i]);
    }
}

void cell_blob_map(uint32_t slot, const uint8_t** bytes, uint64_t* length) {
    cell_assert(table_kept.places && slot < table_kept.count);
    struct cell_asset_place place;
    __builtin_memcpy(&place, table_kept.places + slot * sizeof place, sizeof place);
    cell_assert(place.record != 0);
    if (place.object & CELL_ASSET_INSTALLED) {
        uint64_t va;
        int64_t  r = cell_space_pager(
            place.object ^ (CELL_ASSET_PAGER | CELL_ASSET_INSTALLED),
            table_kept.slots[slot].blob,
            (uint64_t)place.record,
            true,
            &va);
        if (r == SYS_E_CLOSED || r == SYS_ASSET_PAGE_MISSING || r == SYS_ASSET_PAGE_OFFLINE
            || r == SYS_ASSET_PAGE_UNAVAILABLE)
        {
            *bytes = table_kept.places;
            *length = 0;
            return;
        }
        if (r < 0)
            cell_exit(r);
        *bytes = (const uint8_t*)(uintptr_t)va;
        *length = (uint64_t)place.record;
        return;
    }
    int64_t object = hcall(SYS_OP_ASSET_OPEN, table_kept.handle, place.object, 0, 0, 0, 0);
    if (object < 0)
        cell_exit(object);
    int64_t n = cell_record_map(object, place.record, bytes);
    if (n < 0)
        cell_exit(n);
    *length = (uint64_t)n;
}
