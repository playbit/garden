/* sv/main.c: the supervisor's entry and its scheduler. idea.md section 4,
 * "sv"; docs/m1.md 1.2 (init) and 2.4 (scheduling).
 *
 *   sv <image.bin>...
 *
 * One cell per image, each a hardware VM served through its ring by
 * sv/cell.c, on a host thread of its own that the kernel schedules
 * (docs/m3.md). One lock serializes everything sv does on a cell's behalf;
 * a cell in WAIT sleeps on a futex and costs nothing. When every cell has
 * exited the run is over; when every live cell is waiting and no message
 * can arrive, that is a deadlock and sv says so and stops. The main thread
 * only flushes the store at the tick a transaction without SYNC arms.
 *
 * As PID 1 of the Garden image it is init: the image paths come from the
 * kernel command line (the words after "--"), share=<tag> in the environment
 * makes it mount that virtio-fs share at /garden first, it mounts devtmpfs
 * on /dev and opens the store at /dev/vda, and every way out powers the
 * machine off: the result of a run is what was printed. With no image it
 * says so and powers off. Run as a normal process it exits with the first
 * non-zero cell exit code, or 0.
 */
#include "cell/sys.h"
#include "sv/cap.h"
#include "sv/cell.h"
#include "sv/display.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/space.h"
#include "sv/store.h"
#include "sv/sv.h"

struct cell sv_cells[SYS_CELLS_MAX];
uint32_t    sv_cell_count;
static int  is_init; /* PID 1 of the Garden image */
uint64_t    sv_start_ns;

_Noreturn void sv_exit(int64_t code) {
    if (code != SV_EXIT_SV_ERROR) { /* not after a bug in sv: its table may be the bug */
        (void)store_flush();        /* no cell is told: the run is over */
    }
    if (is_init) {
        (void)linux_reboot_power_off();
        print_str(SV_STDERR, "sv: reboot(POWER_OFF) returned\n");
    }
    linux_exit_group(code);
}

_Noreturn void sv_die(const char* msg) {
    print_str(SV_STDERR, "sv: ");
    print_str(SV_STDERR, msg);
    print_str(SV_STDERR, "\n");
    sv_exit(SV_EXIT_SV_ERROR);
}

uint64_t sv_now_ns(void) {
    struct linux_timespec ts;
    int64_t               r = linux_clock_gettime(LINUX_CLOCK_MONOTONIC, &ts);
    if (r < 0) {
        sv_die("clock_gettime failed");
    }
    return (uint64_t)ts.sec * 1000000000u + (uint64_t)ts.nsec;
}

/* The value of key=<value> in init's environment, which is the kernel
 * command line's key=value words, or NULL. Bound: the kernel gives init at
 * most a few dozen variables; 64 is a cap, the NULL is the real end. */
static const char* env_value(const char** envp, const char* key) {
    for (uint64_t i = 0; i < 64 && envp[i] != NULL; i++) {
        const char* e = envp[i];
        uint64_t    k = 0;
        while (key[k] != 0 && e[k] == key[k]) {
            k++;
        }
        if (key[k] == 0) {
            return e + k;
        }
    }
    return NULL;
}

/* A small decimal number, as a command line word carries it. */
static uint64_t parse_u64(const char* s, const char* what) {
    uint64_t v = 0;
    uint64_t i = 0;
    for (; i < 6 && s[i] >= '0' && s[i] <= '9'; i++) {
        v = v * 10 + (uint64_t)(s[i] - '0');
    }
    if (i == 0 || s[i] != 0) {
        print_str(SV_STDERR, "sv: ");
        print_str(SV_STDERR, what);
        print_str(SV_STDERR, ": not a number\n");
        sv_exit(SV_EXIT_SV_ERROR);
    }
    return v;
}

/* share=<tag>: mount that virtio-fs share at /garden (a directory the
 * initramfs carries) before any image is opened, so that images can come
 * from the shared repository (docs/m1.md 1.2, 1.3). */
