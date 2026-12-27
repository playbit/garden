/* The subset of std.scene used by native test cells. Keep tags as raw
 * integers so tests can submit invalid values to the G compositor. */
#ifndef TESTS_SCENE_H
#define TESTS_SCENE_H

#include "cell/cell.h"

#define SCENE_NODE_MAX          4096
#define SCENE_TEXT_MAX          256
#define SCENE_DEPTH_MAX         32
#define SCENE_RING_SIZE         SYS_U64(0x100000)
#define SCENE_RESOURCE_SIZE_MAX SYS_U64(0x4000000)
#define SCENE_RING_MAGIC        0x334E4952
#define SCENE_SURFACES_MAX      4

#define SCENE_NODE_GROUP     1
#define SCENE_NODE_BOX       2
#define SCENE_NODE_OUTLINE   5
#define SCENE_NODE_GLYPH_RUN 6
#define SCENE_NODE_SURFACE   7

#define SCENE_BLEND_MULTIPLY   2
#define SCENE_BLEND_LUMINOSITY 17
#define SCENE_PAINT_IMAGE      1
#define SCENE_PAINT_EFFECT     2
#define SCENE_PAINT_BACKDROP   3
#define SCENE_EFFECT_SHIMMER   1
#define SCENE_NODE_INPUT       0x1
#define SCENE_NODE_SCROLL      0x2
#define SCENE_NODE_OPACITY     0x40
#define SCENE_NODE_SELECTABLE  0x80
#define SCENE_CURVE_NONE       0
#define SCENE_CURVE_LINEAR     1
#define SCENE_CURVE_EASE_OUT   4

#define SCENE_RECORD_NODE_PUT    1
#define SCENE_RECORD_NODE_DELETE 2
#define SCENE_RECORD_PAD         3

#define SCENE_RESOURCE_IMAGE 1
#define SCENE_FORMAT_RGBA8   1
#define SCENE_FORMAT_RGBA16F 2

#define SCENE_MSG_RING     1
#define SCENE_MSG_RESOURCE 2
#define SCENE_MSG_PRESENT  3
#define SCENE_MSG_INFO     4
#define SCENE_MSG_FRAME    5
#define SCENE_MSG_REFUSED  6
#define SCENE_MSG_POINTER  7
#define SCENE_MSG_KEY      8
#define SCENE_MSG_SCROLLED 9
#define SCENE_MSG_NEXT     11
#define SCENE_MSG_ENDED    12
#define SCENE_MSG_GPU      14

#define SCENE_POINTER_ENTER 1
#define SCENE_POINTER_LEAVE 2
#define SCENE_POINTER_MOVE  3
#define SCENE_POINTER_DOWN  4
#define SCENE_POINTER_UP    5
#define SCENE_POINTER_WHEEL 6

#define SCENE_REFUSED_RECORD   1
#define SCENE_REFUSED_RESOURCE 2
#define SCENE_REASON_ID        1
#define SCENE_REASON_PARENT    2
#define SCENE_REASON_KIND      3
#define SCENE_REASON_RESOURCE  4
#define SCENE_REASON_HASH      6
#define SCENE_REASON_FULL      7
#define SCENE_REASON_SOURCE    8
#define SCENE_REASON_COLOR     10
#define SCENE_REASON_NUMBER    11

struct scene_placement {
    uint32_t id;
    int32_t  x, y; /* baseline origin in 26.6 units from the node's top left */
};

