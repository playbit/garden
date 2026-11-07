/* apps/compositor: the compositor's first form, the stand-in of docs/m4.md 8
 * step 3, in C: it holds the Display, takes every client sv names, maps
 * each client's ring and resources, and on every PRESENT reads the ring
 * and prints the records it would apply, checks each resource's hash, and
 * answers at once with a frame message. It draws nothing; the compositor
 * proper replaces it from step 4. It exits when its last client is gone.
 *   ./run.sh compositor=0 _build/apps/compositor.bin _build/apps/rects.bin */
#include "cell/cell.h"
#include "lib/sha256.h"

#define SAY(s) cell_write(s, sizeof s - 1)

struct client {
    int64_t                     endpoint; /* the Channel to it, or 0 for a free slot */
    uint32_t                    cell;
    volatile struct scene_ring* ring; /* its ring, once it sent one */
    const uint8_t*              data;
    uint64_t                    capacity;
};

static struct client           clients[SCENE_CLIENTS_MAX];
static uint32_t                seen; /* clients ever taken: the run ends when they are all gone */
static uint32_t                present_count;
static int64_t                 display;
static struct sys_display_info mode;
static uint64_t                frames; /* answered, since it draws nothing */

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_i64(int64_t v) {
    if (v < 0) {
        SAY("-");
        v = -v;
    }
    put_u64((uint64_t)v);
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

static int hash_equal(const uint8_t* a, const uint8_t* b) {
    for (uint32_t i = 0; i < SHA256_SIZE; i++) {
        if (a[i] != b[i]) {
            return 0;
        }
    }
    return 1;
}

static void fail(const char* what) {
    SAY("compositor: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static struct client* client_of(int64_t endpoint) {
    for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
        if (clients[i].endpoint == endpoint) {
            return &clients[i];
        }
    }
    return NULL;
}

/* A message sv sent on the boot endpoint: the Display, a client, a client gone. */
static void boot_message(const struct sys_event* e) {
    struct sys_boot_message m;
    if (e->size != sizeof m) {
        fail("a boot message of the wrong size");
    }
    memcpy(&m, e->payload, sizeof m);
    switch (m.kind) {
        case SYS_BOOT_DISPLAY:
            display = (int64_t)e->cap;
            if (display == 0 || cell_display_info(display, &mode) != 0) {
                fail("the Display");
            }
            SAY("compositor: the display is ");
            put_u64(mode.w);
            SAY("x");
            put_u64(mode.h);
            SAY("\n");
            return;
        case SYS_BOOT_CLIENT: {
            struct client* c = client_of(0);
            if (c == NULL || e->cap == 0) {
                fail("a client with no slot or no Channel");
            }
            memset(c, 0, sizeof *c);
            c->endpoint = (int64_t)e->cap;
            c->cell = m.cell;
            seen++;
            SAY("compositor: client cell ");
            put_u64(m.cell);
            SAY(", ");
            uint64_t n = 0;
            while (n < sizeof m.path && m.path[n] != 0) { /* NUL-terminated by sv */
                n++;
            }
            cell_write(m.path, n);
            SAY("\n");
            return;
        }
        case SYS_BOOT_GONE: {
            for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
                if (clients[i].endpoint != 0 && clients[i].cell == m.cell) {
                    clients[i].endpoint = 0;
                }
            }
            SAY("compositor: client cell ");
            put_u64(m.cell);
            SAY(" is gone\n");
            return;
        }
        default: fail("a boot message of an unknown kind");
    }
}

/* One record of the client's ring, as the compositor proper would apply it. */
static void say_record(const struct client* c, const struct scene_record* r, const uint8_t* body) {
    SAY("compositor: cell ");
    put_u64(c->cell);
    SAY(" record ");
    put_u64(r->seq);
    if (r->type == SCENE_RECORD_NODE_PUT) {
        struct scene_node n;
        memcpy(&n, body, sizeof n);
        SAY(": node ");
        put_u64(n.id);
        SAY(" kind ");
        put_u64(n.kind);
        SAY(" parent ");
        put_u64(n.parent);
        SAY(" at ");
        put_i64(n.x);
        SAY(",");
        put_i64(n.y);
        SAY(" size ");
        put_u64(n.w);
        SAY("x");
        put_u64(n.h);
        if (n.text_size != 0) {
            SAY(" text \"");
            cell_write(body + sizeof n, n.text_size);
            SAY("\"");
        }
    } else if (r->type == SCENE_RECORD_NODE_DELETE) {
        uint32_t id;
        memcpy(&id, body, sizeof id);
        SAY(": delete node ");
        put_u64(id);
    } else {
        SAY(": padding");
    }
    SAY("\n");
}

/* The client's ring read to its head, each record copied out before it is
 * looked at, as sv copies a slot. A record that does not fit its header
 * or the ring is a corrupt ring, and the client is dropped. */
