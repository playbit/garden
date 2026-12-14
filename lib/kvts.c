/* lib/kvts.c: sync (lib/kvts.h, docs/kvts.md). The puller asks for the
 * sender's root, then for the members of every node whose hash and extent
 * it cannot match with its own, level by level, depth first, one request
 * at a time; leaves it receives are decided against its own by last
 * writer wins and written with their clocks. The server answers from one
 * read snapshot, a frame at a time, waiting for NEXT between the frames of
 * one stream. Both are fed bytes and asked for bytes; neither does I/O.
 * Every byte a peer sends is checked before it is used. */
#include "lib/kvts.h"

#include <stddef.h>

void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memmove(void* dst, const void* src, size_t n);
void* memset(void* dst, int c, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

#define PULL_SIZE 52 /* version 2, bf 1, empty 1, fingerprint 8, root 32, clock 8 */
#define ROOT_SIZE 80 /* status 1, levels 1, bf 1, zero 5, root 32, clock 8, key 32 */
#define STEPS_MAX ((uint64_t)KV_PAGES_MAX * 408)

static void require(int ok, const char* what) {
    if (!ok) {
        kv_host_fail(what);
    }
}

/* ---- Bytes ------------------------------------------------------------------- */

static void put_u16(uint8_t* p, uint16_t v) {
    p[0] = (uint8_t)v;
    p[1] = (uint8_t)(v >> 8);
}

static void put_u32(uint8_t* p, uint32_t v) {
    for (uint32_t i = 0; i < 4; i++) {
        p[i] = (uint8_t)(v >> (8 * i));
    }
}

static uint16_t get_u16(const uint8_t* p) {
    return (uint16_t)(p[0] | (p[1] << 8));
}

static uint32_t get_u32(const uint8_t* p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static void clock_store(uint8_t out[8], uint64_t c) {
    for (uint32_t i = 0; i < 8; i++) {
        out[i] = (uint8_t)(c >> (56 - 8 * i));
    }
}

static uint64_t clock_load(const uint8_t in[8]) {
    uint64_t c = 0;
    for (uint32_t i = 0; i < 8; i++) {
        c = (c << 8) | in[i];
    }
    return c;
}

static int ukey_cmp(const uint8_t* a, uint32_t alen, const uint8_t* b, uint32_t blen) {
    uint32_t n = alen < blen ? alen : blen;
    int      c = n == 0 ? 0 : memcmp(a, b, n);
    if (c != 0) {
        return c;
    }
    return alen < blen ? -1 : alen > blen ? 1 : 0;
}

static void ukey_set(struct kvt_key* k, const uint8_t* b, uint32_t len) {
    require(len <= KVT_KEY_MAX, "kvts: a key too long");
    k->len = len;
    k->none = 0;
    if (len != 0) {
        memcpy(k->b, b, len);
    }
}

static void ukey_none(struct kvt_key* k) {
    k->len = 0;
    k->none = 1;
}

/* Whether (key, len) is below the bound, which none never is. */
static int below(const uint8_t* key, uint32_t len, const struct kvt_key* bound) {
    return bound->none || ukey_cmp(key, len, bound->b, bound->len) < 0;
}

/* The first 8 bytes of SHA-256 of a hash key: what PULL carries. */
static void fingerprint(const uint8_t hash_key[SHA256_SIZE], uint8_t out[8]) {
    uint8_t h[SHA256_SIZE];
    sha256(hash_key, SHA256_SIZE, h);
    memcpy(out, h, 8);
}

/* ---- Frames in and out ---------------------------------------------------------- */

/* A frame of type begun in out: the payload's start. */
static uint8_t* frame_begin(struct kvts_io* io, uint16_t type) {
    require(io->out_len == 0, "kvts: a frame begun over one not sent");
    memset(io->out, 0, KVTS_HEADER);
    put_u16(io->out + 4, type);
    io->out_len = KVTS_HEADER;
    io->out_pos = 0;
    return io->out + KVTS_HEADER;
}

static void frame_end(struct kvts_io* io, uint32_t payload_len, uint16_t flags) {
    io->out_len = KVTS_HEADER + payload_len;
    require(io->out_len <= KVTS_FRAME_MAX, "kvts: a frame over the maximum");
    put_u32(io->out, io->out_len);
    put_u16(io->out + 6, flags);
    io->frames_out++;
}

/* ERROR with a reason: the session is over, so it goes over anything pending. */
static void frame_error(struct kvts_io* io, uint16_t reason) {
    io->out_len = 0;
    uint8_t* p = frame_begin(io, KVTS_ERROR);
    put_u16(p, reason);
    frame_end(io, 2, 0);
}

static uint32_t io_out(struct kvts_io* io, uint8_t* buf, uint32_t cap) {
    uint32_t left = io->out_len - io->out_pos;
    uint32_t n = left < cap ? left : cap;
    if (n != 0) {
        memcpy(buf, io->out + io->out_pos, n);
        io->out_pos += n;
        io->bytes_out += n;
    }
    if (io->out_pos == io->out_len) {
        io->out_len = 0;
        io->out_pos = 0;
    }
    return n;
}

/* Whether a whole frame is in: its size at *size. KVTS_E_FRAME for a size
 * the format does not allow. */
static int64_t io_whole(const struct kvts_io* io, uint32_t* size) {
    if (io->in_len < 4) {
        return 0;
    }
    *size = get_u32(io->in);
    if (*size < KVTS_HEADER || *size > KVTS_FRAME_MAX) {
        return KVTS_E_FRAME;
    }
    return io->in_len >= *size;
}

/* The frame at the front of in removed. */
static void io_consume(struct kvts_io* io, uint32_t size) {
    uint32_t rest = io->in_len - size;
    memmove(io->in, io->in + size, rest);
    io->in_len = rest;
    io->frames_in++;
}

/* ---- The server (docs/kvts.md 4) ------------------------------------------------- */

static void serve_fail(struct kvts_serve* s, int64_t error, uint16_t reason) {
    if (s->state == KVTS_WORKING) {
        s->state = (uint32_t)-error;
        s->error = error;
        frame_error(&s->io, reason);
    }
}

int64_t kvts_serve_begin(struct kvts_serve* s, struct kvt* t, uint32_t root) {
    if (s == NULL || t == NULL) {
        return KV_E_INVALID;
    }
    memset(s, 0, offsetof(struct kvts_serve, io));
    memset(
        &s->io.in_len,
        0,
        sizeof s->io - offsetof(struct kvts_io, in_len)); /* the counters, not the buffers */
    s->t = t;
    s->root = root;
    s->reader = kv_begin_read(t->s, root);
    if (s->reader < 0) {
        return s->reader;
    }
    int64_t r = kvt_info(t, s->reader, &s->info);
    if (r < 0) {
        kv_end_read(t->s, s->reader);
        return r;
    }
    s->state = KVTS_WORKING;
    return 0;
}

/* ROOT: the answer to PULL. */
static void serve_root(struct kvts_serve* s, uint8_t status) {
    uint8_t* p = frame_begin(&s->io, KVTS_ROOT);
    memset(p, 0, ROOT_SIZE);
    p[0] = status;
    p[1] = (uint8_t)s->info.levels;
    p[2] = s->info.meta.branch_factor;
    memcpy(p + 8, s->info.root_hash, SHA256_SIZE);
    clock_store(p + 40, s->info.meta.clock);
    memcpy(p + 48, s->info.meta.hash_key, SHA256_SIZE);
    frame_end(&s->io, ROOT_SIZE, 0);
}

static void serve_pull(struct kvts_serve* s, const uint8_t* p, uint32_t len) {
    if (len != PULL_SIZE || get_u16(p) != KVTS_VERSION) {
        serve_root(s, KVTS_REFUSED);
        serve_fail(s, KVTS_E_KEY, (uint16_t)-KVTS_E_KEY);
        return;
    }
    uint8_t fp[8];
    uint8_t none[8] = { 0 };
    fingerprint(s->info.meta.hash_key, fp);
    int no_tree = memcmp(p + 4, none, 8) == 0 && p[3] != 0;
    if (!no_tree && (memcmp(p + 4, fp, 8) != 0 || p[2] != s->info.meta.branch_factor)) {
        s->io.out_len = 0;
        serve_root(s, KVTS_REFUSED);
        s->state = (uint32_t)-KVTS_E_KEY;
        s->error = KVTS_E_KEY;
        return;
    }
    if (memcmp(p + 12, s->info.root_hash, SHA256_SIZE) == 0) {
        serve_root(s, KVTS_SAME); /* the same entries, or both empty */
        return;
    }
    if (p[3] != 0) { /* an empty puller: every leaf follows */
        serve_root(s, KVTS_SNAPSHOT);
        struct kvts_stream* st = &s->st[s->depth++];
        memset(st, 0, sizeof *st);
        st->snapshot = 1;
        ukey_none(&st->end);
        ukey_set(&st->at, NULL, 0);
        return;
    }
    serve_root(s, KVTS_DIFFERS);
}

/* The chunk of the node (level, key) set up to stream: its members are the
 * nodes one level down from key to the next node at level. */
static void serve_nodes(struct kvts_serve* s, const uint8_t* p, uint32_t len) {
    if (len < 4 || p[1] != 0 || get_u16(p + 2) != len - 4 || len - 4 > KVT_KEY_MAX) {
        serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME);
        return;
    }
    uint8_t  level = p[0];
    uint32_t klen = len - 4;
    /* inside a stream only while that stream waits for NEXT: the puller
     * descends into a member it has; never deeper than the levels */
    if (level < 1 || level > s->info.levels || s->depth > KVT_LEVELS_MAX
        || (s->depth > 0 && !s->st[s->depth - 1].waiting))
    {
        serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME);
        return;
    }
    uint8_t        key[KV_KEY_MAX];
    const uint8_t* v;
    key[0] = level;
    memcpy(key + 1, p + 4, klen);
    if (kv_get(s->t->s, s->reader, key, klen + 1, &v) != SHA256_SIZE) {
        serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME); /* no such node */
        return;
    }
    struct kv_cursor    c;
    struct kvts_stream* st = &s->st[s->depth++];
    memset(st, 0, sizeof *st);
    ukey_none(&st->end);
    if (kv_seek(s->t->s, s->reader, &c, key, klen + 1) == 0 && kv_next(s->t->s, &c) == 0
        && c.key_len >= 1 && c.key[0] == level)
    {
        ukey_set(&st->end, c.key + 1, c.key_len - 1); /* the next node at level: the chunk's end */
    }
    st->level = (uint32_t)level - 1;
    ukey_set(&st->at, p + 4, klen);
}

