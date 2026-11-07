/* apps/rects: the smallest client of the compositor (docs/m4.md 6). A
 * background, three rects, one of them half transparent over another, and
 * a clipping group with a rect that it cuts; then a present and a wait for
 * the frame that shows it. Run beside the compositor:
 *   ./run.sh compositor=0 _build/apps/compositor.bin _build/apps/rects.bin
 * Two of them side by side are the tiling. */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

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
    SAY("rects: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static void rect(
    uint32_t id, uint32_t parent, int32_t x, int32_t y, uint32_t w, uint32_t h, uint32_t color) {
    struct scene_node n;
    memset(&n, 0, sizeof n);
    n.id = id;
    n.parent = parent;
    n.kind = SCENE_NODE_RECT;
    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    n.color = color;
    if (cell_node_put(&n) <= 0) {
        fail("NODE_PUT into the ring");
    }
}

void cell_main(const struct sys_boot_info* boot) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: is a compositor named?");
    }
    SAY("rects: a root of ");
    put_u64(info.w);
    SAY("x");
    put_u64(info.h);
    SAY("\n");
    rect(1, 0, 0, 0, info.w, info.h, 0xFF202020u); /* the background */
    rect(2, 0, 40, 40, 200, 120, 0xFFE04040u);
    rect(3, 0, 120, 100, 200, 120, 0x80808080u); /* half transparent, over the red */
    struct scene_node g;                         /* a clip: the rect inside is cut */
    memset(&g, 0, sizeof g);
    g.id = 4;
    g.kind = SCENE_NODE_GROUP;
    g.x = 400;
    g.y = 40;
    g.w = 100;
    g.h = 100;
    if (cell_node_put(&g) <= 0) {
        fail("NODE_PUT of the group");
    }
    rect(5, 4, 50, 50, 100, 100, 0xFF40E040u);
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    union scene_reply reply;
    if (cell_scene_event(&reply) != SCENE_MSG_FRAME) {
        fail("the compositor refused something");
    }
    SAY("rects: shown in frame ");
    put_u64(reply.frame.frame);
    SAY("\n");
}
