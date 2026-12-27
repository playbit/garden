/* bedrock/display.c: see bedrock/display.h. The frames and their numbers, the
 * vblank, a timer on a grid of 60 Hz, and the dump of presented frames as
 * PNG files with their hashes (docs/m4.md 2). */
#include "bedrock/display.h"

#include "cell/sys.h"
#include "bedrock/fb_abi.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/png.h"
#include "bedrock/print.h"
#include "bedrock/room.h"
#include "bedrock/sha256.h"
#include "bedrock/sim.h"
#include "bedrock/bedrock.h"
#include "bedrock/vm.h"

#define BUFFERS 2
/* The mode: the size vzrun's window has by default, at 60 Hz. */
#define MEMORY_W      1280
#define MEMORY_H      800
#define MEMORY_PERIOD 16666667

/* The 7-inch Touch Display 2 scans portrait. Keep the device and the
 * rotation buffer private to Bedrock, outside both Display grants. */
#define PANEL_W     720
#define PANEL_H     1280
#define PANEL_BYTES (PANEL_W * PANEL_H * 4)
_Static_assert(PANEL_H % 16 == 0, "whole columns in a rotation tile");
static int64_t  panel_fd = -1;
static uint8_t* panel_pixels;

static struct display_mode mode;
static uint8_t*            buffers[BUFFERS];
static uint64_t            buffer_size;
static uint64_t            presented;        /* frames presented so far: the last one's number */
static uint32_t            presented_buffer; /* the buffer the last one was presented from */
static uint64_t            in_flight;        /* presented and not yet on screen; 0 for none */
static uint64_t            shown;            /* the last frame on screen */
static uint64_t            shown_ns;
static uint32_t            shown_buffer; /* the buffer it is in */
static uint64_t            late_min_ns;  /* how late after the vblank its event was read */
static uint64_t            late_max_ns;
static uint64_t            late_sum_ns;
static uint64_t            late_count;
static int64_t             vblank_fd;     /* the vblank's timerfd */
static uint64_t            vblank_epoch;  /* the vblanks' grid starts here */
static uint64_t            vblank_due_ns; /* when the frame in flight is shown */
static uint64_t            frames_left;   /* presented frames still to dump */
static uint8_t*            scanlines;     /* a file's image: a filter byte and RGB per row */
static uint64_t            scanlines_size;

static uint64_t round_up(uint64_t n, uint64_t to) {
    return (n + to - 1) / to * to;
}

/* Seed fb0 before its first modeset. This is outside the Display frame
 * sequence and requires neither the store nor the GPU service. */
static void panel_logo(void) {
    enum { SIDE = 160 };
    uint32_t row[SIDE];
    int64_t  fd = linux_openat(LINUX_AT_FDCWD, "/logo.xrgb", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0) {
        print_str(BEDROCK_STDERR, "display: cannot open boot logo\n");
        return;
    }
    for (uint32_t y = 0; y < SIDE; y++) {
        uint32_t at = ((PANEL_H - SIDE) / 2 + y) * PANEL_W + (PANEL_W - SIDE) / 2;
        if (linux_read(fd, row, sizeof row) != sizeof row
            || linux_pwrite64(panel_fd, row, sizeof row, at * sizeof(uint32_t)) != sizeof row)
        {
            print_str(BEDROCK_STDERR, "display: incomplete boot logo\n");
            break;
        }
    }
    if (linux_close(fd) < 0)
        bedrock_die("display: cannot close boot logo");
}

