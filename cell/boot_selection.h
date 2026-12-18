/* Translate only checked selections. A legacy list has no direct indexes. */
#ifndef CELL_BOOT_SELECTION_H
#define CELL_BOOT_SELECTION_H
#include "cell/selection.h"
#include "cell/boot.h"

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
