/* cell/test/assets_test.c: the blob catalog readers of cell/assets.h and
 * cell/system_assets.h on the host, under ASan and UBSan (the Makefile runs
 * it on every build). A catalog is what init is handed by the source cell
 * and what every G program with a blob reads at its start, so the readers
 * are fed a valid catalog, every truncation of it and hostile counts and
 * lengths, each in an allocation of exactly its size, and must refuse or
 * stay inside it. */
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
    uint64_t                   size = cell_asset_memory_size(exact);
    uint8_t*                   bytes = catalog_make(size);
    struct cell_asset_catalog  c;
    struct cell_asset_manifest m = { .slots = &ids[0][0], .count = ENTRIES };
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
    CHECK(cell_asset_catalog_true(&c) && cell_assets_are(bytes, size, &m));

    /* The image's catalog is its exact bytes; one made for a program is
     * whole pages and the program's slots, all of them, in slot order. */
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
    CHECK(!cell_assets_are(bytes, exact, &m) && !cell_assets_are(bytes, size + SYS_PAGE_SIZE, &m));
    m.count = ENTRIES - 1;
    CHECK(!cell_assets_are(bytes, size, &m));
    uint8_t swapped[ENTRIES][32];
    memcpy(swapped, ids, sizeof ids);
    memcpy(swapped[0], ids[1], 32);
    memcpy(swapped[1], ids[0], 32);
    m = (struct cell_asset_manifest){ .slots = &swapped[0][0], .count = ENTRIES };
    CHECK(!cell_assets_are(bytes, size, &m));

    /* A changed byte of a blob or of an id is not the blob its id names. */
    m.slots = &ids[0][0];
    bytes[cell_asset_table_size(ENTRIES)] ^= 1;
    CHECK(!cell_assets_are(bytes, size, &m) && !system_assets_open(&c, 1, exact));
    bytes[cell_asset_table_size(ENTRIES)] ^= 1;
    bytes[16 + sizeof(uint64_t)] ^= 1;
    CHECK(!cell_assets_are(bytes, size, &m) && !system_assets_open(&c, 1, exact));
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
        const uint8_t* at = cell_asset(&c, entry.blob, &length);
        CHECK(at && at >= c.payload && length <= n && at + length <= bytes + n);
        sum += entry.length;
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

int main(void) {
    free(catalog_make(4 * SYS_PAGE_SIZE)); /* the ids and the exact length */
    valid();
    hostile();
    if (failed)
        return 1;
    printf("assets_test: ok\n");
    return 0;
}
