/* apps/compositor: the compositor (docs/m4.md 4), in C until the app
 * language takes it over. It holds the Display and every client's
 * Channel and nothing else. Each client's tree is a table indexed by
 * node id, its children in lists ordered by (order, id). On a PRESENT
 * the client's ring is read to its head and every record applied, the
 * bad ones refused with a message and the tree left as it was; a ring
 * whose header or records are not what a client makes drops the client.
 * A frame is every client's root composited into its tile of the
 * display, side by side in the order the clients appeared, painted back
 * to front with alpha, groups clipping their children; it is presented
 * when something changed and the previous frame is on screen, and when
 * it is on screen every client whose present it holds gets a frame
 * message. Step 4: groups and rects; images, text and motion are
 * refused until steps 5 to 7.
 *   ./run.sh compositor=0 frames=2 _build/apps/compositor.bin _build/tests/rects.bin */
#include "cell/cell.h"
#include "lib/sha256.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define BUFFERS  2
#define REPORTED 3 /* frames reported one by one, the rest in the summary */

struct node {
    struct scene_node n;            /* the record as the client put it */
    uint16_t          first_child;  /* the id of its first child in order, 0 for none */
    uint16_t          next_sibling; /* the id of the sibling after it, 0 for none */
    uint16_t          resource;     /* IMAGE: its index in resources, plus one */
    uint8_t           used;
    uint8_t           moving;         /* a motion runs: cur goes from from to the record's */
    int32_t           cur_x, cur_y;   /* the position the last frame showed */
    int32_t           cur_sx, cur_sy; /* the scroll likewise */
    int32_t           from_x, from_y; /* where the motion started */
    int32_t           from_sx, from_sy;
    uint64_t          start_frame;          /* the frame before the motion's first */
    uint32_t          frames;               /* the motion's length */
    uint8_t           text[SCENE_TEXT_MAX]; /* TEXT: the record's text, n.text_size bytes */
};

struct resource {
    uint8_t               used;
    struct scene_resource r;     /* as sent, the hash checked against the bytes */
    const uint8_t*        bytes; /* the object drawn from: a sender's that is still there */
    /* Each sender's own object, by client slot: its capability, 0 for a
     * client that did not send it, and where it is mapped. The bytes are
     * the same in each, by the hash; every sender's is kept, so that when
     * the one drawn from goes with its client another's takes its place,
     * and no object is held for a client that is gone. */
    int64_t        handle[SCENE_CLIENTS_MAX];
    const uint8_t* mapped[SCENE_CLIENTS_MAX];
};

struct client {
    uint8_t  used;      /* the slot is a client's, for the rest of the run */
    uint8_t  gone;      /* sv said GONE: the tile stays, empty */
    uint8_t  dropped;   /* its ring was corrupt: the tree is gone, messages ignored */
    uint8_t  presented; /* a PRESENT applied since the last composite */
    uint8_t  in_frame;  /* its present is in the frame in flight */
    uint8_t  moved;     /* a node of its moved in the frame composited */
    uint32_t cell;
    uint64_t held;        /* the bytes of the resources it sent (SCENE_RESOURCE_SIZE_MAX) */
    int64_t  send;        /* the Channel's end, SEND; 0 once the client is gone: dropped */
    int64_t  recv;        /* the same end, RECV, which its messages name */
    int64_t  ring_handle; /* the capability to its ring; 0 before the ring and once gone */
    const volatile struct scene_ring* ring; /* READ-only: the tail is ours (docs/mailbox.md 5) */
    const uint8_t*                    data;
    uint64_t                          capacity;
    uint64_t                          tail; /* bytes read, told to the client in each FRAME */
    uint16_t                          root_first_child;      /* the root's children, in order */
    struct node                       nodes[SCENE_NODE_MAX]; /* by id - 1 */
};

struct clip {
    int64_t x0, y0, x1, y1; /* [x0, x1) x [y0, y1) */
};

struct walk_entry {
    uint16_t    id;     /* the node to draw, 0 for nothing */
    int64_t     ox, oy; /* its parent's origin, scroll included */
    struct clip k;
    uint8_t     input; /* an ancestor asked for input (the hit test's) */
};

struct stat {
    uint64_t min, max, sum, n;
};

static struct resource resources[SCENE_RESOURCE_MAX];
static uint32_t        resource_count; /* one past the highest slot ever used */
static uint32_t        resources_held; /* resources taken in, over the run: the summary's */
/* The capabilities to senders' objects held at once, at most
 * SCENE_RESOURCE_MAX: the compositor's table has SYS_CAP_SLOTS - 1 slots,
 * sv ends a cell whose table has no room for a message's capabilities
 * (docs/mailbox.md 5), and besides these it holds its own six (the boot
 * endpoint, the heap's and the store's spaces, the Display, the Input and
 * the tree object), a Channel's end, as two handles, and a ring for each
 * client, and the capabilities of each message on its completion queue
 * that it has not looked at yet: two for a CLIENT, one for a client's
 * message. Past it a resource is
 * refused with SCENE_REASON_FULL. A resource has a sender, so there are
 * never more resources than these, and the table has a slot for each.
 * This keeps clients that mean well from ending the compositor; one that
 * sends eight capabilities a message is not kept out by it, and M4 trusts
 * its clients (docs/m4.md 9, decision 18). */
_Static_assert(
    SCENE_RESOURCE_MAX + 3 * SCENE_CLIENTS_MAX + 2 * SYS_CQ_ENTRIES + 6 < SYS_CAP_SLOTS,
    "the resources' capabilities leave room for the clients', the queue's and the compositor's "
    "own");
static uint32_t resource_caps;

static struct client clients[SCENE_CLIENTS_MAX];
static uint32_t      seen; /* client slots in use: the number of tiles */
static uint8_t       stay; /* the Display's flag: a gateway loads clients, so stay with none */
static struct scene_tree_header*
                   tree;    /* the tree object (docs/m6.md 6), from TREE; NULL for none */
static struct stat tree_us; /* its write, per frame */
static int64_t     display;
static int64_t     input; /* the Input: its records are counted until step 3 */
static uint64_t    input_records;

/* The pointer and who hears about it (docs/m5.md 4). */
struct hit {
    struct client* c; /* NULL for none */
    uint32_t       node;
    int64_t        ox, oy; /* the node's origin on the display */
};
static int32_t     pointer_x, pointer_y;
static uint32_t    buttons_held; /* a bit per SYS_BUTTON_* */
static uint32_t    modifiers;    /* SCENE_MOD_*, from the keys held */
static struct hit  target;       /* under the pointer */
static struct hit  grab;         /* held by a button: the target until it is up */
static struct hit  focus;        /* the last click: keys go here */
static uint64_t    input_sent;   /* pointer and key messages */
static uint64_t    input_lost;   /* of those, refused by a client's full queue */
static uint8_t     cursor_shown; /* from the first record on */
static struct stat hit_us;       /* the hit test, per move */
static uint64_t
    input_dirty_ns; /* the earliest input record behind the frame being made, 0 for none */
static uint64_t    frame_input_ns;  /* the same for the frame in flight */
static struct stat input_screen_us; /* that record's time to its frame's vblank: input to screen */
static void        forget_client(const struct client* c);
static struct sys_display_info mode;
static uint32_t*               buf[BUFFERS];
static uint32_t                composited; /* frames composited so far */
static uint8_t                 in_flight;  /* a present not yet on screen */
static uint8_t                 dirty;      /* something changed since the last composite */
static uint32_t                refusals;
static uint32_t                still_moving;       /* nodes whose motion goes on after this frame */
static uint64_t                frame_composite_ns; /* what the frame in flight took to draw */
static struct stat turn_us; /* from a vblank to the compositor running: the priority's number */
static uint32_t    turn_bins[5]; /* turns under 0.5, 1, 2, 4 ms, and from 4 ms */
static struct stat composite_us;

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
    SAY("compositor: FAILED: ");
    say(what);
    SAY("\n");
    cell_exit(1);
}

static void put_hex16(const uint8_t* h) {
    static const char digits[] = "0123456789abcdef";
    char              s[16];
    for (uint32_t i = 0; i < 8; i++) {
        s[2 * i] = digits[h[i] >> 4];
        s[2 * i + 1] = digits[h[i] & 0xf];
    }
    cell_write(s, sizeof s);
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

/* ---- Clients ---------------------------------------------------------- */

static struct client* client_of(int64_t endpoint) {
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
        if (clients[i].used && clients[i].recv == endpoint) {
            return &clients[i];
        }
    }
    return NULL;
}

static uint32_t live_clients(void) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
        n += clients[i].used && !clients[i].gone;
    }
    return n;
}

static void send_or_say(struct client* c, const void* m, uint64_t size, const char* what) {
    int64_t r = cell_msg_send(c->send, m, size, NULL, 0, 0);
    if (r != 0) {
        SAY("compositor: cell ");
        put_u64(c->cell);
        SAY(": ");
        say(what);
        if (r == SYS_E_CLOSED) {
            SAY(": its Channel is closed\n");
        } else {
            SAY(" did not fit its queue\n");
        }
    }
}