static void mount_share(const char** envp) {
    const char* tag = env_value(envp, "share=");
    if (tag == NULL) {
        return;
    }
    if (linux_mount(tag, "/garden", "virtiofs", 0, NULL) < 0) {
        sv_die("cannot mount the share at /garden");
    }
    print_str(SV_STDERR, "sv: mounted share ");
    print_str(SV_STDERR, tag);
    print_str(SV_STDERR, " at /garden\n");
}

/* One value from the auxiliary vector, the (type, value) pairs after envp's
 * NULL (<linux/auxvec.h>); 0 when absent. Bounds: an environment has at
 * most a few thousand variables and the kernel passes a few dozen pairs. */
static uint64_t auxv_get(const char** envp, uint64_t type) {
    uint64_t i = 0;
    while (i < 4096 && envp[i] != NULL) {
        i++;
    }
    const uint64_t* aux = (const uint64_t*)(envp + i + 1);
    for (uint64_t k = 0; k < 64 && aux[2 * k] != LINUX_AT_NULL; k++) {
        if (aux[2 * k] == type) {
            return aux[2 * k + 1];
        }
    }
    return 0;
}

/* The device nodes. The kernel mounts no devtmpfs for an initramfs boot, so
 * init does; a static node would need virtio-blk's major, which is dynamic
 * (docs/m2.md 8, step 1). Open descriptors to the static /dev/console are
 * unaffected. */
static void mount_dev(void) {
    if (linux_mount("devtmpfs", "/dev", "devtmpfs", 0, NULL) < 0) {
        sv_die("cannot mount devtmpfs at /dev");
    }
}

/* ---- The lock (docs/m3.md 1) ------------------------------------------ */

/* A mutex on a futex word: 0 free, 1 held, 2 held with a thread asleep on
 * it (Drepper, "Futexes are tricky", the second mutex). The owner is for
 * the assertions. */
static volatile uint32_t lock_word;
static uint64_t          lock_owner; /* 1 + sv_thread() of the holder; 0 when free */

uint64_t sv_thread(void) {
    uint64_t t;
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(t));
    return t;
}

void sv_lock(void) {
    uint32_t c = 0;
    if (!__atomic_compare_exchange_n(&lock_word, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        if (c != 2) {
            c = __atomic_exchange_n(&lock_word, 2, __ATOMIC_ACQUIRE);
        }
        while (c != 0) { /* Bound: each turn is one sleep that an unlock ends */
            (void)linux_futex_wait(&lock_word, 2); /* 0, -EAGAIN or -EINTR: look again */
            c = __atomic_exchange_n(&lock_word, 2, __ATOMIC_ACQUIRE);
        }
    }
    lock_owner = 1 + sv_thread();
}

void sv_unlock(void) {
    if (lock_owner != 1 + sv_thread()) {
        sv_die("bug: unlock by a thread that does not hold the lock");
    }
    lock_owner = 0;
    if (__atomic_exchange_n(&lock_word, 0, __ATOMIC_RELEASE) == 2) {
        if (linux_futex_wake(&lock_word, 1) < 0) {
            sv_die("futex wake failed");
        }
    }
}

int sv_locked(void) {
    return lock_owner == 1 + sv_thread();
}

/* ---- The tick and the flush (docs/m2.md 3, docs/m3.md 3) -------------- */

/* The one-shot tick: the latest a flush comes after a transaction without
 * SYNC, SYS_FLUSH_NS away. Only the main thread takes the signal: every
 * cell thread blocks it from birth, and sv_main sleeps in rt_sigsuspend
 * for it. The handler does nothing; the return from the sleep is the
 * news. Nothing of sv's preempts a cell: the kernel does. */
static int32_t timer_id;
static int     flush_due; /* a transaction without SYNC is not on the drive yet */

static void on_tick(int sig) {
    (void)sig;
}

static void timer_init(void) {
    struct linux_sigaction sa = { .handler = on_tick, .flags = 0, .restorer = 0, .mask = 0 };
    if (linux_rt_sigaction(LINUX_SIGALRM, &sa) < 0) {
        sv_die("rt_sigaction failed");
    }
    struct linux_sigevent ev;
    memset(&ev, 0, sizeof ev);
    ev.signo = LINUX_SIGALRM;
    ev.notify = LINUX_SIGEV_SIGNAL;
    if (linux_timer_create(LINUX_CLOCK_MONOTONIC, &ev, &timer_id) < 0) {
        sv_die("timer_create failed (CONFIG_POSIX_TIMERS?)");
    }
}

/* One tick, SYS_FLUSH_NS from now. */
static void timer_arm(void) {
    struct linux_itimerspec its = {
        .interval = { .sec = 0, .nsec = 0 },
        .value = { .sec = 0, .nsec = SYS_FLUSH_NS },
    };
    if (linux_timer_settime(timer_id, &its) < 0) {
        sv_die("timer_settime failed");
    }
}

uint64_t sv_flush(void) {
    if (!sv_locked()) {
        sv_die("bug: a flush without the lock");
    }
    uint64_t generation = store_flush();
    flush_due = 0;
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        if (sv_cells[i].tx_unflushed) {
            sv_cells[i].tx_unflushed = 0;
            cell_committed(&sv_cells[i], generation);
        }
    }
    return generation;
}

