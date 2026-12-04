static const struct source_request* asset_request;
/* Local source-owner side of the scoped std.fs session. The G service
 * retains and verifies bytes. No request grants a compiler worker a path. */
struct fs_token {
    uint64_t epoch[2], serial;
};
struct fs_message {
    int64_t             op;
    struct fs_token     file;
    int64_t             mode, offset, count;
    struct fs_token     expected, destination;
    uint8_t             filesystem[16];
    uint64_t            client, number;
    uint8_t             data[256];
    struct sys_cap_slot memory; /* read-only payload for a whole-body CLOSE */
    uint64_t            path[2];
};
struct fs_result {
    uint32_t        status;
    struct fs_token file;
    uint8_t         filesystem[16];
    int64_t         id;
    struct fs_token revision;
    uint8_t         blob[32], descriptor[64];
};
_Static_assert(sizeof(struct fs_message) == 424, "std.fs.Request fixed prefix");
_Static_assert(sizeof(struct fs_result) == 176, "std.fs.Reply through descriptor");
enum {
    FOPEN = 1,
    FRECOVER = 7,
    FLOOKUP = 8,
    FCLOSE = 5,
    FPREFIX = 11,
    FRETAIN = 28,
    FMAP_PIN = 29,
    FGRANT_INFO = 30,
    FVERIFY_SAVE = 32,
    FRELEASE_SAVE = 33,
    FCOMPLETE_SAVE = 34,
    FSHARE_EXPORT = 35,
    FSHARE_FETCH = 36,
    FSHARE_MAP = 37
};
enum {
    FREAD = 1,
    FWRITE = 2,
    FEXCLUSIVE = 4,
    FSYNC_SAVE = 5,
    FDISCARD = 2,
    FMISSING = 1,
    FSTALE = 5
};
static struct system_assets catalog;
static int                  importing_mirror, recover_asset_pins;
static int64_t              asset_session, asset_updates;
static uint64_t             retired_asset_session;
static uint64_t             asset_renew_at;
static uint8_t              save_key[41]; /* E, grant, mount, editor request ID */
/* One background request on the shared filesystem session. With op set,
 * until is nonzero in flight, zero after its reply is received. */
static struct {
    int              op;
    uint64_t         until;
    struct fs_result reply;
    uint8_t          key[sizeof save_key]; /* editor entry owning the handoff */
    unsigned         row;
} pin_recovery;
struct imported_asset {
    const uint8_t*       path;
    uint32_t             path_len;
    const uint8_t*       bytes;
    uint32_t             size;
    struct asset_binding binding; /* set when a declaration selects this staged file */
};
static struct imported_asset import_assets[RESOURCES_MAX];
static uint32_t              import_asset_count;

/* Session-local provenance lives in the source store's plain root 1. The
 * public definition contains only the path, raw digest and byte length. */
struct provenance {
    uint8_t key[97];   /* A, scope ID, filesystem ID, path hash, digest, length */
    uint8_t value[40]; /* File ID and the exact descriptor ID */
};
static int64_t           asset_scope;
static struct provenance pending_assets[RESOURCES_MAX];
static uint32_t          pending_count;
static uint8_t           pending_declarations[RESOURCES_MAX][32];
static void              provenance_key(
    uint8_t       key[97],
    const uint8_t filesystem[16],
    const uint8_t path[32],
    const uint8_t digest[32],
    uint64_t      length) {
    key[0] = 'A';
    put64(key + 1, (uint64_t)asset_scope);
    memcpy(key + 9, filesystem, 16);
    memcpy(key + 25, path, 32);
    memcpy(key + 57, digest, 32);
    put64(key + 89, length);
}
static void path_provenance(
    uint8_t                     key[97],
    const uint8_t               filesystem[16],
    const char*                 path,
    const struct asset_binding* b) {
    uint8_t path_hash[32];
    sha256(path, strlen(path), path_hash);
    provenance_key(key, filesystem, path_hash, b->digest, b->length);
}
/* Name and public binding precede the grant, so a declaration move can
 * carry its private proofs even with the filesystem service disconnected. */
