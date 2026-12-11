/* tests/slide: motion in the compositor (docs/m4.md 6). A box crosses the
 * tile in one second with ease-out, and a list of twenty lines scrolls up
 * inside a clipping group over two seconds. The client puts the two
 * records and presents once, which one FRAME answers. The compositor
 * draws the motion by itself and tells nobody of its frames, so the
 * client asks for each frame it wants to hear of (SCENE_MSG_NEXT) for
 * 2.2 seconds: it hears of the frames drawn after each asking came, no
 * frame twice, and its line says how many it heard of how many were
 * drawn, how far apart at most, and how many whose number and time
 * disagree with the one before's, which is so many periods later as its
 * number is higher. Then it puts the box at its target without motion
 * and presents, so that the frame's hash can be held against the
 * motion's last. With frames=<n> the dumps make every present late, so
 * the count of times that disagree is read in a run without them, where
 * it is 0:
 *   ./run.sh compositor=0 gpu=2 _build/apps/compositor.g.bin _build/tests/slide.bin
 * _build/apps/gpu.g.bin
 *   ./run.sh compositor=0 gpu=2 frames=125 _build/apps/compositor.g.bin _build/tests/slide.bin
 * _build/apps/gpu.g.bin */
#include "cell/cell.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define LINES    20
#define LINE_H   28  /* a line's pitch; the box is 24 */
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

static void box(uint32_t id, uint32_t parent, float x, float y, float w, float h, uint64_t color) {
    struct scene_node n;
    node(&n, id, parent, SCENE_NODE_BOX);
    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    n.color = color;
    put(&n);
}

static uint64_t present_and_wait_reply(union scene_reply* reply) {
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    if (cell_scene_event(reply) != SCENE_MSG_FRAME) {
        fail("the compositor refused something");
    }
    return reply->frame.frame;
}

static uint64_t present_and_wait(void) {
    union scene_reply reply;
    return present_and_wait_reply(&reply);
}

void cell_main(const struct sys_boot_info* boot) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: run with compositor=0 and the compositor first");
    }
    float list_w = (float)(info.w - 80);
    box(1, 0, 0, 0, (float)info.w, (float)info.h, 0x3C00236523652365ULL); /* the background */
    box(2, 0, 0, 40, MOVER_W, MOVER_H, 0x3C002D6E35D53967ULL); /* the mover, at the left */
    struct scene_node g; /* the list: a clipping group, its lines below its edge */
    node(&g, 3, 0, SCENE_NODE_GROUP);
    g.flags = SCENE_NODE_SCROLL; /* the wheel scrolls it too (docs/m5.md 4) */
    g.x = 40;
    g.y = 160;
    g.w = list_w;
    g.h = LIST_H;
    g.content_w = list_w;
    g.content_h = LINES * LINE_H;
    put(&g);
    const uint8_t* font = cell_font();
    for (uint32_t i = 0; i < LINES; i++) {
        box(10 + i,
            3,
            0,
            (float)(i * LINE_H),
            list_w,
            24,
            i % 2 == 0 ? 0x3C0035452F592C07ULL : 0x3C0037F632CD304EULL);
        struct {
            struct scene_node n;
            char              text[SCENE_TEXT_MAX];
        } line;
        node(&line.n, 40 + i, 3, SCENE_NODE_TEXT);
        line.n.x = 8;
        line.n.y = (float)(i * LINE_H + 4);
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
    node(&m, 2, 0, SCENE_NODE_BOX);
    m.x = (float)(info.w - MOVER_W);
    m.y = 40;
    m.w = MOVER_W;
    m.h = MOVER_H;
    m.color = 0x3C002D6E35D53967ULL;
    m.curve = SCENE_CURVE_EASE_OUT;
    m.duration_ms = 1000;
    put(&m);
    g.curve = SCENE_CURVE_LINEAR;
    g.duration_ms = 2000;
    g.scroll_y = -(float)(LINES * LINE_H - LIST_H);
    put(&g);
    /* The present is answered once, with the frame that first holds it.
     * After that the compositor draws the motion by itself and tells
     * nobody: a frame is heard of only when it is asked for. */
    union scene_reply reply;
    uint64_t          first = present_and_wait_reply(&reply);
    uint64_t          first_ns = reply.frame.shown_ns;
    uint64_t          period_ns = reply.frame.period_ns;
    uint64_t          last_frame = first;
    uint64_t          last_ns = first_ns;
    uint64_t          heard = 0;
    uint64_t          off = 0;   /* frames whose number and time do not agree, within 2 ms */
    uint64_t          apart = 0; /* the most ticks between two frames heard */
    while (last_ns - first_ns < 2200ull * 1000000) {
        if (cell_next() != 0) {
            fail("NEXT");
        }
        if (cell_scene_event(&reply) != SCENE_MSG_FRAME) {
            fail("the compositor refused a motion");
        }
        if (reply.frame.frame <= last_frame) {
            fail("a frame heard twice");
        }
        uint64_t frames = reply.frame.frame - last_frame;
        uint64_t ns = reply.frame.shown_ns - last_ns;
        if (ns + 2000000 < frames * period_ns || ns > frames * period_ns + 2000000) {
            off++;
        }
        if (frames > apart) {
            apart = frames;
        }
        if (heard < REPORTED) {
            SAY("slide: frame ");
            put_u64(reply.frame.frame);
            SAY(" at ");
            put_u64(reply.frame.shown_ns / 1000);
            SAY(" us\n");
        }
        heard++;
        last_frame = reply.frame.frame;
        last_ns = reply.frame.shown_ns;
    }
    SAY("slide: ");
    put_u64(heard);
    SAY(" frames heard of ");
    put_u64(last_frame - first);
    SAY(" drawn, each asked for, at most ");
    put_u64(apart);
    SAY(" apart; ");
    put_u64(off);
    SAY(" whose number and time disagree by more than 2 ms\n");
    /* The mover put at its target without motion: the same frame as the last. */
    m.curve = SCENE_CURVE_NONE;
    m.duration_ms = 0;
    put(&m);
    uint64_t rest = present_and_wait();
    SAY("slide: the mover at its target without motion, frame ");
    put_u64(rest);
    SAY(": its hash is the frame before's\n");
}
