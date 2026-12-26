/* bedrock/gpu.c: the GPU ring's memory (docs/m7.md 3; cell/gpu.h).
 *
 * The ring is an ordinary Memory object: object_create_memory gives an
 * object of a block or more a mapping of its own that begins on a block,
 * and a block of it is a 2 MiB page of the host's when Bedrock's memory is on
 * shmem huge pages (MADV_COLLAPSE). vzrun maps each piece by its
 * guest-physical address, so two things have to hold that Bedrock cannot take
 * on trust: that a piece is one huge page, contiguous, and that it stays
 * where it is. The first Bedrock reads in /proc/self/pagemap and
 * /proc/kpageflags (Documentation/admin-guide/mm/pagemap.rst: in the
 * first, 8 bytes a page of ours, bit 63 present, bits 0 to 54 the frame
 * number; in the second, 8 bytes a frame, bit 15 the head of a compound
 * page, bit 16 a tail of one, bit 22 a transparent huge page; both for a
 * reader with CAP_SYS_ADMIN, which init has). Aligned and contiguous is
 * not enough: 512 small pages can be both, and those the kernel moves.
 * The second is the kernel's rule: its
 * compaction skips a folio of pageblock order (mm/compaction.c,
 * skip_isolation_on_order), and the Linux kernel in the Garden image has no swap, NUMA
 * balancing, KSM, CMA or memory hotplug, the other things that move or
 * split one. mlock would not help: compaction moves locked small pages
 * (docs/measurements/m7-a1-gpu-ring.md).
 *
 * vzrun's mapping outlives every cell: it is of the object's memory, and
 * an object's mapping goes back to the host when its last capability is
 * destroyed (bedrock/cap.h), so Bedrock keeps one of its own to the ring for the
 * run: the pages are the ring's whoever drops its handle. A restart of
 * Bedrock gives every page back, and its next life may have another object's
 * on the same memory, so before it Bedrock asks vzrun
 * on the ring port to let go of the ring, and executes itself only once
 * vzrun has said that it did (bedrock/main.c, restart).
 *
 * The ring port is Bedrock's own, as the time port is (bedrock/time.c): no cell
 * holds it, and what comes on it is vzrun's. The GPU port's bytes are
 * the cell's to write too, and vzrun parses none of them: a setup record
 * a cell could write would have vzrun map memory of the cell's choosing
 * and write into it. The port is read only here, by the thread that
 * restarts, and is in no wait of the main thread's.
 *
 * A host that cannot map guest memory by address has the ring another
 * way: where the kernel offers /dev/kwshm (unkernel, in a browser), Bedrock
 * exports the ring's pages to it and names the export on the ring port
 * in place of the three addresses (ring_export; docs/m7.md 3). */
#include "bedrock/gpu.h"

#include <stdbool.h>
#include <stddef.h>

#include "cell/gpu.h"
#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/port.h"
#include "bedrock/print.h"
#include "bedrock/bedrock.h"
#include "bedrock/vm.h"

_Static_assert(GPU_PIECE == SYS_BLOCK_SIZE, "a piece of the ring is a block of the pool");

#define PAGEMAP_PRESENT  (UINT64_C(1) << 63)
#define PAGEMAP_PFN_MASK ((UINT64_C(1) << 55) - 1)
#define KPF_HEAD         (UINT64_C(1) << 15) /* <linux/kernel-page-flags.h> KPF_COMPOUND_HEAD */
#define KPF_TAIL         (UINT64_C(1) << 16) /* KPF_COMPOUND_TAIL */
#define KPF_THP          (UINT64_C(1) << 22)

#define RING_PORT         5           /* /dev/vport<n>p5, "garden-gpu-ring" in vzrun */
#define RING_PORT_WAIT_NS 1000000000u /* for the port's node and the setup's write, as the time */
                                      /* port's: both take under a millisecond once there      */
