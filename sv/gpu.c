/* sv/gpu.c: the GPU ring's memory (docs/m7.md 3; cell/gpu.h).
 *
 * The ring is an ordinary Memory object: object_create_memory gives an
 * object of a block or more whole blocks of the pool, and a block of the
 * pool is a 2 MiB page of the host's when the pool is on huge pages
 * (thp_anon=2M:always, linux/garden.config). vzrun maps each piece by its
 * guest-physical address, so two things have to hold that sv cannot take
 * on trust: that a piece is one huge page, contiguous, and that it stays
 * where it is. The first sv reads in /proc/self/pagemap and
 * /proc/kpageflags (Documentation/admin-guide/mm/pagemap.rst: in the
 * first, 8 bytes a page of ours, bit 63 present, bits 0 to 54 the frame
 * number; in the second, 8 bytes a frame, bit 15 the head of a compound
 * page, bit 16 a tail of one, bit 22 a transparent huge page; both for a
 * reader with CAP_SYS_ADMIN, which init has). Aligned and contiguous is
 * not enough: 512 small pages can be both, and those the kernel moves.
 * The second is the kernel's rule: its
 * compaction skips a folio of pageblock order (mm/compaction.c,
 * skip_isolation_on_order), and the Garden kernel has no swap, NUMA
 * balancing, KSM, CMA or memory hotplug, the other things that move or
 * split one. mlock would not help: compaction moves locked small pages
 * (docs/measurements/m7-a1-gpu-ring.md).
 *
 * vzrun's mapping outlives every cell: it is of the pool's memory, and an
 * object's units go back to the pool when its last capability is
 * destroyed (sv/cap.h), so sv keeps one of its own to the ring for the
 * run: the pages are the ring's whoever drops its handle. What the pool
 * gives back to the host is whole blocks of other objects, never part of
 * the ring's. A restart of sv would have to keep the ring's pages out
 * too, since its next life has a pool of its own on the same memory: a
 * run that made the ring powers off where it would restart (sv/main.c,
 * restart). */
#include "sv/gpu.h"

#include <stddef.h>

#include "cell/gpu.h"
#include "cell/sys.h"
#include "sv/cap.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/port.h"
#include "sv/print.h"
#include "sv/sv.h"

_Static_assert(GPU_PIECE == SYS_BLOCK_SIZE, "a piece of the ring is a block of the pool");

#define PAGEMAP_PRESENT  (UINT64_C(1) << 63)
#define PAGEMAP_PFN_MASK ((UINT64_C(1) << 55) - 1)
#define KPF_HEAD         (UINT64_C(1) << 15) /* <linux/kernel-page-flags.h> KPF_COMPOUND_HEAD */
#define KPF_TAIL         (UINT64_C(1) << 16) /* KPF_COMPOUND_TAIL */
#define KPF_THP          (UINT64_C(1) << 22)

static uint64_t address[GPU_PIECES]; /* guest-physical, of each piece */
static int      created;

/* The frame number behind a page of ours. */
static uint64_t frame_of(int64_t pagemap, const uint8_t* va, uint64_t host_page) {
    uint64_t entry = 0;
    int64_t  r = linux_pread64(pagemap, &entry, sizeof entry, ((uintptr_t)va / host_page) * 8);
    if (r != (int64_t)sizeof entry) {
        sv_die("gpu: cannot read /proc/self/pagemap");
    }
    if ((entry & PAGEMAP_PRESENT) == 0 || (entry & PAGEMAP_PFN_MASK) == 0) {
        sv_die("gpu: the host does not say where a page of the ring is");
    }
    return entry & PAGEMAP_PFN_MASK;
}

/* The kernel's flags of a frame. */
static uint64_t flags_of(int64_t kpageflags, uint64_t frame) {
    uint64_t flags = 0;
    if (linux_pread64(kpageflags, &flags, sizeof flags, frame * 8) != (int64_t)sizeof flags) {
        sv_die("gpu: cannot read /proc/kpageflags");
    }
    return flags;
}

/* Piece's address when it is one huge page: aligned, every page of it
 * following the one before, the first the head of a transparent huge page
 * and every other a tail, so that no second head is among them. Else sv
 * ends. */
