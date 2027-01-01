/* bedrock/input.c: see bedrock/input.h. Bedrock reads the Mac input port
 * or the hardware's evdev nodes in the main loop. An evdev report ends in
 * SYN_REPORT: the pointer's axes are gathered and become one move record
 * at the report's end. Touch follows the axes of its report. Other
 * buttons, wheels and keys are records as they come.
 * Every record goes to the Input's holder through cell_input, which
 * coalesces moves and queues the rest (docs/m5.md 3). */
#include "bedrock/input.h"

#include "bedrock/bedrock.h"
#include "bedrock/cell.h"
#include "bedrock/input_abi.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/port.h"
#include "bedrock/print.h"
#include "bedrock/time.h"
#include "host/pi5/review.h"

#define NAME_MAX   64
#define EVENTS_MAX 64 /* events read at a time: a report is a few */
/* The pixels a notch of an event device's wheel moves (cell/sys.h,
 * SYS_INPUT_WHEEL): a line of the runtime's font and its gap, as a
 * browser's line is. vzrun's port says pixels itself. */
#define WHEEL_NOTCH 40

/* Linux type B multitouch, Documentation/input/multi-touch-protocol.rst.
 * The Goodix controller reports up to ten contacts. Axis values belong
 * to a slot and can be omitted when unchanged, even across reports. */
struct contacts {
    struct sys_touch points[SYS_TOUCH_SLOTS];
    uint32_t         slot, count, device;
    int32_t          x, y, pointer_x, pointer_y;
    bool             enabled, pressed, scrolling, lifted, changed, dropped, blocked;
};

struct device {
    uint8_t              partial[216]; /* longest garden-input record, including its header */
    uint32_t             have;
    int64_t              fd;
    int                  has_abs;  /* a pointer: ABS_X and ABS_Y */
    bool                 recovery; /* the Pi 5 board button */
    bool                 review_down;
    bool                 review_panel;
    uint64_t             touch_start;
    uint16_t             touch_key;
    uint32_t             buttons; /* presses delivered before local review */
    bool                 direct;  /* touchscreen, including single-contact fallback */
    int                  port; /* the host's input port: little-endian reports (docs/vzrun.md 1) */
    struct input_absinfo x, y;
    int                  moved_x, moved_y; /* report in progress, main thread only */
    int                  touch_pending, touch_down;
    struct contacts      contacts;
};

struct port_event { /* a record on the port */
    uint16_t type;
    uint16_t code;
    int32_t  value;
};

/* A resolved key after the common port header. The ticket travels only on
 * the host's physical Paste press. */
struct port_key {
    struct port_event event;
    uint32_t          ticket, logical, text_size;
    uint8_t           text[SYS_KEY_TEXT_MAX];
};
_Static_assert(sizeof(struct port_key) == 52, "port key size");
struct port_mark {
    struct port_event event; /* code = action, value bits = native generation */
    uint32_t          start, end, before, size;
    uint8_t           text[SYS_MARK_TEXT_MAX];
};
_Static_assert(sizeof(struct port_mark) == sizeof(((struct device*)0)->partial), "port mark size");
#define PORT_MARK    0x8002u
#define PORT_KEY     0x8001u
#define PORT_POINTER 0x8003u
struct port_pointer {
    struct port_event event; /* button code and state, or code zero and wheel phase */
    int32_t           x, y, wheel_x, wheel_y;
    uint64_t          uptime_ns;
};
_Static_assert(sizeof(struct port_pointer) == 32, "Mac pointer report");

static struct device     devices[INPUT_DEVICES_MAX];
static uint32_t          count;
static uint8_t           opened[INPUT_DEVICES_MAX]; /* event node i was opened, or looked at */
static int64_t           scan_fd = -1; /* timer owned by discover after input_thread_start */
static int               keyboard;     /* found */
static int               pointer;
static uint32_t          width; /* the display's, for the scaling */
static uint32_t          height;
static int32_t           pointer_x; /* the pointer, in pixels */
static int32_t           pointer_y;
static uint32_t          fraction_x, fraction_y;
static int               said_no_holder;
static struct input_keys held_keys; /* updated under the input lock */

/* The native session is unique across transfers of the Input. The holder
 * receives its own generation back. Only the latest geometry is needed,
 * but a partially written record must finish before its successor starts.
 * All these fields belong to the Bedrock lock. */
static int64_t                caret_fd = -1;
static struct sys_input_caret caret_latest, caret_sending;
static uint32_t               holder_generation, caret_left;
static int                    caret_dirty, caret_watched;

static void caret_flush(void) {
    if (caret_fd < 0)
        return;
    /* Finish a previous partial record, then its newest replacement. */
    for (int i = 0; i < 2; i++) {
        if (!caret_left) {
            if (!caret_dirty)
                break;
            caret_sending = caret_latest;
            caret_left = sizeof caret_sending;
            caret_dirty = 0;
        }
        const uint8_t* p = (const uint8_t*)&caret_sending + sizeof caret_sending - caret_left;
        int64_t        n = linux_write(caret_fd, p, caret_left);
        if (n == -LINUX_EAGAIN || n == -LINUX_EINTR)
            break;
        if (n <= 0) {
            /* A disconnected window no longer takes candidate positions. */
            if (caret_watched)
                bedrock_watch_set(caret_fd, LINUX_EPOLLIN);
            caret_fd = -1;
            caret_left = 0;
            caret_watched = 0;
            return;
        }
        if ((uint64_t)n > caret_left)
            bedrock_die("input: caret write exceeded its record");
        caret_left -= (uint32_t)n;
    }
    int pending = caret_left != 0 || caret_dirty;
    if (pending != caret_watched) {
        bedrock_watch_set(caret_fd, LINUX_EPOLLIN | (pending ? LINUX_EPOLLOUT : 0));
        caret_watched = pending;
    }
}

void input_caret(const struct sys_input_caret* report) {
    uint32_t native = caret_latest.generation;
    if (report->generation != holder_generation || report->field != caret_latest.field) {
        if (++native == 0)
            native = 1;
    }
    holder_generation = report->generation;
    caret_latest = *report;
    caret_latest.generation = native;
    caret_dirty = 1;
    caret_flush();
}

/* Which event types the device has, a bit per EV_*. */
static uint32_t event_types(int64_t fd) {
    uint32_t bits = 0;
    if (linux_ioctl(fd, EVIOCGBIT(0, sizeof bits), &bits) < 0) {
        bedrock_die("input: EVIOCGBIT failed");
    }
    return bits;
}

