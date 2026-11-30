/* One or two scoped pulls on an explicitly paired link. KVTS compares immutable inventory
 * keys. The owner streams and admits each missing archive record before the
 * receiver acknowledges it. The inventory is rebuilt on each connection. */
#include "cell/cell.h"

enum { GROUPS = 1024, PART = 1024, KEY = 40 };
struct frame {
    int64_t op, index, offset, size;
    uint8_t digest[32], data[PART];
};
struct item {
    uint8_t key[KEY]; /* unsigned serial, big endian, then SHA-256(record) */
    int64_t slot, size;
};
static struct item items[GROUPS];
static uint8_t     wants[GROUPS][KEY];
static uint32_t    entries, missing;
static struct kv   kv;
static struct kvt  tree;
static uint8_t     pages[KV_BLOCK_SIZE] __attribute__((aligned(KV_PAGE_SIZE)));
static union {
    struct kvts_pull  pull;
    struct kvts_serve serve;
} session;
static uint8_t      wire[KVTS_FRAME_MAX], pending[SYS_MSG_MAX * 2];
static uint32_t     pos, buffered;
static int64_t      port, owner;
static struct frame msg;

static void refused(void) {
    cell_write("fspeer: refused\n", 16);
    cell_exit(1);
}

static const struct sys_event* message(int64_t endpoint) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_CLOSED && (int64_t)e->endpoint == endpoint)
            refused();
        if (e->kind == SYS_EVENT_MESSAGE) {
            if ((int64_t)e->endpoint == endpoint)
                return e;
            /* One early request can arrive while the owner is listing. */
            if (pos) {
                memmove(pending, pending + pos, buffered - pos);
                buffered -= pos;
                pos = 0;
            }
            if ((int64_t)e->endpoint != port || !e->size || e->ncaps
                || e->size > sizeof pending - buffered)
                refused();
            memcpy(pending + buffered, e->payload, e->size);
            buffered += e->size;
        }
        cell_event_done();
    }
}

static int exchange(void) {
    cell_msg_recv(owner, 1);
    if (cell_msg_send(owner, &msg, sizeof msg, NULL, 0, 0) < 0)
        refused();
    const struct sys_event* e = message(owner);
    if (e->size != sizeof msg || e->ncaps)
        refused();
    memcpy(&msg, e->payload, sizeof msg);
    cell_event_done();
    return msg.op == 0;
}

static void local(void) {
    if (!exchange())
        refused();
}

/* Raw control bytes survive truncation anywhere in the byte stream. Even a
 * dangling escape from the old connection cannot hide a new boot. */
enum { RESTART = 253, READY = 254, ESC = 255 };
/* Nibbles of the local mount epoch cannot be mistaken for stream controls. */
static uint8_t boot_id[32], control_ids[64];

static void send_raw(const uint8_t* bytes, uint32_t n) {
    if (cell_msg_send(port, bytes, n, NULL, 0, 0) < 0)
        refused();
}

static void signal_peer(uint8_t kind) {
    uint8_t signal[1 + sizeof control_ids] = { kind };
    memcpy(signal + 1, boot_id, sizeof boot_id);
    if (kind == READY)
        memcpy(signal + 1 + sizeof boot_id, control_ids, sizeof boot_id);
    send_raw(signal, 1 + (kind == READY ? sizeof control_ids : sizeof boot_id));
}

static void send_bytes(const void* data, uint32_t n) {
    const uint8_t* bytes = data;
    uint8_t        packet[SYS_MSG_MAX];
    while (n) {
        uint32_t used = 0;
        while (n && used < sizeof packet - 1) {
            uint8_t c = *bytes++;
            n--;
            if (c >= RESTART) {
                packet[used++] = ESC;
                c -= RESTART;
            }
            packet[used++] = c;
        }
        send_raw(packet, used);
    }
}

static uint8_t raw_byte(void) {
    if (pos == buffered) {
        cell_msg_recv(port, 1);
        const struct sys_event* e = message(port);
        if (!e->size || e->ncaps)
            refused();
        memcpy(pending, e->payload, e->size);
        pos = 0;
        buffered = e->size;
        cell_event_done();
    }
    return pending[pos++];
}

