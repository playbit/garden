// Linux end of Source's private build channel. fd 0 reads requests, fd 1
// returns replies. Each compiler child gets only its diagnostic file.
#define _GNU_SOURCE
#include "cell/build.h"
#include "cell/build_cache.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

void worker_confine(void);

static void fail(const char* op) {
    perror(op);
    exit(1);
}

// Garden's Linux kernel has no setitimer for alarm(). A single job owns the
// stream from the first header byte through the reply. Zero means idle.
static int64_t deadline_ms;

static int64_t now_ms(void) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now))
        fail("clock");
    return now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static int ready(int fd, short events, int64_t until) {
    struct pollfd p = { .fd = fd, .events = events };
    for (;;) {
        int64_t left = until - now_ms();
        if (left <= 0)
            return 0;
        int n = poll(&p, 1, (int)left);
        if (n >= 0)
            return n; // On pipe closure, let read or write report it.
        if (errno != EINTR)
            fail("poll");
    }
}

static int read_all(int fd, void* buf, size_t size) {
    unsigned char* at = buf;
    while (size) {
        if (fd == 0 && deadline_ms && !ready(fd, POLLIN, deadline_ms)) {
            errno = ETIMEDOUT;
            return 0;
        }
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

static int write_all(int fd, const void* buf, size_t size) {
    const char* at = buf;
    while (size) {
        ssize_t n = write(fd, at, size);
        if (n < 0 && errno == EAGAIN && fd == 1) {
            // Allow a terminal error one second to reach Source.
            if (ready(fd, POLLOUT, deadline_ms + 1000))
                continue;
            errno = ETIMEDOUT;
            return 0;
        }
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return 0;
        at += n;
        size -= n;
    }
    return 1;
}

static void send_bytes(const void* buf, size_t size) {
    if (!write_all(1, buf, size))
        fail("reply stream");
}

static void cache_key(uint8_t* key, size_t size) {
#ifdef GARDEN_EPHEMERAL_CC
    // The browser's disk lives for one boot. Use a fresh guest-generated key.
    if (getentropy(key, size))
        fail("ephemeral cache key");
#else
    // virtio-console numbers vary with probe order. Only the trusted
    // boot has a cache-key device. Close it before accepting any jobs.
    int fd = -1;
    for (unsigned turn = 0; fd < 0 && turn < 100; turn++) {
        for (unsigned i = 0; i < 10 && fd < 0; i++) {
            char path[] = "/dev/vport0p8";
            path[10] = '0' + i;
            fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
        }
        if (fd < 0)
            usleep(10000);
    }
    if (fd < 0)
        fail("cache key device");
    // virtio_console can return zero before the host attaches. Keep the
    // same open descriptor and offset until all 32 bytes arrive.
    size_t have = 0;
    for (unsigned turn = 0; turn < 200 && have < size; turn++) {
        ssize_t n = read(fd, key + have, size - have);
        if (n > 0)
            have += (size_t)n;
        else if (n == 0 || errno == EAGAIN || errno == EINTR)
            usleep(10000);
        else
            fail("read cache key");
    }
    if (have != size || close(fd))
        fail("incomplete profile cache key");
#endif
}

static void grant(void) {
    struct build_grant g = { .magic = BUILD_KEY_MAGIC };
    int                fd = open("/cc-sdk", O_RDONLY | O_CLOEXEC);
    if (fd < 0 || !read_all(fd, g.sdk, sizeof g.sdk) || close(fd))
        fail("SDK identity");
    cache_key(g.secret, sizeof g.secret);
    send_bytes(&g, sizeof g);
    explicit_bzero(g.secret, sizeof g.secret);
    uint8_t ack;
    if (!read_all(0, &ack, 1) || ack != 1)
        fail("init acknowledgement");
    struct build_header h = { BUILD_MAGIC, BUILD_INFO, 0, sizeof g.sdk };
    send_bytes(&h, sizeof h);
    send_bytes(g.sdk, sizeof g.sdk);
}

static void limit(int kind, rlim_t value) {
    struct rlimit l = { value, value };
    if (setrlimit(kind, &l) < 0)
        _exit(125);
}

enum { PHASE_TIMEOUT = 256 }; // outside the child exit status range

static unsigned phase(char* argv[]) {
    int64_t left = deadline_ms - now_ms();
    if (left <= 0)
        return PHASE_TIMEOUT;
    pid_t parent = getpid();
    pid_t pid = fork();
    if (pid < 0)
        return 125;
    if (pid == 0) {
        if (prctl(PR_SET_PDEATHSIG, SIGKILL) || getppid() != parent) {
            perror("compiler parent");
            _exit(125);
        }
        int diag = open("job/diagnostic", O_WRONLY | O_CREAT | O_TRUNC, 0600);
        if (diag < 0 || dup2(diag, 2) < 0 || dup2(diag, 1) < 0 || close(diag) < 0 || close(0) < 0)
            _exit(125);
        limit(RLIMIT_CORE, 0);
        limit(RLIMIT_FSIZE, 64u << 20);
        limit(RLIMIT_AS, 1u << 30);
        limit(RLIMIT_CPU, (left + 999) / 1000);
        worker_confine();
        char* env[] = { NULL };
        execve("/garden-llvm", argv, env);
        _exit(125);
    }
    // The child stays ours until waitpid, including if it exits before
    // pidfd_open or between the timeout and kill.
    int fd = (int)syscall(SYS_pidfd_open, pid, 0);
    if (fd < 0)
        fail("pidfd_open");
    int done = ready(fd, POLLIN, deadline_ms);
    if (close(fd) || (!done && kill(pid, SIGKILL) && errno != ESRCH))
        fail("finish compiler phase");
    int status;
    while (waitpid(pid, &status, 0) < 0)
        if (errno != EINTR)
            fail("waitpid");
    fprintf(stderr, "cc-service: %s pid=%d status=%d\n", argv[1], pid, status);
    if (!done || now_ms() >= deadline_ms)
        return PHASE_TIMEOUT;
    return WIFEXITED(status) ? (unsigned)WEXITSTATUS(status) : 0x80000000u | WTERMSIG(status);
}

static void reply_error(uint32_t id, struct build_error error, const char* reason) {
    char   diag[BUILD_DIAG_MAX + 1];
    size_t size;
    if (!reason) {
        FILE* f = fopen("job/diagnostic", "rb");
        int   ok = 0;
        if (f) {
            size = fread(diag, 1, sizeof diag, f);
            ok = !ferror(f);
            if (fclose(f))
                ok = 0;
        }
        if (!ok) {
            error = (struct build_error){ BUILD_SERVICE, BUILD_IO, 0 };
            reason = "cannot read compiler diagnostic";
        } else if (size > BUILD_DIAG_MAX) {
            size = BUILD_DIAG_MAX;
            error.truncated = 1;
        }
    }
    if (reason) {
        size = strlen(reason);
        memcpy(diag, reason, size);
    }
    struct build_header h = { BUILD_MAGIC, BUILD_ERROR, id, sizeof error + (uint32_t)size };
    send_bytes(&h, sizeof h);
    send_bytes(&error, sizeof error);
    send_bytes(diag, size);
}

static void build(struct build_header h, char* link[], int scratch) {
    int  fd = scratch ? open("job/app.c", O_WRONLY | O_CREAT | O_EXCL, 0600) : -1;
    int  stored = fd >= 0;
    char buf[65536];
    for (uint32_t left = h.size; left;) {
        size_t n = left < sizeof buf ? left : sizeof buf;
        if (!read_all(0, buf, n))
            fail("truncated input");
        if (stored)
            stored = write_all(fd, buf, n);
        left -= n;
    }
    if (fd >= 0 && close(fd))
        stored = 0;
    if (!stored) {
        reply_error(
            h.id,
            (struct build_error){ BUILD_SERVICE, BUILD_IO, 0 },
            "cannot store compiler input");
        return;
    }
    char*    cc[] = { "garden-llvm", "cc", "-c", "job/app.c", "-o", "job/app.o", NULL };
    unsigned stage = BUILD_COMPILE, status = phase(cc);
    if (!status) {
        stage = BUILD_LINK;
        status = phase(link);
    }
    if (status == PHASE_TIMEOUT) {
        reply_error(
            h.id,
            (struct build_error){ BUILD_SERVICE, BUILD_TIMEOUT, 0 },
            "compiler deadline expired");
        return;
    }
    if (status == 125) {
        reply_error(
            h.id,
            (struct build_error){ BUILD_SERVICE, BUILD_SETUP, 0 },
            "cannot launch compiler phase");
        return;
    }
    if (status) {
        reply_error(h.id, (struct build_error){ stage, status, 0 }, NULL);
        return;
    }
    struct stat st;
    fd = open("job/app.bin", O_RDONLY);
    if (fd < 0 || fstat(fd, &st) < 0) {
        if (fd >= 0)
            close(fd);
        reply_error(
            h.id,
            (struct build_error){ BUILD_SERVICE, BUILD_IO, 0 },
            "cannot inspect linked binary");
        return;
    }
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
    int      loaded = bin && read_all(fd, bin, size);
    if (close(fd) || !loaded) {
        free(bin);
        reply_error(
            h.id, (struct build_error){ BUILD_SERVICE, BUILD_IO, 0 }, "cannot read linked binary");
        return;
    }
    sha256(bin, size, digest);
    h.kind = BUILD_BINARY;
    h.size = sizeof digest + size;
    send_bytes(&h, sizeof h);
    send_bytes(digest, sizeof digest);
    send_bytes(bin, size);
    free(bin);
}

int main(void) {
    grant();
    if (fcntl(1, F_SETFL, O_NONBLOCK))
        fail("reply pipe");
    // The SDK is immutable, with a single writable, size-limited scratch mount.
    if (unshare(CLONE_NEWNS) || mount(NULL, "/", NULL, MS_REC | MS_PRIVATE, NULL)
        || mount("/cc", "/cc", NULL, MS_BIND, NULL)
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
        if (!read_all(0, &h, 1))
            return 0;
        deadline_ms = now_ms() + BUILD_SECONDS * 1000;
        if (!read_all(0, (char*)&h + 1, sizeof h - 1))
            fail("truncated build header");
        if (h.magic != BUILD_MAGIC || h.kind != BUILD_C || h.id != id || !h.size
            || h.size > BUILD_C_MAX)
            fail("invalid build frame");
        fprintf(stderr, "cc-service: build %u input=%u limit=%ds\n", id, h.size, BUILD_SECONDS);
        int scratch = !mount(
            "tmpfs", "job", "tmpfs", MS_NOEXEC | MS_NODEV | MS_NOSUID, "size=160m,mode=0700");
        build(h, link, scratch);
        if (scratch && umount("job"))
            fail("release job scratch");
        deadline_ms = 0;
    }
    return 0;
}