static void drain(struct client* c) {
    uint64_t head = c->ring->head;
    __asm__ volatile("dmb ishld" ::: "memory"); /* the records are in memory before head says so */
    uint64_t tail = c->ring->tail;
    if (head - tail > c->capacity) {
        fail("a ring with more pending than it holds: the client is dropped");
    }
    while (tail != head) { /* Bound: head - tail bytes, each record at least 16 */
        uint64_t            at = tail % c->capacity;
        struct scene_record r;
        memcpy(&r, c->data + at, sizeof r);
        if (r.size < sizeof r || r.size % 16 != 0 || r.size > head - tail
            || at + r.size > c->capacity)
        {
            fail("a record that does not fit: the client is dropped");
        }
        static uint8_t body[sizeof(struct scene_node) + SCENE_TEXT_MAX];
        uint64_t       n = r.size - sizeof r < sizeof body ? r.size - sizeof r : sizeof body;
        memcpy(body, c->data + at + sizeof r, n);
        say_record(c, &r, body);
        tail += r.size;
    }
    __asm__ volatile("dmb ish" ::: "memory"); /* the reads are done before the room is given back */
    c->ring->tail = tail;
}

/* A client's message: its ring, a resource, a present, an info request. */
static void client_message(struct client* c, const struct sys_event* e) {
    uint32_t kind;
    if (e->size < sizeof kind) {
        fail("a client message with no kind");
    }
    memcpy(&kind, e->payload, sizeof kind);
    switch (kind) {
        case SCENE_MSG_RING: {
            if (e->cap == 0 || c->ring != NULL) {
                fail("a ring without a capability, or a second ring");
            }
            struct sys_mem_info info;
            c->ring = cell_mem_map((int64_t)e->cap, &info);
            if (c->ring == NULL || info.size < SCENE_RING_SIZE || c->ring->magic != SCENE_RING_MAGIC
                || c->ring->size != SCENE_RING_SIZE)
            {
                fail("a ring that is not one");
            }
            c->data = (const uint8_t*)c->ring + sizeof *c->ring;
            c->capacity = SCENE_RING_SIZE - sizeof *c->ring;
            SAY("compositor: cell ");
            put_u64(c->cell);
            SAY(" sent its ring\n");
            return;
        }
        case SCENE_MSG_RESOURCE: {
            struct scene_msg_resource m;
            if (e->size != sizeof m || e->cap == 0) {
                fail("a resource message of the wrong size, or without its bytes");
            }
            memcpy(&m, e->payload, sizeof m);
            struct sys_mem_info info;
            const uint8_t*      bytes = cell_mem_map((int64_t)e->cap, &info);
            if (bytes == NULL || m.resource.size > info.size) {
                fail("a resource whose bytes cannot be mapped");
            }
            uint8_t hash[SHA256_SIZE];
            sha256(bytes, m.resource.size, hash);
            SAY("compositor: cell ");
            put_u64(c->cell);
            SAY(" resource ");
            put_hex16(m.resource.hash);
            SAY(" kind ");
            put_u64(m.resource.kind);
            SAY(" ");
            put_u64(m.resource.w);
            SAY("x");
            put_u64(m.resource.h);
            if (hash_equal(hash, m.resource.hash)) {
                SAY(": the hash matches\n");
            } else {
                SAY(": THE HASH DOES NOT MATCH\n");
            }
            return;
        }
        case SCENE_MSG_PRESENT: {
            if (c->ring == NULL) {
                fail("a present before the ring");
            }
            drain(c);
            present_count++;
            struct scene_msg_frame f;
            memset(&f, 0, sizeof f);
            f.kind = SCENE_MSG_FRAME;
            f.frame = ++frames;
            f.shown_ns = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
            f.period_ns = mode.period_ns;
            if (cell_msg_send(c->endpoint, &f, sizeof f, 0, 0) != 0) {
                fail("answering a present");
            }
            return;
        }
        case SCENE_MSG_INFO: {
            struct scene_msg_info m;
            memset(&m, 0, sizeof m);
            m.kind = SCENE_MSG_INFO;
            m.w = mode.w;
            m.h = mode.h;
            m.period_ns = mode.period_ns;
            if (cell_msg_send(c->endpoint, &m, sizeof m, 0, 0) != 0) {
                fail("answering an info request");
            }
            return;
        }
        default: fail("a client message of an unknown kind");
    }
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot endpoint: run with compositor=<this cell>");
    }
    /* Bound: the run ends when every client has gone. */
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint == (uint64_t)boot_cap) {
            boot_message(e);
        } else {
            struct client* c = client_of((int64_t)e->endpoint);
            if (c != NULL) {
                client_message(c, e);
            } else { /* a client's last message can arrive after its GONE: the endpoints differ */
                SAY("compositor: a message from a client that is gone\n");
            }
        }
        cell_event_done();
        uint32_t live = 0;
        for (uint32_t i = 0; i < SCENE_CLIENTS_MAX; i++) {
            live += clients[i].endpoint != 0;
        }
        if (seen != 0 && live == 0) {
            SAY("compositor: ");
            put_u64(present_count);
            SAY(" presents from ");
            put_u64(seen);
            SAY(" clients, all gone\n");
            return;
        }
    }
}
