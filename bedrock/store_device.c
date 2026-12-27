/* Linux block device and random IDs for bedrock/store.c. */
#include "bedrock/store.h"

#include "bedrock/bedrock.h"
#include "bedrock/boot.h"
#include "bedrock/host.h"
#include "bedrock/linux.h"
#include "bedrock/print.h"
#include "bedrock/sim.h"

/* Only PID 1 opens the Pi OS filesystem, before starting any services.
 * Detach it immediately. The private descriptor keeps ext4 alive until
 * shutdown, with the same fsync boundaries as the block device. */
static int64_t sd_fd = -1;
static uint64_t volume_offset; /* immutable after open, also for the flush thread */

void host_store_close_sd(void) {
    if (sd_fd >= 0) {
        if (linux_fsync(sd_fd) < 0)
            print_str(BEDROCK_STDERR, "bedrock: SD store sync failed\n");
        if (linux_close(sd_fd) < 0)
            print_str(BEDROCK_STDERR, "bedrock: SD store close failed\n");
        sd_fd = -1;
    }
}

static void mount_sd(void) {
    /* SD discovery is asynchronous. Allow up to five seconds for p2. */
    for (uint32_t i = 0; i < 250; i++) {
        int64_t fd = linux_openat(
            LINUX_AT_FDCWD, "/dev/mmcblk0p2", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
        if (fd >= 0) {
            if (linux_close(fd) < 0)
                bedrock_die("store: closing SD probe failed");
            /* <linux/mount.h> MS_NOSUID | MS_NODEV | MS_NOEXEC | MS_NOATIME */
            if (linux_mount("/dev/mmcblk0p2", "/sd", "ext4", 2 | 4 | 8 | 1024, NULL) < 0)
                bedrock_die("store: cannot mount Pi OS ext4");
            return;
        }
        if (fd != -LINUX_ENOENT)
            bedrock_die("store: SD probe failed");
        struct linux_timespec wait = { .nsec = 20000000 };
        int64_t               n = linux_ppoll(NULL, 0, &wait);
        if (n < 0 && n != -LINUX_EINTR)
            bedrock_die("store: waiting for SD failed");
    }
    bedrock_die("store: no SD partition /dev/mmcblk0p2");
}

static void check_private_file(int64_t fd, uint64_t bytes) {
    /* <linux/stat.h> struct statx through stx_blocks (512-byte units).
     * Require the private, preallocated file created by provision.sh. */
    struct {
        uint32_t mask, blksize;
        uint64_t attributes;
        uint32_t nlink, uid, gid;
        uint16_t mode, pad;
        uint64_t ino, size, blocks;
        uint8_t  rest[200];
    } st;
    _Static_assert(sizeof st == 256, "Linux statx");
    const uint32_t fields = 0x61f; /* type, mode, nlink, uid, gid, size, blocks */
    if (linux_call6(
            LINUX_NR_statx,
            fd,
            (int64_t)(uintptr_t)"",
            0x1000 /* AT_EMPTY_PATH, <linux/fcntl.h> */,
            fields,
            (int64_t)(uintptr_t)&st,
            0)
            < 0
        || (st.mask & fields) != fields || st.mode != 0100600 || st.nlink != 1 || st.uid || st.gid
        || st.size != bytes || st.blocks < (bytes + 511) / 512)
        bedrock_die("store: invalid private SD file");
}

/* Provide the same one-profile input as the Mac runner to the identical
 * packaged compiler service. Only root can read it, before job confinement.
 * Never put it in the boot partition, store or command line. */
static void install_compiler_key(int64_t dir) {
    int64_t fd = linux_openat(
        dir,
        "build-cache.key",
        LINUX_O_RDONLY | LINUX_O_CLOEXEC | LINUX_O_NONBLOCK | LINUX_O_NOFOLLOW);
    uint8_t key[32];
    if (fd < 0)
        bedrock_die("store: missing compiler key");
    check_private_file(fd, sizeof key);
    if (linux_read(fd, key, sizeof key) != sizeof key || linux_close(fd) < 0)
        bedrock_die("store: cannot read compiler key");
    fd = linux_call6(
        LINUX_NR_openat,
        LINUX_AT_FDCWD,
        (intptr_t)"/dev/vport0p8",
        LINUX_O_CREAT | 0x80 /* O_EXCL */ | LINUX_O_WRONLY | LINUX_O_CLOEXEC,
        0400,
        0,
        0);
    if (fd < 0 || linux_write(fd, key, sizeof key) != sizeof key || linux_close(fd) < 0)
        bedrock_die("store: cannot provide compiler key");
    for (uint32_t i = 0; i < sizeof key; i++)
        ((volatile uint8_t*)key)[i] = 0;
}

static void* open_sd_store(const char* path, const char* directory, uint64_t* size) {
    mount_sd();
    int64_t dir = LINUX_AT_FDCWD;
    if (directory) {
        dir = linux_openat(
            LINUX_AT_FDCWD,
            directory,
            LINUX_O_RDONLY | LINUX_O_CLOEXEC | LINUX_O_NOFOLLOW | 0x4000 /* arm64 O_DIRECTORY */);
        if (dir < 0)
            bedrock_die("store: missing desktop directory");
        install_compiler_key(dir);
    }
    sd_fd = linux_openat(
        dir,
        directory ? "store" : path,
        LINUX_O_RDWR | LINUX_O_CLOEXEC | LINUX_O_NONBLOCK | LINUX_O_NOFOLLOW);
    if (directory && linux_close(dir) < 0)
        bedrock_die("store: closing desktop directory failed");
    if (linux_call6(LINUX_NR_umount2, (int64_t)(uintptr_t)"/sd", 2 /* MNT_DETACH */, 0, 0, 0, 0)
        < 0)
        bedrock_die("store: cannot detach Pi OS filesystem");
    if (sd_fd < 0)
        bedrock_die("store: cannot open the Pi OS store file");

    *size = 1ULL << 30;
    check_private_file(sd_fd, *size + (boot_desktop_requested() ? BOOT_DESKTOP_BYTES : 0));
    return &sd_fd;
}

/* Only the fixed files are eligible for the SD mount. Never format on open. */
static bool store_path(const char* path, const char* expected, uint32_t size) {
    for (uint32_t i = 0; i < size; i++) {
        if (path[i] != expected[i])
            return false;
    }
    return true;
}

/* The device, read and written through the kernel's page cache, which is
 * a second cache behind the block pool (bedrock/space.c): a block that left
 * the pool with its last window is read again from there in 70 us, and
 * the kernel reads ahead of a run of blocks while Bedrock hashes. With
 * O_DIRECT (Linux open(2)) a read of 5 GiB took a quarter longer and a
 * program's blob loaded again two thirds longer, for memory that is the
 * kernel's to take back either way
 * (docs/measurements/store-direct-reads.md). */
void* host_store_open(const char* path, uint64_t hwcap, uint64_t* size, bool* format_empty) {
    static int64_t fd;
    if (!sha256_supported(hwcap)) {
        bedrock_die("store: this CPU has no SHA-256 instructions (HWCAP_SHA2)");
    }
    sha256_selftest();
    static const char sd[] = "/sd/garden.store";
    static const char installed[] = "/sd/garden-dev/store";
    static const char recovery[] = "/sd/garden-recovery.store";
    static const char upgrade[] = "/sd/garden-dev-b/store";
    static const char shared[] = "/sd/garden-shared/store";
    if (boot_desktop_requested()) {
        *format_empty = false;
        void* dev;
        if (store_path(path, shared, sizeof shared)) {
            dev = open_sd_store(path, "/sd/garden-shared", size);
        } else {
            if (!store_path(path, "/dev/vda", sizeof "/dev/vda"))
                bedrock_die("store: unexpected shared desktop path");
            fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDWR | LINUX_O_CLOEXEC);
            if (fd < 0 || linux_ioctl(fd, LINUX_BLKGETSIZE64, size) < 0
                || *size != (1ULL << 30) + BOOT_DESKTOP_BYTES)
                bedrock_die("store: expected a shared Pi profile");
            *size -= BOOT_DESKTOP_BYTES;
            dev = &fd;
        }
        boot_desktop_open(dev);
        volume_offset = BOOT_DESKTOP_BYTES;
        return dev;
    }
    const char*       desktop = NULL;
    if (store_path(path, installed, sizeof installed))
        desktop = "/sd/garden-dev";
    else if (store_path(path, upgrade, sizeof upgrade))
        desktop = "/sd/garden-dev-b";
    *format_empty = !desktop && !store_path(path, sd, sizeof sd)
                 && !store_path(path, recovery, sizeof recovery);
    if (!*format_empty)
        return open_sd_store(path, desktop, size);
    fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (fd < 0) {
        print_str(BEDROCK_STDERR, "bedrock: store: cannot open ");
        print_str(BEDROCK_STDERR, path);
        print_str(BEDROCK_STDERR, "\n");
        bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
    }
    /* The image's private initial store lives in
     * initramfs, so writes disappear on reboot. All other paths must
     * still name a block device, including the VM's shared files. */
    static const char initial[] = "/initial.store";
    if (store_path(path, initial, sizeof initial)) {
        int64_t length = linux_lseek(fd, 0, LINUX_SEEK_END);
        if (length != 256 * 1024 * 1024)
            bedrock_die("store: expected a 256 MiB initial store");
        *size = (uint64_t)length;
    } else if (linux_ioctl(fd, LINUX_BLKGETSIZE64, size) < 0) {
        bedrock_die("store: BLKGETSIZE64 failed: not a block device?");
    }
    return &fd;
}

