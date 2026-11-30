/* Verify a stopped guest's disk using the store reader and both copies of its
 * metadata. This tool can also inspect a disk left by a killed guest. */
#include "lib/ostore.h"

#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static struct ostore store;

_Noreturn void ostore_host_fail(void* dev, const char* what) {
    (void)dev;
    fprintf(stderr, "%s\n", what);
    exit(1);
}
void ostore_host_read(void* dev, uint64_t page, void* buf, uint64_t pages) {
    if (fseeko(dev, (off_t)(page * OSTORE_PAGE_SIZE), SEEK_SET) != 0
        || fread(buf, OSTORE_PAGE_SIZE, pages, dev) != pages)
        ostore_host_fail(dev, "cannot read disk");
}
void ostore_host_write(void* dev, uint64_t page, const void* buf, uint64_t pages) {
    (void)page;
    (void)buf;
    (void)pages;
    ostore_host_fail(dev, "verify attempted a write");
}
void ostore_host_sync(void* dev) {
    ostore_host_fail(dev, "verify attempted a sync");
}
void ostore_host_report(void* dev, uint32_t kind, uint64_t place, const char* what) {
    (void)dev;
    fprintf(stderr, "store %u at %" PRIu64 ": %s\n", kind, place, what);
}
int ostore_host_held(void* dev, uint64_t rec) {
    (void)dev;
    (void)rec;
    return 0;
}
void ostore_host_unlinked(void* dev, uint64_t rec) {
    (void)rec;
    ostore_host_fail(dev, "verify attempted an unlink");
}

int main(int argc, char** argv) {
    int ids = argc == 3 && strcmp(argv[2], "--cell-ids") == 0;
    int roots = argc == 3 && strcmp(argv[2], "--root-ids") == 0;
    if (argc != 2 && !ids && !roots) {
        fprintf(stderr, "usage: storeverify disk.img [--cell-ids|--root-ids]\n");
        return 2;
    }
    FILE*       f = fopen(argv[1], "rb");
    struct stat sb;
    if (!f || fstat(fileno(f), &sb) != 0) {
        perror(argv[1]);
        return 1;
    }
    /* Match store_open: a partial 2 MiB extent contributes no pages,
     * and the guest uses at most the first 64 GiB of a larger device. */
    uint64_t pages = (uint64_t)sb.st_size / OSTORE_PAGE_SIZE;
    pages -= pages % OSTORE_BLOCK_PAGES;
    if (pages > OSTORE_DEVICE_MAX)
        pages = OSTORE_DEVICE_MAX;
    if (ostore_open(&store, f, pages) != 0) {
        fprintf(stderr, "cannot open store\n");
        return 1;
    }
    struct ostore_reach* reach = calloc(pages, sizeof *reach);
    if (!reach || ostore_verify(&store, reach, 1) != 0)
        return 1;
    free(reach);
    struct ostore_stats stats;
    ostore_stats(&store, &stats);
    printf(
        "verified generation %" PRIu64 ", %" PRIu64 " objects, %" PRIu64 " listed, %" PRIu64
        " pages free\n",
        stats.generation,
        stats.objects,
        stats.dying,
        stats.free_pages);
    if (ids || roots) {
        for (uint64_t i = 2; i < store.table.head.count; i++) {
            const struct ostore_record* r = &store.table.rec[i];
            if (!(r->flags & OSTORE_REC_USED)
                || (r->flags & (OSTORE_REC_NEW | OSTORE_REC_DELETING)))
                continue;
            if (ids && (r->flags & OSTORE_REC_CELL))
                printf("cell object %016" PRIx64 "%016" PRIx64 "\n", r->id[0], r->id[1]);
            if (roots && r->owner == 0) {
                printf("ownerless ");
                for (size_t k = 0; k < sizeof r->id; k++)
                    printf("%02x", ((const uint8_t*)r->id)[k]);
                putchar('\n');
            }
        }
    }
    return fclose(f) != 0;
}
