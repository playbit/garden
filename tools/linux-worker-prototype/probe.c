// Disposable Linux init. Each phase is a new exec of the same static helper.
// The only host share is a fresh directory for the two jobs' outputs.
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/reboot.h>
#include <sys/resource.h>
#include <sys/wait.h>
#include <unistd.h>

static void phase(char* args[]) {
    struct timespec before, after;
    if (clock_gettime(CLOCK_MONOTONIC, &before) < 0) {
        perror("clock_gettime");
        exit(1);
    }
    pid_t pid = fork();
    if (pid < 0) {
        perror("fork");
        exit(1);
    }
    if (pid == 0) {
        char* env[] = { NULL };
        execve("/garden-llvm", args, env);
        perror("execve garden-llvm");
        _exit(127);
    }
    int           status;
    struct rusage usage;
    if (wait4(pid, &status, 0, &usage) != pid) {
        perror("wait4");
        exit(1);
    }
    if (clock_gettime(CLOCK_MONOTONIC, &after) < 0) {
        perror("clock_gettime");
        exit(1);
    }
    double seconds = (after.tv_sec - before.tv_sec) + (after.tv_nsec - before.tv_nsec) * 1e-9;
    printf(
        "worker %s pid=%d status=%d elapsed=%.3fs peak_rss_kib=%ld\n",
        args[1],
        pid,
        status,
        seconds,
        usage.ru_maxrss);
    if (!WIFEXITED(status) || WEXITSTATUS(status) != 0)
        exit(1);
}

// Long-running test init uses the runner's normal boot-time clock exchange.
static int request_clock(void) {
    if (mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) < 0)
        return -1;
    for (int attempt = 0; attempt < 100; ++attempt) {
        for (int device = 0; device < 10; ++device) {
            char path[32];
            snprintf(path, sizeof(path), "/dev/vport%dp4", device);
            int fd = open(path, O_RDWR | O_CLOEXEC);
            if (fd < 0)
                continue;
            uint64_t ask = 1, reply[8];
            int      ok = write(fd, &ask, sizeof(ask)) == sizeof(ask)
                       && read(fd, reply, sizeof(reply)) == sizeof(reply) && reply[1] == ask;
            close(fd);
            if (ok) {
                printf("worker guest start unix_ns=%llu\n", (unsigned long long)reply[0]);
                return 0;
            }
        }
        usleep(10000);
    }
    return -1;
}

// Only the probe exports artifacts. Compilation and linking use the guest ramfs.
static int export_file(const char* path) {
    char dest[64];
    snprintf(dest, sizeof(dest), "/export/%s", strrchr(path, '/') + 1);
    FILE* in = fopen(path, "rb");
    FILE* out = fopen(dest, "wb");
    if (!in || !out)
        return -1;
    char   buf[16384];
    size_t n;
    while ((n = fread(buf, 1, sizeof(buf), in)) > 0) {
        if (fwrite(buf, 1, n, out) != n)
            return -1;
    }
    return ferror(in) || fclose(out) || fclose(in) ? -1 : 0;
}

static int probe(void) {
    if (request_clock() < 0) {
        perror("guest clock");
        return 1;
    }
    if (mount("garden", "/export", "virtiofs", 0, NULL) < 0) {
        perror("mount result directory");
        return 1;
    }
    // Paths and order come from the same Make record used by the Mac helper.
    FILE* f = fopen("/objects", "r");
    if (!f) {
        perror("objects");
        return 1;
    }
    // execve takes writable argv strings.
    char   tool[] = "garden-llvm", linker[] = "link", compiler[] = "cc";
    char   compile_only[] = "-c", output[] = "-o";
    char*  link[128] = { tool, linker };
    size_t n = 2;
    char*  line = NULL;
    size_t cap = 0;
    while (getline(&line, &cap, f) >= 0) {
        line[strcspn(line, "\n")] = 0;
        if (!*line || n >= sizeof(link) / sizeof(*link) - 4)
            return 1;
        link[n++] = line;
        line = NULL;
        cap = 0;
    }
    if (ferror(f) || fclose(f))
        return 1;
    free(line);
    const char* names[] = { "hello", "home" };
    for (size_t i = 0; i < sizeof(names) / sizeof(*names); ++i) {
        char src[32], obj[32], bin[32];
        snprintf(src, sizeof(src), "%s.c", names[i]);
        snprintf(obj, sizeof(obj), "out/%s.o", names[i]);
        snprintf(bin, sizeof(bin), "out/%s.bin", names[i]);
        printf("program %s\n", names[i]);
        char* cc[] = { tool, compiler, compile_only, src, output, obj, NULL };
        phase(cc);
        link[n] = obj;
        link[n + 1] = output;
        link[n + 2] = bin;
        link[n + 3] = NULL;
        phase(link);
        if (export_file(obj) || export_file(bin)) {
            perror("export result");
            return 1;
        }
    }
    return 0;
}

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    // Keep PID 1 alive to power off even on a failing job.
    pid_t pid = fork();
    if (pid == 0)
        _exit(probe());
    int status;
    if (pid > 0 && waitpid(pid, &status, 0) == pid && status == 0)
        puts("worker probe passed");
    else
        puts("worker probe failed");
    sync();
    reboot(RB_POWER_OFF);
    return 1;
}