/* The next frame of the stream in progress: members from at, as many as
 * fit, MORE when the chunk goes on. */
static void serve_stream(struct kvts_serve* s) {
    struct kvts_stream* st = &s->st[s->depth - 1];
    uint8_t*            p = frame_begin(&s->io, st->snapshot ? KVTS_LEAVES : KVTS_MEMBERS);
    p[0] = (uint8_t)st->level;
    p[1] = 0;
    uint32_t         n = 4;
    uint32_t         count = 0;
    struct kv_cursor c;
    uint8_t          key[KV_KEY_MAX];
    key[0] = (uint8_t)st->level;
    memcpy(key + 1, st->at.b, st->at.len);
    int on = kv_seek(s->t->s, s->reader, &c, key, st->at.len + 1) == 0 && c.key_len >= 1
          && c.key[0] == st->level && below(c.key + 1, c.key_len - 1, &st->end);
    int more = 0;
    for (uint64_t steps = 0; on && steps < STEPS_MAX; steps++) {
        uint32_t klen = c.key_len - 1;
        uint32_t need = st->level == 0 ? 6 + klen + c.value_len : 2 + klen + SHA256_SIZE;
        if (count != 0
            && (KVTS_HEADER + n + need > KVTS_FRAME_MAX
                || (st->level != 0 && count == KVTS_MEMBERS_MAX)))
        {
            more = 1; /* this member begins the next frame */
            ukey_set(&st->at, c.key + 1, klen);
            break;
        }
        require(KVTS_HEADER + n + need <= KVTS_FRAME_MAX, "kvts: a member larger than a frame");
        put_u16(p + n, (uint16_t)klen);
        n += 2;
        if (st->level == 0) {
            put_u32(p + n, c.value_len);
            n += 4;
            memcpy(p + n, c.key + 1, klen);
            n += klen;
            memcpy(p + n, c.value, c.value_len);
            n += c.value_len;
        } else {
            memcpy(p + n, c.key + 1, klen);
            n += klen;
            require(c.value_len == SHA256_SIZE, "kvts: a branch node without its hash");
            memcpy(p + n, c.value, SHA256_SIZE);
            n += SHA256_SIZE;
        }
        count++;
        on = kv_next(s->t->s, &c) == 0 && c.key_len >= 1 && c.key[0] == st->level
          && below(c.key + 1, c.key_len - 1, &st->end);
    }
    put_u16(p + 2, (uint16_t)count);
    frame_end(&s->io, n, more ? KVTS_MORE : 0);
    if (more) {
        st->waiting = 1; /* NEXT resumes it */
    } else {
        s->depth--; /* the chunk is sent: the stream above, if any, waits on */
    }
}

