/* sv/main.c: the supervisor's entry and its scheduler. docs/project.md section 4,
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
 * waits on every host resource sv has, in one epoll loop at real-time
 * priority (docs/m4.md 2): the flush tick a transaction without SYNC arms,
 * and the display's events once there is a display.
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
#include "sv/port.h"
#include "sv/cap.h"
#include "sv/cell.h"
#include "sv/display.h"
#include "sv/input.h"
#include "sv/mem.h"
#include "sv/print.h"
#include "sv/linux.h"
#include "sv/space.h"
#include "sv/store.h"
#include "sv/sv.h"

struct cell  sv_cells[SYS_CELLS_MAX];
uint32_t     sv_cell_count;
struct cell* sv_display_holder;
uint32_t     sv_compositor_endpoint = UINT32_MAX;
static int   is_init; /* PID 1 of the Garden image */
uint64_t     sv_start_ns;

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

/* time=<ms since 1970> on sv's line: the Garden kernel has no real-time
 * clock, so vzrun says what time it was at launch and sv counts on from
 * there with the monotonic clock. Without it, the host's own clock. */
static uint64_t time_base_ns;   /* the line's time, 0 for none */
static uint64_t time_base_mono; /* sv_now_ns when it was read */

void sv_time_init(const char** envp) {
    const char* word = env_value(envp, "time=");
    if (word == NULL) {
        return;
    }
    uint64_t ms = 0;
    uint64_t i = 0;
    for (; i < 19 && word[i] >= '0' && word[i] <= '9'; i++) { /* 13 digits today; 19 fit */
        ms = ms * 10 + (uint64_t)(word[i] - '0');
    }
    if (i == 0 || word[i] != 0 || ms == 0) {
        sv_die("time=: not a number of milliseconds");
    }
    time_base_ns = ms * 1000000u;
    time_base_mono = sv_now_ns();
}