static uint64_t piece_address(
    int64_t pagemap, int64_t kpageflags, const uint8_t* piece, uint64_t host_page) {
    uint64_t first = frame_of(pagemap, piece, host_page);
    uint64_t head = flags_of(kpageflags, first);
    int      huge = (first * host_page) % GPU_PIECE == 0 && (head & KPF_HEAD) != 0
                 && (head & KPF_THP) != 0;
    for (uint64_t p = 1; p < GPU_PIECE / host_page; p++) { /* Bound: 512 at 4 KiB */
        if (frame_of(pagemap, piece + p * host_page, host_page) != first + p
            || (flags_of(kpageflags, first + p) & KPF_TAIL) == 0)
        {
            huge = 0;
        }
    }
    if (!huge) {
        sv_die("gpu: the ring is not on huge pages: the kernel's line needs thp_anon=2M:always");
    }
    return first * host_page;
}

uint32_t gpu_ring_create(uint64_t host_page) {
    if (created) {
        sv_die("bug: the GPU ring made twice");
    }
    /* On a host of larger pages 2 MiB is less than the kernel's pageblock,
     * and its compaction moves what is smaller than that: the ring's
     * argument is for 4 KiB hosts until it is made for another. */
    if (host_page != SYS_PAGE_SIZE) {
        sv_die("gpu: the ring needs a host of 4 KiB pages");
    }
    int64_t object = object_create_memory(GPU_RING_SIZE, OBJECT_OWNER_SV, NULL);
    if (object < 0) {
        sv_die("gpu: no room for the ring");
    }
    /* sv's own capability for the run: vzrun maps these pages from the
     * Mac, so the object is never freed, whoever drops its handle. */
    object_hold((uint32_t)object, SYS_RIGHT_READ);
    uint8_t* ring = object_at((uint32_t)object)->host;
    if ((uintptr_t)ring % GPU_PIECE != 0) {
        sv_die("bug: an object of blocks that does not start on one");
    }
    memset(ring, 0, GPU_RING_SIZE); /* the touch that makes the pages present */
    /* proc is mounted for this alone; /proc is in the initramfs. */
    if (linux_mount("proc", "/proc", "proc", 0, NULL) < 0) {
        sv_die("gpu: cannot mount proc at /proc (CONFIG_PROC_FS)");
    }
    int64_t pagemap = linux_openat(
        LINUX_AT_FDCWD, "/proc/self/pagemap", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    int64_t kpageflags = linux_openat(
        LINUX_AT_FDCWD, "/proc/kpageflags", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (pagemap < 0 || kpageflags < 0) {
        sv_die("gpu: no /proc/self/pagemap or /proc/kpageflags (CONFIG_PROC_PAGE_MONITOR)");
    }
    for (uint32_t i = 0; i < GPU_PIECES; i++) {
        address[i] = piece_address(pagemap, kpageflags, ring + (uint64_t)i * GPU_PIECE, host_page);
    }
    if (linux_close(pagemap) < 0 || linux_close(kpageflags) < 0) {
        sv_die("gpu: cannot close /proc/self/pagemap or /proc/kpageflags");
    }
    created = 1;
    print_str(SV_STDERR, "sv: gpu: the ring, 3 huge pages at ");
    print_hex(SV_STDERR, address[0]);
    print_str(SV_STDERR, ", ");
    print_hex(SV_STDERR, address[1]);
    print_str(SV_STDERR, ", ");
    print_hex(SV_STDERR, address[2]);
    print_str(SV_STDERR, "\n");
    return (uint32_t)object;
}

void gpu_ring_announce(void) {
    if (!created) {
        sv_die("bug: the GPU ring announced before it was made");
    }
    struct gpu_setup s;
    memset(&s, 0, sizeof s);
    s.magic = GPU_MAGIC;
    s.pieces = GPU_PIECES;
    for (uint32_t i = 0; i < GPU_PIECES; i++) {
        s.address[i] = address[i];
    }
    if (port_send(PORT_GPU, (const uint8_t*)&s, sizeof s) != 0) {
        sv_die("gpu: the GPU port did not take the setup record");
    }
}

_Static_assert(GPU_PIECES == 3, "the line gpu_ring_create prints names three pieces");

int gpu_ring_made(void) {
    return created;
}