static void serve_frame(struct kvts_serve* s, const uint8_t* f, uint32_t size) {
    uint16_t       type = get_u16(f + 4);
    const uint8_t* p = f + KVTS_HEADER;
    uint32_t       len = size - KVTS_HEADER;
    if (s->io.out_len != 0) {
        serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME); /* a frame before the answer went */
        return;
    }
    switch (type) {
        case KVTS_PULL:  serve_pull(s, p, len); break;
        case KVTS_NODES: serve_nodes(s, p, len); break;
        case KVTS_NEXT:
            if (len != 0 || s->depth == 0 || !s->st[s->depth - 1].waiting) {
                serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME);
            } else {
                s->st[s->depth - 1].waiting = 0;
            }
            break;
        case KVTS_BYE: s->state = KVTS_DONE; break;
        case KVTS_ERROR:
            s->state = (uint32_t)-KVTS_E_PEER;
            s->error = KVTS_E_PEER;
            break;
        default: serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME); break;
    }
}

int64_t kvts_serve_in(struct kvts_serve* s, const uint8_t* bytes, uint32_t len) {
    if (s == NULL || s->state != KVTS_WORKING) {
        return s == NULL ? KV_E_INVALID : s->error != 0 ? s->error : KVTS_E_STATE;
    }
    for (uint32_t i = 0; i < len && s->state == KVTS_WORKING; i++) {
        if (s->io.in_len == KVTS_FRAME_MAX) {
            serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME);
            break;
        }
        s->io.in[s->io.in_len++] = bytes[i];
        s->io.bytes_in++;
        uint32_t size;
        int64_t  whole = io_whole(&s->io, &size);
        if (whole < 0) {
            serve_fail(s, KVTS_E_FRAME, (uint16_t)-KVTS_E_FRAME);
            break;
        }
        if (whole) {
            serve_frame(s, s->io.in, size);
            io_consume(&s->io, size);
        }
    }
    return s->state == KVTS_WORKING || s->state == KVTS_DONE ? 0 : s->error;
}

