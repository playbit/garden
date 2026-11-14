/* tests/deadline: how late a present can be. Holds the Display and, for
 * each of a few delays, presents 120 frames each `delay` ms after the
 * previous frame's vblank, and counts how many were shown at the next
 * vblank after the present and how many one or more later: where a
 * present stops making the next vblank is the display's deadline, which
 * on a device is how long the host takes to take a frame
 * (docs/measurements/m4-step-3-mac-window.md). A present that goes out
 * past a vblank, because its delay is longer than the display's period,
 * as most are at 120 Hz, or because the cell was late, is counted from
 * the next vblank after it, however close that is. Each line has when
 * the presents went out, the mean, then the soonest and the latest,
 * which show a row that lies either side of a vblank, as the 8 ms row
 * does at 120 Hz; and, when frames were late, the most time a present
 * had before a vblank that did not show its frame, which for a frame
 * more than one vblank late is the last of those: that much time was
 * not enough. Every time is by the cell's clock, read just before the
 * call that presents: a call held up on its way to sv looks like a
 * display that was late, and one such frame sets that number.
 *   ./run.sh compositor=0 display=1 _build/tests/deadline.bin */
#include "cell/cell.h"

#define SAY(s)           cell_write(s, sizeof s - 1)
#define FRAMES_PER_DELAY 120

static const uint32_t delays_ms[] = { 0, 4, 8, 10, 12, 13, 14, 15, 16 };

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what) {
    SAY("deadline: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static uint64_t clock_ns(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* A background whose hue says which delay this is, and a bar that moves
 * 8 pixels per frame, so the eye can judge the motion. */
static void paint(uint32_t* p, const struct sys_display_info* info, uint32_t delay, uint64_t f) {
    uint32_t stride = info->pitch / 4;
    uint32_t bg = 0xFF000000u | ((delay * 12) << 16) | ((64 + delay * 8) << 8) | (120 - delay * 6);
    uint32_t bar = (uint32_t)(f * 8 % (info->w - 40));
    for (uint32_t y = 0; y < info->h; y++) {
        for (uint32_t x = 0; x < info->w; x++) {
            p[y * stride + x] = x >= bar && x < bar + 40 ? 0xFFFFFFFFu : bg;
        }
    }
}

/* When the frame presented last was shown. What arrives before its frame
 * event is skipped: a record of the Input's, when a hand is at the window,
 * and a boot message meant for a compositor, which this test is not (a
 * client's Channel when other images are on the line), its capabilities
 * dropped. Bound: what is queued before the frame event, which sv delivers
 * ahead of records and messages (sv/cell.c, deliver_own). */
static uint64_t wait_frame(void) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind != SYS_EVENT_FRAME) {
        for (uint32_t i = 0; i < e->ncaps; i++) {
            cell_cap_drop((int64_t)e->caps[i]);
        }
        cell_event_done();
        e = cell_event_wait();
    }
    uint64_t v[3];
    memcpy(v, e->payload, sizeof v);
    cell_event_done();
    return v[1];
}

/* How many vblanks after the next one a frame was shown: 0 for the next
 * vblank after its present. Counted in the display's periods from last,
 * the vblank before: the present, at before, can make the vblank
 * (before - last) / period + 1 at the earliest, and the frame was shown
 * at the vblank (shown - last) / period, rounded, since two vblanks are a
 * whole number of periods apart but for the clock. */