static void declaration_key(uint8_t key[129], const uint8_t name[32], const uint8_t proof[97]) {
    key[0] = 'D';
    memcpy(key + 1, name, 32);
    memcpy(key + 33, proof + 25, 72);
    memcpy(key + 105, proof + 1, 24);
}
/* The conditional mirror commit checks this local generation alongside
 * the public root. Only a change to authoring proofs advances it. */
static int proof_version(struct graph* g, int64_t txn, uint8_t version[8]) {
    const uint8_t* data;
    int64_t        n = kv_get(g->s, txn, (const uint8_t*)"V", 1, &data);
    if (n == KV_E_NOTFOUND)
        memset(version, 0, 8);
    else if (n == 8)
        memcpy(version, data, 8);
    else
        return 0;
    return 1;
}
static int advance_proofs(struct graph* g, int64_t w) {
    uint8_t version[8];
    if (!proof_version(g, w, version) || get64(version) == UINT64_MAX)
        return 0;
    put64(version, get64(version) + 1);
    return kv_put(g->s, w, (const uint8_t*)"V", 1, version, 8) >= 0;
}
/* Save the proof from the session base once. A session abort restores it,
 * including absence, even when a replacement has identical public bytes. */
static int change_declaration(
    struct graph* g, int64_t w, const uint8_t key[129], const uint8_t* value, int checkout) {
    uint8_t        undo[129];
    const uint8_t* bytes;
    int64_t        size = kv_get(g->s, w, key, sizeof undo, &bytes);
    if (size != 40 && size != KV_E_NOTFOUND)
        return 0;
    if (value ? size == 40 && !memcmp(bytes, value, 40) : size == KV_E_NOTFOUND)
        return 1;
    /* A clean checkout establishes its selected commit's working proofs. */
    if (checkout)
        return value && kv_put(g->s, w, key, sizeof undo, value, 40) >= 0 && advance_proofs(g, w);
    memcpy(undo, key, sizeof undo);
    undo[0] = 'U';
    size = kv_get(g->s, w, undo, sizeof undo, &bytes);
    if (size == KV_E_NOTFOUND) {
        size = kv_get(g->s, g->r1, key, sizeof undo, &bytes);
        if (size != 40 && size != KV_E_NOTFOUND)
            return 0;
        if (kv_put(g->s, w, undo, sizeof undo, size == 40 ? bytes : undo, size == 40 ? 40 : 0) < 0)
            return 0;
    } else {
        if (size != 0 && size != 40)
            return 0;
        if ((value ? size == 40 && !memcmp(bytes, value, 40) : size == 0)
            && kv_del(g->s, w, undo, sizeof undo) < 0)
            return 0;
    }
    int64_t result =
        value ? kv_put(g->s, w, key, sizeof undo, value, 40) : kv_del(g->s, w, key, sizeof undo);
    return result >= 0 && advance_proofs(g, w);
}
static int settle_declarations(struct graph* g, int64_t w, const struct session* s) {
    if (strcmp(s->ref, "main") || (asset_request->kind == SOURCE_COMMIT && !zero(s->other, 32)))
        return 1;
    struct kv_cursor c;
    int64_t          r = kv_seek(g->s, g->r1, &c, (const uint8_t*)"U", 1);
    int              restoring =
        !r && c.key_len == 129 && c.key[0] == 'U' && asset_request->kind == SOURCE_ABORT;
    while (!r && c.key_len == 129 && c.key[0] == 'U') {
        if (c.value_len != 0 && c.value_len != 40)
            return 0;
        if (asset_request->kind == SOURCE_ABORT) {
            uint8_t key[129];
            memcpy(key, c.key, sizeof key);
            key[0] = 'D';
            int64_t result =
                c.value_len ? kv_put(g->s, w, key, sizeof key, c.value, c.value_len)
                            : kv_del(g->s, w, key, sizeof key);
            if (result < 0 && result != KV_E_NOTFOUND)
                return 0;
        }
        if (kv_del(g->s, w, c.key, c.key_len) < 0)
            return 0;
        r = kv_next(g->s, &c);
    }
    return (!r || r == KV_E_NOTFOUND) && (!restoring || advance_proofs(g, w));
}
static int write_provenance(struct graph* g, int64_t writer, int checkout) {
    for (uint32_t i = 0; i < pending_count; i++) {
        const struct provenance* p = &pending_assets[i];
        uint8_t                  key[129];
        declaration_key(key, pending_declarations[i], p->key);
        if (!change_declaration(g, writer, key, p->value, checkout))
            return 0;
        /* Preserve the proof of a pre-journal declaration and byte-identical
         * historical exports when a fresh File ID reuses the path. */
        const uint8_t* old;
        int64_t        n = kv_get(g->s, writer, p->key, sizeof p->key, &old);
        if (n != sizeof p->value
            && (n != KV_E_NOTFOUND
                || kv_put(g->s, writer, p->key, sizeof p->key, p->value, sizeof p->value) < 0))
            return 0;
    }
    return 1;
}

