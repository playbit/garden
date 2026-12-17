/* Short labels for the C scene fixtures. Inter Regular's printable ASCII
 * cmap and hmtx advances rounded to scene units at 14 units per em, from
 * src/std/text/inter.ttf. One missing glyph per other UTF-8 scalar.
 * Programs that shape text use std.text. */
#include "tests/scene_client.h"

static const uint8_t inter_hash[32] = {
    0xdc, 0x04, 0x4a, 0xf5, 0xe5, 0x2f, 0xb5, 0x11, 0xd4, 0x2e, 0x7e, 0x07, 0x40, 0x7a, 0x70, 0xb9,
    0xaa, 0xb2, 0x88, 0xf0, 0x90, 0x59, 0x56, 0x55, 0xda, 0xb8, 0x76, 0x17, 0x89, 0x3b, 0x5f, 0x71
};

static const struct {
    uint8_t id, advance;
} label_ascii[] = {
    { 246, 4 },  { 158, 4 }, { 186, 7 }, { 176, 9 },  { 143, 9 },  { 236, 14 }, { 157, 9 },
    { 185, 4 },  { 162, 5 }, { 163, 5 }, { 216, 7 },  { 200, 9 },  { 187, 4 },  { 182, 6 },
    { 188, 4 },  { 178, 5 }, { 147, 9 }, { 148, 6 },  { 149, 9 },  { 150, 9 },  { 151, 9 },
    { 152, 8 },  { 153, 9 }, { 154, 8 }, { 155, 9 },  { 156, 9 },  { 189, 4 },  { 191, 4 },
    { 197, 9 },  { 199, 9 }, { 198, 9 }, { 160, 7 },  { 168, 14 }, { 1, 10 },   { 10, 9 },
    { 11, 10 },  { 14, 10 }, { 15, 8 },  { 20, 8 },   { 21, 10 },  { 23, 10 },  { 24, 4 },
    { 29, 8 },   { 30, 9 },  { 32, 8 },  { 34, 13 },  { 36, 11 },  { 39, 11 },  { 47, 9 },
    { 49, 11 },  { 50, 9 },  { 52, 9 },  { 54, 9 },   { 55, 10 },  { 60, 10 },  { 61, 14 },
    { 63, 10 },  { 64, 10 }, { 66, 9 },  { 164, 5 },  { 181, 5 },  { 165, 5 },  { 215, 7 },
    { 214, 6 },  { 238, 5 }, { 68, 8 },  { 77, 9 },   { 79, 8 },   { 82, 9 },   { 83, 8 },
    { 88, 5 },   { 89, 9 },  { 91, 8 },  { 92, 3 },   { 99, 3 },   { 100, 8 },  { 102, 3 },
    { 104, 12 }, { 106, 8 }, { 109, 8 }, { 117, 9 },  { 119, 9 },  { 120, 5 },  { 122, 7 },
    { 125, 5 },  { 126, 8 }, { 132, 8 }, { 133, 11 }, { 135, 8 },  { 136, 8 },  { 139, 8 },
    { 166, 6 },  { 179, 5 }, { 167, 6 }, { 204, 9 }
};

/* Sixteen placements leave 64 bytes for the inspector. Say a short
 * label whole on its first packet, a longer one in pieces. Return the
 * next free node id so a changing label can delete its old tail. */
static uint32_t label(
    uint32_t    first,
    uint32_t    parent,
    float       x,
    float       y,
    uint64_t    color,
    const char* s,
    uint32_t    size) {
    uint32_t id = first;
    uint32_t at = 0;
    while (at < size) {
        struct {
            struct scene_node node;
            uint8_t           payload[SCENE_TEXT_MAX];
        } run = {
            .node = { .id = id++,
                      .parent = parent,
                      .kind = SCENE_NODE_GLYPH_RUN,
                      .row_first = first,
                      /* At 14 units per em the ink of j, _ and | can reach past the
                       * pen or line by less than one unit on each side. */
                      .x = x - 1,
                      .y = y - 1,
                      .h = 18,
                      .color = color,
                      .em = 14,
                      .weight = 16384 }
        };
        memcpy(run.node.resource, inter_hash, sizeof inter_hash);
        uint32_t start = at;
        int32_t  pen = 0;
        for (unsigned i = 0; i < 16 && at < size; i++) {
            uint32_t               begin = at;
            uint8_t                c = (uint8_t)s[at++];
            struct scene_placement p = { .x = (pen + 1) * 64, .y = 14 * 64 };
            if (c >= 32 && c <= 126) {
                p.id = label_ascii[c - 32].id;
                pen += label_ascii[c - 32].advance;
            } else {
                while (at < size && at - begin < 4 && (s[at] & 0xc0) == 0x80)
                    at++;
                pen += 10;
            }
            memcpy(run.payload + run.node.text_size, &p, sizeof p);
            run.node.text_size += sizeof p;
        }
        run.node.w = (float)pen + 2;
        run.node.said_size = size <= 64 ? (start == 0 ? size : 0) : at - start;
        cell_assert(run.node.text_size + run.node.said_size <= sizeof run.payload);
        memcpy(run.payload + run.node.text_size, s + start, run.node.said_size);
        run.node.text_size += run.node.said_size;
        cell_assert(cell_node_put(&run.node) > 0);
        x += (float)pen;
    }
    return id;
}
