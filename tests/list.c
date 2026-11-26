/* tests/list: a list the wheel scrolls in the compositor (docs/m5.md 6). A
 * hundred lines of text in a scroll group; the wheel over it moves the
 * list frame by frame without a message from this cell, which only
 * prints each SCROLLED. After the 22nd it puts the group at -400 itself,
 * which moves the list where the put says, and after three more it
 * exits.
 *   ./run.sh compositor=0 gpu=2 input=tests/list.input frames=60 _build/apps/compositor.g.bin
 * _build/tests/list.bin _build/apps/gpu.bin */
#include "cell/cell.h"

#define SAY(s)  cell_write(s, sizeof s - 1)
#define LINES   100
#define LINE_H  20
#define LIST_H  600
#define PUT_AT  22 /* SCROLLED messages before the cell puts the group itself */
#define EXIT_AT 25
/* More than a frame's wait holds: an INPUT_WRITE of 64 wheel records makes
 * 64 SCROLLED. */
#define HELD_MAX 256

static const uint8_t* font;
static uint32_t       list_w;
static uint32_t       scrolled;

/* The messages read while the cell waits for a frame, handled after it in
 * the order they came, so that a SCROLLED is not lost to a wait. Wheel
 * records can come before the first present's frame message, which comes
 * at the vblank that shows the frame, after garden load ended at its
 * composite; and after the 22nd, while the cell waits for its own put to
 * be shown. While the display sleeps no frame comes and the wheel still
 * scrolls: then the oldest held message goes when another comes, as sv
 * drops an old input record, and a line says how many. */
static union scene_reply held[HELD_MAX];
static uint32_t          held_first, held_count;

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_i64(int64_t v) {
    if (v < 0) {
        SAY("-");
        put_u64((uint64_t)-v);
    } else {
        put_u64((uint64_t)v);
    }
}

static void fail(const char* what) {
    SAY("list: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static void put(const struct scene_node* n) {
    if (cell_node_put(n) <= 0) {
        fail("NODE_PUT into the ring");
    }
}

/* The group: the clip, the content's size, and where it is scrolled to. */
static void group(int32_t scroll_y) {
    struct scene_node g;
    memset(&g, 0, sizeof g);
    g.id = 3;
    g.kind = SCENE_NODE_GROUP;
    g.flags = SCENE_NODE_SCROLL;
    g.x = 40;
    g.y = 60;
    g.w = list_w;
    g.h = LIST_H;
    g.src_w = list_w;
    g.src_h = LINES * LINE_H;
    g.scroll_y = scroll_y;
    put(&g);
}

static void present_and_wait(void) {
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    uint64_t dropped = 0;
    for (;;) { /* Bound: the compositor answers every present */
        union scene_reply r;
        if (cell_scene_event(&r) == SCENE_MSG_FRAME) {
            if (dropped != 0) {
                SAY("list: dropped the oldest ");
                put_u64(dropped);
                SAY(" held messages while it waited for a frame\n");
            }
            return;
        }
        if (held_count == HELD_MAX) {
            held_first = (held_first + 1) % HELD_MAX;
            held_count--;
            dropped++;
        }
        held[(held_first + held_count) % HELD_MAX] = r;
        held_count++;
    }
}

/* The next message: a held one first. */
static uint32_t next_event(union scene_reply* r) {
    if (held_count != 0) {
        *r = held[held_first];
        held_first = (held_first + 1) % HELD_MAX;
        held_count--;
        return r->kind;
    }
    return cell_scene_event(r);
}

void cell_main(const struct sys_boot_info* boot) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: run with compositor=0 and the compositor first");
    }
    font = cell_font();
    list_w = info.w - 80;
    struct scene_node n;
    memset(&n, 0, sizeof n);
    n.id = 1; /* the background */
    n.kind = SCENE_NODE_RECT;
    n.w = info.w;
    n.h = info.h;
    n.color = 0x3C002556247D23B0ULL;
    put(&n);
    group(0);
    for (uint32_t i = 0; i < LINES; i++) {
        struct {
            struct scene_node n;
            char              text[SCENE_TEXT_MAX];
        } line;
        memset(&line.n, 0, sizeof line.n);
        line.n.id = 10 + i;
        line.n.parent = 3;
        line.n.kind = SCENE_NODE_TEXT;
        line.n.x = 8;
        line.n.y = (int32_t)(i * LINE_H + 2);
        line.n.color = i % 10 == 0 ? 0x3C0034483A083BA3ULL : 0x3C0039EA397B3920ULL;
        memcpy(line.n.resource, font, sizeof line.n.resource);
        memcpy(line.text, "Line ", 5);
        line.text[5] = (char)('0' + (i + 1) / 100);
        line.text[6] = (char)('0' + (i + 1) / 10 % 10);
        line.text[7] = (char)('0' + (i + 1) % 10);
        memcpy(line.text + 8, " of one hundred, scrolled by the wheel in the compositor", 56);
        line.n.text_size = 64;
        put(&line.n);
    }
    present_and_wait();
    SAY("list: shown; the wheel scrolls it now\n");
    for (;;) { /* Bound: the script's wheel records */
        union scene_reply r;
        uint32_t          kind = next_event(&r);
        if (kind == SCENE_MSG_SCROLLED) {
            scrolled++;
            SAY("list: scrolled to ");
            put_i64(r.scrolled.scroll_x);
            SAY(",");
            put_i64(r.scrolled.scroll_y);
            SAY("\n");
            if (scrolled == PUT_AT) {
                group(-400);
                present_and_wait();
                SAY("list: the group put at -400 by the cell, and shown\n");
            }
            if (scrolled == EXIT_AT) {
                break;
            }
        } else if (kind == SCENE_MSG_REFUSED) {
            fail("the compositor refused something");
        }
    }
    SAY("list: ");
    put_u64(scrolled);
    SAY(" scrolled messages\n");
}
