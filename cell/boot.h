/* The immutable build binding in a source slot. The boot space is writable
 * only by init. Its checked Source and SDK establish the binding at stage. */
#ifndef CELL_BOOT_H
#define CELL_BOOT_H
#include "cell/sys.h"
#include "lib/sha256.h"

#define BOOT_PROGRAMS_MAX (SYS_BOOT_LINE_MAX / sizeof(struct sys_boot_program))

static inline int boot_source(const struct sys_boot_slot* s) {
    return s->version >= SYS_BOOT_SLOT_SOURCE && s->version <= SYS_BOOT_SLOT_APPROVED;
}

/* Does it carry its programs' edges? */
static inline int boot_edges(const struct sys_boot_slot* s) {
    return s->version == SYS_BOOT_SLOT_SELECTION || s->version == SYS_BOOT_SLOT_APPROVED;
}

/* The kind is encoded once. P == B denotes exact non-executable content,
 * except for the separately tagged final catalog. Only v4 and v5 carry edges.
 * Require first discovery order, including for cycles and shared rows. */
static inline int boot_graph(const struct sys_boot_slot* s) {
    _Static_assert(BOOT_PROGRAMS_MAX == 16, "one 16-bit mask per entry");
    if (s->has_catalog > 1 || s->program_count <= s->has_catalog
        || s->program_count > BOOT_PROGRAMS_MAX)
        return 0;
    uint32_t count = s->program_count - s->has_catalog;
    uint32_t reached = 1;
    for (uint32_t i = 0; i < s->program_count; i++) {
        const struct sys_boot_program* p = &s->programs[i];
        int                            content = !memcmp(p->code, p->binary, 32);
        if ((content && (!i || s->direct[i])) || (i == count && !content))
            return 0;
        for (uint32_t j = 0; j < i; j++)
            if (!memcmp(s->programs[j].code, p->code, 32))
                return 0;
        if (i < count && !(reached & (1u << i)))
            return 0;
        reached |= s->direct[i];
    }
    static const struct sys_boot_program empty;
    for (uint32_t i = s->program_count; i < BOOT_PROGRAMS_MAX; i++)
        if (s->direct[i] || memcmp(&s->programs[i], &empty, sizeof empty))
            return 0;
    for (uint32_t i = 0; i < sizeof s->approval; i++)
        if (s->approval[i] && s->version != SYS_BOOT_SLOT_APPROVED)
            return 0;
    for (uint32_t i = 0; i < sizeof s->zero; i++)
        if (s->zero[i])
            return 0;
    return reached == (1u << count) - 1;
}

/* Of the build alone. Attempts and the approval are outside it, and one
 * build has one binding in v4 and v5. */
static inline void boot_binding(const struct sys_boot_slot* s, uint8_t out[32]) {
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, boot_edges(s) ? "GRDNBOOT4" : "GRDNBOOT3", 9);
    sha256_update(&h, s->root, 32);
    sha256_update(&h, s->bedrock_hash, 32);
    sha256_update(&h, s->init_hash, 32);
    sha256_update(&h, &s->program_count, sizeof s->program_count);
    sha256_update(&h, s->programs, s->program_count * sizeof s->programs[0]);
    if (boot_edges(s)) {
        sha256_update(&h, &s->has_catalog, sizeof s->has_catalog);
        sha256_update(&h, s->direct, s->program_count * sizeof s->direct[0]);
    }
    sha256_final(&h, out);
}

static inline int boot_bound(const struct sys_boot_slot* s) {
    if (!boot_source(s) || s->line_len || !s->program_count || s->program_count > BOOT_PROGRAMS_MAX
        || (boot_edges(s) && !boot_graph(s)))
        return 0;
    uint8_t binding[32];
    boot_binding(s, binding);
    return !memcmp(binding, s->binding, sizeof binding);
}
#endif
