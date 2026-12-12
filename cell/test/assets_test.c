/* cell/test/assets_test.c: the blob catalog and blob table readers of
 * cell/assets.h and cell/system_assets.h, and cell_blobs of cell/assets.c,
 * on the host, under ASan and UBSan (the Makefile runs it on every build).
 * A catalog or a table is what every G program with a blob reads at its
 * start, so the readers are fed a valid one, every truncation of a catalog
 * and hostile counts and lengths, each in an allocation of exactly its
 * size, and must refuse or stay inside it. */
#include <setjmp.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "cell/system_assets.h"

static int failed;

#define CHECK(c)                                                   \
    do {                                                           \
        if (!(c)) {                                                \
            fprintf(stderr, "assets_test:%d: %s\n", __LINE__, #c); \
            failed = 1;                                            \
        }                                                          \
    } while (0)

/* system_assets_open maps its handle: the bytes under test, or NULL for
 * a Memory that has a writer. */
static const uint8_t* frozen;
static uint64_t       frozen_size;
const void*           cell_mem_frozen(int64_t handle, struct sys_mem_info* info) {
    (void)handle;
    *info = (struct sys_mem_info){ .size = frozen_size, .rights = SYS_RIGHT_READ };
    return frozen;
}

/* What cell_blobs asks of the cell and of Bedrock: the Memory of a handle, the
 * objects bound to the table, a record's bytes, and the cell's exit. */
enum { TABLE = 1, OBJECT = 10, RECORD_HEAD = 64 };
static struct {
    uint8_t* bytes;
    uint64_t size;
    uint32_t rights;
} memory[OBJECT + 4];
static int64_t  open_error, map_error; /* what the next open or record map answers, if not 0 */
static uint32_t opens, pagers;
static const uint8_t* pager_id;
static bool           pager_first;
static int64_t        pager_error;
static jmp_buf        exited;
static int64_t        exit_code;
static uint8_t        record_bytes[8];
void*                 cell_mem_map(int64_t handle, struct sys_mem_info* info) {
    *info = (struct sys_mem_info){ .size = memory[handle].size, .rights = memory[handle].rights };
    return memory[handle].bytes;
}
int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    CHECK(op == SYS_OP_ASSET_OPEN && a == TABLE && b < 4 && !(c | d | e | f));
    opens++;
    return open_error ? open_error : OBJECT + (int64_t)b;
}
int64_t cell_space_pager(
    uint64_t object, const uint8_t id[32], uint64_t length, bool first, uint64_t* va) {
    pagers++;
    CHECK(first == pager_first);
    if (pager_error)
        return pager_error;
    CHECK(object == 2 && id == pager_id && length == 4097);
    *va = SYS_EXTENT_VA;
    return 0;
}
int64_t cell_record_map(int64_t space, int64_t size, const uint8_t** bytes) {
    CHECK(space >= OBJECT);
    if (map_error)
        return map_error;
    *bytes = record_bytes;
    return (size < 0 ? -size : size) - RECORD_HEAD;
}
_Noreturn void cell_exit(int64_t code) {
    exit_code = code;
    longjmp(exited, 1);
}
/* cell_blobs of the table in TABLE: 0 with the slots' places, or the code
 * the cell exits with. */
static int64_t blobs(
    const struct sys_asset_slot* slots, uint32_t count, const uint8_t** bytes, uint64_t* length) {
    if (setjmp(exited))
        return exit_code;
    cell_blobs(TABLE, slots, count, bytes, length);
    return 0;
}
/* cell_blob_map of a slot the last table placed in the store: 0 with its
 * bytes, or the code the cell exits with. */
static int64_t blob_map(uint32_t slot, const uint8_t** bytes, uint64_t* length) {
    if (setjmp(exited))
        return exit_code;
    cell_blob_map(slot, bytes, length);
    return 0;
}

