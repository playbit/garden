/* tests/framebuffer: the smallest holder of the Display (docs/m4.md 2, 6;
 * acceptance 1 and 2). With compositor=0 it finds the Display as the
 * capability in the first message on its boot endpoint, maps both frame
 * buffers, and for FRAMES frames paints the buffer the display is not
 * showing, presents it and waits for the frame event. The picture is two
 * discs swinging around the middle on circles, one slow and one fast the
 * other way, over a dim gradient, so that a dropped or late frame shows as
 * a jump. The first three frames are reported one by one, the rest as a
 * summary of the intervals between frames, the paints and the presents.
 * With frames=<n>, Bedrock writes the first n as PNG files and prints their
 * hashes. */
#include "cell/cell.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define FRAMES   300 /* five seconds at 60 Hz */
#define REPORTED 3   /* frames reported one by one */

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
    SAY("framebuffer: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* sin of x in radians: x reduced to [-pi, pi], then folded onto
 * [-pi/2, pi/2], where the series to the ninth power is good to a
 * millionth. No libm in a cell. */
static float sine(float x) {
    const float pi = 3.14159265f;
    while (x > pi) {
        x -= 2 * pi;
    }
    while (x < -pi) {
        x += 2 * pi;
    }
    if (x > pi / 2) {
        x = pi - x;
    } else if (x < -pi / 2) {
        x = -pi - x;
    }
    float x2 = x * x;
    return x * (1 - x2 / 6 * (1 - x2 / 20 * (1 - x2 / 42 * (1 - x2 / 72))));
}

static float cosine(float x) {
    return sine(x + 1.57079633f);
}

/* A disc of radius r at (cx, cy), in color, over what is there. */
static void disc(
    uint32_t*                      p,
    const struct sys_display_info* info,
    int32_t                        cx,
    int32_t                        cy,
    int32_t                        r,
    uint32_t                       color) {
    uint32_t stride = info->pitch / 4;
    for (int32_t y = cy - r; y <= cy + r; y++) {
        if (y < 0 || y >= (int32_t)info->h) {
            continue;
        }
        for (int32_t x = cx - r; x <= cx + r; x++) {
            if (x < 0 || x >= (int32_t)info->w) {
                continue;
            }
            int32_t dx = x - cx;
            int32_t dy = y - cy;
            if (dx * dx + dy * dy <= r * r) {
                p[(uint32_t)y * stride + (uint32_t)x] = color;
            }
        }
    }
}

/* Frame f: the gradient, then the slow disc, then the fast one. */
static void paint(uint32_t* p, const struct sys_display_info* info, uint64_t f) {
    uint32_t stride = info->pitch / 4;
    for (uint32_t y = 0; y < info->h; y++) {
        uint32_t g = 16 + y * 48 / info->h;
        for (uint32_t x = 0; x < info->w; x++) {
            p[y * stride + x] = 0xFF000000u | ((16 + x * 48 / info->w) << 16) | (g << 8) | 40;
        }
    }
    const float pi = 3.14159265f;
    float       slow = 2 * pi * (float)f / 120; /* one turn in two seconds */
    float       fast = -2 * pi * (float)f / 40; /* three turns in two seconds, the other way */
    int32_t     cx = (int32_t)info->w / 2;
    int32_t     cy = (int32_t)info->h / 2;
    int32_t     big = (int32_t)(info->h / 3);
    int32_t     small = (int32_t)(info->h / 6);
    int32_t     sx = cx + (int32_t)(big * cosine(slow));
    int32_t     sy = cy + (int32_t)(big * sine(slow));
    disc(p, info, sx, sy, (int32_t)info->h / 12, 0xFFF0C040u);
    disc(
        p,
        info,
        sx + (int32_t)(small * cosine(fast)),
        sy + (int32_t)(small * sine(fast)),
        (int32_t)info->h / 24,
        0xFF40C0F0u);
}

struct stat {
    uint64_t min, max, sum, n;
};

/* An input record, as the holder sees it: what, where, and when. */
static void say_input(const struct sys_input* in) {
    SAY("framebuffer: input: ");
    switch (in->kind) {
        case SYS_INPUT_MOVE: SAY("move"); break;
        case SYS_INPUT_BUTTON:
            if (in->value) {
                SAY("button down ");
            } else {
                SAY("button up ");
            }
            break;
        case SYS_INPUT_WHEEL:
            if (in->code == 0) {
                SAY("wheel ");
            } else {
                SAY("wheel sideways ");
            }
            break;
        case SYS_INPUT_TOUCH:       SAY("touch"); break;
        case SYS_INPUT_COMPOSITION: SAY("composition"); break;
        case SYS_INPUT_KEY:
            if (in->value == 1) {
                SAY("key down ");
            } else if (in->value == 0) {
                SAY("key up ");
            } else {
                SAY("key repeat ");
            }
            break;
        default: fail("an input record of no kind");
    }
    if (in->kind == SYS_INPUT_BUTTON || in->kind == SYS_INPUT_KEY) {
        put_u64(in->code);
    } else if (in->kind == SYS_INPUT_WHEEL) {
        if (in->value < 0) {
            SAY("-");
            put_u64((uint64_t)-in->value);
        } else {
            put_u64((uint64_t)in->value);
        }
    }
    SAY(" at ");
    put_u64((uint64_t)in->x);
    SAY(",");
    put_u64((uint64_t)in->y);
    SAY(", t ");
    put_u64(in->time_ns / 1000000);
    SAY(" ms\n");
}

static void stat_add(struct stat* s, uint64_t v) {
    if (s->n == 0 || v < s->min) {
        s->min = v;
    }
    if (v > s->max) {
        s->max = v;
    }
    s->sum += v;
    s->n++;
}

static void stat_say(const char* what, const struct stat* s) {
    SAY("framebuffer: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY(": min ");
    put_u64(s->min);
    SAY(", mean ");
    put_u64(s->n == 0 ? 0 : s->sum / s->n);
    SAY(", max ");
    put_u64(s->max);
    SAY(" us over ");
    put_u64(s->n);
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_cap == 0) {
        fail("no boot endpoint: run with compositor=0");
    }
    cell_msg_recv((int64_t)boot->boot_cap, 2); /* Display and Input */
    const struct sys_event* e = cell_event_wait();
    struct sys_boot_message m;
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof m || e->ncaps == 0) {
        fail("the first message is not the Display");
    }
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_DISPLAY) {
        fail("the first message is not the Display");
    }
    if (m.flags & SYS_BOOT_DISPLAY_GPU)
        cell_msg_recv((int64_t)boot->boot_cap, 1);
    int64_t display = (int64_t)e->caps[0];
    cell_event_done();
    /* The Input comes next (docs/m5.md 3): held, and its records printed below. */
    e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof m || e->ncaps == 0) {
        fail("the second message is not the Input");
    }
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_INPUT) {
        fail("the second message is not the Input");
    }
    cell_event_done();
    SAY("framebuffer: the Display and the Input are held\n");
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
    SAY("framebuffer: ");
    put_u64(info.w);
    SAY("x");
    put_u64(info.h);
    SAY(", a frame every ");
    put_u64(info.period_ns / 1000);
    SAY(" us, pitch ");
    put_u64(info.pitch);
    SAY("\n");
    uint64_t    freq = cell_ticks_per_second();
    uint64_t    last_ns = 0;
    struct stat intervals = { 0, 0, 0, 0 };
    struct stat paints = { 0, 0, 0, 0 };
    struct stat presents = { 0, 0, 0, 0 };
    for (uint64_t f = 0; f < FRAMES; f++) {
        uint64_t t0 = cell_ticks();
        paint(buf[f % 2], &info, f);
        uint64_t t1 = cell_ticks();
        int64_t  n = cell_display_present(display, (uint32_t)(f % 2));
        uint64_t t2 = cell_ticks();
        if (n <= 0) {
            fail("DISPLAY_PRESENT");
        }
        e = cell_event_wait();
        /* Bound: the records queued before the frame, and what init sends a
         * compositor after the Input, which this cell is not: on a line with
         * a GPU's cell the Channel to it (cell/sys.h, SYS_BOOT_GPU_CELL),
         * dropped. */
        while (e->kind == SYS_EVENT_INPUT || e->kind == SYS_EVENT_MESSAGE) {
            if (e->kind == SYS_EVENT_INPUT) {
                struct sys_input in;
                memcpy(&in, e->payload, sizeof in);
                cell_event_done();
                say_input(&in);
            } else {
                for (uint32_t i = 0; i < e->ncaps; i++) {
                    if (cell_cap_drop((int64_t)e->caps[i]) != 0) {
                        fail("CAP_DROP");
                    }
                }
                cell_event_done();
            }
            e = cell_event_wait();
        }
        if (e->kind != SYS_EVENT_FRAME) {
            fail("not a frame event");
        }
        uint64_t v[3];
        memcpy(v, e->payload, sizeof v);
        cell_event_done();
        if (v[0] != (uint64_t)n) {
            fail("the frame event names another frame");
        }
        uint64_t paint_us = (t1 - t0) * 1000000 / freq;
        uint64_t present_us = (t2 - t1) * 1000000 / freq;
        stat_add(&paints, paint_us);
        stat_add(&presents, present_us);
        if (last_ns != 0) {
            stat_add(&intervals, (v[1] - last_ns) / 1000);
        }
        if (f < REPORTED) {
            SAY("framebuffer: frame ");
            put_u64(v[0]);
            SAY(" shown");
            if (last_ns != 0) {
                SAY(", +");
                put_u64((v[1] - last_ns) / 1000);
                SAY(" us");
            }
            SAY(", the paint took ");
            put_u64(paint_us);
            SAY(" us, the present ");
            put_u64(present_us);
            SAY(" us\n");
        }
        last_ns = v[1];
    }
    SAY("framebuffer: ");
    put_u64(FRAMES);
    SAY(" frames shown\n");
    stat_say("intervals between frames", &intervals);
    stat_say("paints", &paints);
    stat_say("presents", &presents);
}
