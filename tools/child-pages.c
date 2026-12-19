/* A fresh initramfs for the shared-page storage regression, built by
 * check-child-pages.sh. No parent access to the mapping precedes discovery. */
#include "cell/sys.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/room.h"
#include "bedrock/bedrock.h"
#include "bedrock/vm.h"

static int64_t console;

struct print_line* bedrock_print_line(void) {
    static struct print_line line;
    return &line;
}

void bedrock_die(const char* why) {
    print_str(console, "child pages test failed: ");
    print_str(console, why);
    print_str(console, "\n");
    linux_reboot_power_off();
    linux_exit_group(1);
}

/* The fixture has one caller and owns both mappings after wait4. */
int bedrock_locked(void) {
    return 1;
}
static bool unmapping;

bool bedrock_unmapping(void) {
    return unmapping;
}
_Noreturn void bedrock_main(uint64_t* sp) {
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
        bedrock_die("invalid host page size");
    }
    if (linux_mount("proc", "/proc", "proc", 0, NULL) < 0 || task_memory_init() < 0) {
        bedrock_die("initialize page accounting");
    }
    room_init(page);
    uint8_t* block;
    if (vm_alloc_host(SYS_BLOCK_SIZE, &block) < 0) {
        bedrock_die("map one pool unit");
    }
    uint8_t* extent;
    uint8_t* mapping;
    uint64_t size = 6 * SYS_BLOCK_SIZE;
    if (vm_extent_alloc(size, &extent, &mapping) < 0 || room_extent_absent(extent, size) != size)
        bedrock_die("reserve an untouched Memory extent");
    int64_t pid = linux_call6(LINUX_NR_clone, 17 /* SIGCHLD, a separate mm */, 0, 0, 0, 0, 0);
    if (pid == 0) {
        block[0] = 42;
        block[SYS_BLOCK_SIZE - 1] = 71;
        extent[2 * SYS_BLOCK_SIZE + page] = 18;
        extent[size - 1] = 19;
        linux_exit_group(0);
    }
    int status = -1;
    if (pid < 0 || linux_call6(260 /* wait4 */, pid, (intptr_t)&status, 0, 0, 0, 0) != pid
        || status)
    {
        bedrock_die("child writer");
    }
    unmapping = true;
    if (room_extent_absent(extent, size) != size - 2 * page)
        bedrock_die("count child pages during deferred release");
    unmapping = false;
    /* A seek can find data inside the final block or past the end
     * of the range being counted. Both holes stay fully charged. */
    if (room_extent_absent(extent, size) != size - 2 * page
        || room_extent_absent(extent, 2 * SYS_BLOCK_SIZE) != 2 * SYS_BLOCK_SIZE
        || task_discard(extent, size) < 0 || room_extent_absent(extent, size) != size)
        bedrock_die("count child pages across holes and after discard");
    vm_extent_free(mapping, size);
    uint64_t present[SYS_BLOCK_SIZE / SYS_PAGE_SIZE / 64];
    room_present(block, SYS_BLOCK_SIZE, present);
    uint64_t count = SYS_BLOCK_SIZE / page;
    for (uint64_t i = 0; i < count; i++) {
        uint64_t seen = (present[i / 64] >> (i % 64)) & 1;
        if (seen != (i == 0 || i == count - 1)) {
            bedrock_die("child populated precisely the first and last pages");
        }
    }
    if (room_shared_absent(block, SYS_BLOCK_SIZE) != SYS_BLOCK_SIZE - 2 * page || block[0] != 42
        || block[SYS_BLOCK_SIZE - 1] != 71 || task_discard(block, SYS_BLOCK_SIZE) < 0)
    {
        bedrock_die("recycle child-written pages");
    }
    if (room_shared_absent(block, SYS_BLOCK_SIZE) != SYS_BLOCK_SIZE || block[0] != 0
        || block[SYS_BLOCK_SIZE - 1] != 0)
    {
        bedrock_die("recycled block must be sparse and zero");
    }
    print_str(console, "child pages test passed\n");
    linux_reboot_power_off();
    linux_exit_group(1);
}
