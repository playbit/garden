/* bedrock/room.c: see bedrock/room.h. */
#include "bedrock/room.h"

#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/bedrock.h"
#include "bedrock/space.h"
#include "bedrock/vm.h"

/* What Bedrock keeps free, 32 MiB: room_has says no to what would leave less
 * than this available beside the owed. It is for what no sum here holds,
 * the memory cells take after a check has passed
 * (docs/measurements/memory-room.md): the starts in flight, cells whose
 * start was granted and whose first pages are not touched yet, 3.2 MiB
 * with eight trees spawning at once; a start that takes more than
 * BEDROCK_CELL_RAM, 8.5 MiB for a cell of tests/swell, whose binary was laid
 * out over four huge pages then; and cells that touch more of their RAM as they
 * run, of which the tree's largest are the compositor, 16 MiB at its
 * end, and tests/stack, 22: 9 and 15 more than their starts were counted
 * as. 29 MiB together, and 32 kept. Under it the kernel has some 4 MiB
 * of its own on a machine of 2 GiB: MemAvailable is 0 where the free
 * pages are the zone's high watermark, 9.5 MiB, and an allocation finds
 * none at its min, 5.6 MiB (mm/page_alloc.c, calculate_min_free_kbytes).
 * It had 11, between 33 and 22, while the huge-page policy was on, which
 * raises the min for the sake of whole pageblocks (mm/khugepaged.c,
 * set_recommended_min_free_kbytes; docs/measurements/huge-pages-off.md).
 * The 29 were measured when every start was counted as
 * 7 MiB, a cell zeroed its .bss and nothing it touched past its count was
 * asked. A start is counted as 1 MiB now and takes
 * half of it (bedrock/main.c, BEDROCK_CELL_RAM), and a cell's .bss and stacks past
 * its first block are promised (bedrock/room.h), so less is in flight;
 * what is left unasked is bedrock/room.h's to say. */
#define ROOM_KEPT (SYS_U64(32) << 20)

static uint64_t page;             /* the host's page size */
static int64_t  meminfo_fd = -1;  /* /proc/meminfo, open for the run */
static int64_t  zoneinfo_fd = -1; /* /proc/zoneinfo, boot and slow admission */
static int64_t  pagemap_fd = -1;  /* /proc/self/pagemap, likewise */

/* An entry of /proc/self/pagemap, 8 bytes a page of ours
 * (Documentation/admin-guide/mm/pagemap.rst): bit 63, the page is
 * present; bit 62, the entry is a swap entry; bit 56, the page is mapped
 * exclusively, here and nowhere else. */
#define PAGEMAP_PRESENT   (UINT64_C(1) << 63)
#define PAGEMAP_SWAP      (UINT64_C(1) << 62)
#define PAGEMAP_EXCLUSIVE (UINT64_C(1) << 56)

/* Bedrock's static data, which the kernel maps with the program and backs when
 * touched like any other of its mappings (lld's symbols). */
extern char __bss_start[];
extern char _end[];

/* Bedrock's own mappings (room_own), and the bytes of them that the host had
 * no page for when they were last counted. Nothing gives a page of them
 * back, so the count only falls, and one from before is never too low:
 * room_has counts again only where the answer would be no (own_owed). */
#define ROOM_OWN_MAX 8
static struct {
    const uint8_t* at;
    uint64_t       size;
    bool           shared;
} own[ROOM_OWN_MAX];
static uint32_t own_count;
static uint64_t own_absent;

static struct {
    uint64_t count;
    uint64_t bytes;     /* the last one refused: what was asked, */
    uint64_t available; /* what the kernel said was available, */
    uint64_t owed;      /* and what of that Bedrock had promised */
} refused[ROOM_USES];

