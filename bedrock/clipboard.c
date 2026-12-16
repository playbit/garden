/* Only the device framing and each session's rights belong here. The host
 * and clipboard service own offers, format selection and paste gestures. */
#include "bedrock/clipboard.h"
#include "cell/clipboard.h"
#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/cell.h"
#include "bedrock/linux.h"
#include "bedrock/mailbox.h"
#include "bedrock/mem.h"
#include "bedrock/port.h"
#include "bedrock/bedrock.h"
#include "bedrock/store.h"

#define SESSIONS      16 /* one desktop service and independent root-granted clients */
#define CLIPBOARD_KEY ((UINT64_C(1) << 32) + 2) /* UDP reserves the two preceding epoll keys */
#define PREFIX        10                        /* length and Bedrock-issued session */
#define OUT_SIZE      (CLIPBOARD_FRAME_MAX * SYS_CHANNEL_DEPTH)

struct session {
    uint64_t id;
    uint32_t client, device, rights;
    int      closed; /* its close frame is owed while the device is backpressured */
    uint32_t owner;
    uint64_t incarnation, handle; /* a session derived from a nonduplicable grant */
};

static struct session sessions[SESSIONS];
static uint64_t       next_id;
static int64_t        fd = -1;
static uint32_t       watched;
static uint8_t        in[CLIPBOARD_FRAME_MAX], out[OUT_SIZE];
static uint32_t       used, need = PREFIX, head, count, deferred;
static int            paused;

static void interest(void) {
    uint32_t events = (paused ? 0 : LINUX_EPOLLIN) | (count != 0 ? LINUX_EPOLLOUT : 0);
    if (fd >= 0 && events != watched) {
        bedrock_watch_event(fd, LINUX_EPOLL_CTL_MOD, events, CLIPBOARD_KEY);
        watched = events;
    }
}

int clipboard_probe(void) {
    char path[PORT_NODE_SIZE];
    fd = port_node_open(7, LINUX_O_RDWR, path);
    if (fd < 0) {
        return 0;
    }
    /* A native provider can outlive a Bedrock restart on the same port. */
    uint64_t seed[2];
    store_random_id(seed);
    next_id = seed[0] >> 1;
    watched = LINUX_EPOLLIN;
    bedrock_watch_event(fd, LINUX_EPOLL_CTL_ADD, watched, CLIPBOARD_KEY);
    return 1;
}

static struct session* by_peer(uint32_t peer) {
    for (uint32_t i = 0; i < SESSIONS; i++) {
        struct session* s = &sessions[i];
        if (s->id != 0 && !s->closed && s->device == peer) {
            return s;
        }
    }
    return NULL;
}

int clipboard_peer(uint32_t object) {
    return fd >= 0 && by_peer(object) != NULL;
}

int64_t clipboard_open(struct cell* c, const struct sys_slot* slot) {
    if ((slot->c | slot->d | slot->e | slot->f) != 0) {
        return SYS_E_INVALID;
    }
    if (!cell_ram_writable(c, slot->b, sizeof(uint64_t)))
        return SYS_E_BOUNDS;
    struct cap* k = cap_lookup(&c->caps, slot->a, SYS_OBJ_CLIPBOARD);
    if (k == NULL) {
        return SYS_E_INVALID;
    }
    if (fd < 0) {
        return SYS_E_CLOSED;
    }
    struct session* free = NULL;
    for (uint32_t i = 0; i < SESSIONS; i++) {
        struct session* s = &sessions[i];
        if (s->id == 0 && free == NULL) {
            free = s;
        } else if (
            s->id != 0 && !s->closed && s->handle == slot->a && s->owner == c->index
            && s->incarnation == c->incarnation)
        {
            return SYS_E_BUSY;
        }
    }
    if (free == NULL || next_id == UINT64_MAX) {
        return SYS_E_FULL;
    }
    uint32_t rights = k->rights;
    int64_t  result = cell_cap_reserve(c, 2);
    if (result < 0) {
        return result;
    }
    if (!object_create_channel(
            SYS_CHANNEL_DEPTH,
            CHANNEL_BOTH,
            c->charged,
            cell_share(c),
            &free->client,
            &free->device))
    {
        return SYS_E_FULL;
    }
    free->id = ++next_id;
    free->rights = rights;
    if ((rights & SYS_RIGHT_DUPLICATE) == 0) {
        free->owner = c->index;
        free->incarnation = c->incarnation;
        free->handle = slot->a;
    }
    object_hold(free->device, SYS_RIGHT_SEND);
    uint32_t delegate = rights & SYS_RIGHT_DELEGATE;
    int64_t  tx = cell_cap_give(c, free->client, SYS_RIGHT_SEND | delegate);
    int64_t  rx = cell_cap_give(c, free->client, SYS_RIGHT_RECV | delegate);
    if (tx < 0 || rx < 0)
        bedrock_die("bug: reserved clipboard slots were not free");
    uint64_t handle = (uint64_t)rx;
    memcpy(cell_ram_at(c, slot->b), &handle, sizeof handle);
    return tx;
}