static void say_device(uint32_t i, const char* name, const struct device* d) {
    print_str(BEDROCK_STDERR, "bedrock: input: event");
    print_u64(BEDROCK_STDERR, i);
    print_str(BEDROCK_STDERR, ": ");
    print_str(BEDROCK_STDERR, name);
    if (d->has_abs) {
        print_str(BEDROCK_STDERR, ", a pointer, x ");
        print_u64(BEDROCK_STDERR, (uint64_t)d->x.minimum);
        print_str(BEDROCK_STDERR, "..");
        print_u64(BEDROCK_STDERR, (uint64_t)d->x.maximum);
        print_str(BEDROCK_STDERR, ", y ");
        print_u64(BEDROCK_STDERR, (uint64_t)d->y.minimum);
        print_str(BEDROCK_STDERR, "..");
        print_u64(BEDROCK_STDERR, (uint64_t)d->y.maximum);
        if (d->contacts.enabled)
            print_str(BEDROCK_STDERR, ", multitouch");
        print_str(BEDROCK_STDERR, "\n");
    } else if (d->recovery) {
        print_str(BEDROCK_STDERR, ", Pi OS recovery button\n");
    } else {
        print_str(BEDROCK_STDERR, ", a keyboard\n");
    }
}

/* Linux input/event-codes.rst and input/multi-touch-protocol.rst.
 * The Goodix name can include the I2C address. Identify a direct
 * type B screen by its properties and axes, excluding trackpads. */
static bool multitouch(struct device* d) {
    int64_t  fd = d->fd;
    uint32_t props = 0;
    uint64_t axes = 0;
    int64_t  rc = linux_ioctl(fd, EVIOCGPROP(sizeof props), &props);
    if (rc == -LINUX_ENODEV)
        return false;
    if (rc < 0)
        bedrock_die("input: EVIOCGPROP failed");
    if (!(props & (1u << INPUT_PROP_DIRECT)))
        return false;
    d->direct = true;
    rc = linux_ioctl(fd, EVIOCGBIT(EV_ABS, sizeof axes), &axes);
    if (rc == -LINUX_ENODEV)
        return false;
    if (rc < 0)
        bedrock_die("input: EVIOCGBIT(EV_ABS) failed");
    const uint64_t required =
        (1ull << ABS_MT_SLOT) | (1ull << ABS_MT_TRACKING_ID) | (1ull << ABS_MT_POSITION_X)
        | (1ull << ABS_MT_POSITION_Y);
    return (axes & required) == required;
}

/* Linux input/event-codes.rst, SYN_DROPPED, and linux/input.h,
 * EVIOCGMTSLOTS. A slot retains its axes even across tracking IDs.
 * Discard any gesture in progress until all contacts have lifted. */
static void contacts_restore(struct device* d) {
    struct contacts*     t = &d->contacts;
    struct input_absinfo slots;
    int32_t              x[SYS_TOUCH_SLOTS + 1] = { ABS_MT_POSITION_X };
    int32_t              y[SYS_TOUCH_SLOTS + 1] = { ABS_MT_POSITION_Y };
    int32_t              id[SYS_TOUCH_SLOTS + 1] = { ABS_MT_TRACKING_ID };
    int64_t              rc = linux_ioctl(d->fd, EVIOCGABS(ABS_MT_SLOT), &slots);
    if (rc == -LINUX_ENODEV)
        return;
    if (rc < 0 || slots.minimum != 0 || slots.value < 0 || slots.value > slots.maximum)
        bedrock_die("input: invalid touch slots");
    /* Keep pointer emulation when the complete set won't fit. */
    if (slots.maximum < 1 || slots.maximum >= SYS_TOUCH_SLOTS)
        return;
    rc = linux_ioctl(d->fd, EVIOCGMTSLOTS(sizeof x), x);
    if (rc >= 0)
        rc = linux_ioctl(d->fd, EVIOCGMTSLOTS(sizeof y), y);
    if (rc >= 0)
        rc = linux_ioctl(d->fd, EVIOCGMTSLOTS(sizeof id), id);
    if (rc == -LINUX_ENODEV)
        return;
    if (rc < 0)
        bedrock_die("input: EVIOCGMTSLOTS failed");
    *t = (struct contacts){
        .enabled = true, .slot = (uint32_t)slots.value, .device = (uint32_t)(d - devices) + 1
    };
    for (int32_t i = 0; i <= slots.maximum; i++) {
        t->points[i] =
            (struct sys_touch){ .x = x[i + 1], .y = y[i + 1], .id = (uint32_t)id[i + 1] + 1 };
        if (t->points[i].id)
            t->count++;
    }
    t->blocked = t->lifted = t->count != 0;
}

/* The scanner owns the next unused slot. Publish the initialized device
 * before epoll can wake the main thread. No slot is ever reused. */
static void publish(struct device* d) {
    bedrock_lock();
    if (count >= INPUT_DEVICES_MAX || d != &devices[count])
        bedrock_die("input: invalid discovery slot");
    __atomic_store_n(&count, count + 1, __ATOMIC_RELEASE);
    bedrock_watch(d->fd);
    if (d->port) {
        caret_fd = d->fd;
        caret_flush();
    }
    bedrock_unlock();
}

/* Event node i, if it is there and is something a person presses: opened,
 * watched, said. */
static void look(uint32_t i) {
    char path[] = "/dev/input/event0";
    path[sizeof path - 2] = (char)('0' + i);
    int64_t fd = linux_openat(
        LINUX_AT_FDCWD, path, LINUX_O_RDONLY | LINUX_O_NONBLOCK | LINUX_O_CLOEXEC);
    if (fd == -LINUX_ENOENT) {
        return;
    }
    if (fd < 0) {
        bedrock_die("input: cannot open an event device");
    }
    opened[i] = 1;
    uint32_t types = event_types(fd);
    if ((types & (1u << EV_KEY)) == 0 || count == INPUT_DEVICES_MAX) {
        if (linux_close(fd) < 0) {
            bedrock_die("input: close failed");
        }
        return; /* nothing a person presses, or no room */
    }
    struct device* d = &devices[count];
    memset(d, 0, sizeof *d);
    d->fd = fd;
    /* Match the panel acknowledgement clock even when an event waited
     * in evdev across a page flip. Changing clocks clears older events. */
    int32_t clock = LINUX_CLOCK_MONOTONIC;
    if (port_review && linux_ioctl(fd, EVIOCSCLOCKID, &clock) < 0)
        bedrock_die("input: cannot select monotonic event times");
    if ((types & (1u << EV_ABS)) != 0) {
        if (linux_ioctl(fd, EVIOCGABS(ABS_X), &d->x) < 0
            || linux_ioctl(fd, EVIOCGABS(ABS_Y), &d->y) < 0)
        {
            bedrock_die("input: EVIOCGABS failed");
        }
        if (d->x.maximum <= d->x.minimum || d->y.maximum <= d->y.minimum) {
            bedrock_die("input: a pointer with an empty axis");
        }
        d->has_abs = 1;
        pointer = 1;
    }
    char name[NAME_MAX];
    memset(name, 0, sizeof name);
    if (linux_ioctl(fd, EVIOCGNAME(sizeof name - 1), name) < 0) {
        bedrock_die("input: EVIOCGNAME failed");
    }
    /* bcm2712-rpi-5-b.dts pwr_button, driven by gpio-keys. A USB
     * keyboard can have both the same name and a power key. */
    if (!memcmp(name, "pwr_button", sizeof "pwr_button")) {
        struct input_id id;
        if (linux_ioctl(fd, EVIOCGID, &id) < 0)
            bedrock_die("input: EVIOCGID failed");
        d->recovery = id.bustype == BUS_HOST;
    }
    if (!d->has_abs && !d->recovery)
        keyboard = 1;
    if (d->has_abs && multitouch(d)) {
        contacts_restore(d);
        if (port_review) {
            struct input_id id;
            if (linux_ioctl(fd, EVIOCGID, &id) < 0)
                bedrock_die("operator: missing panel bus");
            d->review_panel = id.bustype == BUS_I2C;
        }
    }
    say_device(i, name, d);
    publish(d);
}

