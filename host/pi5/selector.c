// Pi 5 cold rollback. The firmware has already armed a normal reset into
// the retained image. Only a complete, durable ticket can select its peer.
#define _GNU_SOURCE
#include "lib/sha256.h"

#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

enum { block = 4096, hex = 64 };
static const char empty[block];
static char       ticket[block];

static _Noreturn void fallback(const char* why) {
    fprintf(stderr, "selector: reset to retained image (%s, errno %d)\n", why, errno);
    reboot(RB_AUTOBOOT);
    _Exit(1);
}

static int matches(int fd, const char* expected) {
    char data[block];
    return pread(fd, data, block, 0) == block && !memcmp(data, expected, block);
}

static void record(int fd, const char* data) {
    if (pwrite(fd, data, block, 0) != block || fdatasync(fd) || !matches(fd, data) || close(fd))
        fallback("ticket write");
}

// Neither kernel needs to expose Pi OS to Garden. The witness retains only
// this preallocated file across detach and relinquishes root before waiting.
static int open_ticket(void) {
    if (mount("devtmpfs", "/dev", "devtmpfs", 0, NULL))
        fallback("devices");
    for (int i = 0; i < 200 && access("/dev/mmcblk0p2", F_OK); i++)
        usleep(25000);
    if (mount("/dev/mmcblk0p2", "/sd", "ext4", MS_NODEV | MS_NOEXEC | MS_NOSUID | MS_NOATIME, NULL))
        fallback("SD");
    struct stat s;
    int         dir = open("/sd/garden-shared", O_NOFOLLOW | O_DIRECTORY | O_RDONLY | O_CLOEXEC);
    int         fd = openat(dir, "next", O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (dir < 0 || fstat(dir, &s) || s.st_mode != (S_IFDIR | 0700) || s.st_uid || s.st_gid || fd < 0
        || fstat(fd, &s) || s.st_mode != (S_IFREG | 0600) || s.st_uid || s.st_gid
        || s.st_size != block || s.st_nlink != 1 || s.st_blocks < block / 512 || close(dir))
        fallback("ticket file");
    return fd;
}

static _Noreturn void witness(int fd, char** argv) {
    if (!matches(fd, empty) || umount2("/sd", MNT_DETACH) || umount("/dev"))
        fallback("ticket handoff");
    // Bedrock is PID 1. On exec it drains every SIGCHLD child from a
    // previous session with wait4(-1, 0). This single finite observer
    // must run concurrently, so use a clone with no exit signal.
    long child = syscall(SYS_clone, 0, NULL, NULL, NULL, 0);
    if (child < 0)
        fallback("clone");
    if (!child) {
        if (setgroups(0, NULL) || setgid(65533) || setuid(65532))
            _Exit(1);
        for (int i = 0; i < 400; i++) {
            if (!access("/metrics/presented", F_OK)) {
                record(fd, ticket);
                fprintf(stderr, "selector: confirmed %.64s\n", ticket);
                _Exit(0);
            }
            usleep(50000);
        }
        _Exit(1);
    }
    argv[0] = "/init";
    execv(argv[0], argv);
    fallback("exec init");
}

static int asset(const char* name, struct sha256* hash, int copy) {
    int         fd = open(name, O_RDONLY);
    struct stat s;
    if (fd < 0 || fstat(fd, &s) || !S_ISREG(s.st_mode) || s.st_size <= 0 || s.st_size > 128 << 20)
        fallback(name);
    struct sha256 h;
    sha256_init(&h);
    // Request large sequential reads from the SD card. With 64 KiB
    // requests these two files alone took over three seconds on the Pi.
    static char buf[1 << 20];
    for (off_t left = s.st_size; left > 0;) {
        ssize_t n = read(fd, buf, sizeof buf);
        if (n <= 0 || n > left || (copy >= 0 && write(copy, buf, n) != n))
            fallback(name);
        if (hash)
            sha256_update(&h, buf, n);
        left -= n;
    }
    if (hash) {
        uint8_t digest[32];
        sha256_final(&h, digest);
        sha256_update(hash, digest, sizeof digest);
    }
    return fd;
}

static void handoff(void) {
    const char* bank = getenv("bank");
    if (!bank || (strcmp(bank, "a") && strcmp(bank, "b")))
        fallback("bank");
    if (mount(
            "/dev/mmcblk0p1",
            "/boot",
            "vfat",
            MS_RDONLY | MS_NODEV | MS_NOEXEC | MS_NOSUID,
            "iocharset=iso8859-1")
        || chdir(*bank == 'a' ? "/boot/garden-shared-a" : "/boot/garden-shared-b"))
        fallback("firmware");
    // Recompute standalone.py's shared_identity before appending the
    // independent rdinit archive. Never rewrite the adopted boot files.
    struct sha256 hash;
    sha256_init(&hash);
    sha256_update(&hash, "GRDNPI01", 8);
    int kernel = asset("garden8.img", &hash, -1);
    int out = open("/combined", O_CREAT | O_EXCL | O_WRONLY, 0600);
    if (out < 0 || close(asset("garden.cpio", &hash, out)))
        fallback("initramfs");
    off_t end = lseek(out, 0, SEEK_CUR);
    if (end < 0 || lseek(out, (end + 3) & ~3, SEEK_SET) < 0
        || close(asset("/witness.cpio", NULL, out)) || close(out))
        fallback("append witness");
    int     init = open("/combined", O_RDONLY);
    int     cmd = open("garden.txt", O_RDONLY);
    char    line[1024];
    ssize_t n = read(cmd, line, sizeof line - 80);
    if (n <= 74 || n >= (ssize_t)sizeof line - 80 || line[n - 1] != '\n' || memchr(line, 0, n)
        || close(cmd) || memcmp(line + n - 74, " desktop=", 9)
        || memcmp(line + n - 65, ticket, hex))
        fallback("command");
    sha256_update(&hash, line, n - 74);
    uint8_t digest[32];
    sha256_final(&hash, digest);
    char id[hex + 1];
    for (int i = 0; i < 32; i++)
        snprintf(id + 2 * i, 3, "%02x", digest[i]);
    if (strcmp(ticket, id))
        fallback("changed image");
    // Restore the firmware timeout omitted by kexec. Unpaired images
    // explicitly request continuous servicing in their own command.
    line[n - 1] = 0;
    strcpy(
        line + n - 1,
        strstr(line, " pi5debug=1 ")
            ? " reboot=w watchdog.open_timeout=15 rdinit=/witness"
            : " reboot=w rdinit=/witness");
    if (init < 0 || lseek(kernel, 0, SEEK_SET)
        || syscall(SYS_kexec_file_load, kernel, init, strlen(line) + 1, line, 0))
        fallback("kexec load");
    if (close(kernel) || close(init) || chdir("/") || umount("/boot"))
        fallback("unmount");
    fprintf(stderr, "selector: starting %s with retained image armed\n", bank);
    reboot(RB_KEXEC);
    fallback("kexec");
}

int main(int argc, char** argv) {
    if (getpid() != 1 || argc != 1)
        return 1;
    int         second = !strcmp(argv[0], "/witness");
    const char* id = getenv(second ? "desktop" : "preferred");
    if (!id || strlen(id) != hex || strspn(id, "0123456789abcdef") != hex)
        fallback("identity");
    memcpy(ticket, id, hex);
    int fd = open_ticket();
    if (second)
        witness(fd, argv);
    const char* trial = getenv("qualification");
    int         allowed = matches(fd, trial && !strcmp(trial, "1") ? empty : ticket);
    if (allowed)
        record(fd, empty);
    else
        close(fd);
    if (umount("/sd") || !allowed)
        fallback("retained selection");
    handoff();
}
