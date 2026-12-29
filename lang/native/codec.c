/* The checker supplies the same schema used by persistent roots.
 * These helpers never suspend. A single scratch schema is sufficient
 * for a cell, including callers with a small coroutine stack. */
#include "cell/cell.h"
#include "lib/schema.h"

struct layout;
bool     app_tail(const struct layout*, uint32_t);
uint64_t app_extent(const struct layout*, uint32_t, const uint8_t*);
void     app_assign(const struct layout*, uint32_t, void*, const void*);
uint64_t app_pack(const struct layout*, uint32_t, void*, const void*);

static struct schema parsed;
static uint64_t      malformed __attribute__((unused));

static void read_schema(const uint8_t* shape, uint32_t len, uint32_t size, int held) {
    cell_assert(schema_parse(&parsed, shape, len) == 0);
    const struct schema_node* root = &parsed.nodes[1];
    cell_assert(root->size == size && !root->owns);
    cell_assert(held == 2 ? root->var && !root->slices : !root->var && root->slices == held);
}

static bool check_tags(
    const uint8_t* src, const uint8_t** schema, uint32_t* length, uint32_t size) {
    /* Transient enum#byte fields have one 256-bit tag set per
     * checked offset. They never enter the persistent schema. */
    const uint8_t* shape = *schema;
    uint32_t       len = *length;
    while (len && shape[0] == 0xfe) {
        if (len <= 35)
            return false;
        uint32_t off = shape[1] + 256u * shape[2];
        if (off >= size)
            return false;
        uint8_t tag = src[off];
        if (!(shape[3 + tag / 8] & (1u << (tag % 8))))
            return false;
        shape += 35;
        len -= 35;
    }
    *schema = shape;
    *length = len;
    return true;
}

int64_t app_check_links(const uint8_t* src, const uint8_t* shape, uint32_t len, uint32_t size) {
    if (!check_tags(src, &shape, &len, size))
        return 0;
    read_schema(shape, len, size, 0);
    return schema_check(&parsed, src, size) == 0;
}

/* A record's strings follow it in a message. The start itself refuses one
 * that does not fit. */
int64_t app_check_packed(
    const void*          src,
    const uint8_t*       shape,
    uint32_t             len,
    uint32_t             size,
    const struct layout* table,
    uint32_t             type) {
    static _Alignas(8) uint8_t packed[SYS_MSG_MAX];
    uint64_t                   n = app_pack(table, type, packed, src);
    if (n > sizeof packed)
        return 1;
    if (!check_tags(packed, &shape, &len, size))
        return 0;
    read_schema(shape, len, size, 1);
    return schema_check(&parsed, packed, n) == 0;
}

/* Validate the whole live array as a fixed array. Checking each
 * element separately would reject links to another element. */
bool app_check_items(
    const uint8_t* items, uint64_t count, uint32_t stride, const uint8_t* shape, uint32_t len) {
    cell_assert(schema_parse(&parsed, shape, len) == 0);
    struct schema_node* root = &parsed.nodes[1];
    cell_assert(
        root->kind == SCHEMA_ARR && !root->owns && !root->slices
        && parsed.nodes[root->child].size == stride && stride);
    if (count > UINT32_MAX / stride)
        return false;
    root->kind = SCHEMA_ARRN;
    root->n = (uint32_t)count;
    root->var = 0;
    root->size = root->n * stride;
    return schema_check(&parsed, items, root->size) == 0;
}

/* Exclude the count word from the address space of valid targets. */
int64_t app_check_array(const uint64_t* src, uint32_t stride, const uint8_t* shape, uint32_t len) {
    return app_check_items((const uint8_t*)(src + 1), *src, stride, shape, len);
}

/* Non-persistent numeric variants with explicit non-u32 tags carry a
 * little-endian tag set. No inactive payload bytes participate. */
