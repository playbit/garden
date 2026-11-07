/* apps/rects: the smallest client of the compositor (docs/m4.md 6). A
 * background, three rects, one of them half transparent over another, and
 * a clipping group with a rect that it cuts; then a present and a wait for
 * the frame that shows it. Then every refusal of docs/m4.md 7 acceptance 7
 * that a record can earn, each answered and the client alive after it.
 * Run beside the compositor:
 *   ./run.sh compositor=0 frames=2 _build/apps/compositor.bin _build/apps/rects.bin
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

static void say(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void fail(const char* what) {
    SAY("rects: FAILED: ");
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

static void rect(
    uint32_t id, uint32_t parent, int32_t x, int32_t y, uint32_t w, uint32_t h, uint32_t color) {
    struct scene_node n;
    node(&n, id, parent, SCENE_NODE_RECT);
    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    n.color = color;
    if (cell_node_put(&n) <= 0) {
        fail("NODE_PUT into the ring");
    }
}

/* A present and the frame that shows it. */
static void present_and_wait(void) {
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    union scene_reply reply;
    if (cell_scene_event(&reply) != SCENE_MSG_FRAME) {
        fail("the compositor refused something it should have taken");
    }
}

/* A record the compositor must refuse with reason: put, presented, the
 * refusal read with the record's sequence number, then the frame. */
static void expect_refusal(const char* what, const struct scene_node* n, uint32_t reason) {
    int64_t seq = cell_node_put(n);
    if (seq <= 0) {
        fail("the library refused a record the compositor should see");
    }
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    union scene_reply reply;
    if (cell_scene_event(&reply) != SCENE_MSG_REFUSED || reply.refused.what != SCENE_REFUSED_RECORD
        || reply.refused.seq != (uint64_t)seq || reply.refused.reason != reason)
    {
        say(what);
        fail(": not refused as expected");
    }
    if (cell_scene_event(&reply) != SCENE_MSG_FRAME) {
        fail("no frame after a refusal");
    }
    SAY("rects: refused as expected: ");
    say(what);
    SAY("\n");
}

static void refusals(void) {
    struct scene_node n;
    node(&n, 0, 0, SCENE_NODE_RECT);
    expect_refusal("id 0", &n, SCENE_REASON_ID);
    node(&n, SCENE_NODE_MAX + 1, 0, SCENE_NODE_RECT);
    expect_refusal("an id past the table", &n, SCENE_REASON_ID);
    node(&n, 6, 6, SCENE_NODE_GROUP);
    expect_refusal("a parent that is the node itself", &n, SCENE_REASON_PARENT);
    node(&n, 7, 0, 9);
    expect_refusal("an unknown kind", &n, SCENE_REASON_KIND);
    node(&n, 8, 0, SCENE_NODE_IMAGE);
    n.w = 16;
    n.h = 16;
    n.resource[0] = 1;
    expect_refusal("a hash nobody sent", &n, SCENE_REASON_RESOURCE);
    /* A chain of SCENE_DEPTH_MAX groups is the deepest tree allowed; one more is refused. */
    for (uint32_t i = 0; i < SCENE_DEPTH_MAX; i++) {
        node(&n, 100 + i, i == 0 ? 0 : 100 + i - 1, SCENE_NODE_GROUP);
        if (cell_node_put(&n) <= 0) {
            fail("NODE_PUT of the chain");
        }
    }
    node(&n, 100 + SCENE_DEPTH_MAX, 100 + SCENE_DEPTH_MAX - 1, SCENE_NODE_GROUP);
    expect_refusal("a chain deeper than the limit", &n, SCENE_REASON_PARENT);
    node(&n, 9, 0, SCENE_NODE_TEXT);
    n.text_size = SCENE_TEXT_MAX + 1;
    if (cell_node_put(&n) != SYS_E_INVALID) {
        fail("text one byte too long was not refused by the library");
    }
    SAY("rects: refused by the library: text one byte too long\n");
}

void cell_main(const struct sys_boot_info* boot) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: is a compositor named?");
    }
    SAY("rects: a tile of ");
    put_u64(info.w);
    SAY("x");
    put_u64(info.h);
    SAY("\n");
    rect(1, 0, 0, 0, info.w, info.h, 0xFF202020u); /* the background */
    rect(2, 0, 40, 40, 200, 120, 0xFFE04040u);
    rect(3, 0, 120, 100, 200, 120, 0x80808080u); /* half transparent, over the red */
    struct scene_node g;                         /* a clip: the rect inside is cut */
    node(&g, 4, 0, SCENE_NODE_GROUP);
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
    /* Acceptance 4: what the cell holds at boot is a Channel, not the Display. */
    struct sys_display_info di;
    if (cell_display_info((int64_t)boot->boot_cap, &di) == 0) {
        fail("the boot capability is a Display");
    }
    SAY("rects: the boot capability is not a Display\n");
    refusals();
    present_and_wait(); /* the tree as it was, shown once more: the refusals changed nothing */
    SAY("rects: done\n");
}