struct scene_node {        /* 192 bytes, then text_size bytes: glyph run payload */
                           /* and the said_size bytes they say */
    uint32_t id;           /* 1..SCENE_NODE_MAX, the client's choice; 0 is the root */
    uint32_t parent;       /* 0 the root, or a node of this client */
    uint32_t kind;         /* SCENE_NODE_* */
    uint32_t order;        /* among siblings, lowest first; ties by id */
    float    x, y;         /* from the parent's origin and scroll */
    float    w, h;         /* group: the clip when both are nonzero; box, outline: size; */
                           /* glyph run: bounds; cell: the tile; surface: what is kept */
                           /* on the display */
    float    radii[4];     /* box, cell, group: the corners' radii, from the top left clockwise */
    uint64_t color;        /* box: a COLOR paint's fill; outline, glyph run: the ink; */
                           /* group: with SCENE_NODE_OPACITY, its opacity as the alpha */
    uint64_t border_color; /* box: its border's */
    float    border;       /* box: the border's width; 0 for none */
    uint32_t paint;        /* box, glyph run: SCENE_PAINT_* */
    float    source[4];    /* IMAGE paint: the part of the image drawn, x, y, w, h */
                           /* in its pixels; EFFECT paint: the effect's numbers; */
                           /* BACKDROP paint: the blur's deviation, then zeros */
    float    scroll_x, scroll_y;   /* group: added to every child's position */
    float    content_w, content_h; /* SCROLL: the content's size */
    float    em;                   /* glyph run: the em's size in units, 1..256 */
    uint32_t weight; /* glyph run: the outline face's F2DOT14 weight + 16384; 0 for a color font */
    uint32_t flags;  /* SCENE_NODE_*, or 0 */
    uint32_t curve;  /* SCENE_CURVE_* */
    uint32_t duration_ms;  /* with a curve: how long the motion takes; else zero */
    uint32_t text_size;    /* GLYPH_RUN payload bytes, 0..SCENE_TEXT_MAX */
    uint32_t cell;         /* CELL: the cell whose client it shows */
    uint8_t  resource[32]; /* IMAGE paint, outline or glyph run: the hash; else zero */
    float    bounce;       /* CURVE_SPRING: -0.9 to 0.9; else zero */
    uint32_t said_size;    /* glyph run: the payload's last bytes, the UTF-8 it shows; else zero */
    float    blur;         /* box, COLOR paint, no border: its Gaussian's standard deviation; */
                           /* 0 for a box with an edge */
    uint32_t effect;       /* EFFECT paint: SCENE_EFFECT_*; else zero */
    uint32_t seed;         /* EFFECT paint: what its effect makes of it; else zero */
    uint32_t row_first;    /* outline: zero-based shape index. Glyph run: first node id or first
                              list draw offset + 1, 0 for itself. Zero otherwise. */
    uint32_t blend;        /* group: SCENE_BLEND_*, else zero */
};

struct scene_ring {
    uint32_t magic; /* SCENE_RING_MAGIC */
    uint32_t size;  /* SCENE_RING_SIZE */
    uint64_t head;  /* the client: bytes written, free-running */
    uint8_t  pad[48];
};

struct scene_record { /* 16 bytes, then the body, the whole padded to 16 */
    uint32_t size;    /* header, body and padding */
    uint32_t type;    /* SCENE_RECORD_* */
    uint64_t seq;     /* the client's count of records; REFUSED names it */
};

struct scene_resource { /* in the RESOURCE message; the bytes are in the object */
    uint32_t kind;      /* SCENE_RESOURCE_* */
    uint32_t w, h;      /* image or outline dimensions */
    uint32_t format;    /* SCENE_FORMAT_* */
    uint64_t size;      /* the bytes, from the object's start */
    uint8_t  hash[32];  /* SHA-256 of the bytes: the name nodes use */
};

struct scene_caret {
    uint32_t node, generation, field;
    float    x, y, w, h; /* local to node, in scene units */
};

struct scene_msg_client {
    uint32_t              kind;
    uint32_t              cell;     /* KEYS */
    struct scene_resource resource; /* RESOURCE; RELEASE, its hash */
    struct sys_cap_slot   object;   /* RING, RESOURCE: the object, tagged */
    struct sys_cap_slot   reply;    /* GPU: the Channel the answer goes on, SEND, tagged */
    struct scene_caret    caret;    /* CARET: the currently focused field */
};

struct scene_msg_info {
    uint32_t kind;
    uint32_t w, h;      /* the client's root: its tile */
    uint32_t cell;      /* the client's own cell, as a CELL node and KEYS name one: */
                        /* what a home's CELL node must not name                    */
    uint64_t period_ns; /* the frame period */
};

struct scene_msg_frame {
    uint32_t kind;
    uint32_t reserved;
    uint64_t frame;    /* the frame's number */
    uint64_t shown_ns; /* when it reached the screen, CLOCK_MONOTONIC */
    uint64_t period_ns;
    uint64_t composite_ns; /* what the compositor spent drawing it: the budget's number */
    uint64_t tail;         /* the ring's bytes the compositor has read, free-running */
};

