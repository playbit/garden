/* tests/board: a message board in the heap and a photo per post in a space
 * of its own (docs/m2.md 6; acceptance 5 and 6). The heap holds a graph
 * of records with pointers both ways: the board, its owner, the messages.
 * Each message names its photo by id, since no pointer may leave the
 * heap. Every boot posts one message with a fresh 64 MiB photo, commits
 * board and photo in one transaction without SYNC, waits for the event
 * that says it is on the drive, walks the graph opening every photo, and
 * checks that a READ-only capability to the heap cannot commit. With
 * three messages it also edits one byte of the oldest photo and commits
 * that alone with SYNC: one block. */
#include "cell/cell.h"

#define PHOTO_BLOCKS 32  /* 64 MiB */
#define THUMB        64  /* the thumbnail's side */
#define ROW_H        72  /* a message's row in the view */
#define VIEW_FRAMES  180 /* three seconds of frames to look at it */
#define PHOTO_WORDS  (PHOTO_BLOCKS * SYS_BLOCK_SIZE / 2)
#define SAY(s)       cell_write(s, sizeof s - 1)

struct account {
    char            name[32];
    struct message* latest;
};
struct message {
    struct account* by;
    struct message* next;
    uint64_t        photo[2];
    char            text[64];
};
struct board {
    struct account* owner;
    struct message* newest;
    uint64_t        messages;
};

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

/* The oldest unread COMMITTED event whose generation covers tx, waiting
 * for it; events of other kinds before it are released. */
static void wait_durable(int64_t tx) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        int                     durable =
            e->kind == SYS_EVENT_COMMITTED && *(const uint64_t*)e->payload >= (uint64_t)tx;
        cell_event_done();
        if (durable) {
            return;
        }
    }
}

/* A text node of a, b and c joined, at (x, y) in parent, in color. */
static void text_line(
    uint32_t       id,
    uint32_t       parent,
    float          x,
    float          y,
    uint64_t       color,
    const uint8_t* font,
    const char*    a,
    const char*    b,
    const char*    c) {
    struct {
        struct scene_node n;
        char              text[SCENE_TEXT_MAX];
    } line;
    memset(&line.n, 0, sizeof line.n);
    line.n.id = id;
    line.n.parent = parent;
    line.n.kind = SCENE_NODE_TEXT;
    line.n.x = x;
    line.n.y = y;
    line.n.color = color;
    memcpy(line.n.resource, font, sizeof line.n.resource);
    uint32_t n = 0;
    for (const char* s = a; *s != 0 && n < SCENE_TEXT_MAX; s++) {
        line.text[n++] = *s;
    }
    for (const char* s = b; *s != 0 && n < SCENE_TEXT_MAX; s++) {
        line.text[n++] = *s;
    }
    for (const char* s = c; *s != 0 && n < SCENE_TEXT_MAX; s++) {
        line.text[n++] = *s;
    }
    line.n.text_size = n;
    cell_assert(cell_node_put(&line.n) > 0);
}

/* The message's thumbnail: the first block of its photo, a word per
 * pixel, red by the word's ramp, green by its slower one, blue the post's
 * own tint, into a Memory object sent as an image resource; the same
 * bytes give the same hash on every boot. */
static void thumbnail(const struct message* m, struct scene_resource* r) {
    static uint8_t  pixels[THUMB * THUMB * 4];
    int64_t         p = cell_space_open(cell_store_handle(), m->photo);
    const uint16_t* words = cell_space_map(p, 0, 1);
    cell_assert(p > 0 && words != NULL);
    uint8_t tint = (uint8_t)(80 + (words[0] * 53) % 128); /* words[0] is the post's number */
    for (uint32_t i = 0; i < THUMB * THUMB; i++) {
        uint16_t w = words[i];
        pixels[i * 4] = (uint8_t)((w >> 7) & 0xff);
        pixels[i * 4 + 1] = (uint8_t)(48 + (w >> 9));
        pixels[i * 4 + 2] = tint;
        pixels[i * 4 + 3] = 255;
    }
    cell_assert(cell_space_close(p) == 0);
    memset(r, 0, sizeof *r);
    r->kind = SCENE_RESOURCE_IMAGE;
    r->format = SCENE_FORMAT_RGBA8;
    r->w = THUMB;
    r->h = THUMB;
    r->size = sizeof pixels;
    cell_assert(cell_resource_put(r, pixels) == 0);
}

/* The view (docs/m4.md 6): a title, then every message newest first in
 * a clipping list, each a line of text and its photo's thumbnail; shown
 * for three seconds of frames. Without a compositor there is no view. */