static void refuse(struct client* c, uint32_t what, uint64_t seq, uint32_t reason) {
    struct scene_msg_refused m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_REFUSED;
    m.what = what;
    m.seq = seq;
    m.reason = reason;
    refusals++;
    send_or_say(c, &m, sizeof m, "a refusal");
}

/* ---- Resources ---------------------------------------------------------- */

static int hash_equal(const uint8_t* a, const uint8_t* b) {
    for (uint32_t i = 0; i < SHA256_SIZE; i++) {
        if (a[i] != b[i]) {
            return 0;
        }
    }
    return 1;
}

static struct resource* resource_of(const uint8_t* hash) {
    for (uint32_t i = 0; i < resource_count; i++) {
        if (resources[i].used && hash_equal(resources[i].r.hash, hash)) {
            return &resources[i];
        }
    }
    return NULL;
}

/* Whether the client sent the resource, and is still there. */
static int sent_by(const struct resource* r, const struct client* c) {
    return r->handle[c - clients] != 0;
}

/* The capabilities of a message from index first on, which nothing kept,
 * are dropped: a capability held keeps its object, and with it its
 * maker's share of sv's pool (cell/sys.h, SYS_MEMORY_SHARE), for as long
 * as the compositor runs. */
static void drop_caps(const struct sys_event* e, uint32_t first) {
    for (uint32_t i = first; i < e->ncaps; i++) {
        if (cell_cap_drop((int64_t)e->caps[i]) != 0) {
            fail("a capability of a message cannot be dropped");
        }
    }
}

/* Whether a resource's header describes bytes of its size: 0, or the
 * SCENE_REASON_* it is refused for. */
static uint32_t resource_check(const struct scene_resource* r) {
    if (r->size == 0 || r->size > SCENE_RESOURCE_SIZE_MAX || r->w == 0 || r->h == 0
        || r->w > SCENE_IMAGE_SIDE_MAX || r->h > SCENE_IMAGE_SIDE_MAX
        || r->size != (uint64_t)r->w * r->h * 4 || r->reserved != 0)
    {
        return SCENE_REASON_KIND;
    }
    switch (r->kind) {
        case SCENE_RESOURCE_IMAGE:
            if (r->cell_w != 0 || r->cell_h != 0 || r->first != 0 || r->count != 0) {
                return SCENE_REASON_KIND;
            }
            return 0;
        case SCENE_RESOURCE_FONT:
            if (r->cell_w == 0 || r->cell_h == 0 || r->count == 0 || r->cell_w * r->count != r->w
                || r->cell_h != r->h)
            {
                return SCENE_REASON_KIND;
            }
            return 0;
        default: return SCENE_REASON_KIND;
    }
}

/* A RESOURCE message: the object mapped, its bytes hashed and the hash
 * checked against the name before any node may use it, then one
 * resource however many clients send it, for as long as one of them is
 * there (client_gone). 1 when the message's capability is kept, each
 * client's first of that hash; 0 when the caller drops it: a refusal, or
 * the same client sending it again. */
static uint32_t resource_message(struct client* c, const struct sys_event* e) {
    struct scene_msg_client m;
    if (e->ncaps == 0) { /* the message's size and slot are client_message's */
        refuse(c, SCENE_REFUSED_RESOURCE, 0, SCENE_REASON_KIND);
        return 0;
    }
    memcpy(&m, e->payload, sizeof m);
    uint32_t reason = resource_check(&m.resource);
    if (reason != 0) {
        refuse(c, SCENE_REFUSED_RESOURCE, 0, reason);
        return 0;
    }
    struct sys_mem_info info;
    const uint8_t*      bytes = cell_mem_map((int64_t)e->caps[0], &info);
    if (bytes == NULL || info.size < m.resource.size) {
        refuse(
            c, SCENE_REFUSED_RESOURCE, 0, SCENE_REASON_KIND); /* an object smaller than the size */
        return 0;
    }
    uint64_t t0 = cell_ticks();
    uint8_t  hash[SHA256_SIZE];
    sha256(bytes, m.resource.size, hash);
    uint64_t us = (cell_ticks() - t0) * 1000000 / cell_ticks_per_second();
    SAY("compositor: cell ");
    put_u64(c->cell);
    SAY(" resource ");
    put_hex16(m.resource.hash);
    if (!hash_equal(hash, m.resource.hash)) {
        SAY(": the bytes do not hash to the name, refused\n");
        refuse(c, SCENE_REFUSED_RESOURCE, 0, SCENE_REASON_HASH);
        return 0;
    }
    struct resource* held = resource_of(hash);
    if (held != NULL && sent_by(held, c)) {
        SAY(": already held\n");
        return 0;
    }
    if (resource_caps == SCENE_RESOURCE_MAX || c->held + m.resource.size > SCENE_RESOURCE_SIZE_MAX)
    {
        SAY(": no room, refused\n");
        refuse(c, SCENE_REFUSED_RESOURCE, 0, SCENE_REASON_FULL);
        return 0;
    }
    if (held != NULL) {
        SAY(": already held\n");
        held->handle[c - clients] = (int64_t)e->caps[0];
        held->mapped[c - clients] = bytes;
        resource_caps++;
        c->held += m.resource.size;
        return 1;
    }
    uint32_t at = 0; /* a slot a gone client's resource left, else the next */
    while (at < resource_count && resources[at].used) {
        at++;
    }
    if (at == SCENE_RESOURCE_MAX) {
        fail("more resources than capabilities to them"); /* each has a sender's, counted above */
    }
    if (at == resource_count) {
        resource_count++;
    }
    struct resource* r = &resources[at];
    r->used = 1;
    r->r = m.resource;
    r->bytes = bytes;
    r->handle[c - clients] = (int64_t)e->caps[0];
    r->mapped[c - clients] = bytes;
    resource_caps++;
    resources_held++;
    c->held += m.resource.size;
    if (m.resource.kind == SCENE_RESOURCE_IMAGE) {
        SAY(": an image ");
    } else {
        SAY(": a font ");
    }
    put_u64(m.resource.w);
    SAY("x");
    put_u64(m.resource.h);
    SAY(", hashed in ");
    put_u64(us);
    SAY(" us\n");
    return 1;
}

/* ---- The tree ----------------------------------------------------------- */

static struct node* node_of(struct client* c, uint32_t id) {
    if (id == 0 || id > SCENE_NODE_MAX || !c->nodes[id - 1].used) {
        return NULL;
    }
    return &c->nodes[id - 1];
}

/* The list parent's children hang from; parent 0 is the root. */
static uint16_t* child_list(struct client* c, uint32_t parent) {
    return parent == 0 ? &c->root_first_child : &c->nodes[parent - 1].first_child;
}

static void unlink_node(struct client* c, uint32_t id) {
    uint16_t* p = child_list(c, c->nodes[id - 1].n.parent);
    while (*p != 0 && *p != id) { /* Bound: the siblings */
        p = &c->nodes[*p - 1].next_sibling;
    }
    if (*p == id) {
        *p = c->nodes[id - 1].next_sibling;
    }
    c->nodes[id - 1].next_sibling = 0;
}

/* Into its parent's list by order, then id. */
static void link_node(struct client* c, uint32_t id) {
    struct node* n = &c->nodes[id - 1];
    uint16_t*    p = child_list(c, n->n.parent);
    while (*p != 0) { /* Bound: the siblings */
        const struct node* s = &c->nodes[*p - 1];
        if (s->n.order > n->n.order || (s->n.order == n->n.order && *p > id)) {
            break;
        }
        p = &c->nodes[*p - 1].next_sibling;
    }
    n->next_sibling = *p;
    *p = (uint16_t)id;
}

/* How many nodes from id up to a child of the root, both included: 0 for
 * the root itself. Every chain in the tree is within SCENE_DEPTH_MAX. */
static uint32_t depth_of(struct client* c, uint32_t id) {
    uint32_t d = 0;
    while (id != 0 && d <= SCENE_DEPTH_MAX) { /* Bound: the depth */
        d++;
        id = c->nodes[id - 1].n.parent;
    }
    return d;
}

/* The longest chain from id down, id included. */
static uint32_t height_of(struct client* c, uint32_t id) {
    static uint16_t stack[SCENE_NODE_MAX];
    static uint16_t depth[SCENE_NODE_MAX];
    uint32_t        sp = 0;
    uint32_t        h = 0;
    stack[sp] = (uint16_t)id;
    depth[sp] = 1;
    sp++;
    while (sp != 0) { /* Bound: every node of the subtree once */
        sp--;
        uint32_t n = stack[sp];
        uint32_t d = depth[sp];
        if (d > h) {
            h = d;
        }
        for (uint32_t ch = c->nodes[n - 1].first_child; ch != 0; ch = c->nodes[ch - 1].next_sibling)
        {
            cell_assert(sp < SCENE_NODE_MAX);
            stack[sp] = (uint16_t)ch;
            depth[sp] = (uint16_t)(d + 1);
            sp++;
        }
    }
    return h;
}

