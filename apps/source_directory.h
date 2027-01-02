/* A directory revision supplies exactly the selected files. The paths
 * and bodies below borrow the verified input only for this request. */
struct directory {
    struct files     sources[FILES_MAX];
    uint32_t         count;
    struct blob_file assets[BLOBS_MAX];
    const uint8_t*   bodies[BLOBS_MAX];
    uint32_t         sizes[BLOBS_MAX];
    uint32_t         asset_count;
};

static int directory_load(struct unit* u, void* arg) {
    struct directory* dir = arg;
    for (uint32_t i = 0; i < dir->count; i++)
        if (!files_load(u, &dir->sources[i]))
            return 0;
    u->blob_files = dir->assets;
    u->blob_count = dir->asset_count;
    return 1;
}

/* Whether the last reading stopped for want of a dependency, which a
 * fetch can bring, and not for what the files say. */
static bool dependency_missing;

/* The first line selects the language. Read the union once, even when
 * two exact imports share dependencies. The compiler passes start later. */
static int bindings(struct graph* g, const char* data, uint32_t size) {
    if (size < 3 || memcmp(data, "G1\n", 3)) {
        out_put(g->err, "source: bindings must start with G1 on its own line\n");
        return 0;
    }
    _Static_assert(32 * SHARE_OBJECTS <= sizeof *g->text, "roots fit in passes");
    uint8_t* roots = (uint8_t*)g->passes;
    uint32_t count = 0;
    for (uint32_t off = 3; off < size;) {
        const char* start = data + off;
        const char* end = memchr(start, '\n', size - off);
        if (!end || end - start <= 65 || end[-65] != ' ' || end - start - 65 >= DEF_STR_MAX
            || !graph_full_word((const uint8_t*)start, (uint32_t)(end - start - 65)))
            goto invalid;
        if (count == SHARE_OBJECTS) {
            out_put(g->err, "source: too many external bindings\n");
            return 0;
        }
        char hex[65];
        memcpy(hex, end - 64, 64);
        hex[64] = 0;
        if (!graph_unhex(hex, roots + 32 * count))
            goto invalid;
        count++;
        off = (uint32_t)(end - data) + 1;
    }
    if (!count)
        return 1;
    if (share_bind(g, roots, count, &closure) != SHARE_OK) {
        dependency_missing = true;
        out_put(g->err, "source: unavailable dependency in bindings\n");
        return 0;
    }
    uint32_t off = 3;
    for (uint32_t i = 0; i < count; i++) {
        char        name[DEF_STR_MAX];
        const char* space = memchr(data + off, ' ', size - off);
        if (!space || space - (data + off) >= DEF_STR_MAX)
            goto invalid;
        uint32_t n = (uint32_t)(space - (data + off));
        memcpy(name, data + off, n);
        name[n] = 0;
        const uint8_t* bound = graph_model_source(g, name);
        if (!bound || memcmp(bound, roots + 32 * i, 32)) {
            out_put3(g->err, "source: dependency name does not match the hash for ", name, "\n");
            return 0;
        }
        off += n + 66;
    }
    return 1;
invalid:
    out_put(g->err, "source: expected a full name and source hash per line in bindings\n");
    return 0;
}