enum { ENTRIES = 3 };
static const uint64_t lengths[ENTRIES] = { 5, 0, 4097 };
static uint8_t        ids[ENTRIES][32];
static uint64_t       exact; /* the catalog's bytes before the page's padding */

/* A catalog of ENTRIES blobs in an allocation of size bytes, zero padded. */
static uint8_t* catalog_make(uint64_t size) {
    uint8_t* bytes = calloc(1, size);
    uint64_t count = ENTRIES, offset = cell_asset_table_size(ENTRIES);
    memcpy(bytes, CELL_ASSET_CATALOG_MAGIC, 8);
    memcpy(bytes + 8, &count, 8);
    for (uint32_t i = 0; i < ENTRIES; i++) {
        struct cell_asset_entry entry = { .length = lengths[i] };
        uint8_t                 digest[32];
        memset(bytes + offset, 'a' + (int)i, lengths[i]);
        sha256(bytes + offset, lengths[i], digest);
        cell_blob_id(lengths[i], digest, entry.blob);
        memcpy(ids[i], entry.blob, 32);
        memcpy(bytes + 16 + i * sizeof entry, &entry, sizeof entry);
        offset += lengths[i];
    }
    exact = offset;
    return bytes;
}

static void valid(void) {
    uint64_t                  size = cell_asset_memory_size(exact);
    uint8_t*                  bytes = catalog_make(size);
    struct cell_asset_catalog c;
    CHECK(cell_asset_catalog_read(&c, bytes, size) && c.count == ENTRIES && c.size == exact);
    const uint8_t* at = bytes + cell_asset_table_size(ENTRIES);
    for (uint32_t i = 0; i < ENTRIES; i++) {
        uint64_t length = 99;
        CHECK(cell_asset(&c, ids[i], &length) == at && length == lengths[i]);
        at += lengths[i];
    }
    uint8_t  other[32] = { 1 };
    uint64_t length;
    CHECK(!cell_asset(&c, other, &length));
    CHECK(cell_asset_catalog_true(&c));

    /* The image's catalog is its exact bytes. */
    frozen = bytes;
    frozen_size = size;
    CHECK(system_assets_open(&c, 1, exact) && !system_assets_open(&c, 1, exact + 1));
    CHECK(!system_assets_open(&c, 1, exact - 1) && !system_assets_open(&c, 1, size + 1));
    frozen_size = exact; /* a Memory of exactly the length init was told, and one shorter */
    CHECK(system_assets_open(&c, 1, exact));
    frozen_size = exact - 1;
    CHECK(!system_assets_open(&c, 1, exact));
    frozen = NULL;
    frozen_size = size;
    CHECK(!system_assets_open(&c, 1, exact));
    frozen = bytes;

    /* A changed byte of a blob or of an id is not the blob its id names. */
    bytes[cell_asset_table_size(ENTRIES)] ^= 1;
    CHECK(!system_assets_open(&c, 1, exact));
    bytes[cell_asset_table_size(ENTRIES)] ^= 1;
    bytes[16 + sizeof(uint64_t)] ^= 1;
    CHECK(!system_assets_open(&c, 1, exact));
    free(bytes);
}

/* Whatever the reader accepts of n bytes lies within them. */
static void within(const uint8_t* bytes, uint64_t n) {
    struct cell_asset_catalog c;
    if (!cell_asset_catalog_read(&c, bytes, n))
        return;
    uint64_t stored;
    memcpy(&stored, bytes + 8, 8);
    CHECK(c.count == stored && stored <= SYS_ASSETS_MAX && c.size <= n && c.payload <= bytes + n);
    uint64_t sum = 0;
    for (uint32_t i = 0; i < c.count; i++) {
        struct cell_asset_entry entry;
        memcpy(&entry, c.entries + i * sizeof entry, sizeof entry);
        uint64_t       length;
        bool           range = (entry.length & CELL_ASSET_DESCRIPTOR) != 0;
        const uint8_t* at = cell_asset_find(&c, entry.blob, &length, range);
        uint64_t       inline_bytes = range ? 64 : length;
        CHECK(at && at >= c.payload && inline_bytes <= n && at + inline_bytes <= bytes + n);
        sum += range ? 64 : entry.length;
    }
    CHECK(c.payload + sum == bytes + c.size);
    (void)cell_asset_catalog_true(&c); /* reads every byte it says is a blob's */
}