uint32_t kvts_serve_out(struct kvts_serve* s, uint8_t* buf, uint32_t cap) {
    if (s == NULL) {
        return 0;
    }
    if (s->io.out_len == 0 && s->depth > 0 && !s->st[s->depth - 1].waiting
        && s->state == KVTS_WORKING)
    {
        serve_stream(s); /* the next frame of the stream on top, now that the last went */
    }
    return io_out(&s->io, buf, cap);
}

int64_t kvts_serve_status(const struct kvts_serve* s) {
    return s == NULL ? KV_E_INVALID : s->error != 0 ? s->error : (int64_t)s->state;
}

int64_t kvts_serve_end(struct kvts_serve* s) {
    if (s == NULL || s->reader < 0) {
        return KV_E_INVALID;
    }
    int64_t r = kv_end_read(s->t->s, s->reader);
    s->reader = -1;
    return r < 0 ? r : s->error;
}

/* ---- The puller (docs/kvts.md 3) --------------------------------------------------- */

static void pull_fail(struct kvts_pull* p, int64_t error) {
    if (p->state == KVTS_WORKING) {
        p->state = (uint32_t)-error;
        p->error = error;
        if (error != KVTS_E_PEER) {
            frame_error(&p->io, (uint16_t)-error);
        }
    }
}

static void pull_bye(struct kvts_pull* p) {
    frame_begin(&p->io, KVTS_BYE);
    frame_end(&p->io, 0, 0);
    p->state = KVTS_DONE;
    p->expect = 0;
}

static void pull_next(struct kvts_pull* p) {
    frame_begin(&p->io, KVTS_NEXT);
    frame_end(&p->io, 0, 0);
}

/* NODES for the node at the top frame: its members are wanted. */
static void pull_nodes(struct kvts_pull* p) {
    struct kvts_frame* f = &p->st[p->depth - 1];
    uint8_t*           b = frame_begin(&p->io, KVTS_NODES);
    b[0] = (uint8_t)f->level;
    b[1] = 0;
    put_u16(b + 2, (uint16_t)f->key.len);
    memcpy(b + 4, f->key.b, f->key.len);
    frame_end(&p->io, 4 + f->key.len, 0);
    p->expect = KVTS_MEMBERS;
}