static int save_provenance(struct graph* g, int64_t writer, const struct session* s) {
    (void)s;
    return write_provenance(g, writer, 0);
}
static void retire_asset_session(void) {
    if (asset_session) {
        retired_asset_session = (uint64_t)asset_session;
        if (cell_cap_drop(asset_session) < 0)
            fail("drop source asset session");
        asset_session = 0;
        pin_recovery.until = 0;
        pin_recovery.op = 0;
    }
}
/* Consume the one-shot request and restore credit before calling fs. A
 * renewal can arrive on the same channel while the pin is being resolved. */
static int64_t take_load_request(const struct sys_event* e, uint32_t index, uint8_t digest[32]) {
    if (!asset_updates || e->endpoint != (uint64_t)asset_updates || e->kind != SYS_EVENT_MESSAGE
        || e->size != 32 || e->ncaps != 1)
        return 0;
    int64_t reply = (int64_t)e->caps[0];
    memcpy(digest, e->payload, 32);
    cell_event_remove(index);
    cell_msg_recv(asset_updates, 1);
    return reply;
}
static void reply_load(int64_t reply, int64_t mem) {
    int64_t status = mem < 0 ? mem : 0;
    if (cell_msg_send(
            reply, &status, sizeof status, mem < 0 ? NULL : &mem, mem < 0 ? 0 : 1, SYS_MSG_NOW)
            < 0
        && mem >= 0)
        cell_assert(cell_cap_drop(mem) == 0);
    cell_assert(cell_cap_drop(reply) == 0);
}
/* Only init can deliver a replacement session on this private channel. */
static int asset_event(const struct sys_event* e) {
    if (asset_updates && e->endpoint == (uint64_t)asset_updates) {
        if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof asset_scope && e->ncaps == 1
            && !memcmp(e->payload, &asset_scope, sizeof asset_scope))
        {
            retire_asset_session();
            asset_session = (int64_t)e->caps[0];
            asset_renew_at = 0;
            recover_asset_pins = asset_scope != 0;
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
    if (e->endpoint == (uint64_t)asset_session && pin_recovery.until && e->kind == SYS_EVENT_MESSAGE
        && !e->ncaps && e->size >= sizeof pin_recovery.reply)
    {
        memcpy(&pin_recovery.reply, e->payload, sizeof pin_recovery.reply);
        pin_recovery.until = 0;
        return 1;
    }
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
            uint8_t digest[32];
            int64_t reply = take_load_request(e, i, digest);
            if (reply) {
                reply_load(reply, SYS_E_BUSY);
                break;
            }
            asset_event(e);
            cell_event_remove(i);
            return asset_session != 0;
        }
        if (!request_asset_session(now))
            return 0;
    }
    return 0;
}
static int fs_send(struct fs_message* q, const char* name, uint32_t len, int64_t* gift) {
    struct {
        struct fs_message q;
        uint8_t           tail[2048];
    } wire = { .q = *q };
    if (!asset_session || len > sizeof wire.tail)
        return 0;
    uint32_t size = sizeof *q;
    if (len <= 15) {
        if (len)
            memcpy(wire.q.path, name, len);
        ((uint8_t*)wire.q.path)[15] = (uint8_t)len;
    } else {
        wire.q.path[0] = sizeof wire.q.path;
        wire.q.path[1] = UINT64_C(0x4000000000000000) | len;
        memcpy(wire.tail, name, len);
        size += len;
    }
    uint64_t until = fs_wait_until();
    int64_t  sent;
    do {
        sent = cell_msg_send(asset_session, &wire, size, gift, gift ? 1 : 0, SYS_MSG_NOW);
    } while (sent == SYS_E_FULL && build_now() < until);
    if (!sent && gift)
        *gift = 0;
    return sent == 0;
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
static int fs_exchange(
    struct fs_message* q,
    const char*        path,
    struct fs_result*  result,
    int64_t*           memory,
    int64_t*           gift) {
    if (!asset_session)
        return 0;
    /* A private operation shares the channel with background pin recovery.
     * Consume its reply before sending another request on this session. */
    if (pin_recovery.until) {
        uint64_t until = fs_wait_until();
        if (!fs_receive(
                &pin_recovery.reply, NULL, pin_recovery.until < until ? pin_recovery.until : until))
            return 0;
        pin_recovery.until = 0;
    }
    uint32_t len = path ? (uint32_t)strlen(path) : 0;
    if (len > 2048) {
        struct fs_message prefix = { .op = FPREFIX };
        if (!fs_send(&prefix, path, 2048, NULL)) {
            retire_asset_session();
            return 0;
        }
        path += 2048;
        len -= 2048;
    }
    cell_msg_recv(asset_session, 1);
    if (!fs_send(q, path, len, gift)) {
        retire_asset_session();
        return 0;
    }
    uint64_t until =
        (q->op == FSHARE_EXPORT || q->op == FSHARE_FETCH) && install_deadline
            ? install_deadline
            : fs_wait_until();
    return fs_receive(result, memory, until);
}
static int fs_call(
    struct fs_message* q, const char* path, struct fs_result* result, int64_t* memory) {
    return fs_exchange(q, path, result, memory, NULL);
}
/* Start a private lookup with no handles from a previous session. A retired
 * selection can be replaced once by init, which supplies the configured scope. */
static int begin_asset_lookup(struct fs_message* q, const char* path, struct fs_result* r) {
    if (!ensure_asset_session())
        return 0;
    uint64_t until = fs_wait_until();
    if (fs_call(q, path, r, NULL)) {
        if (r->status != FSTALE)
            return 1;
        retire_asset_session();
    } else if (build_now() >= until) {
        return 0;
    }
    /* Background pin recovery may already have consumed Stale and closed the session. */
    return ensure_asset_session() && fs_call(q, path, r, NULL);
}
static int close_asset(struct fs_token token, int mode, struct fs_result* r) {
    struct fs_message q = { .op = FCLOSE, .file = token, .mode = mode };
    return asset_session && fs_call(&q, NULL, r, NULL) && !r->status;
}
static int write_asset(
    const char*             path,
    const uint8_t*          bytes,
    uint32_t                size,
    const struct fs_result* previous,
    const uint8_t           request[16]) {
    struct fs_message open = {
        .op = path ? FOPEN : FLOOKUP,
        .offset = path ? 0 : previous->id,
        .mode = previous->status == FMISSING ? FWRITE | FEXCLUSIVE : FWRITE,
        .expected = previous->revision
    };
    if (!path)
        memcpy(open.filesystem, previous->filesystem, sizeof open.filesystem);
    struct fs_result r;
    if (!fs_call(&open, path, &r, NULL) || r.status)
        return 0;
    struct fs_token writer = r.file;
    if (previous->id && r.id != previous->id) {
        close_asset(writer, FDISCARD, &r);
        return 0;
    }
    struct fs_message close = {
        .op = FCLOSE,
        .file = writer,
        .mode = FSYNC_SAVE,
        .client = get64(request),
        .number = get64(request + 8),
        .count = size
    };
    int64_t gift = 0;
    if (size) {
        uint64_t pages = ((uint64_t)size + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1);
        int64_t  mem = cell_mem_create(pages);
        if (mem >= 0) {
            uint8_t* payload = cell_mem_map(mem, NULL);
            if (payload) {
                memcpy(payload, bytes, size);
                gift = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
            }
            cell_assert(cell_cap_drop(mem) == 0);
        }
        if (gift <= 0) {
            close_asset(writer, FDISCARD, &r);
            return 0;
        }
        close.memory.tag = 1;
    }
    int replied = fs_exchange(&close, NULL, &r, NULL, gift ? &gift : NULL);
    if (gift > 0)
        cell_assert(cell_cap_drop(gift) == 0);
    if (!replied)
        return -1; /* recover by request ID before another close */
    if (!r.status)
        return 1;
    close_asset(writer, FDISCARD, &r);
    return 0;
}
static int retain_file(const char* name, const char* path, struct asset_binding* binding) {
    struct fs_message open = { .op = FOPEN, .mode = FREAD };
    struct fs_result  r;
    if (!begin_asset_lookup(&open, path, &r) || r.status > FMISSING)
        return 0;
    if (r.status)
        return 0;
    struct fs_token   reader = r.file;
    struct fs_message retain = { .op = FRETAIN, .file = reader };

    int ok = !memcmp(r.descriptor, "GRDNBLB1", 8) && fs_call(&retain, NULL, &r, NULL) && !r.status;
    if (ok) {
        memcpy(binding->digest, r.descriptor + 32, 32);
        binding->length = get64(r.descriptor + 8);
        binding->bound = 1;
        if (pending_count == RESOURCES_MAX) {
            close_asset(reader, 0, &r);
            return 0;
        }
        sha256(name, strlen(name), pending_declarations[pending_count]);
        struct provenance* p = &pending_assets[pending_count++];
        path_provenance(p->key, r.filesystem, path, binding);
        put64(p->value, (uint64_t)r.id);
        memcpy(p->value + 8, r.blob, 32);
        graph.save_assets = save_provenance;
    }
    return close_asset(reader, 0, &r) && ok;
}
#include "apps/source_save.h"
static int bind_file(
    const char*           ref,
    const char*           session,
    const char*           name,
    const char*           path,
    struct asset_binding* binding) {
    if (strcmp(ref, "main") || strcmp(session, "mirror"))
        return 0;
    if (!importing_mirror)
        return retain_file(name, path, binding);
    size_t len = strlen(path);
    for (uint32_t i = 0; i < import_asset_count; i++) {
        struct imported_asset* asset = &import_assets[i];
        if (asset->path_len != len || memcmp(asset->path, path, len))
            continue;
        if (!asset->binding.bound) {
            sha256(asset->bytes, asset->size, asset->binding.digest);
            asset->binding.length = asset->size;
            asset->binding.bound = 1;
        }
        *binding = asset->binding;
        if (!asset_scope && system_asset(&catalog, asset->size, binding->digest))
            return 1; /* stock bytes need no working-file close */
        graph.stage_assets = stage_save;
        return 1;
    }
    return 0;
}
/* Private bindings are attached to the exact SDK or in-instance binary.
 * The public image contains only raw identities. The retained file proof
 * remains scoped to this instance's filesystem and working tree. */
struct resource_record {
    struct sys_asset_slot slot;
    uint8_t               path[32];
};
static int resource_record(struct checker* ck, uint32_t def, struct resource_record* record) {
    const struct node*          n = &ck->u->nodes[ck->defs[def].node];
    const struct asset_binding* asset = &ck->u->assets[n->b];
    char                        path[ASSET_PATH_MAX + 1];
    if (!asset->bound || !asset_path(ck->u, n, path))
        return 0;
    record->slot.size = asset->length;
    memcpy(record->slot.digest, asset->digest, 32);
    sha256(path, strlen(path), record->path);
    return 1;
}
static int bind_binary(struct checker* ck, const uint8_t binary[32], const uint8_t expected[32]) {
    uint32_t defs[RESOURCES_MAX], count = asset_slots(ck, defs);
    if (!count)
        return zero(expected, 32);
    static struct resource_record records[RESOURCES_MAX];
    struct sha256                 hash;
    sha256_init(&hash);
    for (uint32_t i = 0; i < count; i++) {
        if (!resource_record(ck, defs[i], &records[i]))
            return 0;
        sha256_update(&hash, &records[i].slot, sizeof records[i].slot);
    }
    struct sys_asset_footer footer = { .magic = SYS_ASSET_MAGIC, .count = count };
    if (!asset_binding_hash(ck, defs, count, footer.binding))
        return 0;
    uint8_t digest[32];
    sha256_update(&hash, &footer, sizeof footer);
    sha256_final(&hash, digest);
    if (memcmp(digest, expected, 32)) {
        out_put(
            graph.err, "source: executable resource manifest differs from the checked program\n");
        return 0;
    }
    uint8_t key[33] = { 'L' };
    memcpy(key + 1, binary, 32);
    uint32_t       bytes = count * sizeof *records;
    const uint8_t* old;
    int64_t        n = kv_get(graph.s, graph.r1, key, sizeof key, &old);
    if (n >= 0)
        return (uint64_t)n == bytes && !memcmp(old, records, bytes);
    if (n != KV_E_NOTFOUND)
        return 0;
    int64_t w = kv_begin_write(graph.s, 1);
    if (w < 0)
        return 0;
    if (kv_put(graph.s, w, key, sizeof key, (const uint8_t*)records, bytes) < 0) {
        kv_abort(graph.s, w);
        return 0;
    }
    if (kv_commit(graph.s, w) < 0)
        return 0;
    graph.changed = 1;
    return 1;
}
static int sdk_bind_binary(struct graph* g, const struct source_request* q) {
    uint8_t expected[32];
    uint8_t root[32];
    if (!graph_unhex(q->other, expected) || !graph_unhex(q->where, root))
        return 2;
    if (!graph_begin(g))
        return graph_end(g, 2);
    int status;
    if (q->flags & SOURCE_BIND_INSTALLED) {
        char name[DEF_STR_MAX];
        status = !share_pinned(g, root, SHARE_INSTALLED)
                      || share_walk(g, root, &closure, name) != SHARE_OK || strcmp(name, q->name)
                   ? 2
                   : 0;
    } else {
        /* Start with a fresh checker. Resolving the whole namespace here
         * would leave other entries' dependencies in the program reach set. */
        status = graph_tree_read(g, root, 0);
        if (!status)
            status = run_program(g->ck, g->passes, q->name, 1, NULL);
    }
    if (!status && !bind_binary(g->ck, q->base, expected))
        status = 2;
    return graph_end(g, status);
}

/* Source's local pin roots govern offline lookups. Only the FS receipt for
 * explicitly public bytes can satisfy SHARE_MAP, including on a session
 * which has no working-tree grant. */
static int shared_root(const struct sys_asset_slot* slot) {
    int64_t reader = kv_begin_read(graph.s, 1);
    if (reader < 0)
        return 0;
    uint8_t          prefix = 'I';
    struct kv_cursor c;
    int64_t          r = kv_seek(graph.s, reader, &c, &prefix, 1);
    int              found = 0;
    while (!found && r == 0 && c.key_len == 33 && c.key[0] == prefix) {
        if (c.value_len > RESOURCES_MAX * 40 || c.value_len % 40)
            break;
        for (uint32_t i = 0; i < c.value_len; i += 40) {
            if (get64(c.value + i) == slot->size && !memcmp(c.value + i + 8, slot->digest, 32)) {
                found = 1;
                break;
            }
        }
        r = kv_next(graph.s, &c);
    }
    kv_end_read(graph.s, reader);
    return found;
}

static const uint8_t* mapped_resource(
    struct fs_message* q, const struct sys_asset_slot* slot, int64_t* handle) {
    struct fs_result r;
    int64_t          mem = 0;
    if (!fs_call(q, NULL, &r, &mem) || r.status || !mem)
        return NULL;
    struct sys_mem_info info;
    const uint8_t*      bytes = cell_mem_map(mem, &info);
    uint8_t             digest[32];
    if (bytes && !(info.rights & SYS_RIGHT_WRITE) && slot->size <= info.size
        && get64(r.descriptor + 8) == slot->size)
    {
        sha256(bytes, slot->size, digest);
        if (!memcmp(digest, slot->digest, 32)) {
            *handle = mem;
            return bytes;
        }
    }
    cell_assert(cell_cap_drop(mem) == 0);
    return NULL;
}

static const uint8_t* retained_bytes(
    const struct resource_record* asset, int64_t* handle, int installing) {
    const uint8_t* public = system_asset(&catalog, asset->slot.size, asset->slot.digest);
    if (public)
        return public;
    struct fs_message grant = { .op = FGRANT_INFO };
    struct fs_result  r;
    if (!ensure_asset_session())
        return NULL;
    if (installing || shared_root(&asset->slot)) {
        struct fs_message shared = { .op = FSHARE_MAP, .count = (int64_t)asset->slot.size };
        memcpy(shared.data, asset->slot.digest, 32);
        const uint8_t* bytes = mapped_resource(&shared, &asset->slot, handle);
        if (bytes)
            return bytes;
    }
    if (!asset_scope || !begin_asset_lookup(&grant, NULL, &r) || r.status || r.id != asset_scope)
        return NULL;
    struct provenance p;
    provenance_key(p.key, r.filesystem, asset->path, asset->slot.digest, asset->slot.size);
    int64_t reader = kv_begin_read(graph.s, 1);
    if (reader < 0)
        return NULL;
    const uint8_t* record;
    int64_t        n = kv_get(graph.s, reader, p.key, sizeof p.key, &record);
    if (n == sizeof p.value)
        memcpy(p.value, record, sizeof p.value);
    kv_end_read(graph.s, reader);
    if (n != sizeof p.value)
        return NULL;
    struct fs_message q = { .op = FMAP_PIN, .offset = (int64_t)get64(p.value) };
    memcpy(q.filesystem, r.filesystem, 16);
    memcpy(q.data, p.value + 8, 32);
    return mapped_resource(&q, &asset->slot, handle);
}

/* Installation checks the local closure before the installed pin is committed.
 * Map and release each reachable slot independently, without gathering a bundle. */
static int verify_local_assets(struct checker* ck) {
    /* share_walk loaded only this closure. A named program reachable through
     * prog has its own executable slots and belongs to the installation too. */
    for (uint32_t d = 1; d < ck->def_count; d++) {
        if (ck->defs[d].kind != D_RESOURCE)
            continue;
        struct resource_record slot;
        int64_t                mem = 0;
        if (build_now() >= install_deadline || !resource_record(ck, d, &slot)
            || !retained_bytes(&slot, &mem, 1))
            return 0;
        if (mem)
            cell_assert(cell_cap_drop(mem) == 0);
    }
    return build_now() < install_deadline;
}

/* The operator names the public audience explicitly. A source hash and an
 * authoring grant alone never export a working-file body. */
static int export_public;
static int export_asset(struct checker* ck, const struct share_asset* asset, struct fs_message* q) {
    int64_t        mem = 0;
    const uint8_t* bytes = system_asset(&catalog, asset->size, asset->digest);
    if (!bytes) {
        if (!export_public) {
            out_put(graph.err, "source: publishing these bytes requires --export-public\n");
            return 0;
        }
        for (uint32_t d = 1; d < ck->def_count && !bytes; d++) {
            struct resource_record record;
            if (ck->defs[d].kind == D_RESOURCE && resource_record(ck, d, &record)
                && record.slot.size == asset->size
                && !memcmp(record.slot.digest, asset->digest, 32))
                bytes = retained_bytes(&record, &mem, 0);
        }
    }
    if (!bytes)
        return 0;
    if (!mem) {
        mem = cell_mem_create(cell_asset_memory_size(asset->size));
        if (mem < 0)
            return 0;
        void* dest = cell_mem_map(mem, NULL);
        if (!dest) {
            cell_assert(cell_cap_drop(mem) == 0);
            return 0;
        }
        memcpy(dest, bytes, asset->size);
    }
    int64_t gift = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    cell_assert(cell_cap_drop(mem) == 0);
    if (gift < 0)
        return 0;
    struct fs_result r;
    q->memory.tag = 1;
    int ok = fs_exchange(q, NULL, &r, NULL, &gift);
    if (!ok || r.status) {
        out_printf(
            graph.err,
            "source: filesystem public export failed (status %d)\n",
            ok ? (int)r.status : -1);
        ok = 0;
    }
    if (gift > 0)
        cell_assert(cell_cap_drop(gift) == 0);
    return ok;
}

static int transfer_assets(struct checker* ck, const struct share_assets* assets, int publish) {
    if (!ensure_asset_session())
        return 0;
    install_deadline = build_now() + 90 * UINT64_C(1000000000);
    int ok = 1;
    for (uint32_t i = 0; ok && i < assets->count; i++) {
        const struct share_asset* a = &assets->entries[i];
        struct fs_message         q = {
            .op = publish ? FSHARE_EXPORT : FSHARE_FETCH, .count = (int64_t)a->size
        };
        struct fs_result r;
        memcpy(q.data, a->digest, 32);
        ok = a->size <= SYS_MEMORY_SIZE_MAX && build_now() < install_deadline
          && (publish ? export_asset(ck, a, &q) : fs_call(&q, NULL, &r, NULL) && !r.status);
    }
    install_deadline = 0;
    return ok;
}

/* Gather only the authorized slots. The child receives a single immutable
 * mapping, with no filesystem channel and no unrelated bytes. */
static int64_t load_resources(const uint8_t binary[32]) {
    uint8_t key[33] = { 'L' };
    memcpy(key + 1, binary, 32);
    int64_t reader = kv_begin_read(graph.s, 1);
    if (reader < 0)
        return SYS_E_BUSY;
    const uint8_t*                value;
    static struct resource_record slots[RESOURCES_MAX];
    int64_t                       n = kv_get(graph.s, reader, key, sizeof key, &value);
    int valid = n > 0 && (uint64_t)n <= sizeof slots && n % sizeof *slots == 0;
    if (valid)
        memcpy(slots, value, (size_t)n);
    kv_end_read(graph.s, reader);
    if (!valid)
        return SYS_E_RIGHTS;
    uint32_t count = (uint32_t)n / sizeof *slots;
    uint64_t size = 0;
    for (uint32_t i = 0; i < count; i++) {
        if (slots[i].slot.size > SYS_MEMORY_SIZE_MAX - size)
            return SYS_E_BOUNDS;
        size += slots[i].slot.size;
    }
    int64_t mem = cell_mem_create(cell_asset_memory_size(size));
    if (mem < 0)
        return mem;
    uint8_t* dst = cell_mem_map(mem, NULL);
    int64_t  result = SYS_E_FULL;
    if (dst) {
        uint64_t off = 0;
        uint32_t i = 0;
        for (; i < count; i++) {
            int64_t        pin = 0;
            const uint8_t* bytes = retained_bytes(&slots[i], &pin, 0);
            if (!bytes)
                break;
            memcpy(dst + off, bytes, slots[i].slot.size);
            off += slots[i].slot.size;
            if (pin)
                cell_assert(cell_cap_drop(pin) == 0);
        }
        result =
            i == count ? cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE) : SYS_E_RIGHTS;
    }
    cell_assert(cell_cap_drop(mem) == 0);
    return result;
}

