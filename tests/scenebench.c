/* tests/scenebench: the compositor's numbers (docs/m4.md 7, acceptance 10
 * and 11). Beside the compositor it shows thirteen scenes in turn, twenty
 * frames each: nothing, 100 boxes, 1,000 boxes, a box painted with an
 * image the size of its tile, 50 lines of text, 100 round shadows,
 * three of groups (cell/scene.h, "Scopes"): the 100 boxes under one at a
 * half, under one with a rounded clip, and eight at a half of two boxes
 * that overlap, the 100 boxes filled by an effect
 * (SCENE_EFFECT_SHIMMER), and three of them under boxes of the backdrop
 * paint (SCENE_PAINT_BACKDROP): a pane, one over the whole tile, and
 * eight panes, all a frame has; the frame messages say what each
 * composite cost, and the clock before each present against the frame's shown time says how long a
 * present takes to reach the screen. It also times 1,000 puts into the ring. With tests/hello
 * beside it as a busy cell, or two of them, the same numbers under load:
 *   ./run.sh compositor=0 gpu=2 _build/apps/compositor.g.bin _build/tests/scenebench.bin
 * _build/apps/gpu.g.bin
 *   ./run.sh compositor=0 gpu=3 _build/apps/compositor.g.bin _build/tests/scenebench.bin
 * _build/tests/hello.bin _build/apps/gpu.g.bin */
#include "cell/cell.h"
#include "tests/bench_color.h"

#define SAY(s)  cell_write(s, sizeof s - 1)
#define FRAMES  20 /* presents per scene */
#define LINES   50
#define GLYPHS  48
#define BOX_MAX 1000
#define HALF    0x3800000000000000ULL /* a group's opacity of a half: its color's alpha */

struct stat {
    uint64_t min, max, sum, n;
};

static struct scene_msg_info info;
static uint8_t*              image; /* the tile's size, RGBA */
static struct scene_resource image_r;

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
    SAY("scenebench: FAILED: ");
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
    SAY(" us");
}

static void node(struct scene_node* n, uint32_t id, uint32_t kind) {
    memset(n, 0, sizeof *n);
    n->id = id;
    n->kind = kind;
}

static void put(const struct scene_node* n) {
    if (cell_node_put(n) <= 0) {
        fail("NODE_PUT into the ring");
    }
}

/* count boxes of 40 x 40 spread over the tile, under parent, every
 * other one half transparent, each seen through a Gaussian of blur
 * units with its corners round by as much, a shadow as a menu casts
 * one, or for 0 the box itself; each filled by effect, a wave of 400
 * units that passes in two seconds, or for 0 by its color. */
static void boxes(uint32_t count, float blur, uint32_t parent, uint32_t effect) {
    for (uint32_t i = 0; i < count; i++) {
        struct scene_node n;
        node(&n, 100 + i, SCENE_NODE_BOX);
        n.parent = parent;
        n.x = (float)((i * 37) % (info.w - 40));
        n.y = (float)((i * 53) % (info.h - 40));
        n.w = 40;
        n.h = 40;
        n.color = i % 2 == 0 ? bench_color(i) : 0x380432D932D932D9ULL;
        n.blur = blur;
        for (uint32_t c = 0; c < 4; c++) {
            n.radii[c] = blur;
        }
        if (effect != 0) {
            n.paint = SCENE_PAINT_EFFECT;
            n.effect = effect;
            n.source[0] = 2;
            n.source[1] = 400;
            n.source[2] = 0.4f;
            n.source[3] = 1;
        }
        put(&n);
    }
}

/* Pane id of glass over the boxes: a box of the backdrop paint that
 * blurs what is under it by blur units, after the boxes among its
 * siblings. */
static void glass(uint32_t id, float x, float y, float w, float h, float blur) {
    struct scene_node n;
    node(&n, id, SCENE_NODE_BOX);
    n.order = 1;
    n.x = x;
    n.y = y;
    n.w = w;
    n.h = h;
    n.paint = SCENE_PAINT_BACKDROP;
    n.source[0] = blur;
    put(&n);
}

static void clear_boxes(uint32_t count) {
    for (uint32_t i = 0; i < count; i++) {
        if (cell_node_delete(100 + i) <= 0) {
            fail("NODE_DELETE");
        }
    }
}

/* The scene as it stands presented FRAMES times; what each frame cost
 * and how long a present took to be shown. */