/* The subtree under id, id included, freed; id is already unlinked. */
static void free_subtree(struct client* c, uint32_t id) {
    static uint16_t stack[SCENE_NODE_MAX];
    uint32_t        sp = 0;
    stack[sp++] = (uint16_t)id;
    while (sp != 0) { /* Bound: every node of the subtree once */
        struct node* n = &c->nodes[stack[--sp] - 1];
        for (uint32_t ch = n->first_child; ch != 0; ch = c->nodes[ch - 1].next_sibling) {
            cell_assert(sp < SCENE_NODE_MAX);
            stack[sp++] = (uint16_t)ch;
        }
        n->used = 0;
        n->first_child = 0;
        n->next_sibling = 0;
    }
}

/* A put, with the record's text after it: 0, or the SCENE_REASON_* it is
 * refused for, the tree untouched. */
static uint32_t node_put(struct client* c, const struct scene_node* r, const uint8_t* text) {
    if (r->id == 0 || r->id > SCENE_NODE_MAX) {
        return SCENE_REASON_ID;
    }
    if (r->kind != SCENE_NODE_GROUP && r->kind != SCENE_NODE_RECT && r->kind != SCENE_NODE_IMAGE
        && r->kind != SCENE_NODE_TEXT)
    {
        return SCENE_REASON_KIND;
    }
    uint32_t resource = 0;
    if (r->kind == SCENE_NODE_IMAGE) {
        const struct resource* res = resource_of(r->resource);
        if (res == NULL || !sent_by(res, c) || res->r.kind != SCENE_RESOURCE_IMAGE) {
            /* a hash this client did not send, or a font where an image is
             * wanted: a resource is held while a sender of it is there, so
             * a node names only what its own client sent */
            return SCENE_REASON_RESOURCE;
        }
        if (r->src_w == 0 || r->src_h == 0 || r->src_w > res->r.w || r->src_h > res->r.h
            || r->src_x > res->r.w - r->src_w || r->src_y > res->r.h - r->src_h)
        {
            return SCENE_REASON_SOURCE;
        }
        resource = (uint32_t)(res - resources) + 1;
    }
    if (r->kind == SCENE_NODE_TEXT) {
        const struct resource* res = resource_of(r->resource);
        if (res == NULL || !sent_by(res, c) || res->r.kind != SCENE_RESOURCE_FONT) {
            return SCENE_REASON_RESOURCE; /* as above, or an image where a font is wanted */
        }
        resource = (uint32_t)(res - resources) + 1;
    }
    if ((r->flags & ~(uint32_t)(SCENE_NODE_ANIMATE | SCENE_NODE_INPUT | SCENE_NODE_SCROLL)) != 0
        || r->easing > SCENE_EASE_OUT)
    {
        return SCENE_REASON_KIND;
    }
    if (r->text_size > SCENE_TEXT_MAX || (r->kind != SCENE_NODE_TEXT && r->text_size != 0)) {
        return SCENE_REASON_TEXT;
    }
    if ((r->flags & SCENE_NODE_SCROLL) != 0
        && (r->kind != SCENE_NODE_GROUP || r->w == 0 || r->h == 0))
    {
        return SCENE_REASON_KIND; /* only a group with a clip scrolls */
    }
    if (r->parent == r->id || (r->parent != 0 && node_of(c, r->parent) == NULL)) {
        return SCENE_REASON_PARENT;
    }
    uint32_t steps = 0;
    for (uint32_t a = r->parent; a != 0; a = c->nodes[a - 1].n.parent) { /* Bound: the depth */
        if (a == r->id || ++steps > SCENE_DEPTH_MAX) {
            return SCENE_REASON_PARENT; /* a cycle: the new parent is below the node */
        }
    }
    struct node* n = &c->nodes[r->id - 1];
    uint32_t     below = n->used ? height_of(c, r->id) : 1;
    if (depth_of(c, r->parent) + below > SCENE_DEPTH_MAX) {
        return SCENE_REASON_PARENT;
    }
    if (n->used) {
        unlink_node(c, r->id);
    }
    uint64_t frames = ((uint64_t)r->duration_ms * 1000000 + mode.period_ns - 1) / mode.period_ns;
    if (n->used && (r->flags & SCENE_NODE_ANIMATE) != 0 && frames != 0) {
        /* From what the last frame showed to the record's, from the next frame on. */
        n->from_x = n->cur_x;
        n->from_y = n->cur_y;
        n->from_sx = n->cur_sx;
        n->from_sy = n->cur_sy;
        n->start_frame = composited;
        n->frames = (uint32_t)frames;
        n->moving = 1;
    } else { /* a new node, or no motion: the record's values at once */
        n->cur_x = r->x;
        n->cur_y = r->y;
        n->cur_sx = r->scroll_x;
        n->cur_sy = r->scroll_y;
        n->moving = 0;
    }
    n->n = *r;
    n->resource = (uint16_t)resource;
    memcpy(n->text, text, r->text_size);
    n->used = 1;
    link_node(c, r->id);
    return 0;
}

static uint32_t node_delete(struct client* c, uint32_t id) {
    if (node_of(c, id) == NULL) {
        return SCENE_REASON_ID;
    }
    unlink_node(c, id);
    free_subtree(c, id);
    return 0;
}

/* ---- The ring ----------------------------------------------------------- */

/* A ring that is not what a client makes: the client is dropped with its
 * tree, told so, and heard no more; the other clients notice nothing. */
static void drop_client(struct client* c) {
    SAY("compositor: cell ");
    put_u64(c->cell);
    SAY(" dropped: its ring is corrupt\n");
    refuse(c, SCENE_REFUSED_RING, 0, 0);
    c->dropped = 1;
    c->root_first_child = 0;
    forget_client(c);
    memset(c->nodes, 0, sizeof c->nodes);
    dirty = 1;
}

/* One record, copied out of the ring, applied or refused. */
static void apply_record(struct client* c, const struct scene_record* r, const uint8_t* body) {
    uint64_t body_size = r->size - sizeof *r;
    switch (r->type) {
        case SCENE_RECORD_NODE_PUT: {
            struct scene_node n;
            if (body_size < sizeof n) {
                refuse(c, SCENE_REFUSED_RECORD, r->seq, SCENE_REASON_TEXT);
                return;
            }
            memcpy(&n, body, sizeof n);
            if (sizeof n + n.text_size > body_size) {
                refuse(c, SCENE_REFUSED_RECORD, r->seq, SCENE_REASON_TEXT);
                return;
            }
            uint32_t reason = node_put(c, &n, body + sizeof n);
            if (reason != 0) {
                refuse(c, SCENE_REFUSED_RECORD, r->seq, reason);
            }
            return;
        }
        case SCENE_RECORD_NODE_DELETE: {
            uint32_t id;
            if (body_size < sizeof id) {
                refuse(c, SCENE_REFUSED_RECORD, r->seq, SCENE_REASON_TEXT);
                return;
            }
            memcpy(&id, body, sizeof id);
            if (node_delete(c, id) != 0) {
                refuse(c, SCENE_REFUSED_RECORD, r->seq, SCENE_REASON_ID);
            }
            return;
        }
        case SCENE_RECORD_PAD: return;
        default:               refuse(c, SCENE_REFUSED_RECORD, r->seq, SCENE_REASON_KIND); return;
    }
}

/* The client's ring read to its head: each record copied out before it
 * is looked at, as sv copies a slot. */
static void drain(struct client* c) {
    if (c->ring->magic != SCENE_RING_MAGIC || c->ring->size != SCENE_RING_SIZE) {
        drop_client(c);
        return;
    }
    uint64_t head = c->ring->head;
    __asm__ volatile("dmb ishld" ::: "memory"); /* the records are in memory before head says so */
    uint64_t tail = c->tail;
    if (head - tail > c->capacity || (head - tail) % 16 != 0) {
        drop_client(c);
        return;
    }
    while (tail != head) { /* Bound: head - tail bytes, each record at least 16 */
        uint64_t            at = tail % c->capacity;
        struct scene_record r;
        memcpy(&r, c->data + at, sizeof r);
        if (r.size < sizeof r || r.size % 16 != 0 || r.size > head - tail
            || at + r.size > c->capacity)
        {
            drop_client(c); /* a record that overruns the ring, or its end */
            return;
        }
        static uint8_t body[sizeof(struct scene_node) + SCENE_TEXT_MAX];
        uint64_t       n = r.size - sizeof r < sizeof body ? r.size - sizeof r : sizeof body;
        memcpy(body, c->data + at + sizeof r, n);
        apply_record(c, &r, body);
        tail += r.size;
    }
    c->tail = tail; /* the room goes back to the client with its next FRAME */
}

/* ---- The renderer ------------------------------------------------------- */

static int64_t max64(int64_t a, int64_t b) {
    return a > b ? a : b;
}

static int64_t min64(int64_t a, int64_t b) {
    return a < b ? a : b;
}

