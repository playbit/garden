/* bedrock/main.c: Bedrock's entry and its scheduler. docs/project.md section 4,
 * "Bedrock and runtime"; docs/m1.md 1.2 (init) and 2.4 (scheduling).
 *
 *   bedrock <binary>...
 *
 * One cell per binary, each a hardware VM served through its ring by
 * bedrock/cell.c, on a host thread of its own that the kernel schedules
 * (docs/m3.md). One lock serializes everything Bedrock does on a cell's behalf;
 * a cell in WAIT sleeps on a futex and costs nothing. When every cell has
 * exited the run is over; when every live cell is waiting and no message
 * can arrive, that is a deadlock and Bedrock says so and stops. The main thread
 * waits on every host resource Bedrock has, in one epoll loop at real-time
 * priority (docs/m4.md 2): the flush tick a transaction without SYNC arms,
 * and the display's events once there is a display. One more thread, the
 * flush thread, makes the store's transactions durable, so that the two
 * syncs of a flush are waited for with the lock free (docs/m3.md 3).
 *
 * As PID 1 of the Garden image it is init: the binary paths come from the
 * kernel command line (the words after "--"), share=<tag> in the environment
 * makes it mount that virtio-fs share at /garden first, it mounts devtmpfs
 * on /dev and opens the store at /dev/vda, and every way out powers the
 * machine off: the result of a run is what was printed. With no binary it
 * boots a root out of the boot space (bedrock/boot.h), and an INSTANCE_HALT with
 * RESTART, or the end of a root's init booted from current, executes Bedrock
 * again with no binary instead of powering off. Run as a normal process it
 * exits with the first non-zero cell exit code, or 0.
 */
#include <stdbool.h>

#include "cell/sys.h"
#include "lib/sha256.h"
#include "bedrock/port.h"
#include "bedrock/udp.h"
#include "bedrock/boot.h"
#include "bedrock/program.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/clipboard.h"
#include "bedrock/display.h"
#include "bedrock/gpu.h"
#include "bedrock/host.h"
#include "bedrock/input.h"
#include "linux/dhcp.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/room.h"
#include "bedrock/sim.h"
#include "bedrock/sim_link.h"
#include "bedrock/linux.h"
#include "bedrock/space.h"
#include "bedrock/store.h"
#include "bedrock/bedrock.h"
#include "bedrock/time.h"

struct bedrock_slot* bedrock_chunks[BEDROCK_CHUNKS_MAX];
uint32_t             bedrock_cell_count;
struct cell*         bedrock_display_holder;
struct cell*         bedrock_input_holder;
struct cell*         bedrock_init_cell; /* first=<cell> or a root's; NULL for the bare form */
static bool          installation_granted;
static uint32_t      init_endpoint = UINT32_MAX; /* init's boot endpoint: EXITED goes here */
static int           is_init;                    /* PID 1 of the Garden image */
uint64_t             bedrock_start_ns;
static bool          recovery_sd, recovery_trial;

_Noreturn void bedrock_exit(int64_t code) {
    if (bedrock_sim) {
        sim_flush();
    }
    if (code
        != BEDROCK_EXIT_BEDROCK_ERROR) { /* not after a bug in Bedrock: its table may be the bug */
        (void)store_flush();             /* no cell is told: the run is over */
    }
    if (linux_getpid() == 1) { /* The DHCP task can report its own failure. */
        if (bedrock_boot_report) {
            /* Power-off can discard outstanding virtio output. The CLI acks
             * after reading this fixed wire marker. Bound shutdown if it has gone. */
            print_str(BEDROCK_STDERR, "sv: end of boot report\n");
            struct linux_pollfd   p = { .fd = BEDROCK_STDERR, .events = LINUX_POLLIN };
            struct linux_timespec timeout = { .sec = 10 };
            uint8_t               ack = 0;
            int64_t               n;
            do { /* Raw ppoll keeps the remaining timeout across EINTR (bedrock/task.c). */
                n = linux_ppoll(&p, 1, &timeout);
                if (n == 1 && (p.revents & LINUX_POLLIN))
                    n = linux_read(BEDROCK_STDERR, &ack, 1);
            } while (n == -LINUX_EINTR);
            if (n != 1 || ack != 1)
                print_str(BEDROCK_STDOUT, "bedrock: boot report was not acknowledged\n");
        }
        /* A one-shot panel desktop returns to the regular system on exit. */
        if (gpu_local || recovery_sd) {
            /* Only store_flush above waits for the lock-free writer.
             * A fatal exit can itself be on that writer's thread. */
            if (code != BEDROCK_EXIT_BEDROCK_ERROR)
                host_store_close_sd();
            /* <linux/reboot.h>, drivers/firmware/raspberrypi.c:
             * RESTART2 sets the firmware's one-shot flag. On a shared
             * installation a clean halt requests Pi OS. Leave a failed
             * launch to config.txt's bounded foundation fallback. */
            if (recovery_trial || (!code && port_review && boot_desktop_flags()))
                (void)linux_call6(
                    LINUX_NR_reboot,
                    LINUX_REBOOT_MAGIC1,
                    LINUX_REBOOT_MAGIC2,
                    0xa1b2c3d4,
                    (intptr_t)"0 tryboot",
                    0,
                    0);
            (void)linux_call6(
                LINUX_NR_reboot,
                LINUX_REBOOT_MAGIC1,
                LINUX_REBOOT_MAGIC2,
                0x01234567 /* LINUX_REBOOT_CMD_RESTART */,
                0,
                0,
                0);
            print_str(BEDROCK_STDERR, "bedrock: reboot(RESTART) returned\n");
        }
        (void)linux_reboot_power_off();
        print_str(BEDROCK_STDERR, "bedrock: reboot(POWER_OFF) returned\n");
    }
    linux_exit_group(code);
}

_Noreturn void bedrock_die(const char* msg) {
    print_str(BEDROCK_STDERR, "bedrock: ");
    print_str(BEDROCK_STDERR, msg);
    print_str(BEDROCK_STDERR, "\n");
    bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
}

uint64_t bedrock_host_ns(void) {
    struct linux_timespec ts;
    int64_t               r = linux_clock_gettime(LINUX_CLOCK_MONOTONIC, &ts);
    if (r < 0) {
        bedrock_die("clock_gettime failed");
    }
    return (uint64_t)ts.sec * 1000000000u + (uint64_t)ts.nsec;
}

uint64_t bedrock_now_ns(void) {
    return bedrock_sim ? sim_now() : bedrock_host_ns();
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
        print_str(BEDROCK_STDERR, "bedrock: ");
        print_str(BEDROCK_STDERR, what);
        print_str(BEDROCK_STDERR, ": not a number\n");
        bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
    }
    return v;
}

uint64_t bedrock_wall_ns(void) {
    if (bedrock_sim) {
        return sim_wall();
    }
    struct linux_timespec ts;
    if (linux_clock_gettime(LINUX_CLOCK_REALTIME, &ts) < 0) {
        bedrock_die("clock_gettime failed");
    }
    return (uint64_t)ts.sec * 1000000000u + (uint64_t)ts.nsec;
}

/* share=<tag>: mount that virtio-fs share at /garden (a directory the
 * initramfs carries) before any binary is opened, so that binaries can come
 * from the shared repository (docs/m1.md 1.2, 1.3). A life an earlier one
 * executed (restart=1) finds it mounted: EBUSY then, and only then, is
 * the mount there already. */
static void mount_share(const char** envp) {
    const char* tag = env_value(envp, "share=");
    if (tag == NULL) {
        return;
    }
    int64_t r = linux_mount(tag, "/garden", "virtiofs", 0, NULL);
    if (r == -LINUX_EBUSY && boot_again()) {
        return;
    }
    if (r < 0) {
        bedrock_die("cannot mount the share at /garden");
    }
    print_str(BEDROCK_STDERR, "bedrock: mounted share ");
    print_str(BEDROCK_STDERR, tag);
    print_str(BEDROCK_STDERR, " at /garden\n");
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
    int64_t r = linux_mount("devtmpfs", "/dev", "devtmpfs", 0, NULL);
    if (r < 0 && !(r == -LINUX_EBUSY && boot_again())) { /* as the share's, above */
        bedrock_die("cannot mount devtmpfs at /dev");
    }
}

/* /proc, on the directory the initramfs carries: where Bedrock reads what
 * memory the machine has left before it promises more (bedrock/room.h,
 * /proc/meminfo) and where the GPU ring's pages are (bedrock/gpu.c). */
static void mount_proc(void) {
    int64_t r = linux_mount("proc", "/proc", "proc", 0, NULL);
    if (r < 0 && !(r == -LINUX_EBUSY && boot_again())) { /* as the share's, above */
        bedrock_die("cannot mount proc at /proc (CONFIG_PROC_FS)");
    }
}

/* ---- The lock (docs/m3.md 1) ------------------------------------------ */

/* A mutex on a futex word: 0 free, 1 held, 2 held with a possible
 * sleeper (Drepper, "Futexes are tricky", the second mutex). The owner is for
 * the assertions. */
static volatile uint32_t lock_word;
static uint64_t          lock_owner; /* 1 + bedrock_thread() of the holder; 0 when free */

uint64_t bedrock_thread(void) {
    uint64_t t;
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(t));
    return t;
}

/* Count a slow acquisition from the first miss through all retries. A
 * woken contender is still registered, even if a fast arrival holds 1.
 * The last slow winner can hold 2 with nobody left to wake. */
static uint32_t lock_waiters;
/* Only the holder changes these. An odd turn owes as many slow wins
 * as there were contenders when the first volunteer opened it.
 * Even after wrap a matching odd value still has a contender. */
static uint32_t lock_turn;
static uint32_t lock_pending;

/* Keep the calls and their stack frame off the fast path. */
static __attribute__((noinline)) void lock_slow(uint32_t c) {
    __atomic_fetch_add(&lock_waiters, 1, __ATOMIC_RELAXED);
    if (c != 2) {
        c = __atomic_exchange_n(&lock_word, 2, __ATOMIC_ACQUIRE);
    }
    while (c != 0) { /* Bound: each turn is one sleep that an unlock ends */
        host_wait(&lock_word, 2);
        c = __atomic_exchange_n(&lock_word, 2, __ATOMIC_ACQUIRE);
    }
    lock_owner = 1 + bedrock_thread();
    __atomic_fetch_sub(&lock_waiters, 1, __ATOMIC_RELAXED);
    if (lock_pending && --lock_pending == 0) {
        uint32_t turn = __atomic_load_n(&lock_turn, __ATOMIC_RELAXED);
        __atomic_store_n(&lock_turn, turn + 1, __ATOMIC_RELEASE);
        /* Several fast arrivals may have volunteered on the same turn. */
        if (linux_futex_wake(&lock_turn, INT32_MAX) < 0)
            bedrock_die("futex wake failed");
    }
}

void bedrock_lock(void) {
    uint32_t c = 0;
    if (!__atomic_compare_exchange_n(&lock_word, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        lock_slow(c);
        return;
    }
    lock_owner = 1 + bedrock_thread();
}

/* The lock given up and its waiter woken; nothing else. */
static void lock_release(void) {
    if (lock_owner != 1 + bedrock_thread()) {
        bedrock_die("bug: unlock by a thread that does not hold the lock");
    }
    lock_owner = 0;
    if (__atomic_exchange_n(&lock_word, 0, __ATOMIC_RELEASE) == 2) {
        if (linux_futex_wake(&lock_word, 1) < 0) {
            bedrock_die("futex wake failed");
        }
    }
}

int bedrock_locked(void) {
    return lock_owner == 1 + bedrock_thread();
}

/* c's thread on the policy c's place asks for (bedrock_thread_policy). */
static void thread_policy_apply(const struct cell* c) {
    int                      holder = c == bedrock_display_holder;
    struct linux_sched_param param = { .priority = holder ? 2 : 0 };
    if (linux_sched_setscheduler(c->tid, holder ? LINUX_SCHED_FIFO : LINUX_SCHED_OTHER, &param) < 0)
    {
        bedrock_die("sched_setscheduler of a cell's thread failed");
    }
}

/* Release extents outside the lock. The backing is punched before its
 * address becomes available for reuse. A subsequent allocation in the
 * same hold can release this hold's extents first (bedrock_unmap_now).
 *
 * A hold lets go of UNMAP_LATER_MAX mappings this way; one more is
 * unmapped where it is let go of, in the hold, as every one was. 32: an
 * ended cell has nine extents at the most (bedrock/cell.h, CELL_RAM_EXTENTS),
 * and beside them the large objects its end frees. */
#define UNMAP_LATER_MAX 32
struct unmap_later {
    uint8_t* mapping;
    uint64_t size;
};
static struct unmap_later unmap_later[UNMAP_LATER_MAX];
static uint32_t           unmap_later_count;

void bedrock_unmap_later(uint8_t* mapping, uint64_t size) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a mapping let go of without the lock");
    }
    if (unmap_later_count == UNMAP_LATER_MAX) {
        vm_extent_free(mapping, size);
        return;
    }
    unmap_later[unmap_later_count].mapping = mapping;
    unmap_later[unmap_later_count].size = size;
    unmap_later_count++;
}

void bedrock_unmap_now(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: mappings unmapped in a hold that is not the caller's");
    }
    for (uint32_t i = 0; i < unmap_later_count; i++) { /* Bound: UNMAP_LATER_MAX */
        vm_extent_free(unmap_later[i].mapping, unmap_later[i].size);
    }
    unmap_later_count = 0;
}

/* At most one deferred batch per thread. Publish before letting
 * the next holder in. Only completions can race its read. */
static uint32_t unmapping;

bool bedrock_unmapping(void) {
    return __atomic_load_n(&unmapping, __ATOMIC_RELAXED) != 0;
}

void bedrock_unlock(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: unlock by a thread that does not hold the lock");
    }
    cell_finish_delivery();
    /* The mappings this hold let go of are this thread's to unmap: taken
     * off the list here, under the lock, which the next holder fills. */
    struct unmap_later gone[UNMAP_LATER_MAX];
    uint32_t           count = unmap_later_count;
    if (count != 0) {
        memcpy(gone, unmap_later, count * sizeof gone[0]);
        unmap_later_count = 0;
        __atomic_fetch_add(&unmapping, 1, __ATOMIC_RELAXED);
    }
    lock_release();
    for (uint32_t i = 0; i < count; i++) { /* Bound: UNMAP_LATER_MAX */
        vm_extent_free(gone[i].mapping, gone[i].size);
    }
    if (count != 0)
        __atomic_fetch_sub(&unmapping, 1, __ATOMIC_RELEASE);
}

/* Between independent steps only. A registered contender cannot withdraw.
 * One winner can keep beating another waiter between Space faults.
 * Allow one slow win per registered contender. Later volunteers share
 * the same turn without extending it. */
void bedrock_batch_break(void) {
    if (!bedrock_locked())
        bedrock_die("bug: batch break without the lock");
    uint32_t request = __atomic_load_n(&lock_turn, __ATOMIC_RELAXED);
    if (!(request & 1)) {
        lock_pending = __atomic_load_n(&lock_waiters, __ATOMIC_RELAXED);
        if (lock_pending) {
            request |= 1;
            __atomic_store_n(&lock_turn, request, __ATOMIC_RELAXED);
        }
    }
    bedrock_unlock();
    /* Bound: the last owed win advances the turn and wakes all. */
    while ((request & 1) && __atomic_load_n(&lock_turn, __ATOMIC_ACQUIRE) == request)
        host_wait(&lock_turn, request);
    bedrock_lock();
}

/* ---- The main thread's resources, the tick and the flush ---------------- */
/* docs/m2.md 3, docs/m3.md 3, docs/m4.md 2. */

/* The main thread waits in epoll_pwait on every host descriptor Bedrock has to
 * answer: the flush tick, a timerfd that a transaction without SYNC arms
 * for SYS_FLUSH_NS, the latest its flush may begin; and the display's,
 * when there is one. Nothing of Bedrock's preempts a cell: the kernel does. */
static int64_t epoll_fd;
static int64_t tick_fd;
/* The flush thread's (docs/m3.md 3), all under the lock. */
static int               flush_due;     /* a transaction without SYNC that no flush has taken */
static int               flush_wanted;  /* the flush thread is to flush now */
static int               walk_wanted;   /* a last close made a listed record eligible */
static int               flush_running; /* it is between a flush's begin and its end */
static volatile uint32_t flush_wake;    /* a futex: it sleeps here; a request moves it */
static volatile uint32_t flush_count;   /* a futex: flushes ended; bedrock_flush_wait sleeps here */
struct cell*             bedrock_replicator_cell;
void bedrock_watch_event(int64_t fd, int64_t op, uint32_t events, uint64_t key) {
    struct linux_epoll_event ev = { .events = events, .data = key };
    if (linux_epoll_ctl(epoll_fd, op, fd, &ev) < 0) {
        bedrock_die("epoll_ctl failed");
    }
}

void bedrock_watch(int64_t fd) {
    bedrock_watch_event(fd, LINUX_EPOLL_CTL_ADD, LINUX_EPOLLIN, (uint64_t)fd);
}

static void watch(int64_t fd) {
    bedrock_watch(fd);
}

void bedrock_watch_set(int64_t fd, uint32_t events) {
    bedrock_watch_event(fd, LINUX_EPOLL_CTL_MOD, events, (uint64_t)fd);
}

static void resources_init(void) {
    epoll_fd = linux_epoll_create1(LINUX_EPOLL_CLOEXEC);
    if (epoll_fd < 0) {
        bedrock_die("epoll_create1 failed (CONFIG_EPOLL?)");
    }
    tick_fd = linux_timerfd_create(LINUX_CLOCK_MONOTONIC, LINUX_TFD_CLOEXEC);
    if (tick_fd < 0) {
        bedrock_die("timerfd_create failed (CONFIG_TIMERFD?)");
    }
    watch(tick_fd);
}

/* The display's descriptor is readable, or the virtual vblank came: a
 * present is on screen, and the Display's holder gets its frame event
 * (docs/m4.md 2). */
void bedrock_vblank(void) {
    bedrock_lock();
    uint64_t when;
    uint64_t frame = display_shown(&when);
    if (bedrock_sim && frame != 0) {
        sim_shown(frame);
    }
    if (frame != 0 && bedrock_display_holder != NULL) {
        cell_frame(bedrock_display_holder, frame, when);
    }
    bedrock_unlock();
}

/* The one Input object (docs/m5.md 3), made when init is given it, with
 * READ for the compositor and with WRITE for the gateway (docs/m6.md 4). */
static uint32_t input_object(void) {
    static int64_t input = -1;
    if (input < 0) {
        input = object_create_input();
        if (input < 0) {
            bedrock_die("no room for the Input");
        }
        /* Bedrock's own for the run: the index is kept here, so the object
         * must not be freed and its entry another's when the cells'
         * capabilities to it are gone. */
        object_hold((uint32_t)input, SYS_RIGHT_READ);
    }
    return (uint32_t)input;
}

