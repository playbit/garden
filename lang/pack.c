/* Peer frames contain no transport state. Each side can offer while fetching.
 * Only an explicit local fetch can start a receive. */
#include <string.h>
#include "lang/graph_in.h"
#include "lang/share.h"

_Static_assert((SHARE_OBJECTS + 7) / 8 <= SHARE_FRAME - SHARE_HEADER, "one v2 WANT");

static int send_frame(
    struct share_peer* p, enum share_type type, uint64_t id, const uint8_t* body, uint32_t len) {
    uint8_t frame[SHARE_FRAME] = { 2, (uint8_t)type };
    put64(frame + 2, id);
    if (len)
        memcpy(frame + SHARE_HEADER, body, len);
    return p->send(p->arg, frame, SHARE_HEADER + len);
}

int share_fetch(struct share_peer* p, uint64_t id, const uint8_t root[32]) {
    if (!id)
        return 0;
    p->fetching = id;
    p->receive.assets.count = 0;
    p->receive.count = p->receive.bytes = p->total = p->used = p->next = 0;
    p->objects = p->bytes = 0;
    memcpy(p->root, root, 32);
    if (!send_frame(p, SHARE_GET, id, root, 32)) {
        p->fetching = 0;
        return 0;
    }
    return 1;
}

static int offer(struct share_peer* p, uint64_t id, const uint8_t root[32]) {
    struct graph* g = p->g;
    char          name[DEF_STR_MAX];
    p->offering = 0;
    int ok = graph_begin(g) && share_pinned(g, root, SHARE_PUBLISHED)
          && share_snapshot(g, root, &p->offer, name) == SHARE_OK;
    graph_end(g, 0);
    if (ok) {
        uint32_t            bytes = p->offer.count * sizeof(struct share_entry);
        struct share_entry* entries = p->reserve(p->arg, SHARE_OUTGOING, bytes);
        if (entries)
            memcpy(entries, p->offer.entries, bytes);
        p->offer.entries = entries;
        ok = entries != NULL;
    }
    if (!ok)
        return send_frame(p, SHARE_REFUSED, id, NULL, 0);
    p->offering = id;
    for (uint32_t i = 0; i < p->offer.assets.count;) {
        uint8_t  body[SHARE_BATCH * 32];
        uint32_t n = 0;
        do {
            memcpy(body + n, p->offer.assets.entries[i++].id, 32);
            n += 32;
        } while (n < sizeof body && i < p->offer.assets.count);
        if (!send_frame(p, SHARE_ASSETS, id, body, n))
            return 0;
    }
    for (uint32_t i = 0; i < p->offer.count;) {
        uint8_t body[8 + SHARE_BATCH * 36];
        put32(body, p->offer.count);
        put32(body + 4, i);
        uint32_t len = 8;
        do {
            const struct share_entry* e = &p->offer.entries[i++];
            memcpy(body + len, e->hash, 32);
            put32(body + len + 32, e->size);
            len += 36;
        } while (len < sizeof body && i < p->offer.count);
        if (!send_frame(p, SHARE_OFFER, id, body, len))
            return 0;
    }
    return 1;
}

static int selection(struct share_peer* p) {
    struct graph* g = p->g;
    int           ok = graph_begin(g);
    uint32_t      largest = 0;
    memset(p->missing, 0, (p->total + 7) / 8);
    for (uint32_t i = 0; ok && i < p->total; i++) {
        const uint8_t*            bytes;
        const struct share_entry* e = &p->receive.entries[i];
        int                       n = share_lookup(g, e->hash, &bytes);
        if (!n) {
            p->missing[i / 8] |= (uint8_t)(1u << (i % 8));
            if (e->size > largest)
                largest = e->size;
        } else
            ok = n > 0 && (uint32_t)n == e->size;
    }
    graph_end(g, 0);
    if (!ok || !share_pending(g, &p->receive))
        return 0;
    if (largest) {
        p->object = p->reserve(p->arg, SHARE_RECORD, 4 + largest);
        if (!p->object)
            return 0;
    }
    return send_frame(p, SHARE_WANT, p->fetching, p->missing, (p->total + 7) / 8);
}

static int assets(struct share_peer* p, const uint8_t* b, uint32_t len) {
    struct share_assets* a = &p->receive.assets;
    if (p->total || !len || len % 32 || len > SHARE_BATCH * 32 || len / 32 > BLOBS_MAX - a->count)
        return 0;
    for (uint32_t i = 0; i < len; i += 32) {
        if (a->count && memcmp(a->entries[a->count - 1].id, b + i, 32) >= 0)
            return 0;
        memcpy(a->entries[a->count++].id, b + i, 32);
    }
    return 1;
}