struct scene_msg_pointer { /* 48 bytes */
    uint32_t kind;         /* SCENE_MSG_POINTER */
    uint32_t what;         /* SCENE_POINTER_* */
    uint32_t node;         /* the target */
    uint32_t button;       /* DOWN, UP: SYS_BUTTON_*; WHEEL: 0 vertical, 1 horizontal */
    float    x, y;         /* the pointer, from the node's origin, in units */
    float    value;        /* WHEEL: how far, in units, positive away (docs/m5.md 4) */
    uint32_t buttons;      /* the buttons held, a bit per SYS_BUTTON_* */
    uint64_t time_ns;      /* Bedrock's time of the record */
    uint32_t flags;        /* DOWN, UP: SYS_BUTTON_WRITTEN once a program had a button in this grab */
    uint32_t reserved;
};

struct scene_msg_key {  /* 72 bytes */
    uint32_t kind;      /* SCENE_MSG_KEY */
    uint32_t node;      /* the focus */
    uint32_t code;      /* the kernel's KEY_* */
    uint32_t value;     /* 1 down, 0 up, 2 repeat */
    uint32_t modifiers; /* held modifiers */
    uint32_t gesture;   /* native clipboard ticket, delivered to the focus with its key */
    uint64_t time_ns;
    uint32_t logical; /* same layout character or named key as in sys_input */
    uint32_t text_size;
    uint8_t  text[SYS_KEY_TEXT_MAX];
};

struct scene_msg_scrolled {      /* 16 bytes */
    uint32_t kind;               /* SCENE_MSG_SCROLLED */
    uint32_t node;               /* the scroll group */
    float    scroll_x, scroll_y; /* where the compositor put it, clamped to the content */
};

struct scene_msg_ended { /* 8 bytes */
    uint32_t kind;       /* SCENE_MSG_ENDED */
    uint32_t node;       /* the surface */
};

struct scene_msg_refused {
    uint32_t kind;
    uint32_t what;   /* SCENE_REFUSED_* */
    uint64_t seq;    /* the record's, for a record */
    uint32_t reason; /* SCENE_REASON_* */
    uint32_t reserved;
};

union scene_reply {
    uint32_t kind; /* SCENE_MSG_FRAME, _REFUSED, _POINTER, _KEY, _SCROLLED, _ENDED, or, */
                   /* to a client that follows its tile's size, an unasked _INFO     */
    struct scene_msg_info     info;
    struct scene_msg_frame    frame;
    struct scene_msg_refused  refused;
    struct scene_msg_pointer  pointer;
    struct scene_msg_key      key;
    uint8_t                   bytes[224]; /* Also accept a full std.scene.Composition. */
    struct scene_msg_scrolled scrolled;
    struct scene_msg_ended    ended;
};

_Static_assert(sizeof(struct scene_placement) == 12, "a positioned glyph");
_Static_assert(sizeof(struct scene_node) == 192, "a node record is 192 bytes");
_Static_assert(offsetof(struct scene_node, blur) == 172, "a node's blur is at 172");
_Static_assert(offsetof(struct scene_node, effect) == 176, "a node's effect is at 176");
_Static_assert(sizeof(struct scene_ring) == 64, "the ring header is 64 bytes");
_Static_assert(sizeof(struct scene_record) == 16, "a record header is 16 bytes");
_Static_assert(offsetof(struct scene_node, blend) == 188, "a group's blend is the last word");
_Static_assert(sizeof(struct scene_msg_info) == 24, "a size message is 24 bytes");
_Static_assert(sizeof(struct scene_msg_refused) == 24, "a refusal is 24 bytes");
_Static_assert(sizeof(struct scene_resource) == 56, "a resource is 56 bytes");
_Static_assert(
    sizeof(struct scene_msg_client) == 128 && offsetof(struct scene_msg_client, object) == 64
        && offsetof(struct scene_msg_client, reply) == 80
        && offsetof(struct scene_msg_client, caret) == 96,
    "client message keeps its object and reply slots before the caret");
_Static_assert(sizeof(struct scene_msg_frame) == 48, "a frame message is 48 bytes");
_Static_assert(sizeof(struct scene_msg_pointer) == 48, "a pointer message is 48 bytes");
_Static_assert(sizeof(struct scene_msg_key) == 72, "a key message is 72 bytes");
_Static_assert(sizeof(struct scene_caret) == 28, "a caret description is 28 bytes");
_Static_assert(sizeof(struct scene_msg_scrolled) == 16, "a scrolled message is 16 bytes");
_Static_assert(sizeof(struct scene_msg_ended) == 8, "an ended message is 8 bytes");

#endif