/* An endpoint Bedrock keeps for itself, the far end of a boot endpoint or a
 * port's end: Bedrock holds SEND on it for the run, so that nothing closes
 * under the cell it talks to, and never RECV, since Bedrock reads no queue of
 * its own: a cell's send toward it is SYS_E_CLOSED, as nothing could ever
 * take it, instead of a message queued where nothing reads (docs/mailbox.md
 * 1 and 3, Decision 18 of docs/mailbox.md 13). A port's end is the
 * exception while its port is bound: op_msg_send gives the bytes to the
 * port before the count is looked at. */
static void bedrock_holds(uint32_t endpoint) {
    object_hold(endpoint, SYS_RIGHT_SEND);
}

/* A boot message of Bedrock's into an endpoint's queue, with one capability Bedrock
 * makes for it, or none for object UINT32_MAX (docs/mailbox.md 5): no
 * sender, never pending. The root grants through WORDS fit in one
 * queue. BINARY follows as pulls free slots. */
/* The most at once: DISPLAY, INPUT twice, SYSTEM_ASSETS, INSTANCE, CLIPBOARD,
 * INSTALLATION, AGENT, PEER, GPU_RING, GPU, FS_MOUNT, FS_CONSENT, FS_PAYLOAD,
 * WORDS and one of FS_PEER and VAULT (give_init). */
_Static_assert(16 <= SYS_CHANNEL_DEPTH, "root grants through WORDS fit in the boot queue");

/* The first cell receives std.instance.Boot. Its first three slots agree
 * with init's outgoing messages. A duplex port occupies one slot, even
 * when it follows the Instance in the same message. */
static int initial_slots(struct sys_boot_message* m, uint32_t count) {
    switch (m->kind) {
        case SYS_BOOT_INSTANCE:
            m->send.tag = 1; /* instance */
            if (count == 1)
                return 1;
            m->gpu_send.tag = 1; /* UDP port */
            return 2;
        case SYS_BOOT_AGENT:
        case SYS_BOOT_PEER:
        case SYS_BOOT_BLOB_READ:
        case SYS_BOOT_VAULT:
        case SYS_BOOT_GPU:
            m->gpu_send.tag = 1; /* port */
            return 1;
        case SYS_BOOT_WORDS:
            m->recv.tag = 1; /* boot Space */
            return 1;
        case SYS_BOOT_CLIPBOARD: m->clipboard_grant.tag = 1; return 1;
        case SYS_BOOT_PROGRAM_REQUEST:
            m->gpu_recv.tag = 1; /* reply writer */
            return 1;
        case SYS_BOOT_DISPLAY:
        case SYS_BOOT_INPUT:
        case SYS_BOOT_SYSTEM_ASSETS:
        case SYS_BOOT_BINARY:
        case SYS_BOOT_GPU_RING:      return sys_boot_slots(m, 1);
        default:                     return 0; /* Attachment-free options. */
    }
}

static void bedrock_send_caps(
    uint32_t                       endpoint,
    const struct sys_boot_message* m,
    const struct msg_cap*          caps,
    uint32_t                       ncaps) {
    if (ncaps > 2) {
        bedrock_die("bug: too many boot capabilities");
    }
    struct sys_boot_message tagged = *m; /* the capability's slot, by the kind (cell/sys.h) */
    if (initial_slots(&tagged, ncaps) != (int)ncaps) {
        bedrock_die(
            "bug: a boot message of Bedrock's with capabilities its kind's slots do not hold");
    }
    for (uint32_t i = 0; i < ncaps; i++) {
        object_hold(caps[i].object, caps[i].rights); /* in transit is held */
    }
    if (queue_push(
            object_queue(endpoint),
            (const uint8_t*)&tagged,
            sizeof tagged,
            caps,
            ncaps,
            UINT32_MAX,
            0,
            0)
        == NULL)
    {
        bedrock_die("bug: a boot message of Bedrock's does not fit its queue");
    }
}

static void bedrock_send(
    uint32_t endpoint, const struct sys_boot_message* m, uint32_t object, uint32_t rights) {
    struct msg_cap cap = { .object = object, .rights = rights | SYS_RIGHT_DELEGATE };
    bedrock_send_caps(endpoint, m, &cap, object == UINT32_MAX ? 0 : 1);
}

/* The compiler this image was approved with, when it carries one. Its file
 * must then be there and be those bytes: an image that omits the compiler
 * says so in its manifest, and a damaged one never passes for it. */
static uint32_t installed_compiler(uint32_t* size) {
    uint8_t  digest[32];
    uint64_t bytes;
    uint32_t object = cell_compiler(&bytes);
    sha256(object_at(object)->host, bytes, digest);
    if (memcmp(digest, boot_manifest.compiler, sizeof digest))
        bedrock_die("boot: compiler differs from boot manifest");
    *size = (uint32_t)bytes; /* at most SYS_PROGRAM_SIZE_MAX */
    return object;
}

/* The key and what this image approves, for the init give_init verified. */
static void give_installation(const uint8_t key[32]) {
    struct sys_boot_installation m = { .kind = SYS_BOOT_INSTALLATION, .manifest = boot_manifest };
    struct msg_cap               cap = { .rights = SYS_RIGHT_READ };
    uint32_t                     ncaps = (boot_manifest.flags & SYS_MANIFEST_COMPILER) != 0;
    if (ncaps) {
        cap.object = installed_compiler(&m.compiler_size);
        object_hold(cap.object, cap.rights); /* in transit is held */
    }
    memcpy(m.key, key, sizeof m.key);
    if (!queue_push(
            object_queue(init_endpoint),
            (const uint8_t*)&m,
            sizeof m,
            &cap,
            ncaps,
            UINT32_MAX,
            0,
            0))
        bedrock_die("bug: the installation message does not fit the boot queue");
    memset(m.key, 0, sizeof m.key);
    print_str(
        BEDROCK_STDERR,
        ncaps ? "bedrock: init has the installation and its compiler\n"
              : "bedrock: init has the installation, which omits its compiler\n");
}

/* Whether c runs the init this image was approved with. */
static bool verified_init(const struct cell* c) {
    uint8_t digest[32];
    if (!boot_installed())
        return false;
    sha256(object_at(c->binary_object)->host, c->binary_size, digest);
    if (!memcmp(digest, boot_manifest.init, sizeof digest))
        return true;
    if (boot_desktop_flags())
        bedrock_die("boot: shared desktop requires the verified first cell");
    print_str(BEDROCK_STDERR, "bedrock: installation withheld: init differs from boot manifest\n");
    return false;
}

/* A port's Channel for init (docs/m6.md 2, docs/kvts.md 5): Bedrock keeps the
 * port's end, and the cell's end goes to init in a message of kind, which
 * moves it on. Port bytes wait for a pull by the eventual reader. */
static void give_port(uint32_t which, uint32_t kind) {
    uint32_t p0; /* the port's end: what is sent there goes out */
    uint32_t p1; /* the cell's end: the port's bytes queue here */
    if (!object_create_channel(
            SYS_CHANNEL_DEPTH, CHANNEL_TO_SECOND, OBJECT_OWNER_BEDROCK, NULL, &p0, &p1))
        bedrock_die("no room for a boot Channel");
    bedrock_holds(p0);
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = kind;
    bedrock_send(init_endpoint, &m, p1, SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    port_bind(which, p1, p0);
}

/* The role words, which Bedrock checks and init reads (docs/source.md 8). */
static const char* const role_words[] = {
    "compositor=", "gateway=", "peer=",        "replicator=", "gpu=",       "source=",
    "home=",       "quic=",    "quic_client=", "gardenap=",   "clipboard=", "fs=",
    "fsclient=",   "vault=",   "storeowner=",  "llm="
};
#define ROLE_WORDS (sizeof role_words / sizeof role_words[0])
/* A role's number is a binary's place on the line, of two digits at most. */
_Static_assert(SYS_BOOT_BINARIES_MAX <= 100, "a role's number has two digits");
/* WORDS's path holds every role word, each with a number of two digits
 * and a space, and the NUL (give_words): the words' bytes, each counted
 * once here; a word added to the table changes ROLE_WORDS and stops the
 * build until it is counted. */
#define ROLE_WORDS_BYTES                                                                          \
    (sizeof "compositor=" + sizeof "gateway=" + sizeof "peer=" + sizeof "replicator="             \
     + sizeof "gpu=" + sizeof "source=" + sizeof "home=" + sizeof "quic=" + sizeof "quic_client=" \
     + sizeof "gardenap=" + sizeof "clipboard=" + sizeof "fs=" + sizeof "fsclient="               \
     + sizeof "vault=" + sizeof "storeowner=" + sizeof "llm=" - ROLE_WORDS)
_Static_assert(ROLE_WORDS == 16, "ROLE_WORDS_BYTES counts every role word");
_Static_assert(
    ROLE_WORDS_BYTES + ROLE_WORDS * (2 + 1) + 1 <= SYS_BOOT_PATH_MAX, "all role words fit WORDS");

/* The boot space's object (docs/store.md, "The boot space"), which WORDS
 * carries to init with READ and WRITE. */
static uint32_t boot_space_object(void) {
    uint32_t space = boot_space_index();
    int64_t  object = object_find_space(space);
    if (object < 0) {
        object = object_create_space(space);
    }
    if (object < 0) {
        bedrock_die("no room for the boot space's object");
    }
    return (uint32_t)object;
}

/* WORDS: the role words of the line, each a key, a number and a space;
 * binaries, the BINARY messages after it. Bound: ROLE_WORDS words, each
 * with a number of two digits at most, fit SYS_BOOT_PATH_MAX
 * (ROLE_WORDS_BYTES), a number that names no binary of a line ending the
 * boot here. */
static void give_words(const char** envp, uint32_t binaries, uint32_t flags) {
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_WORDS;
    m.code = binaries;
    m.flags = flags | boot_desktop_flags() | (cell_program_asset_mask() << SYS_BOOT_PROGRAM_SHIFT);
    uint64_t n = 0;
    for (uint32_t i = 0; i < ROLE_WORDS; i++) {
        const char* v = env_value(envp, role_words[i]);
        if (v == NULL) {
            continue;
        }
        if (parse_u64(v, role_words[i]) >= SYS_BOOT_BINARIES_MAX || (v[1] != 0 && v[2] != 0)) {
            print_str(BEDROCK_STDERR, "bedrock: ");
            print_str(BEDROCK_STDERR, role_words[i]);
            print_str(BEDROCK_STDERR, " names no binary of the line\n");
            bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
        }
        for (uint64_t k = 0; role_words[i][k] != 0; k++) {
            m.path[n++] = role_words[i][k];
        }
        for (uint64_t k = 0; v[k] != 0; k++) {
            m.path[n++] = v[k];
        }
        m.path[n++] = ' ';
    }
    bedrock_send(init_endpoint, &m, boot_space_object(), SYS_RIGHT_READ | SYS_RIGHT_WRITE);
}

/* Test boot only. The initial stack keeps argv for the life of Bedrock.
 * Hold the binaries already loaded and checked at startup until there is
 * room after WORDS. Each hold becomes a grant or dies with the boot FIFO. */
static struct {
    const char* path;
    uint64_t    size;
    uint32_t    object;
    uint32_t    length;
    uint32_t    program;
} boot_binary[SYS_BOOT_BINARIES_MAX];
static uint32_t boot_next, boot_count;

static void boot_fill(void) {
    while (boot_next < boot_count) { /* Bound: SYS_BOOT_BINARIES_MAX */
        bool discard = object_at(init_endpoint)->discarded;
        if (!discard && object_queue(init_endpoint)->count == SYS_CHANNEL_DEPTH)
            break;
        uint32_t i = boot_next++;
        uint32_t object = boot_binary[i].object;
        if (!discard) {
            struct sys_boot_message m = {
                .kind = SYS_BOOT_BINARY, .cell = i, .code = (int64_t)boot_binary[i].size
            };
            memcpy(m.path, boot_binary[i].path, boot_binary[i].length);
            bedrock_send(init_endpoint, &m, object, SYS_RIGHT_READ);
        }
        object_release(object, SYS_RIGHT_READ);
        if (object_unheld(object))
            object_free(object, NULL);
    }
}

/* first= names the last binary. Every earlier one is a child of init. */
static void give_binaries(const char** argv, uint32_t count) {
    if (count > SYS_BOOT_BINARIES_MAX)
        bedrock_die("bug: too many boot binaries");
    for (uint32_t i = 0; i < count; i++) {
        const char* path = argv[1 + i];
        uint32_t    n = 0;
        while (n < SYS_BOOT_PATH_MAX && path[n])
            n++;
        if (n == SYS_BOOT_PATH_MAX)
            bedrock_die("a binary path too long for a BINARY message");
        boot_binary[i].path = path;
        boot_binary[i].length = n;
        boot_binary[i].object = cell_binary_load(path, &boot_binary[i].size);
        boot_binary[i].program = boot_selection(i, boot_binary[i].object, boot_binary[i].size);
        if (boot_binary[i].program)
            object_hold(boot_binary[i].object, SYS_RIGHT_READ);
        object_hold(boot_binary[i].object, SYS_RIGHT_READ);
    }
    boot_count = count;
    boot_fill();
}

/* Init may restart a line binary in any slot. Keep its exact Memory
 * and selection for that line's lifetime, even on an Image cache hit.
 * A copy or a different extent conveys no such authority. */
int64_t bedrock_boot_program(uint32_t memory, uint64_t size) {
    for (uint32_t i = 0; i < boot_count; i++)
        if (boot_binary[i].program && boot_binary[i].object == memory)
            return boot_binary[i].size == size ? (int64_t)boot_binary[i].program : SYS_E_INVALID;
    return 0;
}

/* WORDS of a boot from the boot space: the slot alone, whose line init
 * reads from the boot space the message carries. */
static void give_line(uint32_t flags) {
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_WORDS;
    m.flags = flags | SYS_BOOT_WORDS_ROOT | (cell_program_asset_mask() << SYS_BOOT_PROGRAM_SHIFT);
    m.flags |= boot_root_flags(port_review) | boot_desktop_flags();
    m.cell = (uint32_t)boot_root_slot();
    bedrock_send(init_endpoint, &m, boot_space_object(), SYS_RIGHT_READ | SYS_RIGHT_WRITE);
}

/* A UDP socket is unbound until its holder's first send.
 * No input can race init's handoff.
 * Put the capability beside INSTANCE to keep every boot within 16 messages. */
static void give_instance(uint32_t ep, uint32_t object, int network, int dhcp) {
    struct sys_boot_message msg = { .kind = SYS_BOOT_INSTANCE };
    struct msg_cap          caps[2] = {
        { .object = object, .rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE }
    };
    if (network) {
        uint32_t device;
        uint32_t cell;
        if (!object_create_channel(
                SYS_CHANNEL_DEPTH, CHANNEL_TO_SECOND, OBJECT_OWNER_BEDROCK, NULL, &device, &cell))
            bedrock_die("no room for a boot Channel");
        bedrock_holds(device);
        udp_open(cell, device, dhcp);
        caps[1] = (struct msg_cap){
            .object = cell, .rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE
        };
    }
    bedrock_send_caps(ep, &msg, caps, network ? 2 : 1);
}

/* Init interprets this root authority. Only the boot configuration supplies it. */
static void give_fs_option(uint32_t endpoint, const char* value, uint32_t kind) {
    struct sys_boot_message m = { .kind = kind };
    uint32_t                n = 0;
    if (kind == SYS_BOOT_FS_MOUNT) {
        uint64_t nonce[2];
        store_random_id(nonce);
        memcpy(m.path, nonce, sizeof nonce);
        n = sizeof nonce;
    }
    if (!value)
        value = "";
    for (; n < sizeof m.path - 1 && *value; n++)
        m.path[n] = *value++;
    if (*value)
        bedrock_die("filesystem grant too long");
    bedrock_send(endpoint, &m, UINT32_MAX, 0);
}

static int vault_port_open(void);

/* Init (docs/source.md 8): a boot endpoint whose other end Bedrock keeps, and on
 * it every root capability: the Display, READ and WRITE; the Input, READ,
 * then WRITE; the Instance, READ and WRITE; the ports' Channels that are
 * open; with gpu= or a source root and a GPU port, the GPU ring
 * and its port's Channel; then the words, the
 * line's of a test run or the root's, with the boot space as their
 * capability, and a test run's binaries. Init wires the rest with ordinary ops,
 * and hears EXITED for every other cell on this endpoint. */
static void give_init(
    struct cell* c, const char** envp, uint32_t binaries, int agent, int peer, int gpu, int vault) {
    bool    root = boot_root_slot() >= 0;
    bool    network = root ? boot_root_role("quic=", 5) : env_value(envp, "quic=") != NULL;
    bool    filesystem = root ? boot_root_role("fs=", 3) : env_value(envp, "fs=") != NULL;
    bool    source = root ? boot_root_role("source=", 7) : env_value(envp, "source=") != NULL;
    uint8_t key[32];
    bool    installed = verified_init(c);
    if (installed && !boot_installation_key(key)) {
        print_str(BEDROCK_STDERR, "bedrock: installation withheld: no key from the runner\n");
        installed = false;
    }
    /* Only the verified bootstrap may connect a source slot to the local vault. */
    if (installed && agent && boot_root_source())
        vault = vault_port_open();
    uint32_t objects =
        (installed ? 12u : 11u) + binaries + (gpu ? 3u : 0u) + (network ? 2u : 0u)
        + (vault ? 2u : 0u);
    _Static_assert(
        12 + SYS_BOOT_BINARIES_MAX + 3 + 2 + 2 <= OBJECTS_AHEAD,
        "objects_room answers for init's objects at once");
    if (!objects_room(NULL, objects) || cell_cap_reserve(c, 1) < 0) {
        bedrock_die("no room for init's objects");
    }
    uint32_t b0;
    uint32_t b1;
    if (!object_create_channel(
            SYS_CHANNEL_DEPTH, CHANNEL_TO_SECOND, OBJECT_OWNER_BEDROCK, NULL, &b0, &b1))
        bedrock_die("no room for a boot Channel");
    bedrock_holds(b0); /* the far end is Bedrock's for the run (docs/mailbox.md 1) */
    int64_t h = cell_cap_give(c, b1, SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    if (h < 0) {
        bedrock_die("no room for init's boot endpoint");
    }
    cell_set_boot_cap(c, h);
    bedrock_init_cell = c;
    init_endpoint = b1;
    int64_t display = object_create_display();
    int64_t instance = object_create_instance();
    if (display < 0 || instance < 0) {
        bedrock_die("no room for the Display or the Instance");
    }
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_DISPLAY;
    bedrock_send(b1, &m, (uint32_t)display, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    m.kind = SYS_BOOT_INPUT;
    bedrock_send(b1, &m, input_object(), SYS_RIGHT_READ);
    m.flags = SYS_BOOT_INPUT_WRITE;
    bedrock_send(b1, &m, input_object(), SYS_RIGHT_WRITE);
    m.flags = 0;
    uint64_t public_size;
    uint32_t public_assets = cell_system_assets(&public_size);
    if (public_assets != UINT32_MAX) {
        struct sys_boot_message pub = {
            .kind = SYS_BOOT_SYSTEM_ASSETS, .code = (int64_t)public_size
        };
        bedrock_send(b1, &pub, public_assets, SYS_RIGHT_READ);
    }
    give_instance(b1, (uint32_t)instance, network, env_value(envp, "dhcp=") != NULL);
    /* Only a verified bootstrap can authenticate the source slot's clipboard. */
    if ((!boot_root_source() || installed) && clipboard_probe()) {
        int64_t clipboard = object_create_clipboard();
        if (clipboard < 0) {
            bedrock_die("no room for the clipboard");
        }
        m.kind = SYS_BOOT_CLIPBOARD;
        bedrock_send(b1, &m, (uint32_t)clipboard, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
    }
    if (installed) {
        installation_granted = true;
        give_installation(key);
        memset(key, 0, sizeof key);
    }
    if (agent) {
        give_port(PORT_AGENT, SYS_BOOT_AGENT);
    }
    if (peer) {
        give_port(PORT_PEER, SYS_BOOT_PEER);
    } else if (
        filesystem && source && !network && env_value(envp, "webblob=") != NULL
        && port_open_blob_read())
    {
        give_port(PORT_PEER, SYS_BOOT_BLOB_READ);
    }
    if (vault) {
        give_port(PORT_VAULT, SYS_BOOT_VAULT);
    }
    if (gpu) {
        /* The GPU (docs/m7.md 3): the ring, then the port's Channel, and
         * where the ring is to vzrun on the ring port. */
        uint32_t ring = gpu_ring_create(auxv_get(envp, LINUX_AT_PAGESZ));
        m.kind = SYS_BOOT_GPU_RING;
        bedrock_send(b1, &m, ring, SYS_RIGHT_READ | SYS_RIGHT_WRITE);
        give_port(PORT_GPU, SYS_BOOT_GPU);
        gpu_ring_announce();
    }
    if (filesystem)
        give_fs_option(b1, env_value(envp, "fsids="), SYS_BOOT_FS_MOUNT);
    const char* consent = env_value(envp, "fsconsent=");
    if (consent) {
        if (root || !filesystem || !vault || !peer)
            bedrock_die("fsconsent= needs an explicit filesystem, vault and host peer port");
        give_fs_option(b1, consent, SYS_BOOT_FS_CONSENT);
    }
    const char* pairing = env_value(envp, "fspeer=");
    if (pairing && vault) /* init refuses the pair beside the AP client, whose vault this is */
        bedrock_die("fspeer= and vault=: a filesystem pair has no vault");
    if (pairing)
        give_fs_option(b1, pairing, SYS_BOOT_FS_PEER);
    const char* payload = env_value(envp, "fspayload=");
    if (payload && (root ? boot_root_role("fsclient=", 9) : env_value(envp, "fsclient=") != NULL))
        give_fs_option(b1, payload, SYS_BOOT_FS_PAYLOAD);
    const char* setup = env_value(envp, "apsetup=");
    if (setup && (setup[0] != '1' || setup[1] != 0))
        bedrock_die("apsetup= needs 1");
    uint32_t flags = setup ? SYS_BOOT_WORDS_AP_SETUP : 0;
    if (boot_root_slot() < 0) {
        give_words(envp, binaries, flags);
    } else {
        give_line(flags);
    }
    print_str(BEDROCK_STDERR, "bedrock: cell ");
    print_u64(BEDROCK_STDERR, c->index);
    print_str(BEDROCK_STDERR, " is init: every root capability\n");
}

/* ---- The cells' states, counted ----------------------------------------- */

/* How many cells are in CELL_RUNNABLE and how many in CELL_WAITING, under
 * the lock: what bedrock_cell_stopped asks at every WAIT that parks, two reads
 * where it walked the table. Every write of a cell's state is
 * bedrock_cell_state_set's. A slot never used is zeroed, which is CELL_FREE,
 * and is counted as neither. */
static uint32_t cells_runnable;
static uint32_t cells_waiting;
static uint32_t cells_parked;    /* of the runnable, those asleep for a pause (bedrock_cell_park) */
static uint32_t cells_live_most; /* the most that ran or waited at once, for cells_report */

/* The count state is kept in, or NULL for a state that is not counted. */
static uint32_t* state_count(enum cell_state state) {
    switch (state) {
        case CELL_RUNNABLE: return &cells_runnable;
        case CELL_WAITING:  return &cells_waiting;
        case CELL_DONE:
        case CELL_FREE:     return NULL;
    }
    bedrock_die("bug: a cell in no state");
}

/* The share c is charged to, by its slot, which may be one being made and
 * not in use yet: a started cell's own. */
static struct share* charged_share(const struct cell* c) {
    return &bedrock_cell_slot(c->charged)->share;
}

void bedrock_cell_state_set(struct cell* c, enum cell_state state) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell's state written without the lock");
    }
    if (c->pause_parked) {
        bedrock_die(
            "bug: the state of a cell asleep for its pause written"); /* bedrock_cell_park first */
    }
    uint32_t* from = state_count(c->state);
    uint32_t* to = state_count(state);
    if (from != NULL) {
        if (*from == 0) {
            bedrock_die("bug: a cell leaves a state that no cell is counted in");
        }
        (*from)--;
    }
    if (to != NULL) {
        (*to)++;
    }
    /* The cells live on a share: one comes to life, or one ends. */
    if ((from == NULL) != (to == NULL)) {
        struct share* share = charged_share(c);
        if (to == NULL && share->cells == 0) {
            bedrock_die("bug: a share's live cells below zero");
        }
        if (to != NULL) {
            share_add(share, SHARE_CELLS, 1);
        } else {
            share_sub(share, SHARE_CELLS, 1);
        }
    }
    c->state = state;
    if (cells_runnable + cells_waiting > cells_live_most) {
        cells_live_most = cells_runnable + cells_waiting;
    }
}

void bedrock_cell_park(struct cell* c, bool parked) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell parked for its pause without the lock");
    }
    if (c->pause_parked == parked || c->state != CELL_RUNNABLE || (parked && !c->paused)) {
        bedrock_die("bug: a park for a pause that is not one's to change");
    }
    if (parked) {
        cells_parked++;
    } else {
        if (cells_parked == 0) {
            bedrock_die("bug: a cell unparked that no count holds");
        }
        cells_parked--;
    }
    c->pause_parked = parked;
    if (cells_parked > cells_runnable) {
        bedrock_die("bug: more cells parked for a pause than are runnable");
    }
}

