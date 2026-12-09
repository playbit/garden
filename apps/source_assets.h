/* The source cell's public blobs (docs/lang.md, "Blobs"), found by Blob ID
 * alone: in the image's catalog, or among the file system's public blobs
 * through the std.fs session init grants source. The session has no
 * working-tree scope. Init renews the session on the updates channel. */
#include "apps/fs_wire.h"
_Static_assert(SYS_ASSETS_MAX == BLOBS_MAX, "a manifest's slots are the compiler's");

static struct cell_asset_catalog catalog;
static int64_t                   asset_session, asset_updates;
static uint64_t                  retired_asset_session;
static uint64_t                  asset_renew_at;

static void retire_asset_session(void) {
    if (asset_session) {
        retired_asset_session = (uint64_t)asset_session;
        if (cell_cap_drop(asset_session) < 0)
            fail("drop source asset session");
        asset_session = 0;
    }
}
/* Only init can deliver a replacement session on this private channel:
 * an empty message with the session. */
static int asset_event(const struct sys_event* e) {
    if (asset_updates && e->endpoint == (uint64_t)asset_updates) {
        if (e->kind == SYS_EVENT_MESSAGE && !e->size && e->ncaps == 1) {
            retire_asset_session();
            asset_session = (int64_t)e->caps[0];
            asset_renew_at = 0;
            cell_msg_recv(asset_updates, 1);
        } else if (e->kind == SYS_EVENT_CLOSED) {
            if (cell_cap_drop(asset_updates) < 0)
                fail("drop source asset updates");
            asset_updates = 0;
        } else
            fail("invalid source asset replacement");
        return 1;
    }
    if ((!asset_session || e->endpoint != (uint64_t)asset_session)
        && (!retired_asset_session || e->endpoint != retired_asset_session))
        return 0;
    if (e->kind != SYS_EVENT_CLOSED && e->kind != SYS_EVENT_MESSAGE)
        return 0;
    for (uint32_t j = 0; j < e->ncaps; j++)
        if (cell_cap_drop((int64_t)e->caps[j]) < 0)
            fail("drop unusable asset reply");
    if (e->endpoint == (uint64_t)asset_session)
        retire_asset_session();
    return 1;
}
/* SOURCE_ADD verifies its complete closure within one budget. Leave time for
 * committing the pin and replying before the source broker's 120 s deadline. */
static uint64_t install_deadline;
#define FS_WAIT_NS (10 * UINT64_C(1000000000))
static uint64_t fs_wait_until(void) {
    uint64_t until = build_now() + FS_WAIT_NS;
    return install_deadline && install_deadline < until ? install_deadline : until;
}

/* Init can refuse the attach without replying. Share one outstanding
 * renewal between the dispatcher and callers, then retry after its deadline. */
static int request_asset_session(uint64_t now) {
    if (now < asset_renew_at)
        return 1;
    if (cell_msg_send(asset_updates, NULL, 0, NULL, 0, SYS_MSG_NOW) < 0)
        return 0;
    asset_renew_at = now + FS_WAIT_NS;
    return 1;
}
static int ensure_asset_session(void) {
    if (asset_session)
        return 1;
    if (!asset_updates)
        return 0;
    uint64_t until = fs_wait_until();
    for (uint64_t now = build_now(); now < until; now = build_now()) {
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)asset_updates)
                continue;
            asset_event(e);
            cell_event_remove(i);
            return asset_session != 0;
        }
        if (!request_asset_session(now))
            return 0;
    }
    return 0;
}
static int fs_receive(struct fs_result* result, int64_t* memory, uint64_t until) {
    /* The reply may already be queued when a long graph operation returns. */
    do {
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)asset_session)
                continue;
            if (e->kind == SYS_EVENT_CLOSED) {
                retire_asset_session();
                cell_event_remove(i);
                return 0;
            }
            if (e->kind != SYS_EVENT_MESSAGE)
                continue;
            int valid = e->size >= sizeof *result;
            if (valid) {
                memcpy(result, e->payload, sizeof *result);
                valid = e->ncaps == (memory && !result->status ? 1 : 0);
            }
            if (valid && e->ncaps)
                *memory = (int64_t)e->caps[0];
            else
                for (uint32_t j = 0; j < e->ncaps; j++)
                    cell_cap_drop((int64_t)e->caps[j]);
            cell_event_remove(i);
            if (!valid)
                retire_asset_session();
            return valid;
        }
    } while (build_now() < until);
    retire_asset_session();
    return 0;
}
/* One request on the session and its reply: 1, or 0 with the session
 * retired. A gift moves with the request and is zero once sent. */
static int fs_exchange(
    struct fs_message* q, struct fs_result* result, int64_t* memory, int64_t* gift) {
    if (!asset_session)
        return 0;
    cell_msg_recv(asset_session, 1);
    uint64_t until = fs_wait_until();
    int64_t  sent;
    do {
        sent = cell_msg_send(asset_session, q, sizeof *q, gift, gift ? 1 : 0, SYS_MSG_NOW);
    } while (sent == SYS_E_FULL && build_now() < until);
    if (sent) {
        retire_asset_session();
        return 0;
    }
    if (gift)
        *gift = 0;
    if ((q->op == FSHARE_EXPORT || q->op == FSHARE_FETCH) && install_deadline)
        until = install_deadline;
    return fs_receive(result, memory, until);
}

/* The bytes of the blob id and their length: the catalog's, else the file
 * system's public blob, mapped read-only in the Memory *handle and checked
 * against the id. NULL when this instance has no such blob. */