void display_panel_open(int logo) {
    /* The DRM client can finish probing after init starts. */
    for (uint32_t i = 0; i < 50; i++) {
        panel_fd = linux_openat(LINUX_AT_FDCWD, "/dev/fb0", LINUX_O_RDWR | LINUX_O_CLOEXEC);
        if (panel_fd != -LINUX_ENOENT)
            break;
        struct linux_timespec wait = { .nsec = 100000000 };
        if (linux_ppoll(NULL, 0, &wait) < 0)
            bedrock_die("display: waiting for fb0 failed");
    }
    if (panel_fd < 0)
        bedrock_die("display: cannot open /dev/fb0");
    struct fb_var_screeninfo v;
    struct fb_fix_screeninfo f;
    if (linux_ioctl(panel_fd, FBIOGET_VSCREENINFO, &v) < 0
        || linux_ioctl(panel_fd, FBIOGET_FSCREENINFO, &f) < 0)
        bedrock_die("display: cannot read fb0 mode");
    if (v.xres != PANEL_W || v.yres != PANEL_H || v.xoffset || v.yoffset || v.bits_per_pixel != 32
        || v.nonstd || v.grayscale || v.transp.length || v.red.offset != 16 || v.green.offset != 8
        || v.blue.offset != 0 || v.red.length != 8 || v.green.length != 8 || v.blue.length != 8
        || v.red.msb_right || v.green.msb_right || v.blue.msb_right
        || f.type != FB_TYPE_PACKED_PIXELS || f.visual != FB_VISUAL_TRUECOLOR
        || f.line_length != PANEL_W * 4 || f.smem_len < PANEL_BYTES)
        bedrock_die("display: fb0 must be packed 720x1280 XRGB8888");
    if (logo)
        panel_logo();
    /* There is no fbcon to perform the initial modeset. Pan to the
     * existing origin once: Linux drm_fb_helper_pan_display commits the
     * framebuffer to the connector, even when both offsets are zero. */
    if (linux_ioctl(panel_fd, FBIOPAN_DISPLAY, &v) < 0)
        bedrock_die("display: cannot activate fb0");
    print_str(BEDROCK_STDERR, "bedrock: display: fb0, 1280x720 landscape on 720x1280 XRGB8888\n");
}

/* Rotate clockwise in tiles so the source rows stay hot. The paired
 * touchscreen overlay in linux/build.sh inverts X before swapping axes. */
static void panel_present(const uint32_t* src) {
    uint32_t* dst = (uint32_t*)panel_pixels;
    for (uint32_t x = 0; x < PANEL_H; x += 16) {
        for (uint32_t y = 0; y < PANEL_W; y++) {
            for (uint32_t k = x; k < x + 16; k++)
                dst[k * PANEL_W + (PANEL_W - 1 - y)] = src[y * PANEL_H + k];
        }
    }
    if (linux_pwrite64(panel_fd, dst, PANEL_BYTES, 0) != PANEL_BYTES)
        bedrock_die("display: incomplete frame written to fb0");
}

void display_recovery(bool show) {
    if (panel_fd < 0 || !panel_pixels)
        bedrock_die("display: no recovery panel");
    if (show) {
        int64_t fd = linux_openat(
            LINUX_AT_FDCWD, "/recovery.xrgb", LINUX_O_RDONLY | LINUX_O_CLOEXEC);
        if (fd < 0 || linux_read(fd, panel_pixels, PANEL_BYTES) != PANEL_BYTES
            || linux_close(fd) < 0)
            bedrock_die("display: cannot read recovery page");
    } else {
        memset(panel_pixels, 0, PANEL_BYTES);
    }
    if (linux_pwrite64(panel_fd, panel_pixels, PANEL_BYTES, 0) != PANEL_BYTES)
        bedrock_die("display: cannot write recovery page");
    if (!show)
        panel_logo();
}

