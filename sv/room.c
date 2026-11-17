/* sv/room.c: see sv/room.h. */
#include "sv/room.h"

#include "sv/cap.h"
#include "sv/cell.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/sv.h"

/* What sv keeps free, 32 MiB: room_has says no to what would leave less
 * than this available beside the owed. It is for what no sum here holds,
 * the memory cells take after a check has passed
 * (docs/measurements/memory-room.md): the starts in flight, cells whose
 * start was granted and whose first pages are not touched yet, 3.2 MiB
 * with eight trees spawning at once; a start that takes more than
 * SV_CELL_RAM, 8.5 MiB for a cell of tests/swell, whose binary is laid out
 * over four huge pages; and cells that touch more of their RAM as they
 * run, of which the tree's largest are the compositor, 16 MiB at its
 * end, and tests/stack, 22: 9 and 15 more than their starts were counted
 * as. 29 MiB together, and 32 kept. Under it the kernel has 11 MiB of
 * its own on a machine of 2 GiB: MemAvailable is 0 where the free pages
 * are the zone's high watermark, 33 MiB, and an allocation finds none at
 * its min, 22 MiB. Those were measured when every start was counted as
 * 7 MiB, a cell zeroed its .bss and nothing it touched past its count was
 * asked. A start from the eighth slot on is counted as 1 MiB now and takes
 * half of it (sv/main.c, SV_CELL_RAM), and a cell's .bss and stacks past
 * its first two blocks are promised (sv/room.h), so less is in flight;
 * what is left unasked is sv/room.h's to say. */
#define ROOM_KEPT (SYS_U64(32) << 20)

static uint64_t page;            /* the host's page size */
static int64_t  meminfo_fd = -1; /* /proc/meminfo, open for the run */
static int64_t  pagemap_fd = -1; /* /proc/self/pagemap, likewise */

/* An entry of /proc/self/pagemap, 8 bytes a page of ours
 * (Documentation/admin-guide/mm/pagemap.rst): bit 63, the page is
 * present; bit 62, the entry is a swap entry; bit 56, the page is mapped
 * exclusively, here and nowhere else. */
#define PAGEMAP_PRESENT   (UINT64_C(1) << 63)
#define PAGEMAP_SWAP      (UINT64_C(1) << 62)
#define PAGEMAP_EXCLUSIVE (UINT64_C(1) << 56)

/* sv's static data, which the kernel maps with the program and backs when
 * touched like any other of its mappings (lld's symbols). */
extern char __bss_start[];
extern char _end[];

/* sv's own mappings (room_own), and the bytes of them that the host had
 * no page for when they were last counted. Nothing gives a page of them
 * back, so the count only falls, and one from before is never too low:
 * room_has counts again only where the answer would be no (own_owed). */
#define ROOM_OWN_MAX 8
static struct {
    const uint8_t* at;
    uint64_t       size;
} own[ROOM_OWN_MAX];
static uint32_t own_count;
static uint64_t own_absent;

static struct {
    uint64_t count;
    uint64_t bytes;     /* the last one refused: what was asked, */
    uint64_t available; /* what the kernel said was available, */
    uint64_t owed;      /* and what of that sv had promised */
} refused[ROOM_USES];