void sv_flush_later(struct cell* c) {
    if (!sv_locked()) {
        sv_die("bug: a transaction without the lock");
    }
    c->tx_unflushed = 1;
    if (!flush_due) {
        timer_arm(); /* the main thread flushes at the tick */
    }
    flush_due = 1;
}

void sv_cell_stopped(void) {
    if (!sv_locked()) {
        sv_die("bug: a cell stopped without the lock");
    }
    /* Bound: two looks; a flush, which clears flush_due, may make a cell
     * runnable, so the second look is the one after a flush. */
    for (uint32_t look = 0; look < 2; look++) {
        uint32_t runnable = 0;
        uint32_t waiting = 0;
        int64_t  code = 0;
        for (uint32_t i = 0; i < sv_cell_count; i++) {
            switch (sv_cells[i].state) {
                case CELL_RUNNABLE: runnable++; break;
                case CELL_WAITING:  waiting++; break;
                case CELL_DONE:
                    if (code == 0) {
                        code = sv_cells[i].exit_code;
                    }
                    break;
            }
        }
        if (runnable != 0) {
            return;
        }
        if (waiting == 0) {
            print_str(SV_STDERR, "sv: all cells exited\n");
            sv_exit(code);
        }
        if (flush_due) {
            sv_flush(); /* its event may be what a waiter waits for */
            continue;
        }
        print_str(
            SV_STDERR, "sv: deadlock: every live cell is waiting and no message is pending\n");
        for (uint32_t i = 0; i < sv_cell_count; i++) {
            if (sv_cells[i].state != CELL_WAITING) {
                continue;
            }
            print_str(SV_STDERR, "  cell ");
            print_u64(SV_STDERR, i);
            print_str(SV_STDERR, " (");
            print_str(SV_STDERR, sv_cells[i].path);
            print_str(SV_STDERR, "): exits=");
            print_u64(SV_STDERR, sv_cells[i].exit_count);
            print_str(SV_STDERR, "\n");
        }
        sv_exit(SV_EXIT_CELL_DEAD);
    }
    sv_die("bug: a flush left no cell runnable and no deadlock");
}

_Noreturn void sv_main(uint64_t* initial_sp);