/* The port of the console device vzrun writes the Mac's events to, if
 * there is one: port 0 (bedrock/port.h, port_node_open). It is a keyboard and
 * a pointer in one, the pointer's axes 0..32767. */
static void look_port(void) {
    char path[PORT_NODE_SIZE];
    if (count >= INPUT_DEVICES_MAX) {
        return;
    }
    int64_t fd = port_node_open(0, LINUX_O_RDWR, path);
    if (fd < 0) {
        return;
    }
    struct device* d = &devices[count];
    memset(d, 0, sizeof *d);
    d->fd = fd;
    d->port = 1;
    d->has_abs = 1;
    d->x.maximum = 32767;
    d->y.maximum = 32767;
    print_str(BEDROCK_STDERR, "bedrock: input: ");
    print_str(BEDROCK_STDERR, path + 5);
    print_str(BEDROCK_STDERR, ": the Mac's keyboard and pointer, over the console port\n");
    keyboard = 1;
    pointer = 1;
    publish(d);
}

/* The Touch Display 2 overlay on DSI1 puts the GT911 on I2C 11.
 * Its first probe can fail before panel power settles. Once the panel
 * is up, give an unbound controller one more probe. Linux drivers/base/
 * bus.c, drivers_probe_store: a successful write can still leave the
 * device unbound. Check the link. USB input works independently. */