int64_t kvts_pull_begin(
    struct kvts_pull* p, struct kvt* t, uint32_t root, uint64_t now_ms, uint64_t replica_id) {
    if (p == NULL || t == NULL) {
        return KV_E_INVALID;
    }
    memset(p, 0, offsetof(struct kvts_pull, io));
    memset(&p->io.in_len, 0, sizeof p->io - offsetof(struct kvts_io, in_len));
    p->t = t;
    p->root = root;
    p->now_ms = now_ms;
    p->replica_id = replica_id;
    p->writer = -1;
    if (t->w.open) {
        return KV_E_BUSY;
    }
    p->reader = kv_begin_read(t->s, root);
    if (p->reader < 0) {
        return p->reader;
    }
    struct kvt_info info;
    int64_t         r = kvt_info(t, p->reader, &info);
    if (r == 0) {
        p->had_tree = 1;
        memcpy(p->my_key, info.meta.hash_key, SHA256_SIZE);
        memcpy(p->my_root, info.root_hash, SHA256_SIZE);
        p->my_clock = info.meta.clock;
        p->my_bf = info.meta.branch_factor;
        p->my_levels = info.levels;
    } else if (r != KV_E_INVALID) {
        kv_end_read(t->s, p->reader);
        p->reader = -1;
        return r;
    }
    uint8_t* b = frame_begin(&p->io, KVTS_PULL);
    memset(b, 0, PULL_SIZE);
    put_u16(b, KVTS_VERSION);
    b[2] = p->my_bf;
    b[3] = (uint8_t)(!p->had_tree || p->my_levels == 0);
    if (p->had_tree) {
        fingerprint(p->my_key, b + 4);
    }
    memcpy(b + 12, p->my_root, SHA256_SIZE);
    clock_store(b + 44, p->my_clock);
    frame_end(&p->io, PULL_SIZE, 0);
    p->expect = KVTS_ROOT;
    p->state = KVTS_WORKING;
    return 0;
}

int64_t kvts_pull_begin_collect(
    struct kvts_pull* p, struct kvt* t, uint32_t root, uint64_t now_ms, uint64_t replica_id) {
    int64_t r = kvts_pull_begin(p, t, root, now_ms, replica_id);
    if (r == 0) {
        p->collect = 1;
    }
    return r;
}

/* The writer for what the pull brings, with the clock advanced over the
 * sender's; a root with no tree first adopts the sender's key. In collect
 * mode there is no writer: the key is adopted for the leaf checks, and
 * the embedder makes the tree (docs/kvr.md 4). */
static int64_t pull_writer(struct kvts_pull* p) {
    if (!p->had_tree) {
        if (!p->collect) {
            int64_t r = kvt_init(p->t, p->root, p->sender_key, p->replica_id, p->sender_bf);
            if (r < 0) {
                return r;
            }
        }
        memcpy(p->my_key, p->sender_key, SHA256_SIZE);
        p->my_bf = p->sender_bf;
        p->had_tree = 1;
    }
    if (p->collect) {
        return 0;
    }
    p->writer = kvt_begin_merge(p->t, p->root, p->now_ms, p->sender_clock);
    return p->writer < 0 ? p->writer : 0;
}

static void pull_root(struct kvts_pull* p, const uint8_t* b, uint32_t len) {
    if (len != ROOT_SIZE || b[1] > KVT_LEVELS_MAX) {
        pull_fail(p, KVTS_E_FRAME);
        return;
    }
    uint8_t status = b[0];
    if (status == KVTS_REFUSED) {
        pull_fail(p, KVTS_E_KEY);
        return;
    }
    if (status != KVTS_SAME && status != KVTS_DIFFERS && status != KVTS_SNAPSHOT) {
        pull_fail(p, KVTS_E_FRAME);
        return;
    }
    p->sender_levels = b[1];
    p->sender_bf = b[2];
    p->sender_clock = clock_load(b + 40);
    memcpy(p->sender_key, b + 48, SHA256_SIZE);
    if (p->had_tree
        && (memcmp(p->sender_key, p->my_key, SHA256_SIZE) != 0 || p->sender_bf != p->my_bf))
    {
        pull_fail(p, KVTS_E_KEY); /* the sender said yes to a key that is not ours */
        return;
    }
    if (p->sender_bf < 2 || p->sender_bf > 128) {
        pull_fail(p, KVTS_E_FRAME);
        return;
    }
    if (status == KVTS_SAME || (status == KVTS_DIFFERS && p->sender_levels == 0)) {
        pull_bye(p); /* nothing to fetch */
        return;
    }
    /* SNAPSHOT includes the first LEAVES without another request.
     * Delay write admission until that frame arrives so a refusal
     * cannot leave it on the link. Collect only adopts the key. */
    if (status != KVTS_SNAPSHOT || p->collect) {
        int64_t r = pull_writer(p);
        if (r < 0) {
            pull_fail(p, r);
            return;
        }
    }
    if (status == KVTS_SNAPSHOT) {
        p->expect = KVTS_LEAVES;
        return; /* LEAVES come on their own */
    }
    struct kvts_frame* f = &p->st[0];
    memset(f, 0, offsetof(struct kvts_frame, members));
    f->level = p->sender_levels;
    ukey_set(&f->key, NULL, 0);
    ukey_none(&f->end);
    p->depth = 1;
    pull_nodes(p);
}

/* A remote leaf against the local entry: written when it wins, or in
 * collect mode handed to the embedder, 1 returned: the frame pauses. */