static void exits_owed_check(uint32_t marked);

/* The two counts against the table's: a state written around
 * bedrock_cell_state_set ends Bedrock here with a message, where it would have been
 * a deadlock reported wrongly, or one that was not reported. The live
 * cells the shares count, together, against the same: a count left on a
 * share would have every start pass its slot over for the run
 * (slot_share_held). And the exits owed to init against the cells marked
 * so (exits_owed_check). A
 * walk of every slot, so only where a cell ends and where the run does:
 * about 15 ns a slot with nothing of it cached, on the Mac
 * (docs/measurements/cells-table.md), 7 us of a cell's end beside 500
 * slots and 75 us beside 5,000, where an end is 0.2 ms with its line. */
static void cells_count_check(void) {
    uint32_t runnable = 0;
    uint32_t waiting = 0;
    uint32_t parked = 0;
    uint32_t owed = 0;
    uint64_t shared = 0;                                /* the shares' live cells */
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots */
        shared += bedrock_cell(i)->share.cells;
        switch (bedrock_cell(i)->state) {
            case CELL_RUNNABLE: runnable++; break;
            case CELL_WAITING:  waiting++; break;
            case CELL_DONE:
            case CELL_FREE:     break;
        }
        parked += bedrock_cell(i)->pause_parked ? 1u : 0u;
        owed += bedrock_cell(i)->exit_owed != 0 ? 1u : 0u;
    }
    if (runnable != cells_runnable || waiting != cells_waiting || parked != cells_parked) {
        bedrock_die("bug: the cells counted runnable, waiting and parked are not the table's");
    }
    if (shared != (uint64_t)runnable + waiting) {
        bedrock_die("bug: the live cells the shares count are not the table's");
    }
    exits_owed_check(owed);
}

/* Is c a cell that runs or waits? NULL and a slot that is done or free
 * are not. */
static int cell_live(const struct cell* c) {
    return c != NULL && (c->state == CELL_RUNNABLE || c->state == CELL_WAITING);
}

/* The chunk of the table that holds the slot index (bedrock/bedrock.h), made if it
 * is not: one mapping from the host, zero, which is every slot of it free
 * and never used. 0, or the host's negative errno with nothing made: a
 * host call of a start as the others are, so refuse=<n> has it refused
 * too (bedrock/vm.h, tests/refuse.c). A chunk made stays for the run, whatever
 * becomes of the start it was made for. The size is whole units of
 * SYS_MAP_ALIGN, pages on every host. */
#define BEDROCK_CHUNK_SIZE \
    ((BEDROCK_CHUNK_SLOTS * sizeof(struct bedrock_slot) + SYS_MAP_ALIGN - 1) & ~(SYS_MAP_ALIGN - 1))
static int64_t chunk_make(uint32_t index) {
    if (index >= SYS_CELL_INDEX_LIMIT) {
        bedrock_die("bug: a chunk for a slot past every index");
    }
    struct bedrock_slot** chunk = &bedrock_chunks[index / BEDROCK_CHUNK_SLOTS];
    if (*chunk != NULL) {
        return 0;
    }
    int64_t p = -LINUX_ENOMEM;
    if (!vm_refuse()) {
        p = linux_mmap(
            BEDROCK_CHUNK_SIZE,
            LINUX_PROT_READ | LINUX_PROT_WRITE,
            LINUX_MAP_PRIVATE | LINUX_MAP_ANONYMOUS,
            -1);
    }
    if (p < 0) {
        return p;
    }
    *chunk = (struct bedrock_slot*)(uintptr_t)p;
    return 0;
}

/* The slot index, never used, made: free, which is zero, with its index,
 * its stack and its windows, which are the slot's own in its chunk, every
 * window free, and its capability table's span of the tables' region
 * (bedrock/cap.h, struct cap_table): what a cell of the slot and the slot's
 * thread find from then on (bedrock/cell.c, fresh_state and
 * cell_thread_start). At boot, or at
 * the first start into it, and again at the next when that start was
 * refused before the slot had a thread (a clone the host refused), which
 * leaves it never used; one refused after that is a slot in use, free,
 * with its thread and whatever RAM it was given (slot_thread). */
static struct cell* slot_make(uint32_t index) {
    struct bedrock_slot* slot = bedrock_slot_at(index); /* its chunk is made: chunk_make */
    struct cell*         c = &slot->cell;
    if (c->state != CELL_FREE || c->has_thread || c->vm_made) {
        /* zeroing it would write its state past the counts, and forget a
         * thread or a VM */
        bedrock_die("bug: a slot never used that is not free, or has a thread or a VM");
    }
    memset(c, 0, sizeof *c); /* CELL_FREE, which is 0 */
    c->index = index;
    c->stack = slot->stack;
    c->windows = slot->windows;
    space_windows_empty(c->windows);
    cap_table_place(&c->caps, index);
    return c;
}

/* Init's slot, in a test run and in a boot from the boot space: the one
 * above the most binaries a line has beside init's, so that the line's other
 * binaries run in the slots of their places and a load at run time takes the
 * lowest free one after them, as both did when Bedrock started the cells
 * itself: an index typed or printed before init is the same index with it.
 * A number of its own, not the table's last: the table grows, and init's
 * slot stays where every line and every transcript has it. */
#define BEDROCK_INIT_SLOT SYS_BOOT_BINARIES_MAX
/* The most binaries on a line: SYS_BOOT_BINARIES_MAX and init's, or without
 * init one for every slot up to the one init would have. A line's slots
 * are in the table's first chunk, which Bedrock makes before any cell. */
#define BEDROCK_LINE_BINARIES_MAX (BEDROCK_INIT_SLOT + 1)
_Static_assert(
    BEDROCK_LINE_BINARIES_MAX <= BEDROCK_CHUNK_SLOTS, "a line's slots are in the first chunk");

/* ---- The cells' limit --------------------------------------------------- */

/* How many cells may live at once is the machine's memory to say, and it
 * says it at each start: start_memory asks whether the machine holds one
 * more cell now (bedrock/room.h), and a start it does not hold is SYS_E_FULL
 * before the host is asked for anything. No number of cells is decided
 * from the memory at startup: the pools may be empty or full by the time
 * a cell is started, and what the cells before it took is what they took.
 * What a slot holds it holds for the run, in use or free: its part of a
 * chunk, its thread, and its last VM until the next start makes a new
 * one. Its RAM's pages go back to the host where its cell ends (bedrock/cell.c,
 * cell_ended), so a cell that has ended costs the machine what is left:
 * 0.6 to 0.7 MiB measured when a cell that waits cost 6.4
 * (docs/measurements/memory-room.md), and about 0.5 MiB now, nearly all
 * of what a cell that waits costs
 * (docs/measurements/cell-ram-small-pages.md).
 *
 * What a cell that does little costs is what a start asks the machine
 * for, BEDROCK_CELL_RAM, 1 MiB, in every slot, whose RAM is on the host's
 * small pages (linux/garden.config): 0.40 to 0.44 MiB measured for
 * each of 200 cells that wait, tests/cells' leaves
 * (docs/measurements/gc-sections.md), and 1.2 for a small program in the
 * app language that ran, its binary linked whole then. Of a cell that
 * waits: its slot's part of a chunk, 142 KiB; and the rest the kernel's,
 * in that KVM measurement for the VM, vCPU and tables, and the pages
 * of its RAM that it touched, its binary among them. The megabyte stands
 * between the cell that waits and the small program, and BEDROCK_CELL_BINARY of
 * a binary, half of it, is in it. The first nine slots, a line's eight and
 * init's, were
 * counted as 7 MiB while the host backed their RAM with huge pages
 * throughout (docs/measurements/cell-ram-small-pages.md).
 *
 * With it a start asks for what a binary has past the part that is in
 * the number, by the block, which Bedrock itself writes into the RAM, and for
 * the pages of the heap's block 0 the block pool will hold, which the
 * cell's runtime reads before its main and takes no refusal of
 * (cell/heap.c); the heap's later blocks are loaded at their first
 * access, which evicts a clean block when the machine is short.
 *
 * What a cell's RAM takes past its first block Bedrock is asked for and
 * promises whole (bedrock/room.h): at its start, the blocks the binary's word
 * names, .bss and the pool's first 512 KiB (cell/sys.h, SYS_BINARY_RAM),
 * and each block of its data stacks' pool after that at its first touch
 * (bedrock/cell.c, ram_access). Both are charged to its slot's share, whose
 * limit is what its start gave and no number of Bedrock's (boot_limits_set,
 * root_admit): init's the machine's room at startup, a root's what its
 * CELL_SPAWN named or its spawner's own, which init decides.
 * A start that the share or the room does not hold is SYS_E_FULL; a block
 * is refused to the cell, which ends with its stack's line and its fault
 * record, and the run goes on. What a cell touches of its first
 * blocks and its boot state past its count is not asked: up to about
 * 2.2 MiB a cell, and what Bedrock keeps free
 * (bedrock/room.c, ROOM_KEPT) is what there is for it.
 *
 * Beside the memory, a limit of slots, decided once, at startup
 * (cells_limit_set): what the descriptors allow, and never more than
 * SYS_CELL_INDEX_LIMIT. A cell holds three descriptors in Bedrock: its pidfd, its seccomp
 * listener and the eventfd that interrupts its runner (the seal's pipe end is closed before the
 * listener is taken, bedrock/task.c). Bedrock raises its limit of open descriptors to what every
 * index would need, which PID 1 may, and takes what it is given where it may not (a process on a
 * Pi: the hard limit). BEDROCK_FDS_OWN, 64, is more than twice Bedrock's own: the console's three,
 * the shared memory file, the store, the epoll and its timers, the display, eight input devices, a
 * script, three ports, the UDP socket, the time's, /proc/meminfo, /proc/zoneinfo,
 * /proc/self/pagemap, and the two or three a file read holds for a moment. Never below
 * BEDROCK_LINE_BINARIES_MAX, what a line may boot. The kernel's table of those descriptors Bedrock
 * has grown once, at startup (descriptors_table), so that no start waits for it. cells=<n> on
 * Bedrock's line sets the limit instead, from the slots the line boots (its binaries, or init's and
 * every one below it) to SYS_CELL_INDEX_LIMIT: for a test that wants a tree to stop at a number. It
 * is a cap and nothing else: the memory is asked at every start whatever the limit says. */
#define BEDROCK_CELL_BINARY (SYS_U64(512) << 10)
#define BEDROCK_FDS_OWN     64
#define BEDROCK_FDS_CELL    3

static uint32_t    cells_limit;         /* the slots the table may have */
static const char* cells_limit_from;    /* which limit it is, for the line at startup */
static uint64_t    cells_limit_refused; /* the starts that needed one more */

/* Bedrock's limit of open descriptors raised to what a cell at every index
 * needs, or to the hard limit where the kernel refuses more: what it is
 * afterwards. prlimit64(2): the soft limit may rise to the hard one for
 * anyone; the hard one rises with CAP_SYS_RESOURCE, up to fs.nr_open. */
static uint64_t descriptors_raise(void) {
    const uint64_t      want = BEDROCK_FDS_OWN + (uint64_t)BEDROCK_FDS_CELL * SYS_CELL_INDEX_LIMIT;
    struct linux_rlimit now;
    if (linux_prlimit(LINUX_RLIMIT_NOFILE, NULL, &now) < 0) {
        bedrock_die("prlimit64 of the descriptors failed");
    }
    if (now.cur >= want) {
        return now.cur;
    }
    struct linux_rlimit more = { .cur = want, .max = now.max > want ? now.max : want };
    if (linux_prlimit(LINUX_RLIMIT_NOFILE, &more, NULL) == 0) {
        return more.cur;
    }
    more.cur = now.max < want ? now.max : want; /* not PID 1's rights: what is given */
    more.max = now.max;
    if (linux_prlimit(LINUX_RLIMIT_NOFILE, &more, NULL) == 0) {
        return more.cur;
    }
    return now.cur; /* as it was */
}