void display_open(uint64_t frames) {
    int panel = panel_fd >= 0;
    mode.w = panel ? PANEL_H : MEMORY_W;
    mode.h = panel ? PANEL_W : MEMORY_H;
    mode.pitch = mode.w * 4;
    mode.period_ns = MEMORY_PERIOD;
    vblank_fd = linux_timerfd_create(LINUX_CLOCK_MONOTONIC, LINUX_TFD_CLOEXEC | LINUX_O_NONBLOCK);
    if (vblank_fd < 0) {
        bedrock_die("display: timerfd_create failed");
    }
    vblank_epoch = bedrock_now_ns();
    if (panel) {
        uint64_t bytes = round_up(PANEL_BYTES, SYS_MAP_ALIGN);
        if (vm_alloc_host(bytes, &panel_pixels) < 0)
            bedrock_die("display: cannot allocate panel buffer");
        room_own(panel_pixels, bytes, true);
    } else
        print_str(BEDROCK_STDERR, "bedrock: display: memory, 1280x800 at 60 Hz\n");
    /* The holder maps these shared buffers in whole Garden blocks. */
    buffer_size = round_up((uint64_t)mode.pitch * mode.h, SYS_BLOCK_SIZE);
    for (uint32_t i = 0; i < BUFFERS; i++) {
        if (vm_alloc_host(buffer_size, &buffers[i]) < 0) {
            bedrock_die("display: cannot allocate the frame buffers");
        }
        room_own(
            buffers[i], buffer_size, true); /* the host's when the holder draws (bedrock/room.h) */
    }
    frames_left = frames;
    if (frames != 0 || bedrock_sim) {
        scanlines_size = (uint64_t)mode.h * (1 + (uint64_t)mode.w * 3);
        if (vm_alloc_host(round_up(scanlines_size, SYS_MAP_ALIGN), &scanlines) < 0) {
            bedrock_die("display: cannot allocate the dump's image");
        }
        room_own(scanlines, round_up(scanlines_size, SYS_MAP_ALIGN), true);
    }
}

const struct display_mode* display_mode(void) {
    return &mode;
}

uint8_t* display_buffer(uint32_t i) {
    if (i >= BUFFERS) {
        bedrock_die("bug: no such display buffer");
    }
    return buffers[i];
}

uint64_t display_buffer_size(void) {
    return buffer_size;
}

int display_busy(void) {
    return in_flight != 0;
}

/* A grant ends before its holder can receive the next vblank. A timerfd
 * disarm clears an unread expiry (Linux timerfd_settime(2)); the event
 * loop may already have collected its epoll notification. */
