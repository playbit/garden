/* lang/native/test/table_test.c: the native scheduler's table of records
 * (lang/native/table.h) on the host, under ASan and UBSan, against a plain
 * list of which indices are in use. */
#include "lang/native/table.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct record {
    struct row row;
    uint64_t   mine[5]; /* its index, as long as it is in use */
};
enum { FIRST = 3, MOST = 20000 };

static struct record blocks[1 << FIRST];
static struct table  t;
static void*         runs[TABLE_INDEX_BITS];
static uint32_t      run_count, run_limit;
static uint64_t      run_pages;
static uint8_t       used[MOST + 1];
static uint64_t      generations[MOST + 1];
static void*         places[MOST + 1];
static uint32_t      count;

void* cell_pool_run(uint32_t pages) {
    if (run_count == run_limit)
        return NULL;
    run_pages += pages;
    return runs[run_count++] = calloc(pages, SYS_PAGE_SIZE);
}

#define CHECK(ok)                                         \
    do {                                                  \
        if (!(ok)) {                                      \
            printf("table_test:%d: %s\n", __LINE__, #ok); \
            exit(1);                                      \
        }                                                 \
    } while (0)

static struct record* at(uint32_t id) {
    return table_row(&t, sizeof(struct record), FIRST, id);
}

static void start(void) {
    while (run_count)
        free(runs[--run_count]);
    run_limit = TABLE_INDEX_BITS;
    run_pages = 0;
    memset(blocks, 0, sizeof blocks);
    memset(used, 0, sizeof used);
    memset(generations, 0, sizeof generations);
    memset(places, 0, sizeof places);
    count = 0;
    t = (struct table){
        .size = sizeof(struct record), .first = FIRST, .block = { (uint8_t*)blocks }
    };
}

static uint32_t take(void) {
    uint32_t low = 1;
    while (used[low] || generations[low] == TABLE_GENERATION_MAX)
        ++low;
    uint32_t id = table_take(&t);
    CHECK(id == low && id <= MOST);
    struct record* r = at(id);
    CHECK((struct row*)r == table_at(&t, id) && r->row.id == id);
    CHECK(!places[id] || places[id] == r);
    CHECK(r->row.generation == generations[id] + 1);
    places[id] = r;
    ++generations[id];
    used[id] = 1;
    ++count;
    for (uint32_t i = 0; i < 5; ++i)
        r->mine[i] = id;
    return id;
}

static void give(uint32_t id) {
    struct record* r = at(id);
    CHECK(used[id] && r == places[id]);
    for (uint32_t i = 0; i < 5; ++i)
        CHECK(r->mine[i] == id);
    memset(r->mine, 0xa5, sizeof r->mine);
    used[id] = 0;
    --count;
    table_give(&t, &r->row);
}

static uint64_t next(uint64_t* s) {
    *s ^= *s << 13;
    *s ^= *s >> 7;
    *s ^= *s << 17;
    return *s;
}

/* Any order, with long runs of takes and of gives. */
static void churn(uint64_t seed) {
    start();
    uint32_t most = 1 + next(&seed) % 2000;
    for (uint32_t i = 0; i < 20000; ++i) {
        bool more = (i / most) % 2 == 0 ? next(&seed) % 8 : !(next(&seed) % 8);
        if (!count || (more && count < most))
            take();
        else {
            uint32_t id = 1 + next(&seed) % t.high;
            while (!used[id])
                id = id % t.high + 1;
            give(id);
        }
    }
    while (count)
        for (uint32_t id = 1; id <= t.high; ++id)
            if (used[id])
                give(id);
}

/* A peak that is gone leaves one row's work for a later take. */
static void peak(bool down) {
    start();
    for (uint32_t i = 1; i <= 10000; ++i)
        CHECK(take() == i);
    for (uint32_t i = 1; i <= 10000; ++i)
        give(down ? 10001 - i : i);
    for (uint32_t i = 0; i < 1000; ++i) {
        CHECK(take() == 1);
        give(1);
        CHECK(at(1)->row.right == 0 || at(1)->row.left == 0);
    }
    for (uint32_t i = 1; i <= 10000; ++i)
        CHECK(take() == i);
    CHECK(t.high == 10000);
    /* Less than twice what the rows need, and a page for each block. */
    CHECK(
        run_pages * SYS_PAGE_SIZE < 2 * 10000 * sizeof(struct record) + run_count * SYS_PAGE_SIZE);
}

static void last_generation(void) {
    start();
    CHECK(take() == 1 && take() == 2);
    give(1);
    at(1)->row.generation = generations[1] = TABLE_GENERATION_MAX - 1;
    CHECK(take() == 1);
    give(1); /* its last */
    CHECK(take() == 3);
    give(2);
    CHECK(take() == 2);
}

static void no_memory(void) {
    start();
    run_limit = 1;
    uint32_t n = 0;
    while (n < (3u << FIRST) - 1) { /* index 0 is none */
        take();
        ++n;
    }
    CHECK(table_take(&t) == 0 && t.high == n);
    give(5);
    CHECK(take() == 5);
    CHECK(table_take(&t) == 0);
    run_limit = 2;
    take();
}

int main(void) {
    for (uint64_t seed = 1; seed <= 200; ++seed)
        churn(seed * UINT64_C(0x9e3779b97f4a7c15));
    peak(false);
    peak(true);
    last_generation();
    no_memory();
    start();
    printf("table_test: ok\n");
}