static void hostile(void) {
    uint8_t* whole = catalog_make(exact);
    for (uint64_t n = 0; n <= exact; n++) { /* every truncation */
        uint8_t* part = malloc(n ? n : 1);
        memcpy(part, whole, n);
        within(part, n);
        free(part);
    }
    static const uint64_t words[] = {
        0,          1,          ENTRIES + 1, SYS_ASSETS_MAX, SYS_ASSETS_MAX + 1, 4096,
        UINT32_MAX, 1ull << 32, 1ull << 63,  UINT64_MAX,     UINT64_MAX - 15,    UINT64_MAX - 4096,
    };
    for (uint32_t at = 8; at < cell_asset_table_size(ENTRIES); at += 8) { /* count, lengths, ids */
        for (uint32_t w = 0; w < sizeof words / sizeof words[0]; w++) {
            uint8_t* copy = malloc(exact);
            memcpy(copy, whole, exact);
            memcpy(copy + at, &words[w], 8);
            within(copy, exact);
            free(copy);
        }
    }
    free(whole);

    /* A table that fits holds no more entries than a program has slots. */
    uint64_t table = cell_asset_table_size(SYS_ASSETS_MAX + 1);
    uint8_t* empty = calloc(1, table);
    memcpy(empty, CELL_ASSET_CATALOG_MAGIC, 8);
    static const uint64_t counts[] = {
        SYS_ASSETS_MAX, SYS_ASSETS_MAX + 1, 1ull << 32, (1ull << 32) + 1
    };
    for (uint32_t i = 0; i < sizeof counts / sizeof counts[0]; i++) {
        struct cell_asset_catalog c;
        memcpy(empty + 8, &counts[i], 8);
        CHECK(cell_asset_catalog_read(&c, empty, table) == (counts[i] <= SYS_ASSETS_MAX));
        within(empty, table);
    }
    free(empty);
}

/* A blob table of ENTRIES slots in an allocation of size bytes. */
static uint8_t* table_make(uint64_t size, uint64_t count, const struct cell_asset_place* places) {
    uint8_t* bytes = calloc(1, size);
    memcpy(bytes, CELL_ASSET_TABLE_MAGIC, 8);
    memcpy(bytes + 8, &count, 8);
    memcpy(bytes + 16, places, ENTRIES * sizeof places[0]);
    return bytes;
}

/* A program's slots at its start: in the image's catalog, or where a blob
 * table places each, a bound catalog or nowhere, and a store record's
 * Space at the slot's first use. */
