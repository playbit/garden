/* sv/display.c: see sv/display.h. The frames and their numbers, the memory
 * display with its synthetic vblank, and the dump of presented frames as
 * PNG files with their hashes (docs/m4.md 2). */
#include "sv/display.h"

#include "cell/sys.h"
#include "sv/linux.h"
#include "sv/mem.h"
#include "sv/png.h"
#include "sv/print.h"
#include "sv/room.h"
#include "sv/sha256.h"
#include "sv/sv.h"
#include "sv/vm.h"

#define BUFFERS 2
/* The memory display: the mode vzrun's window has by default, at 60 Hz. */
#define MEMORY_W      1280
#define MEMORY_H      800
#define MEMORY_PERIOD 16666667

static struct display_mode mode;
static int                 has_device;
static uint8_t*            buffers[BUFFERS];
static uint64_t            buffer_size;
static uint64_t            presented;        /* frames presented so far: the last one's number */
static uint32_t            presented_buffer; /* the buffer the last one was presented from */
static uint64_t            in_flight;        /* presented and not yet on screen; 0 for none */
static uint64_t            shown;            /* the last frame on screen */
static uint64_t            shown_ns;
static uint64_t            late_min_ns; /* how late after the vblank its event was read */
static uint64_t            late_max_ns;
static uint64_t            late_sum_ns;
static uint64_t            late_count;
static int64_t             vblank_fd;     /* the memory display's timerfd */
static uint64_t            vblank_epoch;  /* the memory display's grid starts here */
static uint64_t            vblank_due_ns; /* when the frame in flight is shown */
static uint64_t            frames_left;   /* presented frames still to dump */
static uint8_t*            scanlines;     /* the dump's image: a filter byte and RGB per row */
static uint64_t            scanlines_size;

static uint64_t round_up(uint64_t n, uint64_t to) {
    return (n + to - 1) / to * to;
}

static void memory_display_open(void) {
    mode.w = MEMORY_W;
    mode.h = MEMORY_H;
    mode.pitch = MEMORY_W * 4;
    mode.period_ns = MEMORY_PERIOD;
    vblank_fd = linux_timerfd_create(LINUX_CLOCK_MONOTONIC, LINUX_TFD_CLOEXEC);
    if (vblank_fd < 0) {
        sv_die("display: timerfd_create failed");
    }
    vblank_epoch = sv_now_ns();
    print_str(SV_STDERR, "sv: display: memory, 1280x800 at 60 Hz\n");
}

void display_open(uint64_t frames) {
    if (drm_display_open(&mode)) {
        has_device = 1;
    } else {
        memory_display_open();
    }
    /* The holder's buffers: sv's own memory either way (sv/display.h on
     * why not the device's), a memslot like a Memory object's pages, in
     * whole blocks so that the host backs every 2 MiB of it with one
     * stage-2 entry (docs/measurements/m2-step-8-huge-pages.md): a memslot
     * that ends inside a block gets that block in pages, a nested fault
     * each. */
    buffer_size = round_up((uint64_t)mode.pitch * mode.h, SYS_BLOCK_SIZE);
    for (uint32_t i = 0; i < BUFFERS; i++) {
        if (vm_alloc_host(buffer_size, &buffers[i]) < 0) {
            sv_die("display: cannot allocate the frame buffers");
        }
        room_own(buffers[i], buffer_size); /* the host's when the holder draws (sv/room.h) */
    }
    frames_left = frames;
    if (frames != 0) {
        scanlines_size = (uint64_t)mode.h * (1 + (uint64_t)mode.w * 3);
        if (vm_alloc_host(round_up(scanlines_size, SYS_MEMSLOT_ALIGN), &scanlines) < 0) {
            sv_die("display: cannot allocate the dump's image");
        }
        room_own(scanlines, round_up(scanlines_size, SYS_MEMSLOT_ALIGN));
    }
}

const struct display_mode* display_mode(void) {
    return &mode;
}

int display_is_device(void) {
    return has_device;
}

uint8_t* display_buffer(uint32_t i) {
    if (i >= BUFFERS) {
        sv_die("bug: no such display buffer");
    }
    return buffers[i];
}

uint64_t display_buffer_size(void) {
    return buffer_size;
}

int display_busy(void) {
    return in_flight != 0;
}

/* The path of frame n's file: /garden/_build/frames/<n>.png. */
static void frame_path(uint64_t n, char* path, uint64_t size) {
    static const char dir[] = "/garden/_build/frames/";
    char              digits[20];
    uint64_t          d = sizeof digits;
    do {
        digits[--d] = (char)('0' + n % 10);
        n /= 10;
    } while (n != 0);
    uint64_t i = 0;
    for (uint64_t k = 0; k < sizeof dir - 1 && i < size - 1; k++) {
        path[i++] = dir[k];
    }
    for (; d < sizeof digits && i < size - 1; d++) {
        path[i++] = digits[d];
    }
    static const char ext[] = ".png";
    for (uint64_t k = 0; k < sizeof ext - 1 && i < size - 1; k++) {
        path[i++] = ext[k];
    }
    path[i] = 0;
}