/* A rect of premultiplied color over what is there, within the clip. */
static void fill(
    uint32_t*          px,
    const struct clip* k,
    int64_t            x,
    int64_t            y,
    uint32_t           w,
    uint32_t           h,
    uint32_t           color) {
    int64_t  x0 = max64(x, k->x0);
    int64_t  y0 = max64(y, k->y0);
    int64_t  x1 = min64(x + w, k->x1);
    int64_t  y1 = min64(y + h, k->y1);
    uint32_t a = color >> 24;
    if (x0 >= x1 || y0 >= y1 || a == 0) {
        return;
    }
    uint32_t stride = mode.pitch / 4;
    for (int64_t yy = y0; yy < y1; yy++) {
        uint32_t* row = px + (uint64_t)yy * stride;
        if (a == 255) {
            for (int64_t xx = x0; xx < x1; xx++) {
                row[xx] = color;
            }
            continue;
        }
        uint32_t ia = 255 - a;
        for (int64_t xx = x0; xx < x1; xx++) {
            uint32_t d = row[xx];
            uint32_t r = ((color >> 16) & 0xff) + (((d >> 16) & 0xff) * ia + 127) / 255;
            uint32_t g = ((color >> 8) & 0xff) + (((d >> 8) & 0xff) * ia + 127) / 255;
            uint32_t b = (color & 0xff) + ((d & 0xff) * ia + 127) / 255;
            row[xx] = 0xFF000000u | ((uint32_t)min64(r, 255) << 16) | ((uint32_t)min64(g, 255) << 8)
                    | (uint32_t)min64(b, 255);
        }
    }
}

/* The node's source rectangle of the image, scaled to the node's size by
 * nearest neighbour, over what is there, within the clip. The image is
 * RGBA8 premultiplied, rows top down; the frame is XRGB8888. */
static void blit(
    uint32_t*                px,
    const struct clip*       k,
    int64_t                  x,
    int64_t                  y,
    const struct scene_node* n,
    const struct resource*   res) {
    if (n->w == 0 || n->h == 0) {
        return;
    }
    int64_t x0 = max64(x, k->x0);
    int64_t y0 = max64(y, k->y0);
    int64_t x1 = min64(x + n->w, k->x1);
    int64_t y1 = min64(y + n->h, k->y1);
    if (x0 >= x1 || y0 >= y1) {
        return;
    }
    uint32_t stride = mode.pitch / 4;
    uint64_t step_x = ((uint64_t)n->src_w << 16) / n->w; /* source pixels per frame pixel, 16.16 */
    uint64_t step_y = ((uint64_t)n->src_h << 16) / n->h;
    for (int64_t yy = y0; yy < y1; yy++) {
        uint64_t       sy = n->src_y + (((uint64_t)(yy - y) * step_y) >> 16);
        const uint8_t* src = res->bytes + (sy * res->r.w) * 4;
        uint32_t*      row = px + (uint64_t)yy * stride;
        for (int64_t xx = x0; xx < x1; xx++) {
            uint64_t       sx = n->src_x + (((uint64_t)(xx - x) * step_x) >> 16);
            const uint8_t* p = src + sx * 4;
            uint32_t       a = p[3];
            if (a == 0) {
                continue;
            }
            if (a == 255) {
                row[xx] = 0xFF000000u | ((uint32_t)p[0] << 16) | ((uint32_t)p[1] << 8) | p[2];
                continue;
            }
            uint32_t ia = 255 - a;
            uint32_t d = row[xx];
            uint32_t r = p[0] + (((d >> 16) & 0xff) * ia + 127) / 255;
            uint32_t g = p[1] + (((d >> 8) & 0xff) * ia + 127) / 255;
            uint32_t b = p[2] + ((d & 0xff) * ia + 127) / 255;
            row[xx] = 0xFF000000u | ((uint32_t)min64(r, 255) << 16) | ((uint32_t)min64(g, 255) << 8)
                    | (uint32_t)min64(b, 255);
        }
    }
}

/* The code point at text[i], UTF-8, and how many bytes it took; a byte
 * that starts no sequence, or a sequence cut short, is one byte of the
 * glyph the font lacks. */
static uint32_t code_point(const uint8_t* text, uint32_t size, uint32_t i, uint32_t* len) {
    uint8_t  b = text[i];
    uint32_t n =
        b < 0x80             ? 1
        : (b & 0xE0) == 0xC0 ? 2
        : (b & 0xF0) == 0xE0 ? 3
        : (b & 0xF8) == 0xF0
            ? 4
            : 0;
    if (n == 0 || i + n > size) {
        *len = 1;
        return 0xFFFFFFFFu;
    }
    uint32_t cp = n == 1 ? b : n == 2 ? b & 0x1F : n == 3 ? b & 0x0F : b & 0x07;
    for (uint32_t k = 1; k < n; k++) {
        if ((text[i + k] & 0xC0) != 0x80) {
            *len = 1;
            return 0xFFFFFFFFu;
        }
        cp = (cp << 6) | (text[i + k] & 0x3F);
    }
    *len = n;
    return cp;
}

/* The node's text, one glyph per code point from the font's atlas, cell
 * after cell from (x, y), each tinted by the node's color: the glyph's
 * alpha is the color's coverage. A code point the font lacks is its last
 * glyph. */
static void draw_text(
    uint32_t*              px,
    const struct clip*     k,
    int64_t                x,
    int64_t                y,
    const struct node*     nd,
    const struct resource* font) {
    const struct scene_resource* f = &font->r;
    uint32_t                     stride = mode.pitch / 4;
    uint32_t                     color = nd->n.color;
    uint32_t                     ca = color >> 24;
    int64_t                      gx = x;
    for (uint32_t i = 0; i < nd->n.text_size;) { /* Bound: the text */
        uint32_t len;
        uint32_t cp = code_point(nd->text, nd->n.text_size, i, &len);
        i += len;
        uint32_t g = cp >= f->first && cp - f->first < f->count ? cp - f->first : f->count - 1;
        int64_t  x0 = max64(gx, k->x0);
        int64_t  y0 = max64(y, k->y0);
        int64_t  x1 = min64(gx + f->cell_w, k->x1);
        int64_t  y1 = min64(y + f->cell_h, k->y1);
        for (int64_t yy = y0; yy < y1; yy++) {
            const uint8_t* src = font->bytes + (((uint64_t)(yy - y) * f->w) + g * f->cell_w) * 4;
            uint32_t*      row = px + (uint64_t)yy * stride;
            for (int64_t xx = x0; xx < x1; xx++) {
                uint32_t ga = src[(xx - gx) * 4 + 3];
                if (ga == 0) {
                    continue;
                }
                uint32_t a = ca * ga / 255;
                uint32_t ia = 255 - a;
                uint32_t d = row[xx];
                uint32_t r =
                    ((color >> 16) & 0xff) * ga / 255 + (((d >> 16) & 0xff) * ia + 127) / 255;
                uint32_t gg =
                    ((color >> 8) & 0xff) * ga / 255 + (((d >> 8) & 0xff) * ia + 127) / 255;
                uint32_t b = (color & 0xff) * ga / 255 + ((d & 0xff) * ia + 127) / 255;
                row[xx] = 0xFF000000u | ((uint32_t)min64(r, 255) << 16)
                        | ((uint32_t)min64(gg, 255) << 8) | (uint32_t)min64(b, 255);
            }
        }
        gx += f->cell_w;
    }
}

/* The cursor: an arrow of 11 x 19, '#' black, '.' white, drawn last over
 * every tile at the pointer, so that a scripted frame has it too. */
static const char* const cursor[19] = {
    "#          ", "##         ", "#.#        ", "#..#       ", "#...#      ",
    "#....#     ", "#.....#    ", "#......#   ", "#.......#  ", "#........# ",
    "#.....#####", "#..#..#    ", "#.# #..#   ", "##  #..#   ", "#    #..#  ",
    "     #..#  ", "      ##   ", "           ", "           ",
};

static void draw_cursor(uint32_t* px) {
    uint32_t stride = mode.pitch / 4;
    for (uint32_t r = 0; r < 19; r++) {
        int64_t y = pointer_y + r;
        if (y < 0 || y >= mode.h) {
            continue;
        }
        for (uint32_t cc = 0; cc < 11; cc++) {
            int64_t x = pointer_x + cc;
            char    ch = cursor[r][cc];
            if (ch == ' ' || x < 0 || x >= mode.w) {
                continue;
            }
            px[(uint64_t)y * stride + x] = ch == '#' ? 0xFF000000u : 0xFFFFFFFFu;
        }
    }
}

/* The topmost node under (x, y) that takes input, and its origin: the
 * last such hit in drawing order, through the clips; none when there is
 * none. A node takes input when it or an ancestor has the flag; a group
 * is hit by its box when it has one, text by its glyphs' cells. */
