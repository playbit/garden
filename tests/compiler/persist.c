/* Fixed scalar entries use the same v2 representation as lang/croot.c.
 * All reads finish before any initializer runs. A commit with multiple
 * names puts every entry in the same writer and publishes once. */
#include "cell/cell.h"
#include "lib/schema.h"
#include "lib/sha256.h"

static struct kvt table;
static bool       writing;

static _Noreturn void fail(const char* message) {
    size_t n = 0;
    while (message[n])
        n++;
    cell_write(message, n);
    __asm__ volatile("brk #0");
    __builtin_unreachable();
}

static uint32_t header(uint8_t* b, uint8_t schema) {
    static const uint8_t width[] = {
        [SCHEMA_INT] = 8, [SCHEMA_BYTE] = 1, [SCHEMA_FLOAT] = 8, [SCHEMA_BOOL] = 1,
        [SCHEMA_I8] = 1,  [SCHEMA_I16] = 2,  [SCHEMA_I32] = 4,   [SCHEMA_U16] = 2,
        [SCHEMA_U32] = 4, [SCHEMA_U64] = 8,  [SCHEMA_F32] = 4,
    };
    cell_assert(schema > 0 && schema < sizeof width);
    memset(b, 0, 48);
    b[0] = 2;
    b[2] = 1;
    b[4] = width[schema];
    b[40] = schema;
    sha256(b + 40, 1, b + 8);
    return b[4];
}

void app_root_read(void* place, const uint8_t* key, uint32_t len, uint8_t schema) {
    if (!table.s)
        kvt_attach(&table, cell_store());
    int64_t r = kv_begin_read(table.s, 0);
    if (r < 0)
        fail("persist: the table cannot be read\n");
    struct kvt_info info;
    int64_t         tree = kvt_info(&table, r, &info);
    if (tree == KV_E_INVALID) {
        struct kv_cursor cursor;
        if (kv_seek(table.s, r, &cursor, NULL, 0) != KV_E_NOTFOUND)
            fail("persist: root 0 of the store holds entries and is no tree\n");
    } else if (tree != 0) {
        fail("persist: the table's tree cannot be read\n");
    } else {
        struct kvt_entry entry;
        int64_t          got = kvt_get(&table, r, key, len, &entry);
        if (got != KV_E_NOTFOUND) {
            uint8_t  head[48];
            uint32_t size = header(head, schema);
            if (got < 0 || entry.value_len != 48 + size || memcmp(entry.value, head, 48)
                || (schema == SCHEMA_BOOL && entry.value[48] > 1))
            {
                cell_write("persist ", 8);
                cell_write(key, len);
                fail(": invalid scalar entry or schema mismatch\n");
            }
            memcpy(place, entry.value + 48, size);
        }
    }
    if (kv_end_read(table.s, r) != 0)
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

void app_commit(const void* place, const uint8_t* key, uint32_t len, uint8_t schema, int64_t left) {
    if (!writing)
        begin();
    uint8_t  entry[56];
    uint32_t size = header(entry, schema);
    memcpy(entry + 48, place, size);
    int64_t e = kvt_put(&table, KV_WRITER, key, len, entry, 48 + size);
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