static void append(const uint8_t* bytes, uint32_t n) {
    uint32_t at = (head + count) % OUT_SIZE;
    uint32_t first = n < OUT_SIZE - at ? n : OUT_SIZE - at;
    memcpy(out + at, bytes, first);
    memcpy(out, bytes + first, n - first);
    count += n;
}

static void prefix(uint64_t id, uint32_t n) {
    uint16_t length = __builtin_bswap16((uint16_t)(n + sizeof id));
    append((const uint8_t*)&length, sizeof length);
    append((const uint8_t*)&id, sizeof id);
}

static int valid_op(uint8_t op, uint32_t rights) {
    switch (op) {
        case CLIPBOARD_IMPORT:
        case CLIPBOARD_READ:     return (rights & SYS_RIGHT_READ) != 0;
        case CLIPBOARD_BEGIN:
        case CLIPBOARD_FORMAT:
        case CLIPBOARD_DATA:
        case CLIPBOARD_END_DATA:
        case CLIPBOARD_PUBLISH:
        case CLIPBOARD_DONE:     return (rights & SYS_RIGHT_WRITE) != 0;
        case CLIPBOARD_RELEASE:  return 1; /* host checks the offer belongs to this session */
        default:                 return 0;
    }
}

int64_t clipboard_send(
    struct cell* c, const struct sys_slot* slot, uint32_t peer, const uint8_t* bytes) {
    struct session* s = by_peer(peer);
    if (s == NULL || fd < 0) {
        return SYS_E_CLOSED;
    }
    if (slot->c < CLIPBOARD_HEADER || slot->c > CLIPBOARD_PACKET_MAX) {
        return SYS_E_INVALID;
    }
    if (!valid_op(bytes[0], s->rights)) {
        return SYS_E_RIGHTS;
    }
    uint32_t n = (uint32_t)slot->c;
    if (deferred == 0 && PREFIX + n <= OUT_SIZE - count) {
        prefix(s->id, n);
        append(bytes, n);
        interest();
        return 0;
    }
    if ((slot->flags & SYS_MSG_NOW) != 0 || c->pending == SYS_SENDS_PENDING_MAX) {
        return SYS_E_FULL;
    }
    struct message* m = queue_push(
        object_queue(peer), bytes, n, NULL, 0, c->index, c->incarnation, slot->a);
    if (m == NULL) {
        return SYS_E_FULL;
    }
    deferred++;
    return mailbox_pending(c, peer, m, (slot->flags & SYS_MSG_OFFER) != 0);
}

/* Preserve acceptance order across sessions while the Mac is backpressured.
 * At least one full frame fits an empty ring. Any remainder keeps EPOLLOUT
 * armed and the usual channel pending-send bound applies to each sender. */
static void refill(void) {
    for (uint32_t n = 0; n < SYS_CHANNEL_DEPTH && deferred != 0; n++) {
        struct session* first = NULL;
        struct message* m = NULL;
        for (uint32_t i = 0; i < SESSIONS; i++) {
            struct session* s = &sessions[i];
            if (s->id == 0 || s->closed) {
                continue;
            }
            struct message* next = queue_peek(object_queue(s->device));
            if (next != NULL && (m == NULL || next->seq < m->seq)) {
                first = s;
                m = next;
            }
        }
        if (m == NULL) {
            bedrock_die("bug: missing pending clipboard send");
        }
        if (PREFIX + m->size > OUT_SIZE - count) {
            break;
        }
        prefix(first->id, (uint32_t)m->size);
        append(m->payload, (uint32_t)m->size);
        deferred--;
        cell_device_complete(object_queue(first->device), SYS_EVENT_TAKEN);
    }
}

void clipboard_withdraw(void) {
    if (!deferred)
        bedrock_die("bug: no deferred clipboard frame to withdraw");
    deferred--;
    refill();
    interest();
}

static void queue_closes(void) {
    for (uint32_t i = 0; i < SESSIONS && OUT_SIZE - count >= PREFIX; i++) {
        struct session* s = &sessions[i];
        if (s->closed) {
            prefix(s->id, 0);
            memset(s, 0, sizeof *s);
        }
    }
}

static void retire(struct session* s) {
    s->closed = 1;
    struct queue* q = object_queue(s->device);
    while (q->count != 0) { /* Bound: SYS_CHANNEL_DEPTH. */
        deferred--;
        cell_device_complete(q, SYS_EVENT_CLOSED);
    }
    if (object_release(s->device, SYS_RIGHT_SEND) != ENDPOINT_NO_SENDERS) {
        bedrock_die("bug: the clipboard device endpoint has another sender");
    }
    cell_offer(s->client); /* a counted receiver can observe the close */
}