static int64_t pull_leaf(
    struct kvts_pull* p, const uint8_t* key, uint32_t klen, const uint8_t* entry, uint32_t elen) {
    struct kvt_entry remote;
    struct kvt_entry local;
    if (!kvt_leaf_check(p->t, p->my_key, key, klen, entry, elen, &remote)) {
        return KVTS_E_FRAME;
    }
    int64_t r = kvt_get(p->t, p->reader, key, klen, &local);
    int     have = r >= 0 || (r == KV_E_NOTFOUND && local.hash != NULL);
    if (r < 0 && r != KV_E_NOTFOUND) {
        return r;
    }
    if (have) {
        int wins = remote.clock != local.clock
                     ? remote.clock > local.clock
                     : memcmp(remote.hash, local.hash, SHA256_SIZE) > 0;
        if (!wins) {
            return 0;
        }
    }
    if (p->collect) { /* the embedder's now, until kvts_pull_resume */
        p->leaf.key = key;
        p->leaf.key_len = klen;
        p->leaf.value = remote.value;
        p->leaf.value_len = remote.value_len;
        p->leaf.hash = remote.hash;
        p->leaf.entry = entry;
        p->leaf.entry_len = elen;
        p->leaf.clock = remote.clock;
        p->leaf.tombstone = remote.tombstone;
        p->applied++;
        return 1;
    }
    r = kvt_put_clocked(
        p->t, p->writer, key, klen, remote.value, remote.value_len, remote.clock, remote.tombstone);
    if (r == 0) {
        p->applied++;
    }
    return r;
}

/* Whether the member m of the top frame, whose extent ends at m_end, is a
 * node we have with the same hash and the same extent. */
static int pull_same(
    struct kvts_pull* p, const struct kvts_member* m, const struct kvt_key* m_end) {
    struct kvts_frame* f = &p->st[p->depth - 1];
    uint8_t            level = (uint8_t)(f->level - 1);
    uint8_t            key[KV_KEY_MAX];
    const uint8_t*     v;
    key[0] = level;
    memcpy(key + 1, m->key, m->len);
    if (kv_get(p->t->s, p->reader, key, m->len + 1, &v) != SHA256_SIZE
        || memcmp(v, m->hash, SHA256_SIZE) != 0)
    {
        return 0;
    }
    struct kv_cursor c;
    struct kvt_key   local_end;
    ukey_none(&local_end);
    if (kv_seek(p->t->s, p->reader, &c, key, m->len + 1) == 0 && kv_next(p->t->s, &c) == 0
        && c.key_len >= 1 && c.key[0] == level)
    {
        ukey_set(&local_end, c.key + 1, c.key_len - 1);
    }
    if (local_end.none != m_end->none) {
        return 0;
    }
    return local_end.none || ukey_cmp(local_end.b, local_end.len, m_end->b, m_end->len) == 0;
}

/* A member of the top frame handled: skipped, or descended into with a
 * frame below and NODES out. 1 when a request went out. */
static int pull_member(
    struct kvts_pull* p, const struct kvts_member* m, const struct kvt_key* m_end) {
    if (pull_same(p, m, m_end)) {
        return 0;
    }
    require(p->depth <= KVT_LEVELS_MAX, "kvts: a walk deeper than the levels");
    struct kvts_frame* f = &p->st[p->depth - 1];
    struct kvts_frame* g = &p->st[p->depth++];
    memset(g, 0, offsetof(struct kvts_frame, members));
    g->level = f->level - 1;
    ukey_set(&g->key, m->key, m->len);
    g->end = *m_end;
    pull_nodes(p);
    return 1;
}

/* The walk from the top frame: members handled until a request goes out,
 * the stream needs its next frame, or the pull is done. */
static void pull_walk(struct kvts_pull* p) {
    for (uint64_t steps = 0; p->state == KVTS_WORKING && steps < STEPS_MAX; steps++) {
        if (p->depth == 0) {
            pull_bye(p);
            return;
        }
        struct kvts_frame* f = &p->st[p->depth - 1];
        if (f->carried) { /* the previous frame's last member: its extent is known now */
            struct kvt_key m_end;
            if (f->count != 0) {
                ukey_set(&m_end, f->members[0].key, f->members[0].len);
            } else {
                m_end = f->end;
            }
            f->carried = 0;
            if (pull_member(p, &f->carry, &m_end)) {
                return;
            }
            continue;
        }
        if (f->next < f->count) {
            const struct kvts_member* m = &f->members[f->next];
            struct kvt_key            m_end;
            if (f->next + 1 < f->count) {
                ukey_set(&m_end, f->members[f->next + 1].key, f->members[f->next + 1].len);
            } else if (f->more) {
                f->carry = *m; /* its extent is the next frame's first key */
                f->carried = 1;
                f->next++;
                pull_next(p);
                return;
            } else {
                m_end = f->end;
            }
            f->next++;
            if (pull_member(p, m, &m_end)) {
                return;
            }
            continue;
        }
        if (f->more) { /* no members left in hand, more to come, none carried: an empty frame */
            pull_fail(p, KVTS_E_FRAME);
            return;
        }
        p->depth--; /* this node is done: back to its parent's members */
    }
    if (p->state == KVTS_WORKING) {
        pull_fail(p, KVTS_E_FRAME);
    }
}