static void placed(void) {
    struct sys_asset_slot slots[ENTRIES];
    const uint8_t*        bytes[ENTRIES];
    uint64_t              length[ENTRIES];
    uint64_t              catalog_size = cell_asset_memory_size(exact);
    uint8_t*              catalog = catalog_make(catalog_size);
    const uint8_t*        first = catalog + cell_asset_table_size(ENTRIES);
    memcpy(slots, ids, sizeof ids);

    /* The catalog itself holds every slot. */
    memory[TABLE].bytes = catalog;
    memory[TABLE].size = catalog_size;
    memory[TABLE].rights = SYS_RIGHT_READ;
    opens = 0;
    CHECK(blobs(slots, ENTRIES, bytes, length) == 0 && !opens);
    CHECK(bytes[0] == first && length[0] == 5 && length[1] == 0 && length[2] == 4097);
    CHECK(bytes[2] == first + 5);
    slots[1].blob[0] ^= 1; /* a slot the catalog lacks */
    CHECK(blobs(slots, ENTRIES, bytes, length) == SYS_E_BOUNDS);
    slots[1].blob[0] ^= 1;
    memory[TABLE].rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE; /* a Memory someone may write */
    CHECK(blobs(slots, ENTRIES, bytes, length) == SYS_E_RIGHTS);
    memory[TABLE].rights = SYS_RIGHT_READ;
    memory[TABLE].bytes = NULL; /* and one that does not map */
    CHECK(blobs(slots, ENTRIES, bytes, length) == SYS_E_RIGHTS);

    /* A table: slot 0 in the catalog bound as object 1, slot 1 of no bytes,
     * slot 2 a record of 7 bytes in the Space bound as object 0. */
    const struct cell_asset_place places[ENTRIES] = {
        { .record = 0, .object = 1 },
        { .record = 0, .object = CELL_ASSET_EMPTY },
        { .record = -(RECORD_HEAD + 7), .object = 0 },
    };
    uint64_t least = cell_asset_least_size(ENTRIES);
    uint8_t* table = table_make(least, ENTRIES, places);
    memory[TABLE].bytes = table;
    memory[TABLE].size = least;
    memory[OBJECT + 1].bytes = catalog;
    memory[OBJECT + 1].size = catalog_size;
    memory[OBJECT + 1].rights = SYS_RIGHT_READ;
    opens = 0;
    CHECK(blobs(slots, ENTRIES, bytes, length) == 0 && opens == 1);
    CHECK(bytes[0] == first && length[0] == 5 && bytes[1] && length[1] == 0);
    CHECK(!bytes[2] && !length[2]); /* the store's, unopened until a read */
    CHECK(blob_map(2, &bytes[2], &length[2]) == 0 && opens == 2);
    CHECK(bytes[2] == record_bytes && length[2] == 7);
    CHECK(cell_asset_places(table, least, ENTRIES) == table + 16);
    CHECK(!cell_asset_places(table, least - 1, ENTRIES) && !cell_asset_places(table, least, 2));
    CHECK(!cell_asset_places(table, 15, 0) && !cell_asset_places(catalog, catalog_size, ENTRIES));

    /* What the cell exits with: Bedrock's refusal of an object, at the start
     * for the bound catalog and at the read for the record, the record's
     * map, which the start does not try, a catalog without the slot, a
     * table of another count, a size that does not hold the places. */
    open_error = SYS_E_FULL;
    CHECK(blobs(slots, ENTRIES, bytes, length) == SYS_E_FULL);
    CHECK(blob_map(2, &bytes[2], &length[2]) == SYS_E_FULL);
    open_error = 0;
    map_error = SYS_E_IO;
    CHECK(blobs(slots, ENTRIES, bytes, length) == 0 && !bytes[2]);
    CHECK(blob_map(2, &bytes[2], &length[2]) == SYS_E_IO);
    map_error = 0;
    slots[0].blob[0] ^= 1;
    CHECK(blobs(slots, ENTRIES, bytes, length) == SYS_E_BOUNDS);
    slots[0].blob[0] ^= 1;
    memory[OBJECT + 1].rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE;
    CHECK(blobs(slots, ENTRIES, bytes, length) == SYS_E_RIGHTS);
    memory[OBJECT + 1].rights = SYS_RIGHT_READ;
    CHECK(blobs(slots, ENTRIES - 1, bytes, length) == SYS_E_BOUNDS);
    memory[TABLE].size = least - 1;
    CHECK(blobs(slots, ENTRIES, bytes, length) == SYS_E_BOUNDS);
    free(table);

    /* Two slots of one bound catalog open it once. */
    const struct cell_asset_place twice[ENTRIES] = {
        { .record = 0, .object = 1 },
        { .record = 0, .object = 1 },
        { .record = 0, .object = 1 },
    };
    table = table_make(least, ENTRIES, twice);
    memory[TABLE].bytes = table;
    memory[TABLE].size = least;
    opens = 0;
    CHECK(blobs(slots, ENTRIES, bytes, length) == 0 && opens == 1 && bytes[2] == first + 5);
    free(table);

    struct cell_asset_place remote[ENTRIES];
    memcpy(remote, twice, sizeof remote);
    remote[2] = (struct cell_asset_place){ .record = 4097, .object = CELL_ASSET_PAGER | 2 };
    pager_id = slots[2].blob;
    table = table_make(least, ENTRIES, remote);
    memory[TABLE].bytes = table;
    opens = 0;
    CHECK(blobs(slots, ENTRIES, bytes, length) == 0 && opens == 1);
    CHECK((uintptr_t)bytes[2] == SYS_EXTENT_VA && length[2] == 4097);
    free(table);
    remote[2].object |= CELL_ASSET_INSTALLED;
    table = table_make(least, ENTRIES, remote);
    memory[TABLE].bytes = table;
    pager_first = true;
    pagers = 0;
    CHECK(blobs(slots, ENTRIES, bytes, length) == 0 && !pagers && !bytes[2] && !length[2]);
    CHECK(blob_map(2, &bytes[2], &length[2]) == 0 && pagers == 1);
    CHECK((uintptr_t)bytes[2] == SYS_EXTENT_VA && length[2] == 4097);
    pager_error = SYS_ASSET_PAGE_UNAVAILABLE;
    CHECK(blob_map(2, &bytes[2], &length[2]) == 0 && bytes[2] && !length[2]);
    pager_error = SYS_ASSET_PAGE_DAMAGED;
    CHECK(blob_map(2, &bytes[2], &length[2]) == SYS_ASSET_PAGE_DAMAGED);
    pager_error = SYS_ASSET_PAGE_FULL;
    CHECK(blob_map(2, &bytes[2], &length[2]) == SYS_ASSET_PAGE_FULL);
    free(table);
    free(catalog);
}

