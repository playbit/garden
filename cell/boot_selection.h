/* Translate only checked selections. A legacy list has no direct indexes. */
#ifndef CELL_BOOT_SELECTION_H
#define CELL_BOOT_SELECTION_H
#include "cell/selection.h"
#include "cell/boot.h"
#include "cell/system_assets.h"

/* Deduplicate by Blob ID in order of first use. The packed union is
 * one content pair outside the executable graph. */
struct boot_blobs {
    uint32_t                count;
    struct cell_asset_entry entries[SYS_ASSETS_MAX];
    const uint8_t*          bodies[SYS_ASSETS_MAX];
};

static inline int64_t require_blobs(struct boot_blobs* set, const struct cell_asset_manifest* m) {
    for (uint32_t i = 0; i < m->count; i++) {
        const uint8_t* id = m->slots + i * sizeof(struct sys_asset_slot);
        uint32_t       j = 0;
        while (j < set->count && memcmp(set->entries[j].blob, id, 32))
            j++;
        if (j == set->count) {
            if (j == SYS_ASSETS_MAX)
                return INIT_E_ASSETS;
            memcpy(set->entries[set->count++].blob, id, 32);
        }
    }
    return 0;
}

static inline const uint8_t* boot_blob(
    const struct cell_asset_catalog* src, struct cell_asset_entry* e) {
    const uint8_t* bytes = cell_asset(src, e->blob, &e->length);
    if (bytes)
        return bytes;
    bytes = cell_asset_find(src, e->blob, &e->length, 1);
    if (bytes)
        e->length |= CELL_ASSET_DESCRIPTOR;
    return bytes;
}

int64_t cell_pack_blobs(const struct boot_blobs* set, uint64_t* size);
int64_t cell_manifest_blobs(
    const struct cell_asset_catalog* source, const struct cell_asset_manifest* manifest);

static inline int64_t boot_retain(struct sys_boot_slot* h, const struct prepared_selection* s) {
    if (s->count > BOOT_PROGRAMS_MAX)
        return INIT_E_TOOBIG;
    if (!selection_complete(s))
        return INIT_E_BUILD;
    h->version = SYS_BOOT_SLOT_SELECTION;
    h->program_count = s->count;
    for (uint32_t i = 0; i < s->count; i++) {
        const struct prepared_entry* p = &s->entries[i];
        if (p->kind != (memcmp(p->code, p->binary, 32) ? BUILD_CODE : BUILD_CONTENT))
            return INIT_E_BUILD;
        memcpy(h->programs[i].code, p->code, 32);
        memcpy(h->programs[i].binary, p->binary, 32);
        h->direct[i] = (uint16_t)p->direct;
    }
    return boot_graph(h) ? 0 : INIT_E_BUILD;
}

static inline int64_t boot_selection(const struct sys_boot_slot* h, struct prepared_selection* s) {
    if (h->magic != SYS_BOOT_SLOT_MAGIC || h->state != SYS_BOOT_SLOT_ROOT
        || h->version != SYS_BOOT_SLOT_SELECTION || !boot_bound(h))
        return INIT_E_BUILD;
    s->count = s->bound = h->program_count - h->has_catalog;
    for (uint32_t i = 0; i < s->count; i++) {
        struct prepared_entry* p = &s->entries[i];
        memcpy(p->code, h->programs[i].code, 32);
        memcpy(p->binary, h->programs[i].binary, 32);
        p->kind = memcmp(p->code, p->binary, 32) ? BUILD_CODE : BUILD_CONTENT;
        p->direct = h->direct[i];
    }
    return 0;
}
#endif