static int valid_tag(const uint8_t* shape, uint32_t len, const void* src, uint32_t size) {
    if (len < 10 || (len - 2) % 8 || (shape[1] != 1 && shape[1] != 2 && shape[1] != 8)
        || shape[1] > size)
        return 0;
    uint64_t tag = 0;
    memcpy(&tag, src, shape[1]);
    for (uint32_t i = 2; i < len; i += 8) {
        uint64_t value;
        memcpy(&value, shape + i, 8);
        if (tag == value)
            return 1;
    }
    return 0;
}

/* A record with a trailing array supplies the exact bound for the
 * final field. Validate the tag and every live element as for a bounded
 * buffer. The count word itself remains part of the message. */
static bool tail_schema(const uint8_t* bytes, uint32_t size, uint32_t n) {
    struct schema_node* root = &parsed.nodes[1];
    cell_assert(root->kind == SCHEMA_REC && root->child);
    uint32_t field = root->child;
    while (parsed.nodes[field].next)
        field = parsed.nodes[field].next;
    struct schema_node* last = &parsed.nodes[field];
    cell_assert(last->kind == SCHEMA_ARR && last->off + 8 == size);
    uint32_t stride = parsed.nodes[last->child].size;
    uint64_t count;
    memcpy(&count, bytes + last->off, 8);
    if (!stride || (n - size) % stride || count != (n - size) / stride)
        return false;
    last->kind = SCHEMA_BUFN;
    last->n = (uint32_t)count;
    last->var = root->var = 0;
    root->size = n;
    return true;
}

/* Check a message in private memory. The caller has already compared
 * its length with the type's. */
bool app_check(
    const uint8_t*       shape,
    uint32_t             len,
    const uint8_t*       bytes,
    uint64_t             n,
    uint32_t             size,
    const struct layout* table,
    uint32_t             type) {
    if (!table)
        return shape[0] == 0xff
                 ? valid_tag(shape, len, bytes, size)
                 : app_check_links(bytes, shape, len, size);
    if (!check_tags(bytes, &shape, &len, size))
        return false;
    read_schema(shape, len, size, app_tail(table, type) ? 2 : 1);
    if (parsed.nodes[1].var && !tail_schema(bytes, size, (uint32_t)n))
        return false;
    return schema_check(&parsed, bytes, n) == 0;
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
    if (table ? n >= size && n <= SYS_MSG_MAX : n == size) {
        void* copy = table ? snapshot : dst;
        memcpy(copy, bytes, n);
        if (app_check(shape, len, copy, n, size, table, type)) {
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
    /* A constructor may supply its inline tail instead of a fresh slot. */
    uint64_t prefix = ((uintptr_t)dst - SYS_DATA_STACK_VA) % SYS_DATA_STACK_STRIDE;
    cell_assert(prefix <= SYS_DATA_STACK_SIZE - 8);
    uint64_t room = SYS_DATA_STACK_SIZE - 8 - prefix;
    /* A descriptor with nonzero stride selects the active variant.
     * Without a descriptor stride is the element width of a sized tail. */
    if (table && stride) {
        n = app_extent(table, type, src);
        cell_assert(n <= room);
        cell_stack_claim_write(dst + 1, n);
        memmove(dst + 1, src, n);
    } else if (table) {
        cell_assert(room >= SYS_MSG_MAX);
        n = app_pack(table, type, dst + 1, src);
        if (n > SYS_MSG_MAX)
            return 2;
    } else {
        if (stride) {
            uint64_t count = *(const uint64_t*)((const uint8_t*)src + n);
            cell_assert(n + 8 <= room && count <= (room - n - 8) / stride);
            n += 8 + count * stride;
        }
        cell_assert(n <= room);
        cell_stack_claim_write(dst + 1, n);
        memmove(dst + 1, src, n);
    }
    if (!stride && shape[0] != 0xff) {
        if (!check_tags((const uint8_t*)(dst + 1), &shape, &len, size))
            return 0;
        read_schema(shape, len, size, table != NULL);
        if (parsed.nodes[1].link && schema_check(&parsed, (const uint8_t*)(dst + 1), n))
            return 0;
    }
    *dst = n;
    return 1;
}