/* A reboot can truncate a control as well as an escaped data byte. */
static uint8_t wire_byte(void) {
    uint8_t c = raw_byte();
    while (c == RESTART || c == READY) {
        uint32_t n = c == READY ? sizeof control_ids : sizeof boot_id;
        uint32_t i = 0;
        for (; i < n; i++) {
            uint8_t digit = raw_byte();
            if (digit == RESTART || digit == READY) {
                c = digit;
                break;
            }
            if (digit > 15)
                refused();
            control_ids[i] = digit;
        }
        if (i == n)
            break;
    }
    return c;
}

/* Discard the previous stream until a peer echoes this mount's epoch.
 * Return its epoch in turn in case its initial RESTART was lost. */
static void connect_peer(void) {
    signal_peer(RESTART);
    for (;;) {
        uint8_t c = wire_byte();
        if (c == RESTART)
            signal_peer(READY);
        if (c == READY && !memcmp(control_ids + sizeof boot_id, boot_id, sizeof boot_id)) {
            signal_peer(READY);
            return;
        }
    }
}

/* A fresh peer takes both ends back to their first configured grant. */
static int read_bytes(void* out, uint32_t n) {
    uint8_t* dest = out;
    int      escaped = 0;
    while (n) {
        uint8_t c = wire_byte();
        if (c == RESTART) {
            signal_peer(READY);
            return 0;
        }
        if (c == READY)
            continue;
        if (escaped) {
            if (c > ESC - RESTART)
                refused();
            c += RESTART;
            escaped = 0;
        } else if (c == ESC) {
            escaped = 1;
            continue;
        }
        *dest++ = c;
        n--;
    }
    return 1;
}

static uint32_t read_frame(void) {
    uint32_t size;
    if (!read_bytes(&size, sizeof size))
        return 0;
    if (size < 8 || size > sizeof wire)
        refused();
    memcpy(wire, &size, 4);
    return read_bytes(wire + 4, size - 4) ? size : 0;
}

static void inventory(uint32_t pass) {
    entries = missing = 0;
    memset(pages, 0, sizeof pages);
    msg = (struct frame){ .op = 0, .index = pass };
    local(); /* the owner binds the inventory to its filesystem, author and scope */
    for (uint32_t i = 0; i < sizeof boot_id / 2; i++) {
        boot_id[2 * i] = msg.data[i] >> 4;
        boot_id[2 * i + 1] = msg.data[i] & 15;
    }
    cell_assert(kv_open(&kv, pages, 1, 1, 1, 0) == 0);
    kvt_attach(&tree, &kv);
    cell_assert(kvt_init(&tree, 0, msg.digest, 1, KVT_BRANCH_FACTOR) == 0);
    int64_t w = kvt_begin_write(&tree, 0, 1);
    cell_assert(w >= 0);
    int64_t slot = 0;
    for (;;) {
        msg = (struct frame){ .op = 1, .index = slot };
        local();
        if (msg.index == -1)
            break;
        if (entries == GROUPS || msg.index < 1 || msg.index > GROUPS || msg.offset < slot)
            refused();
        struct item* item = &items[entries++];
        item->slot = msg.offset;
        item->size = msg.size;
        uint64_t seq = __builtin_bswap64((uint64_t)msg.index);
        memcpy(item->key, &seq, sizeof seq);
        memcpy(item->key + 8, msg.digest, 32);
        if (kvt_put_clocked(&tree, w, item->key, KEY, NULL, 0, 1, 0) < 0)
            refused();
        slot = msg.offset + 1;
    }
    if (kvt_commit(&tree, w) < 0)
        refused();
}