/* An installed range occupies 64 bytes in the catalog. Both its identity
 * and the size used to reserve the reader's address range are authenticated. */
static void descriptor(void) {
    uint8_t                   bytes[16 + sizeof(struct cell_asset_entry) + 64] = { 0 };
    uint64_t                  count = 1, size = 2097161;
    struct cell_asset_entry   entry = { .length = CELL_ASSET_DESCRIPTOR | size };
    uint8_t*                  desc = bytes + 16 + sizeof entry;
    struct cell_asset_catalog c;
    memcpy(bytes, CELL_ASSET_CATALOG_MAGIC, 8);
    memcpy(bytes + 8, &count, 8);
    memcpy(desc, "GRDNBLB2", 8);
    memcpy(desc + 8, &size, 8);
    sha256(desc, 64, entry.blob);
    memcpy(bytes + 16, &entry, sizeof entry);
    CHECK(cell_asset_catalog_read(&c, bytes, sizeof bytes) && cell_asset_catalog_true(&c));
    uint64_t length;
    CHECK(!cell_asset(&c, entry.blob, &length));
    CHECK(cell_asset_find(&c, entry.blob, &length, 1) == desc && length == size);
    desc[32] ^= 1;
    CHECK(!cell_asset_catalog_true(&c));
    desc[32] ^= 1;
    entry.length++;
    memcpy(bytes + 16, &entry, sizeof entry);
    CHECK(!cell_asset_catalog_true(&c));
    entry.length--;
    desc[16] = 1;
    sha256(desc, 64, entry.blob);
    memcpy(bytes + 16, &entry, sizeof entry);
    CHECK(!cell_asset_catalog_true(&c));
}

int main(void) {
    free(catalog_make(4 * SYS_PAGE_SIZE)); /* the ids and the exact length */
    valid();
    descriptor();
    hostile();
    placed();
    if (failed)
        return 1;
    printf("assets_test: ok\n");
    return 0;
}
