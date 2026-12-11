/* tests/clicker: a client that takes input (docs/m5.md 6). Twelve boxes that
 * ask for input in a tile; a click turns one on or off, and a text line
 * under them says which was clicked last and when, from the message's
 * time. Every pointer and key message it gets is printed, so that a
 * scripted run's console is a transcript and its frames are the state.
 * It presents once per frame for four seconds of the display's period,
 * 240 frames at 60 Hz, 480 at 120, then exits.
 *   ./run.sh compositor=0 gpu=2 input=tests/clicker.input frames=250
 * _build/apps/compositor.g.bin _build/tests/clicker.bin _build/apps/gpu.g.bin */
#include "cell/cell.h"

#define SAY(s)  cell_write(s, sizeof s - 1)
#define ROWS    3
#define COLS    4
#define BOX_W   120
#define BOX_H   80
#define SECONDS 4 /* of the display's frames: the scripts fit in them */

static const uint8_t* font;
static uint8_t        on[ROWS * COLS];
static uint32_t       pointer_messages;
static uint32_t       key_messages;
static uint64_t       first_ns; /* the first pointer message's time: the line's zero */

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

/* A number of units: whole, or to two decimals. */
static void put_units(float v) {
    if (v < 0) {
        SAY("-");
        v = -v;
    }
    uint64_t hundredths = (uint64_t)(v * 100 + 0.5f);
    put_u64(hundredths / 100);
    if (v != (float)(uint64_t)v) {
        char d[3] = { '.', (char)('0' + hundredths / 10 % 10), (char)('0' + hundredths % 10) };
        cell_write(d, sizeof d);
    }
}

static void fail(const char* what) {
    SAY("clicker: FAILED: ");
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

/* Box i of the grid, on or off. */
static void box(uint32_t i) {
    struct scene_node n;
    memset(&n, 0, sizeof n);
    n.id = 10 + i;
    n.kind = SCENE_NODE_BOX;
    n.flags = SCENE_NODE_INPUT;
    n.x = (float)(40 + (i % COLS) * (BOX_W + 40));
    n.y = (float)(60 + (i / COLS) * (BOX_H + 40));
    n.w = BOX_W;
    n.h = BOX_H;
    n.color = on[i] ? 0x3C00338A38173058ULL : 0x3C002F5B2E352D55ULL;
    put(&n);
}

/* The line under the grid: which box was clicked last and when, from the
 * first pointer message, to 10 ms, so that a scripted boot's frames hash
 * the same as the last boot's. */
static void line(uint32_t i, uint64_t when_ms) {
    struct {
        struct scene_node n;
        char              text[SCENE_TEXT_MAX];
    } t;
    memset(&t.n, 0, sizeof t.n);
    t.n.id = 2;
    t.n.kind = SCENE_NODE_TEXT;
    t.n.x = 40;
    t.n.y = 440;
    t.n.color = 0x3C003C003C003C00ULL;
    memcpy(t.n.resource, font, sizeof t.n.resource);
    const char* a = "clicked: ";
    uint32_t    k = 0;
    while (a[k] != 0) {
        t.text[k] = a[k];
        k++;
    }
    if (i == 0) {
        memcpy(t.text + k, "none", 4);
        k += 4;
    } else {
        char     d[20];
        uint32_t m = 0;
        uint64_t v = i;
        do {
            d[m++] = (char)('0' + v % 10);
            v /= 10;
        } while (v != 0);
        while (m != 0) {
            t.text[k++] = d[--m];
        }
        memcpy(t.text + k, " at +", 5);
        k += 5;
        v = when_ms;
        m = 0;
        do {
            d[m++] = (char)('0' + v % 10);
            v /= 10;
        } while (v != 0);
        while (m != 0) {
            t.text[k++] = d[--m];
        }
        memcpy(t.text + k, " ms", 3);
        k += 3;
    }
    t.n.text_size = k;
    put(&t.n);
}

static void say_pointer(const struct scene_msg_pointer* p) {
    if (pointer_messages == 0) {
        first_ns = p->time_ns;
    }
    pointer_messages++;
    SAY("clicker: pointer ");
    switch (p->what) {
        case SCENE_POINTER_ENTER: SAY("enter"); break;
        case SCENE_POINTER_LEAVE: SAY("leave"); break;
        case SCENE_POINTER_MOVE:  SAY("move"); break;
        case SCENE_POINTER_DOWN:  SAY("down"); break;
        case SCENE_POINTER_UP:    SAY("up"); break;
        case SCENE_POINTER_WHEEL: SAY("wheel"); break;
        default:                  fail("a pointer message of no kind");
    }
    SAY(" node ");
    put_u64(p->node);
    SAY(" at ");
    put_units(p->x);
    SAY(",");
    put_units(p->y);
    if (p->what == SCENE_POINTER_DOWN || p->what == SCENE_POINTER_UP) {
        SAY(" button ");
        put_u64(p->button);
    }
    if (p->what == SCENE_POINTER_WHEEL) {
        SAY(" units ");
        put_units(p->value);
    }
    SAY(", t ");
    put_u64(p->time_ns / 1000000);
    SAY(" ms\n");
}

void cell_main(const struct sys_boot_info* boot) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: run with compositor=0 and the compositor first");
    }
    font = cell_font();
    struct scene_node bg;
    memset(&bg, 0, sizeof bg);
    bg.id = 1;
    bg.kind = SCENE_NODE_BOX;
    bg.w = (float)info.w;
    bg.h = (float)info.h;
    bg.color = 0x3C002556247D23B0ULL;
    put(&bg);
    for (uint32_t i = 0; i < ROWS * COLS; i++) {
        box(i);
    }
    line(0, 0);
    if (info.period_ns == 0) {
        fail("a period of zero");
    }
    uint32_t frames = (uint32_t)((SECONDS * 1000000000ull + info.period_ns / 2) / info.period_ns);
    for (uint32_t f = 0; f < frames; f++) {
        if (cell_present() != 0) {
            fail("PRESENT");
        }
        for (;;) { /* Bound: the compositor answers every present with a frame */
            union scene_reply r;
            uint32_t          kind = cell_scene_event(&r);
            if (kind == SCENE_MSG_FRAME) {
                break;
            }
            if (kind == SCENE_MSG_POINTER) {
                say_pointer(&r.pointer);
                if (r.pointer.what == SCENE_POINTER_DOWN && r.pointer.button == SYS_BUTTON_LEFT
                    && r.pointer.node >= 10 && r.pointer.node < 10 + ROWS * COLS)
                {
                    uint32_t i = r.pointer.node - 10;
                    on[i] = !on[i];
                    box(i);
                    line(r.pointer.node, (r.pointer.time_ns - first_ns + 5000000) / 10000000 * 10);
                }
            } else if (kind == SCENE_MSG_KEY) {
                key_messages++;
                SAY("clicker: key ");
                put_u64(r.key.code);
                if (r.key.value == 1) {
                    SAY(" down");
                } else if (r.key.value == 0) {
                    SAY(" up");
                } else {
                    SAY(" repeat");
                }
                SAY(" for node ");
                put_u64(r.key.node);
                SAY("\n");
            } else if (kind == SCENE_MSG_REFUSED) {
                fail("the compositor refused something");
            }
        }
    }
    SAY("clicker: ");
    put_u64(pointer_messages);
    SAY(" pointer messages, ");
    put_u64(key_messages);
    SAY(" key messages; on:");
    for (uint32_t i = 0; i < ROWS * COLS; i++) {
        if (on[i]) {
            SAY(" ");
            put_u64(10 + i);
        }
    }
    SAY("\n");
}
