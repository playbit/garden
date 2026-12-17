/* A transaction reads all roots from one snapshot. Retain unfamiliar
 * fields on commit by overlaying the current value on the old document
 * before publishing its replacement. No checked key is a process pointer. */
#include "cell/cell.h"
#include "lib/schema.h"
#include "lib/sha256.h"

enum { HEAD = 40 };
static struct kvt    table;
static bool          writing;
static int64_t       reader;
static bool          empty;
static struct schema program, stored, merged;
static char          why[SCHEMA_WHY_MAX];
static uint8_t       schema_bytes[SCHEMA_BYTES_MAX], entry[KVT_VALUE_MAX];

static _Noreturn void fail(const char* message) {
    size_t n = 0;
    while (message[n])
        n++;
    cell_write(message, n);
    if (!n || message[n - 1] != '\n')
        cell_write("\n", 1);
    __asm__ volatile("brk #0");
    __builtin_unreachable();
}

static _Noreturn void invalid(const char* key, const char* message) {
    size_t n = 0;
    while (key[n])
        n++;
    cell_write("persist ", 8);
    cell_write(key, n);
    cell_write(": ", 2);
    fail(message);
}

static uint32_t padded(uint32_t n) {
    return (n + 7u) & ~7u;
}

static void check_program(const uint8_t* schema, uint32_t n, uint32_t size, uint32_t slot) {
    cell_assert(!schema_parse(&program, schema, n));
    const struct schema_node* root = &program.nodes[1];
    cell_assert(root->size == size && !root->owns && !root->var && root->slices == !!slot);
}

struct document {
    const uint8_t* value;
    uint32_t       size;
    bool           retain;
};

/* A tree value can start on any byte. Check the declared lengths
 * before deriving an offset. The schema walk also validates links. */
static struct document lookup(int64_t txn, const char* key, uint32_t len) {
    struct kvt_entry old;
    int64_t          got = kvt_get(&table, txn, (const uint8_t*)key, len, &old);
    if (got == KV_E_NOTFOUND)
        return (struct document){ 0 };
    const uint8_t* b = old.value;
    if (got < HEAD || b[0] != 2 || b[1] != 0)
        invalid(key, "its entry is not a fixed value\n");
    uint32_t n = b[2] | ((uint32_t)b[3] << 8);
    uint32_t size;
    memcpy(&size, b + 4, sizeof size);
    if (!n || n > SCHEMA_BYTES_MAX || HEAD + padded(n) > old.value_len
        || size != old.value_len - HEAD - padded(n))
        invalid(key, "its entry holds another size\n");
    uint8_t digest[SHA256_SIZE];
    sha256(b + HEAD, n, digest);
    if (memcmp(digest, b + 8, sizeof digest))
        invalid(key, "its entry's schema hash is not its schema's\n");
    if (schema_parse(&stored, b + HEAD, n) || stored.nodes[1].var || stored.nodes[1].owns)
        invalid(key, "its entry's schema cannot be read\n");
    uint32_t more;
    if (schema_compare(&stored, &program, key, "entry", why, &more))
        invalid(key, why);
    const uint8_t* value = b + HEAD + padded(n);
    if (schema_check(&stored, value, size))
        invalid(key, "its entry is not a value of its type\n");
    return (struct document){ value, size, (more & SCHEMA_MORE_FROM) != 0 };
}

/* Read bound keys from one committed revision after the cell's own
 * roots. A new, unformatted table is a valid empty snapshot. */
static struct kv snapshot;
static int64_t   binding;

void app_snapshot_begin(const struct sys_boot_info* boot) {
    struct sys_space_info info;
    binding = (int64_t)boot->binding;
    int64_t r = KV_E_BUSY;
    for (unsigned i = 0; i < 8 && r == KV_E_BUSY; i++)
        r = cell_kv_open_snapshot(binding, &snapshot, &info);
    if (r && r != KV_E_READONLY)
        fail("persist: cannot open committed namespace\n");
    table.s = NULL;
    empty = r == KV_E_READONLY;
}

