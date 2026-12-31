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
static int                       refresh_holds;
static uint64_t                  refresh_at; /* CLOCK deadline for a refused inventory */

static void retire_asset_session(void) {
    if (asset_session) {
        retired_asset_session = (uint64_t)asset_session;
        if (cell_cap_drop(asset_session) < 0)
            fail("drop source asset session");
        asset_session = 0;
        refresh_holds = 1;
        refresh_at = 0;
    }
}
/* Only init can deliver a replacement session on this private channel:
 * an empty message with the session. */
static int asset_event(const struct sys_event* e) {
    if (asset_updates && e->endpoint == (uint64_t)asset_updates) {
        if (e->kind == SYS_EVENT_MESSAGE && !e->size && e->ncaps == 1) {
            retire_asset_session();
            asset_session = (int64_t)e->caps[0];
            cell_msg_recv(asset_session, 1);
            asset_renew_at = 0;
            refresh_holds = 1;
            refresh_at = 0;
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
/* A seal hashes the whole draft, so it may take what the port gives a
 * request, 120 s (host/macos/agentport.swift, sourceSeconds), less what the
 * same request may wait before it, FS_WAIT_NS for a session and again for
 * the last piece, and the time to answer: 90 s with FS_WAIT_NS. A seal
 * that takes longer is not answered; its blob is kept. */
#define FS_SEAL_WAIT_NS (80 * UINT64_C(1000000000))
static uint64_t fs_seal_wait; /* a seal's wait beyond FS_WAIT_NS */
static uint64_t fs_wait_until(void) {
    uint64_t until = build_now() + FS_WAIT_NS + fs_seal_wait;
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
                valid = e->ncaps
                     == (memory && !result->status && get64(result->descriptor + 8) ? 1 : 0);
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
    if ((q->op == FSHARE_EXPORT || q->op == FSHARE_EXPORT_RANGE || q->op == FSHARE_INSTALL_RANGE
         || q->op == FSHARE_FETCH || q->op == FSHARE_RANGE)
        && install_deadline)
        until = install_deadline;
    int64_t retained = 0;
    while (fs_receive(result, memory, until)) {
        if (q->op != FSHARE_EXPORT_RANGE || q->mode != FS_EXPORT_PROGRESS
            || result->status != FS_BUSY || !result->id)
        {
            cell_msg_recv(asset_session, 1); /* observe CLOSED even while Source is idle */
            return 1;
        }
        if (result->id <= retained) {
            retire_asset_session();
            return 0;
        }
        retained = result->id;
        /* A retained PUT advances both inactivity budgets. Empty OUT keeps
         * the CLI response stream alive without changing the printed ID. */
        record_open(AGENT_SOURCE_OUT, 0);
        answer_send(SOURCE_PART, 0);
        int64_t session = asset_session;
        wait_taken();
        if (asset_session != session)
            return 0;
        /* Pull the next reply only after TAKEN, so it stays on the channel
         * while the gateway reads the shared answer object. */
        cell_msg_recv(asset_session, 1);
        until = install_deadline = build_now() + BUILD_RECEIPT_SECONDS * UINT64_C(1000000000);
    }
    return 0;
}

/* A snapshot supersedes provisional install holds only after the source
 * store settled its flags. A lost reply or failed install can only keep
 * extra bytes until the next snapshot. The session is init's private grant. */
static int send_asset_holds(const struct share_assets* const lists[], uint32_t n, int adding) {
    uint32_t count = 0;
    for (uint32_t i = 0; i < n; i++)
        count += lists[i]->count;
    struct fs_message q = { .op = FSHARE_HOLDS, .mode = adding, .count = count };
    struct fs_result  r;
    int64_t           gift = 0;
    if (count) {
        uint32_t bytes = count * sizeof(struct share_asset);
        int64_t  h = cell_mem_create((bytes + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
        if (h < 0)
            return 0;
        struct share_asset* p = cell_mem_map(h, NULL);
        if (p) {
            for (uint32_t i = 0; i < n; i++) {
                memcpy(p, lists[i]->entries, lists[i]->count * sizeof *p);
                p += lists[i]->count;
            }
            gift = cell_cap_clone(h, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
        }
        cell_assert(cell_cap_drop(h) == 0);
        if (gift <= 0)
            return 0;
        q.memory.tag = 1;
    }
    int ok = fs_exchange(&q, &r, NULL, count ? &gift : NULL) && !r.status;
    if (gift > 0)
        cell_assert(cell_cap_drop(gift) == 0);
    return ok;
}

static int hold_assets(const struct share_assets* assets) {
    if (asset_session || asset_updates) {
        /* A catalog ID can also have a fetched filesystem receipt. Protect
         * it before verification, then refresh the committed pin inventory. */
        refresh_holds = 1;
        return ensure_asset_session() && send_asset_holds(&assets, 1, 1);
    }
    /* A source-only boot can install a local program using the image catalog. */
    for (uint32_t i = 0; i < assets->count; i++) {
        uint64_t length;
        if (!cell_asset(&catalog, assets->entries[i].id, &length)
            && !cell_asset_find(&catalog, assets->entries[i].id, &length, 1))
            return 0;
    }
    return 1;
}

static int refresh_asset_holds(void) {
    static struct share_assets saved[SHARE_PINS_MAX];
    const struct share_assets* lists[SHARE_PINS_MAX];
    struct share_roots         roots;
    int                        ok = graph_begin(&graph) && share_roots(&graph, &roots);
    for (uint32_t i = 0; ok && i < roots.count; i++) {
        /* A retention record supplies no launch contract. Resolve that
         * from the checked program only if someone asks to launch it. */
        if (roots.flags[i] == SHARE_ON_DEMAND && share_run_assets(&graph, roots.id[i], &saved[i])) {
            lists[i] = &saved[i];
            continue;
        }
        const struct live_pin* pin = checked_pin(roots.id[i], NULL);
        if (!pin)
            ok = 0;
        else
            lists[i] = &pin->assets;
    }
    graph_end(&graph, 0);
    return ok && send_asset_holds(lists, roots.count, 0);
}

static int asset_request(int op, const uint8_t id[32], int mode, struct fs_result* r) {
    struct fs_message q = { .op = op, .mode = mode };
    memcpy(q.data, id, 32);
    return ensure_asset_session() && fs_exchange(&q, r, NULL, NULL) ? (int)r->status : -1;
}

static int export_range(const char* where) {
    uint8_t id[32];
    if (!base58_decode32(where, (uint32_t)strlen(where), id)) {
        out_put(graph.err, "source: expected the base58 ID of a complete public blob\n");
        return 2;
    }
    install_deadline = build_now() + BUILD_RECEIPT_SECONDS * UINT64_C(1000000000);
    struct fs_result r;
    int              status = asset_request(FSHARE_EXPORT_RANGE, id, FS_EXPORT_PROGRESS, &r);
    install_deadline = 0;
    if (status != FS_OK) {
        out_printf(graph.err, "source: filesystem range export failed (%d)\n", status);
        return 2;
    }
    /* A later source publication needs the complete local blob to obtain
     * fresh retention from its selected provider. A cached GET cannot do that. */
    uint8_t key[33] = { 'E' };
    memcpy(key + 1, r.blob, 32);
    if (kv_begin_write(graph.s, 1) < 0)
        return 2;
    if (kv_put(graph.s, KV_WRITER, key, sizeof key, id, 32) < 0) {
        kv_abort(graph.s, KV_WRITER);
        return 2;
    }
    if (kv_commit(graph.s, KV_WRITER) < 0)
        return 2;
    graph.changed = 1;
    char word[45];
    base58_encode32(r.blob, word);
    out_printf(graph.out, "%s\n", word);
    return 0;
}

/* A put reaches the file system a piece at a time through this one Memory,
 * so no cell holds a blob whole. */
#define FS_PIECE_MAX (UINT64_C(1) << 20)
_Static_assert(SOURCE_TEXT_MAX <= FS_PIECE_MAX, "a request's text is one piece");
static struct {
    int64_t  mem;
    uint8_t* data;
} fs_piece_memory;

/* The n bytes, at most FS_PIECE_MAX, as the bytes at offset of the put
 * tag names, which a piece at offset zero starts: the file system's status,
 * or -1 with the session retired or no room for the piece. */
static int fs_piece(uint64_t tag, uint64_t offset, const uint8_t* bytes, uint64_t n) {
    cell_assert(n <= FS_PIECE_MAX);
    if (!fs_piece_memory.data) {
        int64_t mem = cell_mem_create(FS_PIECE_MAX);
        fs_piece_memory.data = mem < 0 ? NULL : cell_mem_map(mem, NULL);
        if (!fs_piece_memory.data) {
            if (mem >= 0)
                cell_assert(cell_cap_drop(mem) == 0);
            return -1;
        }
        fs_piece_memory.mem = mem;
    }
    struct fs_message q = {
        .op = FSHARE_WRITE, .offset = (int64_t)offset, .count = (int64_t)n, .number = tag
    };
    struct fs_result r;
    int64_t          gift = 0;
    if (n) {
        memcpy(fs_piece_memory.data, bytes, n);
        gift = cell_cap_clone(fs_piece_memory.mem, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
        if (gift <= 0)
            return -1;
        q.memory.tag = 1;
    }
    int ok = ensure_asset_session() && fs_exchange(&q, &r, NULL, n ? &gift : NULL);
    if (gift > 0)
        cell_assert(cell_cap_drop(gift) == 0);
    return ok ? (int)r.status : -1;
}

/* The put tag names, of total bytes, sealed: the file system's status with
 * the Blob ID its bytes make in id, or -1. */
static int fs_seal(uint64_t tag, uint64_t total, uint8_t id[32]) {
    struct fs_message q = { .op = FSHARE_PUT, .count = (int64_t)total, .number = tag };
    struct fs_result  r;
    fs_seal_wait = FS_SEAL_WAIT_NS;
    int ok = ensure_asset_session() && fs_exchange(&q, &r, NULL, NULL);
    fs_seal_wait = 0;
    if (!ok)
        return -1;
    if (!r.status)
        memcpy(id, r.blob, 32);
    return (int)r.status;
}

/* The n bytes this cell has mapped kept as a public blob: 1 with their Blob
 * ID in id, or 0. */
static int fs_put(const uint8_t* bytes, uint64_t n, uint8_t id[32]) {
    uint64_t at = 0, tag = build_now();
    do { /* Bound: every turn moves at on, and a blob of no bytes is one empty piece */
        uint64_t step = n - at > FS_PIECE_MAX ? FS_PIECE_MAX : n - at;
        if (fs_piece(tag, at, bytes + at, step) != FS_OK)
            return 0;
        at += step;
    } while (at < n);
    return fs_seal(tag, n, id) == FS_OK;
}

/* Retain bytes from a directory or the image catalog. Check the Blob ID
 * returned by the seal before relying on a filesystem receipt. */
static int retain_asset_bytes(const uint8_t id[32], const uint8_t* bytes, uint64_t length) {
    struct fs_result r;
    int              status = asset_request(FSHARE_MAP, id, 0, &r);
    if (status != FS_MISSING)
        return status == FS_OK && get64(r.descriptor + 8) == length;
    uint8_t sealed[32];
    return fs_put(bytes, length, sealed) && !memcmp(id, sealed, 32);
}

static enum share_result verify_local_assets(const struct share_assets* assets, int retain) {
    for (uint32_t i = 0; i < assets->count; i++) {
        if (build_now() >= install_deadline)
            return SHARE_ERROR;
        const uint8_t* id = assets->entries[i].id;
        uint64_t       length;
        if ((graph.ck->root && graph.ck->defs[graph.ck->root].bedrock)
            && cell_asset_find(&catalog, id, &length, 1))
            continue; /* the image already admits this installed range by its descriptor */
        const uint8_t* bytes = cell_asset(&catalog, id, &length);
        if (bytes && !retain)
            continue;
        if (bytes && !ap_link) {
            if (!retain_asset_bytes(id, bytes, length))
                return SHARE_ERROR;
        } else {
            struct fs_result r;
            int              status = asset_request(FSHARE_MAP, id, 0, &r);
            if (status == FS_MISSING) {
                status = asset_request(FSHARE_INSTALL_RANGE, id, FS_CACHED_ONLY, &r);
                if (status == FS_INVALID || status == FS_UNAVAILABLE)
                    status = FS_MISSING;
            }
            if (status != FS_OK)
                return status == FS_MISSING ? SHARE_MISSING : SHARE_ERROR;
        }
    }
    return build_now() < install_deadline ? SHARE_OK : SHARE_ERROR;
}

/* The operator names the public audience explicitly. A source hash alone
 * uploads only the catalog's bytes. */
static int export_public;
static int export_asset(const uint8_t id[32]) {
    uint64_t       length;
    uint8_t        sealed[32];
    const uint8_t* bytes = cell_asset(&catalog, id, &length);
    if (!bytes) {
        int stock = cell_asset_find(&catalog, id, &length, 1) != NULL;
        if (!export_public) {
            if (!stock)
                out_put(graph.err, "source: publishing these bytes requires --export-public\n");
            return stock;
        }
        uint8_t key[33] = { 'E' };
        memcpy(key + 1, id, 32);
        const uint8_t* whole;
        int64_t        n = kv_get(graph.s, graph.r1, key, sizeof key, &whole);
        if (n != KV_E_NOTFOUND) {
            struct fs_result r;
            return n == 32
                && asset_request(FSHARE_EXPORT_RANGE, whole, FS_EXPORT_PROGRESS, &r) == FS_OK
                && !memcmp(r.blob, id, 32);
        }
        if (stock)
            return 1; /* the image supplies the descriptor for its stock origin */
    }
    /* The file system uploads what it keeps: the catalog's bytes are put
     * first, and a public blob is there already. */
    struct fs_result r;
    int              ok = (!bytes || (fs_put(bytes, length, sealed) && memcmp(sealed, id, 32) == 0))
                       && asset_request(FSHARE_EXPORT, id, 0, &r) == FS_OK;
    if (!ok)
        out_put(graph.err, "source: filesystem public export failed\n");
    return ok;
}

static int fetch_asset(const uint8_t id[32], enum share_pin purpose) {
    uint64_t       length;
    const uint8_t* bytes = cell_asset(&catalog, id, &length);
    if (bytes && !ap_link)
        return retain_asset_bytes(id, bytes, length);

    struct fs_result r;
    int              status = asset_request(FSHARE_RANGE, id, 0, &r);
    if (status == FS_INVALID) /* Authenticated v1 descriptor, still needs its whole body. */
        status = asset_request(FSHARE_FETCH, id, 0, &r);
    else if (status == FS_OK && purpose == SHARE_INSTALLED && !memcmp(r.descriptor, "GRDNBLB2", 8))
        status = asset_request(FSHARE_INSTALL_RANGE, id, 0, &r);
    return status == FS_OK;
}

static int transfer_assets(const struct share_assets* assets, enum share_pin purpose) {
    if (purpose != SHARE_ON_DEMAND && !ensure_asset_session())
        return 0;
    install_deadline = build_now() + BUILD_RECEIPT_SECONDS * UINT64_C(1000000000);
    int ok = 1;
    for (uint32_t i = 0; ok && i < assets->count; i++) {
        const uint8_t* id = assets->entries[i].id;
        uint64_t       installed_length;
        if (purpose == SHARE_ON_DEMAND && cell_asset(&catalog, id, &installed_length))
            continue; /* init binds the image's bytes even on a source-only boot */
        if ((purpose == SHARE_ON_DEMAND
             || (graph.ck->root && graph.ck->defs[graph.ck->root].bedrock))
            && cell_asset_find(&catalog, id, &installed_length, 1))
            continue;
        ok = build_now() < install_deadline
          && (purpose == SHARE_PUBLISHED ? export_asset(id) : fetch_asset(id, purpose));
    }
    install_deadline = 0;
    return ok;
}

/* BLOB_PUT: the text is a source_blob_part and the bytes it places, which
 * go on to the file system as they come. Every piece but the last answers
 * SOURCE_CONTINUE, and the last seals the blob, its id on OUT. */
static int64_t blob_put(const uint8_t* text, uint32_t size) {
    struct source_blob_part part;
    if (size < sizeof part)
        return SYS_E_INVALID;
    memcpy(&part, text, sizeof part);
    uint64_t n = size - sizeof part;
    if (part.offset > part.total || n > part.total - part.offset || (n == 0 && part.total != 0))
        return SYS_E_INVALID;
    int     status = fs_piece(part.put, part.offset, text + sizeof part, n);
    uint8_t id[32];
    if (status == FS_OK && part.offset + n < part.total)
        return SOURCE_CONTINUE;
    if (status == FS_OK) {
        status = fs_seal(part.put, part.total, id);
        if (status < 0) {
            out_printf(
                graph.err,
                "source: the file system did not answer the seal of %llu bytes in time; "
                "the blob may be kept\n",
                (unsigned long long)part.total);
            return 2;
        }
    }
    if (status == FS_BUSY) {
        out_put(graph.err, "source: another put or a fetch has the file system's draft; retry\n");
        return SYS_E_BUSY;
    }
    if (status == FS_CONFLICT) {
        out_put(graph.err, "source: the put changed under this piece; retry the put\n");
        return SYS_E_BUSY;
    }
    if (status != FS_OK) {
        out_printf(
            graph.err,
            "source: the blob of %llu bytes was not kept\n",
            (unsigned long long)part.total);
        return 2;
    }
    char word[45];
    base58_encode32(id, word);
    out_printf(graph.out, "%s\n", word);
    return 0;
}

/* Each broker connection keeps at most one Space grant between bounded
 * output requests. Disconnect sends a final release through the same queue. */
struct blob_reader {
    uint64_t owner, length;
    int64_t  space;
    uint8_t  id[32];
};
static struct blob_reader blob_readers[SOURCE_BLOB_READERS];

static void end_blob_read(struct blob_reader* r) {
    if (r && r->space) {
        cell_assert(cell_cap_drop(r->space) == 0);
        memset(r, 0, sizeof *r);
    }
}

static int blob_read(const char* where, const uint8_t* text, uint32_t size) {
    uint8_t  id[32];
    uint64_t offset, owner, length;
    if (size != 16 || !(owner = get64(text + 8)))
        return SYS_E_INVALID;
    offset = get64(text);
    struct blob_reader* reader = NULL;
    for (uint32_t i = 0; i < SOURCE_BLOB_READERS; i++) {
        if (blob_readers[i].owner == owner) {
            reader = &blob_readers[i];
            break;
        }
        if (!reader && !blob_readers[i].space)
            reader = &blob_readers[i];
    }
    if (offset == UINT64_MAX) {
        end_blob_read(reader);
        return 0;
    }
    if (!base58_decode32(where, (uint32_t)strlen(where), id)) {
        out_put(graph.err, "source: not the base58 of a Blob ID\n");
        return 2;
    }
    if (reader && reader->space && memcmp(id, reader->id, sizeof id))
        end_blob_read(reader);
    const uint8_t* bytes = cell_asset(&catalog, id, &length);
    if (!bytes) {
        if (!reader)
            return SYS_E_FULL;
        if (!reader->space) {
            struct fs_message q = { .op = FSHARE_GRANT };
            struct fs_result  r;
            int64_t           space = 0;
            memcpy(q.data, id, sizeof id);
            if (!ensure_asset_session() || !fs_exchange(&q, &r, &space, NULL) || r.status) {
                out_printf(graph.err, "source: this instance has no blob %s\n", where);
                return 2;
            }
            if (space < 0) /* receiver had no room for the Space (sys_event.caps) */
                return (int)space;
            length = get64(r.descriptor + 8);
            if (space) {
                reader->owner = owner;
                reader->space = space;
                reader->length = length;
                memcpy(reader->id, id, sizeof id);
            }
        } else
            length = reader->length;
    }
    if (offset > length) {
        end_blob_read(reader);
        return SYS_E_INVALID;
    }
    uint32_t step =
        length - offset > SOURCE_BLOB_RANGE ? SOURCE_BLOB_RANGE : (uint32_t)(length - offset);
    _Static_assert(SOURCE_BLOB_RANGE == FS_WINDOW, "one output request fits one MAP");
    if (bytes)
        answer_bytes(AGENT_SOURCE_OUT, (const char*)bytes + offset, step);
    else if (step) {
        struct fs_message q = { .op = FSHARE_MAP, .offset = (int64_t)offset, .count = step };
        struct fs_result  r;
        int64_t           mem = 0;
        memcpy(q.data, id, sizeof id);
        struct sys_mem_info info;
        const char*         range =
            ensure_asset_session() && fs_exchange(&q, &r, &mem, NULL) && !r.status && mem
                ? cell_mem_map(mem, &info)
                : NULL;
        int ok = range && info.size >= step;
        if (ok)
            answer_bytes(AGENT_SOURCE_OUT, range, step);
        if (mem)
            cell_assert(cell_cap_drop(mem) == 0);
        if (!ok) {
            end_blob_read(reader);
            out_printf(
                graph.err,
                "source: blob %s was not read at byte %llu of %llu\n",
                where,
                (unsigned long long)offset,
                (unsigned long long)length);
            return 2;
        }
    }
    if (step < SOURCE_BLOB_RANGE)
        end_blob_read(reader);
    return 0;
}
