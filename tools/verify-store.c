/* Verify a stopped guest's disk using the store reader and both copies of its
 * metadata. This tool can also inspect a disk left by a killed guest. */
#include "lib/ostore.h"

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

static struct ostore store;

const uint64_t ostore_host_record_size = 0;

void* ostore_host_reserve(void* old, uint64_t old_size, uint64_t size) {
    void* p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (p == MAP_FAILED)
        return NULL;
    if (old && munmap(old, old_size))
        abort();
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
void ostore_host_unlinked(void* dev, uint64_t rec, uint64_t old_flags) {
    (void)old_flags;
    (void)rec;
    ostore_host_fail(dev, "verify attempted an unlink");
}

/* Reserve backing before mmap: writing through a sparse mapping on a
 * full temporary volume can raise SIGBUS instead of returning ENOSPC. */
static int allocate_workspace(int fd, off_t size) {
#ifdef F_PREALLOCATE
    fstore_t request = {
        .fst_flags = F_ALLOCATEALL, .fst_posmode = F_PEOFPOSMODE, .fst_length = size
    };
    if (fcntl(fd, F_PREALLOCATE, &request) < 0)
        return -1;
    return ftruncate(fd, size);
#else
    int error = posix_fallocate(fd, 0, size);
    if (error)
        errno = error;
    return error ? -1 : 0;
#endif
}

int main(int argc, char** argv) {
    int ids = argc == 3 && strcmp(argv[2], "--cell-ids") == 0;
    int roots = argc == 3 && strcmp(argv[2], "--root-ids") == 0;
    int places = argc == 3 && strcmp(argv[2], "--places") == 0;
    if (argc != 2 && !ids && !roots && !places) {
        fprintf(stderr, "usage: storeverify disk.img [--cell-ids|--root-ids|--places]\n");
        return 2;
    }
    FILE*       f = fopen(argv[1], "rb");
    struct stat sb;
    if (!f || fstat(fileno(f), &sb) != 0) {
        perror(argv[1]);
        return 1;
    }
    uint64_t pages = (uint64_t)sb.st_size / OSTORE_PAGE_SIZE;
    pages -= pages % OSTORE_BLOCK_PAGES;
    if (ostore_open(&store, f, pages) != 0) {
        fprintf(stderr, "cannot open store\n");
        return 1;
    }
    /* Reachability is random access. Let the OS page it to a temporary
     * file while walking a volume larger than available RAM. */
    FILE*  backing = tmpfile();
    size_t size = store.pages * sizeof(struct ostore_reach);
    if (!backing || allocate_workspace(fileno(backing), (off_t)size)) {
        perror("verify workspace");
        return 1;
    }
    struct ostore_reach* reach = mmap(
        NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fileno(backing), 0);
    if (reach == MAP_FAILED) {
        perror("map verify workspace");
        return 1;
    }
    if (ostore_verify(&store, reach, 1) != 0)
        return 1;
    if (places) {
        /* Physical pages for tools/corrupt.sh, each under its first owner. */
        for (uint64_t p = 0; p < store.pages; p++) {
            const struct ostore_reach* r = &reach[p];
            if (r->record < 2)
                continue;
            if (r->kind == OSTORE_AT_PAGE)
                printf("record %u page %" PRIu64 " at %" PRIu64 "\n", r->record, r->pos, p);
            if (r->kind == OSTORE_AT_NODE && r->level == 1)
                printf(
                    "record %u block %" PRIu64 " node copy %u at %" PRIu64 "\n",
                    r->record,
                    r->pos,
                    r->copy,
                    p);
        }
    }
    if (munmap(reach, size) || fclose(backing))
        return 1;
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
        for (uint64_t i = 2; i < store.table.head->count; i++) {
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
