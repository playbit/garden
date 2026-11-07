/* sv/store.c: the store on a block device. docs/m2.md section 2. */
#include "sv/store.h"
#include "sv/linux.h"
#include "sv/print.h"
#include "sv/sv.h"

static int64_t  store_fd = -1;
static uint64_t store_size; /* bytes, what BLKGETSIZE64 said */

void store_open(const char* path) {
    int64_t fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (fd < 0) {
        print_str(SV_STDERR, "sv: store: cannot open ");
        print_str(SV_STDERR, path);
        print_str(SV_STDERR, "\n");
        sv_exit(SV_EXIT_SV_ERROR);
    }
    uint64_t size = 0;
    if (linux_ioctl(fd, LINUX_BLKGETSIZE64, &size) < 0) {
        sv_die("store: BLKGETSIZE64 failed: not a block device?");
    }
    store_fd = fd;
    store_size = size;
    print_str(SV_STDERR, "sv: store: ");
    print_str(SV_STDERR, path);
    print_str(SV_STDERR, ", ");
    print_u64(SV_STDERR, store_size);
    print_str(SV_STDERR, " bytes\n");
}