uint64_t sv_wall_ns(void) {
    if (time_base_ns != 0) {
        return time_base_ns + (sv_now_ns() - time_base_mono);
    }
    struct linux_timespec ts;
    if (linux_clock_gettime(LINUX_CLOCK_REALTIME, &ts) < 0) {
        sv_die("clock_gettime failed");
    }
    return (uint64_t)ts.sec * 1000000000u + (uint64_t)ts.nsec;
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

/* ---- The main thread's resources, the tick and the flush ---------------- */
/* docs/m2.md 3, docs/m3.md 3, docs/m4.md 2. */

/* The main thread waits in epoll_pwait on every host descriptor sv has to
 * answer: the flush tick, a timerfd that a transaction without SYNC arms
 * for SYS_FLUSH_NS, the latest its flush may come; and the display's,
 * when there is one. Nothing of sv's preempts a cell: the kernel does. */
static int64_t  epoll_fd;
static int64_t  tick_fd;
static int      flush_due; /* a transaction without SYNC is not on the drive yet */
struct cell*    sv_gateway_cell;
static uint32_t gateway_endpoint = UINT32_MAX; /* the gateway's boot endpoint: EXITED goes here */
struct cell*    sv_replicator_cell;
static uint32_t replicator_endpoint = UINT32_MAX; /* the replicator's boot endpoint, likewise */
static int64_t  sv_pid;                           /* the thread group, for tgkill */
static int      display_stays; /* a gateway loads cells: the compositor stays with none */

void sv_watch(int64_t fd) {
    struct linux_epoll_event ev = { .events = LINUX_EPOLLIN, .pad = 0, .data = (uint64_t)fd };
    if (linux_epoll_ctl(epoll_fd, LINUX_EPOLL_CTL_ADD, fd, &ev) < 0) {
        sv_die("epoll_ctl failed");
    }
}

static void watch(int64_t fd) {
    sv_watch(fd);
}

void sv_watch_set(int64_t fd, uint32_t events) {
    struct linux_epoll_event ev = { .events = events, .pad = 0, .data = (uint64_t)fd };
    if (linux_epoll_ctl(epoll_fd, LINUX_EPOLL_CTL_MOD, fd, &ev) < 0) {
        sv_die("epoll_ctl failed");
    }
}

/* The kick's signal (docs/m6.md 5): a handler that does nothing, so that a
 * KVM_RUN returns with EINTR and the cell's thread looks at its state;
 * SA_RESTART, so that nothing else of sv's notices. */
static void on_kick(int32_t sig) {
    (void)sig;
}

static void kick_init(void) {
    struct linux_sigaction act = {
        .handler = on_kick,
        .flags = LINUX_SA_RESTART | LINUX_SA_RESTORER,
        .restorer = linux_sigreturn,
        .mask = 0,
    };
    if (linux_rt_sigaction(LINUX_SIGUSR1, &act) < 0) {
        sv_die("rt_sigaction failed");
    }
    sv_pid = linux_getpid();
}

static void resources_init(void) {
    epoll_fd = linux_epoll_create1(LINUX_EPOLL_CLOEXEC);
    if (epoll_fd < 0) {
        sv_die("epoll_create1 failed (CONFIG_EPOLL?)");
    }
    tick_fd = linux_timerfd_create(LINUX_CLOCK_MONOTONIC, LINUX_TFD_CLOEXEC);
    if (tick_fd < 0) {
        sv_die("timerfd_create failed (CONFIG_TIMERFD?)");
    }
    watch(tick_fd);
}

/* The display's descriptor is readable: a present is on screen, and the
 * Display's holder gets its frame event (docs/m4.md 2). */
static void on_display(void) {
    sv_lock();
    uint64_t when;
    uint64_t frame = display_shown(&when);
    if (frame != 0 && sv_display_holder != NULL) {
        cell_frame(sv_display_holder, frame, when);
    }
    sv_unlock();
}

/* The one Input object (docs/m5.md 3), made when the first cell is given
 * it: the compositor with READ, the gateway with WRITE (docs/m6.md 4). */
static uint32_t input_object(void) {
    static int64_t input = -1;
    if (input < 0) {
        input = object_create_input();
        if (input < 0) {
            sv_die("no room for the Input");
        }
    }
    return (uint32_t)input;
}

/* An endpoint sv keeps for itself, the far end of a boot endpoint or a
 * port's end: sv holds SEND on it for the run, so that nothing closes
 * under the cell it talks to, and never RECV, since sv reads no queue of
 * its own: a cell's send toward it is SYS_E_CLOSED, as nothing could ever
 * take it, instead of a message queued where nothing reads (docs/mailbox.md
 * 1 and 3, Decision 18 of docs/mailbox.md 13). A port's end is the
 * exception while its port is bound: op_msg_send gives the bytes to the
 * port before the count is looked at. */
static void sv_holds(uint32_t endpoint) {
    endpoint_hold(endpoint, SYS_RIGHT_SEND);
}

/* A boot message of sv's into an endpoint's queue, with one capability sv
 * makes for it (docs/mailbox.md 5): no sender, never pending. sv's
 * Channels hold 16 and a run's boot messages are fewer, so a full queue
 * is a bug. */
static void sv_send(
    uint32_t endpoint, const struct sys_boot_message* m, uint32_t object, uint32_t rights) {
    struct msg_cap cap = { .object = object, .rights = rights };
    endpoint_hold(object, rights);
    if (queue_push(object_queue(endpoint), (const uint8_t*)m, sizeof *m, &cap, 1, UINT32_MAX, 0, 0)
        == NULL)
    {
        sv_die("bug: a boot message of sv's does not fit its queue");
    }
}

/* The Display to cell c (docs/m4.md 3): a boot endpoint whose other end sv
 * keeps, and on it one message, SYS_BOOT_DISPLAY, carrying the Display
 * with READ and WRITE, which the cell finds waiting when it starts. */
static void give_display(struct cell* c) {
    if (objects_free_count() < 4 || cap_free_count(&c->caps) < 3) {
        sv_die("no room for the Display and the Input");
    }
    int64_t display = object_create_display();
    if (display < 0) {
        sv_die("no room for the Display");
    }
    uint32_t e0;
    uint32_t e1;
    object_create_channel(SYS_CHANNEL_DEPTH, &e0, &e1);
    sv_holds(e0); /* the far end is sv's for the run (docs/mailbox.md 1) */
    int64_t h = cell_cap_give(c, e1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    if (h < 0) {
        sv_die("no room for the Display's boot endpoint");
    }
    cell_set_boot_cap(c, h);
    struct sys_boot_message m = { .kind = SYS_BOOT_DISPLAY };
    if (display_stays) {
        m.flags = SYS_BOOT_DISPLAY_STAY; /* docs/m6.md 5: the gateway loads clients later */
    }
    sv_send(e1, &m, (uint32_t)display, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    /* The Input with it (docs/m5.md 3): the second message, READ. */
    m.kind = SYS_BOOT_INPUT;
    sv_send(e1, &m, input_object(), SYS_RIGHT_READ);
    sv_display_holder = c;
    sv_compositor_endpoint = e1;
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, " holds the display\n");
}

/* A Channel between cell c and the compositor (docs/m4.md 3): c holds
 * endpoint 1 as its boot capability, and the compositor finds endpoint 0
 * in a CLIENT message on its boot endpoint, with c's index and image. */
static void give_client(struct cell* c) {
    if (objects_free_count() < 2 || cap_free_count(&c->caps) < 1) {
        sv_die("no room for a client's Channel");
    }
    uint32_t e0;
    uint32_t e1;
    object_create_channel(SYS_CHANNEL_DEPTH, &e0, &e1);
    int64_t h = cell_cap_give(c, e1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    if (h < 0) {
        sv_die("no room for a client's boot endpoint");
    }
    cell_set_boot_cap(c, h);
    c->client = 1;
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_CLIENT;
    m.cell = c->index;
    uint64_t n = 0;
    while (c->path[n] != 0 && n < SYS_BOOT_PATH_MAX) {
        m.path[n] = c->path[n];
        n++;
    }
    if (n == SYS_BOOT_PATH_MAX) {
        sv_die("an image path too long for a CLIENT message");
    }
    sv_send(sv_compositor_endpoint, &m, e0, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, " is a client of the compositor\n");
}

/* The gateway (docs/m6.md 3): a boot endpoint whose other end sv keeps,
 * as the compositor's, and on it three messages: AGENT with the cell's end
 * of a Channel whose other end is the agent port, SYSTEM with the System,
 * READ and WRITE, and INPUT with the Input, WRITE (docs/m6.md 4). */
static void give_gateway(struct cell* c) {
    if (objects_free_count() < 6 || cap_free_count(&c->caps) < 4) {
        sv_die("no room for the gateway's objects");
    }
    uint32_t b0;
    uint32_t b1;
    object_create_channel(SYS_CHANNEL_DEPTH, &b0, &b1);
    sv_holds(b0);
    int64_t h = cell_cap_give(c, b1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    if (h < 0) {
        sv_die("no room for the gateway's boot endpoint");
    }
    cell_set_boot_cap(c, h);
    uint32_t p0; /* the port's end: what the gateway sends there goes out */
    uint32_t p1; /* the gateway's end: the port's bytes queue here */
    object_create_channel(SYS_CHANNEL_DEPTH, &p0, &p1);
    sv_holds(p0);
    int64_t sys = object_create_system();
    if (sys < 0) {
        sv_die("no room for the System");
    }
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_AGENT;
    m.cell = c->index;
    sv_send(b1, &m, p1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    m.kind = SYS_BOOT_SYSTEM;
    sv_send(b1, &m, (uint32_t)sys, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    m.kind = SYS_BOOT_INPUT;
    sv_send(b1, &m, input_object(), SYS_RIGHT_WRITE);
    sv_gateway_cell = c;
    gateway_endpoint = b1;
    port_bind(PORT_AGENT, p1, p0);
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, " is the gateway: the agent port, the System and the Input\n");
}

/* The replicator (docs/kvr.md 3): a boot endpoint whose other end sv
 * keeps, and on it PEER with the cell's end of a Channel whose other end
 * is the peer port, SEND and RECV, and SYSTEM with a System of its own,
 * READ; EXITED for every other cell's end comes as it happens. */
static void give_replicator(struct cell* c) {
    if (objects_free_count() < 5 || cap_free_count(&c->caps) < 3) {
        sv_die("no room for the replicator's objects");
    }
    uint32_t b0;
    uint32_t b1;
    object_create_channel(SYS_CHANNEL_DEPTH, &b0, &b1);
    sv_holds(b0);
    int64_t h = cell_cap_give(c, b1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    if (h < 0) {
        sv_die("no room for the replicator's boot endpoint");
    }
    cell_set_boot_cap(c, h);
    uint32_t p0; /* the port's end: what the replicator sends there goes out */
    uint32_t p1; /* the replicator's end: the port's bytes queue here */
    object_create_channel(SYS_CHANNEL_DEPTH, &p0, &p1);
    sv_holds(p0);
    int64_t sys = object_create_system();
    if (sys < 0) {
        sv_die("no room for the replicator's System");
    }
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_PEER;
    m.cell = c->index;
    sv_send(b1, &m, p1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    m.kind = SYS_BOOT_SYSTEM;
    sv_send(b1, &m, (uint32_t)sys, SYS_RIGHT_READ);
    sv_replicator_cell = c;
    replicator_endpoint = b1;
    port_bind(PORT_PEER, p1, p0);
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, " is the replicator: the peer port and the System\n");
}

/* An owner (docs/kvr.md 5): a Channel between c and the replicator, c's
 * end in its boot info as sync, the replicator's in an OWNER message on
 * its boot endpoint with c's index and image, so that the replicator can
 * fill c's store while c runs. */
static void give_owner(struct cell* c) {
    if (objects_free_count() < 2 || cap_free_count(&c->caps) < 1
        || cap_free_count(&sv_replicator_cell->caps) < 2)
    {
        sv_die("no room for an owner's Channel");
    }
    uint32_t o0;
    uint32_t o1;
    object_create_channel(SYS_CHANNEL_DEPTH, &o0, &o1);
    int64_t h = cell_cap_give(c, o0, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    if (h < 0) {
        sv_die("no room for an owner's end of the sync Channel");
    }
    cell_set_sync(c, h);
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_OWNER;
    m.cell = c->index;
    uint64_t n = 0;
    while (c->path[n] != 0 && n < SYS_BOOT_PATH_MAX - 1) { /* Bound: the buffer */
        m.path[n] = c->path[n];
        n++;
    }
    sv_send(replicator_endpoint, &m, o1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
}

/* The peer (docs/kvts.md 5): the cell peer=<cell> names holds, as its boot
 * capability, its end of a Channel whose other end is the peer port, with
 * SEND and RECV, as a cell holds the boot Channel to another cell: what
 * the other Garden sends arrives as messages on it, and what the cell
 * sends on it goes to the other Garden. */
static void give_peer(struct cell* c) {
    if (objects_free_count() < 2 || cap_free_count(&c->caps) < 1) {
        sv_die("no room for the peer Channel");
    }
    uint32_t p0; /* the port's end: what the cell sends there goes out */
    uint32_t p1; /* the cell's end: the port's bytes queue here */
    object_create_channel(SYS_CHANNEL_DEPTH, &p0, &p1);
    sv_holds(p0);
    int64_t h = cell_cap_give(c, p1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    if (h < 0) {
        sv_die("no room for the peer Channel's capability");
    }
    cell_set_boot_cap(c, h);
    port_bind(PORT_PEER, p1, p0);
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, c->index);
    print_str(SV_STDERR, " holds the peer Channel: the other Garden, through the peer port\n");
}

/* Is c a cell that runs or waits? NULL and a slot that is done or free
 * are not. */
static int cell_live(const struct cell* c) {
    return c != NULL && (c->state == CELL_RUNNABLE || c->state == CELL_WAITING);
}

/* Everything a start or a spawn makes, refused up front with SYS_E_FULL
 * (docs/mailbox.md 6, Decision 16 of docs/mailbox.md 13), since the makers
 * die when they cannot make: objects beyond the caller's own, a Space
 * object for the heap and for the store where the image's has none yet
 * (a parent under fork= runs on forks), and the store's table entries
 * for the two where the store has none; under a replicator the owner's
 * Channel, two objects, two slots in the replicator's table beyond the
 * capabilities already queued for it, and room in its boot queue for
 * the OWNER message; for a client of the compositor its Channel, two
 * objects, and room in the compositor's boot queue for CLIENT. */
static int64_t start_room(const char* name, uint32_t objects, int client) {
    objects += space_boot_objects(name);
    if (store_space_count() + space_boot_spaces(name) > STORE_SPACES_MAX) {
        return SYS_E_FULL; /* the store's table: boot_space dies where it cannot create */
    }
    if (sv_replicator_cell != NULL) {
        struct queue* q = object_queue(replicator_endpoint);
        objects += 2;
        if (q->count == SYS_CHANNEL_DEPTH
            || cap_free_count(&sv_replicator_cell->caps) < 2 + queue_caps(q))
        {
            return SYS_E_FULL;
        }
    }
    if (client) {
        objects += 2;
        if (object_queue(sv_compositor_endpoint)->count == SYS_CHANNEL_DEPTH) {
            return SYS_E_FULL;
        }
    }
    return objects_free_count() < objects ? SYS_E_FULL : 0;
}

/* A slot for a cell at run time: one a cell left, or the next never used;
 * NULL when every slot runs a cell. A slot the compositor, the gateway or
 * the replicator left is not one (Decision 16 of docs/mailbox.md 13): the
 * role's pointer names it for the run, and a cell started into it would
 * be taken for the role, told its events and refused a stop. */
static struct cell* free_slot(void) {
    for (uint32_t i = 0; i < sv_cell_count; i++) { /* a slot a cell left */
        struct cell* c = &sv_cells[i];
        if (c->state == CELL_FREE && c != sv_display_holder && c != sv_gateway_cell
            && c != sv_replicator_cell)
        {
            return c;
        }
    }
    if (sv_cell_count == SYS_CELLS_MAX) {
        return NULL;
    }
    struct cell* c = &sv_cells[sv_cell_count];
    memset(c, 0, sizeof *c); /* a slot never used */
    c->index = sv_cell_count;
    return c;
}

/* The slot's cell runs: the slot counted if it is new, the thread made or
 * woken. */
static void slot_run(struct cell* c) {
    if (c == &sv_cells[sv_cell_count]) {
        sv_cell_count++;
    }
    if (c->has_thread) {
        cell_wake(c); /* the slot's thread finds a cell to run */
    } else {
        cell_thread_start(c);
    }
}

int64_t sv_cell_start(uint32_t image_object, uint64_t size, const char* name, uint32_t flags) {
    if (!sv_locked()) {
        sv_die("bug: a cell started without the lock");
    }
    if ((flags & SYS_CELL_CLIENT) != 0 && !cell_live(sv_display_holder)) {
        return SYS_E_INVALID; /* a client of nobody, or of a compositor that ended, would wait
                                 forever */
    }
    if (space_boot_busy(name)) {
        return SYS_E_BUSY; /* the replicator writes its heap or store (docs/kvr.md 2) */
    }
    int64_t r = start_room(name, 0, (flags & SYS_CELL_CLIENT) != 0);
    if (r < 0) {
        return r;
    }
    struct cell* c = free_slot();
    if (c == NULL) {
        return SYS_E_FULL;
    }
    r = cell_prepare(c, c->index, image_object, size, name, "started by the gateway");
    if (r < 0) {
        c->state = CELL_FREE; /* as it was, or free from the start */
        return r;
    }
    memcpy(c->heap_name, c->name, sizeof c->heap_name);
    space_heap(c, c->heap_name, 0);
    space_default_store(c, c->heap_name, 0);
    if (sv_replicator_cell != NULL) {
        give_owner(c);
        cell_deliver(sv_replicator_cell); /* the replicator hears of its owner now */
    }
    if ((flags & SYS_CELL_CLIENT) != 0) {
        give_client(c);
        cell_deliver(
            sv_display_holder); /* the compositor hears of its client now, not at its next event */
    }
    slot_run(c);
    return (int64_t)c->index;
}

/* "<parent>#<entry>" into name: 0, or SYS_E_INVALID when it does not fit. */
static int64_t spawn_name(const struct cell* parent, uint64_t entry, char* name) {
    char     digits[20];
    uint64_t d = sizeof digits;
    uint64_t v = entry;
    do { /* Bound: 20 digits */
        digits[--d] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    uint64_t n = 0;
    while (parent->path[n] != 0) { /* Bound: a path that fit its own buffer */
        name[n] = parent->path[n];
        n++;
    }
    if (n + 1 + (sizeof digits - d) + 1 > SYS_BOOT_PATH_MAX) {
        return SYS_E_INVALID;
    }
    name[n++] = '#';
    while (d < sizeof digits) { /* Bound: the digits */
        name[n++] = digits[d++];
    }
    name[n] = 0;
    return 0;
}

int64_t sv_cell_spawn(
    struct cell*          parent,
    uint64_t              entry,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps) {
    if (!sv_locked()) {
        sv_die("bug: a cell spawned without the lock");
    }
    char    name[SYS_BOOT_PATH_MAX];
    int64_t r = spawn_name(parent, entry, name);
    if (r < 0) {
        return r;
    }
    if (space_boot_busy(parent->heap_name)) {
        return SYS_E_BUSY; /* the replicator writes the image's heap or store (docs/kvr.md 2) */
    }
    r = start_room(parent->heap_name, 1, 0); /* the Cell object, and the rest */
    if (r < 0) {
        return r;
    }
    struct cell* c = free_slot();
    if (c == NULL) {
        return SYS_E_FULL;
    }
    char by[32] = "spawned by cell ";
    by[16] = (char)('0' + parent->index); /* SYS_CELLS_MAX is 8: one digit */
    by[17] = 0;
    /* Decision 10 of docs/mailbox.md 13: the RAM is a copy of the image's
     * Memory object, kept per cell; no file is read twice. */
    r = cell_prepare(c, c->index, parent->image_object, parent->image_size, name, by);
    if (r < 0) {
        sv_die("bug: a parent's image does not fit the slot it came from");
    }
    memcpy(c->heap_name, parent->heap_name, sizeof c->heap_name); /* the image's, shared */
    space_heap(c, c->heap_name, 0);
    space_default_store(c, c->heap_name, 0);
    cell_set_entry(c, entry);
    if (sv_replicator_cell != NULL) {
        give_owner(c);
        cell_deliver(sv_replicator_cell); /* the replicator hears of its owner now */
    }
    cell_first_message(c, payload, size, caps, ncaps);
    int64_t object = object_create_cell(c->index, c->incarnation);
    if (object < 0) {
        sv_die("bug: an object counted free was not");
    }
    slot_run(c);
    return object;
}

int64_t sv_cell_stop(uint64_t index) {
    if (!sv_locked()) {
        sv_die("bug: a cell stopped without the lock");
    }
    if (index >= sv_cell_count) {
        return SYS_E_INVALID;
    }
    struct cell* c = &sv_cells[index];
    if ((c->state != CELL_RUNNABLE && c->state != CELL_WAITING) || c->stopping
        || c == sv_display_holder || c == sv_gateway_cell || c == sv_replicator_cell)
    {
        return SYS_E_INVALID;
    }
    c->stopping = 1;
    if (c->state == CELL_WAITING) {
        /* Runnable from here, so that the deadlock rule (sv_cell_stopped)
         * counts a cell that is about to end as one that can still act
         * (Decision 15 of docs/mailbox.md 13): its thread wakes, sees the
         * flag at the top of its loop and ends it. */
        c->state = CELL_RUNNABLE;
        cell_wake(c);
    } else {
        vm_kick(&c->vm); /* in KVM_RUN or about to enter it: out with EINTR */
        if (linux_tgkill(sv_pid, c->tid, LINUX_SIGUSR1) < 0) {
            sv_die("tgkill failed");
        }
    }
    return 0;
}

/* EXITED for c on the boot endpoint of hearer, the gateway or the replicator. */
static void exited_to(
    struct cell* hearer, uint32_t endpoint, struct cell* c, int64_t code, uint32_t fault) {
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_EXITED;
    m.cell = c->index;
    m.code = code;
    m.flags = fault ? SYS_BOOT_EXITED_FAULT : 0;
    uint64_t n = 0;
    while (c->path[n] != 0 && n < SYS_BOOT_PATH_MAX - 1) { /* Bound: the buffer */
        m.path[n] = c->path[n];
        n++;
    }
    if (queue_push(object_queue(endpoint), (const uint8_t*)&m, sizeof m, NULL, 0, UINT32_MAX, 0, 0)
        == NULL)
    {
        print_str(SV_STDERR, "sv: a boot endpoint's queue is full: an EXITED message dropped\n");
        return;
    }
    cell_deliver(hearer);
}

void sv_cell_exited(struct cell* c, int64_t code, uint32_t fault) {
    if (sv_gateway_cell != NULL && c != sv_gateway_cell) {
        exited_to(sv_gateway_cell, gateway_endpoint, c, code, fault);
    }
    if (sv_replicator_cell != NULL && c != sv_replicator_cell) {
        exited_to(sv_replicator_cell, replicator_endpoint, c, code, fault);
    }
}

/* The tree object (docs/m6.md 6), when there are both a compositor and a
 * gateway: the compositor writes its scene into it after every composite,
 * with WRITE; the gateway reads it for the inspector, with READ. */
static void give_tree(void) {
    int64_t tree = object_create_memory(SYS_TREE_SIZE);
    if (tree < 0) {
        sv_die("no room for the tree object");
    }
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_TREE;
    sv_send(sv_compositor_endpoint, &m, (uint32_t)tree, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    sv_send(gateway_endpoint, &m, (uint32_t)tree, SYS_RIGHT_READ);
    print_str(SV_STDERR, "sv: the tree object: the compositor writes it, the gateway reads it\n");
}

/* The Display's holder at SCHED_FIFO's lowest priority: above every cell
 * on the default policy, below the main thread (docs/m4.md 2). */
static void holder_priority(struct cell* c) {
    struct linux_sched_param param = { .priority = 1 };
    if (linux_sched_setscheduler(c->tid, LINUX_SCHED_FIFO, &param) < 0) {
        sv_die("sched_setscheduler of the display's holder failed");
    }
}

/* One tick, SYS_FLUSH_NS from now. */
static void timer_arm(void) {
    struct linux_itimerspec its = {
        .interval = { .sec = 0, .nsec = 0 },
        .value = { .sec = 0, .nsec = SYS_FLUSH_NS },
    };
    if (linux_timerfd_settime(tick_fd, &its) < 0) {
        sv_die("timerfd_settime failed");
    }
}

/* The tick fired: its count read, so that the descriptor is quiet again. */
static void on_tick(void) {
    uint64_t expiries;
    if (linux_read(tick_fd, &expiries, sizeof expiries) != sizeof expiries) {
        sv_die("the tick could not be read");
    }
    sv_lock();
    if (flush_due) {
        sv_flush();
    }
    sv_unlock();
}

/* The main thread at the real-time scheduler's highest priority
 * (SCHED_FIFO: deterministic, unlike SCHED_RR), so that it answers a
 * descriptor the moment it is readable whatever the cells are doing; the
 * cell threads keep the default policy. After the threads are made, since
 * a thread inherits the policy it is made under. */
static void main_thread_priority(void) {
    int64_t max = linux_sched_get_priority_max(LINUX_SCHED_FIFO);
    if (max < 0) {
        sv_die("sched_get_priority_max failed");
    }
    struct linux_sched_param param = { .priority = (int32_t)max };
    if (linux_sched_setscheduler(0, LINUX_SCHED_FIFO, &param) < 0) {
        sv_die("sched_setscheduler failed");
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

_Noreturn void sv_halt(void) {
    if (!sv_locked()) {
        sv_die("bug: a halt without the lock");
    }
    if (flush_due) {
        sv_flush();
    }
    display_report();
    input_report();
    port_report();
    store_report();
    print_str(SV_STDERR, "sv: halt\n");
    sv_exit(0);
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
                case CELL_FREE:     /* a slot keeps its last cell's code until the next */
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
            display_report();
            input_report();
            port_report();
            store_report();
            print_str(SV_STDERR, "sv: all cells exited\n");
            sv_exit(code < 0 ? SV_EXIT_CELL_DEAD : code); /* a fault or a stop ended the last */
        }
        if (flush_due) {
            sv_flush(); /* its event may be what a waiter waits for */
            continue;
        }
        if (display_busy()) {
            return; /* the main thread delivers the frame event when it is on screen */
        }
        if (input_pending()) {
            return; /* a script has events to come, or a person has devices (docs/m5.md 3) */
        }
        if (port_pending()) {
            return; /* a port is open and bound, its endpoint held in a table or in
                       transit: the agent's records or another Garden's bytes may
                       still be taken (docs/m6.md 2, docs/kvts.md 5) */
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
        sv_time_init(envp);                                     /* time=, before any cell asks */
        store_open("/dev/vda", auxv_get(envp, LINUX_AT_HWCAP)); /* the disk vzrun attaches */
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
    resources_init();
    kick_init();
    /* The display (docs/m4.md 2): the device when there is one, memory
     * otherwise; frames=<n> dumps the first n presented frames. */
    const char* frames_word = env_value(envp, "frames=");
    display_open(frames_word == NULL ? 0 : parse_u64(frames_word, "frames="));
    watch(display_fd());
    /* The input devices (docs/m5.md 2) come with the window, as the
     * display device does; the kernel enumerates USB after init starts,
     * so the layer keeps looking for a while. */
    if (display_is_device()) {
        input_open(display_mode());
    }
    /* input=<file>: scripted records through the same path (docs/m5.md 2). */
    const char* input_word = env_value(envp, "input=");
    if (input_word != NULL) {
        input_script_open(input_word, display_mode());
    }
    /* fork=<cell>: that cell runs on copy-on-write forks of its image's heap
     * and default store instead of the spaces themselves (docs/m2.md 1,
     * "Spawn chooses the heap"; docs/kv.md 5). */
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
    /* compositor=<cell>: that cell holds the Display (docs/m4.md 2, 3). */
    const char* compositor_word = env_value(envp, "compositor=");
    uint64_t    compositor_cell =
        compositor_word == NULL ? UINT64_MAX : parse_u64(compositor_word, "compositor=");
    if (compositor_word != NULL && compositor_cell >= argc - 1) {
        sv_die("compositor=: no such cell");
    }
    /* gateway=<cell>: that cell serves the agent port (docs/m6.md 2, 3). */
    const char* gateway_word = env_value(envp, "gateway=");
    uint64_t gateway_cell = gateway_word == NULL ? UINT64_MAX : parse_u64(gateway_word, "gateway=");
    if (gateway_word != NULL && gateway_cell >= argc - 1) {
        sv_die("gateway=: no such cell");
    }
    if (gateway_word != NULL && gateway_cell == compositor_cell) {
        sv_die("gateway=: the gateway cannot be the compositor");
    }
    if (gateway_word != NULL && !port_open(PORT_AGENT)) {
        sv_die("gateway=: no agent port: run with agent=1");
    }
    /* peer=<cell>: that cell holds the Channel to the peer port, the other
     * Garden (docs/kvts.md 5). */
    const char* peer_word = env_value(envp, "peer=");
    uint64_t    peer_cell = peer_word == NULL ? UINT64_MAX : parse_u64(peer_word, "peer=");
    if (peer_word != NULL && peer_cell >= argc - 1) {
        sv_die("peer=: no such cell");
    }
    if (peer_word != NULL && (peer_cell == compositor_cell || peer_cell == gateway_cell)) {
        sv_die("peer=: the peer cannot be the compositor or the gateway");
    }
    if (peer_word != NULL && !port_open(PORT_PEER)) {
        sv_die("peer=: no peer port: vzrun needs peer=<socket>");
    }
    /* replicator=<cell>: that cell is the replicator, holding the Channel to
     * the peer port and the System (docs/kvr.md 3). */
    const char* replicator_word = env_value(envp, "replicator=");
    uint64_t    replicator_cell =
        replicator_word == NULL ? UINT64_MAX : parse_u64(replicator_word, "replicator=");
    if (replicator_word != NULL && replicator_cell >= argc - 1) {
        sv_die("replicator=: no such cell");
    }
    if (replicator_word != NULL
        && (replicator_cell == compositor_cell || replicator_cell == gateway_cell))
    {
        sv_die("replicator=: the replicator cannot be the compositor or the gateway");
    }
    if (replicator_word != NULL && peer_word != NULL) {
        sv_die("replicator=: not with peer=: one peer port");
    }
    if (replicator_word != NULL && !port_open(PORT_PEER)) {
        sv_die("replicator=: no peer port: vzrun needs peer=<socket>");
    }
    display_stays = gateway_word != NULL;
    sv_cell_count = (uint32_t)(argc - 1);
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        cell_create(&sv_cells[i], i, argv[1 + i]);
        space_heap(&sv_cells[i], argv[1 + i], fork_cell == i);
        space_default_store(&sv_cells[i], argv[1 + i], fork_cell == i);
        if (snapshot_cell == i) {
            sv_cells[i].snapshot = 1;
            space_snapshot_check(&sv_cells[i]);
        }
        if (compositor_cell == i) {
            give_display(&sv_cells[i]);
        }
        if (gateway_cell == i) {
            give_gateway(&sv_cells[i]);
        }
        if (peer_cell == i) {
            give_peer(&sv_cells[i]);
        }
        if (replicator_cell == i) {
            give_replicator(&sv_cells[i]);
        }
    }
    if (compositor_word != NULL && gateway_word != NULL) {
        give_tree();
    }
    if (replicator_word != NULL) { /* every other cell is an owner (docs/kvr.md 5) */
        for (uint32_t i = 0; i < sv_cell_count; i++) {
            if (i != replicator_cell) {
                give_owner(&sv_cells[i]);
            }
        }
    }
    if (compositor_word != NULL) { /* every other cell is its client */
        for (uint32_t i = 0; i < sv_cell_count; i++) {
            if (i != compositor_cell && i != gateway_cell && i != peer_cell && i != replicator_cell)
            {
                give_client(&sv_cells[i]);
            }
        }
    }
    if (sv_cell_count >= 2 && compositor_word == NULL && gateway_cell > 1 && peer_cell > 1
        && replicator_cell > 1)
    {
        /* The boot Channel (docs/m1.md 2.1, section 3): cell 0 holds
         * endpoint 0 and cell 1 endpoint 1, each with SEND and RECV, when
         * neither holds a boot capability of a role already: a cell has
         * one, which cell_set_boot_cap asserts (docs/m6.md 3). */
        if (objects_free_count() < 2) {
            sv_die("no room for the boot channel");
        }
        uint32_t e0;
        uint32_t e1;
        object_create_channel(SYS_CHANNEL_DEPTH, &e0, &e1);
        int64_t h0 = cell_cap_give(&sv_cells[0], e0, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
        int64_t h1 = cell_cap_give(&sv_cells[1], e1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
        if (h0 < 0 || h1 < 0) {
            sv_die("no room for the boot channel capabilities");
        }
        cell_set_boot_cap(&sv_cells[0], h0);
        cell_set_boot_cap(&sv_cells[1], h1);
        print_str(
            SV_STDERR, "sv: boot channel: cell 0 holds endpoint 0, cell 1 holds endpoint 1\n");
    }
    sv_start_ns = sv_now_ns();

    /* No thread runs a cell before every thread exists. */
    for (uint32_t i = 0; i < sv_cell_count; i++) {
        cell_thread_start(&sv_cells[i]);
    }
    if (sv_display_holder != NULL) {
        holder_priority(sv_display_holder);
    }
    main_thread_priority();
    sv_unlock(); /* held since the setup began: the cells run from here */

    /* The one unbounded loop: a wait for the next readable descriptor,
     * until a cell's thread ends the run. */
    for (;;) {
        struct linux_epoll_event events[4];
        int64_t                  n = linux_epoll_pwait(epoll_fd, events, 4, -1);
        if (n == -LINUX_EINTR) {
            continue;
        }
        if (n < 0) {
            sv_die("epoll_pwait failed");
        }
        for (int64_t i = 0; i < n; i++) {
            if (events[i].data == (uint64_t)tick_fd) {
                on_tick();
            } else if (events[i].data == (uint64_t)display_fd()) {
                on_display();
            } else if (
                !input_readable((int64_t)events[i].data)
                && !port_readable((int64_t)events[i].data, events[i].events))
            {
                sv_die("bug: an event from a descriptor sv did not register");
            }
        }
    }
}