_Noreturn void sv_main(uint64_t* initial_sp) {
    uint64_t     argc = initial_sp[0];
    const char** argv = (const char**)(initial_sp + 1);
    const char** envp = argv + argc + 1; /* after argv's NULL */
    is_init = linux_getpid() == 1;
    sv_lock(); /* through the setup: the store and the tables are made under it */
    if (is_init) {
        mount_share(envp);
        mount_dev();
        store_open("/dev/vda", auxv_get(envp, LINUX_AT_HWCAP)); /* the disk vzrun attaches */
        (void)display_open(); /* the graphics device, when vzrun attached one (docs/m4.md 2) */
        if (argc == 1) {
            print_str(SV_STDERR, "sv: init: boot ok, no cell image given, powering off\n");
            sv_exit(0);
        }
    }
    if (argc == 1) {
        sv_die("usage: sv <image.bin>...");
    }
    if (!is_init) {
        sv_die("no store: a cell's heap needs the Garden image's disk (docs/m2.md 1)");
    }
    if (argc - 1 > SYS_CELLS_MAX) {
        sv_die("more images than SYS_CELLS_MAX");
    }
    if (objects_init() < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    space_init();
    timer_init();
    /* fork=<cell>: that cell runs on a copy-on-write fork of its image's heap
     * instead of the heap itself (docs/m2.md 1, "Spawn chooses the heap"). */
    const char* fork_word = env_value(envp, "fork=");
    uint64_t    fork_cell = fork_word == NULL ? UINT64_MAX : parse_u64(fork_word, "fork=");
    if (fork_word != NULL && fork_cell >= argc - 1) {
        sv_die("fork=: no such cell");
    }
    /* snapshot=<cell>: that cell's RAM is committed as a space when it
     * exits, and the previous run's is verified now (docs/m2.md 5). */
    const char* snapshot_word = env_value(envp, "snapshot=");
    uint64_t    snapshot_cell =
        snapshot_word == NULL ? UINT64_MAX : parse_u64(snapshot_word, "snapshot=");
    if (snapshot_word != NULL && snapshot_cell >= argc - 1) {
        sv_die("snapshot=: no such cell");
    }
    sv_cell_count = (uint32_t)(argc - 1);
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        cell_create(&sv_cells[i], i, argv[1 + i]);
        space_heap(&sv_cells[i], argv[1 + i], fork_cell == i);
        if (snapshot_cell == i) {
            sv_cells[i].snapshot = 1;
            space_snapshot_check(&sv_cells[i]);
        }
    }
    if (sv_cell_count >= 2) {
        /* The boot Channel (docs/m1.md 2.1, section 3): cell 0 holds
         * endpoint 0 and cell 1 endpoint 1, each with SEND and RECV. */
        if (objects_free_count() < 2) {
            sv_die("no room for the boot channel");
        }
        uint32_t e0;
        uint32_t e1;
        object_create_channel(&e0, &e1);
        int64_t h0 = cap_alloc(&sv_cells[0].caps, e0, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
        int64_t h1 = cap_alloc(&sv_cells[1].caps, e1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
        if (h0 < 0 || h1 < 0) {
            sv_die("no room for the boot channel capabilities");
        }
        cell_set_boot_cap(&sv_cells[0], h0);
        cell_set_boot_cap(&sv_cells[1], h1);
        print_str(
            SV_STDERR, "sv: boot channel: cell 0 holds endpoint 0, cell 1 holds endpoint 1\n");
    }
    sv_start_ns = sv_now_ns();

    /* The cell threads block the tick's signal from birth, since the mask
     * is inherited at clone; the main thread takes it in rt_sigsuspend
     * below. No thread runs a cell before every thread exists. */
    uint64_t alarm = SYS_U64(1) << (LINUX_SIGALRM - 1);
    if (linux_rt_sigprocmask(LINUX_SIG_BLOCK, &alarm, NULL) < 0) {
        sv_die("rt_sigprocmask failed");
    }
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        cell_thread_start(&sv_cells[i]);
    }
    sv_unlock(); /* held since the setup began: the cells run from here */

    /* The one unbounded loop: one sleep per tick, until a cell's thread
     * ends the run. */
    uint64_t none = 0;
    for (;;) {
        (void)linux_rt_sigsuspend(&none); /* -EINTR: the tick */
        sv_lock();
        if (flush_due) {
            sv_flush();
        }
        sv_unlock();
    }
}