void clipboard_closed(uint32_t endpoint) {
    if (fd < 0) {
        return;
    }
    for (uint32_t i = 0; i < SESSIONS; i++) {
        struct session* s = &sessions[i];
        if (s->id != 0 && !s->closed && s->client == endpoint) {
            retire(s);
            queue_closes();
            clipboard_resume();
            interest();
            return;
        }
    }
}

void clipboard_grant_left(struct cell* c, uint64_t handle) {
    for (uint32_t i = 0; i < SESSIONS; i++) {
        struct session* s = &sessions[i];
        if (s->id != 0 && !s->closed && s->owner == c->index && s->incarnation == c->incarnation
            && s->handle == handle)
        {
            clipboard_closed(s->client);
            return;
        }
    }
}

static struct session* incoming(void) {
    uint64_t id;
    memcpy(&id, in + 2, sizeof id);
    for (uint32_t i = 0; i < SESSIONS; i++) {
        if (id != 0 && sessions[i].id == id && !sessions[i].closed) {
            return &sessions[i];
        }
    }
    return NULL;
}

void clipboard_resume(void) {
    if (!paused) {
        return;
    }
    struct session* s = incoming();
    if (s == NULL || object_queue(s->client)->count < SYS_CHANNEL_DEPTH) {
        paused = 0;
        interest();
    }
}

int clipboard_pending(void) {
    if (fd < 0) {
        return 0;
    }
    for (uint32_t i = 0; i < SESSIONS; i++) {
        if (sessions[i].id != 0) {
            return 1;
        }
    }
    return count != 0;
}

/* Read just the prefix before reserving space in the destination queue. If
 * that queue fills, leave the packet body on the fd until a take re-arms it. */
static int read_in(void) {
    for (uint32_t i = 0; i < 2 * SYS_CHANNEL_DEPTH; i++) {
        struct session* s = used >= PREFIX ? incoming() : NULL;
        if (s != NULL && object_queue(s->client)->count == SYS_CHANNEL_DEPTH) {
            paused = 1;
            break;
        }
        int64_t n = linux_read(fd, in + used, need - used);
        /* As on the other virtio-console ports, an EPOLLIN-only wake can
         * yield zero bytes mid-frame. Keep the prefix and retry on the next
         * wake. EPOLLHUP or EPOLLERR retires the session in clipboard_ready. */
        if (n == 0 || n == -LINUX_EAGAIN || n == -LINUX_EINTR) {
            break;
        }
        if (n < 0) {
            return 0;
        }
        used += (uint32_t)n;
        if (used != need) {
            continue;
        }
        if (used == PREFIX) {
            need = 2u + ((uint32_t)in[0] << 8) + in[1];
            if (need < PREFIX + CLIPBOARD_HEADER || need > sizeof in) {
                return 0;
            }
            continue;
        }
        uint32_t packet = used - PREFIX;
        used = 0;
        need = PREFIX;
        if (s != NULL) {
            if (queue_push(object_queue(s->client), in + PREFIX, packet, NULL, 0, UINT32_MAX, 0, 0)
                == NULL)
            {
                bedrock_die("bug: clipboard queue filled under lock");
            }
            cell_offer(s->client);
        }
    }
    return 1;
}

static int flush(void) {
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH && count != 0; i++) {
        uint32_t n = count < OUT_SIZE - head ? count : OUT_SIZE - head;
        int64_t  wrote = linux_write(fd, out + head, n);
        if (wrote == -LINUX_EAGAIN || wrote == -LINUX_EINTR) {
            break;
        }
        if (wrote <= 0) {
            return 0;
        }
        head = (head + (uint32_t)wrote) % OUT_SIZE;
        count -= (uint32_t)wrote;
        queue_closes();
        refill();
    }
    return 1;
}

int clipboard_ready(uint64_t key, uint32_t events) {
    if (key != CLIPBOARD_KEY) {
        return 0;
    }
    bedrock_lock();
    if (fd >= 0
        && ((events & ~(LINUX_EPOLLIN | LINUX_EPOLLOUT)) != 0
            || ((events & LINUX_EPOLLIN) != 0 && !paused && !read_in())
            || ((events & LINUX_EPOLLOUT) != 0 && !flush())))
    {
        if (linux_close(fd) < 0) {
            bedrock_die("clipboard: close failed");
        }
        fd = -1;
        for (uint32_t i = 0; i < SESSIONS; i++) {
            if (sessions[i].id != 0 && !sessions[i].closed) {
                retire(&sessions[i]);
            }
        }
    }
    interest();
    bedrock_unlock();
    return 1;
}