static int directory_read(struct graph* g, struct files f, struct directory* dir) {
    char previous[SOURCE_PATH_MAX + 1] = { 0 };
    bool bound = false;
    dir->count = dir->asset_count = 0;
    dependency_missing = false;
    graph_model_clear(g->m);
    while (f.len) {
        char               path[SOURCE_PATH_MAX + 1];
        struct source_file h;
        struct files       frame = f;
        const char*        bytes;
        if (!next_file(&f, &h, path, &bytes) || strcmp(path, previous) <= 0)
            goto invalid;
        frame.len -= f.len;
        uint32_t padding = frame.len - sizeof h - h.path_len - h.len;
        if (frame.len % 8 || !zero(bytes + h.len, padding))
            goto invalid;
        for (uint32_t i = 0; i <= h.path_len; i++)
            if ((!i || path[i - 1] == '/') && (!path[i] || path[i] == '.' || path[i] == '/'))
                goto invalid;
        strcpy(previous, path);
        if (!strcmp(path, "bindings")) {
            if (!bindings(g, bytes, h.len))
                return 0;
            bound = true;
        } else if (h.path_len >= 2 && !strcmp(path + h.path_len - 2, ".g")) {
            if (dir->count == FILES_MAX
                || (h.path_len >= 9 && !strcmp(path + h.path_len - 9, ".binary.g")))
                goto invalid;
            dir->sources[dir->count++] = frame;
        } else {
            if (dir->asset_count == BLOBS_MAX)
                goto invalid;
            uint32_t          i = dir->asset_count++;
            struct blob_file* asset = &dir->assets[i];
            asset->path = bytes - h.path_len;
            asset->path_len = h.path_len;
            dir->bodies[i] = (const uint8_t*)bytes;
            dir->sizes[i] = h.len;
            uint8_t digest[32];
            sha256(bytes, h.len, digest);
            cell_blob_id(h.len, digest, asset->id);
        }
    }
    if (bound && dir->count)
        return 1;
invalid:
    out_put(g->err, "source: expected bindings and sorted, unique directory files within limits\n");
    return 0;
}

/* Source handles one request at a time. Hold the checked closure before
 * sealing its artwork. Never import unrelated files from the selection. */
static struct directory dir;
static int              hold_directory_assets(const struct share_assets* assets) {
    if (!hold_assets(assets)) {
        out_put(graph.err, "source: no storage here can hold the selected artwork\n");
        return 0;
    }
    for (uint32_t j = 0; j < assets->count; j++) {
        const uint8_t* id = assets->entries[j].id;
        for (uint32_t i = 0; i < dir.asset_count; i++) {
            if (memcmp(dir.assets[i].id, id, 32))
                continue;
            if (!retain_asset_bytes(id, dir.bodies[i], dir.sizes[i])) {
                out_put(graph.err, "source: cannot retain selected artwork\n");
                return 0;
            }
            break;
        }
    }
    return 1;
}

/* Say which of the directory's files differ from their short form, while they
 * are loaded and resolved. The build sees only definitions of the store. The
 * PART leaves the hash alone in the last reply. A form that does not fit has
 * nothing to be compared with. */
static void say_unformatted(struct unit* u) {
    char                      paths[SOURCE_UNFORMATTED_MAX];
    struct source_unformatted said = { 0 };
    uint32_t                  first = u->file_count - dir.count; /* after what bindings name */
    for (uint32_t i = 0; i < dir.count; i++) {
        struct files       f = dir.sources[i];
        struct source_file h;
        char               path[SOURCE_PATH_MAX + 1];
        const char*        bytes;
        if (!next_file(&f, &h, path, &bytes)
            || strcmp(path, u->paths + u->files[first + i].path) != 0)
            fail("a directory's files are not those that were loaded");
        fmt_file(u, first + i, FMT_SHORT);
        if (u->out_overflow || (u->out_len == h.len && !memcmp(u->out, bytes, h.len)))
            continue;
        said.count++;
        if (h.path_len < sizeof paths - said.size) {
            memcpy(paths + said.size, path, h.path_len);
            said.size += h.path_len;
            paths[said.size++] = '\n';
        }
    }
    answer_bytes(AGENT_SOURCE_OUT, (const char*)&said, sizeof said);
    answer_bytes(AGENT_SOURCE_OUT, paths, said.size);
    answer_send(SOURCE_PART, 0);
    wait_taken();
}

/* Say what `lang fmt` writes for one of the directory's files. */
static int say_form(struct graph* g, const char* path) {
    uint32_t external, names;
    int status = graph_directory(g, directory_load, &dir, DIRECTORY_CHECKED, &external, &names);
    if (status)
        return status;
    struct unit* u = &g->u;
    for (uint32_t f = external; f < u->file_count; f++) {
        if (strcmp(u->paths + u->files[f].path, path) != 0)
            continue;
        fmt_file(u, f, FMT_SHORT);
        if (u->out_overflow) {
            out_put3(g->err, "source: the standard layout of ", path, " is too long\n");
            return 2;
        }
        answer_bytes(AGENT_SOURCE_OUT, u->out, u->out_len);
        return 0;
    }
    out_put3(g->err, "source: no G file ", path, " among those that a build takes\n");
    return 2;
}

