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
    struct sys_cap_slot memory; /* COPY_IMPORT, absent in source requests */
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
    FPUT = 3,
    FRECOVER = 7,
    FLOOKUP = 8,
    FCLOSE = 5,
    FPREFIX = 11,
    FRETAIN = 28,
    FMAP_PIN = 29,
    FGRANT_INFO = 30,
    FVERIFY_SAVE = 32,
    FRELEASE_SAVE = 33,
    FCOMPLETE_SAVE = 34
};
enum { FREAD = 1, FWRITE = 2, FEXCLUSIVE = 4, FSYNC_SAVE = 5, FDISCARD = 2, FMISSING = 1 };
static int      importing_mirror, recover_asset_pins;
static int64_t  asset_session, asset_updates;
static uint64_t retired_asset_session;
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
    }
}
/* Only init can deliver a replacement session on this private channel. */
static int asset_event(const struct sys_event* e) {
    if (asset_updates && e->endpoint == (uint64_t)asset_updates) {
        if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof asset_scope && e->ncaps == 1
            && !memcmp(e->payload, &asset_scope, sizeof asset_scope))
        {
            retire_asset_session();
            asset_session = (int64_t)e->caps[0];
            recover_asset_pins = 1;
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
/* A timed-out exchange retires its endpoint so a late reply cannot be
 * mistaken for the next operation. Ask init for the same configured grant. */
static int ensure_asset_session(void) {
    if (asset_session)
        return 1;
    if (!asset_updates || cell_msg_send(asset_updates, NULL, 0, NULL, 0, SYS_MSG_NOW) < 0)
        return 0;
    uint64_t until = build_now() + 10 * UINT64_C(1000000000);
    while (build_now() < until) {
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
    }
    return 0;
}
static int fs_send(struct fs_message* q, const char* name, uint32_t len) {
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
    uint64_t until = build_now() + 10 * UINT64_C(1000000000);
    int64_t  sent;
    do {
        sent = cell_msg_send(asset_session, &wire, size, NULL, 0, SYS_MSG_NOW);
    } while (sent == SYS_E_FULL && build_now() < until);
    return sent == 0;
}
static int fs_call(
    struct fs_message* q, const char* path, struct fs_result* result, int64_t* memory) {
    if (!asset_session)
        return 0;
    uint32_t len = path ? (uint32_t)strlen(path) : 0;
    if (len > 2048) {
        struct fs_message prefix = { .op = FPREFIX };
        if (!fs_send(&prefix, path, 2048)) {
            retire_asset_session();
            return 0;
        }
        path += 2048;
        len -= 2048;
    }
    cell_msg_recv(asset_session, 1);
    if (!fs_send(q, path, len)) {
        retire_asset_session();
        return 0;
    }
    uint64_t until = build_now() + 10 * UINT64_C(1000000000);
    while (build_now() < until) {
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
    }
    retire_asset_session();
    return 0;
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
    for (uint32_t off = 0; off < size;) {
        struct fs_message q = { .op = FPUT, .file = writer, .offset = off };
        q.count = size - off < sizeof q.data ? size - off : sizeof q.data;
        memcpy(q.data, bytes + off, (size_t)q.count);
        if (!fs_call(&q, NULL, &r, NULL) || r.status) {
            close_asset(writer, FDISCARD, &r);
            return 0;
        }
        off += (uint32_t)q.count;
    }
    struct fs_message close = {
        .op = FCLOSE,
        .file = writer,
        .mode = FSYNC_SAVE,
        .client = get64(request),
        .number = get64(request + 8)
    };
    return fs_call(&close, NULL, &r, NULL) ? !r.status : -1;
}
static int retain_file(const char* name, const char* path, struct asset_binding* binding) {
    struct fs_message open = { .op = FOPEN, .mode = FREAD };
    struct fs_result  r;
    if (!ensure_asset_session() || !fs_call(&open, path, &r, NULL) || r.status > FMISSING)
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
        graph.stage_assets = stage_save;
        return 1;
    }
    return 0;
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
        /* The physical grant identifies the namespace even when its current
         * root carries an alias. Retained reads use the original proof. */
        struct fs_message grant = { .op = FGRANT_INFO };
        struct fs_result  r;
        if (!ensure_asset_session() || !fs_call(&grant, NULL, &r, NULL) || r.status
            || r.id != asset_scope)
            return 0;
        struct provenance p;
        path_provenance(p.key, r.filesystem, path, b);
        const uint8_t* record = NULL;
        int64_t        reader = kv_begin_read(graph.s, 1);
        if (reader < 0)
            return 0;
        int64_t nbytes = kv_get(graph.s, reader, p.key, sizeof p.key, &record);
        if (nbytes == sizeof p.value)
            memcpy(p.value, record, sizeof p.value);
        kv_end_read(graph.s, reader);
        if (nbytes != sizeof p.value)
            return 0;
        struct fs_message q = { .op = FMAP_PIN, .offset = (int64_t)get64(p.value) };
        memcpy(q.filesystem, r.filesystem, 16);
        memcpy(q.data, p.value + 8, 32);
        int64_t mem = 0;
        if (!b->bound || b->length > UINT32_MAX || !fs_call(&q, NULL, &r, &mem) || r.status || !mem)
            return 0;
        struct sys_mem_info info;
        const uint8_t*      bytes = cell_mem_map(mem, &info);
        uint8_t             digest[32];
        int ok = bytes && info.size >= b->length && !(info.rights & SYS_RIGHT_WRITE);
        if (ok) {
            sha256(bytes, b->length, digest);
            ok = !memcmp(digest, b->digest, 32)
              && !export_file(&graph, path, (const char*)bytes, (uint32_t)b->length);
        }
        if (cell_cap_drop(mem) < 0)
            fail("drop retained asset mapping");
        if (!ok)
            return 0;
    }
    return 1;
}
