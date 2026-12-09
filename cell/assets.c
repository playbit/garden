/* A program's blob constants at its start (docs/lang.md, "Slots"): where
 * the bytes of each slot are, read-only, with no copy made. */
#include "cell/assets.h"
#include "cell/cell.h"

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
    if (!bytes)
        cell_exit(SYS_E_BOUNDS);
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
    uint64_t mapped = CELL_ASSET_EMPTY;    /* the bound object catalog is of */
    for (uint32_t i = 0; i < count; i++) { /* Bound: SYS_ASSETS_MAX */
        struct cell_asset_place place;
        __builtin_memcpy(&place, places + i * sizeof place, sizeof place);
        if (!place.record && place.object == CELL_ASSET_EMPTY) {
            bytes[i] = table;
            length[i] = 0;
            continue;
        }
        if (!place.record && place.object == mapped) {
            bytes[i] = catalog_blob(&catalog, slots[i].blob, &length[i]);
            continue;
        }
        int64_t object = hcall(SYS_OP_ASSET_OPEN, assets, place.object, 0, 0, 0, 0);
        if (object < 0)
            cell_exit(object);
        if (place.record) {
            int64_t n = cell_record_map(object, place.record, &bytes[i]);
            if (n < 0)
                cell_exit(n);
            length[i] = (uint64_t)n;
        } else {
            catalog_map(object, &catalog);
            mapped = place.object;
            bytes[i] = catalog_blob(&catalog, slots[i].blob, &length[i]);
        }
    }
}
