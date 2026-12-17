/* The checker supplies the same schema used by persistent roots.
 * These helpers never suspend. A single scratch schema is sufficient
 * for a cell, including callers with a small coroutine stack. */
#include "cell/cell.h"
#include "lib/schema.h"

struct layout;
void     app_assign(const struct layout*, uint32_t, void*, const void*);
uint64_t app_pack(const struct layout*, uint32_t, void*, const void*);

static struct schema parsed;
static uint64_t      malformed __attribute__((unused));

static void read_schema(const uint8_t* shape, uint32_t len, uint32_t size, int held) {
    cell_assert(schema_parse(&parsed, shape, len) == 0);
    const struct schema_node* root = &parsed.nodes[1];
    cell_assert(root->size == size && !root->var && !root->owns && root->slices == held);
}

/* Copy before checking. Another cell can write the mapped bytes
 * between a check and a copy, even on a read-only local mapping. */
int64_t app_decode(
    const uint8_t*       shape,
    uint32_t             len,
    const uint8_t*       bytes,
    uint64_t             n,
    void*                dst,
    uint32_t             size,
    const struct layout* table,
    uint32_t             type) {
    static _Alignas(8) uint8_t snapshot[SYS_MSG_MAX];
    read_schema(shape, len, size, table != NULL);
    if (table ? n >= size && n <= SYS_MSG_MAX : n == size) {
        void* copy = table ? snapshot : dst;
        memcpy(copy, bytes, n);
        if (schema_check(&parsed, copy, n) == 0) {
            if (table)
                app_assign(table, type, dst, copy);
            return 1;
        }
    }
    malformed++;
    return 0;
}

/* A variable-size array contributes its length word and its live
 * elements. Holders must fit a message once compacted. The caller
 * attaches the checked statement to either diagnostic. */
int64_t app_encode(
    const uint8_t*       shape,
    uint32_t             len,
    const void*          src,
    uint64_t*            dst,
    uint32_t             stride,
    uint32_t             size,
    const struct layout* table,
    uint32_t             type) {
    uint64_t n = size;
    if (table) {
        n = app_pack(table, type, dst + 1, src);
        if (n > SYS_MSG_MAX)
            return 2;
    } else {
        if (stride) {
            uint64_t count = *(const uint64_t*)((const uint8_t*)src + n);
            cell_assert(
                n <= SYS_DATA_STACK_SIZE - 16 && count <= (SYS_DATA_STACK_SIZE - 16 - n) / stride);
            n += 8 + count * stride;
        }
        memmove(dst + 1, src, n);
    }
    if (!stride) {
        read_schema(shape, len, size, table != NULL);
        if (parsed.nodes[1].link && schema_check(&parsed, (const uint8_t*)(dst + 1), n))
            return 0;
    }
    *dst = n;
    return 1;
}