static void hit_test(int64_t x, int64_t y, struct hit* h) {
    memset(h, 0, sizeof *h);
    uint32_t tiles = seen == 0 ? 1 : seen;
    uint32_t tile_w = mode.w / tiles;
    if (x < 0 || y < 0 || x >= (int64_t)tile_w * tiles || y >= mode.h) {
        return;
    }
    struct client* c = &clients[x / tile_w];
    if (!c->used || c->gone || c->dropped) {
        return;
    }
    struct clip tile = {
        (int64_t)(x / tile_w) * tile_w, 0, (int64_t)(x / tile_w + 1) * tile_w, mode.h
    };
    static struct walk_entry stack[2 * (SCENE_DEPTH_MAX + 2)];
    uint32_t                 sp = 0;
    stack[sp++] = (struct walk_entry){ c->root_first_child, tile.x0, tile.y0, tile, 0 };
    while (sp != 0) { /* Bound: every node of the tree once */
        struct walk_entry e = stack[--sp];
        if (e.id == 0) {
            continue;
        }
        const struct node* nd = &c->nodes[e.id - 1];
        int64_t            nx = e.ox + nd->cur_x;
        int64_t            ny = e.oy + nd->cur_y;
        uint8_t            input = e.input || (nd->n.flags & SCENE_NODE_INPUT) != 0;
        int64_t            w = nd->n.w;
        int64_t            hh = nd->n.h;
        if (nd->n.kind == SCENE_NODE_TEXT) {
            const struct scene_resource* f = &resources[nd->resource - 1].r;
            w = (int64_t)nd->n.text_size * f->cell_w;
            hh = f->cell_h;
        }
        if (input && x >= nx && y >= ny && x < nx + w && y < ny + hh && x >= e.k.x0 && x < e.k.x1
            && y >= e.k.y0 && y < e.k.y1)
        {
            h->c = c;
            h->node = e.id;
            h->ox = nx;
            h->oy = ny;
        }
        cell_assert(sp + 2 <= sizeof stack / sizeof stack[0]);
        stack[sp++] = (struct walk_entry){ nd->next_sibling, e.ox, e.oy, e.k, e.input };
        if (nd->n.kind == SCENE_NODE_GROUP) {
            struct clip k = e.k;
            if (nd->n.w != 0 && nd->n.h != 0) {
                k.x0 = max64(k.x0, nx);
                k.y0 = max64(k.y0, ny);
                k.x1 = min64(k.x1, nx + nd->n.w);
                k.y1 = min64(k.y1, ny + nd->n.h);
            }
            stack[sp++] =
                (struct walk_entry){ nd->first_child, nx + nd->cur_sx, ny + nd->cur_sy, k, input };
        }
    }
}

/* One client's tree into its tile: depth first with an explicit stack,
 * a node before its children, the children in order, then the next
 * sibling; a group moves and scrolls its children and clips them when
 * it has a size. */
static void walk(struct client* c, uint32_t* px, const struct clip* tile) {
    static struct walk_entry stack[2 * (SCENE_DEPTH_MAX + 2)];
    uint32_t                 sp = 0;
    stack[sp++] = (struct walk_entry){ c->root_first_child, tile->x0, tile->y0, *tile, 0 };
    while (sp != 0) { /* Bound: every node of the tree once */
        struct walk_entry e = stack[--sp];
        if (e.id == 0) {
            continue;
        }
        const struct node* nd = &c->nodes[e.id - 1];
        int64_t            x = e.ox + nd->cur_x;
        int64_t            y = e.oy + nd->cur_y;
        if (nd->n.kind == SCENE_NODE_RECT) {
            fill(px, &e.k, x, y, nd->n.w, nd->n.h, nd->n.color);
        } else if (nd->n.kind == SCENE_NODE_IMAGE) {
            blit(px, &e.k, x, y, &nd->n, &resources[nd->resource - 1]);
        } else if (nd->n.kind == SCENE_NODE_TEXT) {
            draw_text(px, &e.k, x, y, nd, &resources[nd->resource - 1]);
        }
        cell_assert(sp + 2 <= sizeof stack / sizeof stack[0]);
        stack[sp++] = (struct walk_entry){ nd->next_sibling, e.ox, e.oy, e.k, 0 };
        if (nd->n.kind == SCENE_NODE_GROUP) {
            struct clip k = e.k;
            if (nd->n.w != 0 && nd->n.h != 0) {
                k.x0 = max64(k.x0, x);
                k.y0 = max64(k.y0, y);
                k.x1 = min64(k.x1, x + nd->n.w);
                k.y1 = min64(k.y1, y + nd->n.h);
            }
            stack[sp++] =
                (struct walk_entry){ nd->first_child, x + nd->cur_sx, y + nd->cur_sy, k, 0 };
        }
    }
}

/* ---- The tree for the inspector (docs/m6.md 6) ------------------------- */

struct tree_entry {
    uint16_t    id;
    int64_t     ox, oy;
    struct clip k;
    uint32_t    depth;
};

/* The scene into the tree object (cell/scene.h, the tree): the frame
 * zeroed while the records are written, every node of every live client
 * in the renderer's order with its origin and its visible part on the
 * display, the frame as the trailer, then the frame in the header; a
 * barrier between, since the reader is another cell. */
static void tree_write(uint64_t frame) {
    if (tree == NULL) {
        return;
    }
    uint64_t                t0 = cell_ticks();
    struct scene_tree_node* rec = (struct scene_tree_node*)((uint8_t*)tree + sizeof *tree);
    tree->frame = 0;
    __asm__ volatile("dmb ish" ::: "memory");
    uint32_t count = 0;
    uint32_t truncated = 0;
    uint32_t tiles = seen == 0 ? 1 : seen;
    uint32_t tile_w = mode.w / tiles;
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
        struct client* c = &clients[i];
        if (!c->used || c->gone || c->dropped) {
            continue;
        }
        struct clip tile = { (int64_t)i * tile_w, 0, (int64_t)(i + 1) * tile_w, mode.h };
        static struct tree_entry stack[2 * (SCENE_DEPTH_MAX + 2)];
        uint32_t                 sp = 0;
        stack[sp++] = (struct tree_entry){ c->root_first_child, tile.x0, tile.y0, tile, 0 };
        while (sp != 0) { /* Bound: every node of the tree once */
            struct tree_entry e = stack[--sp];
            if (e.id == 0) {
                continue;
            }
            const struct node* nd = &c->nodes[e.id - 1];
            int64_t            x = e.ox + nd->cur_x;
            int64_t            y = e.oy + nd->cur_y;
            int64_t            w = nd->n.w;
            int64_t            h = nd->n.h;
            if (nd->n.kind == SCENE_NODE_TEXT && nd->resource != 0) {
                const struct scene_resource* f = &resources[nd->resource - 1].r;
                w = (int64_t)nd->n.text_size * f->cell_w;
                h = f->cell_h;
            }
            if (count < SCENE_TREE_NODES_MAX) {
                struct scene_tree_node* r = &rec[count];
                memset(r, 0, sizeof *r);
                r->cell = c->cell;
                r->tile = i;
                r->x = (int32_t)x;
                r->y = (int32_t)y;
                int64_t vx0 = max64(x, e.k.x0);
                int64_t vy0 = max64(y, e.k.y0);
                int64_t vx1 = min64(x + w, e.k.x1);
                int64_t vy1 = min64(y + h, e.k.y1);
                if (vx1 > vx0 && vy1 > vy0) {
                    r->vis_x = (int32_t)vx0;
                    r->vis_y = (int32_t)vy0;
                    r->vis_w = (uint32_t)(vx1 - vx0);
                    r->vis_h = (uint32_t)(vy1 - vy0);
                }
                r->depth = e.depth;
                r->scroll_x = nd->cur_sx;
                r->scroll_y = nd->cur_sy;
                r->node = nd->n;
                memcpy(r->text, nd->text, nd->n.text_size);
                count++;
            } else {
                truncated = 1;
            }
            cell_assert(sp + 2 <= sizeof stack / sizeof stack[0]);
            stack[sp++] = (struct tree_entry){ nd->next_sibling, e.ox, e.oy, e.k, e.depth };
            if (nd->n.kind == SCENE_NODE_GROUP) {
                struct clip k = e.k;
                if (nd->n.w != 0 && nd->n.h != 0) {
                    k.x0 = max64(k.x0, x);
                    k.y0 = max64(k.y0, y);
                    k.x1 = min64(k.x1, x + nd->n.w);
                    k.y1 = min64(k.y1, y + nd->n.h);
                }
                stack[sp++] = (struct tree_entry){
                    nd->first_child, x + nd->cur_sx, y + nd->cur_sy, k, e.depth + 1
                };
            }
        }
    }
    uint64_t* trailer = (uint64_t*)&rec[count];
    *trailer = frame;
    tree->count = count;
    tree->truncated = truncated;
    tree->w = mode.w;
    tree->h = mode.h;
    tree->tiles = tiles;
    tree->clients = live_clients();
    tree->pointer_x = pointer_x;
    tree->pointer_y = pointer_y;
    tree->cursor_shown = cursor_shown;
    tree->buttons = buttons_held;
    tree->modifiers = modifiers;
    tree->under_cell = target.c != NULL ? target.c->cell : 0;
    tree->under_node = target.c != NULL ? target.node : 0;
    tree->focus_cell = focus.c != NULL ? focus.c->cell : 0;
    tree->focus_node = focus.c != NULL ? focus.node : 0;
    tree->grab_cell = grab.c != NULL ? grab.c->cell : 0;
    tree->grab_node = grab.c != NULL ? grab.node : 0;
    tree->write_us = (uint32_t)((cell_ticks() - t0) * 1000000 / cell_ticks_per_second());
    __asm__ volatile("dmb ish" ::: "memory");
    tree->frame = frame;
    stat_add(&tree_us, tree->write_us);
}