/* The members of the top frame's node arrived: branch members kept,
 * leaves decided at once. In collect mode a leaf that wins pauses the
 * frame, and kvts_pull_resume comes back here to go on from the member
 * after it; the checks before the loop hold again, and f's counts are
 * not touched by a leaf chunk, so running them again changes nothing. */
static void pull_members(struct kvts_pull* p, const uint8_t* b, uint32_t len, int more) {
    if (len < 4 || b[1] != 0) {
        pull_fail(p, KVTS_E_FRAME);
        return;
    }
    uint32_t           level = b[0];
    uint32_t           count = get_u16(b + 2);
    uint32_t           n = 4;
    int                snapshot = p->expect == KVTS_LEAVES;
    struct kvts_frame* f = snapshot ? NULL : &p->st[p->depth - 1];
    if (snapshot ? level != 0 : (f == NULL || level + 1 != f->level)) {
        pull_fail(p, KVTS_E_FRAME);
        return;
    }
    if ((level != 0 && count > KVTS_MEMBERS_MAX) || (count == 0 && more)) {
        pull_fail(p, KVTS_E_FRAME);
        return;
    }
    struct kvt_key prev;
    ukey_none(&prev);
    if (f != NULL) {
        f->count = 0;
        f->next = 0;
        f->more = more ? 1 : 0;
    }
    uint32_t i0 = 0;
    if (p->paused) { /* collect mode: on from the member after the leaf taken */
        i0 = p->m_i;
        n = p->m_n;
        prev = p->m_prev;
        p->paused = 0;
    }
    for (uint32_t i = i0; i < count; i++) {
        if (n + 2 > len) {
            pull_fail(p, KVTS_E_FRAME);
            return;
        }
        uint32_t klen = get_u16(b + n);
        n += 2;
        uint32_t elen = 0;
        if (level == 0) {
            if (n + 4 > len) {
                pull_fail(p, KVTS_E_FRAME);
                return;
            }
            elen = get_u32(b + n);
            n += 4;
        }
        uint32_t value_size = level == 0 ? elen : SHA256_SIZE;
        if (klen > KVT_KEY_MAX || klen > len - n || value_size > len - n - klen) {
            pull_fail(p, KVTS_E_FRAME);
            return;
        }
        const uint8_t* key = b + n;
        n += klen;
        /* in order, inside the node's extent; the anchor only first in the anchor's chunk */
        int anchor = klen == 0;
        if (anchor && (level == 0 || i != 0 || f->key.len != 0 || f->carried)) {
            pull_fail(p, KVTS_E_FRAME);
            return;
        }
        if (!anchor && (!prev.none && ukey_cmp(key, klen, prev.b, prev.len) <= 0)) {
            pull_fail(p, KVTS_E_FRAME);
            return;
        }
        if (f != NULL) {
            int inside = (ukey_cmp(key, klen, f->key.b, f->key.len) >= 0 || anchor)
                      && below(key, klen, &f->end);
            if (!inside || (f->carried && ukey_cmp(key, klen, f->carry.key, f->carry.len) <= 0)) {
                pull_fail(p, KVTS_E_FRAME);
                return;
            }
        }
        ukey_set(&prev, key, klen);
        if (level == 0) {
            int64_t r = pull_leaf(p, key, klen, b + n, elen);
            if (r < 0) {
                pull_fail(p, r);
                return;
            }
            n += elen;
            if (r > 0) { /* collect mode: the leaf is the embedder's; the frame waits */
                p->paused = 1;
                p->m_i = i + 1;
                p->m_n = n;
                p->m_prev = prev;
                return;
            }
        } else {
            struct kvts_member* m = &f->members[f->count++];
            m->len = klen;
            memcpy(m->key, key, klen);
            memcpy(m->hash, b + n, SHA256_SIZE);
            n += SHA256_SIZE;
        }
    }
    if (n != len) {
        pull_fail(p, KVTS_E_FRAME);
        return;
    }
    if (snapshot) {
        if (more) {
            pull_next(p);
        } else {
            pull_bye(p);
        }
        return;
    }
    if (level == 0) { /* a leaf chunk: done with this node, or more of it */
        if (more) {
            pull_next(p);
            return;
        }
        p->depth--;
    }
    pull_walk(p);
}

