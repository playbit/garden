/* The Linux host operations private to the Bedrock core. The shell
 * supplies the rest of bedrock/host.h in the modules that own them. */
#include "bedrock/cell.h"
#include "bedrock/host.h"
#include "bedrock/linux.h"
#include "bedrock/print.h"
#include "bedrock/sim.h"
#include "bedrock/bedrock.h"

/* A slot's chunk is published before its thread starts and outlives it.
 * Diagnostics can also come from boot or from a flush outside bedrock_lock. */
struct print_line* bedrock_print_line(void) {
    static struct print_line main_line, flush_line;
    uint64_t                 t = bedrock_thread();
    if (t == 0)
        return &main_line;
    if (t == BEDROCK_THREAD_FLUSH)
        return &flush_line;
    return &bedrock_slot_at(t - 1)->diagnostic;
}

int64_t host_reserve(uint64_t size) {
    return linux_mmap(
        size,
        LINUX_PROT_READ | LINUX_PROT_WRITE,
        LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS | LINUX_MAP_NORESERVE,
        -1);
}

/* A mapping of size bytes, whole host pages, of private memory that reads
 * as zero; NULL when the host refuses. */
uint8_t* host_map_zero(uint64_t size) {
    int64_t p = linux_mmap(
        size, LINUX_PROT_READ | LINUX_PROT_WRITE, LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS, -1);
    return p < 0 ? NULL : (uint8_t*)(uintptr_t)p;
}

void host_wait(volatile uint32_t* word, uint32_t value) {
    if (bedrock_sim) {
        sim_wait(word, value);
        return;
    }
    int64_t r = linux_futex_wait(word, value);
    if (r != 0 && r != -LINUX_EAGAIN && r != -LINUX_EINTR)
        bedrock_die("futex wait failed");
}

int64_t host_discard(void* addr, uint64_t size) {
    return linux_madvise(addr, size, LINUX_MADV_DONTNEED);
}

_Noreturn void host_exit_group(int64_t code) {
    linux_exit_group(code);
}

/* "Bedrock: <path>: " and what follows, then the end: a file Bedrock cannot load is
 * a problem of the line it was given. */
static _Noreturn void file_dead(const char* path, const char* what) {
    print_str(BEDROCK_STDERR, "bedrock: ");
    print_str(BEDROCK_STDERR, path);
    print_str(BEDROCK_STDERR, ": ");
    print_str(BEDROCK_STDERR, what);
    print_str(BEDROCK_STDERR, "\n");
    bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
}

uint32_t host_file_load(const char* path, uint64_t* size, uint64_t max, bool optional) {
    int64_t fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (optional && fd == -LINUX_ENOENT)
        return UINT32_MAX;
    if (fd < 0) {
        file_dead(path, "cannot open the binary");
    }
    int64_t end = linux_lseek(fd, 0, LINUX_SEEK_END);
    if (end < 0 || linux_lseek(fd, 0, LINUX_SEEK_SET) != 0) {
        file_dead(path, "cannot seek in the binary");
    }
    if (end == 0) {
        file_dead(path, "the binary is empty");
    }
    if ((uint64_t)end > max) {
        file_dead(path, "file exceeds its boot size limit");
    }
    uint64_t n = (uint64_t)end;
    int64_t  object = object_create_memory(
        (n + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1), OBJECT_OWNER_BEDROCK, NULL);
    if (object < 0) {
        bedrock_die("no room for a binary");
    }
    uint8_t* dst = object_at((uint32_t)object)->host;
    uint64_t got = 0;
    while (got < n) { /* Bound: every turn adds a byte to got <= n, or ends the run */
        int64_t r = linux_read(fd, dst + got, n - got);
        if (r == -LINUX_EINTR) {
            continue;
        }
        if (r <= 0) {
            file_dead(path, "cannot read the binary");
        }
        got += (uint64_t)r;
    }
    if (linux_close(fd) < 0) {
        file_dead(path, "cannot close the binary");
    }
    *size = n;
    return (uint32_t)object;
}

/* The kernel generator was initialized when Bedrock made the store IDs. */
int64_t host_random(void* buf, uint64_t n) {
    if (bedrock_sim) {
        sim_random(buf, n);
        return (int64_t)n;
    }
    return linux_getrandom(buf, n);
}

/* A slot's thread (docs/m3.md 1, 2): the lock is held except around
 * vm_run, cell output, start and exit lines, and the sleep here.
 * The thread sleeps until c's wake counter moves from what it
 * is now, read in the hold of the lock the step ran in, so that a wake
 * between the read and the sleep is not lost (docs/m3.md 2), and no later
 * than the deadline of the WAIT its cell is parked at, read in that hold
 * too: whoever gives the cell a deadline after it moves the counter
 * (bedrock/cell.c, cell_wake_by). Bound: each turn is one step, which is one
 * vm_run, one drain or nothing, or one sleep; the thread is the slot's,
 * and sleeps while the slot is free (docs/m6.md 5). */
static void thread_entry(void* arg) {
    struct cell* c = arg;
    if (bedrock_sim) {
        sim_begin();
    }
    bedrock_lock();
    for (;;) {
        bool asleep = cell_step(c);
        if (bedrock_sim) {
            sim_step(c, asleep); /* the turn is the sleep's place (bedrock/sim.c) */
            continue;
        }
        if (!asleep) {
            continue;
        }
        uint32_t seen = c->wake;
        uint64_t until = cell_wake_by(c);
        bedrock_unlock();
        /* 0, -EAGAIN, -EINTR or -ETIMEDOUT: woken, never asleep, or at the
         * deadline; the next step looks at the cell either way. */
        if (until == 0) {
            (void)linux_futex_wait(&c->wake, seen);
        } else {
            (void)linux_futex_wait_until(&c->wake, seen, until);
        }
        bedrock_lock();
    }
}

int64_t host_thread_start(struct cell* c) {
    uint64_t flags = LINUX_CLONE_VM | LINUX_CLONE_FS | LINUX_CLONE_FILES | LINUX_CLONE_SIGHAND
                   | LINUX_CLONE_THREAD | LINUX_CLONE_SYSVSEM | LINUX_CLONE_SETTLS;
    if (vm_refuse()) {
        return -LINUX_ENOMEM;
    }
    int64_t r = linux_clone_thread(
        flags, c->stack + CELL_THREAD_STACK_SIZE, 1 + c->index, thread_entry, c);
    if (bedrock_sim && r >= 0) {
        sim_thread(1 + c->index); /* it waits for the turn, which this thread has */
    }
    return r;
}

void host_wake(volatile uint32_t* word) {
    if (bedrock_sim) {
        return; /* who sleeps on it is ready now that it moved (bedrock/sim.c) */
    }
    if (linux_futex_wake(word, INT32_MAX) < 0) {
        bedrock_die("futex wake failed");
    }
}