/* Where t of the motion is, in 16.16: linear, or ease-out, 1 - (1 - t)^2. */
static int64_t eased(uint32_t easing, uint64_t t) {
    if (easing == SCENE_EASE_OUT) {
        return 65536 - (int64_t)((65536 - t) * (65536 - t) / 65536);
    }
    return (int64_t)t;
}

static int32_t between(int32_t from, int32_t to, int64_t e) {
    return (int32_t)(from + ((int64_t)to - from) * e / 65536);
}

/* Every moving node of the client at frame f: its position and scroll
 * from where the motion started towards the record's, by the easing;
 * at the motion's last frame they are the record's exactly, and the
 * motion is over. Frames are the clock, so a boot draws the same frames. */
static void advance_motion(struct client* c, uint64_t f) {
    for (uint32_t i = 0; i < SCENE_NODE_MAX; i++) { /* Bound: the table */
        struct node* n = &c->nodes[i];
        if (!n->used || !n->moving) {
            continue;
        }
        uint64_t t = (f - n->start_frame) * 65536 / n->frames;
        if (t >= 65536) {
            t = 65536;
            n->moving = 0;
        } else {
            still_moving++;
        }
        int64_t e = eased(n->n.easing, t);
        n->cur_x = between(n->from_x, n->n.x, e);
        n->cur_y = between(n->from_y, n->n.y, e);
        n->cur_sx = between(n->from_sx, n->n.scroll_x, e);
        n->cur_sy = between(n->from_sy, n->n.scroll_y, e);
        c->moved = 1;
    }
}

/* The whole frame f: black, then every client's root in its tile, the
 * tiles side by side in the order the clients appeared, its motions
 * advanced to f first. */
static void render(uint32_t* px, uint64_t f) {
    memset(px, 0, (uint64_t)mode.pitch * mode.h);
    uint32_t tiles = seen == 0 ? 1 : seen;
    uint32_t tile_w = mode.w / tiles;
    still_moving = 0;
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
        struct client* c = &clients[i];
        if (!c->used || c->gone || c->dropped) {
            continue;
        }
        advance_motion(c, f);
        struct clip tile = { (int64_t)i * tile_w, 0, (int64_t)(i + 1) * tile_w, mode.h };
        walk(c, px, &tile);
    }
    if (cursor_shown) {
        draw_cursor(px);
    }
}

static void composite(void) {
    uint32_t b = composited % BUFFERS;
    uint64_t t0 = cell_ticks();
    render(buf[b], composited + 1);
    uint64_t t1 = cell_ticks();
    if (cell_display_present(display, b) <= 0) {
        fail("DISPLAY_PRESENT");
    }
    composited++;
    tree_write(composited); /* the frame's scene for the inspector (docs/m6.md 6) */
    in_flight = 1;
    frame_input_ns = input_dirty_ns;
    input_dirty_ns = 0;
    dirty = still_moving != 0; /* a motion keeps the scene dirty until its last frame */
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
        if (clients[i].presented || clients[i].moved) {
            clients[i].presented = 0;
            clients[i].moved = 0;
            clients[i].in_frame = 1;
        }
    }
    uint64_t us = (t1 - t0) * 1000000 / cell_ticks_per_second();
    frame_composite_ns = (t1 - t0) * 1000000000 / cell_ticks_per_second();
    stat_add(&composite_us, us);
    if (composited <= REPORTED) {
        SAY("compositor: frame ");
        put_u64(composited);
        SAY(" composited in ");
        put_u64(us);
        SAY(" us\n");
    }
}

/* ---- Events ------------------------------------------------------------- */

/* The frame in flight is on screen: every client whose present it holds hears. */
static void on_frame(const struct sys_event* e) {
    uint64_t v[3];
    memcpy(v, e->payload, sizeof v);
    uint64_t now = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    uint64_t turn = now > v[1] ? (now - v[1]) / 1000 : 0;
    stat_add(&turn_us, turn);
    if (frame_input_ns != 0) {
        stat_add(&input_screen_us, v[1] > frame_input_ns ? (v[1] - frame_input_ns) / 1000 : 0);
        frame_input_ns = 0;
    }
    turn_bins[turn < 500 ? 0 : turn < 1000 ? 1 : turn < 2000 ? 2 : turn < 4000 ? 3 : 4]++;
    in_flight = 0;
    struct scene_msg_frame f;
    memset(&f, 0, sizeof f);
    f.kind = SCENE_MSG_FRAME;
    f.frame = v[0];
    f.shown_ns = v[1];
    f.period_ns = v[2];
    f.composite_ns = frame_composite_ns;
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
        if (clients[i].in_frame) {
            clients[i].in_frame = 0;
            f.tail = clients[i].tail;
            send_or_say(&clients[i], &f, sizeof f, "a frame message");
        }
    }
}

/* ---- Input (docs/m5.md 4) -------------------------------------------------- */

static void send_input(struct client* c, const void* m, uint64_t size);

struct scroll_entry {
    uint16_t    id;
    int64_t     ox, oy;
    struct clip k;
    uint32_t    depth;
};

/* The innermost scroll group under (x, y), the deepest in its tile that
 * has the pointer in its box, the topmost of those; none when none. */
static void scroll_test(int64_t x, int64_t y, struct client** client, uint32_t* node) {
    *client = NULL;
    *node = 0;
    uint32_t tiles = seen == 0 ? 1 : seen;
    uint32_t tile_w = mode.w / tiles;
    if (x < 0 || y < 0 || x >= (int64_t)tile_w * tiles || y >= mode.h) {
        return;
    }
    struct client* c = &clients[x / tile_w];
    if (!c->used || c->gone || c->dropped) {
        return;
    }
    struct clip tile = {
        (int64_t)(x / tile_w) * tile_w, 0, (int64_t)(x / tile_w + 1) * tile_w, mode.h
    };
    static struct scroll_entry stack[2 * (SCENE_DEPTH_MAX + 2)];
    uint32_t                   sp = 0;
    uint32_t                   best_depth = 0;
    stack[sp++] = (struct scroll_entry){ c->root_first_child, tile.x0, tile.y0, tile, 1 };
    while (sp != 0) { /* Bound: every node of the tree once */
        struct scroll_entry e = stack[--sp];
        if (e.id == 0) {
            continue;
        }
        const struct node* nd = &c->nodes[e.id - 1];
        int64_t            nx = e.ox + nd->cur_x;
        int64_t            ny = e.oy + nd->cur_y;
        cell_assert(sp + 2 <= sizeof stack / sizeof stack[0]);
        stack[sp++] = (struct scroll_entry){ nd->next_sibling, e.ox, e.oy, e.k, e.depth };
        if (nd->n.kind != SCENE_NODE_GROUP) {
            continue;
        }
        struct clip k = e.k;
        if (nd->n.w != 0 && nd->n.h != 0) {
            k.x0 = max64(k.x0, nx);
            k.y0 = max64(k.y0, ny);
            k.x1 = min64(k.x1, nx + nd->n.w);
            k.y1 = min64(k.y1, ny + nd->n.h);
        }
        if ((nd->n.flags & SCENE_NODE_SCROLL) != 0 && x >= k.x0 && x < k.x1 && y >= k.y0 && y < k.y1
            && e.depth >= best_depth)
        {
            *client = c;
            *node = e.id;
            best_depth = e.depth;
        }
        stack[sp++] = (struct scroll_entry){
            nd->first_child, nx + nd->cur_sx, ny + nd->cur_sy, k, e.depth + 1
        };
    }
}

/* A wheel step over a scroll group: the innermost takes what it can, the
 * groups above it the rest, each clamped so that the content's far edge
 * never passes the clip's; every group that moved tells its client. */
static void wheel(struct client* c, uint32_t node, uint32_t axis, int32_t steps) {
    int64_t delta = (int64_t)steps * SCENE_WHEEL_PIXELS;
    for (uint32_t up = 0; node != 0 && delta != 0 && up <= SCENE_DEPTH_MAX;
         up++) { /* Bound: the depth */
        struct node* g = &c->nodes[node - 1];
        node = g->n.parent;
        if (g->n.kind != SCENE_NODE_GROUP || (g->n.flags & SCENE_NODE_SCROLL) == 0) {
            continue;
        }
        int32_t* cur = axis == 0 ? &g->cur_sy : &g->cur_sx;
        int64_t  clip = axis == 0 ? g->n.h : g->n.w;
        int64_t  content = axis == 0 ? g->n.src_h : g->n.src_w;
        int64_t  low = content > clip ? clip - content : 0;
        int64_t  got = min64(max64(*cur + delta, low), 0);
        int64_t  applied = got - *cur;
        if (applied != 0) {
            *cur = (int32_t)got;
            g->moving = 0; /* the hand wins over a motion */
            dirty = 1;
            struct scene_msg_scrolled m = {
                .kind = SCENE_MSG_SCROLLED,
                .node = (uint32_t)(g - c->nodes) + 1,
                .scroll_x = g->cur_sx,
                .scroll_y = g->cur_sy
            };
            send_input(c, &m, sizeof m);
        }
        delta -= applied;
    }
}

