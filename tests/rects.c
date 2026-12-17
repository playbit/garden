/* tests/rects: the smallest client of the compositor (docs/m4.md 6). A
 * background, three boxes, one of them half transparent over another, a
 * clipping group with a box that it cuts, and two images, boxes with an
 * image paint: a disc drawn at its size and three times it, a megabyte of
 * gradient drawn at half its side; then a present and a wait for the
 * frame that shows it. Then every refusal of docs/m4.md 7 acceptance 7
 * that a record or a resource can earn, each answered and the client
 * alive after it, and surfaces: one that a second ends, which the
 * compositor says, and one more than a client may have. Run beside the
 * compositor:
 *   ./run.sh compositor=0 gpu=2 frames=2 _build/apps/compositor.g.bin _build/tests/rects.bin
 * _build/apps/gpu.g.bin
 * Two of them side by side are the tiling, and the second's images are
 * the first's: the compositor says it holds them already. */
#include "cell/cell.h"
#include "lib/sha256.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define DISC   64  /* the disc image's side */
#define BIG    512 /* the gradient image's side: a megabyte */

static uint8_t disc_image[DISC * DISC * 4];
static uint8_t big_image[BIG * BIG * 4];
static int64_t compositor; /* the boot capability */
#define SURFACE 20         /* the first surface's id; the others follow it */
static uint32_t ended;     /* bit i: the compositor said surface SURFACE + i ended */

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