/* ---- The device: the core's functions (lib/ostore.h) ----------------- */

/* Both loops are bounded by a count a working device never approaches: a
 * block device moves whole sectors per call. Beyond it, or on any error,
 * Bedrock stops: a store it cannot read or write is not one it can keep. The
 * flush's thread writes with no lock, so nothing here touches state. */
void ostore_host_read(void* dev, uint64_t page, void* buf, uint64_t pages) {
    int64_t  fd = *(int64_t*)dev;
    uint64_t offset = volume_offset + page * SYS_PAGE_SIZE, len = pages * SYS_PAGE_SIZE;
    uint8_t* p = buf;
    for (uint32_t i = 0; i < 1024 && len > 0; i++) {
        int64_t n = linux_pread64(fd, p, len, offset);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n <= 0) {
            bedrock_die("store: read failed");
        }
        p += n;
        offset += (uint64_t)n;
        len -= (uint64_t)n;
    }
    if (len != 0) {
        bedrock_die("store: read did not finish");
    }
}

void ostore_host_write(void* dev, uint64_t page, const void* buf, uint64_t pages) {
    int64_t        fd = *(int64_t*)dev;
    uint64_t       offset = volume_offset + page * SYS_PAGE_SIZE, len = pages * SYS_PAGE_SIZE;
    const uint8_t* p = buf;
    for (uint32_t i = 0; i < 1024 && len > 0; i++) {
        int64_t n = linux_pwrite64(fd, p, len, offset);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n <= 0) {
            bedrock_die("store: write failed");
        }
        p += n;
        offset += (uint64_t)n;
        len -= (uint64_t)n;
    }
    if (len != 0) {
        bedrock_die("store: write did not finish");
    }
}

void ostore_host_sync(void* dev) {
    int64_t fd = *(int64_t*)dev;
    for (uint32_t i = 0; i < 1024; i++) { /* a tick may land in it */
        int64_t r = linux_fsync(fd);
        if (r != -LINUX_EINTR) {
            if (r < 0) {
                bedrock_die("store: fsync failed");
            }
            return;
        }
    }
    bedrock_die("store: fsync did not finish");
}

void store_random_id(uint64_t id[2]) {
    if (bedrock_sim) {
        sim_random(id, 2 * sizeof id[0]);
        return;
    }
    uint8_t* p = (uint8_t*)id;
    uint64_t got = 0;
    for (uint32_t i = 0; i < 16 && got < 16; i++) { /* Bound: 16 turns, a byte each at least */
        int64_t n = linux_getrandom(p + got, 16 - got);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n <= 0) {
            bedrock_die("getrandom failed");
        }
        got += (uint64_t)n;
    }
    if (got != 16 || (id[0] == 0 && id[1] == 0)) {
        bedrock_die("getrandom did not give 16 bytes");
    }
}