static void pull_frame(struct kvts_pull* p, const uint8_t* fr, uint32_t size) {
    uint16_t       type = get_u16(fr + 4);
    uint16_t       flags = get_u16(fr + 6);
    const uint8_t* b = fr + KVTS_HEADER;
    uint32_t       len = size - KVTS_HEADER;
    if (type == KVTS_ERROR) {
        pull_fail(p, KVTS_E_PEER);
        return;
    }
    if (p->io.out_len != 0 || type != p->expect || (flags & ~(uint16_t)KVTS_MORE) != 0) {
        pull_fail(p, KVTS_E_FRAME); /* an answer before the question, or the wrong one */
        return;
    }
    if (type == KVTS_ROOT) {
        pull_root(p, b, len);
    } else {
        if (type == KVTS_LEAVES && !p->collect && p->writer < 0) {
            int64_t r = pull_writer(p);
            if (r < 0) {
                pull_fail(p, r);
                return;
            }
        }
        pull_members(p, b, len, (flags & KVTS_MORE) != 0);
    }
}

int64_t kvts_pull_in(struct kvts_pull* p, const uint8_t* bytes, uint32_t len) {
    if (p == NULL || p->state != KVTS_WORKING) {
        return p == NULL ? KV_E_INVALID : p->error != 0 ? p->error : KVTS_E_STATE;
    }
    if (p->paused) {
        pull_fail(p, KVTS_E_STATE); /* bytes before the leaf was taken */
        return p->error;
    }
    for (uint32_t i = 0; i < len && p->state == KVTS_WORKING; i++) {
        if (p->io.in_len == KVTS_FRAME_MAX) {
            pull_fail(p, KVTS_E_FRAME);
            break;
        }
        p->io.in[p->io.in_len++] = bytes[i];
        p->io.bytes_in++;
        uint32_t size;
        int64_t  whole = io_whole(&p->io, &size);
        if (whole < 0) {
            pull_fail(p, KVTS_E_FRAME);
            break;
        }
        if (whole) {
            pull_frame(p, p->io.in, size);
            if (p->paused) { /* collect mode: the frame stays until the embedder resumes */
                if (i + 1 != len) {
                    pull_fail(p, KVTS_E_STATE); /* whole frames, one at a time, in this mode */
                }
                break;
            }
            io_consume(&p->io, size);
        }
    }
    return p->state == KVTS_WORKING || p->state == KVTS_DONE ? 0 : p->error;
}

int64_t kvts_pull_resume(struct kvts_pull* p) {
    if (p == NULL) {
        return KV_E_INVALID;
    }
    if (p->state != KVTS_WORKING || !p->paused) {
        return p->error != 0 ? p->error : KVTS_E_STATE;
    }
    uint32_t size;
    if (io_whole(&p->io, &size) <= 0) {
        pull_fail(p, KVTS_E_STATE); /* a bug: paused with no frame in hand */
        return p->error;
    }
    pull_frame(p, p->io.in, size);
    if (!p->paused) {
        io_consume(&p->io, size);
    }
    return p->state == KVTS_WORKING || p->state == KVTS_DONE ? 0 : p->error;
}

uint32_t kvts_pull_out(struct kvts_pull* p, uint8_t* buf, uint32_t cap) {
    return p == NULL ? 0 : io_out(&p->io, buf, cap);
}

int64_t kvts_pull_status(const struct kvts_pull* p) {
    if (p == NULL) {
        return KV_E_INVALID;
    }
    if (p->error != 0) {
        return p->error;
    }
    return p->paused ? KVTS_LEAF : (int64_t)p->state;
}

int64_t kvts_pull_finish(struct kvts_pull* p) {
    if (p == NULL || p->reader < 0) {
        return KV_E_INVALID;
    }
    int64_t r = p->error;
    if (p->state == KVTS_DONE) {
        r = p->writer == KV_WRITER ? kvt_commit(p->t, p->writer) : 0;
        if (r >= 0) {
            r = (int64_t)p->applied;
        }
    } else if (p->writer == KV_WRITER) {
        kvt_abort(p->t, p->writer);
        if (r == 0) {
            r = KVTS_E_STATE; /* finished while still working */
        }
    } else if (r == 0) {
        r = KVTS_E_STATE;
    }
    p->writer = -1;
    p->paused = 0;
    kv_end_read(p->t->s, p->reader);
    p->reader = -1;
    return r;
}