static int compare(int pulling) {
    if (pulling) {
        struct kvts_pull* p = &session.pull;
        cell_assert(kvts_pull_begin_collect(p, &tree, 0, 1, 1) == 0);
        for (;;) {
            uint32_t n = kvts_pull_out(p, wire, sizeof wire);
            if (n)
                send_bytes(wire, n);
            int64_t s = kvts_pull_status(p);
            if (s == KVTS_LEAF) {
                if (missing == GROUPS || p->leaf.key_len != KEY || p->leaf.value_len
                    || p->leaf.tombstone || p->leaf.clock != 1)
                    refused();
                memcpy(wants[missing++], p->leaf.key, KEY);
                if (kvts_pull_resume(p) < 0)
                    refused();
            } else if (s == KVTS_WORKING) {
                n = read_frame();
                if (!n)
                    return 0;
                (void)kvts_pull_in(p, wire, n); /* drain any ERROR before ending */
            } else
                break;
        }
        if (kvts_pull_finish(p) < 0)
            refused();
    } else {
        struct kvts_serve* s = &session.serve;
        cell_assert(kvts_serve_begin(s, &tree, 0) == 0);
        for (;;) {
            uint32_t n;
            while ((n = kvts_serve_out(s, wire, sizeof wire)) != 0)
                send_bytes(wire, n);
            if (kvts_serve_status(s) != KVTS_WORKING)
                break;
            n = read_frame();
            if (!n)
                return 0;
            (void)kvts_serve_in(s, wire, n); /* send REFUSED or ERROR on the next turn */
        }
        if (kvts_serve_end(s) < 0)
            refused();
    }
    return 1;
}

static int take(const uint8_t key[KEY]) {
    uint64_t seq;
    uint32_t size;
    memcpy(&seq, key, sizeof seq);
    send_bytes(key, KEY);
    if (!read_bytes(&size, 4))
        return 0;
    msg = (struct frame){ .op = 3, .index = (int64_t)__builtin_bswap64(seq), .size = size };
    memcpy(msg.digest, key + 8, 32);
    local();
    for (uint32_t off = 0; off < size;) {
        uint32_t n = size - off < PART ? size - off : PART;
        msg = (struct frame){ .op = 4, .offset = off, .size = n };
        if (!read_bytes(msg.data, n))
            return 0;
        local();
        off += n;
        if (off == size) {
            msg = (struct frame){ .op = 5 };
            if (!exchange()) { /* the owner declined publication */
                send_bytes("N", 1);
                refused();
            }
        }
        send_bytes("A", 1);
    }
    return 1;
}

static int offer(const struct item* item) {
    uint32_t size = (uint32_t)item->size;
    send_bytes(&size, 4);
    for (uint32_t off = 0; off < size;) {
        msg = (struct frame){ .op = 2, .index = item->slot, .offset = off };
        local();
        if (msg.size < 1 || msg.size > PART || (uint64_t)msg.size > size - off)
            refused();
        send_bytes(msg.data, (uint32_t)msg.size);
        off += (uint32_t)msg.size;
        uint8_t ack;
        if (!read_bytes(&ack, 1))
            return 0;
        if (ack != 'A')
            refused();
    }
    return 1;
}

static int transfer(int pulling) {
    cell_write("fspeer: inventory ready\n", 24);
    if (!compare(pulling))
        return 0;
    uint8_t end[KEY] = { 0 };
    if (pulling) {
        for (uint32_t i = 0; i < missing; i++)
            if (!take(wants[i]))
                return 0;
        send_bytes(end, KEY);
        uint8_t ack;
        if (!read_bytes(&ack, 1))
            return 0;
        if (ack != 'E')
            refused();
    } else {
        for (uint32_t i = 0;; i++) {
            uint8_t key[KEY];
            if (!read_bytes(key, KEY))
                return 0;
            if (!memcmp(key, end, KEY))
                break;
            uint32_t j = 0;
            while (j < entries && memcmp(items[j].key, key, KEY))
                j++;
            if (j == entries || i >= GROUPS)
                refused();
            if (!offer(&items[j]))
                return 0;
        }
        send_bytes("E", 1);
    }
    return 1;
}

void cell_main(const struct sys_boot_info* boot) {
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    const struct sys_event* e = message((int64_t)boot->boot_cap);
    int64_t                 directions[2];
    if (e->size != sizeof directions || e->ncaps != 2)
        refused();
    memcpy(directions, e->payload, sizeof directions);
    if ((directions[0] != 0 && directions[0] != 1)
        || (directions[1] != -1 && directions[1] != 1 - directions[0]))
        refused();
    port = (int64_t)e->caps[0];
    owner = (int64_t)e->caps[1];
    cell_event_done();
    inventory(0);
    connect_peer();
    for (;;) {
        if (transfer((int)directions[0])) {
            if (directions[1] < 0)
                break;
            inventory(1);
            if (transfer((int)directions[1]))
                break;
        }
        cell_write("fspeer: peer restarted\n", 23);
        inventory(0);
    }
    cell_write("fspeer: sync complete\n", 22);
}