/* Frame n, presented from buffer i: its pixels as PNG scanlines, hashed
 * and printed, written to the share. The hash is of the scanlines, so it
 * does not depend on the pitch. */
static void dump(uint32_t i, uint64_t n) {
    static const char digits[] = "0123456789abcdef";
    uint8_t*          out = scanlines;
    for (uint32_t y = 0; y < mode.h; y++) {
        const uint8_t* row = buffers[i] + (uint64_t)y * mode.pitch;
        *out++ = 0; /* the filter: none */
        for (uint32_t x = 0; x < mode.w; x++) {
            *out++ = row[x * 4 + 2]; /* XRGB8888 in memory is B, G, R, X */
            *out++ = row[x * 4 + 1];
            *out++ = row[x * 4];
        }
    }
    uint8_t hash[SHA256_SIZE];
    sha256(scanlines, scanlines_size, hash);
    char hex[16];
    for (uint32_t k = 0; k < 8; k++) {
        hex[2 * k] = digits[hash[k] >> 4];
        hex[2 * k + 1] = digits[hash[k] & 0xf];
    }
    print_str(SV_STDERR, "sv: frame ");
    print_u64(SV_STDERR, n);
    print_str(SV_STDERR, ": ");
    print_u64(SV_STDERR, mode.w);
    print_str(SV_STDERR, "x");
    print_u64(SV_STDERR, mode.h);
    print_str(SV_STDERR, " sha256 ");
    if (write_all(SV_STDERR, hex, sizeof hex) < 0) {
        sv_exit(SV_EXIT_SV_ERROR);
    }
    print_str(SV_STDERR, "\n");
    char path[64];
    frame_path(n, path, sizeof path);
    int64_t fd = linux_openat_create(path, 0644);
    if (fd < 0) {
        sv_die("display: cannot create the frame's file (run.sh makes _build/frames)");
    }
    if (png_write(fd, scanlines, scanlines_size, mode.w, mode.h) < 0) {
        sv_die("display: cannot write the frame's file");
    }
    if (linux_close(fd) < 0) {
        sv_die("display: cannot close the frame's file");
    }
}

uint64_t display_present(uint32_t i) {
    if (i >= BUFFERS || in_flight != 0) {
        sv_die("bug: a present while one is in flight");
    }
    presented++;
    presented_buffer = i;
    in_flight = presented;
    if (has_device) {
        drm_display_present(i, presented, buffers[i]);
    } else {
        /* Shown at the next vblank of the grid, like a real display. */
        uint64_t now = sv_now_ns();
        uint64_t k = (now - vblank_epoch) / MEMORY_PERIOD + 1;
        vblank_due_ns = vblank_epoch + k * MEMORY_PERIOD;
        struct linux_itimerspec its = {
            .interval = { .sec = 0, .nsec = 0 },
            .value = { .sec = 0, .nsec = (int64_t)(vblank_due_ns - now) },
        };
        if (linux_timerfd_settime(vblank_fd, &its) < 0) {
            sv_die("display: timerfd_settime failed");
        }
    }
    if (frames_left != 0) {
        frames_left--;
        dump(i, presented);
    }
    return presented;
}

int64_t display_fd(void) {
    return has_device ? drm_display_fd() : vblank_fd;
}

uint64_t display_shown(uint64_t* when_ns) {
    uint64_t n;
    if (has_device) {
        n = drm_display_shown(when_ns);
    } else {
        uint64_t expiries;
        if (linux_read(vblank_fd, &expiries, sizeof expiries) != sizeof expiries) {
            sv_die("display: the vblank could not be read");
        }
        n = in_flight;
        *when_ns = vblank_due_ns;
    }
    if (n == 0) {
        return 0;
    }
    if (n != in_flight) {
        sv_die("bug: the display showed a frame that was not in flight");
    }
    in_flight = 0;
    shown = n;
    shown_ns = *when_ns;
    uint64_t now = sv_now_ns();
    uint64_t late = now > *when_ns ? now - *when_ns : 0;
    if (late_count == 0 || late < late_min_ns) {
        late_min_ns = late;
    }
    if (late > late_max_ns) {
        late_max_ns = late;
    }
    late_sum_ns += late;
    late_count++;
    return n;
}

void display_report(void) {
    if (late_count == 0) {
        return;
    }
    print_str(SV_STDERR, "sv: display: ");
    print_u64(SV_STDERR, late_count);
    print_str(SV_STDERR, " frame events read after their vblank by min ");
    print_u64(SV_STDERR, late_min_ns / 1000);
    print_str(SV_STDERR, ", mean ");
    print_u64(SV_STDERR, late_sum_ns / late_count / 1000);
    print_str(SV_STDERR, ", max ");
    print_u64(SV_STDERR, late_max_ns / 1000);
    print_str(SV_STDERR, " us\n");
}

uint64_t display_presented(const uint8_t** pixels) {
    *pixels = presented == 0 ? NULL : buffers[presented_buffer];
    return presented;
}

uint64_t display_frame(uint64_t* when_ns) {
    *when_ns = shown_ns;
    return shown;
}