/* The kernel's table of Bedrock's descriptors, grown here, once, to hold what
 * a run may come to, while Bedrock is one thread: before any slot's thread and
 * the flush thread (bedrock_main). The kernel keeps a process's descriptors in
 * a table of 64 that it doubles when a descriptor past its end is asked
 * for, and where the table is shared between threads it waits for an RCU
 * grace period before it does (Linux 7.3.3, fs/file.c: expand_files;
 * expand_fdtable, the synchronize_rcu under "files->count > 1";
 * alloc_fdtable, roundup_pow_of_two). For Bedrock that was a start of 9 to
 * 36 ms where another takes 2 or 3, under Bedrock's lock, at each cell whose
 * vCPU was descriptor 64, 128, 256, 512 or 1,024: the wait is in
 * the old backend opened it (docs/measurements/descriptor-table.md).
 * One thread waits for nothing, and a table is never made smaller: a
 * descriptor duplicated onto the highest number and closed leaves the
 * table that holds it (dup3(2); fs/file.c, ksys_dup3, which calls
 * expand_files).
 *
 * The highest number is the machine's memory to say, as the number of
 * cells is. A table is 8.25 bytes a descriptor, the file's pointer and
 * two bits, with a bit more for each 64, and a power of two of them: for
 * every index, 393,280 descriptors, it is 524,288 and 4.25 MiB of the
 * kernel's, measured, eight cells that wait. So it is sized for the slots
 * the machine could come to: its room now, before any cell, over
 * BEDROCK_SLOT_LEAST, 128 KiB, which is less than a slot's part of Bedrock's own
 * table, 142 KiB, and a quarter of what a slot holds of the machine for
 * the run once a cell has been in it, about 0.5 MiB ("The cells' limit"
 * above); and no more than the limit of slots, nor than the descriptors
 * Bedrock may open (fds, descriptors_raise's). On 2,048 MiB that is about
 * 14,300 slots and a table of 65,536, 512 KiB, on a machine whose room
 * is 4,100 to 4,500 cells that wait, by its size over 0.40 to 0.44 MiB.
 * A run that came past it all the same would have its table grown by the
 * kernel as before, with the wait: slower once, and nothing else.
 *
 * At every startup, a restart's too: an execve keeps the table or makes
 * one that fits the descriptors open across it (kernel/fork.c,
 * unshare_files; fs/file.c, dup_fd), and the life after it is one thread
 * again. Before any cell: nothing is open at BEDROCK_FDS_OWN or above then, so
 * the number duplicated onto is nobody's, which the close before it
 * checks, since dup3 would close a descriptor that was there. And before
 * any slot: a slot in use has a thread or is about to (bedrock_main,
 * slot_thread), and with a second thread this would wait as a start did,
 * once, and save nothing if it came after the cells. */
#define BEDROCK_SLOT_LEAST (SYS_U64(128) << 10)

static void descriptors_table(uint64_t fds) {
    if (bedrock_cell_count != 0) {
        bedrock_die("bug: the table of Bedrock's descriptors sized after a slot was made");
    }
    uint64_t slots = room_now() / BEDROCK_SLOT_LEAST;
    if (slots > cells_limit) {
        slots = cells_limit;
    }
    uint64_t want = BEDROCK_FDS_OWN + BEDROCK_FDS_CELL * slots;
    if (want > fds) {
        want = fds; /* dup3 refuses a number at or past the limit */
    }
    if (want <= BEDROCK_FDS_OWN) {
        return; /* Bedrock's own: the 64 every process has a table for */
    }
    int64_t high = (int64_t)want - 1;
    if (linux_close(high) != -LINUX_EBADF) {
        bedrock_die(
            "bug: the table of Bedrock's descriptors sized with a descriptor that high open");
    }
    if (linux_dup3(BEDROCK_STDERR, high, 0) != high || linux_close(high) < 0) {
        bedrock_die("the host refused the table of Bedrock's descriptors its size (dup3, close)");
    }
}

/* The limit from the machine: what the descriptors allow, fds of them, no
 * more than every index and no less than a line's. *from says which of
 * the three it is, for the line at startup. */
static uint32_t cells_limit_machine(uint64_t fds, const char** from) {
    uint64_t n = fds <= BEDROCK_FDS_OWN ? 0 : (fds - BEDROCK_FDS_OWN) / BEDROCK_FDS_CELL;
    *from = "by the descriptors Bedrock may open";
    if (n >= SYS_CELL_INDEX_LIMIT) {
        n = SYS_CELL_INDEX_LIMIT;
        *from = "every index there is";
    }
    if (n < BEDROCK_LINE_BINARIES_MAX) {
        n = BEDROCK_LINE_BINARIES_MAX;
        *from = "a line's";
    }
    return (uint32_t)n;
}

/* The limit, once, before any cell: cells=<n>, or the machine's, and which
 * it is, for the line boot_limits_set prints.
 * line_slots are the slots the boot makes whatever the limit. */
static void cells_limit_set(const char** envp, uint32_t line_slots) {
    const char* word = env_value(envp, "cells=");
    const char* from = "from cells=";
    uint64_t    fds = descriptors_raise(); /* with cells= too: the host refuses what it has not */
    if (word == NULL) {
        cells_limit = cells_limit_machine(fds, &from);
    } else {
        uint64_t n = parse_u64(word, "cells=");
        if (n == 0 || n < line_slots || n > SYS_CELL_INDEX_LIMIT) {
            bedrock_die(
                "cells=: from the slots the line boots, its binaries or init's and those below it, "
                "to "
                "SYS_CELL_INDEX_LIMIT");
        }
        cells_limit = (uint32_t)n;
    }
    if (cells_limit < line_slots || cells_limit > SYS_CELL_INDEX_LIMIT) {
        bedrock_die("bug: a limit of cells below the line's slots, or past every index");
    }
    descriptors_table(fds);
    cell_ram_check();
    cells_limit_from = from;
}

/* What a cell Bedrock boots may hold, in blocks (struct share, limit), set once
 * before any cell: init's share, the machine's room now, which init hands
 * out as it starts the others; on a line without init, a cell's the
 * n-th of it that cellshare=<n> names, or the whole room without the
 * word, since no init is there to decide (run.sh writes it, docs/running.md).
 * Bedrock holds no fraction of its own: one program whose RAM runs away, or
 * that makes objects or cells without end, is bounded by what its start
 * gave it. */
static uint32_t room_blocks; /* the machine's room at startup: init's limit */
static uint32_t line_limit;  /* a cell's on a line without init */

/* And the line that says both, with what the machine's memory holds now:
 * "Bedrock: cells: the machine's memory holds about 1770 more at 1 MiB a cell;
 * at most 131072 at once, every index there is; init's share of memory
 * 1770 MiB, for its cells, their RAM past the first 2 MiB and their
 * objects", or "a cell's share of memory 884 MiB" on a line without init.
 * About: the number is the room there is now over BEDROCK_CELL_RAM, what a
 * start asks for, and each start asks again. */
static void boot_limits_set(const char** envp, bool with_init) {
    uint64_t room = room_boot_limit();
    if (room / SYS_BLOCK_SIZE == 0 || room / SYS_BLOCK_SIZE > UINT32_MAX) {
        bedrock_die("the machine's room is not a count of blocks a share's limit holds");
    }
    room_blocks = (uint32_t)(room / SYS_BLOCK_SIZE);
    const char* part = env_value(envp, "cellshare=");
    if (part != NULL && with_init) {
        bedrock_die("cellshare=: a line with init, which gives each start its share");
    }
    uint64_t n = part != NULL ? parse_u64(part, "cellshare=") : 1;
    if (n == 0 || n > room_blocks) {
        bedrock_die(
            "cellshare=: the part of the machine a cell of the line holds, 1 to its blocks");
    }
    line_limit = (uint32_t)(room_blocks / n);
    print_str(BEDROCK_STDERR, "bedrock: cells: the machine's memory holds about ");
    print_u64(BEDROCK_STDERR, room / BEDROCK_CELL_RAM);
    print_str(BEDROCK_STDERR, " more at ");
    print_u64(BEDROCK_STDERR, BEDROCK_CELL_RAM >> 20);
    print_str(BEDROCK_STDERR, " MiB a cell; at most ");
    print_u64(BEDROCK_STDERR, cells_limit);
    print_str(BEDROCK_STDERR, " at once, ");
    print_str(BEDROCK_STDERR, cells_limit_from);
    print_str(
        BEDROCK_STDERR, with_init ? "; init's share of memory " : "; a cell's share of memory ");
    print_u64(
        BEDROCK_STDERR, (uint64_t)(with_init ? room_blocks : line_limit) * (SYS_BLOCK_SIZE >> 20));
    print_str(
        BEDROCK_STDERR,
        " MiB, for its cells, their RAM past the first " CELL_RAM_HEAD " and their objects\n");
}

/* Does the machine hold one more cell of the binary named, binary_size
 * bytes, now, and does share, the slot's that will be
 * charged for it (NULL: one that holds none yet), and the chain it will
 * hang from, above and up (bedrock/cell.h, cell_ram_start_room), hold the
 * binary's blocks of RAM past the first? 0, or SYS_E_FULL, counted
 * (bedrock/room.h): asked
 * at every start once its slot is chosen, before anything is made for it.
 * What a cell that does little costs, BEDROCK_CELL_RAM, with BEDROCK_CELL_BINARY of
 * a binary in it. What a larger binary has past
 * that in its first block is asked for with it, by the block, since
 * Bedrock writes it into the cell's RAM right after (bedrock/cell.c,
 * cell_prepare): what the binary does not share, its shared pages being
 * its object's, which every cell of it maps (cell/sys.h,
 * SYS_BINARY_SHARED). The blocks past that one that the binary's word names,
 * its .bss and the rest of the binary, as the caller read it once
 * (bedrock/cell.h, cell_binary_blocks), promised whole (bedrock/cell.c,
 * cell_ram_start_room). And the heap's block 0, which the runtime reads
 * before the cell's main (bedrock/space.h, space_heap_fresh). */
static int64_t start_memory(
    int64_t             heap_space,
    uint32_t            binary_object,
    uint64_t            binary_size,
    uint32_t            blocks,
    const struct share* share,
    const struct share* above,
    uint32_t            limit,
    uint64_t            startup_charge,
    uint64_t*           retry) {
    uint64_t head = (uint64_t)SYS_RAM_START_LEAST * SYS_BLOCK_SIZE;
    uint64_t in_head = binary_size < head ? binary_size : head; /* past it, promised below */
    uint64_t shared = cell_binary_shared(binary_object, binary_size);
    in_head -= shared < in_head ? shared : in_head; /* what Bedrock copies there */
    uint64_t more = 0;
    if (in_head > BEDROCK_CELL_BINARY) {
        more = (in_head - BEDROCK_CELL_BINARY + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1);
    }
    uint64_t promised;
    int64_t  r = cell_ram_start_room(blocks, share, above, limit, startup_charge, &promised);
    if (r < 0) {
        return r;
    }
    return room_try(
               BEDROCK_CELL_RAM + more + promised + space_heap_fresh(heap_space), ROOM_CELL, retry)
             ? 0
             : SYS_E_FULL;
}

/* Among the reports at the end of a run, when it says something: more
 * cells lived at once than a line boots, or the limit refused a start.
 * The starts the machine's memory refused are room_report's. */
static void cells_report(void) {
    if (cells_limit_refused == 0 && cells_live_most <= BEDROCK_LINE_BINARIES_MAX) {
        return;
    }
    print_str(BEDROCK_STDERR, "bedrock: cells: ");
    print_u64(BEDROCK_STDERR, cells_live_most);
    print_str(BEDROCK_STDERR, " at once at the most, of the ");
    print_u64(BEDROCK_STDERR, cells_limit);
    print_str(BEDROCK_STDERR, " there may be; ");
    print_u64(BEDROCK_STDERR, cells_limit_refused);
    print_str(BEDROCK_STDERR, " starts refused for that limit\n");
}

/* The slots of the line's binaries under init (boot_first), each kept for
 * the CELL_SPAWN that names it: a load or a CELL_FORK while init wires the line
 * would otherwise take a slot whose binary init has not started yet. They
 * are below init's. */
static uint8_t reserved[BEDROCK_INIT_SLOT];

static int slot_reserved(uint32_t index) {
    return index < BEDROCK_INIT_SLOT && reserved[index];
}

/* A new root must not inherit the charges for live descendants or
 * retained Memory, queues and objects (SYS_MEMORY_SIZE_MAX). A spawned
 * cell can use such a slot because it uses its spawner's share.
 * One entry does not hold a slot: a root's own Cell object is of its
 * share (bedrock_cell_spawn) and its starter's to drop, after it has heard
 * the end, and a slot that waited for that would not be the next
 * root's, as cell/sys.h says the lowest free one is. That entry is the
 * next root's to have beside (slot_share_room). */
static bool slot_share_held(uint32_t i) {
    const struct share* share = &bedrock_cell(i)->share;
    return share->cells != 0 || share->bytes != 0 || share->queues != 0 || share->objects > 1
        || share->below != 0;
}

/* Whether slot i's share, at the limit a root's spawn names, has room
 * beside what it holds still for the root and what comes with it: what
 * start_memory then asks of it (bedrock/cell.c, cell_ram_start_room). No
 * overflow: blocks is a cell's RAM at the most, charge a blob table and
 * objects. */
static bool slot_share_room(uint32_t i, uint32_t blocks, uint32_t limit, uint64_t charge) {
    uint32_t past = blocks > SYS_RAM_START_LEAST ? blocks - SYS_RAM_START_LEAST : 0;
    uint64_t need = (uint64_t)past * SYS_BLOCK_SIZE + BEDROCK_CELL_RAM + charge;
    uint64_t most = (uint64_t)limit * SYS_BLOCK_SIZE;
    return need <= most && share_held(&bedrock_cell(i)->share) <= most - need;
}

/* The objects that come to a root's slot with the cell: its Cell object
 * (bedrock_cell_spawn), a blob table charged to a slot, the starter's or that of a cell started
 * with it that has ended, and the objects bound to it (bedrock/cap.h, object_bind), on no share yet
 * or on that ended cell's slot, and the heap and store where the starter paid for them, whose
 * charge follows them (bedrock/mailbox.c, cell_cap_move). None of them is on the slot the start
 * takes already: a slot whose share holds the table's bytes is passed over (slot_share_held). */
static uint32_t start_objects(uint32_t assets, const struct cap* heap, const struct cap* store) {
    uint32_t objects = 1 + (uint32_t)heap->charged + (uint32_t)store->charged;
    if (cell_asset_charged(assets) != NULL) {
        uint32_t payer;
        objects += 1 + object_bound_count(assets - 1, &payer);
    }
    return objects;
}

uint64_t bedrock_root_charge(const struct cell_spawn* d) {
    /* A prepared Image keeps its bindings and their charge across starts.
     * A raw boot root with a fixture scope still gets its own grants. */
    uint32_t             assets = d->entry.program ? 0 : d->entry.assets;
    const struct object* bundle = cell_asset_charged(assets);
    return (bundle ? object_memory_charge(bundle) : 0)
         + objects_charge(start_objects(assets, d->heap, d->store));
}

/* A started cell's blob table and the objects bound to it, those of
 * start_objects: its slot's from here on. */
static void start_adopt_assets(struct cell* c, uint32_t assets) {
    struct object* bundle = cell_asset_charged(assets);
    if (bundle == NULL) {
        return;
    }
    object_adopt_memory(bundle, &bedrock_cell(bundle->owner)->share, c->index, &c->share);
    uint32_t payer;
    if (object_bound_count(assets - 1, &payer) != 0) {
        struct share* from = payer == OBJECT_OWNER_BEDROCK ? NULL : &bedrock_cell(payer)->share;
        object_bound_adopt(assets - 1, from, c->index, &c->share);
    }
}

/* The index of a slot for a cell at run time: the lowest one a cell left,
 * or the next never used; for a root, of blocks and charge in a share of
 * limit, not one whose share holds live cells or objects
 * past one entry (slot_share_held) or lacks room for it
 * (slot_share_room), so that a root goes where it fits; SYS_E_FULL when
 * every slot of the table runs a cell or keeps one whose EXITED init's
 * queue has no room for yet ("The exits owed to init" below), which is
 * done and not free. The lowest: cell/sys.h says so of SYS_CELL_ANY, and
 * a cell's index is what a person types and a transcript shows. A slot
 * is nobody's once its cell is gone:
 * the Display's and the Input's holders follow their capabilities, the
 * replicator's mark goes with it, and init, whose slot it could not be,
 * ends the run when it ends. A walk of the slots in use, a state read at
 * each: about 15 ns a slot with nothing of it cached, on the Mac, 7 us
 * beside 500 slots and 75 us beside 5,000, of the 3 ms a start takes
 * (docs/measurements/cells-table.md): no list of the free slots before a
 * start is that much cheaper. */
static int64_t free_slot(bool root, uint32_t blocks, uint32_t limit, uint64_t charge) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots; one a cell left */
        if (bedrock_cell(i)->state != CELL_FREE || slot_reserved(i)) {
            continue;
        }
        if (!root || (!slot_share_held(i) && slot_share_room(i, blocks, limit, charge))) {
            return (int64_t)i;
        }
    }
    if (bedrock_cell_count >= cells_limit) {
        cells_limit_refused++;
        return SYS_E_FULL;
    }
    return (int64_t)bedrock_cell_count; /* a slot never used */
}

/* The index a root's CELL_SPAWN names when a cell may start there: a slot in use
 * that is free, or the next never used, SYS_E_FULL when that is one more
 * than the limit or a free slot whose share is held still
 * (slot_share_held); SYS_E_INVALID otherwise. */
static int64_t named_slot(uint64_t index) {
    if (index < bedrock_cell_count) {
        if (bedrock_cell(index)->state != CELL_FREE) {
            return SYS_E_INVALID;
        }
        return slot_share_held((uint32_t)index) ? SYS_E_FULL : (int64_t)index;
    }
    if (index != bedrock_cell_count || index >= SYS_CELL_INDEX_LIMIT) {
        return SYS_E_INVALID;
    }
    if (bedrock_cell_count >= cells_limit) {
        cells_limit_refused++;
        return SYS_E_FULL;
    }
    return (int64_t)index;
}

/* The slot index, which free_slot or named_slot chose: one in use, or the
 * next never used, made, its chunk of the table first, which the host may
 * refuse: SYS_E_FULL, counted (bedrock/cell.h, cell_table_refused), with
 * nothing made. */
static int64_t slot_at(uint32_t index, struct cell** c) {
    if (index < bedrock_cell_count) {
        *c = bedrock_cell(index);
        return 0;
    }
    if (index != bedrock_cell_count) {
        bedrock_die("bug: a start into a slot past the next one never used");
    }
    int64_t r = chunk_make(index);
    if (r < 0) {
        return cell_table_refused("mmap of a chunk of the cells' table", r);
    }
    *c = slot_make(index);
    return 0;
}