static int derive(struct graph* g, const struct source_request* q, struct files f) {
    uint8_t root[32], digest[32];
    sha256(f.at, f.len, digest);
    if (memcmp(digest, q->base, 32)) {
        out_put(g->err, "source: selected directory bytes changed\n");
        return 2;
    }
    struct kv_stat before;
    kv_stat(g->s, &before);
    if (!graph_begin(g) || !directory_read(g, f, &dir))
        return graph_end(g, 2);
    if (q->flags & SOURCE_FORMAT)
        return graph_end(g, say_form(g, q->name));
    int      status = graph_derive(g, q->name, directory_load, &dir, root);
    uint32_t program = q->flags & (SOURCE_LINK | SOURCE_BINARY);
    if (!status && program) {
        uint32_t d = names_full(g->ck, q->name);
        if (!d || g->ck->defs[d].kind != D_FN) {
            out_put3(g->err, "source: ", q->name, " is not a program\n");
            status = 2;
        } else
            say_unformatted(&g->u);
    }
    graph_end(g, status);
    if (status)
        return status;
    if (program) {
        /* START binds the artwork in this gateway turn, before COLLECT can
         * reach it. The definitions stay as an unpinned cache. The artwork
         * is a local put, which nothing removes (docs/blobs.md). */
        char              name[DEF_STR_MAX];
        enum share_result walked =
            graph_begin(g) ? share_walk(g, root, &closure, name) : SHARE_ERROR;
        bool alone = walked == SHARE_OK && !closure.assets.count
                  && !program_requirements(g->ck, NULL, 0) && !g->ck->defs[g->ck->root].bedrock;
        graph_end(g, 0);
        if (walked == SHARE_OK && program == SOURCE_BINARY) {
            if (alone)
                return source_build(g, q, NULL, root);
            out_put3(
                g->err,
                "source: ",
                q->name,
                " needs artwork, other programs or a Bedrock of its own\n");
            return 2;
        }
        if (walked != SHARE_OK || (closure.assets.count && !hold_directory_assets(&closure.assets)))
            return 2;
        memcpy(previewed, root, sizeof previewed);
        return source_build(g, q, NULL, root);
    }

    /* An active Add must compare its pending inventory at END before
     * another local install can clear it, including across reconnects. */
    bool same = !memcmp(peer.root, root, sizeof peer.root);
    if (same && (peer.fetching || ap_pending)) {
        out_put(g->err, "source: Add already in progress for this hash\n");
        return SYS_E_BUSY;
    }
    g->hold_assets = hold_directory_assets;
    install_deadline = build_now() + BUILD_RECEIPT_SECONDS * UINT64_C(1000000000);
    enum share_result result = share_pin(g, root, SHARE_INSTALLED, &closure);
    install_deadline = 0;
    g->hold_assets = hold_assets;
    if (result != SHARE_OK || store_settle(&before) != 0)
        return 2;
    checked_pin(root, &closure.assets);
    if (same)
        fetch_failed = 0;
    graph_print_hash(g, root);
    char hex[65];
    graph_hex(digest, hex);
    out_printf(g->out, "revision %s\n", hex);
    for (uint32_t i = 0; i < closure.count; i++) {
        graph_hex(closure.entries[i].hash, hex);
        out_printf(g->out, "object %s %u\n", hex, closure.entries[i].size);
    }
    for (uint32_t i = 0; i < closure.assets.count; i++) {
        char id[45];
        base58_encode32(closure.assets.entries[i].id, id);
        out_printf(g->out, "blob %s\n", id);
    }
    return 0;
}

static int64_t derive_files(const struct source_request* q) {
    if (!q->text)
        return SYS_E_INVALID;
    if (!(q->flags & SOURCE_CHUNK))
        return derive(&graph, q, (struct files){ (const uint8_t*)transfer, q->text });
    int64_t status = chunk_text(q, SOURCE_IMPORT_MAX);
    if (status)
        return status;
    status = derive(&graph, q, (struct files){ incoming.data, incoming.used });
    drop_import();
    return status;
}
