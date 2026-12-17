/* tests/inputbench: the input numbers (docs/m5.md 7, acceptance 6). Two
 * phases, each a tile of boxes that ask for input, 12 and then 1,000: the
 * script moves over them and clicks; every pointer message's delay from
 * the record's time to the cell's reading of it is measured, and every
 * click's delay from the record to the frame that shows the box turned,
 * which the cell presents at once, or after the frame it waits for. A key
 * ends a phase. With tests/hello beside it, the same under load.
 *   ./run.sh compositor=0 gpu=2 input=tests/inputbench.input _build/apps/compositor.g.bin
 * _build/tests/inputbench.bin _build/apps/gpu.g.bin */
#include "tests/scene_client.h"
#include "tests/bench_color.h"

#define SAY(s)  cell_write(s, sizeof s - 1)
#define BOX_MAX 1000
/* More than a frame's wait holds: an INPUT_WRITE of 64 records makes 192
 * messages at most. */
#define HELD_MAX 256

struct stat {
    uint64_t min, max, sum, n;
};

static struct scene_msg_info info;
static uint8_t               on[BOX_MAX];

/* The messages read while the cell waits for a frame, each with when it
 * was read, handled after the frame in the order they came, so that input
 * is not lost to a wait. A click can come before the first present's
 * frame message, which comes at the vblank that shows the frame, after
 * garden load ended at its composite; and a second click before the frame
 * that shows the first. A wait is a frame long, unless the display sleeps
 * (a window minimized or covered), when no frame comes until it wakes
 * and input still does: then the oldest held message goes when another
 * comes, as Bedrock drops an old input record, and a line says how many. */
static struct {
    union scene_reply r;
    uint64_t          read_ns;
} held[HELD_MAX];
static uint32_t held_first, held_count;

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
    SAY("inputbench: FAILED: ");
    say(what);
    SAY("\n");
    cell_exit(1);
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
    say(what);
    SAY(" min ");
    put_u64(s->min);
    SAY(", mean ");
    put_u64(s->n == 0 ? 0 : s->sum / s->n);
    SAY(", max ");
    put_u64(s->max);
    SAY(" us over ");
    put_u64(s->n);
}

static uint64_t clock_ns(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* Box i of count, 40 x 40, spread over the tile, asking for input. */
static void box(uint32_t i) {
    struct scene_node n;
    memset(&n, 0, sizeof n);
    n.id = 100 + i;
    n.kind = SCENE_NODE_BOX;
    n.flags = SCENE_NODE_INPUT;
    n.x = (float)((i * 37) % (info.w - 40));
    n.y = (float)((i * 53) % (info.h - 40));
    n.w = 40;
    n.h = 40;
    n.color = on[i] ? 0x3C00338A38173058ULL : bench_color(i);
    if (cell_node_put(&n) <= 0) {
        fail("NODE_PUT into the ring");
    }
}

/* The background, the size of the tile: put at the start, and again when
 * the compositor says the tile's new size, unasked (std.scene.Info). */
static void background(uint32_t w, uint32_t h) {
    struct scene_node bg;
    memset(&bg, 0, sizeof bg);
    bg.id = 1;
    bg.kind = SCENE_NODE_BOX;
    bg.w = (float)w;
    bg.h = (float)h;
    bg.color = 0x3C002556247D23B0ULL;
    if (cell_node_put(&bg) <= 0) {
        fail("NODE_PUT of the background");
    }
}

/* The compositor said the tile's new size: the background at it,
 * presented, and a line. The frame that shows it is read as any message. */
static void resized(uint32_t w, uint32_t h) {
    background(w, h);
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    SAY("inputbench: the tile is now ");
    put_u64(w);
    SAY("x");
    put_u64(h);
    SAY("\n");
}

/* Until the frame of the present: an INFO is followed at once, anything
 * else held for the phase's loop. */
static void wait_frame(uint64_t* shown_ns) {
    uint64_t dropped = 0;
    for (;;) { /* Bound: the compositor answers every present */
        union scene_reply r;
        uint32_t          kind = cell_scene_event(&r);
        if (kind == SCENE_MSG_FRAME) {
            *shown_ns = r.frame.shown_ns;
            if (dropped != 0) {
                SAY("inputbench: dropped the oldest ");
                put_u64(dropped);
                SAY(" held messages while it waited for a frame\n");
            }
            return;
        }
        if (kind == SCENE_MSG_INFO) {
            resized(r.info.w, r.info.h);
            continue;
        }
        if (held_count == HELD_MAX) {
            held_first = (held_first + 1) % HELD_MAX;
            held_count--;
            dropped++;
        }
        uint32_t at = (held_first + held_count) % HELD_MAX;
        held[at].r = r;
        held[at].read_ns = clock_ns();
        held_count++;
    }
}

/* The next message and when it was read: a held one first. */
static uint32_t next_event(union scene_reply* r, uint64_t* read_ns) {
    if (held_count != 0) {
        *r = held[held_first].r;
        *read_ns = held[held_first].read_ns;
        held_first = (held_first + 1) % HELD_MAX;
        held_count--;
        return r->kind;
    }
    uint32_t kind = cell_scene_event(r);
    *read_ns = clock_ns();
    return kind;
}

/* count boxes shown, then the script's moves and clicks until a key. */
static void phase(uint32_t count, uint32_t previous) {
    for (uint32_t i = count; i < previous; i++) {
        if (cell_node_delete(100 + i) <= 0) {
            fail("NODE_DELETE");
        }
    }
    for (uint32_t i = 0; i < count; i++) {
        box(i);
    }
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    uint64_t shown;
    wait_frame(&shown);
    struct stat to_message = { 0, 0, 0, 0 };
    struct stat to_frame = { 0, 0, 0, 0 };
    uint32_t    moves = 0;
    for (;;) { /* Bound: the script ends the phase with a key */
        union scene_reply r;
        uint64_t          now;
        uint32_t          kind = next_event(&r, &now);
        if (kind == SCENE_MSG_KEY) {
            if (r.key.value == 1) {
                break;
            }
            continue;
        }
        if (kind == SCENE_MSG_INFO) { /* the tile's new size: the background follows it */
            resized(r.info.w, r.info.h);
            continue;
        }
        if (kind != SCENE_MSG_POINTER) {
            if (kind == SCENE_MSG_REFUSED) {
                fail("the compositor refused something");
            }
            continue;
        }
        stat_add(&to_message, now > r.pointer.time_ns ? (now - r.pointer.time_ns) / 1000 : 0);
        if (r.pointer.what == SCENE_POINTER_MOVE) {
            moves++;
        }
        if (r.pointer.what == SCENE_POINTER_DOWN && r.pointer.node >= 100
            && r.pointer.node < 100 + count)
        {
            uint32_t i = r.pointer.node - 100;
            on[i] = !on[i];
            box(i);
            if (cell_present() != 0) {
                fail("PRESENT");
            }
            wait_frame(&shown);
            stat_add(&to_frame, shown > r.pointer.time_ns ? (shown - r.pointer.time_ns) / 1000 : 0);
        }
    }
    SAY("inputbench: ");
    put_u64(count);
    SAY(" rects: ");
    put_u64(moves);
    SAY(" moves; a record to the cell's reading of its message:");
    stat_say("", &to_message);
    SAY("; a click to the frame that shows it:");
    stat_say("", &to_frame);
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: run with compositor=0 and the compositor first");
    }
    cell_scene_follow_size();
    background(info.w, info.h);
    phase(12, 0);
    phase(BOX_MAX, 12);
    SAY("inputbench: done\n");
}
