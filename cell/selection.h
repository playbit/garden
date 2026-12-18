/* An immutable choice of executable bytes and their direct requirements.
 * The caller owns its temporary Image handles until selection succeeds or fails. */
#ifndef CELL_SELECTION_H
#define CELL_SELECTION_H
#include "cell/cell.h"
#include "cell/build_cache.h"

/* One choice per identity, in order of first discovery. Entry zero is
 * the root. Bit j names entries[j], whose kind distinguishes a G code
 * identity from an exact content leaf. Neither H nor a cache key is P. */
struct prepared_entry {
    uint8_t  code[32], binary[32];
    uint64_t direct;
    uint8_t  kind;
};
struct prepared_selection {
    uint32_t              count, bound;
    struct prepared_entry entries[SYS_SELECTION_MAX];
};
_Static_assert(SYS_SELECTION_MAX <= 64, "one direct bit per entry");

/* Every entry must be bound and discovered by an earlier entry (except
 * the root). No edge may point outside the resulting table. */
static inline bool selection_complete(const struct prepared_selection* s) {
    if (!s->count || s->count > SYS_SELECTION_MAX || s->bound != s->count)
        return false;
    uint64_t reached = 1;
    for (uint32_t i = 0; i < s->count; i++) {
        if (!(reached & (UINT64_C(1) << i)))
            return false;
        reached |= s->entries[i].direct;
    }
    return reached == (UINT64_MAX >> (64 - s->count));
}

static inline int64_t cell_selection_select(
    int64_t                          instance,
    const struct prepared_selection* s,
    const struct sys_program_key*    key,
    struct sys_program_row*          rows) {
    if (!selection_complete(s))
        return INIT_E_BUILD;
    for (uint32_t i = 0; i < s->count; i++)
        rows[i].direct = s->entries[i].direct;
    return hcall(SYS_OP_PROGRAM_SELECT, instance, (uintptr_t)rows, s->count, (uintptr_t)key, 0, 0);
}

/* Return an asset handle, zero for none or a refusal. Mark an
 * installation catalog borrowed so the caller keeps its grant. */
typedef int64_t (*cell_image_assets)(
    void* context, const struct prepared_entry* entry, int64_t mem, int64_t size, bool* borrowed);

/* With no binder the caller requests only Images already held live. */
int64_t cell_selection_open(
    int64_t                          instance,
    const struct prepared_selection* s,
    const struct sys_program_key*    key,
    cell_image_assets                bind,
    void*                            context);
#endif