void input_probe_panel(void) {
    static const char device[] = "11-005d";
    int64_t           dir = linux_openat(
        LINUX_AT_FDCWD, "/sys/bus/i2c/devices/11-005d", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (dir < 0) {
        print_str(BEDROCK_STDERR, "input: panel touch controller missing\n");
        return;
    }
    char    name[8];
    int64_t id = linux_openat(dir, "name", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    bool panel = id >= 0 && linux_read(id, name, sizeof name) == 6 && !memcmp(name, "gt911\n", 6);
    if (id >= 0 && linux_close(id) < 0)
        bedrock_die("input: cannot close touch controller name");
    if (!panel)
        print_str(BEDROCK_STDERR, "input: expected GT911 on DSI1\n");
    for (uint32_t attempt = 0; panel && attempt < 2; attempt++) {
        int64_t driver = linux_openat(dir, "driver", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
        if (driver >= 0) {
            if (linux_close(driver) < 0)
                bedrock_die("input: cannot close touch driver");
            break;
        }
        if (attempt || driver != -LINUX_ENOENT) {
            print_str(BEDROCK_STDERR, "input: panel touch driver unavailable\n");
            break;
        }
        print_str(BEDROCK_STDERR, "input: retrying panel touch probe\n");
        int64_t fd = linux_openat(
            LINUX_AT_FDCWD, "/sys/bus/i2c/drivers_probe", LINUX_O_WRONLY | LINUX_O_CLOEXEC);
        if (fd < 0 || linux_write(fd, device, sizeof device - 1) != sizeof device - 1)
            print_str(BEDROCK_STDERR, "input: touch probe request failed\n");
        if (fd >= 0 && linux_close(fd) < 0)
            bedrock_die("input: cannot close touch probe");
    }
    if (linux_close(dir) < 0)
        bedrock_die("input: cannot close touch controller");
}

/* The Mac port is complete on arrival. On hardware a USB mouse and
 * keyboard can both precede the panel's touch controller. */
static bool scan(void) {
    if (!keyboard)
        look_port();
    for (uint32_t i = 0; i < INPUT_DEVICES_MAX && count < INPUT_DEVICES_MAX; i++) {
        if (!opened[i])
            look(i);
    }
    return (count && devices[0].port) || count == INPUT_DEVICES_MAX;
}

static void discovery_report(void) {
    if (keyboard && pointer)
        return;
    print_str(BEDROCK_STDERR, "bedrock: input: ");
    if (!keyboard && !pointer)
        print_str(BEDROCK_STDERR, count ? "no keyboard or pointer" : "no devices");
    else
        print_str(BEDROCK_STDERR, keyboard ? "no pointer" : "no keyboard");
    print_str(
        BEDROCK_STDERR, count == INPUT_DEVICES_MAX ? " (device table full)\n" : " after 3 s\n");
}

/* Linux usbhid_open can sleep 50 ms per interface. Neither a cell
 * nor the main thread delivering GPU wakeups should wait for it. */
static void discover(void* arg) {
    (void)arg;
    for (uint32_t i = 0; i < INPUT_SCAN_TRIES; i++) {
        uint64_t expiries;
        if (linux_read(scan_fd, &expiries, sizeof expiries) != sizeof expiries)
            bedrock_die("input: the scan's tick could not be read");
        if (scan())
            break;
    }
    if (linux_close(scan_fd) < 0)
        bedrock_die("input: cannot close the discovery timer");
    discovery_report();
    /* An armed retry can still supply the first input source, even
     * between ticks. Recheck waiters once that possibility is gone. */
    bedrock_lock();
    scan_fd = -1;
    if (!count)
        bedrock_cell_stopped();
    bedrock_unlock();
}

void input_thread_start(void) {
    static uint8_t stack[32768] __attribute__((aligned(16)));
    if (scan_fd < 0)
        return;
    if (linux_clone_thread(
            LINUX_THREAD_FLAGS, stack + sizeof stack, BEDROCK_THREAD_INPUT, discover, NULL)
        < 0)
        bedrock_die("input: cannot start device discovery");
}

void input_open(const struct display_mode* mode) {
    width = mode->w;
    height = mode->h;
    pointer_x = (int32_t)(width / 2); /* the pointer's home until the device says
                                         (docs/m5.md 3) */
    pointer_y = (int32_t)(height / 2);
    /* Setup is single-threaded. Discover the panel and power button
     * before launching cells, and avoid a thread for a ready Mac port. */
    if (scan()) {
        discovery_report();
        return;
    }
    scan_fd = linux_timerfd_create(LINUX_CLOCK_MONOTONIC, LINUX_TFD_CLOEXEC);
    if (scan_fd < 0) {
        bedrock_die("input: timerfd_create failed");
    }
    struct linux_itimerspec its = {
        .interval = { .sec = 0, .nsec = INPUT_SCAN_NS },
        .value = { .sec = 0, .nsec = INPUT_SCAN_NS },
    };
    if (linux_timerfd_settime(scan_fd, &its) < 0) {
        bedrock_die("input: timerfd_settime failed");
    }
}

void input_pointer_set(int32_t x, int32_t y) {
    pointer_x = x;
    pointer_y = y;
    fraction_x = fraction_y = 0;
}

void input_pointer(int32_t* x, int32_t* y) {
    *x = pointer_x;
    *y = pointer_y;
}

/* Without a holder a record has nowhere to go: the console says so once,
 * and shows what a holder would have seen. */
static void say_record(const struct sys_input* r) {
    if (!said_no_holder) {
        print_str(BEDROCK_STDERR, "bedrock: input: no holder: records go to the console\n");
        said_no_holder = 1;
    }
    print_str(BEDROCK_STDERR, "bedrock: input: ");
    switch (r->kind) {
        case SYS_INPUT_TOUCH:       print_str(BEDROCK_STDERR, "touch"); break;
        case SYS_INPUT_MOVE:        print_str(BEDROCK_STDERR, "move"); break;
        case SYS_INPUT_COMPOSITION: print_str(BEDROCK_STDERR, "composition"); break;
        case SYS_INPUT_BUTTON:
            print_str(BEDROCK_STDERR, r->value ? "button down " : "button up ");
            break;
        case SYS_INPUT_WHEEL:
            print_str(BEDROCK_STDERR, r->code == 0 ? "wheel " : "wheel sideways ");
            break;
        case SYS_INPUT_KEY:
            print_str(
                BEDROCK_STDERR,
                r->value == 1   ? "key down "
                : r->value == 0 ? "key up "
                                : "key repeat ");
            break;
        default: bedrock_die("bug: an input record of no kind");
    }
    if (r->kind == SYS_INPUT_BUTTON || r->kind == SYS_INPUT_KEY) {
        print_u64(BEDROCK_STDERR, r->code);
    } else if (r->kind == SYS_INPUT_WHEEL) {
        print_i64(BEDROCK_STDERR, r->value);
    }
    print_str(BEDROCK_STDERR, " at ");
    print_i64(BEDROCK_STDERR, r->x);
    print_str(BEDROCK_STDERR, ",");
    print_i64(BEDROCK_STDERR, r->y);
    print_str(BEDROCK_STDERR, "\n");
}

void input_inject(struct sys_input* r) {
    if (!bedrock_locked()) {
        bedrock_die("bug: an injected record without the lock");
    }
    input_key_resolve(r, &held_keys);
    if (r->kind != SYS_INPUT_COMPOSITION) {
        r->x_fraction = fraction_x;
        r->y_fraction = fraction_y;
    }
    if (bedrock_input_holder == NULL) {
        say_record(r);
        return;
    }
    cell_input(bedrock_input_holder, r);
}

static uint64_t dropped_before; /* by holders that are gone */

void input_holder_gone(const struct cell* c) {
    dropped_before += cell_input_dropped(c);
    input_caret(&(struct sys_input_caret){ 0 });
}

void input_report(void) {
    uint64_t dropped = dropped_before;
    if (bedrock_input_holder != NULL) {
        dropped += cell_input_dropped(bedrock_input_holder);
    }
    if (dropped != 0) {
        print_str(BEDROCK_STDERR, "bedrock: input: ");
        print_u64(BEDROCK_STDERR, dropped);
        print_str(BEDROCK_STDERR, " records dropped: a holder was slow\n");
    }
}

/* The port normalizes against the full view extent. Preserve the
 * remainder for surfaces larger than the memory Display. An evdev
 * axis instead maps its two endpoints to the first and last pixels. */
static int32_t scaled(
    int32_t v, const struct input_absinfo* a, uint32_t size, int port, uint32_t* fraction) {
    if (v < a->minimum)
        v = a->minimum;
    if (v > a->maximum)
        v = a->maximum;
    uint64_t range = (uint64_t)((int64_t)a->maximum - a->minimum);
    uint64_t offset = (uint64_t)((int64_t)v - a->minimum);
    uint64_t n = offset * (port ? size : size - 1);
    if (port && offset == range) {
        *fraction = 65535;
        return (int32_t)(size - 1);
    }
    *fraction = (uint32_t)(((n % range) << 16) / range);
    return (int32_t)(n / range);
}

/* An input report can span reads. A button or wheel before SYN_REPORT
 * already carries the new axes. Publish them together with the record
 * under the same lock as INPUT_WRITE and the script. The caller holds
 * it across every record of a Quartz sample. */
static void device_record(struct device* d, struct sys_input* r) {
    if (port_review && r->kind == SYS_INPUT_BUTTON && r->code <= SYS_BUTTON_RIGHT) {
        if (r->value)
            d->buttons |= 1u << r->code;
        else if (d->buttons & (1u << r->code))
            d->buttons &= ~(1u << r->code);
        else
            return; /* review already released this device's button */
    }
    if (d->direct
        && (r->kind == SYS_INPUT_MOVE || r->kind == SYS_INPUT_BUTTON || r->kind == SYS_INPUT_WHEEL))
        r->pointer_source = SYS_POINTER_TOUCH;
    if (d->moved_x)
        pointer_x = scaled(d->x.value, &d->x, width, d->port, &fraction_x);
    if (d->moved_y)
        pointer_y = scaled(d->y.value, &d->y, height, d->port, &fraction_y);
    input_pointer(&r->x, &r->y);
    input_inject(r);
}

static void contact_axis(struct contacts* t, uint16_t code, int32_t value) {
    if (code == ABS_MT_SLOT)
        t->slot = (uint32_t)value;
    if (t->slot >= SYS_TOUCH_SLOTS)
        return;
    struct sys_touch* p = &t->points[t->slot];
    if (code == ABS_MT_TRACKING_ID) {
        p->id = value < 0 ? 0 : (uint32_t)value + 1;
        t->changed = true;
    } else if (code == ABS_MT_POSITION_X) {
        p->x = value;
    } else if (code == ABS_MT_POSITION_Y) {
        p->y = value;
    }
}

static void contact_event(
    const struct contacts* t,
    uint64_t               now,
    uint32_t               kind,
    uint32_t               code,
    int32_t                value,
    uint32_t               phase) {
    struct sys_input r = {
        .time_ns = now,
        .kind = kind,
        .code = code,
        .value = value,
        .wheel_phase = phase,
        .pointer_source = SYS_POINTER_TOUCH + t->device
    };
    /* A KVM or paired input record can have moved the shared pointer. */
    input_pointer_set(t->pointer_x, t->pointer_y);
    input_pointer(&r.x, &r.y);
    input_inject(&r);
}

static uint32_t wheel_axis(uint32_t count) {
    return count == 4 ? SYS_WHEEL_SKY : count == 3 ? SYS_WHEEL_PAN : 0;
}

/* The initial press waits for motion or lift so adding a second finger
 * does not click whatever is under the first. The scroll target stays
 * at the initial centroid. Changing fingers never jumps the content. */
static void contact_report(struct contacts* t, uint64_t now, uint32_t count, int32_t x, int32_t y) {
    uint32_t old = t->count;
    bool     changed = t->changed;
    t->changed = false;
    t->count = count;
    if (changed || count != old) {
        if (old == 1 && !count && !t->lifted && !t->pressed) {
            contact_event(t, now, SYS_INPUT_BUTTON, SYS_BUTTON_LEFT, 1, 0);
            t->pressed = true;
        }
        if (t->pressed)
            contact_event(t, now, SYS_INPUT_BUTTON, SYS_BUTTON_LEFT, 0, 0);
        if (t->scrolling)
            contact_event(
                t,
                now,
                SYS_INPUT_WHEEL,
                wheel_axis(old),
                0,
                count ? SYS_WHEEL_CANCEL : SYS_WHEEL_END);
        t->pressed = t->scrolling = false;
        t->lifted = count && (t->lifted || count < old || count > 4);
        if (!count || t->lifted)
            return;
        t->x = x;
        t->y = y;
        t->pointer_x = x;
        t->pointer_y = y;
        contact_event(t, now, SYS_INPUT_MOVE, 0, 0, 0);
        return;
    }
    if (!count || t->lifted)
        return;
    int32_t dx = x - t->x, dy = y - t->y;
    if (count == 3)
        dy = 0;
    if (count == 4)
        dx = 0;
    if (!dx && !dy)
        return;
    if (!t->pressed && !t->scrolling && dx > -5 && dx < 5 && dy > -5 && dy < 5)
        return;
    t->x = x;
    t->y = y;
    if (count == 1) {
        if (!t->pressed)
            contact_event(t, now, SYS_INPUT_BUTTON, SYS_BUTTON_LEFT, 1, 0);
        t->pressed = true;
        t->pointer_x = x;
        t->pointer_y = y;
        contact_event(t, now, SYS_INPUT_MOVE, 0, 0, 0);
    } else {
        uint32_t phase = t->scrolling ? SYS_WHEEL_CHANGE : SYS_WHEEL_BEGIN;
        if (dy)
            contact_event(t, now, SYS_INPUT_WHEEL, wheel_axis(count), dy, phase);
        if (dx)
            contact_event(
                t,
                now,
                SYS_INPUT_WHEEL,
                count == 3 ? SYS_WHEEL_PAN : 1,
                dx,
                dy ? SYS_WHEEL_CHANGE : phase);
        t->scrolling = true;
    }
}

static void contacts_sync(struct device* d, uint64_t now) {
    struct contacts* t = &d->contacts;
    struct sys_input frame = { .kind = SYS_INPUT_TOUCH, .time_ns = now, .code = t->device };
    uint32_t         fraction;
    int64_t          x = 0, y = 0;
    uint32_t         count = 0;
    for (uint32_t i = 0; i < SYS_TOUCH_SLOTS; i++) {
        if (t->points[i].id) {
            frame.touches[i] = (struct sys_touch){
                .id = t->points[i].id,
                .x = scaled(t->points[i].x, &d->x, width, 0, &fraction),
                .y = scaled(t->points[i].y, &d->y, height, 0, &fraction)
            };
            x += t->points[i].x;
            y += t->points[i].y;
            count++;
        }
    }
    int32_t px = count ? scaled((int32_t)(x / count), &d->x, width, 0, &fraction) : 0;
    int32_t py = count ? scaled((int32_t)(y / count), &d->y, height, 0, &fraction) : 0;
    /* The emulated release must precede the empty frame so the display
     * owner can suppress the whole click for a direct-touch target. */
    bool publish = !t->blocked && (count || t->count);
    contact_report(t, now, count, px, py);
    if (!count)
        t->blocked = false;
    if (publish) {
        input_pointer(&frame.x, &frame.y);
        input_inject(&frame);
    }
}

/* A review interrupts a gesture but evdev keeps reporting the same
 * slots. Keep their coordinates and ignore held fingers until lift. */
static void contacts_release(struct contacts* t, uint64_t now) {
    if (t->pressed)
        contact_event(t, now, SYS_INPUT_BUTTON, SYS_BUTTON_LEFT, 0, 0);
    if (t->scrolling)
        contact_event(t, now, SYS_INPUT_WHEEL, wheel_axis(t->count), 0, SYS_WHEEL_CANCEL);
    t->pressed = t->scrolling = false;
    if (t->count && !t->blocked) {
        struct sys_input end = { .kind = SYS_INPUT_TOUCH, .time_ns = now, .code = t->device };
        input_pointer(&end.x, &end.y);
        input_inject(&end);
    }
    t->blocked = t->lifted = t->count != 0 || t->changed;
}

/* A dropped report loses the association between slots and fingers.
 * Release any capture and wait for all fingers to leave the glass. */
static void contacts_cancel(struct contacts* t, uint64_t now) {
    contacts_release(t, now);
    memset(t, 0, sizeof *t);
    t->enabled = t->dropped = true;
}

static void event(struct device* d, const struct input_event* e, uint64_t now) {
    struct sys_input r;
    memset(&r, 0, sizeof r);
    r.time_ns = now;
    if (d->contacts.enabled) {
        if (e->type == EV_SYN && e->code == SYN_DROPPED) {
            contacts_cancel(&d->contacts, now);
            return;
        }
        if (d->contacts.dropped) {
            if (e->type == EV_SYN && e->code == SYN_REPORT)
                contacts_restore(d);
            return;
        }
        if (e->type == EV_KEY && e->code == BTN_TOUCH)
            return;
        if (e->type == EV_ABS || e->type == EV_SYN) {
            if (e->type == EV_ABS)
                contact_axis(&d->contacts, e->code, e->value);
            else if (e->code == SYN_REPORT)
                contacts_sync(d, now);
            return;
        }
    }
    switch (e->type) {
        case EV_ABS:
            if (d->has_abs && e->code == ABS_X) {
                d->x.value = e->value;
                d->moved_x = 1;
            } else if (d->has_abs && e->code == ABS_Y) {
                d->y.value = e->value;
                d->moved_y = 1;
            }
            return;
        case EV_SYN:
            if (e->code != SYN_REPORT)
                return;
            if (d->moved_x || d->moved_y) {
                r.kind = SYS_INPUT_MOVE;
                device_record(d, &r);
                d->moved_x = d->moved_y = 0;
            }
            if (d->touch_pending) {
                r.kind = SYS_INPUT_BUTTON;
                r.code = SYS_BUTTON_LEFT;
                r.value = d->touch_down;
                device_record(d, &r);
                d->touch_pending = 0;
            }
            return;
        case EV_KEY:
            /* Linux sends BTN_TOUCH before ABS_X/Y. A tap belongs at the
             * new position even if an unchanged axis was omitted. */
            if (d->has_abs && e->code == BTN_TOUCH) {
                d->touch_pending = 1;
                d->touch_down = e->value != 0;
                if (d->touch_down)
                    d->moved_x = d->moved_y = 1;
                return;
            }
            if (e->code == BTN_LEFT || e->code == BTN_RIGHT || e->code == BTN_MIDDLE) {
                r.kind = SYS_INPUT_BUTTON;
                r.code = e->code == BTN_LEFT ? SYS_BUTTON_LEFT
                       : e->code == BTN_RIGHT
                           ? SYS_BUTTON_RIGHT
                           : SYS_BUTTON_MIDDLE;
                r.value = e->value != 0;
            } else if (e->code <= KEY_MAX && e->value >= 0 && e->value <= 2) {
                r.kind = SYS_INPUT_KEY;
                r.code = e->code;
                r.value = e->value;
            } else {
                return; /* a key the table does not have */
            }
            device_record(d, &r);
            return;
        case EV_REL:
            if (e->code == REL_WHEEL || e->code == REL_HWHEEL) {
                r.kind = SYS_INPUT_WHEEL;
                r.code = e->code == REL_WHEEL ? 0 : 1;
                if (d->port) {
                    r.value = e->value;
                } else {
                    /* A device's value is not trusted: the product is taken
                     * wide and held to what the record's field holds. */
                    int64_t v = (int64_t)e->value * WHEEL_NOTCH;
                    r.value = v > 2147483647 ? 2147483647
                            : v < -2147483647 - 1
                                ? -2147483647 - 1
                                : (int32_t)v;
                }
                device_record(d, &r);
            }
            return;
        default: return; /* misc, led, repeat settings: not input */
    }
}

static void native_mark(const struct port_mark* m, uint64_t now) {
    struct sys_input r = {
        .kind = SYS_INPUT_COMPOSITION,
        .code = m->event.code,
        .start = m->start,
        .end = m->end,
        .before = m->before,
        .text_size = m->size,
        .time_ns = now
    };
    memcpy(r.mark, m->text, sizeof r.mark);
    if (!input_mark_valid(&r) || m->event.value == 0)
        return;
    bedrock_lock();
    if ((uint32_t)m->event.value == caret_latest.generation
        && (caret_latest.field == 1 || caret_latest.field == 2))
    {
        input_pointer(&r.x, &r.y);
        r.mark_generation = holder_generation;
        input_inject(&r);
    }
    bedrock_unlock();
}

/* The coordinates, button or wheel axes all belong to one Quartz sample.
 * Use the same scaling and routing as evdev, with the sample's own time. */
static void port_pointer(struct device* d, const struct port_pointer* p) {
    uint64_t ns = time_from_host(p->uptime_ns);
    d->x.value = p->x;
    d->y.value = p->y;
    d->moved_x = d->moved_y = 1;
    uint32_t phase = p->event.code == 0 ? (uint32_t)p->event.value : 0;
    if (p->wheel_x || p->wheel_y || phase) {
        /* Give a vertical gesture first refusal of a diagonal sample.
         * Begin on its first axis and end on its last. */
        struct sys_input r = { .kind = SYS_INPUT_WHEEL, .time_ns = ns, .wheel_phase = phase };
        if (p->wheel_y || !p->wheel_x) {
            r.code = 0;
            r.value = p->wheel_y;
            if (p->wheel_x && (phase == SYS_WHEEL_END || phase == SYS_WHEEL_CANCEL))
                r.wheel_phase = SYS_WHEEL_CHANGE;
            device_record(d, &r);
        }
        if (p->wheel_x) {
            r.code = 1;
            r.value = p->wheel_x;
            r.wheel_phase = p->wheel_y && phase == SYS_WHEEL_BEGIN ? SYS_WHEEL_CHANGE : phase;
            device_record(d, &r);
        }
        d->moved_x = d->moved_y = 0;
        return;
    }
    event(d, &(struct input_event){ .type = EV_SYN, .code = SYN_REPORT }, ns);
    uint16_t code = p->event.code;
    if (code == BTN_LEFT || code == BTN_RIGHT || code == BTN_MIDDLE)
        event(
            d, &(struct input_event){ .type = EV_KEY, .code = code, .value = p->event.value }, ns);
}

/* A virtio-console read can split a record anywhere. Accumulate one
 * header and its optional tail before delivering anything. */
static void port_read(struct device* d, uint64_t now) {
    uint8_t bytes[EVENTS_MAX * sizeof(struct port_event)];
    int64_t n = linux_read(d->fd, bytes, sizeof bytes);
    if (n == -LINUX_EAGAIN || n == -LINUX_EINTR)
        return;
    if (n < 0)
        bedrock_die("input: port read failed");
    for (uint32_t i = 0; i < (uint32_t)n; i++) { /* Bound: sizeof bytes. */
        d->partial[d->have++] = bytes[i];
        if (d->have < sizeof(struct port_event))
            continue;
        struct port_event h;
        memcpy(&h, d->partial, sizeof h);
        if (h.type == PORT_POINTER) {
            if (d->have != sizeof(struct port_pointer))
                continue;
            struct port_pointer p;
            memcpy(&p, d->partial, sizeof p);
            bedrock_lock();
            port_pointer(d, &p);
            bedrock_unlock();
        } else if (h.type == PORT_KEY) {
            if (d->have != sizeof(struct port_key))
                continue;
            struct port_key k;
            memcpy(&k, d->partial, sizeof k);
            struct sys_input r = {
                .kind = SYS_INPUT_KEY,
                .code = h.code,
                .value = h.value,
                .logical = k.logical,
                .text_size = k.text_size,
                .time_ns = now
            };
            memcpy(r.text, k.text, sizeof r.text);
            if (r.code && r.code <= KEY_MAX && r.value >= 0 && r.value <= 2 && r.logical
                && input_key_valid(&r))
            {
                if (r.logical == 'v' && r.value == 1)
                    r.paste_ticket = k.ticket;
                bedrock_lock();
                device_record(d, &r);
                bedrock_unlock();
            }
        } else if (h.type == PORT_MARK) {
            if (d->have != sizeof(struct port_mark))
                continue;
            struct port_mark mark;
            memcpy(&mark, d->partial, sizeof mark);
            native_mark(&mark, now);
        } else {
            struct input_event e = { .type = h.type, .code = h.code, .value = h.value };
            bedrock_lock();
            event(d, &e, now);
            bedrock_unlock();
        }
        d->have = 0;
    }
}

/* End any capture before covering the desktop, even if the release
 * arrives on the review page. Discard unfinished single-touch taps. */
static void review_interrupt(struct device* d, uint64_t now) {
    if (d->contacts.enabled)
        contacts_release(&d->contacts, now);
    d->touch_pending = d->moved_x = d->moved_y = 0;
    for (uint32_t code = SYS_BUTTON_LEFT; code <= SYS_BUTTON_RIGHT; code++) {
        if (d->buttons & (1u << code)) {
            struct sys_input release = { .time_ns = now, .kind = SYS_INPUT_BUTTON, .code = code };
            device_record(d, &release);
        }
    }
}

/* Only startup reads this menu, before cells, the agent and the scanner.
 * Keep the three rows in sync with host/pi5/logo.swift. */
enum boot_touch { CLEAR, CORNERS, CONTINUE, PREVIOUS, PI_OS, OTHER };

static enum boot_touch boot_target(struct device* d) {
    uint32_t n = 0, sides = 0;
    int32_t  x = 0, y = 0;
    for (uint32_t i = 0; i < SYS_TOUCH_SLOTS; i++) {
        const struct sys_touch* p = &d->contacts.points[i];
        if (!p->id)
            continue;
        uint32_t fraction;
        x = scaled(p->x, &d->x, width, 0, &fraction);
        y = scaled(p->y, &d->y, height, 0, &fraction);
        if (y < 120)
            sides |= x < 144 ? 1 : x >= 1136 ? 2 : 0;
        n++;
    }
    if (!n)
        return CLEAR;
    if (n == 2 && sides == 3)
        return CORNERS;
    if (n == 1 && x >= 208 && x < 1072) {
        if (y >= 204 && y < 304)
            return CONTINUE;
        if (y >= 332 && y < 432)
            return PREVIOUS;
        if (y >= 460 && y < 560)
            return PI_OS;
    }
    return OTHER;
}

#define BOOT_GESTURE_NS UINT64_C(2500000000)
/* Only the main thread arms and consumes this deadline. */
static uint64_t boot_until;

/* Before an unconfirmed selection, wait only for the corners. In the
 * menu require clear glass and a fresh press and release on one row.
 * Leave time for the paired watchdog helper to start. */
static enum boot_touch boot_touch_wait(struct device* d, uint64_t deadline) {
    bool             menu = deadline == 0;
    struct contacts* t = &d->contacts;
    enum boot_touch  held = boot_target(d) == CLEAR ? CLEAR : OTHER;
    uint64_t         visible = bedrock_now_ns() + 100000000;
    if (menu)
        deadline = visible + UINT64_C(10000000000);
    struct linux_pollfd poll = { .fd = (int32_t)d->fd, .events = LINUX_POLLIN };
    for (uint32_t i = 0; i < 16384; i++) {
        uint64_t now = bedrock_now_ns();
        if (now >= deadline)
            break;
        struct linux_timespec wait = {
            .sec = (int64_t)((deadline - now) / 1000000000),
            .nsec = (int64_t)((deadline - now) % 1000000000)
        };
        if (linux_ppoll(&poll, 1, &wait) != 1 || poll.revents != LINUX_POLLIN)
            break;
        struct input_event e;
        if (linux_read(d->fd, &e, sizeof e) != sizeof e || bedrock_now_ns() >= deadline)
            break;
        if (e.type == EV_ABS)
            contact_axis(t, e.code, e.value);
        if (e.type != EV_SYN)
            continue;
        if (e.code == SYN_DROPPED)
            break;
        if (e.code != SYN_REPORT)
            continue;
        uint64_t        stamp = (uint64_t)e.sec * 1000000000 + (uint64_t)e.usec * 1000;
        enum boot_touch hit = boot_target(d);
        if (!menu) {
            if (hit == CORNERS)
                return CORNERS;
            t->changed = false;
            continue;
        }
        if (hit == CLEAR) {
            if (held == CONTINUE || held == PREVIOUS || held == PI_OS)
                return held;
            held = CLEAR;
        } else if (held == CLEAR && stamp >= visible && t->changed) {
            held = hit;
        } else if (hit != held || t->changed) {
            held = OTHER;
        }
        t->changed = false;
    }
    return CONTINUE;
}

/* No discovery worker exists yet. Only a missing panel needs another
 * scan. Share the gesture budget with discovery and sample held slots
 * even if the controller registered after devices_open. */
static struct device* boot_panel(uint64_t deadline) {
    for (uint32_t attempt = 0; attempt <= INPUT_SCAN_TRIES; attempt++) {
        for (uint32_t i = 0; i < count; i++)
            if (devices[i].review_panel && devices[i].contacts.enabled)
                return &devices[i];
        uint64_t now = bedrock_now_ns();
        if (now >= deadline || scan_fd < 0 || attempt == INPUT_SCAN_TRIES)
            break;
        uint64_t              left = deadline - now;
        struct linux_timespec wait = {
            .nsec = (int64_t)(left < INPUT_SCAN_NS ? left : INPUT_SCAN_NS)
        };
        if (linux_ppoll(NULL, 0, &wait) != 0 || bedrock_now_ns() >= deadline)
            break;
        (void)scan();
    }
    return NULL;
}

bool input_boot_previous(bool confirmed, bool menu) {
    uint64_t       deadline = bedrock_now_ns() + BOOT_GESTURE_NS;
    struct device* d = boot_panel(deadline);
    if (!d)
        return false;
    contacts_restore(d);
    if (!menu && bedrock_now_ns() >= deadline)
        return false;
    if (!menu && boot_target(d) != CORNERS) {
        if (confirmed) {
            boot_until = deadline;
            return false;
        }
        if (boot_touch_wait(d, deadline) != CORNERS) {
            contacts_restore(d);
            return false;
        }
    }
    display_recovery(true);
    print_str(BEDROCK_STDERR, "operator: boot menu\n");
    enum boot_touch choice = boot_touch_wait(d, 0);
    if (choice == PI_OS) {
        print_str(BEDROCK_STDERR, "operator: start Pi OS\n");
        bedrock_lock();
        bedrock_exit(0);
    }
    contacts_restore(d);
    display_recovery(false);
    print_str(
        BEDROCK_STDERR,
        choice == PREVIOUS ? "operator: previous desktop\n" : "operator: continue\n");
    return choice == PREVIOUS;
}

enum { F9 = 67, F10 = 68, F11 = 87, F12 = 88 }; /* linux/input-event-codes.h */

static uint16_t review_target(int32_t x, int32_t y) {
    if (y < REVIEW_TOP || y >= REVIEW_BOTTOM)
        return 0;
    if (x >= REVIEW_CLOSE && x < REVIEW_CLOSE + REVIEW_WIDTH)
        return F12;
    if (x >= REVIEW_PREPARE && x < REVIEW_PREPARE + REVIEW_WIDTH)
        return F11;
    if (x >= REVIEW_SELECT && x < REVIEW_SELECT + REVIEW_WIDTH)
        return F10;
    return 0;
}

/* Only the built-in panel's evdev frames reach this point. Opening
 * requires both bottom corners. In review a fresh single contact
 * must stay inside one button. Send its down time, never its lift
 * time, so a page presented in between cannot accept the tap. */
static uint16_t review_touch(struct device* d, uint32_t toggles, uint64_t* stamp) {
    struct contacts* t = &d->contacts;
    if (toggles > 1 || (!toggles && (!t->changed || t->blocked)))
        return 0;
    uint32_t n = 0, top = 0, bottom = 0;
    uint16_t key = 0;
    for (uint32_t i = 0; i < SYS_TOUCH_SLOTS; i++) {
        const struct sys_touch* p = &t->points[i];
        if (!p->id)
            continue;
        uint32_t fraction;
        int32_t  x = scaled(p->x, &d->x, width, 0, &fraction);
        int32_t  y = scaled(p->y, &d->y, height, 0, &fraction);
        uint32_t side = x < 96 ? 1 : x >= 1184 ? 2 : 0;
        if (y < 96)
            top |= side;
        if (y >= 624)
            bottom |= side;
        key = review_target(x, y);
        n++;
    }
    if (!toggles)
        return n == 2 && bottom == 3 ? F12 : 0;
    /* A deliberate chord, independent of any request from Home.
     * Hold both top corners for a second, then lift. */
    if (d->touch_key == F9 && n < 2 && *stamp >= d->touch_start + 1000000000)
        bedrock_restart_panel(false);
    if (!n && t->count == 1) {
        uint16_t tap = d->touch_key;
        d->touch_key = 0;
        *stamp = d->touch_start;
        return tap == F9 ? 0 : tap;
    }
    if (n == 2 && top == 3)
        key = F9;
    else if (n != 1)
        key = 0;
    if (t->changed && ((!t->count && n == 1) || (key == F9 && t->count < 2))) {
        d->touch_key = key;
        d->touch_start = *stamp;
    } else if (t->changed || d->touch_key != key) {
        d->touch_key = 0;
    }
    return 0;
}

static void review_toggle(uint64_t stamp, uint64_t now, uint32_t* toggles) {
    if (port_review_key(F12, stamp)) {
        (*toggles)++;
        for (uint32_t i = 0; i < count; i++) {
            devices[i].touch_key = 0;
            review_interrupt(&devices[i], now);
        }
    }
}

/* The GT911 can miss fingers already down at power-on. Accept a
 * fresh chord while the logo is up. Only on this rare path consult
 * the presenter's first modeset marker. Restart before drawing the
 * menu so no cell, GPU service or gateway can see or answer it. */
static void boot_gesture(struct device* d, uint64_t now) {
    if (now >= boot_until) {
        boot_until = 0;
        return;
    }
    /* One corner may already be down at the initial slot snapshot.
     * A lost report disarms detection separately in review_event. */
    if (!d->contacts.changed || boot_target(d) != CORNERS)
        return;
    boot_until = 0;
    int64_t fd = linux_openat(LINUX_AT_FDCWD, "/review/started", LINUX_O_RDONLY);
    if (fd == -LINUX_ENOENT)
        bedrock_restart_panel(true);
    if (fd < 0 || linux_close(fd) < 0)
        bedrock_die("operator: cannot check panel presentation");
}

/* Reserve physical function keys only on an installed panel. Hold
 * ordinary input until the local review has actually left the screen. */
static bool review_event(struct device* d, const struct input_event* e, uint64_t now) {
    static uint32_t toggles;
    static uint64_t closed_at;
    if (toggles >= 2) {
        uint64_t ack = port_review_closed();
        if (ack) {
            toggles -= 2;
            closed_at = ack;
        }
    }
    uint64_t stamp = (uint64_t)e->sec * 1000000000 + (uint64_t)e->usec * 1000;
    if (e->type == EV_SYN && e->code == SYN_DROPPED) {
        if (d->review_panel)
            boot_until = 0;
        d->review_down = false;
        d->touch_key = 0;
    }
    if (d->review_panel && e->type == EV_SYN && e->code == SYN_REPORT && !d->contacts.dropped
        && stamp > closed_at)
    {
        if (!toggles && boot_until && d->contacts.enabled)
            boot_gesture(d, bedrock_now_ns());
        uint16_t key = review_touch(d, toggles, &stamp);
        if (key == F12)
            review_toggle(stamp, now, &toggles);
        else if (key)
            (void)port_review_key(key, stamp);
    }
    if (!d->has_abs && e->type == EV_KEY) {
        if (e->code == F9 && d->review_down && e->value == 1)
            bedrock_restart_panel(false);
        if (e->code == F12 || e->code == F11 || e->code == F10) {
            if (e->code == F12 && e->value != 2)
                d->review_down = e->value == 1;
            if (e->value == 1) {
                if (e->code == F12)
                    review_toggle(stamp, now, &toggles);
                else
                    (void)port_review_key(e->code, stamp);
            }
            return true;
        }
    }
    if (!toggles && stamp > closed_at)
        return false;
    /* Drain releases belonging to Home. Suppressing these would leave
     * a modifier held after closing review. */
    if (e->type == EV_KEY && e->value == 0 && e->code <= KEY_MAX && held_keys.logical[e->code])
        return false;
    /* evdev can omit an unchanged axis on the next touch. Retain the
     * sample locally without moving Home's pointer. */
    if (d->has_abs && e->type == EV_ABS) {
        if (e->code == ABS_X)
            d->x.value = e->value;
        if (e->code == ABS_Y)
            d->y.value = e->value;
    }
    if (d->contacts.enabled && (e->type == EV_ABS || e->type == EV_SYN)) {
        if (e->type == EV_ABS && e->code == ABS_MT_TRACKING_ID && e->value >= 0)
            d->contacts.blocked = d->contacts.lifted = true;
        return false;
    }
    return true;
}

static void input_read(struct device* d) {
    static struct input_event events[EVENTS_MAX];
    uint64_t                  now = bedrock_now_ns();
    if (d->port) {
        port_read(d, now);
        return;
    }
    int64_t n = linux_read(d->fd, events, sizeof events);
    /* evdev returns ENODEV on unplug. Closing retires the epoll watch
     * so losing a USB keyboard leaves the built-in touchscreen usable. */
    if (n == -LINUX_ENODEV) {
        if (d->contacts.enabled) {
            bedrock_lock();
            contacts_cancel(&d->contacts, now);
            bedrock_unlock();
        }
        if (linux_close(d->fd) < 0)
            bedrock_die("input: cannot close the departed event device");
        d->fd = -1;
        return;
    }
    if (n == -LINUX_EAGAIN) {
        return;
    }
    if (n < 0 || n % (int64_t)sizeof events[0] != 0) {
        bedrock_die("input: a read of the device failed, or gave a part of an event");
    }
    for (int64_t k = 0; k < n / (int64_t)sizeof events[0]; k++) { /* Bound: EVENTS_MAX */
        bedrock_lock();
        if (d->recovery) {
            /* A fresh press on the board, never the Mac or injected input.
             * Flush through the same path as a gateway halt. */
            if (events[k].type == EV_KEY && events[k].code == KEY_POWER && events[k].value == 1) {
                print_str(BEDROCK_STDERR, "bedrock: power button, restarting into Pi OS\n");
                bedrock_halt(0);
            }
        } else if (!port_review || !review_event(d, &events[k], now)) {
            event(d, &events[k], now);
        }
        bedrock_unlock();
    }
}

int input_script_readable(int64_t fd); /* bedrock/input_script.c */
int input_script_pending(void);

int input_pending(void) {
    return scan_fd >= 0 || count != 0 || input_script_pending();
}

int input_readable(int64_t fd, uint32_t signals) {
    /* Match publish before inspecting any new slot without the lock. */
    uint32_t n = __atomic_load_n(&count, __ATOMIC_ACQUIRE);
    for (uint32_t i = 0; i < n; i++) {
        if (devices[i].fd == fd) {
            if (devices[i].port) {
                /* HUP/ERR: retire this watch; they fire even with a zero mask. */
                if ((signals & ~(LINUX_EPOLLIN | LINUX_EPOLLOUT)) != 0) {
                    bedrock_lock();
                    caret_fd = -1;
                    caret_left = 0;
                    caret_watched = 0;
                    bedrock_unlock();
                    if (linux_close(fd) < 0)
                        bedrock_die("input: could not close the departed native port");
                    devices[i].fd = -1;
                    return 1;
                }
                bedrock_lock();
                caret_flush();
                bedrock_unlock();
            }
            input_read(&devices[i]);
            return 1;
        }
    }
    return input_script_readable(fd);
}
