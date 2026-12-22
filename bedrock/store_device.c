/* Linux block device and random IDs for bedrock/store.c. */
#include "bedrock/store.h"

#include "bedrock/host.h"
#include "bedrock/linux.h"
#include "bedrock/print.h"
#include "bedrock/bedrock.h"

/* The device, read and written through the kernel's page cache, which is
 * a second cache behind the block pool (bedrock/space.c): a block that left
 * the pool with its last window is read again from there in 70 us, and
 * the kernel reads ahead of a run of blocks while Bedrock hashes. With
 * O_DIRECT (Linux open(2)) a read of 5 GiB took a quarter longer and a
 * program's blob loaded again two thirds longer, for memory that is the
 * kernel's to take back either way
 * (docs/measurements/store-direct-reads.md). */
void* host_store_open(const char* path, uint64_t hwcap, uint64_t* size) {
    static int64_t fd;
    if (!sha256_supported(hwcap)) {
        bedrock_die("store: this CPU has no SHA-256 instructions (HWCAP_SHA2)");
    }
    sha256_selftest();
    fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDWR | LINUX_O_CLOEXEC);
    if (fd < 0) {
        print_str(BEDROCK_STDERR, "bedrock: store: cannot open ");
        print_str(BEDROCK_STDERR, path);
        print_str(BEDROCK_STDERR, "\n");
        bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
    }
    /* Only the image's private initial store is a file. It lives in
     * initramfs, so writes disappear on reboot. All other paths must
     * still name a block device, including the VM's shared files. */
    static const char initial[] = "/initial.store";
    uint32_t          i = 0;
    while (i < sizeof initial && path[i] == initial[i])
        i++;
    if (i == sizeof initial) {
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
    uint64_t offset = page * SYS_PAGE_SIZE, len = pages * SYS_PAGE_SIZE;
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
    uint64_t       offset = page * SYS_PAGE_SIZE, len = pages * SYS_PAGE_SIZE;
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
