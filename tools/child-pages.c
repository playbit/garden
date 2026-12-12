/* A fresh initramfs for the shared-page storage regression, built by
 * check-child-pages.sh. No parent access to the mapping precedes discovery. */
#include "cell/sys.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/room.h"
#include "sv/sv.h"
#include "sv/vm.h"

static int64_t console;

struct print_line* sv_print_line(void) {
    static struct print_line line;
    return &line;
}

void sv_die(const char* why) {
    print_str(console, "child pages test failed: ");
    print_str(console, why);
    print_str(console, "\n");
    linux_reboot_power_off();
    linux_exit_group(1);
}

/* The fixture has one caller and owns both mappings after wait4. */
int sv_locked(void) {
    return 1;
}
_Noreturn void sv_main(uint64_t* sp) {
    console = linux_openat(LINUX_AT_FDCWD, "/dev/console", LINUX_O_RDWR);
    uint64_t  page = 0;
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
    if (linux_mount("proc", "/proc", "proc", 0, NULL) < 0 || task_memory_init() < 0) {
        sv_die("initialize page accounting");
    }
    room_init(page);
    uint8_t* block;
    if (vm_alloc_host(SYS_BLOCK_SIZE, &block) < 0) {
        sv_die("map one pool unit");
    }
    int64_t pid = linux_call6(LINUX_NR_clone, 17 /* SIGCHLD, a separate mm */, 0, 0, 0, 0, 0);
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
    uint64_t count = SYS_BLOCK_SIZE / page;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t seen = (present[i / 64] >> (i % 64)) & 1;
        if (seen != (i == 0 || i == count - 1)) {
            sv_die("child populated precisely the first and last pages");
        }
    }
    if (room_shared_absent(block, SYS_BLOCK_SIZE) != SYS_BLOCK_SIZE - 2 * page || block[0] != 42
        || block[SYS_BLOCK_SIZE - 1] != 71 || task_discard(block, SYS_BLOCK_SIZE) < 0)
    {
        sv_die("recycle child-written pages");
    }
    if (room_shared_absent(block, SYS_BLOCK_SIZE) != SYS_BLOCK_SIZE || block[0] != 0
        || block[SYS_BLOCK_SIZE - 1] != 0)
    {
        sv_die("recycled block must be sparse and zero");
    }
    print_str(console, "child pages test passed\n");
    linux_reboot_power_off();
    linux_exit_group(1);
}