static int inventory(struct share_peer* p, const uint8_t* b, uint32_t len) {
    if (len < 44 || (len - 8) % 36 || len > 8 + SHARE_BATCH * 36)
        return 0;
    uint32_t                total = get32(b), at = get32(b + 4);
    uint32_t                count = (len - 8) / 36;
    struct share_inventory* inv = &p->receive;
    if (total > SHARE_OBJECTS) {
        out_printf(p->g->err, "source: peer offers %u objects, limit %u\n", total, SHARE_OBJECTS);
        return 0;
    }
    if (!total || at != inv->count || at >= total || count > total - at
        || (at && total != p->total))
        return 0;
    if (!at) {
        inv->entries = p->reserve(p->arg, SHARE_INCOMING, total * sizeof(struct share_entry));
        if (!inv->entries)
            return 0;
    }
    p->total = total;
    b += 8;
    for (uint32_t i = 0; i < count; i++, b += 36) {
        uint32_t size = get32(b + 32);
        if (size < 2 || size > KVT_VALUE_MAX) {
            out_printf(
                p->g->err,
                "source: peer object size %u outside 2..%u bytes\n",
                size,
                KVT_VALUE_MAX);
            return 0;
        }
        if (size > SHARE_BYTES - inv->bytes) {
            out_printf(
                p->g->err,
                "source: offer exceeds %u encoded bytes at object %u\n",
                SHARE_BYTES,
                inv->count + 1);
            return 0;
        }
        if (!inv->count && memcmp(p->root, b, 32))
            return 0;
        struct share_entry* e = &inv->entries[inv->count++];
        memcpy(e->hash, b, 32);
        e->size = size;
        inv->bytes += size;
    }
    return inv->count < total || selection(p);
}

static int selected(const uint8_t* bits, uint32_t index) {
    return bits[index / 8] & (1u << (index % 8));
}

static int pack(struct share_peer* p, const uint8_t* bits, uint32_t len) {
    uint32_t count = p->offer.count;
    if (len != (count + 7) / 8 || (count % 8 && bits[len - 1] >> (count % 8)))
        return 0;
    struct graph* g = p->g;
    uint8_t       body[SHARE_FRAME - SHARE_HEADER];
    uint32_t      fill = 0, records = 0;
    /* Publication may have been withdrawn since OFFER. Retain the id so
     * the in-flight WANT receives a terminal reply on a healthy link. */
    int ok = graph_begin(g) && share_pinned(g, p->offer.entries[0].hash, SHARE_PUBLISHED);
    if (!ok) {
        graph_end(g, 0);
        return send_frame(p, SHARE_REFUSED, p->offering, NULL, 0);
    }
    for (uint32_t i = 0; ok && i < count; i++) {
        if (!selected(bits, i))
            continue;
        const struct share_entry* e = &p->offer.entries[i];
        const uint8_t*            data;
        if (share_lookup(g, e->hash, &data) != (int)e->size) {
            ok = 0;
            break;
        }
        uint8_t header[4];
        put32(header, e->size);
        for (uint32_t off = 0; ok && off < 4 + e->size;) {
            const uint8_t* src = off < 4 ? header + off : data + (off - 4);
            uint32_t       n = off < 4 ? 4 - off : 4 + e->size - off;
            if (n > sizeof body - fill)
                n = sizeof body - fill;
            memcpy(body + fill, src, n);
            off += n;
            fill += n;
            /* A tiny program should make progress even before its final
             * frame. Fill frames on larger transfers: each can cost a SYNC. */
            if (off == 4 + e->size)
                records++;
            if (fill == sizeof body || (count <= SHARE_BATCH && records == 4)) {
                ok = send_frame(p, SHARE_PACK, p->offering, body, fill);
                fill = records = 0;
            }
        }
    }
    graph_end(g, 0);
    if (ok && fill)
        ok = send_frame(p, SHARE_PACK, p->offering, body, fill);
    return ok && send_frame(p, SHARE_END, p->offering, NULL, 0);
}

