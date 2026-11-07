/* apps/fb: the smallest holder of the Display (docs/m4.md 2, 6; acceptance
 * 1 and 2). With compositor=0 it finds the Display as the capability in
 * the first message on its boot endpoint, maps both frame buffers, and for
 * FRAMES frames fills the buffer the display is not showing with a
 * gradient moved by the frame, presents it and waits for the frame event,
 * printing each frame's number, the time since the one before and what
 * the present's doorbell took. With frames=<n>, sv writes the first n as
 * PNG files and prints their hashes. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define FRAMES 60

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
    SAY("fb: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* The gradient: red along x, moved by the frame, green along y. */
static void paint(
    uint32_t* p, uint32_t stride, const struct sys_display_info* info, uint64_t frame) {
    for (uint32_t y = 0; y < info->h; y++) {
        for (uint32_t x = 0; x < info->w; x++) {
            p[y * stride + x] = 0xFF000000u | (((x + frame * 8) & 0xFF) << 16) | ((y & 0xFF) << 8);
        }
    }
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_cap == 0) {
        fail("no boot endpoint: run with compositor=0");
    }
    const struct sys_event* e = cell_event_wait();
    struct sys_boot_message m;
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof m || e->cap == 0) {
        fail("the first message is not the Display");
    }
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_DISPLAY) {
        fail("the first message is not the Display");
    }
    int64_t display = (int64_t)e->cap;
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
    SAY("fb: ");
    put_u64(info.w);
    SAY("x");
    put_u64(info.h);
    SAY(" at ");
    put_u64(1000000000 / info.period_ns);
    SAY(" Hz, pitch ");
    put_u64(info.pitch);
    SAY("\n");
    uint64_t last_ns = 0;
    for (uint64_t f = 0; f < FRAMES; f++) {
        uint64_t tp = cell_ticks();
        paint(buf[f % 2], info.pitch / 4, &info, f);
        uint64_t paint_us = (cell_ticks() - tp) * 1000000 / cell_ticks_per_second();
        uint64_t t0 = cell_ticks();
        int64_t  n = cell_display_present(display, (uint32_t)(f % 2));
        uint64_t present_us = (cell_ticks() - t0) * 1000000 / cell_ticks_per_second();
        if (n <= 0) {
            fail("DISPLAY_PRESENT");
        }
        e = cell_event_wait();
        if (e->kind != SYS_EVENT_FRAME) {
            fail("not a frame event");
        }
        uint64_t v[3];
        memcpy(v, e->payload, sizeof v);
        cell_event_done();
        if (v[0] != (uint64_t)n) {
            fail("the frame event names another frame");
        }
        SAY("fb: frame ");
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
        last_ns = v[1];
    }
}