static void put(const struct scene_node* n, const char* what) {
    if (cell_node_put(n) <= 0) {
        say(what);
        fail(": NODE_PUT into the ring");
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
    put(&n, "a box");
}

/* A box painted with the whole of an image resource, drawn at w x h. */
static void image(uint32_t id, float x, float y, float w, float h, const struct scene_resource* r) {
    struct scene_node n;
    node(&n, id, 0, SCENE_NODE_BOX);
    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    n.paint = SCENE_PAINT_IMAGE;
    n.source[2] = (float)r->w;
    n.source[3] = (float)r->h;
    memcpy(n.resource, r->hash, sizeof n.resource);
    put(&n, "an image");
}

/* A straight-alpha Display P3 pixel. */
static void pixel(uint8_t* p, uint32_t r, uint32_t g, uint32_t b, uint32_t a) {
    p[0] = (uint8_t)r;
    p[1] = (uint8_t)g;
    p[2] = (uint8_t)b;
    p[3] = (uint8_t)a;
}

/* The disc: orange, opaque inside, a half-transparent ring, nothing outside. */
static void make_disc(void) {
    for (uint32_t y = 0; y < DISC; y++) {
        for (uint32_t x = 0; x < DISC; x++) {
            int32_t  dx = (int32_t)(2 * x) - DISC + 1;
            int32_t  dy = (int32_t)(2 * y) - DISC + 1;
            uint32_t d2 = (uint32_t)(dx * dx + dy * dy); /* twice the distance, squared */
            uint32_t a = d2 <= (DISC - 8) * (DISC - 8) ? 255 : d2 <= DISC * DISC ? 128 : 0;
            pixel(disc_image + (y * DISC + x) * 4, 255, 160, 32, a);
        }
    }
}

/* The gradient: red across, green down, blue steady; the top left quarter half transparent. */
static void make_big(void) {
    for (uint32_t y = 0; y < BIG; y++) {
        for (uint32_t x = 0; x < BIG; x++) {
            uint32_t a = x < BIG / 2 && y < BIG / 2 ? 128 : 255;
            pixel(big_image + (y * BIG + x) * 4, x / 2, y / 2, 128, a);
        }
    }
}

static void resource_put(struct scene_resource* r, const void* bytes, const char* what) {
    uint64_t t0 = cell_ticks();
    if (cell_resource_put(r, bytes) != 0) {
        say(what);
        fail(": RESOURCE");
    }
    SAY("rects: ");
    say(what);
    SAY(" sent, ");
    put_u64(r->size);
    SAY(" bytes in ");
    put_u64((cell_ticks() - t0) * 1000000 / cell_ticks_per_second());
    SAY(" us\n");
}

/* The compositor's next answer that is not an ENDED, which is noted. One
 * may come at any time once this client has a surface: another client's
 * new surface ends this one's too (cell/scene.h, "Surfaces"). */
static uint32_t answer(union scene_reply* reply) {
    for (;;) {
        uint32_t kind = cell_scene_event(reply);
        if (kind != SCENE_MSG_ENDED) {
            return kind;
        }
        if (reply->ended.node < SURFACE || reply->ended.node >= SURFACE + SCENE_SURFACES_MAX) {
            fail("an ENDED that names no surface of this client");
        }
        ended |= 1u << (reply->ended.node - SURFACE);
    }
}

static void frame_or_fail(const char* what) {
    union scene_reply reply;
    if (answer(&reply) != SCENE_MSG_FRAME) {
        say(what);
        fail(": the compositor refused something it should have taken");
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
    if (answer(&reply) != SCENE_MSG_REFUSED || reply.refused.what != SCENE_REFUSED_RECORD
        || reply.refused.seq != (uint64_t)seq || reply.refused.reason != reason)
    {
        say(what);
        fail(": not refused as expected");
    }
    frame_or_fail("after a refusal");
    SAY("rects: refused as expected: ");
    say(what);
    SAY("\n");
}

/* A resource sent as the library would, but with the header given, which
 * the compositor must refuse with reason. */
static void expect_resource_refusal(
    const char*                  what,
    const struct scene_resource* r,
    const void*                  bytes,
    uint64_t                     size,
    uint32_t                     reason) {
    int64_t object = cell_mem_create((size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
    if (object <= 0) {
        fail("MEM_CREATE");
    }
    uint8_t* p = cell_mem_map(object, NULL);
    if (p == NULL) {
        fail("MEM_MAP");
    }
    memcpy(p, bytes, size);
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_RESOURCE;
    m.resource = *r;
    m.object.tag = 1;
    int64_t clone = cell_cap_clone(object, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (clone <= 0 || cell_cap_drop(object) != 0) {
        fail("a READ clone of the resource");
    }
    if (cell_msg_send(compositor, &m, sizeof m, &clone, 1, 0) != 0) {
        fail("the RESOURCE message");
    }
    union scene_reply reply;
    if (cell_scene_event(&reply) != SCENE_MSG_REFUSED
        || reply.refused.what != SCENE_REFUSED_RESOURCE || reply.refused.reason != reason)
    {
        say(what);
        fail(": not refused as expected");
    }
    SAY("rects: refused as expected: ");
    say(what);
    SAY("\n");
}

static void refusals(const struct scene_resource* disc) {
    struct scene_node n;
    node(&n, 0, 0, SCENE_NODE_BOX);
    expect_refusal("id 0", &n, SCENE_REASON_ID);
    node(&n, SCENE_NODE_MAX + 1, 0, SCENE_NODE_BOX);
    expect_refusal("an id past the table", &n, SCENE_REASON_ID);
    node(&n, 6, 6, SCENE_NODE_GROUP);
    expect_refusal("a parent that is the node itself", &n, SCENE_REASON_PARENT);
    node(&n, 7, 0, 9);
    expect_refusal("an unknown kind", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, SCENE_NODE_BOX);
    n.blend = SCENE_BLEND_MULTIPLY;
    expect_refusal("a blend mode on a box", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, SCENE_NODE_GROUP);
    n.blend = SCENE_BLEND_LUMINOSITY + 1;
    expect_refusal("an unknown group blend mode", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, SCENE_NODE_BOX);
    n.said_size = 1;
    expect_refusal("text said by a node that is no glyph run", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, SCENE_NODE_BOX);
    n.w = 16;
    n.h = 16;
    n.blur = 4;
    n.border = 1;
    expect_refusal("a blur on a box with a border", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, SCENE_NODE_BOX);
    n.w = 16;
    n.h = 16;
    n.blur = -1;
    expect_refusal("a negative blur", &n, SCENE_REASON_NUMBER);
    node(&n, 7, 0, SCENE_NODE_SURFACE);
    n.w = 16;
    n.h = 16;
    n.flags = SCENE_NODE_INPUT;
    expect_refusal("a surface with a flag", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, SCENE_NODE_SURFACE);
    n.w = 16;
    expect_refusal("a surface of no height", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, 3); /* gap in the wire tags */
    expect_refusal("an unknown node kind", &n, SCENE_REASON_KIND);
    node(&n, 7, 0, SCENE_NODE_BOX);
    n.x = __builtin_nanf("");
    n.w = 16;
    n.h = 16;
    expect_refusal("a position that is not a number", &n, SCENE_REASON_NUMBER);
    node(&n, 7, 0, SCENE_NODE_BOX);
    n.w = -16;
    n.h = 16;
    expect_refusal("a negative width", &n, SCENE_REASON_NUMBER);
    node(&n, 8, 0, SCENE_NODE_BOX);
    n.w = 16;
    n.h = 16;
    n.paint = SCENE_PAINT_IMAGE;
    n.source[2] = 16;
    n.source[3] = 16;
    n.resource[0] = 1;
    expect_refusal("a hash nobody sent", &n, SCENE_REASON_RESOURCE);
    node(&n, 8, 0, SCENE_NODE_BOX);
    n.color = 0x3C0000007C000000ULL;
    expect_refusal("a non-finite green channel", &n, SCENE_REASON_COLOR);
    /* A chain of SCENE_DEPTH_MAX groups is the deepest tree allowed; one more is refused. */
    for (uint32_t i = 0; i < SCENE_DEPTH_MAX; i++) {
        node(&n, 100 + i, i == 0 ? 0 : 100 + i - 1, SCENE_NODE_GROUP);
        put(&n, "the chain");
    }
    node(&n, 100 + SCENE_DEPTH_MAX, 100 + SCENE_DEPTH_MAX - 1, SCENE_NODE_GROUP);
    expect_refusal("a chain deeper than the limit", &n, SCENE_REASON_PARENT);
    node(&n, 9, 0, SCENE_NODE_BOX);
    n.text_size = 1;
    if (cell_node_put(&n) != SYS_E_INVALID)
        fail("the library allowed a payload on a box");
    node(&n, 9, 0, SCENE_NODE_GLYPH_RUN);
    n.text_size = SCENE_TEXT_MAX + 1;
    n.said_size = 5; /* Otherwise valid, 21 placements and five source bytes. */
    if (cell_node_put(&n) != SYS_E_INVALID) {
        fail("text one byte too long was not refused by the library");
    }
    SAY("rects: refused by the library: text one byte too long\n");
    struct {
        struct scene_node      node;
        struct scene_placement glyph;
        uint8_t                said[4];
    } run = { 0 };
    node(&run.node, 9, 0, SCENE_NODE_GLYPH_RUN);
    run.node.text_size = sizeof run.glyph;
    run.node.radii[0] = 4;
    expect_refusal("a radius on a glyph run", &run.node, SCENE_REASON_KIND);
    run.node.radii[0] = 0;
    run.node.text_size = sizeof run.glyph - 1;
    if (cell_node_put(&run.node) != SYS_E_INVALID) {
        fail("partial glyph placement was not refused by the library");
    }
    run.node.text_size = sizeof run.glyph;
    run.node.said_size = 1;
    if (cell_node_put(&run.node) != SYS_E_INVALID) {
        fail("said text that leaves a partial glyph placement was not refused by the library");
    }
    run.node.said_size = sizeof run.glyph;
    if (cell_node_put(&run.node) != SYS_E_INVALID) {
        fail("a glyph run of said text and no glyph was not refused by the library");
    }
    run.node.said_size = 0;
    expect_refusal("a glyph run naming an unknown face", &run.node, SCENE_REASON_RESOURCE);
    /* A run that says two bytes after its glyph: the library takes it, and the compositor reads
     * it as far as the face it names, which is what it refuses. */
    run.node.text_size = sizeof run.glyph + 2;
    run.node.said_size = 2;
    run.said[0] = 'H';
    run.said[1] = 'i';
    expect_refusal(
        "a glyph run that says text, naming an unknown face", &run.node, SCENE_REASON_RESOURCE);
    /* Indexed C writers include the cluster byte with their placements. The missing
     * font is refused by the compositor after the library puts each valid packet. */
    run.node.flags = SCENE_NODE_SELECTABLE;
    run.node.text_size = sizeof run.glyph + 3;
    run.said[0] = 0;
    run.said[1] = 'H';
    run.said[2] = 'i';
    expect_refusal("indexed glyph run naming an unknown face", &run.node, SCENE_REASON_RESOURCE);
    run.node.text_size = 2;
    run.node.said_size = 2;
    expect_refusal("source-only run naming an unknown face", &run.node, SCENE_REASON_RESOURCE);
    node(&n, 13, 0, SCENE_NODE_OUTLINE);
    n.w = 16;
    n.h = 16;
    memcpy(n.resource, disc->hash, sizeof n.resource);
    expect_refusal("an image where an outline is wanted", &n, SCENE_REASON_RESOURCE);
    node(&n, 14, 0, SCENE_NODE_BOX);
    n.w = 64;
    n.h = 64;
    n.paint = SCENE_PAINT_IMAGE;
    n.source[0] = 32;
    n.source[2] = 64;
    n.source[3] = 64;
    memcpy(n.resource, disc->hash, sizeof n.resource);
    expect_refusal("a source rectangle outside the image", &n, SCENE_REASON_SOURCE);
    /* A resource whose bytes do not hash to its name, and one whose header lies. */
    struct scene_resource bad = *disc;
    bad.kind = 2; /* gap in the wire tags */
    expect_resource_refusal(
        "an unknown resource kind", &bad, disc_image, disc->size, SCENE_REASON_KIND);
    bad = *disc;
    bad.hash[0] ^= 0xff;
    expect_resource_refusal(
        "a hash that is not the bytes'", &bad, disc_image, disc->size, SCENE_REASON_HASH);
    bad = *disc;
    bad.format = SCENE_FORMAT_RGBA16F;
    bad.w /= 2;
    expect_resource_refusal(
        "the same bytes declared with another format",
        &bad,
        disc_image,
        disc->size,
        SCENE_REASON_RESOURCE);
    bad = *disc;
    bad.size = disc->size - 4;
    expect_resource_refusal(
        "a size that is not the image's", &bad, disc_image, disc->size, SCENE_REASON_KIND);
    const uint64_t texel = 0x3C007E0000000000ULL;
    bad = (struct scene_resource){
        .kind = SCENE_RESOURCE_IMAGE, .format = SCENE_FORMAT_RGBA16F, .w = 1, .h = 1, .size = 8
    };
    sha256(&texel, sizeof texel, bad.hash);
    expect_resource_refusal(
        "a non-finite image texel", &bad, &texel, sizeof texel, SCENE_REASON_COLOR);
}

static void surface(uint32_t id, uint32_t parent, float x, float y) {
    struct scene_node n;
    node(&n, id, parent, SCENE_NODE_SURFACE);
    n.x = x;
    n.y = y;
    n.w = 120;
    n.h = 80;
    put(&n, "a surface");
}

static void present_frame(const char* what) {
    if (cell_present() != 0) {
        fail("PRESENT");
    }
    frame_or_fail(what);
}

/* Surfaces (cell/scene.h, "Surfaces"): one with a shadow and a box under
 * it, and a second that is not under it, which ends the first: the
 * compositor says so. Two more, each under the one before, are as many
 * as a client may have, the ended one too: one more is refused. Then all
 * are deleted, each with what is under it, and the tree is as it was. */
static void surfaces(void) {
    surface(SURFACE, 0, 60, 60);
    struct scene_node n;
    node(&n, 30, SURFACE, SCENE_NODE_BOX);
    n.y = 4;
    n.w = 120;
    n.h = 80;
    n.color = 0x359A000000000000ULL;
    n.blur = 8;
    put(&n, "a shadow");
    box(31, SURFACE, 0, 0, 120, 80, 0x3C002C0A2CC238FAULL);
    present_frame("a surface");
    surface(SURFACE + 1, 0, 200, 60);
    present_frame("a second surface");
    if ((ended & 1) == 0) {
        fail("a second surface came and the first was not said to have ended");
    }
    SAY("rects: a second surface ended the first, as the compositor said\n");
    surface(SURFACE + 2, SURFACE + 1, 120, 0);
    surface(SURFACE + 3, SURFACE + 2, 120, 0);
    present_frame("a surface under a surface under a surface");
    node(&n, SURFACE + 4, 0, SCENE_NODE_SURFACE);
    n.w = 16;
    n.h = 16;
    expect_refusal("a surface more than a client may have", &n, SCENE_REASON_FULL);
    /* The first, with its boxes, and the second, with the two under it. */
    if (cell_node_delete(SURFACE) <= 0 || cell_node_delete(SURFACE + 1) <= 0) {
        fail("NODE_DELETE of a surface");
    }
}

void cell_main(const struct sys_boot_info* boot) {
    compositor = (int64_t)boot->boot_cap;
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: is a compositor named?");
    }
    SAY("rects: a tile of ");
    put_u64(info.w);
    SAY("x");
    put_u64(info.h);
    SAY("\n");
    make_disc();
    make_big();
    struct scene_resource disc;
    memset(&disc, 0, sizeof disc);
    disc.kind = SCENE_RESOURCE_IMAGE;
    disc.format = SCENE_FORMAT_RGBA8;
    disc.w = DISC;
    disc.h = DISC;
    disc.size = sizeof disc_image;
    resource_put(&disc, disc_image, "the disc");
    struct scene_resource big;
    memset(&big, 0, sizeof big);
    big.kind = SCENE_RESOURCE_IMAGE;
    big.format = SCENE_FORMAT_RGBA8;
    big.w = BIG;
    big.h = BIG;
    big.size = sizeof big_image;
    resource_put(&big, big_image, "the gradient");
    box(1, 0, 0, 0, (float)info.w, (float)info.h, 0x3C00236523652365ULL); /* the background */
    box(2, 0, 40, 40, 200, 120, 0x3C002C0A2CC238FAULL);
    box(3, 0, 120, 100, 200, 120, 0x38043C003C003C00ULL); /* half transparent, over the red */
    struct scene_node g;                                  /* a clip: the box inside is cut */
    node(&g, 4, 0, SCENE_NODE_GROUP);
    g.x = 400;
    g.y = 40;
    g.w = 100;
    g.h = 100;
    put(&g, "the group");
    box(5, 4, 50, 50, 100, 100, 0x3C002E7F39C73196ULL);
    image(10, 40, 300, DISC, DISC, &disc);          /* at its size */
    image(11, 160, 300, 3 * DISC, 3 * DISC, &disc); /* three times it */
    image(12, 40, 520, BIG / 2, BIG / 2, &big);     /* half its side, over the background */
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
    if (cell_display_info(compositor, &di) == 0) {
        fail("the boot capability is a Display");
    }
    SAY("rects: the boot capability is not a Display\n");
    refusals(&disc);
    surfaces();
    if (cell_present() != 0) { /* the tree as it was, shown once more: neither the refusals nor the
                                  surfaces changed it */
        fail("PRESENT");
    }
    frame_or_fail("the last frame");
    SAY("rects: done\n");
}
