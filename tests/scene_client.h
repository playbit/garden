/* Each native test cell is a single translation unit with one scene ring.
 * Raw peers such as badring include only the record declarations. */
#ifndef TESTS_SCENE_CLIENT_H
#define TESTS_SCENE_CLIENT_H

#include "tests/scene.h"
#include "lib/sha256.h"

static int64_t                     scene_channel; /* boot endpoint to the compositor */
static int64_t                     ring_object;
static volatile struct scene_ring* ring;
static uint8_t*                    ring_data;     /* after the header */
static uint64_t                    ring_capacity; /* SCENE_RING_SIZE minus the header */
static uint64_t                    seq;           /* records written so far */
static uint64_t                    tail; /* bytes the compositor has read: its last frame's */
static int follows_size; /* cell_scene_follow_size: an INFO that comes unasked is the caller's */

/* The next message from the compositor; an event that is not one is released. */
static const struct sys_event* compositor_event(void) {
    cell_msg_recv(scene_channel, 1);
    for (;;) { /* Bound: the compositor answers every present */
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)scene_channel) {
            cell_event_done();
            return NULL;
        }
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)scene_channel) {
            return e;
        }
        cell_event_done();
    }
}

static inline int64_t cell_scene_open(
    const struct sys_boot_info* boot, struct scene_msg_info* info) {
    cell_assert(ring == NULL); /* once */
    scene_channel = (int64_t)boot->boot_cap;
    if (scene_channel == 0) {
        return SYS_E_INVALID; /* no compositor was named: run with compositor=<cell> */
    }
    ring_object = cell_mem_create(SCENE_RING_SIZE);
    if (ring_object <= 0) {
        return ring_object;
    }
    ring = cell_mem_map(ring_object, NULL);
    if (ring == NULL) {
        return SYS_E_FULL;
    }
    ring->magic = SCENE_RING_MAGIC;
    ring->size = SCENE_RING_SIZE;
    ring->head = 0;
    ring_data = (uint8_t*)ring + sizeof *ring;
    ring_capacity = SCENE_RING_SIZE - sizeof *ring;
    /* The compositor reads the ring: a READ clone goes, the writable handle
     * and its mapping stay here (docs/mailbox.md 5). */
    int64_t clone = cell_cap_clone(ring_object, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (clone <= 0) {
        return clone;
    }
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_RING;
    m.object.tag = 1;
    int64_t r = cell_msg_send(scene_channel, &m, sizeof m, &clone, 1, 0);
    if (r != 0) {
        return r;
    }
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_INFO;
    r = cell_msg_send(scene_channel, &m, sizeof m, NULL, 0, 0);
    if (r != 0) {
        return r;
    }
    /* The reply is the compositor's first message to this cell. */
    const struct sys_event* e = compositor_event();
    if (!e)
        return SYS_E_CLOSED;
    if (e->size != sizeof *info) {
        cell_event_done();
        return SYS_E_INVALID;
    }
    memcpy(info, e->payload, sizeof *info);
    cell_event_done();
    return info->kind == SCENE_MSG_INFO ? 0 : SYS_E_INVALID;
}

/* A record of type with body_size body bytes into the ring, padded to 16,
 * behind a padding record when it would cross the end. Its sequence
 * number, or SYS_E_FULL: the client then presents and waits. */
static int64_t ring_put(uint32_t type, const void* body, uint64_t body_size) {
    cell_assert(ring != NULL);
    uint64_t size = (sizeof(struct scene_record) + body_size + 15) & ~(uint64_t)15;
    uint64_t head = ring->head;
    uint64_t used = head - tail; /* the compositor's tail only grows */
    uint64_t at = head % ring_capacity;
    uint64_t pad = ring_capacity - at < size ? ring_capacity - at : 0;
    if (ring_capacity - used < pad + size) {
        return SYS_E_FULL;
    }
    if (pad != 0) { /* a multiple of 16, since every record and the capacity are */
        struct scene_record p = { .size = (uint32_t)pad, .type = SCENE_RECORD_PAD, .seq = ++seq };
        memcpy(ring_data + at, &p, sizeof p);
        at = 0;
    }
    struct scene_record h = { .size = (uint32_t)size, .type = type, .seq = ++seq };
    memcpy(ring_data + at, &h, sizeof h);
    memcpy(ring_data + at + sizeof h, body, body_size);
    memset(ring_data + at + sizeof h + body_size, 0, size - sizeof h - body_size);
    __asm__ volatile("dmb ish" ::: "memory"); /* the record is in memory before head says so */
    ring->head = head + pad + size;
    return (int64_t)h.seq;
}

static inline int64_t cell_node_put(const struct scene_node* n) {
    if (n->text_size > SCENE_TEXT_MAX) {
        return SYS_E_INVALID;
    }
    if (n->kind == SCENE_NODE_GLYPH_RUN) {
        const bool   indexed = (n->flags & SCENE_NODE_SELECTABLE) != 0;
        const size_t stride = sizeof(struct scene_placement) + (indexed ? 1u : 0u);
        if (n->text_size == 0 || n->said_size > n->text_size
            || (!indexed && n->said_size == n->text_size)
            || (n->text_size - n->said_size) % stride != 0)
        {
            return SYS_E_INVALID;
        }
    } else if (n->text_size != 0) {
        return SYS_E_INVALID;
    }
    return ring_put(SCENE_RECORD_NODE_PUT, n, sizeof *n + n->text_size);
}

static inline int64_t cell_node_delete(uint32_t id) {
    return ring_put(SCENE_RECORD_NODE_DELETE, &id, sizeof id);
}

static inline int64_t cell_present(void) {
    cell_assert(ring != NULL);
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_PRESENT;
    return cell_msg_send(scene_channel, &m, sizeof m, NULL, 0, 0);
}

static inline int64_t cell_next(void) {
    cell_assert(ring != NULL);
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_NEXT;
    return cell_msg_send(scene_channel, &m, sizeof m, NULL, 0, 0);
}

static inline int64_t cell_resource_put(struct scene_resource* r, const void* bytes) {
    cell_assert(ring != NULL);
    if (r->size == 0 || r->size > SCENE_RESOURCE_SIZE_MAX) {
        return SYS_E_INVALID;
    }
    uint64_t rounded = (r->size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1);
    int64_t  object = cell_mem_create(rounded);
    if (object <= 0) {
        return object;
    }
    uint8_t* p = cell_mem_map(object, NULL);
    if (p == NULL) {
        return SYS_E_FULL;
    }
    memcpy(p, bytes, r->size);
    sha256(bytes, r->size, r->hash);
    /* The compositor holds the bytes READ; this cell's handle, and its
     * mapping, go with the copy done (docs/mailbox.md 5). */
    int64_t clone = cell_cap_clone(object, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (clone <= 0) {
        return clone;
    }
    if (cell_cap_drop(object) != 0) {
        return SYS_E_INVALID;
    }
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_RESOURCE;
    m.resource = *r;
    m.object.tag = 1;
    return cell_msg_send(scene_channel, &m, sizeof m, &clone, 1, 0);
}

static inline void cell_scene_follow_size(void) {
    follows_size = 1;
}

static inline uint32_t cell_scene_event(union scene_reply* reply) {
    cell_assert(ring != NULL);
    /* Bound: an INFO that comes unasked says a new size of the display,
     * which the compositor is told ten times a second at most
     * (docs/m7.md 6); any other message ends the loop. */
    for (;;) {
        const struct sys_event* e = compositor_event();
        cell_assert(e != NULL); /* The scene requires a live compositor. */
        cell_assert(e->size >= sizeof(uint32_t) && e->size <= sizeof *reply);
        memset(reply, 0, sizeof *reply);
        memcpy(reply, e->payload, e->size);
        cell_event_done();
        if (reply->kind != SCENE_MSG_INFO || follows_size) {
            break;
        }
    }
    if (reply->kind == SCENE_MSG_FRAME) {
        tail = reply->frame.tail; /* the room the compositor gave back */
    }
    return reply->kind;
}

#endif
