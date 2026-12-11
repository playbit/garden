// Linux end of Source's private build channel. fd 0 reads requests, fd 1
// returns replies. Each compiler child gets only its diagnostic file.
#define _GNU_SOURCE
#include "cell/build.h"
#include "cell/build_cache.h"
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

void worker_confine(void);

static void fail(const char* op) {
    perror(op);
    exit(1);
}

static int read_all(int fd, void* buf, size_t size) {
    unsigned char* at = buf;
    while (size) {
        ssize_t n = read(fd, at, size);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return 0;
        at += n;
        size -= n;
    }
    return 1;
}

static void write_all(int fd, const void* buf, size_t size) {
    const char* at = buf;
    while (size) {
        ssize_t n = write(fd, at, size);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            fail("write");
        at += n;
        size -= n;
    }
}

static void grant(void) {
    struct build_grant g = { .magic = BUILD_KEY_MAGIC };
    int                fd = open("/cc-sdk", O_RDONLY | O_CLOEXEC);
    if (fd < 0 || !read_all(fd, g.sdk, sizeof g.sdk) || close(fd))
        fail("SDK identity");
    // virtio-console numbers vary with probe order. Only the trusted
    // boot has a cache-key device. Close it before accepting any jobs.
    fd = -1;
    for (unsigned turn = 0; fd < 0 && turn < 100; turn++) {
        for (unsigned i = 0; i < 10 && fd < 0; i++) {
            char path[] = "/dev/vport0p8";
            path[10] = '0' + i;
            fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
        }
        if (fd < 0)
            usleep(10000);
    }
    if (fd < 0) fail("cache key device");
    // virtio_console can return zero before the host attaches. Keep the
    // same open descriptor and offset until all 32 bytes arrive.
    size_t have = 0;
    for (unsigned turn = 0; turn < 200 && have < sizeof g.secret; turn++) {
        ssize_t n = read(fd, g.secret + have, sizeof g.secret - have);
        if (n > 0) have += (size_t)n;
        else if (n == 0 || errno == EAGAIN || errno == EINTR) usleep(10000);
        else fail("read cache key");
    }
    if (have != sizeof g.secret || close(fd)) fail("incomplete profile cache key");
    write_all(1, &g, sizeof g);
    explicit_bzero(g.secret, sizeof g.secret);
    uint8_t ack;
    if (!read_all(0, &ack, 1) || ack != 1)
        fail("init acknowledgement");
    struct build_header h = { BUILD_MAGIC, BUILD_INFO, 0, sizeof g.sdk };
    write_all(1, &h, sizeof h);
    write_all(1, g.sdk, sizeof g.sdk);
}

static void limit(int kind, rlim_t value) {
    struct rlimit l = { value, value };
    if (setrlimit(kind, &l) < 0)
        fail("phase setrlimit");
}

static unsigned phase(char* argv[], unsigned seconds) {
    pid_t pid = fork();
    if (pid < 0)
        fail("fork");
    if (pid == 0) {
        int diag = open("job/diagnostic", O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (diag < 0 || dup2(diag, 2) < 0 || dup2(diag, 1) < 0 || close(diag) < 0 || close(0) < 0)
            _exit(125);
        limit(RLIMIT_CORE, 0);
        limit(RLIMIT_FSIZE, 64u << 20);
        limit(RLIMIT_AS, 1u << 30);
        limit(RLIMIT_CPU, seconds);
        alarm(seconds);
        worker_confine();
        char* env[] = { NULL };
        execve("/garden-llvm", argv, env);
        fail("phase exec");
    }
    int status;
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR)
            fail("waitpid");
    fprintf(stderr, "cc-service: %s pid=%d status=%d\n", argv[1], pid, status);
    return WIFEXITED(status) ? (unsigned)WEXITSTATUS(status) : 0x80000000u | WTERMSIG(status);
}

static void reply_error(uint32_t id, struct build_error error, const char* reason) {
    char   diag[BUILD_DIAG_MAX + 1];
    size_t size;
    if (reason) {
        size = strlen(reason);
        memcpy(diag, reason, size);
    } else {
        FILE* f = fopen("job/diagnostic", "rb");
        if (!f)
            fail("diagnostic");
        size = fread(diag, 1, sizeof diag, f);
        if (ferror(f) || fclose(f))
            fail("read diagnostic");
        if (size > BUILD_DIAG_MAX) {
            size = BUILD_DIAG_MAX;
            error.truncated = 1;
        }
    }
    struct build_header h = { BUILD_MAGIC, BUILD_ERROR, id, sizeof error + (uint32_t)size };
    write_all(1, &h, sizeof h);
    write_all(1, &error, sizeof error);
    write_all(1, diag, size);
}

