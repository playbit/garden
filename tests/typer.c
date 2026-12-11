/* tests/typer: a client that types (docs/m5.md 6). One field, a box that
 * asks for input with a text node in it; a click gives it the focus, and
 * keys supply their UTF-8 text, backspace takes
 * one back, and the line is put again on every change. Every key message
 * is printed. It presents once per frame for four seconds of the
 * display's period, 240 frames at 60 Hz, 480 at 120, then exits saying
 * what the field holds.
 *   ./run.sh compositor=0 gpu=2 input=tests/typer.input frames=250 _build/apps/compositor.g.bin
 * _build/tests/typer.bin _build/apps/gpu.g.bin */
#include "cell/cell.h"

#define SAY(s)  cell_write(s, sizeof s - 1)
#define SECONDS 4 /* of the display's frames: the script fits in them */

static const uint8_t* font;
static char           field[SCENE_TEXT_MAX];
static uint32_t       length;
static uint32_t       key_messages;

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
    SAY("typer: FAILED: ");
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

static void text(
    uint32_t id, uint32_t parent, float x, float y, uint64_t color, const char* s, uint32_t n) {
    struct {
        struct scene_node n;
        char              text[SCENE_TEXT_MAX];
    } t;
    memset(&t.n, 0, sizeof t.n);
    t.n.id = id;
    t.n.parent = parent;
    t.n.kind = SCENE_NODE_TEXT;
    t.n.x = x;
    t.n.y = y;
    t.n.color = color;
    memcpy(t.n.resource, font, sizeof t.n.resource);
    memcpy(t.text, s, n);
    t.n.text_size = n;
    put(&t.n);
}

static void key(const struct scene_msg_key* k) {
    key_messages++;
    SAY("typer: key ");
    put_u64(k->code);
    if (k->value == 1) {
        SAY(" down");
    } else if (k->value == 0) {
        SAY(" up");
    } else {
        SAY(" repeat");
    }
    SAY(", modifiers ");
    put_u64(k->modifiers);
    SAY("\n");
    if (k->value == 0) {
        return;
    }
    if (k->logical == SYS_KEY_NAMED + 14) { /* KEY_BACKSPACE */
        if (length != 0) {
            do {
                length--;
            } while (length != 0 && ((unsigned char)field[length] & 0xc0) == 0x80);
        }
    } else {
        if (k->text_size == 0 || k->text_size > sizeof k->text
            || k->text_size > sizeof field - length)
        {
            return;
        }
        memcpy(field + length, k->text, k->text_size);
        length += k->text_size;
    }
    text(3, 2, 8, 12, 0x3C00236523652365ULL, field, length);
}

void cell_main(const struct sys_boot_info* boot) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        fail("opening the scene: run with compositor=0 and the compositor first");
    }
    font = cell_font();
    struct scene_node n;
    memset(&n, 0, sizeof n);
    n.id = 1; /* the background */
    n.kind = SCENE_NODE_BOX;
    n.w = (float)info.w;
    n.h = (float)info.h;
    n.color = 0x3C002556247D23B0ULL;
    put(&n);
    memset(&n, 0, sizeof n);
    n.id = 2; /* the field */
    n.kind = SCENE_NODE_BOX;
    n.flags = SCENE_NODE_INPUT;
    n.x = 40;
    n.y = 60;
    n.w = 600;
    n.h = 40;
    n.color = 0x3C003A753A753A75ULL;
    put(&n);
    text(3, 2, 8, 12, 0x3C00236523652365ULL, field, 0);
    static const char hint[] = "click the field and type; backspace takes one back";
    text(4, 0, 40, 120, 0x3C0036E0363E35BDULL, hint, sizeof hint - 1);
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
                if (r.pointer.what == SCENE_POINTER_DOWN) {
                    SAY("typer: the field was clicked\n");
                }
            } else if (kind == SCENE_MSG_KEY) {
                key(&r.key);
            } else if (kind == SCENE_MSG_REFUSED) {
                fail("the compositor refused something");
            }
        }
    }
    SAY("typer: ");
    put_u64(key_messages);
    SAY(" key messages; the field says \"");
    cell_write(field, length);
    SAY("\"\n");
}