/* For vzrun's GPU_RING_RELEASED: its ring thread ends at its next look
 * and drops the streams' servers, about a millisecond with the
 * compositor's stream open (docs/m7.md 4), but a frame may be inside
 * Dawn for a new shader's first compile, a tenth of a second for A1's
 * (docs/measurements/m7-a1-dawn.md) and more for a larger one. Then the
 * power-off. */
#define RELEASE_WAIT_NS 2000000000u

static uint64_t               address[GPU_PIECES]; /* guest-physical, of each piece */
static int                    created;
static const struct gpu_ring* ring_start; /* the queues' indices, for gpu_ring_idle */
static int64_t                ring_port = -1;
static uint32_t               export_id; /* the ring's export, on a host with /dev/kwshm; else 0 */

/* unkernel's UAPI linux/kwshm.h: /dev/kwshm hands the pages of a range of
 * a shmem file to the JavaScript host, which reads and writes them in
 * place. The kernel pins them for as long as the export lives, which is
 * until the device's descriptor closes: with the run. */
struct kwshm_export {
    int32_t  fd;
    uint32_t flags;
    uint64_t offset;
    uint64_t length;
    uint64_t size;  /* out */
    uint32_t id;    /* out */
    uint32_t pages; /* out */
};
_Static_assert(sizeof(struct kwshm_export) == 40, "unkernel's kwshm_export");
#define KWSHM_IOC_EXPORT 0xC028BB00u /* _IOWR(0xBB, 0, struct kwshm_export) */

/* Sleeps a millisecond, or less when fd, unless it is -1, is readable. */
static void pause_ms(int64_t fd) {
    struct linux_pollfd   p = { .fd = (int32_t)fd, .events = LINUX_POLLIN, .revents = 0 };
    struct linux_timespec ms = { .sec = 0, .nsec = 1000000 };
    int64_t               r = linux_ppoll(fd >= 0 ? &p : NULL, fd >= 0 ? 1 : 0, &ms);
    if (r < 0 && r != -LINUX_EINTR) {
        bedrock_die("gpu: ppoll failed");
    }
}

/* The ring port, whose node is made when vzrun announces the port, after
 * the console driver's probe, as the time port's is. */
static void ring_port_open(void) {
    char     path[PORT_NODE_SIZE];
    uint64_t deadline = bedrock_host_ns() + RING_PORT_WAIT_NS;
    while (
        (ring_port = port_node_open(RING_PORT, LINUX_O_RDWR, path)) < 0) { /* Bound: the deadline */
        if (bedrock_host_ns() >= deadline) {
            bedrock_die("gpu: no ring port: vzrun attaches it with gpu=1");
        }
        pause_ms(-1);
    }
    print_str(BEDROCK_STDERR, "bedrock: port: ");
    print_str(BEDROCK_STDERR, path + 5);
    print_str(BEDROCK_STDERR, ": the ring port\n");
}

/* A record on the ring port by deadline: whether the port took it whole.
 * The console driver refuses a write with EAGAIN until vzrun has
 * connected its end. */
static bool control_write(const struct gpu_control* c, uint64_t deadline) {
    const uint8_t* b = (const uint8_t*)c;
    uint64_t       done = 0;
    while (done < sizeof *c) { /* Bound: the deadline */
        int64_t w = linux_write(ring_port, b + done, sizeof *c - done);
        if (w > 0) {
            done += (uint64_t)w;
            continue;
        }
        if (w != -LINUX_EAGAIN || bedrock_host_ns() >= deadline) {
            return false;
        }
        pause_ms(-1);
    }
    return true;
}

/* The frame number behind a page of ours. */
static uint64_t frame_of(int64_t pagemap, const uint8_t* va, uint64_t host_page) {
    uint64_t entry = 0;
    int64_t  r = linux_pread64(pagemap, &entry, sizeof entry, ((uintptr_t)va / host_page) * 8);
    if (r != (int64_t)sizeof entry) {
        bedrock_die("gpu: cannot read /proc/self/pagemap");
    }
    if ((entry & PAGEMAP_PRESENT) == 0 || (entry & PAGEMAP_PFN_MASK) == 0) {
        bedrock_die("gpu: the host does not say where a page of the ring is");
    }
    return entry & PAGEMAP_PFN_MASK;
}