static void measure(const char* what) {
    struct stat composite = { 0, 0, 0, 0 };
    struct stat to_shown = { 0, 0, 0, 0 };
    for (uint32_t f = 0; f < FRAMES; f++) {
        uint64_t before = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
        if (cell_present() != 0) {
            fail("PRESENT");
        }
        union scene_reply reply;
        if (cell_scene_event(&reply) != SCENE_MSG_FRAME) {
            fail("the compositor refused something");
        }
        stat_add(&composite, reply.frame.composite_ns / 1000);
        stat_add(
            &to_shown, reply.frame.shown_ns > before ? (reply.frame.shown_ns - before) / 1000 : 0);
    }
    SAY("scenebench: ");
    say(what);
    SAY(": composite ");
    stat_say("", &composite);
    SAY("; present to shown ");
    stat_say("", &to_shown);
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: run with compositor=0 and the compositor first");
    }
    /* 1. Nothing: the tile as the compositor clears it. */
    measure("an empty frame");
    /* 2 and 3. Boxes, with the time of their puts: the first thousand
     * touch the ring's pages, the second thousand are the number. */
    boxes(100, 0, 0, 0);
    measure("100 rects");
    clear_boxes(100);
    uint64_t t0 = cell_ticks();
    boxes(BOX_MAX, 0, 0, 0);
    uint64_t t1 = cell_ticks();
    clear_boxes(BOX_MAX);
    uint64_t t2 = cell_ticks();
    boxes(BOX_MAX, 0, 0, 0);
    uint64_t t3 = cell_ticks();
    SAY("scenebench: NODE_PUT: ");
    put_u64((t3 - t2) * 1000000000 / cell_ticks_per_second() / BOX_MAX);
    SAY(" ns per node over 1,000, after ");
    put_u64((t1 - t0) * 1000000000 / cell_ticks_per_second() / BOX_MAX);
    SAY(" for the first 1,000 on fresh pages; NODE_DELETE ");
    put_u64((t2 - t1) * 1000000000 / cell_ticks_per_second() / BOX_MAX);
    SAY(" ns per node\n");
    measure("1,000 rects");
    clear_boxes(BOX_MAX);
    /* 4. A box painted with an image the size of the tile, drawn at its size. */
    uint64_t size = (uint64_t)info.w * info.h * 4;
    int64_t  object = cell_mem_create((size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
    if (object <= 0) {
        fail("MEM_CREATE for the image's pixels");
    }
    image = cell_mem_map(
        object, NULL); /* the pixels are made here, then copied into the resource */
    if (image == NULL) {
        fail("MEM_MAP");
    }
    for (uint32_t y = 0; y < info.h; y++) {
        for (uint32_t x = 0; x < info.w; x++) {
            uint8_t* p = image + ((uint64_t)y * info.w + x) * 4;
            p[0] = (uint8_t)(x * 255 / info.w);
            p[1] = (uint8_t)(y * 255 / info.h);
            p[2] = 96;
            p[3] = 255;
        }
    }
    memset(&image_r, 0, sizeof image_r);
    image_r.kind = SCENE_RESOURCE_IMAGE;
    image_r.format = SCENE_FORMAT_RGBA8;
    image_r.w = info.w;
    image_r.h = info.h;
    image_r.size = size;
    t0 = cell_ticks();
    if (cell_resource_put(&image_r, image) != 0) {
        fail("RESOURCE");
    }
    SAY("scenebench: RESOURCE of ");
    put_u64(size / 1024);
    SAY(" KiB sent in ");
    put_u64((cell_ticks() - t0) * 1000000 / cell_ticks_per_second());
    SAY(" us\n");
    struct scene_node n;
    node(&n, 2, SCENE_NODE_BOX);
    n.w = (float)info.w;
    n.h = (float)info.h;
    n.paint = SCENE_PAINT_IMAGE;
    n.source[2] = (float)info.w;
    n.source[3] = (float)info.h;
    memcpy(n.resource, image_r.hash, sizeof n.resource);
    put(&n);
    measure("a full-tile image");
    if (cell_node_delete(2) <= 0) {
        fail("NODE_DELETE of the image");
    }
    /* 5. Fifty lines of text. */
    const uint8_t* font = cell_font();
    for (uint32_t i = 0; i < LINES; i++) {
        struct {
            struct scene_node n;
            char              text[SCENE_TEXT_MAX];
        } line;
        node(&line.n, 1000 + i, SCENE_NODE_TEXT);
        line.n.x = 8;
        line.n.y = (float)(4 + i * 14);
        line.n.color = 0x3C003C003C003C00ULL;
        memcpy(line.n.resource, font, sizeof line.n.resource);
        for (uint32_t k = 0; k < GLYPHS; k++) {
            line.text[k] = (char)(33 + (i + k) % 94);
        }
        line.n.text_size = GLYPHS;
        put(&line.n);
    }
    measure("50 lines of 48 glyphs");
    for (uint32_t i = 0; i < LINES; i++) {
        if (cell_node_delete(1000 + i) <= 0) {
            fail("NODE_DELETE of a line");
        }
    }
    /* 6. Scene 2's boxes as shadows: each fills what its Gaussian reaches,
     * and its corners take the painter's integral over a corner's notch. */
    boxes(100, 8, 0, 0);
    measure("100 shadows of blur 8, corners of 8");
    clear_boxes(100);
    /* 7. Scene 2's boxes under a group at a half: more things than the
     * compositor looks through for two that overlap, so one picture of
     * them all, drawn first and then in their place. */
    node(&n, 3, SCENE_NODE_GROUP);
    n.flags = SCENE_NODE_OPACITY;
    n.color = HALF;
    put(&n);
    boxes(100, 0, 3, 0);
    measure("100 rects in a group at a half, one picture");
    clear_boxes(100);
    /* 8. The same under a group that clips to the tile with round
     * corners: no picture, each box names the clip. */
    node(&n, 3, SCENE_NODE_GROUP);
    n.w = (float)info.w;
    n.h = (float)info.h;
    for (uint32_t c = 0; c < 4; c++) {
        n.radii[c] = 16;
    }
    put(&n);
    boxes(100, 0, 3, 0);
    measure("100 rects in a group with a rounded clip");
    clear_boxes(100);
    if (cell_node_delete(3) <= 0) {
        fail("NODE_DELETE of the group");
    }
    /* 9. Eight groups at a half, in each two boxes that overlap: eight
     * pictures, all a frame has. */
    for (uint32_t i = 0; i < 8; i++) {
        node(&n, 10 + i, SCENE_NODE_GROUP);
        n.x = (float)(8 + i * 72);
        n.y = 8;
        n.flags = SCENE_NODE_OPACITY;
        n.color = HALF;
        put(&n);
        for (uint32_t k = 0; k < 2; k++) {
            struct scene_node b;
            node(&b, 100 + 2 * i + k, SCENE_NODE_BOX);
            b.parent = 10 + i;
            b.order = k;
            b.x = (float)(20 * k);
            b.y = (float)(20 * k);
            b.w = 40;
            b.h = 40;
            b.color = bench_color(2 * i + k);
            put(&b);
        }
    }
    measure("8 groups at a half of two rects that overlap, 8 pictures");
    for (uint32_t i = 0; i < 8; i++) {
        if (cell_node_delete(10 + i) <= 0) {
            fail("NODE_DELETE of a group");
        }
    }
    /* 10. Scene 2's boxes, each filled by the catalog's shimmer: the
     * effect's pipeline draws them, and the display ticks while they
     * show. */
    boxes(100, 0, 0, SCENE_EFFECT_SHIMMER);
    measure("100 rects that shimmer");
    clear_boxes(100);
    /* 11 to 13. Scene 2's boxes under glass: the frame is drawn onto a
     * texture of the compositor's own, and each pane takes three passes
     * over a picture of what is under it. A pane of 320 by 200 that
     * blurs by 8 units, one over the whole tile that blurs by 24, and
     * eight panes of 120 by 200, each of which reads what the ones
     * before it drew. */
    boxes(100, 0, 0, 0);
    glass(20, 160, 100, 320, 200, 8);
    measure("100 rects under glass of 320 by 200, blur 8");
    glass(20, 0, 0, (float)info.w, (float)info.h, 24);
    measure("100 rects under glass over the tile, blur 24");
    for (uint32_t i = 0; i < 8; i++) {
        glass(20 + i, (float)(16 + i * 140), 100, 120, 200, 8);
    }
    measure("100 rects under 8 panes of glass of 120 by 200, blur 8");
    SAY("scenebench: done\n");
}