static int same_hit(const struct hit* a, const struct hit* b) {
    return a->c == b->c && a->node == b->node;
}

/* A message to a client, never a wait: a full queue loses it, counted. */
static void send_input(struct client* c, const void* m, uint64_t size) {
    input_sent++;
    if (cell_msg_send(c->send, m, size, NULL, 0, 0) != 0) {
        input_lost++;
    }
}

static void pointer_message(
    const struct hit* h, uint32_t what, uint32_t button, int32_t value, uint64_t time_ns) {
    if (h->c == NULL) {
        return;
    }
    struct scene_msg_pointer m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_POINTER;
    m.what = what;
    m.node = h->node;
    m.button = button;
    m.x = (int32_t)(pointer_x - h->ox);
    m.y = (int32_t)(pointer_y - h->oy);
    m.value = value;
    m.buttons = buttons_held;
    m.time_ns = time_ns;
    send_input(h->c, &m, sizeof m);
}

/* The modifiers from the keys held: the kernel's codes for the shifts, controls, alts and metas. */
static void modifier(uint32_t code, int down) {
    uint32_t bit =
        code == 42 || code == 54    ? SCENE_MOD_SHIFT
        : code == 29 || code == 97  ? SCENE_MOD_CTRL
        : code == 56 || code == 100 ? SCENE_MOD_ALT
        : code == 125 || code == 126
            ? SCENE_MOD_META
            : 0;
    if (down) {
        modifiers |= bit;
    } else {
        modifiers &= ~bit;
    }
}

/* A record from the Input: the pointer moved, so the cursor and the target
 * follow; a button makes the target the grab and the focus; a key goes to
 * the focus; the wheel to the target. */
static void on_input(const struct sys_event* e) {
    struct sys_input r;
    memcpy(&r, e->payload, sizeof r);
    input_records++;
    cursor_shown = 1;
    pointer_x = r.x;
    pointer_y = r.y;
    switch (r.kind) {
        case SYS_INPUT_MOVE: {
            dirty = 1; /* the cursor */
            if (input_dirty_ns == 0) {
                input_dirty_ns = r.time_ns;
            }
            if (grab.c != NULL) {
                pointer_message(&grab, SCENE_POINTER_MOVE, 0, 0, r.time_ns);
                return;
            }
            struct hit h;
            uint64_t   t0 = cell_ticks();
            hit_test(pointer_x, pointer_y, &h);
            stat_add(&hit_us, (cell_ticks() - t0) * 1000000 / cell_ticks_per_second());
            if (!same_hit(&h, &target)) {
                pointer_message(&target, SCENE_POINTER_LEAVE, 0, 0, r.time_ns);
                target = h;
                pointer_message(&target, SCENE_POINTER_ENTER, 0, 0, r.time_ns);
            } else {
                target = h; /* the origin may have moved */
            }
            pointer_message(&target, SCENE_POINTER_MOVE, 0, 0, r.time_ns);
            return;
        }
        case SYS_INPUT_BUTTON:
            if (r.code < SYS_BUTTON_LEFT || r.code > SYS_BUTTON_RIGHT) {
                fail("a button that is not one");
            }
            if (r.value) {
                buttons_held |= 1u << r.code;
                if (grab.c == NULL) {
                    hit_test(pointer_x, pointer_y, &grab);
                    target = grab;
                }
                if (grab.c != NULL) {
                    focus = grab;
                }
                pointer_message(&grab, SCENE_POINTER_DOWN, r.code, 0, r.time_ns);
            } else {
                buttons_held &= ~(1u << r.code);
                pointer_message(&grab, SCENE_POINTER_UP, r.code, 0, r.time_ns);
                if (buttons_held == 0) {
                    memset(&grab, 0, sizeof grab);
                }
            }
            return;
        case SYS_INPUT_WHEEL: {
            struct client* sc;
            uint32_t       sn;
            scroll_test(pointer_x, pointer_y, &sc, &sn);
            if (sc != NULL) {
                wheel(sc, sn, r.code, r.value);
                if (dirty && input_dirty_ns == 0) {
                    input_dirty_ns = r.time_ns;
                }
                return;
            }
            struct hit* h = grab.c != NULL ? &grab : &target;
            pointer_message(h, SCENE_POINTER_WHEEL, r.code, r.value, r.time_ns);
            return;
        }
        case SYS_INPUT_KEY: {
            modifier(r.code, r.value != 0);
            if (focus.c == NULL) {
                return;
            }
            struct scene_msg_key m;
            memset(&m, 0, sizeof m);
            m.kind = SCENE_MSG_KEY;
            m.node = focus.node;
            m.code = r.code;
            m.value = (uint32_t)r.value;
            m.modifiers = modifiers;
            m.time_ns = r.time_ns;
            send_input(focus.c, &m, sizeof m);
            return;
        }
        default: fail("an input record of no kind");
    }
}

/* The client's own object of a resource goes with the client. When it is
 * the one drawn from, another sender's, the same bytes, takes its place;
 * with no sender left the resource is no more. */
static void resource_unsent(struct resource* r, const struct client* c) {
    uint32_t       slot = (uint32_t)(c - clients);
    const uint8_t* gone = r->mapped[slot];
    if (cell_cap_drop(r->handle[slot]) != 0) {
        fail("a gone client's resource cannot be dropped");
    }
    r->handle[slot] = 0;
    r->mapped[slot] = NULL;
    resource_caps--;
    if (r->bytes != gone) {
        return;
    }
    r->bytes = NULL;
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX && r->bytes == NULL; i++) {
        if (r->handle[i] != 0) {
            r->bytes = r->mapped[i];
        }
    }
    if (r->bytes == NULL) {
        memset(r, 0, sizeof *r);
    }
}

/* sv said the client's cell is gone: its tile stays, empty, and what it
 * gave is given back. Its tree goes first, so that no node names a
 * resource; then the capabilities, its end of the Channel, its ring and
 * its own object of every resource it sent: sv frees an object with its
 * last capability, and until then the object is charged to the
 * slot its maker was charged to (cell/sys.h, SYS_MEMORY_SHARE), which the
 * next client there would find spent. The mappings go with the
 * capabilities; nothing reads them after this. */
static void client_gone(struct client* c) {
    c->gone = 1;
    c->presented = 0;
    c->in_frame = 0; /* no frame message goes to a client that is gone */
    forget_client(c);
    c->root_first_child = 0;
    memset(c->nodes, 0, sizeof c->nodes);
    c->ring = NULL;
    c->data = NULL;
    if (cell_cap_drop(c->send) != 0 || cell_cap_drop(c->recv) != 0
        || (c->ring_handle != 0 && cell_cap_drop(c->ring_handle) != 0))
    {
        fail("a gone client's capability cannot be dropped");
    }
    c->send = 0;
    c->recv = 0;
    c->ring_handle = 0;
    for (uint32_t i = 0; i < resource_count; i++) {
        struct resource* r = &resources[i];
        if (r->used && sent_by(r, c)) {
            resource_unsent(r, c);
        }
    }
}

/* A client that goes takes its target, grab and focus with it. */
static void forget_client(const struct client* c) {
    if (target.c == c) {
        memset(&target, 0, sizeof target);
    }
    if (grab.c == c) {
        memset(&grab, 0, sizeof grab);
    }
    if (focus.c == c) {
        memset(&focus, 0, sizeof focus);
    }
}

