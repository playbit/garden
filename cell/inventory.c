/* std.kvts: one disposable key set per cell. No Space, handles or borrowed
 * G data survive a call. A new inventory also abandons an interrupted walk. */
#include "cell/cell.h"

static uint8_t    pages[KV_BLOCK_SIZE] __attribute__((aligned(KV_PAGE_SIZE)));
static struct kv  store;
static struct kvt tree;
static union {
    struct kvts_pull  pull;
    struct kvts_serve serve;
} session;
static enum { IDLE, BUILDING, WALKING, WAITING } phase;
static bool pulling;

int64_t cell_kvts_reset(const uint8_t* key, size_t len) {
    if (len != SHA256_SIZE)
        return KV_E_INVALID;
    phase = IDLE;
    memset(pages, 0, sizeof pages);
    int64_t r = kv_open(&store, pages, 1, 1, 1, 0);
    if (r < 0)
        return r;
    kvt_attach(&tree, &store);
    r = kvt_init(&tree, 0, key, 1, KVT_BRANCH_FACTOR);
    if (r < 0)
        return r;
    r = kvt_begin_write(&tree, 0, 1);
    if (r < 0)
        return r;
    cell_assert(r == KV_WRITER);
    phase = BUILDING;
    return 0;
}

int64_t cell_kvts_insert(const uint8_t* key, size_t len) {
    if (phase != BUILDING || !len || len > KVT_KEY_MAX)
        return KV_E_INVALID;
    return kvt_put_clocked(&tree, KV_WRITER, key, (uint32_t)len, NULL, 0, 1, 0);
}

int64_t cell_kvts_begin(bool pull) {
    if (phase != BUILDING)
        return KVTS_E_STATE;
    phase = IDLE;
    int64_t r = kvt_commit(&tree, KV_WRITER);
    if (r < 0)
        return r;
    pulling = pull;
    r = pull ? kvts_pull_begin_collect(&session.pull, &tree, 0, 1, 1)
             : kvts_serve_begin(&session.serve, &tree, 0);
    if (r >= 0)
        phase = WALKING;
    return r;
}

int64_t cell_kvts_feed(const uint8_t* frame, size_t len) {
    if (phase != WAITING)
        return KVTS_E_STATE;
    uint32_t size;
    if (len < KVTS_HEADER || len > KVTS_FRAME_MAX)
        return KVTS_E_FRAME;
    memcpy(&size, frame, sizeof size);
    if (size != len)
        return KVTS_E_FRAME;
    phase = WALKING;
    /* Drain any ERROR or REFUSED frame before reporting the engine error. */
    if (pulling)
        (void)kvts_pull_in(&session.pull, frame, size);
    else
        (void)kvts_serve_in(&session.serve, frame, size);
    return 0;
}

/* Result tags match std.kvts. Output is copied before resuming a leaf:
 * the engine owns its bytes only until the next step. */
enum { DONE, INPUT, OUTPUT, KEY };

int64_t cell_kvts_next(uint8_t* dst, size_t cap, int64_t* count) {
    *count = 0;
    if (phase != WALKING || cap < KVTS_FRAME_MAX)
        return KVTS_E_STATE;
    struct kvts_pull*  p = &session.pull;
    struct kvts_serve* s = &session.serve;
    *count =
        pulling ? kvts_pull_out(p, dst, KVTS_FRAME_MAX) : kvts_serve_out(s, dst, KVTS_FRAME_MAX);
    if (*count)
        return OUTPUT;
    int64_t status = pulling ? kvts_pull_status(p) : kvts_serve_status(s);
    if (status == KVTS_WORKING) {
        phase = WAITING;
        return INPUT;
    }
    if (pulling && status == KVTS_LEAF) {
        const struct kvts_leaf* leaf = &p->leaf;
        if (!leaf->key_len || leaf->key_len > KVT_KEY_MAX || leaf->value_len || leaf->tombstone
            || leaf->clock != 1)
            return KVTS_E_FRAME;
        memcpy(dst, leaf->key, leaf->key_len);
        *count = leaf->key_len;
        (void)kvts_pull_resume(p);
        return KEY;
    }
    phase = IDLE;
    int64_t r = pulling ? kvts_pull_finish(p) : kvts_serve_end(s);
    return r < 0 ? r : DONE;
}