/* The slot's thread, made at the first start into the slot and before
 * anything of the cell is: on a free slot it sleeps (bedrock/cell.c,
 * cell_step), so a start the host refuses after this leaves nothing of
 * the thread's to take back, and one it refuses here, SYS_E_FULL, has
 * made nothing. A slot never used (free_slot, named_slot) is counted from
 * here: it has a thread, and slot_make does not make it again. A new
 * thread gets its policy here, not from the cell that started it: a
 * thread inherits the policy of the one that makes it. */
static int64_t slot_thread(struct cell* c) {
    if (c != bedrock_cell_slot(c->index) || c->index > bedrock_cell_count) {
        bedrock_die("bug: a cell to start that is not in its slot, or past the next one");
    }
    if (c->state != CELL_FREE) {
        bedrock_die("bug: a thread for a slot that is not free");
    }
    if (c->has_thread) {
        return 0;
    }
    int64_t r = cell_thread_start(c);
    if (r < 0) {
        return r;
    }
    thread_policy_apply(c); /* a thread just made: no hold of its own to step back from */
    if (c->index == bedrock_cell_count) {
        bedrock_cell_count++;
    }
    return 0;
}

/* The slot's cell runs: its thread, which slot_thread made at this start
 * or an earlier one, finds a cell to run. */
static void slot_run(struct cell* c) {
    if (c != bedrock_cell(c->index) || !c->has_thread || c->state != CELL_RUNNABLE) {
        bedrock_die("bug: a cell to run that is not in its slot, has no thread or cannot run");
    }
    cell_wake(c);
}

/* The name is for the console. A start on the bare line also has a slot. */
static bool store_writer_refuses(
    int64_t            object,
    const struct cell* starter,
    const struct cap*  incoming,
    int64_t            slot,
    const char*        name) {
    int64_t holder;
    if (object < 0 || !space_has_writer((uint32_t)object, starter, incoming, &holder))
        return false;
    print_str(BEDROCK_STDERR, "bedrock: ");
    if (slot >= 0) {
        print_str(BEDROCK_STDERR, "cell ");
        print_u64(BEDROCK_STDERR, (uint64_t)slot);
        print_str(BEDROCK_STDERR, ": ");
    }
    print_str(BEDROCK_STDERR, name);
    if (holder >= 0) {
        print_str(BEDROCK_STDERR, ": not started: cell ");
        print_u64(BEDROCK_STDERR, (uint64_t)holder);
        print_str(BEDROCK_STDERR, " holds its store with WRITE");
    } else {
        print_str(BEDROCK_STDERR, ": not started: its store's capability with WRITE is held");
    }
    print_str(
        BEDROCK_STDERR,
        ", and its program keeps persistent roots, so that the store has one writer "
        "(docs/kv.md 5)\n");
    return true;
}

/* A spawned cell's name into name (docs/mailbox.md 6): without a word,
 * "<parent>#<entry>", which names nothing but the cell in lines; with
 * one, "<parent>.<word>", which names its store. 0, or SYS_E_INVALID when
 * it does not fit SYS_BOOT_PATH_MAX with its NUL. */
static int64_t spawn_name(const struct cell* parent, uint64_t entry, const char* word, char* name) {
    char     tail[SYS_SPAWN_WORD_MAX + 1]; /* "#" and the digits, or "." and the word */
    uint64_t t = 0;
    if (word != NULL) {
        tail[t++] = '.';
        while (word[t - 1] != 0) { /* Bound: its op checked the NUL within the word */
            tail[t] = word[t - 1];
            t++;
        }
    } else {
        char     digits[20];
        uint64_t d = sizeof digits;
        uint64_t v = entry;
        do { /* Bound: 20 digits */
            digits[--d] = (char)('0' + v % 10);
            v /= 10;
        } while (v != 0);
        tail[t++] = '#';
        while (d < sizeof digits) { /* Bound: the digits */
            tail[t++] = digits[d++];
        }
    }
    uint64_t n = 0;
    while (parent->path[n] != 0) { /* Bound: a path that fit its own buffer */
        name[n] = parent->path[n];
        n++;
    }
    if (n + t + 1 > SYS_BOOT_PATH_MAX) {
        return SYS_E_INVALID;
    }
    for (uint64_t i = 0; i < t; i++) { /* Bound: the tail */
        name[n++] = tail[i];
    }
    name[n] = 0;
    return 0;
}

/* Whether a cell spawned with a word that runs or waits holds the table,
 * the one writer of it (docs/mailbox.md 6): a walk of the slots in use,
 * as free_slot's, the table's id compared at each named one. A name is
 * the table's: the chain of words from a started cell that Bedrock's lines
 * write as "<spawner>.<word>" (bedrock/space.c, space_table_id). A cell's name
 * is free where it ends, since cell_finish marks it done before it drops
 * its capabilities: the CLOSED of a Channel it held comes after. */
bool table_live(const uint64_t table[2]) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots */
        const struct cell* c = bedrock_cell(i);
        if (cell_live(c) && c->named && c->table[0] == table[0] && c->table[1] == table[1]) {
            return true;
        }
    }
    return false;
}

/* Select the printed name, descendant key and spaces before allocating a
 * slot or moving attachments. Only one named cell can hold each table. */
static int64_t spawn_check(
    struct cell*       parent,
    struct cell_entry  entry,
    const char*        program,
    const char*        word,
    char*              name,
    uint64_t           id[2],
    const uint64_t**   table,
    struct spawn_data* data) {
    *table = NULL;
    if (word != NULL && parent->unnamed) {
        return SYS_E_INVALID;
    }
    int64_t r = spawn_name(parent, entry.index, word, name);
    if (r < 0) {
        return r;
    }
    if (word != NULL) {
        space_table_id(parent->named ? parent->table : parent->spawn_root, word, id);
        *table = id;
    }
    r = space_spawn_check(parent, *table, program, entry.one_writer, data);
    if (r == 0 && *table && entry.one_writer && data->store.index >= 0
        && store_writer_refuses(
            object_find_space((uint32_t)data->store.index), NULL, NULL, -1, name))
        return SYS_E_BUSY;
    return r;
}

/* A spawned cell's heap, its binary's, and its store, its table or its
 * binary's, READ alone when the binary's store has one writer, into its boot
 * info. The child is already charged to the share that admitted these objects. */
static void spawn_spaces(
    struct cell*       c,
    const struct cell* parent,
    const uint64_t*    table,
    struct cell_entry  entry,
    const char*        program,
    struct spawn_data* data) {
    c->unnamed = table == NULL;
    c->named = table != NULL;
    c->one_writer = entry.one_writer; /* its binary's, read at the started cell's start */
    if (table)
        memcpy(c->table, table, sizeof c->table);
    space_spawn(c, parent, data, program);
    cell_set_entry(c, entry.index);
    if (parent->discard) {
        cell_set_discard(c); /* the program's development start, its cells' too */
    }
}

static void program_heap_name(
    const struct cell* parent,
    const char*        word,
    const uint8_t      code[32],
    char               program_heap[SYS_BOOT_PATH_MAX]) {
    /* A separate binary never inherits a writable parent heap or its
     * default store. Derive an internal label from this parent, word
     * and code hash. No user label from init contains '#'. */
    uint64_t key[2];
    space_table_id(parent->named ? parent->table : parent->spawn_root, word ? word : "#", key);
    struct sha256 digest;
    uint8_t       hash[SHA256_SIZE];
    sha256_init(&digest);
    sha256_update(&digest, key, sizeof key);
    sha256_update(&digest, code, 32);
    sha256_final(&digest, hash);
    program_heap[0] = '#';
    for (uint32_t i = 0; i < sizeof hash; i++) {
        static const char hex[] = "0123456789abcdef";
        program_heap[1 + i * 2] = hex[hash[i] >> 4];
        program_heap[2 + i * 2] = hex[hash[i] & 15];
    }
    program_heap[1 + 2 * sizeof hash] = 0;
}

/* What admission settled of a new cell before a slot is made for it:
 * what it is called, the slot, the image, and the share and limit its
 * first memory is held against; then a root's, and a child's. */
struct admitted {
    char                name[SYS_BOOT_PATH_MAX];
    int64_t             index;
    uint32_t            binary;
    uint64_t            size;
    uint32_t            blocks;
    int64_t             heap_space;
    const struct share* share; /* NULL for a root in a slot never used */
    const struct share* above; /* what share hangs from once the cell runs */
    uint32_t            limit;
    uint64_t            charge; /* what comes to the share with the cell, beside its RAM */
    struct cell_entry   entry;
    uint32_t            binary_flags; /* a root's */
    uint64_t            id[2];        /* a child's */
    const uint64_t*     table;
    char                program_heap[SYS_BOOT_PATH_MAX];
    const char*         program;
    struct spawn_data   data;
};

/* A root's own checks, in the order a refusal is cheapest: the one
 * replicator, the binary's size, its spaces, the one writer of its store,
 * its slot, and room in the slot's share for the objects that come with
 * it (start_objects). Nothing is made or moved. */
static int64_t root_admit(struct cell* parent, const struct cell_spawn* d, struct admitted* a) {
    const struct sys_cell_spawn* s = d->root;
    if ((s->flags & SYS_CELL_REPLICATOR) != 0 && cell_live(bedrock_replicator_cell)) {
        return SYS_E_INVALID; /* one replicator: the exclusion rule names one cell */
    }
    /* Size RAM and check the store reservation before allocating a slot.
     * cell_prepare rechecks the reservation on the private image. */
    a->blocks = cell_root_blocks(d, &a->binary_flags);
    if (a->blocks == 0) {
        return SYS_E_INVALID; /* before the host is asked for anything */
    }
    int64_t r = space_start_check(d->heap->object, d->store->object, s->name);
    if (r < 0) {
        return r;
    }
    if ((a->binary_flags & SYS_BINARY_ONE_WRITER)
        && store_writer_refuses(d->store->object, parent, d->store, -1, s->name))
    {
        return SYS_E_BUSY;
    }
    /* Its share of RAM: what the spawn names, for the cell and every cell
     * spawned under it, or its spawner's own limit (cell/sys.h, struct
     * sys_cell_spawn): init decides what a start that names none gets. A
     * root's share hangs from no other: the machine's room bounds what the
     * roots hold together, where init's share, a snapshot of the room
     * counted more strictly, refused before the room did
     * (docs/measurements/share-nesting.md). */
    a->above = NULL;
    a->limit = s->ram_share != 0
                 ? (uint32_t)(s->ram_share / SYS_BLOCK_SIZE)
                 : cell_ram_limit(cell_share(parent));
    a->charge = bedrock_root_charge(d);
    a->index = s->slot == SYS_CELL_ANY
                 ? free_slot(true, a->blocks, a->limit, a->charge)
                 : named_slot(s->slot);
    if (a->index < 0) {
        return a->index;
    }
    /* The slot's share: what cells it started or spawned still hold, if
     * the slot was made before; a cell started in it begins there. */
    a->share =
        (uint32_t)a->index < bedrock_cell_count ? &bedrock_cell((uint32_t)a->index)->share : NULL;
    if (!objects_room(NULL, 1)) {
        return SYS_E_FULL; /* no entry for its Cell object */
    }
    a->heap_space = object_at(d->heap->object)->space;
    a->binary = d->binary;
    a->size = s->size;
    a->entry = d->entry;
    a->entry.one_writer = !!a->binary_flags;
    memcpy(a->name, s->name, sizeof a->name);
    return 0;
}

/* A child's own checks: its name, table and spaces, and a slot. The image
 * is the catalog's or the parent's: the blocks the parent's start read of
 * the binary's word, not the word now, which a cell holding the binary
 * with WRITE may have changed. Its memory is held against the parent's
 * share. Nothing is made or moved. */
static int64_t child_admit(struct cell* parent, const struct cell_spawn* d, struct admitted* a) {
    const struct program_binary* p = d->entry.program;
    a->program = NULL;
    if (p) {
        program_heap_name(parent, d->word, p->interface.key.code, a->program_heap);
        a->program = a->program_heap;
    }
    int64_t r = spawn_check(
        parent, d->entry, a->program, d->word, a->name, a->id, &a->table, &a->data);
    if (r < 0) {
        return r;
    }
    a->index = free_slot(false, 0, 0, 0);
    if (a->index < 0) {
        return a->index;
    }
    a->blocks = p ? p->blocks : parent->ram_start;
    a->binary = p ? p->object : parent->binary_object;
    a->size = p ? p->size : parent->binary_size;
    a->heap_space = a->data.heap.index;
    a->share = cell_share(parent);
    a->above = a->share->parent; /* its spawner's share is checked as its own */
    a->limit = cell_ram_limit(cell_share(parent));
    /* With the cell, what the spawn makes on its spawner's share: its
     * Cell object, and a Space capability for a heap and a store the
     * spawn opens (bedrock/space.c, spawn_room), the most of them counted. */
    a->charge = objects_charge(3);
    /* Decision 10 of docs/mailbox.md 13: the binary's Memory object, its
     * shared pages mapped and the rest copied, kept per cell; no file is
     * read twice. */
    a->entry = d->entry;
    a->entry.assets = p ? p->assets : parent->assets;
    return 0;
}

/* A root's own in its slot, past the last call the host can refuse, so
 * that a spawn that came to nothing leaves the slot as it found it: its
 * share's limit, this spawn's whatever one before it in the slot named,
 * and this cell's and its children's alone, since a root passes over a
 * slot whose share a live cell is still charged to (slot_share_held);
 * nothing reads the limit between start_memory, which was given this
 * spawn's, and the cell's first touch (cell_ram_limit). The share hangs
 * from no other (root_admit). Then its blob table, its descendants' key,
 * its heap and store, which move, and what its flags say. */
static void root_install(
    struct cell* parent, struct cell* c, const struct cell_spawn* d, const struct admitted* a) {
    const struct sys_cell_spawn* s = d->root;
    share_limit_set(&c->share, a->limit);
    if (!d->entry.program)
        start_adopt_assets(c, d->entry.assets);
    _Static_assert(CAP_STEP > 5, "a fresh table holds resources, both spaces and both endpoints");
    memcpy(c->spawn_root, s->spawn_root, sizeof c->spawn_root);
    space_start_move(parent, c, d->heap, d->store);
    if (c->index < BEDROCK_INIT_SLOT) {
        reserved[c->index] = 0; /* named or not: the slot is a cell's now */
    }
    c->client = (s->flags & SYS_CELL_CLIENT) != 0;
    c->group = (s->flags & SYS_CELL_GROUP) != 0;
    c->one_writer = (a->binary_flags & SYS_BINARY_ONE_WRITER) != 0;
    if ((s->flags & SYS_CELL_DISCARD) != 0) {
        cell_set_discard(c);
    }
    if ((s->flags & SYS_CELL_REPLICATOR) != 0) {
        bedrock_replicator_cell = c;
    }
}

/* A child's own in its slot. One share for a cell and all it spawns
 * (cell/sys.h, SYS_MEMORY_SIZE_MAX): the spawner's, which is its own
 * spawner's, and so the share of the root. cell_prepare gave the cell its
 * slot's. Then its spaces, the store it reads names through, and a
 * function's first message. */
static void child_install(
    struct cell* parent, struct cell* c, const struct cell_spawn* d, struct admitted* a) {
    /* live since cell_prepare: counted on its slot's */
    share_sub(charged_share(c), SHARE_CELLS, 1);
    cell_ram_recharge(c, charged_share(c), cell_share(parent));
    c->charged = parent->charged;
    share_add(charged_share(c), SHARE_CELLS, 1);
    spawn_spaces(c, parent, a->table, a->entry, a->program, &a->data);
    if (d->binding != CELL_NO_OBJECT) {
        cell_set_binding(c, d->binding);
    }
}

int64_t bedrock_cell_spawn(struct cell* parent, const struct cell_spawn* d) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell spawned without the lock");
    }
    struct admitted a;
    int64_t         r = d->root ? root_admit(parent, d, &a) : child_admit(parent, d, &a);
    if (r < 0) {
        return r;
    }
    r = start_memory(
        a.heap_space, a.binary, a.size, a.blocks, a.share, a.above, a.limit, a.charge, d->retry);
    if (r < 0) {
        return r;
    }
    struct cell* c;
    r = slot_at((uint32_t)a.index, &c);
    if (r < 0) {
        return r;
    }
    r = slot_thread(c);
    if (r < 0) {
        return r;
    }
    r = cell_prepare(c, c->index, a.binary, a.size, a.blocks, a.entry, a.name, parent);
    if (r < 0) {
        return r; /* the host refused: the slot is free, and nothing has moved */
    }
    if (c->charged != c->index || c->state != CELL_RUNNABLE) {
        bedrock_die("bug: a prepared cell that is not charged to its own slot, or not live");
    }
    if (d->root) {
        root_install(parent, c, d, &a);
    } else {
        child_install(parent, c, d, &a);
    }
    if (d->payload || (!d->root && !d->entry.program))
        cell_first_message(c, d->payload, d->size, d->caps, d->ncaps);
    if (d->boot != NULL) { /* checked by the op before anything moved */
        cell_set_boot_cap(c, cell_endpoint_enter(c, d->boot));
    }
    if (d->sync != NULL) {
        cell_set_sync(c, cell_endpoint_enter(c, d->sync));
    }
    int64_t object = object_create_cell(c->index, c->incarnation, c->charged, charged_share(c));
    if (object < 0) {
        bedrock_die("bug: an object counted free was not");
    }
    c->cell_object =
        (uint32_t)object; /* its READY and its end are told there (bedrock/mailbox.c) */
    slot_run(c);
    return object;
}

int64_t bedrock_cell_stop(uint64_t index) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell stopped without the lock");
    }
    if (index >= bedrock_cell_count) {
        return SYS_E_INVALID;
    }
    struct cell* c = bedrock_cell(index);
    if ((c->state != CELL_RUNNABLE && c->state != CELL_WAITING) || c->stopping
        || c == bedrock_init_cell)
    {
        return SYS_E_INVALID; /* init's end is the run's; init refuses its roles' stops */
    }
    c->stopping = 1;
    if (c->pause_parked) {
        bedrock_cell_park(c, false); /* it can act again: it is about to end */
    }
    if (c->state == CELL_WAITING) {
        /* Runnable from here, so that the deadlock rule (bedrock_cell_stopped)
         * counts a cell that is about to end as one that can still act
         * (Decision 15 of docs/mailbox.md 13): its thread wakes, sees the
         * flag at the top of its loop and ends it. A thread that is not
         * asleep but lent to the cell this one woke (docs/m3.md 2) is
         * interrupted while serving that cell instead, which cell_wake does,
         * and that cell runs on, on its own thread. */
        bedrock_cell_state_set(c, CELL_RUNNABLE);
        cell_wake(c);
    } else {
        /* Interrupt the task runner, on its own
         * thread or on the one it borrowed, which gives the cell back to
         * its own to be ended there (bedrock/cell.c, lend_turn). A paused
         * cell's thread may be asleep for the pause, where a signal does
         * not end its futex wait: woken too. */
        cell_kick(c);
        if (c->paused) {
            cell_wake(c);
        }
    }
    return 0;
}