void display_cancel(void) {
    if (in_flight == 0) {
        return;
    }
    struct linux_itimerspec off = { 0 };
    if (bedrock_sim) {
        sim_timer_set(SIM_VBLANK, 0);
    } else if (linux_timerfd_settime(vblank_fd, &off) < 0) {
        bedrock_die("display: could not cancel the last holder's vblank");
    }
    in_flight = 0;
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

/* Buffer i as PNG scanlines. */
static void scan(uint32_t i) {
    uint8_t* out = scanlines;
    for (uint32_t y = 0; y < mode.h; y++) {
        const uint8_t* row = buffers[i] + (uint64_t)y * mode.pitch;
        *out++ = 0; /* the filter: none */
        for (uint32_t x = 0; x < mode.w; x++) {
            *out++ = row[x * 4 + 2]; /* XRGB8888 in memory is B, G, R, X */
            *out++ = row[x * 4 + 1];
            *out++ = row[x * 4];
        }
    }
}

static void write_file(const char* path) {
    int64_t fd = linux_openat_create(path, 0644);
    if (fd < 0) {
        bedrock_die("display: cannot create a frame's file (its directory is made on the Mac)");
    }
    if (png_write(fd, scanlines, scanlines_size, mode.w, mode.h) < 0) {
        bedrock_die("display: cannot write a frame's file");
    }
    if (linux_close(fd) < 0) {
        bedrock_die("display: cannot close a frame's file");
    }
}

bool display_shot(const char* path) {
    if (shown == 0) {
        return false;
    }
    scan(shown_buffer);
    write_file(path);
    return true;
}

/* Frame n, presented from buffer i: its pixels written to the share,
 * then hashed and printed. A reader on the Mac opens the file when it
 * sees the line, so the file must be complete by then. The hash is of
 * the scanlines, so it does not depend on the pitch. */
static void dump(uint32_t i, uint64_t n) {
    static const char digits[] = "0123456789abcdef";
    scan(i);
    char path[64];
    frame_path(n, path, sizeof path);
    write_file(path);
    uint8_t hash[SHA256_SIZE];
    sha256(scanlines, scanlines_size, hash);
    char hex[16];
    for (uint32_t k = 0; k < 8; k++) {
        hex[2 * k] = digits[hash[k] >> 4];
        hex[2 * k + 1] = digits[hash[k] & 0xf];
    }
    print_str(BEDROCK_STDERR, "bedrock: frame ");
    print_u64(BEDROCK_STDERR, n);
    print_str(BEDROCK_STDERR, ": ");
    print_u64(BEDROCK_STDERR, mode.w);
    print_str(BEDROCK_STDERR, "x");
    print_u64(BEDROCK_STDERR, mode.h);
    print_str(BEDROCK_STDERR, " sha256 ");
    print_bytes(BEDROCK_STDERR, hex, sizeof hex);
    print_str(BEDROCK_STDERR, "\n");
}

uint64_t display_present(uint32_t i) {
    if (i >= BUFFERS || in_flight != 0) {
        bedrock_die("bug: a present while one is in flight");
    }
    if (panel_fd >= 0) {
        panel_present((const uint32_t*)buffers[i]);
        if (presented == 0)
            print_str(BEDROCK_STDERR, "bedrock: display: first frame written to fb0\n");
    }
    presented++;
    presented_buffer = i;
    in_flight = presented;
    /* Shown at the next vblank of the grid, like a real display. */
    uint64_t now = bedrock_now_ns();
    uint64_t k = (now - vblank_epoch) / MEMORY_PERIOD + 1;
    vblank_due_ns = vblank_epoch + k * MEMORY_PERIOD;
    struct linux_itimerspec its = {
        .interval = { .sec = 0, .nsec = 0 },
        .value = { .sec = 0, .nsec = (int64_t)(vblank_due_ns - now) },
    };
    if (bedrock_sim) {
        sim_presented(presented);
        sim_timer_set(SIM_VBLANK, vblank_due_ns);
    } else if (linux_timerfd_settime(vblank_fd, &its) < 0) {
        bedrock_die("display: timerfd_settime failed");
    }
    if (frames_left != 0) {
        frames_left--;
        dump(i, presented);
    }
    return presented;
}

int64_t display_fd(void) {
    return vblank_fd;
}

uint64_t display_shown(uint64_t* when_ns) {
    uint64_t expiries;
    int64_t  nread =
        bedrock_sim ? (int64_t)sizeof expiries : linux_read(vblank_fd, &expiries, sizeof expiries);
    if (nread == -LINUX_EAGAIN) {
        return 0;
    }
    if (nread != sizeof expiries) {
        bedrock_die("display: the vblank could not be read");
    }
    uint64_t n = in_flight;
    *when_ns = vblank_due_ns;
    if (n == 0) {
        return 0;
    }
    in_flight = 0;
    shown = n;
    shown_ns = *when_ns;
    shown_buffer = presented_buffer; /* one frame is in flight at a time */
    uint64_t now = bedrock_now_ns();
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
    print_str(BEDROCK_STDERR, "bedrock: display: ");
    print_u64(BEDROCK_STDERR, late_count);
    print_str(BEDROCK_STDERR, " frame events read after their vblank by min ");
    print_u64(BEDROCK_STDERR, late_min_ns / 1000);
    print_str(BEDROCK_STDERR, ", mean ");
    print_u64(BEDROCK_STDERR, late_sum_ns / late_count / 1000);
    print_str(BEDROCK_STDERR, ", max ");
    print_u64(BEDROCK_STDERR, late_max_ns / 1000);
    print_str(BEDROCK_STDERR, " us\n");
}

uint64_t display_presented(const uint8_t** pixels) {
    *pixels = presented == 0 ? NULL : buffers[presented_buffer];
    return presented;
}

uint64_t display_frame(uint64_t* when_ns) {
    *when_ns = shown_ns;
    return shown;
}