void app_snapshot_end(void) {
    if (table.s)
        cell_space_unmap(binding);
    if (cell_space_close(binding))
        fail("persist: cannot close committed namespace\n");
    kvt_attach(&table, cell_store());
}

void app_root_read(
    uint8_t*       place,
    const char*    key,
    uint32_t       len,
    const uint8_t* schema,
    uint32_t       n,
    uint32_t       size,
    uint32_t       slot,
    int64_t        left) {
    check_program(schema, n, size, slot);
    if (!table.s && !empty) {
        kvt_attach(&table, binding ? &snapshot : cell_store());
        reader = kv_begin_read(table.s, 0);
        if (reader < 0)
            fail("persist: the table cannot be read\n");
        struct kvt_info info;
        int64_t         tree = kvt_info(&table, reader, &info);
        if (tree == KV_E_INVALID) {
            struct kv_cursor cursor;
            if (kv_seek(table.s, reader, &cursor, NULL, 0) != KV_E_NOTFOUND)
                fail("persist: root 0 of the store holds entries and is no tree\n");
            empty = true;
        } else if (tree)
            fail("persist: the table's tree cannot be read\n");
    }
    if (!empty) {
        struct document old = lookup(reader, key, len);
        if (old.value) {
            struct schema_conv result;
            uint64_t           cap = slot ? KVT_VALUE_MAX - HEAD - padded(n) : size;
            if (schema_convert(
                    &stored, old.value, old.size, &program, place, cap, 0, key, why, &result)
                || schema_check(&program, place, result.end))
                invalid(key, "its entry is not a value of its type\n");
            if (slot)
                ((uint64_t*)place)[-1] = (uintptr_t)place + padded((uint32_t)result.end);
        }
    }
    if (!left && table.s && kv_end_read(table.s, reader))
        fail("persist: the table's reader does not end\n");
}

static void begin(void) {
    int64_t w = kvt_begin_write(&table, 0, kvt_now_ms(cell_time()));
    if (w == KV_E_INVALID) {
        uint8_t  key[SHA256_SIZE];
        uint64_t replica;
        cell_store_tree_key(key, &replica);
        if (kvt_init(&table, 0, key, replica, KVT_BRANCH_FACTOR) != 0)
            fail("commit: root 0 of the store is no tree and cannot become one\n");
        w = kvt_begin_write(&table, 0, kvt_now_ms(cell_time()));
    }
    if (w == KVT_E_CLOCK)
        fail("commit: the table's clock has no successor this millisecond\n");
    if (w == KV_E_BUSY)
        fail("commit: the table's writer is open\n");
    if (w == KV_E_READONLY)
        fail("commit: the store is mapped without WRITE\n");
    if (w != KV_WRITER)
        fail("commit: the table's tree cannot be read\n");
    writing = true;
}

/* Old and replacement tails may overlap in field order. Construct
 * the union with both tails in scratch space, then compact it once. */
