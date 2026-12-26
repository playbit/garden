/* Feed identical framed edits to the Garden store on a 256 MiB memory device.
 * Count pages at the device boundary, including both copies of metadata. */
#include "lib/ostore_private.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#define PAGES OSTORE_DEVICE_MIN
#define PAGE  OSTORE_PAGE_SIZE
#define BLOCK (PAGE * OSTORE_BLOCK_PAGES)
#define PACK  64
#define BYTES (64 * 1024)

static struct ostore       store;
static struct ostore_reach reach[PAGES];
static uint8_t             disk[PAGES * PAGE], buf[BLOCK];
static struct ostore_block node;
static uint64_t            reads, writes, syncs;
static const uint8_t*      cut_input;
static size_t              cut_base, cut_end, before, after;

static void check(int ok, const char* what) {
    if (!ok) {
        fprintf(stderr, "edit-store: %s\n", what);
        exit(1);
    }
}

const uint64_t ostore_host_record_size = 0;
void*          ostore_host_reserve(void* old, uint64_t old_size, uint64_t size) {
    void* p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (p == MAP_FAILED)
        return NULL;
    check(!old || !munmap(old, old_size), "unmap");
    return p;
}
int ostore_host_room(uint64_t bytes) {
    (void)bytes;
    return 1;
}
void ostore_host_back(void* at, uint64_t bytes) {
    (void)at;
    (void)bytes;
}
void ostore_host_read(void* dev, uint64_t page, void* out, uint64_t n) {
    check(dev == disk && page <= PAGES && n <= PAGES - page, "read beyond device");
    memcpy(out, disk + page * PAGE, n * PAGE);
    reads += n;
}
/* One small transaction appended in the same page as its seed. At each
 * ordered page boundary reopen a second view, independent of the writer. */
static void check_cut(void) {
    static struct ostore       cold;
    static uint8_t             copy[BLOCK];
    static struct ostore_block saved;
    const uint64_t             id[2] = { 1, 1 };
    check(!ostore_open(&cold, disk, PAGES) && !ostore_verify(&cold, reach, 1), "cut open");
    int64_t rec = ostore_find(&cold, id);
    check(rec >= 2 && !ostore_block_read(&cold, rec, 0, copy, &saved), "cut read");
    check(!memcmp(copy, cut_input, cut_base), "lost seed");
    if (!memcmp(copy + cut_base, cut_input + cut_base, cut_end - cut_base)) {
        after++;
    } else {
        check(!after, "commit rolled back");
        for (size_t i = cut_base; i < cut_end; i++)
            check(!copy[i], "torn group");
        before++;
    }
}

void ostore_host_write(void* dev, uint64_t page, const void* in, uint64_t n) {
    check(dev == disk && page <= PAGES && n <= PAGES - page, "write beyond device");
    if (cut_input) {
        for (uint64_t i = 0; i < n; i++) {
            memcpy(disk + (page + i) * PAGE, (const uint8_t*)in + i * PAGE, PAGE);
            check_cut();
        }
    } else {
        memcpy(disk + page * PAGE, in, n * PAGE);
    }
    writes += n;
}
void ostore_host_sync(void* dev) {
    (void)dev;
    syncs++;
}
_Noreturn void ostore_host_fail(void* dev, const char* what) {
    (void)dev;
    fprintf(stderr, "edit-store: %s\n", what);
    exit(1);
}
void ostore_host_report(void* dev, uint32_t kind, uint64_t place, const char* what) {
    fprintf(stderr, "store %u at %" PRIu64 "\n", kind, place);
    ostore_host_fail(dev, what);
}
int ostore_host_held(void* dev, uint64_t rec) {
    (void)dev;
    (void)rec;
    return 0;
}
void ostore_host_unlinked(void* dev, uint64_t rec, uint64_t flags) {
    (void)rec;
    (void)flags;
    ostore_host_fail(dev, "unexpected unlink");
}

/* Up to 64 blocks plus framing fit under one upper node. Keep the last
 * block resident between appends. Grow only as the frames arrive. */
static void append(const uint64_t id[2], const uint8_t* bytes, size_t start, size_t end) {
    uint64_t pages = (end + PAGE - 1) / PAGE;
    int64_t  rec = start ? ostore_find(&store, id) : ostore_create(&store, id, pages, 0, 0);
    check(rec >= 2, "create or find pack");
    uint64_t old = ostore_record(&store, rec)->size;
    if (pages > old)
        check(ostore_grow(&store, rec, pages - old) == (int64_t)pages, "grow pack");
    struct ostore_pair upper, leaf[PACK + 1];
    unsigned           paths = pages > OSTORE_BLOCK_PAGES;
    check(ostore_reserve_work(&store, &upper, paths, OSTORE_OWED(1)), "reserve path");
    for (size_t b = start / BLOCK; b <= (end - 1) / BLOCK; b++)
        check(ostore_reserve_work(&store, &leaf[b], 1, OSTORE_RUN_PAGES), "reserve leaf");
    ostore_tx_begin(&store);
    ostore_tx_object(&store, rec, &upper, paths);
    while (start < end) {
        size_t b = start / BLOCK, off = start % BLOCK, n = end - start;
        if (!off)
            check(!ostore_block_read(&store, rec, b, buf, &node), "new block");
        if (n > BLOCK - off)
            n = BLOCK - off;
        memcpy(buf + off, bytes + start, n);
        uint64_t dirty[OSTORE_BLOCK_PAGES / 64] = { 0 };
        for (size_t p = off / PAGE; p <= (off + n - 1) / PAGE; p++)
            dirty[p / 64] |= UINT64_C(1) << (p % 64);
        struct ostore_target target = { .pair = &leaf[b] };
        check(!ostore_stage(&store, rec, b, buf, dirty, &node, target), "stage");
        start += n;
    }
    check(ostore_tx_end(&store) > 0, "commit");
    uint64_t gen = ostore_flush_begin(&store);
    check(gen != 0, "flush");
    ostore_flush_write(&store);
    check(ostore_flush_end(&store) == gen, "flush end");
}