static unsigned remaining(time_t deadline) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now))
        fail("clock");
    return deadline > now.tv_sec ? (unsigned)(deadline - now.tv_sec) : 0;
}

static void build(struct build_header h, char* link[]) {
    struct timespec start;
    if (clock_gettime(CLOCK_MONOTONIC, &start))
        fail("clock");
    time_t deadline = start.tv_sec + BUILD_SECONDS;
    int    fd = open("job/app.c", O_WRONLY | O_CREAT | O_EXCL, 0600);
    if (fd < 0)
        fail("create input");
    char buf[65536];
    for (uint32_t left = h.size; left;) {
        size_t n = left < sizeof buf ? left : sizeof buf;
        if (!read_all(0, buf, n))
            fail("truncated input");
        write_all(fd, buf, n);
        left -= n;
    }
    if (close(fd))
        fail("close input");
    char*    cc[] = { "garden-llvm", "cc", "-c", "job/app.c", "-o", "job/app.o", NULL };
    unsigned seconds = remaining(deadline);
    unsigned stage = BUILD_COMPILE, status = seconds ? phase(cc, seconds) : 0;
    if (!status && seconds) {
        stage = BUILD_LINK;
        seconds = remaining(deadline);
        if (seconds)
            status = phase(link, seconds);
    }
    if (!seconds || status == (0x80000000u | SIGALRM)) {
        reply_error(
            h.id,
            (struct build_error){ BUILD_SERVICE, BUILD_TIMEOUT, 0 },
            "compiler deadline expired");
        return;
    }
    if (status) {
        reply_error(h.id, (struct build_error){ stage, status, 0 }, NULL);
        return;
    }
    struct stat st;
    fd = open("job/app.bin", O_RDONLY);
    if (fd < 0 || fstat(fd, &st) < 0)
        fail("linked binary");
    if (st.st_size <= 0 || st.st_size > BUILD_BINARY_MAX) {
        if (close(fd))
            fail("close binary");
        reply_error(
            h.id,
            (struct build_error){ BUILD_SERVICE, BUILD_OUTPUT, 0 },
            "binary exceeds build limit");
        return;
    }
    uint32_t size = (uint32_t)st.st_size;
    uint8_t* bin = malloc(size);
    uint8_t  digest[32];
    if (!bin || !read_all(fd, bin, size) || close(fd) < 0)
        fail("read binary");
    sha256(bin, size, digest);
    h.kind = BUILD_BINARY;
    h.size = sizeof digest + size;
    write_all(1, &h, sizeof h);
    write_all(1, digest, sizeof digest);
    write_all(1, bin, size);
    free(bin);
}

int main(void) {
    grant();
    // The SDK is immutable, with a single writable, size-limited scratch mount.
    if (mount("/cc", "/cc", NULL, MS_BIND, NULL)
        || mount(NULL, "/cc", NULL, MS_BIND | MS_REMOUNT | MS_RDONLY, NULL) || chroot("/cc")
        || chdir("/"))
        fail("compiler root");
    char*  link[128] = { "garden-llvm", "link" };
    size_t n = 2;
    FILE*  f = fopen("objects", "r");
    if (!f)
        fail("objects");
    char path[256];
    while (fgets(path, sizeof path, f)) {
        size_t len = strcspn(path, "\n");
        if (!len || path[len] != '\n' || n >= 124)
            fail("SDK object list");
        path[len] = 0;
        if (!(link[n++] = strdup(path)))
            fail("SDK object");
    }
    if (ferror(f) || fclose(f))
        fail("read object list");
    link[n++] = "job/app.o";
    link[n++] = "-o";
    link[n++] = "job/app.bin";
    for (uint32_t id = 1; id; id++) {
        struct build_header h;
        if (!read_all(0, &h, sizeof h))
            return 0;
        if (h.magic != BUILD_MAGIC || h.kind != BUILD_C || h.id != id || !h.size
            || h.size > BUILD_C_MAX)
            fail("invalid build frame");
        fprintf(stderr, "cc-service: build %u input=%u\n", id, h.size);
        if (mount("tmpfs", "job", "tmpfs", MS_NOEXEC | MS_NODEV | MS_NOSUID, "size=160m,mode=0700"))
            fail("job scratch");
        build(h, link);
        if (umount("job"))
            fail("release job scratch");
    }
    return 0;
}