void room_init(uint64_t host_page) {
    if (host_page < SYS_PAGE_SIZE || (host_page & (host_page - 1)) != 0
        || SYS_BLOCK_SIZE % host_page != 0)
    {
        sv_die(
            "the host's page size (AT_PAGESZ) is not a power of two from 4 KiB that divides a "
            "block");
    }
    page = host_page;
    meminfo_fd = linux_openat(LINUX_AT_FDCWD, "/proc/meminfo", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (meminfo_fd < 0) {
        sv_die("cannot open /proc/meminfo (CONFIG_PROC_FS)");
    }
    pagemap_fd = linux_openat(
        LINUX_AT_FDCWD, "/proc/self/pagemap", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (pagemap_fd < 0) {
        sv_die("cannot open /proc/self/pagemap (CONFIG_PROC_PAGE_MONITOR)");
    }
    const uint8_t* from = (const uint8_t*)((uintptr_t)__bss_start & ~(uintptr_t)(page - 1));
    const uint8_t* to = (const uint8_t*)(((uintptr_t)_end + page - 1) & ~(uintptr_t)(page - 1));
    room_own(from, (uint64_t)(to - from)); /* 107 MiB, most the endpoints' queues and the store */
}

void room_own(const uint8_t* at, uint64_t size) {
    if (own_count == ROOM_OWN_MAX) {
        sv_die("bug: more mappings of sv's own than room_own has entries for");
    }
    own[own_count].at = at;
    own[own_count].size = size;
    own_count++;
    own_absent += room_absent(at, size);
}

/* The bytes of sv's own mappings that the host has no page for, counted
 * now. Bound: the mappings. */
static uint64_t own_owed(void) {
    own_absent = 0;
    for (uint32_t i = 0; i < own_count; i++) {
        own_absent += room_absent(own[i].at, own[i].size);
    }
    return own_absent;
}

/* A page the host has given sv is present and exclusively mapped. Present
 * alone is not it, and so mincore(2) is not the question: memory that was
 * only read is the kernel's zero page, 2 MiB of it at once under
 * thp_anon=2M:always, which is present, shared, and no memory of the
 * machine's until the first write takes a page for it. One read of an
 * untouched block had mincore say 2 MiB in memory and this say none
 * (docs/measurements/memory-room.md). 1.2 us a block of 2 MiB on the Mac.
 * A page the host is moving, by compaction (CONFIG_MIGRATION), reads as a
 * swap entry and not present while it moves, and is given all the same:
 * on this kernel nothing else reads so in sv's memory, which has no swap
 * (CONFIG_SWAP is off), no userfaultfd and no guard regions, the other
 * entries that do (fs/proc/task_mmu.c, pte_to_pagemap_entry, Linux 7.3.3).
 * Counted absent, it would lower a sum by more than it holds at the end
 * of what held the page (sv/cell.c, ram_release; sv/cap.c, pool_give). */
uint64_t room_absent(const uint8_t* at, uint64_t size) {
    static uint64_t entries[512]; /* a block a read on a host of 4 KiB pages */
    if (!sv_locked()) {
        sv_die("bug: the host's pages counted without the lock");
    }
    if (page == 0 || (uint64_t)(uintptr_t)at % page != 0 || size % page != 0) {
        sv_die("bug: room_absent before room_init, or of a range that is not whole host pages");
    }
    const uint64_t given = PAGEMAP_PRESENT | PAGEMAP_EXCLUSIVE;
    uint64_t       absent = 0;
    uint64_t       done = 0;     /* pages */
    while (done < size / page) { /* Bound: size, the entries' pages a turn */
        uint64_t n = size / page - done;
        if (n > sizeof entries / sizeof entries[0]) {
            n = sizeof entries / sizeof entries[0];
        }
        uint64_t first = (uint64_t)(uintptr_t)at / page + done;
        int64_t  r = linux_pread64(pagemap_fd, entries, n * sizeof entries[0], first * 8);
        if (r != (int64_t)(n * sizeof entries[0])) {
            sv_die("cannot read /proc/self/pagemap for a mapping of sv's own");
        }
        for (uint64_t i = 0; i < n; i++) {
            uint64_t e = entries[i];
            int      moving = (e & (PAGEMAP_PRESENT | PAGEMAP_SWAP)) == PAGEMAP_SWAP;
            absent += (e & given) == given || moving ? 0 : page;
        }
        done += n;
    }
    return absent;
}

uint64_t room_page(void) {
    if (page == 0) {
        sv_die("bug: the host's page size asked before room_init");
    }
    return page;
}

void room_present(const uint8_t* at, uint64_t size, uint64_t* present) {
    static uint64_t entries[SYS_BLOCK_SIZE / SYS_PAGE_SIZE]; /* a block at the smallest page */
    if (!sv_locked()) {
        sv_die("bug: the host's pages looked at without the lock");
    }
    if (page == 0 || (uint64_t)(uintptr_t)at % page != 0 || size % page != 0
        || size > SYS_BLOCK_SIZE)
    {
        sv_die("bug: room_present before room_init, or of a range that is not a block's pages");
    }
    uint64_t n = size / page;
    int64_t  r = linux_pread64(
        pagemap_fd, entries, n * sizeof entries[0], (uint64_t)(uintptr_t)at / page * 8);
    if (r != (int64_t)(n * sizeof entries[0])) {
        sv_die("cannot read /proc/self/pagemap for a unit of the block pool");
    }
    memset(present, 0, (n + 63) / 64 * sizeof present[0]);
    for (uint64_t i = 0; i < n; i++) {
        if ((entries[i] & (PAGEMAP_PRESENT | PAGEMAP_SWAP)) != 0) {
            present[i / 64] |= UINT64_C(1) << (i % 64);
        }
    }
}

/* "MemAvailable:" of /proc/meminfo, in bytes: the kernel's estimate of
 * what can be had without swapping, which is the free pages less the
 * zones' reserves (the high watermarks), and the page cache and the slab
 * that can be reclaimed, less what of those the kernel keeps
 * (Documentation/filesystems/proc.rst, "MemAvailable"; mm/show_mem.c,
 * si_mem_available). It is the count to refuse by: sysinfo(2)'s freeram
 * counts as used what the kernel would give back, the page cache of the
 * store's device and of the share, and counts as free the reserve below
 * which an allocation waits for memory that, with no swap and one
 * process, never comes. It is the third line of the file, and one read of
 * 0.5 us on the Mac (docs/measurements/memory-room.md). */
static uint64_t available(void) {
    static const char name[] = "MemAvailable:";
    char              text[256]; /* the first lines; a line is 28 bytes */
    int64_t           got = linux_pread64(meminfo_fd, text, sizeof text, 0);
    if (got < 0) {
        sv_die("cannot read /proc/meminfo");
    }
    uint64_t n = (uint64_t)got;
    uint64_t i = 0;
    while (i + sizeof name - 1 <= n && memcmp(text + i, name, sizeof name - 1) != 0) {
        while (i < n && text[i] != '\n') { /* Bound: the bytes read */
            i++;
        }
        i++; /* the next line */
    }
    if (i + sizeof name - 1 > n) {
        sv_die("/proc/meminfo has no MemAvailable in its first lines");
    }
    i += sizeof name - 1;
    while (i < n && text[i] == ' ') {
        i++;
    }
    uint64_t kib = 0;
    uint64_t digits = 0;
    while (i < n && text[i] >= '0' && text[i] <= '9' && digits < 15) { /* Bound: 15 digits */
        kib = kib * 10 + (uint64_t)(text[i] - '0');
        i++;
        digits++;
    }
    if (digits == 0 || i + 3 > n || memcmp(text + i, " kB", 3) != 0) {
        sv_die("/proc/meminfo: MemAvailable is not a number of kB");
    }
    return kib << 10;
}

/* Does what is available hold bytes beside the owed and the kept? */
static int holds(uint64_t have, uint64_t owe, uint64_t bytes) {
    return have >= owe && have - owe >= ROOM_KEPT && have - owe - ROOM_KEPT >= bytes;
}

/* The RAM's part of what sv has promised (sv/room.h): the blocks of
 * cells' RAM past their first CELL_RAM_START_LEAST, promised whole when
 * committed, at a start or a first touch, as a sum that a commit raises
 * and a cell's end lowers by that cell's part of it (sv/cell.h,
 * ram_owed), and that cell_ram_recount sets, with every cell's part, when
 * the sum alone would say no. */
static uint64_t ram_owed;

void room_ram_promise(uint64_t bytes) {
    if (!sv_locked()) {
        sv_die("bug: a cell's RAM promised without the lock");
    }
    ram_owed += bytes;
}

void room_ram_release(uint64_t bytes) {
    if (!sv_locked()) {
        sv_die("bug: a cell's RAM released without the lock");
    }
    if (bytes > ram_owed) {
        sv_die("bug: a cell's RAM released past what was promised of it");
    }
    ram_owed -= bytes;
}

/* What sv has promised and the host has not backed, in three parts. Its
 * own mappings: its static data and the display's buffers (room_own),
 * promised whole. The Memory objects: the blocks of their pool that hold
 * one, and each object of a block or more, a mapping of its own
 * (sv/cap.h, memory_owed). And the blocks of cells' RAM past their first
 * two (ram_owed). The block pool owes nothing: a unit's pages and its
 * node are written where it is taken (sv/space.c, unit_room), and its
 * records are sv's own. What a cell writes into a
 * small unit's pages that were zero, or into its first two blocks and its
 * boot state, is in none: sv/room.h says what that leaves. Each part is
 * counted from the host here. */
static uint64_t owed_recount(void) {
    ram_owed = cell_ram_recount();
    return own_owed() + memory_recount() + ram_owed;
}

uint64_t room_now(void) {
    uint64_t owe = owed_recount();
    uint64_t have = available();
    return holds(have, owe, 0) ? have - owe - ROOM_KEPT : 0;
}

int room_has(uint64_t bytes, enum room_use use) {
    if (!sv_locked()) {
        sv_die("bug: the machine's room asked without the lock");
    }
    if (use >= ROOM_USES) {
        sv_die("bug: room asked for no use");
    }
    if (bytes == 0) {
        return 1;
    }
    /* The owed before the available: a page touched between the two is
     * then counted in both, which errs to the safe side. The three sums
     * first, none below what is owed; and only where they say no, each
     * counted again from the host, less if anything was touched since. */
    uint64_t have = available();
    if (holds(have, own_absent + memory_owed() + ram_owed, bytes)) {
        return 1;
    }
    /* What this hold of the lock let go of is the host's still, to be
     * unmapped once the lock is given up (sv/sv.h, sv_unmap_later): a
     * large object dropped, or a cell ended, by an earlier op of this
     * doorbell. Unmapped now, so that the count that follows finds its
     * memory. In the hold, 0.67 ms a GiB: here only, where the answer
     * would otherwise be no. */
    sv_unmap_now();
    uint64_t owe = owed_recount();
    have = available();
    if (holds(have, owe, bytes)) {
        return 1;
    }
    refused[use].count++;
    refused[use].bytes = bytes;
    refused[use].available = have;
    refused[use].owed = owe;
    return 0;
}

static void say_kib(uint64_t bytes) {
    print_u64(SV_STDERR, bytes >> 10);
    print_str(SV_STDERR, " KiB");
}

void room_report(void) {
    static const char* const what[ROOM_USES] = {
        [ROOM_CELL] = "a cell's start",
        [ROOM_MEMORY] = "a Memory object",
        [ROOM_UNIT] = "a unit of the block pool",
        [ROOM_RAM] = "a unit of a cell's RAM",
        [ROOM_TABLE] = "a step of a capability table",
    };
    for (uint32_t use = 0; use < ROOM_USES; use++) {
        if (refused[use].count == 0) {
            continue;
        }
        print_str(SV_STDERR, "sv: memory: ");
        print_u64(SV_STDERR, refused[use].count);
        print_str(SV_STDERR, " times no room for ");
        print_str(SV_STDERR, what[use]);
        print_str(SV_STDERR, "; the last asked for ");
        say_kib(refused[use].bytes);
        print_str(SV_STDERR, " with ");
        say_kib(refused[use].available);
        print_str(SV_STDERR, " available, ");
        say_kib(refused[use].owed);
        print_str(SV_STDERR, " of them promised and ");
        say_kib(ROOM_KEPT);
        print_str(SV_STDERR, " kept free\n");
    }
}
