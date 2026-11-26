/* tests/slide: motion in the compositor (docs/m4.md 6). A rect crosses the
 * tile in one second with ease-out, and a list of twenty lines scrolls up
 * inside a clipping group over two seconds. The client puts the two
 * records, presents once and then only reads frame messages, one per
 * frame of the motion, checking that their numbers are consecutive and
 * their times a period apart; then it puts the rect at its target without
 * motion and presents, so that the frame's hash can be held against the
 * motion's last. With frames=<n> the dumps make every present late, so
 * the times are checked in a run without them:
 *   ./run.sh compositor=0 gpu=2 _build/apps/compositor.g.bin _build/tests/slide.bin
 * _build/apps/gpu.bin
 *   ./run.sh compositor=0 gpu=2 frames=125 _build/apps/compositor.g.bin _build/tests/slide.bin
 * _build/apps/gpu.bin */
#include "cell/cell.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define LINES    20
#define LINE_H   28  /* a line's pitch; the rect is 24 */
#define LIST_H   200 /* the group's clip */
#define MOVER_W  120
#define MOVER_H  80
#define REPORTED 3

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void say(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void fail(const char* what) {
    SAY("slide: FAILED: ");
    say(what);
    SAY("\n");
    cell_exit(1);
}

static void node(struct scene_node* n, uint32_t id, uint32_t parent, uint32_t kind) {
    memset(n, 0, sizeof *n);
    n->id = id;
    n->parent = parent;
    n->kind = kind;
}

static void put(const struct scene_node* n) {
    if (cell_node_put(n) <= 0) {
        fail("NODE_PUT into the ring");
    }
}

static void rect(
    uint32_t id, uint32_t parent, int32_t x, int32_t y, uint32_t w, uint32_t h, uint64_t color) {
    struct scene_node n;
    node(&n, id, parent, SCENE_NODE_RECT);
    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    n.color = color;
    put(&n);
}

static uint64_t present_and_wait(void) {
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    union scene_reply reply;
    if (cell_scene_event(&reply) != SCENE_MSG_FRAME) {
        fail("the compositor refused something");
    }
    return reply.frame.frame;
}

void cell_main(const struct sys_boot_info* boot) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: run with compositor=0 and the compositor first");
    }
    uint32_t list_w = info.w - 80;
    rect(1, 0, 0, 0, info.w, info.h, 0x3C00236523652365ULL);    /* the background */
    rect(2, 0, 0, 40, MOVER_W, MOVER_H, 0x3C002D6E35D53967ULL); /* the mover, at the left */
    struct scene_node g; /* the list: a clipping group, its lines below its edge */
    node(&g, 3, 0, SCENE_NODE_GROUP);
    g.flags = SCENE_NODE_SCROLL; /* the wheel scrolls it too (docs/m5.md 4) */
    g.x = 40;
    g.y = 160;
    g.w = list_w;
    g.h = LIST_H;
    g.src_w = list_w;
    g.src_h = LINES * LINE_H;
    put(&g);
    const uint8_t* font = cell_font();
    for (uint32_t i = 0; i < LINES; i++) {
        rect(
            10 + i,
            3,
            0,
            (int32_t)(i * LINE_H),
            list_w,
            24,
            i % 2 == 0 ? 0x3C0035452F592C07ULL : 0x3C0037F632CD304EULL);
        struct {
            struct scene_node n;
            char              text[SCENE_TEXT_MAX];
        } line;
        node(&line.n, 40 + i, 3, SCENE_NODE_TEXT);
        line.n.x = 8;
        line.n.y = (int32_t)(i * LINE_H + 4);
        line.n.color = 0x3C003C003C003C00ULL;
        memcpy(line.n.resource, font, sizeof line.n.resource);
        memcpy(line.text, "Line ", 5);
        line.text[5] = (char)('0' + (i + 1) / 10);
        line.text[6] = (char)('0' + (i + 1) % 10);
        memcpy(line.text + 7, " of twenty, scrolling up over two seconds", 41);
        line.n.text_size = 48;
        put(&line.n);
    }
    uint64_t at_rest = present_and_wait();
    SAY("slide: at rest in frame ");
    put_u64(at_rest);
    SAY("\n");
    /* The two motions: the mover to the right edge in a second, easing
     * out; the list up by what does not fit, over two seconds. */
    struct scene_node m;
    node(&m, 2, 0, SCENE_NODE_RECT);
    m.x = (int32_t)(info.w - MOVER_W);
    m.y = 40;
    m.w = MOVER_W;
    m.h = MOVER_H;
    m.color = 0x3C002D6E35D53967ULL;
    m.flags = SCENE_NODE_ANIMATE;
    m.duration_ms = 1000;
    m.easing = SCENE_EASE_OUT;
    put(&m);
    g.flags = SCENE_NODE_ANIMATE | SCENE_NODE_SCROLL;
    g.duration_ms = 2000;
    g.easing = SCENE_EASE_LINEAR;
    g.scroll_y = -(int32_t)(LINES * LINE_H - LIST_H);
    put(&g);
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    uint64_t expected =
        (2000ull * 1000000 + info.period_ns - 1) / info.period_ns; /* the list's frames */
    uint64_t last_frame = 0;
    uint64_t last_ns = 0;
    uint64_t off = 0; /* frames whose time is not a period after the one before, within 2 ms */
    uint64_t min_us = 0;
    uint64_t max_us = 0;
    for (uint64_t i = 0; i < expected; i++) {
        union scene_reply reply;
        if (cell_scene_event(&reply) != SCENE_MSG_FRAME) {
            fail("the compositor refused a motion");
        }
        if (i != 0) {
            if (reply.frame.frame != last_frame + 1) {
                fail("the frame numbers are not consecutive");
            }
            uint64_t us = (reply.frame.shown_ns - last_ns) / 1000;
            uint64_t period_us = reply.frame.period_ns / 1000;
            if (us + 2000 < period_us || us > period_us + 2000) {
                off++;
            }
            if (min_us == 0 || us < min_us) {
                min_us = us;
            }
            if (us > max_us) {
                max_us = us;
            }
        }
        if (i < REPORTED || i + 1 == expected) {
            SAY("slide: frame ");
            put_u64(reply.frame.frame);
            SAY(" at ");
            put_u64(reply.frame.shown_ns / 1000);
            SAY(" us\n");
        }
        last_frame = reply.frame.frame;
        last_ns = reply.frame.shown_ns;
    }
    SAY("slide: ");
    put_u64(expected);
    SAY(" frames of motion, numbers consecutive; intervals ");
    put_u64(min_us);
    SAY(" to ");
    put_u64(max_us);
    SAY(" us, ");
    put_u64(off);
    SAY(" off the period by more than 2 ms\n");
    /* The mover put at its target without motion: the same frame as the last. */
    m.flags = 0;
    m.duration_ms = 0;
    m.easing = 0;
    put(&m);
    uint64_t rest = present_and_wait();
    SAY("slide: the mover at its target without motion, frame ");
    put_u64(rest);
    SAY(": its hash is the frame before's\n");
}