static void exits_report(void);

/* The reports at the end of a run. */
static void reports(void) {
    cell_report();
    cells_report();
    room_report();
    exits_report();
    display_report();
    input_report();
    port_report();
    store_report();
    space_report();
    objects_report();
}

/* The run ends and the next life boots the boot space (docs/store.md,
 * "The boot space"): what a halt does, then the execve. */
static _Noreturn void restart(const char* why, bool panel) {
    if (!is_init) {
        bedrock_die("bug: a restart of Bedrock that is not PID 1");
    }
    if (!panel)
        reports();
    /* vzrun maps the ring's memory and writes there until it lets go of
     * it (bedrock/gpu.h): the next life's pool is on the same memory. */
    bool held = !panel && gpu_ring_made() && !gpu_ring_release();
    print_str(BEDROCK_STDERR, "bedrock: ");
    print_str(BEDROCK_STDERR, why);
    if (held) {
        print_str(
            BEDROCK_STDERR,
            ": the GPU ring may still be vzrun's: no restart, powering off; the next boot "
            "boots the boot space\n");
        (void)store_flush();
        bedrock_exit(0);
    }
    print_str(BEDROCK_STDERR, ": restarting\n");
    (void)store_flush();
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = bedrock_cell(i);
        if (c->vm_made) {
            vm_terminate(&c->vm);
        }
    }
    if (panel) {
        host_store_close_sd();
        port_stop_services();
    }
    boot_restart();
}

/* The board button and the gateway still restart into Pi OS. */
_Noreturn void bedrock_restart_panel(void) {
    if (!bedrock_locked() || !port_review)
        bedrock_die("operator: no installed desktop");
    restart("operator", true);
}

/* Init of a root ended: a boot from a current on trial that system= did
 * not choose, with a root in good to fall back to, restarts, which counts
 * an attempt; any other powers off, saying which. */
static _Noreturn void root_init_ended(int64_t code) {
    if (boot_root_restarts()) {
        restart("the root's init ended", port_review);
    }
    reports();
    print_str(BEDROCK_STDERR, "bedrock: init of ");
    boot_root_say();
    print_str(BEDROCK_STDERR, " ended: the run ends\n");
    bedrock_exit(code == 0 ? 0 : BEDROCK_EXIT_CELL_DEAD);
}

void bedrock_init_dead(void) {
    if (boot_root_slot() >= 0) {
        root_init_ended(BEDROCK_EXIT_CELL_DEAD);
    }
}

/* Init ended (docs/source.md 8): in a boot from the boot space, the run
 * ends with it whatever else lives (root_init_ended); in a test run, while
 * another cell lives, the run ends with it, as a dead cell's unless init
 * chose 0, and when it was the last, the run ends as any run whose cells
 * have all exited. */
static void init_ended(int64_t code) {
    /* No further restart of a line binary. A surviving child still
     * owns its reachable rows independently. */
    for (uint32_t i = 0; i < boot_count; i++) {
        if (!boot_binary[i].program)
            continue;
        program_release(boot_binary[i].program - 1, SYS_RIGHT_READ);
        uint32_t memory = boot_binary[i].object;
        object_release(memory, SYS_RIGHT_READ);
        if (object_unheld(memory))
            object_free(memory, NULL);
        boot_binary[i].program = 0;
    }
    if (boot_root_slot() >= 0) {
        root_init_ended(code);
    }
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        if (bedrock_cell(i) != bedrock_init_cell && cell_live(bedrock_cell(i))) {
            reports();
            print_str(BEDROCK_STDERR, "bedrock: init ended: the run ends\n");
            bedrock_exit(code == 0 ? 0 : BEDROCK_EXIT_CELL_DEAD);
        }
    }
    if (code == 0)
        boot_confirm_foundation();
}

/* ---- The exits owed to init ---------------------------------------------- */

/* A cell's end is an EXITED in init's boot queue (docs/m6.md 5). When the
 * queue has no room, init being that many ends behind, the EXITED is owed:
 * the cell stays in its slot, done, until the queue takes it. What the
 * message says is the slot's (exit_tell), so what bounds the owed is the
 * cells: no table and no limit of their own. They are a list through
 * struct cell in the order of the ends, oldest first, and while one is
 * owed every later end joins behind it, so that init hears the ends in
 * their order, each once.
 *
 * A slot is free in the hold of the lock that put its cell's EXITED in
 * init's queue: by the thread that ran the cell's last turn when the queue
 * had room (bedrock/cell.c, cell_ended), by bedrock_queue_left otherwise. A
 * start any earlier would overwrite the report still owed to init.
 * A start may find fewer free slots while exits are owed,
 * SYS_E_FULL as from any full table.
 *
 * Nothing is owed to an init that cannot hear: once its boot endpoint is
 * closed for receivers (docs/mailbox.md 2) an end is told to nobody, as in
 * the bare form, and what was owed goes with the queue's messages. Init's
 * own end is the run's in the same hold of the lock (init_ended, or the
 * "all cells exited" of bedrock_cell_stopped when it was the last cell), and a
 * INSTANCE_HALT is init's word, so what is owed then is owed to nobody; a cell
 * whose exit is owed neither runs nor waits, so the rules of
 * bedrock_cell_stopped count it as any cell that ended. exits_report says at
 * the end of a run whether any was owed, and how many init was never told. */
static struct cell* exits_owed_first;  /* the oldest end, NULL when none is owed */
static struct cell* exits_owed_last;   /* the newest, which the next one follows */
static uint32_t     exits_owed_now;    /* the cells in the list */
static uint32_t     exits_owed_most;   /* the most there were at once */
static uint64_t     exits_owed_total;  /* every end that was owed for a while */
static uint64_t     exits_owed_untold; /* those that went with a queue closed for receivers */

/* The list against the table, whose cells marked owed the caller counted
 * (cells_count_check): every cell of the list done and marked, the list
 * ending on its last, as long as the count says and as the table has
 * cells marked. */
static void exits_owed_check(uint32_t marked) {
    uint32_t           listed = 0;
    const struct cell* last = NULL;
    for (const struct cell* c = exits_owed_first; c != NULL; c = c->exit_next) {
        if (listed == bedrock_cell_count) { /* Bound: the slots */
            bedrock_die("bug: more exits owed to init than there are cells");
        }
        if (c->state != CELL_DONE || !c->exit_owed) {
            bedrock_die("bug: a cell among the exits owed to init that is not done, or not marked");
        }
        last = c;
        listed++;
    }
    if (last != exits_owed_last || listed != exits_owed_now || listed != marked) {
        bedrock_die("bug: the exits owed to init are not the cells marked owed");
    }
}

/* Among the reports at the end of a run, when an exit was owed in it: how
 * many were, the most at once, and how many of them never reached init's
 * queue: those still owed when the run ended, by an INSTANCE_HALT or as any run
 * ends, and those that went with a queue closed for receivers, init's own
 * end included. Of the owed alone: an end after init closed its endpoint
 * is told to nobody (bedrock_cell_exited) and counted nowhere. A run the
 * deadlock rule ends prints no reports (bedrock_cell_stopped), so not this. */
static void exits_report(void) {
    if (exits_owed_total == 0) {
        return;
    }
    print_str(BEDROCK_STDERR, "bedrock: exits owed to init: ");
    print_u64(BEDROCK_STDERR, exits_owed_total);
    print_str(BEDROCK_STDERR, " waited for room in its boot queue, ");
    print_u64(BEDROCK_STDERR, exits_owed_most);
    print_str(BEDROCK_STDERR, " at once at the most, ");
    print_u64(BEDROCK_STDERR, exits_owed_untold + exits_owed_now);
    print_str(BEDROCK_STDERR, " never told\n");
}

/* Whether init's boot queue can still be taken from: not once its endpoint
 * is closed for receivers, which is for good (bedrock/cap.h, discarded). */
static int init_hears(void) {
    return !object_at(init_endpoint)->discarded;
}

/* Each miss has its own reply, charged to the asking cell. Reserve one
 * boot queue slot for lifecycle traffic. No caller-supplied capability
 * enters init's table. */
int64_t bedrock_request_program(struct cell* c, const struct sys_program_key* key) {
    if (!installation_granted || !bedrock_init_cell || !init_hears() || c == bedrock_init_cell)
        return SYS_E_INVALID;
    if (object_queue(init_endpoint)->count >= SYS_CHANNEL_DEPTH - 1)
        return SYS_E_BUSY;
    uint32_t rx, tx;
    if (cell_cap_reserve(c, 1) < 0
        || !object_create_channel(1, CHANNEL_TO_FIRST, c->charged, cell_share(c), &rx, &tx))
        return SYS_E_FULL;
    object_queue(rx)->program_reply = true;
    int64_t handle = cell_cap_give(c, rx, SYS_RIGHT_RECV);
    if (handle < 0)
        bedrock_die("reserved program lookup capability");
    struct sys_boot_message m = { .kind = SYS_BOOT_PROGRAM_REQUEST };
    memcpy(m.path, key, sizeof *key);
    struct msg_cap reply = { .object = tx, .rights = SYS_RIGHT_SEND };
    bedrock_send_caps(init_endpoint, &m, &reply, 1);
    cell_deliver(bedrock_init_cell);
    return handle;
}

/* c's EXITED into init's boot queue, from what the slot keeps of its cell
 * until the next one starts: 1, or 0 when the queue is full. The fault
 * flag is the code's, as cell/sys.h says and bedrock_cell_exited checks; the
 * start flag is a cell that never rang CELL_READY (op_cell_ready). */
static int exit_tell(const struct cell* c) {
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_EXITED;
    m.cell = c->index;
    m.code = c->exit_code;
    m.flags = (c->exit_code == SYS_EXIT_FAULTED ? SYS_BOOT_EXITED_FAULT : 0)
            | (c->ready ? 0 : SYS_BOOT_EXITED_START);
    m.incarnation = (uint32_t)c->incarnation;
    /* Only independent launches carry a full incarnation on the boot reader. */
    if (!c->named && !c->unnamed)
        m.exited.incarnation = c->incarnation;
    uint64_t n = 0;
    while (c->path[n] != 0 && n < SYS_BOOT_PATH_MAX - 1) { /* Bound: the buffer */
        m.path[n] = c->path[n];
        n++;
    }
    return queue_push(
               object_queue(init_endpoint), (const uint8_t*)&m, sizeof m, NULL, 0, UINT32_MAX, 0, 0)
        != NULL;
}

/* c's EXITED is owed: c joins the list as its newest. The queue is full,
 * or the ends owed before c's would be in it (bedrock_queue_left). */
static void exit_owe(struct cell* c) {
    if (object_queue(init_endpoint)->count != SYS_CHANNEL_DEPTH) {
        bedrock_die("bug: an exit owed to init while its boot queue has room");
    }
    c->exit_owed = 1;
    c->exit_next = NULL;
    if (exits_owed_last == NULL) {
        exits_owed_first = c;
    } else {
        exits_owed_last->exit_next = c;
    }
    exits_owed_last = c;
    exits_owed_now++;
    exits_owed_total++;
    if (exits_owed_now > exits_owed_most) {
        exits_owed_most = exits_owed_now;
    }
}

void bedrock_queue_left(uint32_t endpoint) {
    if (!bedrock_locked()) {
        bedrock_die("bug: an endpoint's queue left without the lock");
    }
    if (boot_next < boot_count && endpoint == init_endpoint)
        boot_fill();
    if (exits_owed_first == NULL || endpoint != init_endpoint) {
        return;
    }
    int      hears = init_hears();
    uint32_t told = 0;
    /* Bound: the queue's room, a message for each that left it; for a
     * queue that was discarded the owed, which are cells. */
    while (exits_owed_first != NULL) {
        struct cell* c = exits_owed_first;
        if (c->state != CELL_DONE || !c->exit_owed) {
            bedrock_die("bug: an exit owed to init of a cell that is not done, or not marked");
        }
        if (hears && !exit_tell(c)) {
            break;
        }
        exits_owed_first = c->exit_next;
        if (exits_owed_first == NULL) {
            exits_owed_last = NULL;
        }
        c->exit_next = NULL;
        c->exit_owed = 0;
        exits_owed_now--;
        bedrock_cell_state_set(
            c, CELL_FREE); /* in the hold that queued its EXITED, or gave it up */
        if (hears) {
            told++;
        } else {
            exits_owed_untold++;
        }
    }
    if (told != 0) {
        cell_deliver(
            bedrock_init_cell); /* as after an EXITED that was not owed (bedrock_cell_exited) */
    }
}

void bedrock_cell_exited(struct cell* c, int64_t code, uint32_t fault) {
    if (bedrock_sim) {
        sim_exited(c);
    }
    cells_count_check(); /* a cell's end: once a cell, not on the path of a message */
    if (c->state != CELL_DONE || c->exit_owed || c->exit_code != code
        || (fault != 0) != (code == SYS_EXIT_FAULTED))
    {
        /* what an EXITED says is read from the slot, now or when it fits */
        bedrock_die("bug: a cell ended whose slot does not say how");
    }
    if (c == bedrock_replicator_cell) {
        bedrock_replicator_cell = NULL; /* the mark goes with the cell */
    }
    if (bedrock_init_cell == NULL) {
        return; /* the bare form: nobody hears */
    }
    if (c == bedrock_init_cell) {
        init_ended(code);
        return;
    }
    if (!init_hears()) {
        return; /* init closed its boot endpoint for receivers: nobody hears */
    }
    if (exits_owed_first == NULL && exit_tell(c)) {
        cell_deliver(bedrock_init_cell);
        return;
    }
    exit_owe(c); /* behind every end owed before it, or the first with no room */
}

/* Display requests run above other cells' requests and below the main thread. */
void bedrock_thread_policy(struct cell* c) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a thread's policy set without the lock");
    }
    if (!c->has_thread) {
        return; /* slot_thread sets it when the thread is made */
    }
    thread_policy_apply(c);
}

/* One tick, SYS_FLUSH_NS from now. */
static void timer_arm(void) {
    if (bedrock_sim) {
        sim_timer_set(SIM_TICK, bedrock_now_ns() + SYS_FLUSH_NS);
        return;
    }
    struct linux_itimerspec its = {
        .interval = { .sec = 0, .nsec = 0 },
        .value = { .sec = 0, .nsec = SYS_FLUSH_NS },
    };
    if (linux_timerfd_settime(tick_fd, &its) < 0) {
        bedrock_die("timerfd_settime failed");
    }
}

/* The main thread at the real-time scheduler's highest priority
 * (SCHED_FIFO: deterministic, unlike SCHED_RR), so that it answers a
 * descriptor the moment it is readable whatever the cells are doing; the
 * cell threads keep the default policy, but for the Display's holder's
 * (bedrock_thread_policy). Set it after creating the threads. */
static void main_thread_priority(void) {
    int64_t max = linux_sched_get_priority_max(LINUX_SCHED_FIFO);
    if (max < 0) {
        bedrock_die("sched_get_priority_max failed");
    }
    struct linux_sched_param param = { .priority = (int32_t)max };
    if (linux_sched_setscheduler(0, LINUX_SCHED_FIFO, &param) < 0) {
        bedrock_die("sched_setscheduler failed");
    }
}

/* The cells have their events before the waiters take another look. */
static void flush_ended(uint64_t generation, uint32_t which) {
    cell_flush_ended(generation, which);
    flush_count++;
    if (linux_futex_wake(&flush_count, INT32_MAX) < 0) {
        bedrock_die("futex wake failed");
    }
}

/* The flush thread is to flush now: woken if it sleeps, and if it is
 * writing, it flushes again once that flush has ended. */
static void flush_request(void) {
    flush_wanted = 1;
    flush_wake++;
    if (linux_futex_wake(&flush_wake, 1) < 0) {
        bedrock_die("futex wake failed");
    }
}

uint32_t bedrock_flush_request(void) {
    uint32_t seen = flush_count;
    flush_request();
    return seen;
}

void bedrock_flush_sleep(uint32_t seen) {
    host_wait(&flush_count, seen);
}

/* The tick fired: its count read, so that the descriptor is quiet again,
 * and the flush thread asked for the flush that is due. The main thread
 * waits for no drive. */
static void on_tick(void) {
    uint64_t expiries;
    if (linux_read(tick_fd, &expiries, sizeof expiries) != sizeof expiries) {
        bedrock_die("the tick could not be read");
    }
    bedrock_tick();
}

void bedrock_tick(void) {
    bedrock_lock();
    if (flush_due) {
        flush_request();
    }
    bedrock_unlock();
}

/* The walk of the store's dying list (docs/store_plan.md 13, "The walk"):
 * steps, each under a hold of the lock of its own, until as many in a row
 * as look through the list did nothing, WALK_STEPS productive steps, or one
 * has no room, which the next flush's end cures. A step that did
 * something changed a record, which a flush makes durable: one is due, so
 * a long walk goes on flush by flush with no cell running. With the lock,
 * which it lets go of between steps. */
#define WALK_STEPS 64
/* Return true when the batch limit cut the scan short. Carry the count of
 * consecutive idle steps across batches so an all-held list ends the scan. */
static bool walk_batch(uint32_t limit, uint64_t* idle) {
    uint32_t work = 0;
    for (uint32_t k = 0; k < limit && work < WALK_STEPS; k++) {
        if (k != 0) {
            bedrock_unlock();
            bedrock_lock();
        }
        int64_t r = store_step();
        if (r < 0) {
            return false;
        }
        if (r == 0) {
            if (++*idle > store_dying() / OSTORE_STEP_RECORDS) {
                return false; /* every record looked at is held, or none is left */
            }
            continue;
        }
        *idle = 0;
        work++;
        bedrock_flush_due();
    }
    return true;
}

static void walk(void) {
    /* Background walks may look past a full table of held records. */
    uint64_t idle = 0;
    (void)walk_batch(WALK_STEPS + store_space_end() / OSTORE_STEP_RECORDS + 1, &idle);
}

/* The walk at the store's open, before any cell has a capability: nothing
 * holds a space, so each step does something until the list is empty, and
 * what is new or being deleted goes (docs/store_plan.md 13, decision 24),
 * before a cell could find a new one by its id. A record of the list takes
 * a few steps, its tree's let go of in one when it is zeros, as a new
 * space's is; a walk longer than WALK_OPEN_STEPS, or one with no room,
 * goes on at the flush ends. Under the setup's lock. */