static void view(const struct sys_boot_info* boot, struct board* b) {
    struct scene_msg_info info;
    if (cell_scene_open(boot, &info) != 0) {
        SAY("board: no compositor: no view\n");
        return;
    }
    const uint8_t*    font = cell_font();
    struct scene_node n;
    memset(&n, 0, sizeof n);
    n.id = 1; /* the background */
    n.kind = SCENE_NODE_BOX;
    n.w = (float)info.w;
    n.h = (float)info.h;
    n.color = 0x3C00233E21E720E7ULL;
    cell_assert(cell_node_put(&n) > 0);
    char     count[24] = "board: ";
    char*    d = count + 7;
    uint64_t v = b->messages;
    char     digits[20];
    uint32_t k = 0;
    do {
        digits[k++] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    while (k != 0) {
        *d++ = digits[--k];
    }
    *d = 0;
    text_line(2, 0, 16, 12, 0x3C003C003C003C00ULL, font, count, " messages, newest first", "");
    memset(&n, 0, sizeof n);
    n.id = 3; /* the list: a clipping group */
    n.kind = SCENE_NODE_GROUP;
    n.x = 16;
    n.y = 44;
    n.w = (float)(info.w - 32);
    n.h = (float)(info.h - 60);
    cell_assert(cell_node_put(&n) > 0);
    uint32_t              i = 0;
    struct scene_resource r;
    for (const struct message* m = b->newest; m != NULL && i < 64; m = m->next, i++) {
        thumbnail(m, &r);
        memset(&n, 0, sizeof n);
        n.id = 10 + i * 2;
        n.parent = 3;
        n.kind = SCENE_NODE_BOX;
        n.y = (float)(i * ROW_H);
        n.w = THUMB;
        n.h = THUMB;
        n.paint = SCENE_PAINT_IMAGE;
        n.source[2] = THUMB;
        n.source[3] = THUMB;
        memcpy(n.resource, r.hash, sizeof n.resource);
        cell_assert(cell_node_put(&n) > 0);
        text_line(
            11 + i * 2,
            3,
            THUMB + 16,
            (float)(i * ROW_H + 24),
            0x3C0039F739F739F7ULL,
            font,
            m->by->name,
            ": ",
            m->text);
    }
    for (uint32_t f = 0; f < VIEW_FRAMES; f++) {
        cell_assert(cell_present() == 0);
        union scene_reply reply;
        cell_assert(cell_scene_event(&reply) == SCENE_MSG_FRAME);
    }
    SAY("board: the view was up for ");
    put_u64(VIEW_FRAMES);
    SAY(" frames\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t       heap = (int64_t)boot->heap;
    struct board* b = cell_root();
    if (b == NULL) { /* the first run: the root record and one account */
        b = cell_palloc(sizeof *b);
        b->owner = cell_palloc(sizeof *b->owner);
        memcpy(b->owner->name, "rasmus", 7);
        cell_set_root(b);
    }
    /* A photo: a space of its own, mapped where the runtime likes. */
    uint64_t id[2];
    int64_t  photo = cell_space_create(cell_store_handle(), PHOTO_BLOCKS, 0, id);
    cell_assert(photo > 0);
    uint16_t* raw = cell_space_map(photo, 0, PHOTO_BLOCKS);
    cell_assert(raw != NULL);
    for (uint64_t i = 0; i < PHOTO_WORDS; i++) {
        raw[i] = (uint16_t)(i * 7 + b->messages); /* the sensor */
    }
    struct message* m = cell_palloc(sizeof *m); /* the post: pointers in both directions */
    m->by = b->owner;
    m->next = b->newest;
    b->newest = m;
    b->owner->latest = m;
    memcpy(m->photo, id, sizeof id);
    memcpy(m->text, "a 64 MiB test pattern", 22);
    b->messages++;

    /* Board and photo together, or neither. Without SYNC the doorbell
     * returns once the revisions are written; the bytes are fixed at that
     * point and the cell may go on writing. The event says when they are
     * on the drive. */
    int64_t both[2] = { heap, photo };
    int64_t tx = cell_commit(both, 2, 0);
    cell_assert(tx > 0);
    wait_durable(tx);
    cell_assert(cell_space_close(photo) == 0);

    /* Walking the graph is walking pointers. Each photo opens by the id
     * its message holds. */
    uint64_t        photos = 0;
    struct message* oldest = NULL;
    for (m = b->newest; m != NULL; m = m->next) {
        int64_t         p = cell_space_open(cell_store_handle(), m->photo);
        const uint16_t* bytes = cell_space_map(p, 0, 1); /* the first block is enough to check */
        cell_assert(p > 0 && bytes != NULL && bytes[0] == (uint16_t)(bytes[1] - 7));
        SAY("board: ");
        put_str(m->by->name);
        SAY(": ");
        put_str(m->text);
        SAY("\n");
        cell_assert(cell_space_close(p) == 0);
        photos++;
        oldest = m;
    }
    cell_assert(oldest == b->owner->latest || b->messages > 1);

    /* A READ-only capability to the heap, as another cell would get it:
     * it cannot commit. */
    int64_t ro = cell_cap_clone(heap, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    cell_assert(ro > 0);
    cell_assert(cell_commit(&ro, 1, 0) == SYS_E_RIGHTS);
    SAY("board: ");
    put_u64(b->messages);
    SAY(" messages, ");
    put_u64(photos);
    SAY(" photos open and check\n");

    /* With three messages: one byte of the oldest photo, in a word the
     * walk does not check, and that photo alone with SYNC: one block. */
    if (b->messages == 3) {
        int64_t   p = cell_space_open(cell_store_handle(), oldest->photo);
        uint16_t* edit = cell_space_map(p, 0, 1);
        cell_assert(p > 0 && edit != NULL);
        edit[100] ^= 1;
        tx = cell_commit(&p, 1, SYS_COMMIT_SYNC);
        cell_assert(tx > 0 && cell_space_close(p) == 0);
        SAY("board: one byte of the oldest photo edited and committed with SYNC\n");
    }
    view(boot, b);
}