static uint64_t vblanks_late(uint64_t last, uint64_t before, uint64_t shown, uint64_t period_ns) {
    uint64_t aimed = (before - last) / period_ns + 1;
    uint64_t got = (shown - last + period_ns / 2) / period_ns;
    return got > aimed ? got - aimed : 0;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_cap == 0) {
        fail("no boot endpoint: run with compositor=0");
    }
    const struct sys_event* e = cell_event_wait();
    struct sys_boot_message m;
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof m || e->ncaps == 0) {
        fail("the first message is not the Display");
    }
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_DISPLAY) {
        fail("the first message is not the Display");
    }
    int64_t display = (int64_t)e->caps[0];
    cell_event_done();
    /* The Input comes next (docs/m5.md 3). Held and never read: a hand's
     * records then come to this cell's queue, where wait_frame skips them;
     * with no holder sv says each on the console, under its lock. */
    e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof m || e->ncaps == 0) {
        fail("the second message is not the Input");
    }
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_INPUT) {
        fail("the second message is not the Input");
    }
    cell_event_done();
    struct sys_display_info info;
    if (cell_display_info(display, &info) != 0) {
        fail("DISPLAY_INFO");
    }
    uint32_t* buf[2];
    for (uint32_t i = 0; i < 2; i++) {
        buf[i] = cell_display_map(display, i, NULL);
        if (buf[i] == NULL) {
            fail("DISPLAY_MAP");
        }
    }
    SAY("deadline: a frame every ");
    put_u64(info.period_ns / 1000);
    SAY(" us; the clock is ");
    put_u64(clock_ns() / 1000000);
    SAY(" ms\n");
    uint64_t f = 0;
    paint(buf[0], &info, 0, f);
    if (cell_display_present(display, 0) <= 0) {
        fail("DISPLAY_PRESENT");
    }
    uint64_t last = wait_frame();
    for (uint32_t d = 0; d < sizeof delays_ms / sizeof delays_ms[0]; d++) {
        uint64_t delay_ns = (uint64_t)delays_ms[d] * 1000000;
        uint32_t one = 0;
        uint32_t two = 0;
        uint32_t more = 0;
        uint64_t max_us = 0;
        uint64_t late_sum = 0;          /* how long after the vblank the presents went out: */
        uint64_t late_min = UINT64_MAX; /* their sum, the soonest and the latest */
        uint64_t late_max = 0;
        uint64_t missed_us = 0; /* the most time a present had before a vblank it missed */
        for (uint32_t i = 0; i < FRAMES_PER_DELAY; i++) {
            f++;
            while (clock_ns() < last + delay_ns) {}
            paint(buf[f % 2], &info, delays_ms[d], f);
            uint64_t before = clock_ns();
            if (cell_display_present(display, (uint32_t)(f % 2)) <= 0) {
                fail("DISPLAY_PRESENT");
            }
            uint64_t out_us = (before - last) / 1000;
            late_sum += out_us;
            if (out_us < late_min) {
                late_min = out_us;
            }
            if (out_us > late_max) {
                late_max = out_us;
            }
            uint64_t shown = wait_frame();
            uint64_t late = vblanks_late(last, before, shown, info.period_ns);
            if (late == 0) {
                one++;
            } else if (late == 1) {
                two++;
            } else {
                more++;
            }
            if (late != 0) {
                /* From the present to the last vblank that did not show its frame: the
                 * next vblank after it, which vblanks_late aims for, and the late - 1
                 * after that one. */
                uint64_t to_next = info.period_ns - (before - last) % info.period_ns;
                uint64_t ahead_us = (to_next + (late - 1) * info.period_ns) / 1000;
                if (ahead_us > missed_us) {
                    missed_us = ahead_us;
                }
            }
            uint64_t us = (shown - last) / 1000;
            if (us > max_us) {
                max_us = us;
            }
            last = shown;
        }
        SAY("deadline: presents ");
        put_u64(late_sum / FRAMES_PER_DELAY);
        SAY(" us after the vblank, ");
        put_u64(late_min);
        SAY(" to ");
        put_u64(late_max);
        SAY(" (asked ");
        put_u64(delays_ms[d]);
        SAY(" ms): ");
        put_u64(one);
        SAY(" shown at the next vblank, ");
        put_u64(two);
        SAY(" one later, ");
        put_u64(more);
        SAY(" later still; the longest wait ");
        put_u64(max_us);
        SAY(" us");
        if (two + more != 0) {
            SAY("; a present had as much as ");
            put_u64(missed_us);
            SAY(" us before a vblank and missed it");
        }
        SAY("\n");
    }
    SAY("deadline: done\n");
}