static void allocation(int seed) {
    check(!ostore_verify(&store, reach, 1), "verify");
    uint64_t data = 0, nodes = 0, own[2] = { 0 };
    for (size_t p = 0; p < PAGES; p++) {
        struct ostore_reach r = reach[p];
        if (r.kind == OSTORE_AT_PAGE)
            data++;
        else if (r.kind == OSTORE_AT_NODE || r.kind == OSTORE_AT_RECORD) {
            if (r.record < 2)
                own[r.record]++;
            else
                nodes++;
        }
    }
    const char* prefix = seed ? "seed_" : "";
    printf(
        "%s_pages=%" PRIu64 " %sdata_pages=%" PRIu64 " %spack_nodes=%" PRIu64
        " %stable_pages=%" PRIu64 " %sindex_pages=%" PRIu64 "%c",
        seed ? "seed" : "total",
        PAGES - store.free_pages,
        prefix,
        data,
        prefix,
        nodes,
        prefix,
        own[0],
        prefix,
        own[1],
        seed ? ' ' : '\n');
}

static void compare(const uint64_t id[2], const uint8_t* bytes, size_t size) {
    int64_t rec = ostore_find(&store, id);
    check(rec >= 2, "missing pack");
    check(ostore_record(&store, rec)->size == (size + PAGE - 1) / PAGE, "pack size");
    for (size_t off = 0; off < size; off += BLOCK) {
        check(!ostore_block_read(&store, rec, off / BLOCK, buf, &node), "read pack");
        size_t n = size - off;
        check(!memcmp(bytes + off, buf, n < BLOCK ? n : BLOCK), "pack mismatch");
    }
}

int main(int argc, char** argv) {
    int cut = argc == 3 && !strcmp(argv[2], "cut");
    int by_size = argc == 3 && !strcmp(argv[2], "64KiB");
    int batch = argc == 4 && !strcmp(argv[3], "batch");
    check(
        cut || by_size
            || ((argc == 3 || batch) && (!strcmp(argv[2], "1") || !strcmp(argv[2], "64"))),
        "usage: edit-store FILE 1|64 [batch] or edit-store FILE 64KiB|cut");
    unsigned pack = by_size ? BYTES / 5 : (unsigned)atoi(argv[2]); // minimum frame is 5 bytes
    FILE*    input = fopen(argv[1], "rb");
    check(input && !fseek(input, 0, SEEK_END), "open input");
    long size = ftell(input);
    check(size > 0, "empty input or failed tell");
    const uint8_t* data = mmap(NULL, size, PROT_READ, MAP_PRIVATE, fileno(input), 0);
    check(data != MAP_FAILED && !fclose(input), "map input");

    const uint64_t volume[2] = { 1, 1 };
    check(!ostore_format(&store, disk, PAGES, PAGES, volume), "format");
    if (cut) {
        check(size >= 8 && size <= PAGE, "two frames in one page");
        uint32_t length;
        memcpy(&length, data, 4);
        check(length <= size - 8, "seed length");
        cut_base = 4 + length;
        memcpy(&length, data + cut_base, 4);
        cut_end = size;
        check(length == cut_end - cut_base - 4, "edit length");
        const uint64_t id[2] = { 1, 1 };
        append(id, data, 0, cut_base);
        cut_input = data;
        append(id, data, cut_base, cut_end);
        check(before && after, "both sides of publication");
        printf("before=%zu after=%zu\n", before, after);
        check(!munmap((void*)data, size), "unmap input");
        return 0;
    }
    for (int readback = 0; readback <= 1; readback++) {
        uint64_t id[2] = { 1, 0 }, frames = 0;
        reads = writes = syncs = 0;
        if (readback) {
            check(!ostore_open(&store, disk, PAGES), "reopen");
            printf("open_reads=%" PRIu64 " ", reads);
            reads = 0;
        }
        for (size_t at = 0; at < (size_t)size;) {
            size_t   start = at;
            unsigned limit = frames ? pack : 1;
            id[1]++;
            for (unsigned i = 0; i < limit && at < (size_t)size; i++) {
                uint32_t n;
                check(size - at >= sizeof n, "short frame header");
                memcpy(&n, data + at, sizeof n);
                check(n && n <= BLOCK && n <= size - at - sizeof n, "bad frame size");
                size_t end = at + sizeof n + n;
                if (by_size && i && end - start > BYTES)
                    break;
                if (!readback && !batch)
                    append(id, data + start, at - start, end - start);
                at = end;
                frames++;
            }
            if (readback)
                compare(id, data + start, at - start);
            else if (batch)
                append(id, data + start, 0, at - start);
            if (frames == 1 && !readback) {
                allocation(1);
                reads = writes = syncs = 0;
            }
        }
        if (!readback)
            printf(
                "edits=%" PRIu64 " writes=%" PRIu64 " reads=%" PRIu64 " syncs=%" PRIu64 " ",
                frames - 1,
                writes,
                reads,
                syncs);
    }
    printf("scan_reads=%" PRIu64 " ", reads);
    allocation(0);
    check(!munmap((void*)data, size), "unmap input");
}