static void walk_open(void) {
    uint64_t listed = store_dying();
    if (listed == 0) {
        return;
    }
    uint64_t t0 = bedrock_now_ns();
    uint64_t steps = 0;
    while (steps < 4ull * (store_space_end() + 2) && store_step() > 0) {
        steps++;
    }
    uint64_t us = (bedrock_now_ns() - t0) / 1000u; /* the steps', not the line's */
    if (steps != 0) {
        bedrock_flush_due(); /* the records the steps changed; none changed, nothing to write */
    }
    print_str(BEDROCK_STDERR, "bedrock: store: the dying list's ");
    print_u64(BEDROCK_STDERR, listed);
    print_str(
        BEDROCK_STDERR,
        listed == 1 ? " record walked at the open in " : " records walked at the open in ");
    print_u64(BEDROCK_STDERR, steps);
    print_str(BEDROCK_STDERR, steps == 1 ? " step, " : " steps, ");
    print_u64(BEDROCK_STDERR, us);
    print_str(BEDROCK_STDERR, " us: ");
    print_u64(BEDROCK_STDERR, store_dying());
    print_str(BEDROCK_STDERR, " left on it, ");
    print_u64(BEDROCK_STDERR, store_space_count());
    print_str(BEDROCK_STDERR, " spaces\n");
}

/* The flush thread (docs/m3.md 3): asleep until a flush is wanted, then
 * one flush, of which only the begin and the end are under the lock. The
 * two syncs between them, nine tenths of a flush and more on a drive that
 * is slow to sync, are waited for with the lock free: cells are served,
 * transactions commit into the next flush, and the main thread answers the
 * display and the input. One flush at a time; a request that comes during
 * one is the next one's. After each flush's end, the walk. */
static _Noreturn void flush_thread(void) {
    if (bedrock_sim) {
        sim_begin();
    }
    bedrock_lock();
    for (;;) { /* Bound: each turn is one sleep or one flush */
        if (!flush_wanted) {
            uint32_t seen = flush_wake;
            bedrock_unlock();
            host_wait(&flush_wake, seen); /* woken, moved already or interrupted: look again */
            bedrock_lock();
            continue;
        }
        flush_wanted = 0;
        uint64_t generation = store_flush_begin();
        if (generation == 0) { /* nothing changed since the last flush */
            if (flush_due) {
                bedrock_die("bug: a flush due and nothing to write");
            }
            if (walk_wanted) {
                walk_wanted = 0;
                walk();
            }
            continue;
        }
        flush_due = 0; /* every transaction so far is this flush's */
        cell_flush_took();
        flush_running = 1;
        bedrock_unlock();
        store_flush_write();
        bedrock_lock();
        flush_running = 0;
        /* Unless a flush under the lock found this one written, ended it
         * and told the cells (bedrock_flush, through store_flush). */
        if (store_flushed() < generation) {
            flush_ended(store_flush_end(), CELL_TX_FLUSH);
        }
        walk_wanted = 0;
        walk();
        bedrock_cell_stopped(); /* no cell may be able to run: the events were what could wake one
                                 */
    }
}

static void flush_thread_entry(void* arg) {
    (void)arg;
    flush_thread();
}

/* The flush thread's stack: its deepest path is store_flush_write, whose
 * buffers are static. Its number, for the lock's owner, is BEDROCK_THREAD_FLUSH,
 * which no cell's thread has (bedrock/bedrock.h). */
#define FLUSH_STACK_SIZE 65536
static uint8_t flush_stack[FLUSH_STACK_SIZE] __attribute__((aligned(16)));

static void flush_thread_start(void) {
    if (bedrock_sim) {
        sim_thread(BEDROCK_THREAD_FLUSH);
    }
    if (linux_clone_thread(
            LINUX_THREAD_FLAGS,
            flush_stack + FLUSH_STACK_SIZE,
            BEDROCK_THREAD_FLUSH,
            flush_thread_entry,
            NULL)
        < 0)
    {
        bedrock_die("clone failed");
    }
}

uint64_t bedrock_flush(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a flush without the lock");
    }
    uint64_t generation = store_flush();
    flush_due = 0;
    if (store_dying() != 0)
        bedrock_walk_due(); /* continue the walk after this snapshot flush took its pending tick */
    flush_ended(generation, CELL_TX_NEXT | CELL_TX_FLUSH); /* a flush in flight's and the rest */
    return generation;
}

/* A refused disk admission advances one bounded batch. A flush can also
 * have finished walking the victim with its releases still pending. Retry
 * the original slot after a partial scan or a flush, rechecking its handles. */
bool bedrock_reclaim_batch(uint64_t* idle) {
    uint64_t before = store_flushed();
    bool     more = false;
    if (store_dying()) {
        cell_handoff_off();
        more = walk_batch(WALK_STEPS, idle);
    }
    uint64_t after = bedrock_flush_wait();
    return more || after > before;
}

void bedrock_flush_later(struct cell* c) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a transaction without the lock");
    }
    c->tx_unflushed |= CELL_TX_NEXT;
    if (!flush_due) {
        timer_arm(); /* the main thread asks for the flush at the tick */
    }
    flush_due = 1;
}

void bedrock_walk_due(void) {
    if (!bedrock_locked())
        bedrock_die("bug: a walk requested without the lock");
    walk_wanted = 1;
    flush_request(); /* a clean store also needs to rescan after this close */
}

void bedrock_flush_due(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a record changed without the lock");
    }
    if (!flush_due) {
        timer_arm();
    }
    flush_due = 1;
}

_Noreturn void bedrock_halt(int again) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a halt without the lock");
    }
    if (again) {
        restart("halt", port_review);
    }
    reports();
    print_str(BEDROCK_STDERR, "bedrock: halt\n");
    bedrock_exit(0);
}

/* The run's code once every cell has exited: the first that is not 0, in
 * the slots' order, or 0. A slot keeps its last cell's code until the
 * next. */
static int64_t first_exit_code(void) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots, once a run */
        if (bedrock_cell(i)->exit_code != 0) {
            return bedrock_cell(i)->exit_code;
        }
    }
    return 0;
}

void bedrock_cell_stopped(void) {
    if (!bedrock_locked()) {
        bedrock_die("bug: a cell stopped without the lock");
    }
    if (cells_runnable != cells_parked) {
        return; /* a cell can run: one runnable that is not asleep for a pause */
    }
    if (cells_runnable == 0 && cells_waiting == 0 && !bedrock_sim) {
        cells_count_check();
        int64_t code = first_exit_code();
        reports();
        print_str(BEDROCK_STDERR, "bedrock: all cells exited\n");
        /* Flushed here: the code is a cell's own, and one that happens to
         * be BEDROCK_EXIT_BEDROCK_ERROR's number would have bedrock_exit flush nothing. */
        (void)store_flush();
        bedrock_exit(
            code < 0 ? BEDROCK_EXIT_CELL_DEAD : code); /* a fault or a stop ended the last */
    }
    if (flush_due || flush_running) {
        /* A flush's event may be what a waiter waits for: the one due
         * begins now instead of at the tick, and the flush thread looks
         * here again when its flush has ended. */
        if (flush_due) {
            flush_request();
        }
        return;
    }
    if (bedrock_sim) {
        return; /* the main thread finds what is due next, or says idle (bedrock/sim.c) */
    }
    if (display_busy()) {
        return; /* the main thread delivers the frame event when it is on screen */
    }
    if (input_pending()) {
        return; /* a script, a device or an active discovery scan (docs/m5.md 3) */
    }
    if (port_pending() || udp_pending() || clipboard_pending()) {
        return; /* a console port, a bound UDP socket or the clipboard can deliver input */
    }
    if (cell_timed_any()) {
        return; /* a WAIT's deadline completes it: its thread sleeps or lends until then */
    }
    cells_count_check();
    print_str(
        BEDROCK_STDERR,
        cells_parked == 0
            ? "bedrock: deadlock: every live cell is waiting and no message is pending\n"
            : "bedrock: deadlock: every live cell is waiting or paused and no message is "
              "pending\n");
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots */
        const struct cell* c = bedrock_cell(i);
        if (c->state != CELL_WAITING && !c->pause_parked) {
            continue;
        }
        print_str(BEDROCK_STDERR, "  cell ");
        print_u64(BEDROCK_STDERR, i);
        print_str(BEDROCK_STDERR, " (");
        print_str(BEDROCK_STDERR, c->path);
        print_str(BEDROCK_STDERR, c->paused ? "): paused, exits=" : "): exits=");
        print_u64(BEDROCK_STDERR, c->exit_count);
        print_str(BEDROCK_STDERR, "\n");
    }
    bedrock_exit(BEDROCK_EXIT_CELL_DEAD);
}

/* The vault's unlock source, where the host has one (docs/vault.md): the
 * vault port, open when vzrun made it. A host without one is said, since
 * the vault then stays locked: 1 when the port is open. */
static int vault_port_open(void) {
    int open = port_open(PORT_VAULT);
    if (!open) {
        print_str(
            BEDROCK_STDERR, "bedrock: vault=: no vault port: the vault has no unlock source\n");
    }
    return open;
}

/* A selected-store replicator talks to AP over Channels. Only the raw
 * topology consumes the host peer port. */
static int raw_peer(const char** envp) {
    return env_value(envp, "peer=") != NULL || env_value(envp, "fsconsent=") != NULL
        || (env_value(envp, "replicator=") != NULL && env_value(envp, "gardenap=") == NULL);
}

/* first=<cell>: that binary is init, which holds every root capability
 * and wires the roles (docs/source.md 8); UINT64_MAX for the bare form. A
 * role word needs it. Bedrock checks the ports the roles need, and reads the
 * role words no further: init does. */
static uint64_t first_cell(const char** envp, uint64_t argc) {
    const char* first_word = env_value(envp, "first=");
    for (uint32_t i = 0; i < ROLE_WORDS; i++) {
        if (first_word == NULL && env_value(envp, role_words[i]) != NULL) {
            print_str(BEDROCK_STDERR, "bedrock: ");
            print_str(BEDROCK_STDERR, role_words[i]);
            print_str(
                BEDROCK_STDERR, " a role needs first=<cell>, the init cell (docs/source.md 8)\n");
            bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
        }
    }
    if (first_word == NULL) {
        return UINT64_MAX;
    }
    uint64_t first = parse_u64(first_word, "first=");
    if (first != argc - 2) {
        bedrock_die("first=: init is the last binary of the line");
    }
    if (raw_peer(envp) && !port_open(PORT_PEER))
        bedrock_die("peer=, replicator=: no peer port: vzrun needs peer=<socket>");
    if (env_value(envp, "gpu=") != NULL && !port_open(PORT_GPU)) {
        bedrock_die("gpu=: no GPU port: vzrun needs gpu=1");
    }
    return first;
}

/* A boot's cell's share, in a slot slot_make zeroed: the limit
 * boot_limits_set gave cells of its kind, init's or the line's, and no
 * parent: a top of its own chain (bedrock/cap.h, struct share). */
static void boot_share(struct cell* c, uint32_t limit) {
    if (limit == 0 || c->share.limit != 0 || c->share.parent != NULL) {
        bedrock_die("bug: a boot's cell given no limit, a second, or a parent");
    }
    share_limit_set(&c->share, limit);
}

/* A boot's cell is a start as any other to the machine's memory and to a
 * slot's share of RAM, its limit blocks (boot_limits_set), and one that
 * either refuses is the end of the boot, said as which: a boot's cell
 * holds no share yet, so only a binary whose blocks past the first are
 * more than its limit is refused by it (bedrock/cell.c, cell_ram_start_room).
 * The cell's share is given that limit once it is made (boot_share). */
static void boot_memory(
    const char* path,
    uint32_t    binary_object,
    uint64_t    binary_size,
    uint32_t    blocks,
    uint32_t    limit) {
    if (start_memory(
            space_boot_heap_find(path),
            binary_object,
            binary_size,
            blocks,
            NULL,
            NULL,
            limit,
            0,
            NULL)
        == 0)
    {
        return;
    }
    uint32_t past = blocks > SYS_RAM_START_LEAST ? blocks - SYS_RAM_START_LEAST : 0;
    if (past > limit) {
        print_str(BEDROCK_STDERR, "bedrock: ");
        print_str(BEDROCK_STDERR, path);
        print_str(BEDROCK_STDERR, ": its binary and .bss are ");
        print_u64(BEDROCK_STDERR, (uint64_t)past * (SYS_BLOCK_SIZE >> 20));
        print_str(
            BEDROCK_STDERR,
            " MiB of RAM past its first " CELL_RAM_HEAD ", more than a slot's share of ");
        print_u64(BEDROCK_STDERR, (uint64_t)limit * (SYS_BLOCK_SIZE >> 20));
        print_str(BEDROCK_STDERR, " MiB\n");
        bedrock_die("a slot's share of RAM does not hold a cell of the boot");
    }
    room_report();
    bedrock_die("the machine's memory does not hold the cells of the boot");
}

/* Cells 0 and 1 of a line start with these endpoints. */
static void boot_pair_give(uint32_t e0, uint32_t e1) {
    const uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
    int64_t        h0 = cell_cap_give(bedrock_cell(0), e0, rights);
    int64_t        h1 = cell_cap_give(bedrock_cell(1), e1, rights);
    if (h0 < 0 || h1 < 0) {
        bedrock_die("no room for the boot channel capabilities");
    }
    cell_set_boot_cap(bedrock_cell(0), h0);
    cell_set_boot_cap(bedrock_cell(1), h1);
}

/* simlink=1: in place of the boot Channel between them, cells 0 and 1 each
 * get a UDP Channel, and the simulated link joins the two. */
static void boot_link(void) {
    uint32_t cells[2];
    uint32_t device;
    for (uint32_t i = 0; i < 2; i++) {
        if (!object_create_channel(
                SYS_CHANNEL_DEPTH,
                CHANNEL_TO_SECOND,
                OBJECT_OWNER_BEDROCK,
                NULL,
                &device,
                &cells[i]))
            bedrock_die("no room for a boot Channel");
        bedrock_holds(device);
        sim_link_open(i, cells[i], device);
    }
    boot_pair_give(cells[0], cells[1]);
}

/* The bare form: a cell per binary, and the boot Channel (docs/m1.md 2.1,
 * section 3) between cells 0 and 1, each holding its endpoint with SEND
 * and RECV. A binary whose store has one writer that a cell before it on
 * the line holds is not started, said, and its slot left free, as a start
 * at run time would be refused; the Channel then is not made, and a
 * snapshot= or discard= that names it is a word that means nothing on
 * the line, which ends the boot. */
static void boot_bare(
    const char** argv,
    uint64_t     fork_cell,
    uint64_t     snapshot_cell,
    uint64_t     discard_cell,
    bool         simlink) {
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = slot_make(i);
        uint64_t     size;
        uint32_t     binary = cell_binary_load(argv[1 + i], &size);
        uint32_t     flags;
        uint32_t     blocks = cell_binary_blocks(binary, size, &flags); /* checked by the load */
        if (fork_cell != i && (flags & SYS_BINARY_ONE_WRITER)
            && store_writer_refuses(
                space_default_store_object(argv[1 + i]), NULL, NULL, i, argv[1 + i]))
        {
            if (snapshot_cell == i || discard_cell == i) {
                bedrock_die(
                    "snapshot=, discard=: the cell named is not started, so the word means "
                    "nothing on the line");
            }
            object_free(binary, NULL); /* Bedrock's, and nothing holds it */
            continue;
        }
        boot_memory(argv[1 + i], binary, size, blocks, line_limit);
        cell_create(c, i, argv[1 + i], binary, size, blocks);
        c->program = boot_selection(i, binary, size);
        boot_share(c, line_limit);
        c->one_writer = (flags & SYS_BINARY_ONE_WRITER) != 0;
        space_heap(c, argv[1 + i], fork_cell == i);
        space_default_store(c, argv[1 + i], fork_cell == i);
        if (snapshot_cell == i) {
            c->snapshot = 1;
            space_snapshot_check(c);
        }
        if (discard_cell == i) {
            cell_set_discard(c);
        }
    }
    if (bedrock_cell_count < 2 || bedrock_cell(0)->state == CELL_FREE
        || bedrock_cell(1)->state == CELL_FREE)
    {
        if (simlink) {
            bedrock_die("simlink=1: it joins the line's first two cells");
        }
        return;
    }
    if (simlink) {
        boot_link();
        return;
    }
    uint32_t e0;
    uint32_t e1;
    if (!object_create_channel(
            SYS_CHANNEL_DEPTH, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &e0, &e1))
        bedrock_die("no room for a boot Channel");
    boot_pair_give(e0, e1);
    print_str(
        BEDROCK_STDERR,
        "bedrock: boot channel: cell 0 holds endpoint 0, cell 1 holds endpoint 1\n");
}

/* The form with init: init in its slot, every slot below it free, and
 * init's boot messages. */
static void boot_first(const char** envp, const char** argv, uint32_t first) {
    uint32_t binaries = bedrock_cell_count - 1; /* the line's, without init's */
    if (binaries > SYS_BOOT_BINARIES_MAX) {
        bedrock_die("bug: a line with more binaries than init is given");
    }
    bedrock_cell_count = BEDROCK_INIT_SLOT + 1;
    for (uint32_t i = 0; i < BEDROCK_INIT_SLOT; i++) {
        (void)slot_make(i);
        reserved[i] = i < binaries; /* the line's binaries are at places 0 to binaries - 1 */
    }
    struct cell* init = slot_make(BEDROCK_INIT_SLOT);
    uint64_t     size;
    uint32_t     binary = cell_binary_load(argv[1 + first], &size);
    uint32_t     flags;
    uint32_t     blocks = cell_binary_blocks(binary, size, &flags); /* checked by the load */
    boot_memory(argv[1 + first], binary, size, blocks, room_blocks);
    cell_create(init, BEDROCK_INIT_SLOT, argv[1 + first], binary, size, blocks);
    init->program = boot_selection(first, binary, size);
    boot_share(init, room_blocks);
    init->one_writer = !!(flags & SYS_BINARY_ONE_WRITER);
    space_heap(init, argv[1 + first], 0);
    space_default_store(init, argv[1 + first], 0);
    /* Home has its own channel to the gateway. An agent port is
     * necessary only when there is no such local client. */
    int agent = env_value(envp, "gateway=") != NULL && port_open(PORT_AGENT);
    if (env_value(envp, "gateway=") != NULL && !agent && !env_value(envp, "home="))
        bedrock_die("gateway=: no agent port: run with agent=1");
    give_init(
        init,
        envp,
        binaries,
        agent,
        raw_peer(envp),
        env_value(envp, "gpu=") != NULL,
        env_value(envp, "vault=") != NULL && vault_port_open());
    give_binaries(argv, binaries);
}

/* The name the root's init runs under, which names its heap and its
 * default store, the binary cache: the one a test run through run.sh or
 * garden gives init, so that a root staged from a test run finds the
 * cache that run filled. */