/* The kernel's flags of a frame. */
static uint64_t flags_of(int64_t kpageflags, uint64_t frame) {
    uint64_t flags = 0;
    if (linux_pread64(kpageflags, &flags, sizeof flags, frame * 8) != (int64_t)sizeof flags) {
        bedrock_die("gpu: cannot read /proc/kpageflags");
    }
    return flags;
}

/* Piece's address when it is one huge page: aligned, every page of it
 * following the one before, the first the head of a transparent huge page
 * and every other a tail, so that no second head is among them. Else Bedrock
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
        bedrock_die("gpu: the ring is not backed by contiguous huge pages");
    }
    return first * host_page;
}

/* How a host reaches the ring's memory is the host's. One that has
 * /dev/kwshm (unkernel, in a browser)
 * takes the pages by an export of the cell pages file's range that is the
 * ring, in which a byte's offset is its address here (bedrock/task_mem.c):
 * small and scattered, so no three addresses would say where it is.
 * Whether the host is one: 1 with the ring exported, 0 for a host without
 * the device, which maps the ring by its pieces' addresses. */
static int ring_export(const uint8_t* ring) {
    int64_t dev = linux_openat(LINUX_AT_FDCWD, "/dev/kwshm", LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (dev == -LINUX_ENOENT) {
        return 0;
    }
    if (dev < 0) {
        bedrock_die("gpu: /dev/kwshm is there and cannot be opened");
    }
    struct kwshm_export e = {
        .fd = (int32_t)task_memory_fd(), .offset = (uintptr_t)ring, .length = GPU_RING_SIZE
    };
    if (linux_ioctl(dev, KWSHM_IOC_EXPORT, &e) < 0 || e.size != GPU_RING_SIZE || e.id == 0) {
        bedrock_die("gpu: the kernel did not export the ring's pages");
    }
    export_id = e.id; /* dev stays open: its close would release the export */
    print_str(BEDROCK_STDERR, "bedrock: gpu: the ring, export ");
    print_u64(BEDROCK_STDERR, e.id);
    print_str(BEDROCK_STDERR, " of ");
    print_u64(BEDROCK_STDERR, e.pages);
    print_str(BEDROCK_STDERR, " pages\n");
    return 1;
}

/* A panel boot has no hypervisor. The port is a local socket carrying
 * knocks only. Its peer and a dma-buf for exactly the ring survive exec.
 * The service never gets the file containing the rest of the cells. */
static int32_t service_socket = -1;
static int64_t service_ring = -1;
bool           gpu_local;
bool           gpu_kms;

int64_t gpu_local_port(void) {
    int32_t pair[2];
    /* Linux asm-generic/unistd.h, socketpair(AF_UNIX, SOCK_STREAM). */
    if (linux_call6(199, 1, 1 | LINUX_O_CLOEXEC, 0, (intptr_t)pair, 0, 0) < 0
        || linux_call6(25, pair[0], 4 /* F_SETFL */, LINUX_O_NONBLOCK, 0, 0, 0) < 0)
        bedrock_die("gpu: cannot open the local port");
    service_socket = pair[1];
    return pair[0];
}

/* Linux UAPI linux/udmabuf.h, linux/fcntl.h. The export pins pages of
 * the sealed range until the service exits. Only the two CPUs share it,
 * never a DMA device. mmap_udmabuf maps normal, cacheable RAM. */
static int64_t local_export(const uint8_t* ring) {
    struct {
        uint32_t memfd, flags;
        uint64_t offset, size;
    } range = { (uint32_t)task_memory_fd(), 1 /* CLOEXEC */, (uintptr_t)ring, GPU_RING_SIZE };
    _Static_assert(sizeof range == 24, "udmabuf_create");
    int64_t dev = linux_openat(LINUX_AT_FDCWD, "/dev/udmabuf", LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (dev < 0
        || linux_call6(
               25,
               range.memfd,
               1033 /* F_ADD_SEALS */,
               3 /* F_SEAL_SHRINK | F_SEAL_SEAL */,
               0,
               0,
               0)
               < 0)
        bedrock_die("gpu: cannot prepare the dma-buf export");
    int64_t fd = linux_ioctl(dev, 0x40187542 /* UDMABUF_CREATE */, &range);
    if (linux_close(dev) < 0 || fd < 0)
        bedrock_die("gpu: cannot export the ring");
    return fd;
}

/* Linux UAPI drm/drm.h, DRM_IOCTL_VERSION. Device numbers depend on
 * probe order. Only the RP1 DSI helper may receive a primary node. */
static int64_t panel_card(void) {
    char              path[] = "/dev/dri/card0";
    static const char driver[] = "drm-rp1-dsi";
    for (uint32_t i = 0; i < 4; i++) {
        path[sizeof path - 2] = (char)('0' + i);
        int64_t fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDWR | LINUX_O_CLOEXEC);
        if (fd == -LINUX_ENOENT)
            continue;
        if (fd < 0)
            bedrock_die("gpu: cannot open DRM card");
        char name[sizeof driver] = { 0 };
        struct {
            int32_t  major, minor, patch, pad;
            uint64_t name_len, name, date_len, date, desc_len, desc;
        } v = { .name_len = sizeof name, .name = (uintptr_t)name };
        _Static_assert(sizeof v == 64, "drm_version");
        if (linux_ioctl(fd, 0xc0406400, &v) < 0)
            bedrock_die("gpu: DRM_IOCTL_VERSION failed");
        if (v.name_len == sizeof driver - 1 && !memcmp(name, driver, sizeof driver - 1))
            return fd;
        if (linux_close(fd) < 0)
            bedrock_die("gpu: cannot close DRM card");
    }
    bedrock_die("gpu: no RP1 DSI card");
}

static void exec_gpu(void* arg) {
    int64_t           card = (intptr_t)arg;
    const char* const argv[] = { gpu_kms ? "/gpu/panel" : "/gpu/service", NULL };
    const char* const env[] = {
        "LD_LIBRARY_PATH=/lib",
        "LIBGL_DRIVERS_PATH=/lib/dri",
        "EGL_PLATFORM=surfaceless",
        "__EGL_VENDOR_LIBRARY_FILENAMES=/gpu/mesa.json",
        "MESA_SHADER_CACHE_DISABLE=true",
        "HOME=/tmp",
        NULL
    };
    /* Linux asm-generic/unistd.h. No supplementary groups from PID 1.
     * Use the console for diagnostics, no access to its input. */
    if (service_socket > 4 && service_ring > 4 && linux_close(0) == 0
        && linux_dup3(service_socket, 3, 0) == 3 && linux_dup3(service_ring, 4, 0) == 4
        && (!gpu_kms || (card > 5 && linux_dup3(card, 5, 0) == 5))
        && linux_call6(436 /* close_range */, gpu_kms ? 6 : 5, UINT32_MAX, 0, 0, 0, 0) == 0
        && linux_call6(144 /* setgid */, 65534, 0, 0, 0, 0, 0) == 0
        && linux_call6(146 /* setuid */, 65534, 0, 0, 0, 0, 0) == 0)
        (void)linux_execve(argv[0], argv, env);
    print_str(BEDROCK_STDERR, "gpu: cannot execute local service\n");
    linux_exit_thread(1);
}

static void local_start(void) {
    static _Alignas(16) uint8_t stack[8192];
    /* Only the render node changes owner. The presenter receives an
     * open descriptor for the DSI device. */
    if (linux_call6(
            54 /* fchownat */, LINUX_AT_FDCWD, (intptr_t)"/dev/dri/renderD128", 65534, 65534, 0, 0)
        < 0)
        bedrock_die("gpu: cannot prepare V3D render node");
    int64_t card = gpu_kms ? panel_card() : -1;
    if (linux_clone_thread(
            LINUX_CLONE_VM | 0x4000 /* VFORK */ | 17 /* SIGCHLD */,
            stack + sizeof stack,
            0,
            exec_gpu,
            (void*)(intptr_t)card)
            < 0
        || (gpu_kms && linux_close(card) < 0) || linux_close(service_socket) < 0
        || linux_close(service_ring) < 0)
        bedrock_die("gpu: cannot start local service");
}

uint32_t gpu_ring_create(uint64_t host_page) {
    if (created) {
        bedrock_die("bug: the GPU ring made twice");
    }
    /* On a host of larger pages 2 MiB is less than the kernel's pageblock,
     * and its compaction moves what is smaller than that: the ring's
     * argument is for 4 KiB hosts until it is made for another. */
    if (host_page != SYS_PAGE_SIZE) {
        bedrock_die("gpu: the ring needs a host of 4 KiB pages");
    }
    if (!gpu_local)
        ring_port_open();
    int64_t object = object_create_memory(GPU_RING_SIZE, OBJECT_OWNER_BEDROCK, NULL);
    if (object < 0) {
        bedrock_die("gpu: no room for the ring");
    }
    /* Bedrock's own capability for the run: vzrun maps these pages from the
     * Mac, so the object is never freed, whoever drops its handle. */
    object_hold((uint32_t)object, SYS_RIGHT_READ | SYS_RIGHT_WRITE); /* host writes the ring */
    uint8_t* ring = object_at((uint32_t)object)->host;
    if ((uintptr_t)ring % GPU_PIECE != 0) {
        bedrock_die("bug: an object of blocks that does not start on one");
    }
    memset(ring, 0, GPU_RING_SIZE); /* the touch that makes the pages present */
    ring_start = (const struct gpu_ring*)ring;
    if (gpu_local) {
        service_ring = local_export(ring);
        created = 1;
        return (uint32_t)object;
    }
    if (ring_export(ring)) {
        created = 1;
        return (uint32_t)object;
    }
    /* Linux madvise(2), MADV_COLLAPSE. The GPU wire needs contiguous
     * guest frames. Ask for huge pages only on these three shmem blocks:
     * the advice asks no policy, and the kernel's is never
     * (linux/garden.config; mm/shmem.c, shmem_huge_global_enabled). */
    if (linux_madvise(ring, GPU_RING_SIZE, 25 /* MADV_COLLAPSE */) < 0) {
        bedrock_die("gpu: could not obtain huge pages for the ring");
    }
    /* /proc is mounted since Bedrock started (bedrock/main.c, mount_proc). */
    int64_t pagemap = linux_openat(
        LINUX_AT_FDCWD, "/proc/self/pagemap", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    int64_t kpageflags = linux_openat(
        LINUX_AT_FDCWD, "/proc/kpageflags", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (pagemap < 0 || kpageflags < 0) {
        bedrock_die("gpu: no /proc/self/pagemap or /proc/kpageflags (CONFIG_PROC_PAGE_MONITOR)");
    }
    for (uint32_t i = 0; i < GPU_PIECES; i++) {
        address[i] = piece_address(pagemap, kpageflags, ring + (uint64_t)i * GPU_PIECE, host_page);
    }
    if (linux_close(pagemap) < 0 || linux_close(kpageflags) < 0) {
        bedrock_die("gpu: cannot close /proc/self/pagemap or /proc/kpageflags");
    }
    created = 1;
    print_str(BEDROCK_STDERR, "bedrock: gpu: the ring, 3 huge pages at ");
    print_hex(BEDROCK_STDERR, address[0]);
    print_str(BEDROCK_STDERR, ", ");
    print_hex(BEDROCK_STDERR, address[1]);
    print_str(BEDROCK_STDERR, ", ");
    print_hex(BEDROCK_STDERR, address[2]);
    print_str(BEDROCK_STDERR, "\n");
    return (uint32_t)object;
}

void gpu_ring_announce(void) {
    if (!created) {
        bedrock_die("bug: the GPU ring announced before it was made");
    }
    if (gpu_local) {
        local_start();
        return;
    }
    struct gpu_control c;
    memset(&c, 0, sizeof c);
    c.magic = GPU_MAGIC;
    c.kind = export_id != 0 ? GPU_RING_EXPORT : GPU_RING_SETUP;
    c.address[0] = export_id;
    for (uint32_t i = 0; export_id == 0 && i < GPU_PIECES; i++) {
        c.address[i] = address[i];
    }
    if (!control_write(&c, bedrock_host_ns() + RING_PORT_WAIT_NS)) {
        bedrock_die("gpu: the ring port did not take the setup record");
    }
}

_Static_assert(GPU_PIECES == 3, "the line gpu_ring_create prints names three pieces");

static bool drained(const struct gpu_queue* q) {
    return __atomic_load_n(&q->tail, __ATOMIC_SEQ_CST)
        == __atomic_load_n(&q->head, __ATOMIC_SEQ_CST);
}

/* In this order. A frame leaves to_host after idle was cleared, and idle is
 * set after its answers are in to_cell. */
bool gpu_ring_idle(void) {
    return ring_start != NULL && drained(&ring_start->to_host)
        && __atomic_load_n(&ring_start->hello.idle, __ATOMIC_SEQ_CST) == 1
        && drained(&ring_start->to_cell);
}

int gpu_ring_made(void) {
    return created;
}

bool gpu_ring_release(void) {
    if (gpu_local)
        return false; /* local service lasts until reboot, no in-place restart */
    if (!created || ring_port < 0) {
        bedrock_die("bug: the GPU ring released before it was made");
    }
    struct gpu_control c;
    memset(&c, 0, sizeof c);
    c.magic = GPU_MAGIC;
    c.kind = GPU_RING_RELEASE;
    uint64_t start = bedrock_host_ns();
    uint64_t deadline = start + RELEASE_WAIT_NS;
    if (!control_write(&c, deadline)) {
        print_str(BEDROCK_STDERR, "bedrock: gpu: the ring port did not take the release\n");
        return false;
    }
    struct gpu_control answer;
    uint8_t*           b = (uint8_t*)&answer;
    uint64_t           got = 0;
    while (got < sizeof answer) { /* Bound: the deadline */
        int64_t n = linux_read(ring_port, b + got, sizeof answer - got);
        if (n > 0) {
            got += (uint64_t)n;
            continue;
        }
        if (n < 0 && n != -LINUX_EAGAIN) {
            print_str(BEDROCK_STDERR, "bedrock: gpu: the ring port could not be read\n");
            return false;
        }
        if (bedrock_host_ns() >= deadline) {
            print_str(
                BEDROCK_STDERR, "bedrock: gpu: vzrun did not let go of the ring within 2 s\n");
            return false;
        }
        /* 0 bytes: vzrun's end is not connected, and the driver calls the
         * port readable until it is, so the wait is a millisecond's. */
        pause_ms(n == 0 ? -1 : ring_port);
    }
    if (answer.magic != GPU_MAGIC || answer.kind != GPU_RING_RELEASED) {
        print_str(
            BEDROCK_STDERR, "bedrock: gpu: the ring port's answer is not GPU_RING_RELEASED\n");
        return false;
    }
    print_str(BEDROCK_STDERR, "bedrock: gpu: vzrun let go of the ring in ");
    print_u64(BEDROCK_STDERR, (bedrock_host_ns() - start) / 1000);
    print_str(BEDROCK_STDERR, " us\n");
    return true;
}