static const uint8_t* blob_bytes(const uint8_t id[32], uint64_t* length, int64_t* handle) {
    const uint8_t* bytes = cell_asset(&catalog, id, length);
    if (bytes || !ensure_asset_session())
        return bytes;
    struct fs_message q = { .op = FSHARE_MAP };
    struct fs_result  r;
    int64_t           mem = 0;
    memcpy(q.data, id, 32);
    if (!fs_exchange(&q, &r, &mem, NULL) || r.status || !mem)
        return NULL;
    struct sys_mem_info info;
    bytes = cell_mem_map(mem, &info);
    uint64_t n = get64(r.descriptor + 8);
    if (bytes && !(info.rights & SYS_RIGHT_WRITE) && n <= info.size && cell_blob_is(bytes, n, id)) {
        *length = n;
        *handle = mem;
        return bytes;
    }
    cell_assert(cell_cap_drop(mem) == 0);
    return NULL;
}

/* Installation checks this instance has every blob of the closure before
 * the installed pin is committed, mapping and releasing each in turn. */
static int verify_local_assets(const struct share_assets* assets) {
    for (uint32_t i = 0; i < assets->count; i++) {
        uint64_t length;
        int64_t  mem = 0;
        if (build_now() >= install_deadline || !blob_bytes(assets->entries[i].id, &length, &mem))
            return 0;
        if (mem)
            cell_assert(cell_cap_drop(mem) == 0);
    }
    return build_now() < install_deadline;
}

/* fs's request q with the n bytes as a gifted READ Memory: 1, or 0. */
static int fs_give(struct fs_message* q, const uint8_t* bytes, uint64_t n, struct fs_result* r) {
    int64_t  mem = cell_mem_create(cell_asset_memory_size(n));
    uint8_t* dest = mem < 0 ? NULL : cell_mem_map(mem, NULL);
    int64_t  gift = 0;
    if (dest) {
        memcpy(dest, bytes, n);
        gift = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    }
    if (mem >= 0)
        cell_assert(cell_cap_drop(mem) == 0);
    if (gift <= 0) {
        out_printf(
            graph.err,
            "source: no room to hand the file system %llu bytes\n",
            (unsigned long long)n);
        return 0;
    }
    q->count = (int64_t)n;
    q->memory.tag = 1;
    int ok = fs_exchange(q, r, NULL, &gift);
    if (gift > 0)
        cell_assert(cell_cap_drop(gift) == 0);
    return ok;
}

/* The operator names the public audience explicitly. A source hash alone
 * uploads only the catalog's bytes. */
static int export_public;
static int export_asset(struct fs_message* q) {
    uint64_t       length;
    int64_t        mem = 0;
    const uint8_t* bytes = cell_asset(&catalog, q->data, &length);
    if (!bytes) {
        if (!export_public) {
            out_put(graph.err, "source: publishing these bytes requires --export-public\n");
            return 0;
        }
        bytes = blob_bytes(q->data, &length, &mem);
    }
    struct fs_result r;
    int              ok = bytes && fs_give(q, bytes, length, &r) && !r.status;
    if (bytes && !ok)
        out_put(graph.err, "source: filesystem public export failed\n");
    if (mem)
        cell_assert(cell_cap_drop(mem) == 0);
    return ok;
}

static int transfer_assets(const struct share_assets* assets, int publish) {
    if (!ensure_asset_session())
        return 0;
    install_deadline = build_now() + 90 * UINT64_C(1000000000);
    int ok = 1;
    for (uint32_t i = 0; ok && i < assets->count; i++) {
        struct fs_message q = { .op = publish ? FSHARE_EXPORT : FSHARE_FETCH };
        struct fs_result  r;
        memcpy(q.data, assets->entries[i].id, 32);
        ok = build_now() < install_deadline
          && (publish ? export_asset(&q) : fs_exchange(&q, &r, NULL, NULL) && !r.status);
    }
    install_deadline = 0;
    return ok;
}

/* BLOB_PUT: the text kept as a public blob, its id on OUT. The catalog's
 * bytes are kept already. */
static int blob_put(const uint8_t* bytes, uint32_t n) {
    uint8_t digest[32], id[32];
    char    word[45];
    sha256(bytes, n, digest);
    cell_blob_id(n, digest, id);
    uint64_t length;
    if (!cell_asset(&catalog, id, &length)) {
        struct fs_message q = { .op = FSHARE_PUT };
        struct fs_result  r;
        memcpy(q.data, id, 32);
        if (!ensure_asset_session() || !fs_give(&q, bytes, n, &r) || r.status) {
            out_printf(graph.err, "source: the blob of %u bytes was not kept\n", n);
            return 2;
        }
    }
    base58_encode32(id, word);
    out_printf(graph.out, "%s\n", word);
    return 0;
}

/* BLOB_READ: the bytes of the blob where names on OUT. */
static int blob_read(const char* where) {
    uint8_t id[32];
    if (!base58_decode32(where, (uint32_t)strlen(where), id)) {
        out_put(graph.err, "source: not the base58 of a Blob ID\n");
        return 2;
    }
    uint64_t       length;
    int64_t        mem = 0;
    const uint8_t* bytes = blob_bytes(id, &length, &mem);
    if (!bytes) {
        out_printf(graph.err, "source: this instance has no blob %s\n", where);
        return 2;
    }
    for (uint64_t at = 0; at < length;) { /* Bound: every turn moves at on */
        uint32_t step = length - at > (1u << 30) ? 1u << 30 : (uint32_t)(length - at);
        answer_bytes(AGENT_SOURCE_OUT, (const char*)bytes + at, step);
        at += step;
    }
    if (mem)
        cell_assert(cell_cap_drop(mem) == 0);
    return 0;
}