static const char root_init_name[] = "/garden/_build/apps/init.bin";

/* A boot from the boot space: init from the slot's binary in its slot,
 * every slot below it free, and on its boot endpoint the root capabilities,
 * the open ports, the GPU ring with its port for gpu= or a source root,
 * and the boot space and the selected slot (docs/source.md 9). */
static void boot_root_cells(const char** envp) {
    int agent = port_open(PORT_AGENT);
    int peer = !boot_root_role("gardenap=", 9) && port_open(PORT_PEER);
    /* A source root chooses the GPU program itself. Offer the device to
     * its bootstrap whenever the host furnished the port. */
    int gpu = (boot_root_source() || boot_root_role("gpu=", 4)) && port_open(PORT_GPU);
    int vault = boot_root_role("vault=", 6) && vault_port_open();
    bedrock_cell_count = BEDROCK_INIT_SLOT + 1;
    for (uint32_t i = 0; i <= BEDROCK_INIT_SLOT; i++) {
        (void)slot_make(i);
    }
    struct cell*             init = bedrock_cell_slot(BEDROCK_INIT_SLOT);
    char                     by[48] = "from slot ";
    static const char* const names[SYS_BOOT_SLOTS] = { "current", "good", "trial" };
    const char*              name = names[boot_root_slot()];
    for (uint64_t n = 0; name[n] != 0; n++) { /* Bound: a slot's name */
        by[10 + n] = name[n];
    }
    uint64_t size;
    uint32_t binary = boot_root_init(&size);
    uint32_t flags;
    uint32_t blocks = cell_binary_blocks(binary, size, &flags);
    if (blocks == 0) {
        bedrock_die(
            "the root's init has an invalid RAM word, namespace declaration, runtime digest "
            "or ISA for this host (cell/sys.h). Stage a root from a build that fits");
    }
    boot_memory(root_init_name, binary, size, blocks, room_blocks);
    int64_t r = cell_prepare(
        init,
        BEDROCK_INIT_SLOT,
        binary,
        size,
        blocks,
        (struct cell_entry){ .one_writer = !!flags },
        root_init_name,
        NULL);
    if (r < 0) {
        cell_report(); /* what the host refused, and by which call */
        bedrock_die("the host refused the root's init a cell");
    }
    cell_say_binary(init, by);
    boot_share(init, room_blocks);
    init->one_writer = !!flags;
    space_heap(init, root_init_name, 0);
    space_default_store(init, root_init_name, 0);
    give_init(init, envp, 0, agent, peer, gpu, vault);
}

/* The display and the input, before any cell exists to hold them. */
static void devices_open(const char** envp) {
    /* time=host, which vzrun puts on the line: the host has the time and
     * the kernel's clock is set from it before any cell runs (bedrock/time.h).
     * Without the word the kernel's clock is the host's own. */
    const char* time_word = env_value(envp, "time=");
    if (time_word != NULL) {
        if (time_word[0] != 'h' || time_word[1] != 'o' || time_word[2] != 's' || time_word[3] != 't'
            || time_word[4] != 0)
        {
            bedrock_die("time=: host, or no word for the kernel's own clock");
        }
        time_open();
    }
    const char* panel = env_value(envp, "panel=");
    const char* frames_word = env_value(envp, "frames=");
    display_open(frames_word == NULL ? 0 : parse_u64(frames_word, "frames="));
    watch(display_fd());
    if (gpu_local) {
        /* The panel's input controller and Mesa both need sysfs. */
        int64_t r = linux_mount("sysfs", "/sys", "sysfs", 0, NULL);
        if (r < 0 && !(r == -LINUX_EBUSY && boot_again()))
            bedrock_die("panel: cannot mount sysfs");
    }
    /* window=1, which vzrun puts on the line when it shows a window: the
     * window's keyboard and pointer come on the input port (docs/m5.md 2,
     * docs/vzrun.md 1). The port's node is made after init starts, so the
     * layer keeps looking for a while. */
    const char* window_word = env_value(envp, "window=");
    if (window_word != NULL) {
        if (window_word[0] != '1' || window_word[1] != 0) {
            bedrock_die("window=: 1, or no word for a run without a window");
        }
    }
    if (window_word != NULL || panel != NULL) {
        /* No cells yet. Even the first device open can sleep. */
        bedrock_unlock();
        if (gpu_local)
            input_probe_panel();
        input_open(display_mode());
        bedrock_lock();
    }
    /* input=<file>: scripted records through the same path (docs/m5.md 2). */
    const char* input_word = env_value(envp, "input=");
    if (input_word != NULL) {
        input_script_open(input_word, display_mode());
    }
}

/* The line's cells: the bare form's, each with what fork=, snapshot= and
 * discard= say of it, or init with everything (first=). */
static void boot_cells(const char** envp, uint64_t argc, const char** argv) {
    /* fork=<cell>: that cell runs on copy-on-write forks of its binary's heap
     * and default store instead of the spaces themselves (docs/m2.md 1,
     * "Spawn chooses the heap"; docs/kv.md 5). */
    const char* fork_word = env_value(envp, "fork=");
    uint64_t    fork_cell = fork_word == NULL ? UINT64_MAX : parse_u64(fork_word, "fork=");
    if (fork_word != NULL && fork_cell >= argc - 1) {
        bedrock_die("fork=: no such cell");
    }
    /* snapshot=<cell>: that cell's RAM is committed as a space when it
     * exits, and the previous run's is verified now (docs/m2.md 5). */
    const char* snapshot_word = env_value(envp, "snapshot=");
    uint64_t    snapshot_cell =
        snapshot_word == NULL ? UINT64_MAX : parse_u64(snapshot_word, "snapshot=");
    if (snapshot_word != NULL && snapshot_cell >= argc - 1) {
        bedrock_die("snapshot=: no such cell");
    }
    /* discard=<cell>: a development start of that cell (docs/lang.md 3, "A
     * type that changed"); a load's is garden load's word discard. */
    const char* discard_word = env_value(envp, "discard=");
    uint64_t discard_cell = discard_word == NULL ? UINT64_MAX : parse_u64(discard_word, "discard=");
    if (discard_word != NULL && discard_cell >= argc - 1) {
        bedrock_die("discard=: no such cell");
    }
    /* simlink=1: a simulated link between the first two (bedrock/sim_link.c). */
    const char* link_word = env_value(envp, "simlink=");
    bool        simlink = link_word != NULL;
    if (simlink && (!bedrock_sim || parse_u64(link_word, "simlink=") != 1)) {
        bedrock_die("simlink=1: only with sim=");
    }
    uint64_t first = first_cell(envp, argc);
    if (first != UINT64_MAX && (fork_word != NULL || snapshot_word != NULL || discard_word != NULL))
    {
        bedrock_die(
            "first=: not with fork=, snapshot= or discard=, which name a cell of the bare form");
    }
    bedrock_cell_count = (uint32_t)(argc - 1);
    boot_programs_load(bedrock_cell_count, first != UINT64_MAX);
    if (first == UINT64_MAX) {
        boot_bare(argv, fork_cell, snapshot_cell, discard_cell, simlink);
    } else {
        if (simlink) {
            bedrock_die("simlink=1: only on a line without init");
        }
        boot_first(envp, argv, (uint32_t)first);
    }
}

/* The console. The kernel opens /dev/console for init before it waits for
 * the drivers that probe asynchronously (Linux 7.3, init/main.c:
 * console_on_rootfs in kernel_init_freeable, async_synchronize_full after
 * it in kernel_init). With driver_async_probe=virtio-pci on the kernel's
 * line (run.sh) the virtio console is one of those: hvc0 is there when
 * init starts, and init has no descriptor. So init opens its three from
 * the node the initramfs carries. A kernel that had its console in time
 * opened them, and so did the life that executed this one (a restart):
 * the open then gives a fourth, which is closed. With no console there is
 * nowhere to say so, and the exit is the kernel's panic. */
static void console_open(void) {
    for (int64_t want = 0; want <= BEDROCK_STDERR; want++) { /* Bound: three descriptors */
        int64_t fd = linux_openat(LINUX_AT_FDCWD, "/dev/console", LINUX_O_RDWR);
        if (want == 0 && fd > BEDROCK_STDERR) {
            if (linux_close(fd) < 0) {
                bedrock_die("cannot close a descriptor of the console");
            }
            return;
        }
        if (fd != want) {
            linux_exit_group(BEDROCK_EXIT_BEDROCK_ERROR);
        }
    }
}

/* refuse=<n>, a test's word (bedrock/vm.h, tests/refuse.c): the n-th host call
 * of the starts made from here, at run time, is refused. Called once the
 * line's cells and their threads exist, under the lock. */
static void refuse_from_here(const char** envp) {
    const char* word = env_value(envp, "refuse=");
    if (word == NULL) {
        return;
    }
    uint64_t n = parse_u64(word, "refuse=");
    if (n == 0) {
        bedrock_die("refuse=: the host call to refuse, counted from 1");
    }
    vm_refuse_arm(n);
}

/* PID 1's start: the console, with no binary this Bedrock's hash first, the
 * mounts, the store, and with no binary the root to boot (bedrock/boot.h). */
static void init_start(uint64_t argc, const char** argv, const char** envp) {
    const char* recovery = env_value(envp, "store=/sd/garden-recovery.store");
    const char* trial = env_value(envp, "paired=trial");
    recovery_sd = recovery && !*recovery;
    recovery_trial = recovery_sd && trial && !*trial;
    console_open();
    const char* dhcp = env_value(envp, "dhcp=");
    if (dhcp) {
        if (dhcp[0] != '1' || dhcp[1] != 0)
            bedrock_die("dhcp= expects 1");
        if (!env_value(envp, "restart="))
            dhcp_boot();
    }
    vm_reap_previous();
    boot_start(envp, (const char*)(uintptr_t)auxv_get(envp, LINUX_AT_EXECFN));
    boot_manifest_check();
    boot_words_check(argc > 1);
    if (boot_desktop_requested() && argc > 1 && !env_value(envp, "first="))
        bedrock_die("boot: shared desktop requires an owner");
    const char* gpu = env_value(envp, "gpu=");
    sim_open(envp, argc > 1, gpu == NULL ? -1 : (int64_t)parse_u64(gpu, "gpu="));
    boot_foundation_check(argc, argv);
    if (argc == 1) {
        boot_self(auxv_get(envp, LINUX_AT_HWCAP)); /* the life's first line */
    }
    mount_share(envp);
    mount_dev();
    const char* report = env_value(envp, "bootreport=");
    if (report != NULL) {
        if (argc != 1 || report[0] != '1' || report[1] != 0)
            bedrock_die("bootreport=1 requires a system boot");
        if (!boot_again())
            port_boot_report();
        bedrock_boot_report = true;
    }
    mount_proc();
    const char* panel = env_value(envp, "panel=");
    /* An installed root chooses its own GPU and gateway. Its command
     * line cannot contain the numbered roles of a checkout boot. */
    bool installed_panel = argc == 1 && panel && panel[0] == '2';
    gpu_local = installed_panel || (panel != NULL && env_value(envp, "gpu=") != NULL);
    port_review = installed_panel;
    if (installed_panel && boot_again()) {
        /* vm_reap_previous has collected the old operator and presenter. */
        static const char* const paths[] = {
            "/review/display", "/metrics/panel", "/metrics/presented"
        };
        for (uint32_t i = 0; i < sizeof paths / sizeof paths[0]; i++) {
            int64_t r = linux_call6(
                35 /* unlinkat */, LINUX_AT_FDCWD, (intptr_t)paths[i], 0, 0, 0, 0);
            if (r < 0 && r != -LINUX_ENOENT)
                bedrock_die("operator: cannot clear previous service files");
        }
    }
    const char* debug = env_value(envp, "pi5debug=");
    if (debug != NULL) {
        if (!gpu_local || debug[0] != '1' || debug[1]
            || (!installed_panel && !env_value(envp, "gateway=")))
            bedrock_die("pi5debug=1 requires the KMS desktop and gateway");
        port_debug = 1;
    }
    if (panel != NULL) {
        if (panel[0] != (gpu_local ? '2' : '1') || panel[1] != 0)
            bedrock_die("panel= expects 1 or 2 with a local GPU");
        display_panel_open(gpu_local);
    }
    room_init(auxv_get(envp, LINUX_AT_PAGESZ));
    /* The disk vzrun attaches, or the one store=<path> names on a host
     * whose disk is another device (unkernel's kwblk, /dev/wda). */
    const char* disk = env_value(envp, "store=");
    store_open(disk != NULL ? disk : "/dev/vda", auxv_get(envp, LINUX_AT_HWCAP));
    if (bedrock_sim) {
        sim_store_check();
    }
    boot_foundation();
    if (argc == 1 && !installed_panel) {
        boot_root_choose(0); /* a root of the boot space, or the power off */
    }
}

/* The limit of cells, then the cells of the boot: a root's, or a line's.
 * The slots the boot makes whatever the limit are a line's binaries, or
 * init's and those below it. */
static void boot(const char** envp, uint64_t argc, const char** argv) {
    int with_init = argc == 1 || env_value(envp, "first=") != NULL;
    cells_limit_set(envp, with_init ? BEDROCK_INIT_SLOT + 1 : (uint32_t)(argc - 1));
    boot_limits_set(envp, with_init != 0);
    if (argc == 1) {
        boot_root_cells(envp);
    } else {
        boot_cells(envp, argc, argv);
    }
    if (bedrock_cell_count > cells_limit) {
        bedrock_die("bug: a boot that made more slots than the limit of cells");
    }
}

int64_t bedrock_events(int64_t timeout) {
    struct linux_epoll_event events[4];
    int64_t                  n = linux_epoll_pwait(epoll_fd, events, 4, timeout);
    if (n == -LINUX_EINTR) {
        return 0;
    }
    if (n < 0) {
        bedrock_die("epoll_pwait failed");
    }
    for (int64_t i = 0; i < n; i++) {
        if (events[i].data == (uint64_t)tick_fd) {
            on_tick();
        } else if (events[i].data == (uint64_t)display_fd()) {
            bedrock_vblank();
        } else if (
            !input_readable((int64_t)events[i].data, events[i].events)
            && !port_readable((int64_t)events[i].data, events[i].events)
            && !clipboard_ready(events[i].data, events[i].events) && !udp_readable(events[i].data)
            && !time_readable((int64_t)events[i].data) && !sim_readable((int64_t)events[i].data))
        {
            bedrock_die("bug: an event from a descriptor Bedrock did not register");
        }
    }
    return n;
}

/* A hung desktop can keep its init alive without ever showing a frame.
 * Give each counted Pi attempt 20 s (normally under 3 s), including
 * under continuous input. Check the durable confirmation just once.
 * Shared foundations must also reach a second scanout, even when
 * the selected desktop was already confirmed on a different kernel. */
static int64_t panel_trial_wait(uint64_t* deadline) {
    uint64_t now = bedrock_now_ns();
    if (now < *deadline)
        return (int64_t)((*deadline - now + 999999) / 1000000);
    *deadline = 0;
    bedrock_lock();
    if (boot_root_restarts())
        restart("desktop did not confirm", true);
    bedrock_unlock();
    if (boot_desktop_flags()) {
        int64_t fd = linux_openat(LINUX_AT_FDCWD, "/metrics/presented", LINUX_O_RDONLY);
        if (fd < 0 || linux_close(fd) < 0) {
            print_str(BEDROCK_STDERR, "operator: foundation did not present\n");
            bedrock_lock();
            bedrock_exit(BEDROCK_EXIT_CELL_DEAD);
        }
    }
    return -1;
}

_Noreturn void bedrock_main(uint64_t* initial_sp);

_Noreturn void bedrock_main(uint64_t* initial_sp) {
    uint64_t     argc = initial_sp[0];
    const char** argv = (const char**)(initial_sp + 1);
    const char** envp = argv + argc + 1; /* after argv's NULL */
    is_init = linux_getpid() == 1;
    bedrock_lock(); /* through the setup: the store and the tables are made under it */
    /* What a binary's machine code needs of the CPU is its own word, held
     * to the host's at every start (cell/sys.h, SYS_BINARY_ISA): a build
     * target compiles its cells for its host, and one Bedrock serves them all. */
    cell_host_isa(auxv_get(envp, LINUX_AT_HWCAP));
    if (is_init) {
        init_start(argc, argv, envp);
    }
    if (argc == 1 && !is_init) {
        bedrock_die("usage: bedrock <binary>...");
    }
    if (!is_init) {
        bedrock_die("no store: a cell's heap needs the Garden image's disk (docs/m2.md 1)");
    }
    if (argc - 1 > BEDROCK_LINE_BINARIES_MAX) {
        bedrock_die(
            "more binaries than a line has: SYS_BOOT_BINARIES_MAX and init, or one more without");
    }
    if (vm_init() < 0 || objects_init() < 0 || mailbox_init() < 0 || cap_tables_init() < 0) {
        bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
    }
    if (chunk_make(0) < 0) { /* the line's slots, and the next 56 or more */
        bedrock_die("the host refused the cells' table its first chunk");
    }
    space_init();
    resources_init();
    devices_open(envp);
    /* On the installed panel choose only after the physical touch scan.
     * No attempt is charged for entering recovery or returning to Pi OS. */
    if (port_review) {
        bool previous = false;
        if (!boot_again() && !env_value(envp, "system=") && !env_value(envp, "slot=")) {
            bedrock_unlock();
            previous = input_boot_previous();
            bedrock_lock();
        }
        boot_root_choose(previous);
    }
    if (bedrock_sim) {
        sim_port_open();
    }
    walk_open();
    boot(envp, argc, argv);
    bedrock_start_ns = bedrock_now_ns();

    /* No thread runs a cell before every thread exists. */
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        if (bedrock_cell(i)->state != CELL_FREE && cell_thread_start(bedrock_cell(i)) < 0) {
            cell_report(); /* the call and its errno */
            bedrock_die("the host refused a cell of the line its thread");
        }
    }
    flush_thread_start(); /* on the default policy, as the cells' threads: before the main's */
    input_thread_start();
    main_thread_priority();
    refuse_from_here(envp);
    uint64_t deadline = 0;
    if (port_review
        && (boot_desktop_flags()
            || boot_root_flags(port_review) == (SYS_BOOT_WORDS_PANEL | SYS_BOOT_WORDS_PROMOTE)))
        deadline = bedrock_start_ns + UINT64_C(20000000000);
    bedrock_unlock(); /* the cells run from here */

    if (bedrock_sim) {
        sim_main();
    }
    /* The one unbounded loop: a wait for the next readable descriptor,
     * until a cell's thread ends the run. */
    for (;;) {
        (void)bedrock_events(deadline ? panel_trial_wait(&deadline) : -1);
    }
}