/* A message init sent on the boot endpoint: the Display, a client, a client gone. */
static void boot_message(const struct sys_event* e) {
    struct sys_boot_message m;
    if (e->size != sizeof m) {
        fail("a message on the boot endpoint that is not init's: run with compositor=<this cell>");
    }
    memcpy(&m, e->payload, sizeof m);
    if (display == 0 && m.kind != SYS_BOOT_DISPLAY) {
        fail("the first boot message is not the Display: run with compositor=<this cell>");
    }
    switch (m.kind) {
        case SYS_BOOT_DISPLAY:
            display = (int64_t)e->caps[0];
            if (display == 0 || cell_display_info(display, &mode) != 0) {
                fail("the Display");
            }
            stay = (m.flags & SYS_BOOT_DISPLAY_STAY) != 0;
            for (uint32_t i = 0; i < BUFFERS; i++) {
                buf[i] = cell_display_map(display, i, NULL);
                if (buf[i] == NULL) {
                    fail("DISPLAY_MAP");
                }
            }
            SAY("compositor: the display is ");
            put_u64(mode.w);
            SAY("x");
            put_u64(mode.h);
            SAY("\n");
            return;
        case SYS_BOOT_INPUT:
            input = (int64_t)e->caps[0];
            if (input == 0) {
                fail("the Input");
            }
            return;
        case SYS_BOOT_TREE:
            tree = cell_mem_map((int64_t)e->caps[0], NULL);
            if (tree == NULL) {
                fail("the tree object");
            }
            return;
        case SYS_BOOT_CLIENT: {
            if (e->ncaps != 2) {
                fail("a client without its Channel's end, as a SEND and a RECV handle");
            }
            struct client* c = NULL; /* a gone client's slot and tile first (docs/m6.md 5) */
            for (uint32_t i = 0; i < seen; i++) {
                if (clients[i].used && clients[i].gone) {
                    c = &clients[i];
                    break;
                }
            }
            if (c == NULL && seen == SCENE_CLIENTS_MAX) {
                /* Every tile has a live client (cell/scene.h): this one is
                 * refused and its Channel dropped, which it sees as closed.
                 * The GONE that follows its end finds no client. */
                SAY("compositor: client cell ");
                put_u64(m.cell);
                SAY(" refused: every tile has a client\n");
                drop_caps(e, 0);
                return;
            }
            if (c == NULL) {
                c = &clients[seen++]; /* slots in order of appearance: the tiles */
            }
            memset(c, 0, sizeof *c);
            c->used = 1;
            c->send = (int64_t)e->caps[0];
            c->recv = (int64_t)e->caps[1];
            c->cell = m.cell;
            SAY("compositor: client cell ");
            put_u64(m.cell);
            SAY(", ");
            uint64_t n = 0;
            while (n < sizeof m.path && m.path[n] != 0) { /* NUL-terminated by init */
                n++;
            }
            cell_write(m.path, n);
            SAY("\n");
            return;
        }
        case SYS_BOOT_GPU_CELL:
            /* The line has a GPU's cell: this compositor draws in software
             * and is no client of it (docs/m7.md 7), so its end goes, which
             * that cell sees as a client gone. */
            SAY("compositor: the Channel to the GPU's cell dropped: this one draws in software\n");
            drop_caps(e, 0);
            return;
        case SYS_BOOT_GONE:
            for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
                if (clients[i].used && !clients[i].gone && clients[i].cell == m.cell) {
                    client_gone(&clients[i]);
                }
            }
            dirty = 1; /* the next frame's tile is empty */
            SAY("compositor: client cell ");
            put_u64(m.cell);
            SAY(" is gone\n");
            return;
        default: fail("a boot message of an unknown kind");
    }
}

static void info_reply(struct client* c) {
    struct scene_msg_info m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_INFO;
    m.w = mode.w / (seen == 0 ? 1 : seen);
    m.h = mode.h;
    m.period_ns = mode.period_ns;
    send_or_say(c, &m, sizeof m, "the info reply");
}

/* A message the compositor does not take, dropped with its capabilities
 * and a line: the client goes on. */
static void drop_message(const struct client* c, const struct sys_event* e, const char* what) {
    SAY("compositor: cell ");
    put_u64(c->cell);
    SAY(": ");
    say(what);
    SAY(", dropped\n");
    drop_caps(e, 0);
}

/* A client's message: its ring, a resource, a present, an info request.
 * One that is no struct scene_msg_client, or whose slot's tag does not
 * say what capabilities came with it, is dropped with them and a line:
 * the client goes on, as a compositor in the language goes on, whose
 * runtime drops and counts such a message (docs/lang.md 3); so is one of
 * a kind no client sends, and a RING whose object is no ring is refused
 * as a second one is. */
static void client_message(struct client* c, const struct sys_event* e) {
    struct scene_msg_client m;
    int                     ok = e->size == sizeof m && e->ncaps <= 1;
    if (ok) {
        memcpy(&m, e->payload, sizeof m);
        ok = m.object.tag == e->ncaps;
    }
    if (!ok) {
        drop_message(c, e, "a message that is no struct scene_msg_client");
        return;
    }
    uint32_t kind = m.kind;
    switch (kind) {
        case SCENE_MSG_RING: {
            struct sys_mem_info info;
            if (e->ncaps == 0 || c->ring != NULL) {
                refuse(
                    c, SCENE_REFUSED_RING, 0, 0); /* a ring without its object, or a second one */
                drop_caps(e, 0);
                return;
            }
            const volatile struct scene_ring* ring = cell_mem_map((int64_t)e->caps[0], &info);
            if (ring == NULL || info.size < SCENE_RING_SIZE) {
                refuse(c, SCENE_REFUSED_RING, 0, 0); /* an object that is no ring */
                drop_caps(e, 0);
                return;
            }
            c->ring = ring;
            c->ring_handle = (int64_t)e->caps[0];
            c->data = (const uint8_t*)c->ring + sizeof *c->ring;
            c->capacity = SCENE_RING_SIZE - sizeof *c->ring;
            drop_caps(e, 1);
            return;
        }
        case SCENE_MSG_PRESENT:
            drop_caps(e, 0); /* a present and an info request carry none */
            if (c->ring == NULL) {
                refuse(c, SCENE_REFUSED_RING, 0, 0); /* a present before the ring */
                return;
            }
            drain(c);
            if (!c->dropped) {
                c->presented = 1;
                dirty = 1;
            }
            return;
        case SCENE_MSG_INFO:
            drop_caps(e, 0);
            info_reply(c);
            return;
        case SCENE_MSG_RESOURCE: drop_caps(e, resource_message(c, e)); return;
        default:                 drop_message(c, e, "a message of an unknown kind");
    }
}

static void handle(const struct sys_event* e, int64_t boot_cap) {
    if (e->kind == SYS_EVENT_FRAME) {
        on_frame(e);
    } else if (e->kind == SYS_EVENT_INPUT) {
        on_input(e);
    } else if (e->kind != SYS_EVENT_MESSAGE) {
        fail("an event that is neither a frame nor a message");
    } else if (e->endpoint == (uint64_t)boot_cap) {
        boot_message(e);
    } else {
        struct client* c = client_of((int64_t)e->endpoint);
        if (c == NULL || c->gone || c->dropped) {
            SAY("compositor: a message from a client that is gone\n");
            drop_caps(e, 0);
        } else {
            client_message(c, e);
        }
    }
}

static void summary(void) {
    SAY("compositor: ");
    put_u64(composited);
    SAY(" frames from ");
    put_u64(seen);
    SAY(" clients, all gone; composites: min ");
    put_u64(composite_us.min);
    SAY(", mean ");
    put_u64(composite_us.n == 0 ? 0 : composite_us.sum / composite_us.n);
    SAY(", max ");
    put_u64(composite_us.max);
    SAY(" us; turns after a vblank: min ");
    put_u64(turn_us.min);
    SAY(", mean ");
    put_u64(turn_us.n == 0 ? 0 : turn_us.sum / turn_us.n);
    SAY(", max ");
    put_u64(turn_us.max);
    SAY(" us (under 0.5, 1, 2, 4 ms and from 4: ");
    for (uint32_t i = 0; i < 5; i++) {
        put_u64(turn_bins[i]);
        if (i == 4) {
            SAY("); ");
        } else {
            SAY(", ");
        }
    }
    put_u64(refusals);
    SAY(" refusals, ");
    put_u64(resources_held);
    SAY(" resources, ");
    put_u64(input_records);
    SAY(" input records, ");
    put_u64(input_sent);
    SAY(" pointer and key messages, ");
    put_u64(input_lost);
    SAY(" lost to full queues; hit tests: min ");
    put_u64(hit_us.min);
    SAY(", mean ");
    put_u64(hit_us.n == 0 ? 0 : hit_us.sum / hit_us.n);
    SAY(", max ");
    put_u64(hit_us.max);
    SAY(" us over ");
    put_u64(hit_us.n);
    SAY("; input to screen: min ");
    put_u64(input_screen_us.min);
    SAY(", mean ");
    put_u64(input_screen_us.n == 0 ? 0 : input_screen_us.sum / input_screen_us.n);
    SAY(", max ");
    put_u64(input_screen_us.max);
    SAY(" us over ");
    put_u64(input_screen_us.n);
    if (tree_us.n != 0) {
        SAY("; tree: min ");
        put_u64(tree_us.min);
        SAY(", mean ");
        put_u64(tree_us.sum / tree_us.n);
        SAY(", max ");
        put_u64(tree_us.max);
        SAY(" us over ");
        put_u64(tree_us.n);
        SAY(" writes");
    }
    SAY("\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot endpoint: run with compositor=<this cell>");
    }
    /* Bound: the run ends when every client has gone and its last frame is shown. */
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        do { /* every event that is there, before a composite */
            handle(e, boot_cap);
            cell_event_done();
            e = cell_event_next();
        } while (e != NULL);
        if (dirty && !in_flight && display != 0) {
            composite();
        }
        if (seen != 0 && live_clients() == 0 && !dirty && !in_flight && !stay) {
            summary();
            return;
        }
    }
}