static uint32_t pack(const char* key, const uint8_t* place, uint64_t used, struct document old) {
    const struct schema* target = &program;
    const uint8_t*       src = place;
    int64_t              handle = -1;
    if (old.retain) {
        int64_t n = schema_union(&stored, &program, schema_bytes, sizeof schema_bytes);
        if (n <= 0 || schema_parse(&merged, schema_bytes, (uint32_t)n)
            || merged.nodes[1].size > KVT_VALUE_MAX)
            invalid(key, "cannot form retained entry\n");
        target = &merged;
        uint64_t capacity = 2u * (uint64_t)KVT_VALUE_MAX;
        handle = cell_mem_create((capacity + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE);
        uint8_t* work = handle < 0 ? NULL : cell_mem_map(handle, NULL);
        if (!work)
            invalid(key, "no Memory for retained entry\n");
        struct schema_conv prior;
        if (schema_convert(
                &stored, old.value, old.size, target, work, KVT_VALUE_MAX, 0, key, why, &prior)
            || schema_convert_tail(
                &program,
                place,
                used,
                target,
                work,
                capacity,
                prior.end,
                SCHEMA_KEEP_OWNERS,
                key,
                why,
                NULL))
            invalid(key, "cannot overlay retained entry\n");
        src = work;
        used = capacity;
    }
    uint32_t           start = HEAD + padded(target->len);
    struct schema_conv result;
    if (schema_convert(target, src, used, target, NULL, INT64_MAX, 0, key, why, &result))
        invalid(key, why);
    if (result.end > KVT_VALUE_MAX - start) {
        uint64_t bytes = result.end + start - HEAD;
        char     text[80] = "value and padded schema are ";
        size_t   pos = sizeof "value and padded schema are " - 1;
        char     digits[20];
        size_t   i = 0;
        do {
            digits[i++] = (char)('0' + bytes % 10);
            bytes /= 10;
        } while (bytes);
        while (i)
            text[pos++] = digits[--i];
        memcpy(text + pos, " bytes: nothing committed", sizeof " bytes: nothing committed");
        invalid(key, text);
    }
    uint32_t count = (uint32_t)result.end;
    memset(entry, 0, start + count);
    entry[0] = 2;
    entry[2] = (uint8_t)target->len;
    entry[3] = (uint8_t)(target->len >> 8);
    memcpy(entry + 4, &count, 4);
    sha256(target->bytes, target->len, entry + 8);
    memcpy(entry + HEAD, target->bytes, target->len);
    if (schema_convert(target, src, used, target, entry + start, count, 0, key, why, NULL)
        || schema_check(target, entry + start, count))
        invalid(key, "invalid retained value: nothing committed\n");
    if (handle >= 0)
        cell_assert(cell_cap_drop(handle) == 0);
    return start + count;
}

void app_commit(
    const uint8_t* place,
    const char*    key,
    uint32_t       len,
    const uint8_t* schema,
    uint32_t       n,
    uint32_t       size,
    uint32_t       slot,
    int64_t        left) {
    check_program(schema, n, size, slot);
    uint64_t used = size;
    if (slot) {
        used = ((const uint64_t*)place)[-1] - (uintptr_t)place;
        uint64_t live;
        if (used > SYS_DATA_STACK_SIZE - 8)
            invalid(key, "invalid slice holder: nothing committed\n");
        int64_t r = schema_check_holder(&program, place, used, size, NULL, 0, &live);
        if (r == SCHEMA_E_ORDER) {
            uint64_t bytes = (used - size + 63) / 64;
            int64_t  handle = cell_mem_create(
                (bytes + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE);
            uint8_t* marks = handle < 0 ? NULL : cell_mem_map(handle, NULL);
            if (!marks)
                invalid(key, "no Memory for holder extents\n");
            r = schema_check_holder(&program, place, used, size, marks, bytes, &live);
            cell_assert(cell_cap_drop(handle) == 0);
        }
        if (r)
            invalid(key, "invalid slice holder: nothing committed\n");
    } else if (schema_check(&program, place, size))
        invalid(key, "a link in it lands on no value of its type: nothing committed\n");
    if (!writing)
        begin();
    uint32_t total = pack(key, place, used, lookup(KV_WRITER, key, len));
    int64_t  e = kvt_put(&table, KV_WRITER, (const uint8_t*)key, len, entry, total);
    if (e != 0) {
        cell_write("persist ", 8);
        cell_write(key, len);
        fail(
            e == KV_E_FULL ? ": the store has no room for its commit\n"
                           : ": the table refused its commit\n");
    }
    if (left)
        return;
    if (kvt_commit(&table, KV_WRITER) <= 0)
        fail("commit: the table refused the transaction\n");
    writing = false;
    int64_t space = cell_store_handle();
    int64_t result = cell_commit(&space, 1, SYS_COMMIT_SYNC);
    if (result == SYS_E_FULL)
        fail("commit: the store has no room for the transaction\n");
    if (result <= 0)
        fail("commit: Bedrock refused the store's commit\n");
}