static int export_assets(void) {
    struct unit* u = &graph.u;
    uint32_t     done[RESOURCES_MAX], count = 0;
    for (uint32_t d = 1; d < graph.ck->def_count; d++) {
        const struct node* n = &u->nodes[graph.ck->defs[d].node];
        if (n->kind != N_RESOURCE)
            continue;
        char path[ASSET_PATH_MAX + 1], other[ASSET_PATH_MAX + 1];
        if (!asset_path(u, n, path))
            return 0;
        const struct asset_binding* b = &u->assets[n->b];
        uint32_t                    i = 0;
        for (; i < count; i++) {
            const struct node* before = &u->nodes[done[i]];
            if (asset_path(u, before, other) && !strcmp(path, other)) {
                if (memcmp(u->assets[before->b].digest, b->digest, 32)
                    || u->assets[before->b].length != b->length)
                    return 0; /* a mirror has one physical file at this name */
                break;
            }
        }
        if (i < count)
            continue;
        done[count++] = graph.ck->defs[d].node;
        struct resource_record asset = { .slot.size = b->length };
        memcpy(asset.slot.digest, b->digest, 32);
        sha256(path, strlen(path), asset.path);
        int64_t        mem = 0;
        const uint8_t* bytes = retained_bytes(&asset, &mem, 0);
        if (!bytes)
            return 0;
        int ok = b->length <= UINT32_MAX
              && !export_file(&graph, path, (const char*)bytes, (uint32_t)b->length);
        if (mem && cell_cap_drop(mem) < 0)
            fail("drop retained asset mapping");
        if (!ok)
            return 0;
    }
    return 1;
}