static int unpack(struct share_peer* p, const uint8_t* bytes, uint32_t len) {
    if (!len || !p->total || p->total != p->receive.count)
        return 0;
    while (len) {
        while (p->next < p->total && !selected(p->missing, p->next))
            p->next++;
        if (p->next == p->total)
            return 0;
        const struct share_entry* e = &p->receive.entries[p->next];
        uint32_t                  n = 4 + e->size - p->used;
        if (n > len)
            n = len;
        memcpy(p->object + p->used, bytes, n);
        bytes += n;
        len -= n;
        p->used += n;
        if (p->used >= 4 && get32(p->object) != e->size)
            return 0;
        if (p->used == 4 + e->size) {
            if (!share_cache(p->g, e->hash, p->object + 4, e->size))
                return 0;
            p->objects++;
            p->bytes += e->size;
            p->next++;
            p->used = 0;
        }
    }
    return 1;
}

enum share_frame_result share_frame(struct share_peer* p, const uint8_t* frame, uint32_t size) {
    if (size < SHARE_HEADER) {
        p->fetching = p->offering = 0;
        return SHARE_INVALID;
    }
    uint64_t id = get64(frame + 2);
    if (!id || size > SHARE_FRAME || frame[0] != 2 || frame[1] < SHARE_GET
        || frame[1] > SHARE_ASSETS)
    {
        if (p->fetching == id)
            p->fetching = 0;
        if (p->offering == id)
            p->offering = 0;
        return SHARE_INVALID;
    }
    const uint8_t* b = frame + SHARE_HEADER;
    uint32_t       len = size - SHARE_HEADER;
    switch (frame[1]) {
        case SHARE_GET:
            if (len == 32 && offer(p, id, b))
                return SHARE_HANDLED;
            if (id == p->offering)
                p->offering = 0;
            return SHARE_INVALID;
        case SHARE_WANT: {
            if (p->offering != id)
                return SHARE_HANDLED;
            int ok = pack(p, b, len);
            p->offering = 0;
            return ok ? SHARE_HANDLED : SHARE_INVALID;
        }
        case SHARE_ASSETS:
        case SHARE_OFFER:
        case SHARE_PACK:
        case SHARE_END:
        case SHARE_REFUSED: break;
        default:            return SHARE_INVALID;
    }
    if (p->fetching != id)
        return SHARE_HANDLED; /* stale bytes from a previous link */
    int ok = 0;
    switch (frame[1]) {
        case SHARE_REFUSED: p->fetching = 0; return len == 0 ? SHARE_HANDLED : SHARE_INVALID;
        case SHARE_ASSETS:  ok = assets(p, b, len); break;
        case SHARE_OFFER:   ok = inventory(p, b, len); break;
        case SHARE_PACK:    ok = unpack(p, b, len); break;
        case SHARE_END:
            while (p->next < p->total && !selected(p->missing, p->next))
                p->next++;
            ok = !len && p->total && p->receive.count == p->total && !p->used && p->next == p->total
              && share_install_received(p);
            p->fetching = 0;
            break;
    }
    if (!ok)
        p->fetching = 0;
    return ok ? SHARE_RECEIVED : SHARE_INVALID;
}

uint32_t share_encode(const uint8_t* frame, uint32_t size, uint8_t wire[SHARE_WIRE_MAX]) {
    if (size < SHARE_HEADER || size > SHARE_FRAME)
        return 0;
    uint32_t n = 0;
    wire[n++] = 0xc0;
    for (uint32_t i = 0; i < size + 2; i++) {
        uint8_t b = i == 0 ? (uint8_t)size : i == 1 ? (uint8_t)(size >> 8) : frame[i - 2];
        if (b == 0xc0 || b == 0xdb) {
            wire[n++] = 0xdb;
            b = b == 0xc0 ? 0xdc : 0xdd;
        }
        wire[n++] = b;
    }
    wire[n++] = 0xc0;
    return n;
}

void share_feed(
    struct share_stream* s, const uint8_t* bytes, uint32_t len, share_send frame, void* arg) {
    for (uint32_t i = 0; i < len; i++) {
        uint8_t b = bytes[i];
        if (b == 0xc0) {
            if (s->started && !s->bad && !s->escape && s->used >= 2 + SHARE_HEADER
                && s->used - 2 == ((uint32_t)s->bytes[0] | (uint32_t)s->bytes[1] << 8))
                frame(arg, s->bytes + 2, s->used - 2);
            s->started = 1;
            s->used = s->bad = s->escape = 0;
        } else if (s->started && !s->bad) {
            if (s->escape) {
                s->escape = 0;
                if (b == 0xdc)
                    b = 0xc0;
                else if (b == 0xdd)
                    b = 0xdb;
                else
                    s->bad = 1;
            } else if (b == 0xdb) {
                s->escape = 1;
                continue;
            }
            if (s->used == sizeof s->bytes)
                s->bad = 1;
            else
                s->bytes[s->used++] = b;
        }
    }
}
