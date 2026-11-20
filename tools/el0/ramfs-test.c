/* A fresh initramfs for the shared-page storage regression, built by
 * check-ramfs.sh. No parent access to the mapping precedes discovery. */
#include "cell/sys.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/room.h"
#include "sv/sv.h"
#include "tools/el0/pages.h"

static int64_t  console;
static uint64_t page;

void sv_die(const char* why) {
    print_str(console, "ramfs test failed: ");
    print_str(console, why);
    print_str(console, "\n");
    linux_reboot_power_off();
    linux_exit_group(1);
}

/* The fixture has one caller and owns both mappings after wait4. */
int sv_locked(void) {
    return 1;
}
uint64_t room_page(void) {
    return page;
}

_Noreturn void sv_main(uint64_t* sp) {
    console = linux_openat(LINUX_AT_FDCWD, "/dev/console", LINUX_O_RDWR);
    uint64_t* aux = sp + sp[0] + 2; /* first environment pointer */
    while (*aux++) {}
    for (; aux[0]; aux += 2) {
        if (aux[0] == LINUX_AT_PAGESZ) {
            page = aux[1];
            break;
        }
    }
    if (page < SYS_PAGE_SIZE || SYS_BLOCK_SIZE % page || SYS_BLOCK_SIZE / page < 3) {
        sv_die("invalid host page size");
    }
    int64_t fd = linux_call6(
        LINUX_NR_openat,
        LINUX_AT_FDCWD,
        (intptr_t)"/pool",
        LINUX_O_CREAT | LINUX_O_RDWR,
        0600,
        0,
        0);
    if (fd < 0 || linux_call6(46 /* ftruncate */, fd, SYS_BLOCK_SIZE, 0, 0, 0, 0) < 0) {
        sv_die("create sparse ramfs block");
    }
    int64_t m = linux_mmap(
        SYS_BLOCK_SIZE, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_SHARED, fd);
    if (m < 0 || linux_close(fd) < 0) {
        sv_die("map shared block");
    }
    uint8_t* block = (uint8_t*)(uintptr_t)m;
    int64_t  pid = linux_call6(LINUX_NR_clone, 17 /* SIGCHLD, a separate mm */, 0, 0, 0, 0, 0);
    if (pid == 0) {
        block[0] = 42;
        block[SYS_BLOCK_SIZE - 1] = 71;
        linux_exit_group(0);
    }
    int status = -1;
    if (pid < 0 || linux_call6(260 /* wait4 */, pid, (intptr_t)&status, 0, 0, 0, 0) != pid
        || status)
    {
        sv_die("child writer");
    }
    uint64_t present[SYS_BLOCK_SIZE / SYS_PAGE_SIZE / 64];
    room_present(block, SYS_BLOCK_SIZE, present);
    uint64_t last = SYS_BLOCK_SIZE / page - 1;
    if (!(present[0] & 1) || !(present[last / 64] & (UINT64_C(1) << (last % 64)))) {
        sv_die("missing first or last child-written page");
    }
    uint64_t middle = last / 2;
    if (present[middle / 64] & (UINT64_C(1) << (middle % 64))) {
        sv_die("untouched middle page reported present");
    }
    if (block[0] != 42 || block[SYS_BLOCK_SIZE - 1] != 71
        || linux_madvise(block, SYS_BLOCK_SIZE, LINUX_MADV_DONTNEED) < 0 || block[0] != 0
        || block[SYS_BLOCK_SIZE - 1] != 0)
    {
        sv_die("recycled block retained child data");
    }
    uint8_t resident;
    if (linux_mincore(block + middle * page, page, &resident) < 0 || (resident & 1)) {
        sv_die("recycling populated an untouched page");
    }
    print_str(console, "ramfs test passed\n");
    linux_reboot_power_off();
    linux_exit_group(1);
}