void room_init(uint64_t host_page) {
    if (host_page < SYS_PAGE_SIZE || (host_page & (host_page - 1)) != 0
        || SYS_BLOCK_SIZE % host_page != 0)
    {
        bedrock_die(
            "the host's page size (AT_PAGESZ) is not a power of two from 4 KiB that divides a "
            "block");
    }
    page = host_page;
    meminfo_fd = linux_openat(LINUX_AT_FDCWD, "/proc/meminfo", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (meminfo_fd < 0) {
        bedrock_die("cannot open /proc/meminfo (CONFIG_PROC_FS)");
    }
    zoneinfo_fd = linux_openat(LINUX_AT_FDCWD, "/proc/zoneinfo", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    pagemap_fd = linux_openat(
        LINUX_AT_FDCWD, "/proc/self/pagemap", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (pagemap_fd < 0) {
        bedrock_die("cannot open /proc/self/pagemap (CONFIG_PROC_PAGE_MONITOR)");
    }
    const uint8_t* from = (const uint8_t*)((uintptr_t)__bss_start & ~(uintptr_t)(page - 1));
    const uint8_t* to = (const uint8_t*)(((uintptr_t)_end + page - 1) & ~(uintptr_t)(page - 1));
    room_own(from, (uint64_t)(to - from), false);
}

void room_own(const uint8_t* at, uint64_t size, bool shared) {
    if (own_count == ROOM_OWN_MAX) {
        bedrock_die("bug: more mappings of Bedrock's own than room_own has entries for");
    }
    own[own_count].at = at;
    own[own_count].size = size;
    own[own_count].shared = shared;
    own_count++;
    own_absent += shared ? room_shared_absent(at, size) : room_absent(at, size);
}

/* The bytes of Bedrock's own mappings that the host has no page for, counted
 * now. Bound: the mappings. */
static uint64_t own_owed(void) {
    own_absent = 0;
    for (uint32_t i = 0; i < own_count; i++) {
        own_absent += own[i].shared ? room_shared_absent(own[i].at, own[i].size)
                                    : room_absent(own[i].at, own[i].size);
    }
    return own_absent;
}

/* A page the host has given Bedrock is present and exclusively mapped. Present
 * alone is not it, and so mincore(2) is not the question: memory that was
 * only read is the kernel's zero page, which is present, shared, and no
 * memory of the machine's until the first write takes a page for it.
 * One read of an untouched block, 2 MiB of that page at once when the
 * host's huge pages were on, had mincore say 2 MiB in memory and this say
 * none (docs/measurements/memory-room.md). 1.2 us a block of 2 MiB on the
 * Mac.
 * A page the host is moving, by compaction (CONFIG_MIGRATION), reads as a
 * swap entry and not present while it moves, and is given all the same:
 * on this kernel nothing else reads so in Bedrock's memory, which has no swap
 * (CONFIG_SWAP is off), no userfaultfd and no guard regions, the other
 * entries that do (fs/proc/task_mmu.c, pte_to_pagemap_entry, Linux 7.3.3).
 * Counted absent, it would lower a sum by more than it holds at the end
 * of what held the page (bedrock/cell.c, ram_release; bedrock/cap.c, pool_give). */
uint64_t room_absent(const uint8_t* at, uint64_t size) {
    static uint64_t entries[512]; /* a block a read on a host of 4 KiB pages */
    if (!bedrock_locked()) {
        bedrock_die("bug: the host's pages counted without the lock");
    }
    if (page == 0 || (uint64_t)(uintptr_t)at % page != 0 || size % page != 0) {
        bedrock_die(
            "bug: room_absent before room_init, or of a range that is not whole host pages");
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
            bedrock_die("cannot read /proc/self/pagemap for a mapping of Bedrock's own");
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

/* A shared page can be populated by a cell without a PTE in Bedrock. The
 * Linux kernel in the Garden image has no swap, so file residency also counts committed data. */
uint64_t room_shared_absent(const uint8_t* at, uint64_t size) {
    uint8_t  resident[512];
    uint64_t absent = 0;
    if (!bedrock_locked() || !page || (uintptr_t)at % page || size % page)
        bedrock_die("unaligned shared memory count or missing Bedrock lock");
    while (size) {
        uint64_t count = size / page;
        if (count > sizeof resident)
            count = sizeof resident;
        if (linux_mincore(at, count * page, resident) < 0)
            bedrock_die("mincore of a shared range");
        for (uint64_t i = 0; i < count; i++)
            if (!(resident[i] & 1))
                absent += page;
        at += count * page;
        size -= count * page;
    }
    return absent;
}

/* After an empty block, skip whole holes in the cell pages file
 * (Linux UAPI linux/fs.h, SEEK_DATA and lseek(2), ENXIO). A page
 * touched meanwhile is still charged as missing, which is safe.
 * Only mincore can retire a promise, even in a reported data range. */
uint64_t room_extent_absent(const uint8_t* at, uint64_t size) {
    if (!size || size % SYS_BLOCK_SIZE)
        bedrock_die("invalid Memory extent size");
    /* shmem_file_llseek and shmem_fallocate take the same inode
     * lock (Linux mm/shmem.c). Keep deferred release off our path. */
    if (bedrock_unmapping())
        return room_shared_absent(at, size);
    uint64_t absent = 0;
    while (size) { /* Bound: at least one block per turn. */
        uint64_t missing = room_shared_absent(at, SYS_BLOCK_SIZE);
        absent += missing;
        at += SYS_BLOCK_SIZE;
        size -= SYS_BLOCK_SIZE;
        if (!size || missing != SYS_BLOCK_SIZE)
            continue;
        int64_t offset = (int64_t)(uintptr_t)at;
        int64_t data = linux_lseek(task_memory_fd(), offset, LINUX_SEEK_DATA);
        if (data == -LINUX_ENXIO)
            return absent + size;
        if (data < offset)
            bedrock_die("seek to data in a Memory extent");
        uint64_t hole = (uint64_t)(data - offset);
        if (hole >= size)
            return absent + size;
        hole -= hole % SYS_BLOCK_SIZE;
        absent += hole;
        at += hole;
        size -= hole;
    }
    return absent;
}

uint64_t room_page(void) {
    if (page == 0) {
        bedrock_die("bug: the host's page size asked before room_init");
    }
    return page;
}

void room_present(const uint8_t* at, uint64_t size, uint64_t* present) {
    uint8_t resident[SYS_BLOCK_SIZE / SYS_PAGE_SIZE];
    if (!bedrock_locked() || !page || (uintptr_t)at % page || size % page || size > SYS_BLOCK_SIZE)
        bedrock_die("invalid block-pool residency request");
    uint64_t n = size / page;
    if (linux_mincore(at, size, resident) < 0)
        bedrock_die("mincore of a shared block");
    memset(present, 0, (n + 63) / 64 * sizeof *present);
    for (uint64_t i = 0; i < n; i++) {
        if (resident[i] & 1)
            present[i / 64] |= UINT64_C(1) << (i % 64);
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
        bedrock_die("cannot read /proc/meminfo");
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
        bedrock_die("/proc/meminfo has no MemAvailable in its first lines");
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
        bedrock_die("/proc/meminfo: MemAvailable is not a number of kB");
    }
    return kib << 10;
}

/* Linux 7.3.3 takes pages out of NR_FREE_PAGES on the way from the
 * buddy to a CPU's free list and puts them back only on return to the
 * buddy (mm/page_alloc.c, rmqueue_bulk and free_pcppages_bulk). A
 * discard may leave hundreds of MiB there. Count only complete pageset
 * count lines (mm/vmstat.c, zoneinfo_show_print). Missing or truncated
 * output can only reduce the count. Under Bedrock's lock. */
static uint64_t cpu_free(void) {
    static char       text[8192];
    static const char field[] = "              count:";
    if (zoneinfo_fd < 0)
        return 0;
    int64_t n = linux_pread64(zoneinfo_fd, text, sizeof text, 0);
    if (n <= 0)
        return 0;
    uint64_t pages = 0;
    for (int64_t i = 0; i < n;) {
        int64_t start = i;
        while (i < n && text[i] != '\n')
            i++;
        int64_t p = start + (int64_t)sizeof field - 1;
        if (i < n && p < i && !memcmp(text + start, field, sizeof field - 1)) {
            while (p < i && text[p] == ' ')
                p++;
            uint64_t count = 0;
            for (; p < i && text[p] >= '0' && text[p] <= '9' && count < 100000000; p++)
                count = count * 10 + (uint64_t)(text[p] - '0');
            if (p == i)
                pages += count;
        }
        i++;
    }
    return pages * page;
}

/* Use the lower of two samples of each list to discount pages
 * moving between them. This is still an estimate, like MemAvailable. */
static uint64_t available_with_cpu_pages(uint64_t have) {
    uint64_t first = cpu_free();
    if (!first)
        return have;
    uint64_t now = available();
    uint64_t last = cpu_free();
    return (have < now ? have : now) + (first < last ? first : last);
}

/* Does what is available hold bytes beside the owed and the kept? */
static int holds(uint64_t have, uint64_t owe, uint64_t bytes) {
    return have >= owe && have - owe >= ROOM_KEPT && have - owe - ROOM_KEPT >= bytes;
}

/* The RAM's part of what Bedrock has promised (bedrock/room.h): the blocks of
 * cells' RAM past their first SYS_RAM_START_LEAST, promised whole when
 * committed, at a start or a first touch, as a sum that a commit raises
 * and a cell's end lowers by that cell's part of it (bedrock/cell.h,
 * ram_owed), and that cell_ram_recount sets, with every cell's part, when
 * the sum alone would say no. Also the page tables promised for each
 * live stack alias, which a recount keeps in full (bedrock/cap.h). */
static uint64_t ram_owed;

void room_ram_promise(uint64_t bytes) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell's RAM promised without the lock");
    }
    ram_owed += bytes;
}

void room_ram_release(uint64_t bytes) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell's RAM released without the lock");
    }
    if (bytes > ram_owed) {
        bedrock_die("bug: a cell's RAM released past what was promised of it");
    }
    ram_owed -= bytes;
}

/* Recount each pool against its own backing. Shared shmem measures pages
 * present in any task, while private mappings count pages owned by Bedrock. */
static uint64_t owed_recount(void) {
    ram_owed = cell_ram_recount();
    return own_owed() + memory_recount() + ram_owed + space_recount();
}

uint64_t room_now(void) {
    uint64_t owe = owed_recount();
    uint64_t have = available();
    return holds(have, owe, 0) ? have - owe - ROOM_KEPT : 0;
}

/* Set the boot share from the same estimate as final admission.
 * Unpacking the image can leave tens of MiB on a CPU's free list.
 * Leave pool and table sizing (room_now) alone. */
uint64_t room_boot_limit(void) {
    uint64_t owe = owed_recount();
    uint64_t have = available_with_cpu_pages(available());
    return holds(have, owe, 0) ? have - owe - ROOM_KEPT : 0;
}

/* Give a waiting thread a turn every 32 huge blocks (64 MiB).
 * Releasing an entire pool can otherwise cost more than 100 ms. */
#define RECLAIM_BATCH (32 * SYS_BLOCK_SIZE)

static uint64_t cached_owed(void) {
    return own_absent + memory_owed() + ram_owed + space_owed();
}

/* No outstanding allocation, slot choice or transfer spans a break.
 * Prefer cached upper bounds. The final admission recounts if
 * necessary. Limit each request to one pool's worth of batches even if
 * another thread keeps filling the pool. */
void room_recover(struct cell* c, uint64_t bytes) {
    uint64_t incarnation = c->incarnation;
    uint64_t capacity = space_capacity();
    for (uint64_t done = 0; done < capacity; done += RECLAIM_BATCH) {
        /* The initial recount itself can take several milliseconds. */
        cell_handoff_off();
        bedrock_batch_break();
        if (c->incarnation != incarnation || c->stopping)
            break;
        uint64_t owe = cached_owed();
        uint64_t have = available();
        /* The cached estimate can make even a whole pool look too
         * small. Check actual promises and CPU lists before ruling it
         * out, just as at final admission. */
        if (!holds(have + capacity, owe, bytes)) {
            owe = owed_recount();
            have = available_with_cpu_pages(available());
        }
        if (holds(have, owe, bytes))
            break;
        uint64_t need = owe + ROOM_KEPT + bytes - have;
        if (need > capacity)
            break;
        /* Start with the measured shortfall. If Linux still reports too
         * little room, take a full batch even for a small shortage. */
        uint64_t batch = !done && need < RECLAIM_BATCH ? need : RECLAIM_BATCH;
        if (!space_reclaim(batch))
            break;
        if (holds(available(), owe, bytes))
            break;
    }
}

static uint64_t room_check(uint64_t least, uint64_t bytes, enum room_use use, uint64_t* retry) {
    if (!bedrock_locked()) {
        bedrock_die("bug: the machine's room asked without the lock");
    }
    if (use >= ROOM_USES || least > bytes) {
        bedrock_die("bug: invalid memory admission request");
    }
    if (bytes == 0) {
        return 0;
    }
    /* The owed before the available: a page touched between the two is
     * then counted in both, which errs to the safe side. The cached sums
     * first, none below what is owed; and only where they say no, each
     * counted again from the host, less if anything was touched since. */
    uint64_t have = available();
    if (holds(have, cached_owed(), bytes)) {
        return bytes;
    }
    /* What this hold of the lock let go of is the host's still, to be
     * unmapped once the lock is given up (bedrock/bedrock.h, bedrock_unmap_later): a
     * large object dropped, or a cell ended, by an earlier op of this
     * doorbell. Unmapped now, so that the count that follows finds its
     * memory. In the hold, 0.67 ms a GiB: here only, where the answer
     * would otherwise be no. */
    bedrock_unmap_now();
    uint64_t owe = owed_recount();
    have = available();
    /* The pool first evicts units of the kind it needs (bedrock/space.c,
     * unit_take) and asks as ROOM_SMALL when that was not enough.
     * Only an operation that can start over may release the lock. */
    if (!holds(have, owe, least) && use != ROOM_UNIT) {
        if (retry && !*retry) {
            *retry = least;
            return 0;
        }
        /* A table step, a snapshot pin or an edit's record can be part of
         * a larger operation. Stay under the lock and limit the work here. */
        if (!retry) {
            uint64_t need = owe + ROOM_KEPT + least - have;
            if (need <= space_capacity()
                && space_reclaim(need < RECLAIM_BATCH ? need : RECLAIM_BATCH))
                have = available();
        }
        if (!holds(have, owe, least))
            have = available_with_cpu_pages(have);
    }
    if (holds(have, owe, least)) {
        uint64_t fit = have - owe - ROOM_KEPT;
        return bytes < fit ? bytes : fit;
    }
    refused[use].count++;
    refused[use].bytes = least;
    refused[use].available = have;
    refused[use].owed = owe;
    return 0;
}

uint64_t room_up_to(uint64_t least, uint64_t bytes, enum room_use use) {
    return room_check(least, bytes, use, NULL);
}

int room_try(uint64_t bytes, enum room_use use, uint64_t* retry) {
    return room_check(bytes, bytes, use, retry) == bytes;
}

int room_has(uint64_t bytes, enum room_use use) {
    return room_up_to(bytes, bytes, use) == bytes;
}

static void say_kib(uint64_t bytes) {
    print_u64(BEDROCK_STDERR, bytes >> 10);
    print_str(BEDROCK_STDERR, " KiB");
}

void room_report(void) {
    static const char* const what[ROOM_USES] = {
        [ROOM_CELL] = "a cell's start",
        [ROOM_MEMORY] = "a Memory object",
        [ROOM_UNIT] = "a unit of the block pool",
        [ROOM_SMALL] = "a small unit of the block pool",
        [ROOM_RAM] = "a unit of a cell's RAM",
        [ROOM_STACK] = "a data stack's mapping",
        [ROOM_TABLE] = "a step of a capability table",
        [ROOM_STORE] = "store record metadata",
        [ROOM_OBJECTS] = "an object table step or a Channel reservation",
    };
    for (uint32_t use = 0; use < ROOM_USES; use++) {
        if (refused[use].count == 0) {
            continue;
        }
        print_str(BEDROCK_STDERR, "bedrock: memory: ");
        print_u64(BEDROCK_STDERR, refused[use].count);
        print_str(BEDROCK_STDERR, " times no room for ");
        print_str(BEDROCK_STDERR, what[use]);
        print_str(BEDROCK_STDERR, "; the last asked for ");
        say_kib(refused[use].bytes);
        print_str(BEDROCK_STDERR, " with ");
        say_kib(refused[use].available);
        print_str(BEDROCK_STDERR, " available, ");
        say_kib(refused[use].owed);
        print_str(BEDROCK_STDERR, " of them promised and ");
        say_kib(ROOM_KEPT);
        print_str(BEDROCK_STDERR, " kept free\n");
    }
}
