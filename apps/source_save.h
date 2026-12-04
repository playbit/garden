/* The private editor journal. The two immutable namespace roots describe
 * the whole edit, including ordinary G files in a mirror import. The
 * rows identify the selected declarations even when two files are equal. */
struct save_row {
    char              name[SOURCE_NAME_SIZE];
    uint8_t           prior[32], request[16], revision[24];
    struct provenance before, next;
};
struct save_intent {
    char    magic[8], session[8];
    uint8_t state, count, mirror, commit_state;
    uint8_t input[32], proof_version[8];
    uint8_t expected[32], proposed[32], before_base[32], base[32], other[32], result[32],
        committed[32];
    struct save_row rows[RESOURCES_MAX];
};
_Static_assert(offsetof(struct save_intent, rows) == 284, "GRDNSAV1 header");
_Static_assert(sizeof(struct save_row) == 938, "GRDNSAV1 selection");
enum { SAVE_PENDING, SAVE_DONE, SAVE_ABANDONED };
enum { IMPORT_UNCOMMITTED, IMPORT_COMMITTED, IMPORT_UNCHANGED };
static struct save_intent edit;
static struct fs_result   file_before[RESOURCES_MAX];
static uint8_t            file_requests[RESOURCES_MAX][16];
static char               selected_names[RESOURCES_MAX][SOURCE_NAME_SIZE];
static uint32_t           selected_count;
static int64_t            editor_file;

static int save_error(const char* message) {
    out_put3(graph.err, "source: ", message, "\n");
    return 2;
}
static void save_key_prefix(const uint8_t filesystem[16]) {
    save_key[0] = 'E';
    put64(save_key + 1, (uint64_t)asset_scope);
    memcpy(save_key + 9, filesystem, 16);
}
static int grant_key(const char* id) {
    struct fs_message grant = { .op = FGRANT_INFO };
    struct fs_result  r;
    if (!ensure_asset_session() || !fs_call(&grant, NULL, &r, NULL) || r.status
        || r.id != asset_scope)
        return 0;
    save_key_prefix(r.filesystem);
    if (!id)
        return 1;
    if (!*id) {
        struct fs_message lookup = { .op = FLOOKUP, .offset = asset_scope };
        if (!fs_call(&lookup, NULL, &r, NULL) || r.status)
            return 0;
        put64(save_key + 25, r.file.epoch[0] ? r.file.epoch[0] : r.file.epoch[1]);
        put64(save_key + 33, r.file.serial);
        return close_asset(r.file, 0, &r);
    }
    uint8_t bytes[32];
    char    hex[65] = { 0 };
    if (strlen(id) != 32)
        return 0;
    memcpy(hex, id, 32);
    memset(hex + 32, '0', 32);
    if (!graph_unhex(hex, bytes) || !get64(bytes) || !get64(bytes + 8))
        return 0;
    memcpy(save_key + 25, bytes, 16);
    return 1;
}
static size_t intent_size(void) {
    return offsetof(struct save_intent, rows) + edit.count * sizeof edit.rows[0];
}
static int load_edit(void) {
    const uint8_t* bytes;
    int64_t        len = kv_get(graph.s, graph.r1, save_key, sizeof save_key, &bytes);
    if (len == KV_E_NOTFOUND)
        return 0;
    if (len < (int64_t)offsetof(struct save_intent, rows) || len > (int64_t)sizeof edit)
        return -1;
    memcpy(&edit, bytes, (size_t)len);
    if (memcmp(edit.magic, "GRDNSAV1", 8) || memcmp(edit.session, "mirror\0", sizeof edit.session)
        || edit.count > RESOURCES_MAX || (size_t)len != intent_size() || edit.state > SAVE_ABANDONED
        || edit.mirror > 1 || edit.commit_state > IMPORT_UNCHANGED
        || (edit.commit_state
            && (!edit.mirror || edit.state != SAVE_DONE || zero(edit.committed, 32))))
        return -1;
    for (unsigned i = 0; i < edit.count; i++)
        if (!memchr(edit.rows[i].name, 0, sizeof edit.rows[i].name))
            return -1;
    return 1;
}
static int write_intent(void) {
    int64_t w = kv_begin_write(graph.s, 1);
    if (w < 0)
        return 0;
    if (kv_put(
            graph.s, w, save_key, sizeof save_key, (const uint8_t*)&edit, (uint32_t)intent_size())
        < 0)
    {
        kv_abort(graph.s, w);
        return 0;
    }
    if (kv_commit(graph.s, w) < 0)
        return 0;
    graph.changed = 1;
    return 1;
}
static int sync_edit(const struct kv_stat* before) {
    graph_end(&graph, 0);
    return store_settle(before) == 0 && graph_begin(&graph);
}
static int saved_receipt(const uint8_t id[16], int op, struct fs_result* r) {
    struct fs_message q = { .op = op, .client = get64(id), .number = get64(id + 8) };
    return fs_call(&q, NULL, r, NULL);
}
/* The scope-qualified private proof and public definition together identify
 * a prior selection. Absence has its own all-zero signature. */
static int prior_binding(const char* name, uint8_t signature[32], struct provenance* p) {
    memset(p, 0, sizeof *p);
    uint32_t d = names_full(graph.ck, name);
    if (!d) {
        memset(signature, 0, 32);
        return 1;
    }
    const struct node* n = &graph.u.nodes[graph.ck->defs[d].node];
    if (n->kind != N_RESOURCE) {
        memcpy(signature, graph_source_id(&graph, d), 32);
        return 1;
    }
    char path[ASSET_PATH_MAX + 1];
    if (!asset_path(&graph.u, n, path))
        return 0;
    path_provenance(p->key, save_key + 9, path, &graph.u.assets[n->b]);
    const uint8_t* bytes;
    uint8_t        key[129];
    uint8_t        name_hash[32];
    sha256(name, strlen(name), name_hash);
    declaration_key(key, name_hash, p->key);
    int64_t nbytes = kv_get(graph.s, graph.r1, key, sizeof key, &bytes);
    if (nbytes == KV_E_NOTFOUND)
        nbytes = kv_get(graph.s, graph.r1, p->key, sizeof p->key, &bytes);
    const struct asset_binding* asset = &graph.u.assets[n->b];
    if (nbytes == sizeof p->value) {
        memcpy(p->value, bytes, sizeof p->value);
    } else if (
        nbytes == KV_E_NOTFOUND && asset->bound
        && system_asset(&catalog, asset->length, asset->digest))
    {
        /* A stock-only import selected these public bytes before it had a FileRef. */
        memset(p->key, 0, sizeof p->key);
    } else {
        return 0;
    }
    memcpy(signature, graph_source_id(&graph, d), 32);
    return 1;
}
/* A private-only commit can follow a newer public head when its edited
 * resource declarations still match. Unrelated definitions come from head. */
static int private_edits(struct graph* g, const struct session* s, const uint8_t* next) {
    if (strcmp(s->name, "mirror") || strcmp(s->ref, "main"))
        return 0;
    struct kv_cursor c;
    int64_t          r = kv_seek(g->s, g->r1, &c, (const uint8_t*)"U", 1);
    if (r || c.key_len != 129 || c.key[0] != 'U')
        return !r || r == KV_E_NOTFOUND ? 0 : -1;
    if (!next)
        return 1;
    if (graph_tree_read(g, s->root, 1))
        return -1;
    uint8_t  ids[RESOURCES_MAX][32];
    uint32_t count = 0;
    for (uint32_t d = 1; d < g->ck->def_count; d++) {
        if (g->u.nodes[g->ck->defs[d].node].kind != N_RESOURCE)
            continue;
        char name[DEF_STR_MAX];
        def_str(g->ck, d, name);
        uint8_t prefix[33] = { 'U' };
        sha256(name, strlen(name), prefix + 1);
        r = kv_seek(g->s, g->r1, &c, prefix, sizeof prefix);
        if (r && r != KV_E_NOTFOUND)
            return -1;
        if (!r && c.key_len == 129 && !memcmp(c.key, prefix, sizeof prefix)) {
            if (count == RESOURCES_MAX || strlen(name) >= sizeof selected_names[0])
                return -1;
            memcpy(selected_names[count], name, strlen(name) + 1);
            memcpy(ids[count++], graph_source_id(g, d), 32);
        }
    }
    struct commit base;
    if (!graph_commit_get(g, g->r0, s->base, &base))
        return -1;
    if (memcmp(s->root, base.root, 32)) {
        /* Public edits of these resources go through the ordinary merge.
         * Preserve selections whose public declaration is unchanged. */
        if (graph_tree_read(g, base.root, 1))
            return -1;
        for (uint32_t i = 0; i < count; i++) {
            uint32_t d = names_full(g->ck, selected_names[i]);
            if (!d || memcmp(ids[i], graph_source_id(g, d), 32))
                selected_names[i][0] = 0;
        }
    }
    if (graph_tree_read(g, next, 1))
        return -1;
    for (uint32_t i = 0; i < count; i++) {
        if (!selected_names[i][0])
            continue;
        uint32_t d = names_full(g->ck, selected_names[i]);
        if (!d || memcmp(ids[i], graph_source_id(g, d), 32)) {
            save_error("main changed a privately edited declaration; reconcile the working tree");
            return -1;
        }
    }
    return 1;
}
static int move_resource(
    struct graph* g, int64_t writer, const struct node* n, const char* from, const char* to) {
    char path[ASSET_PATH_MAX + 1];
    if (!asset_path(&g->u, n, path))
        return 0;
    const struct asset_binding* b = &g->u.assets[n->b];
    uint8_t                     key[129];
    key[0] = 'D';
    sha256(path, strlen(path), key + 33);
    memcpy(key + 65, b->digest, 32);
    put64(key + 97, b->length);
    uint8_t target[32];
    sha256(to, strlen(to), target);
    /* Clear stale destination proofs first, including grants for which the
     * original name used the legacy A proof. Read from the frozen snapshot. */
    for (unsigned copy = 0; copy < 2; copy++) {
        const char* name = copy ? from : to;
        sha256(name, strlen(name), key + 1);
        struct kv_cursor c;
        int64_t          r = kv_seek(g->s, g->r1, &c, key, 105);
        while (!r && c.key_len == sizeof key && !memcmp(c.key, key, 105)) {
            if (c.value_len != 40 || !change_declaration(g, writer, c.key, NULL, 0))
                return 0;
            if (copy) {
                uint8_t dest[129];
                memcpy(dest, c.key, sizeof dest);
                memcpy(dest + 1, target, 32);
                if (!change_declaration(g, writer, dest, c.value, 0))
                    return 0;
            }
            r = kv_next(g->s, &c);
        }
        if (r < 0 && r != KV_E_NOTFOUND)
            return 0;
    }
    return 1;
}
/* The rebuilt tree carries each resource's public binding. Transfer its private
 * proofs from the old name in the same writer that publishes the session. */
static int move_provenance(struct graph* g, int64_t writer, const struct session* s) {
    const char* from = asset_request->name;
    const char* to = asset_request->other;
    if (!g->u.asset_count || strcmp(s->ref, "main") || !strcmp(from, to))
        return 1;
    size_t len = strlen(to);
    for (uint32_t d = 1; d < g->ck->def_count; d++) {
        const struct node* n = &g->u.nodes[g->ck->defs[d].node];
        if (n->kind != N_RESOURCE)
            continue;
        char name[DEF_STR_MAX], old[DEF_STR_MAX];
        def_str(g->ck, d, name);
        if (strncmp(name, to, len) || (name[len] && name[len] != '.'))
            continue;
        int bytes = snprintf(old, sizeof old, "%s%s", from, name + len);
        if (bytes < 0 || (size_t)bytes >= sizeof old || !move_resource(g, writer, n, old, name))
            return 0;
    }
    return 1;
}
/* Once fs has transferred or released every pin, shrink the outcome to
 * its header. A terminal journal with rows still owes this handoff. */
static int clear_terminal_rows(void) {
    struct kv_stat before;
    kv_stat(graph.s, &before);
    edit.count = 0;
    return write_intent() && sync_edit(&before);
}
static int close_pending_pins(void) {
    if (!edit.count)
        return 1;
    for (unsigned i = 0; i < edit.count; i++) {
        struct fs_result r;
        const uint8_t*   id = edit.rows[i].request;
        if (!saved_receipt(id, edit.state == SAVE_DONE ? FCOMPLETE_SAVE : FRELEASE_SAVE, &r)
            || r.status)
            return 0;
    }
    return clear_terminal_rows();
}

static void send_pin_request(int op, const uint8_t* request) {
    struct fs_message q = { .op = op };
    if (request) {
        q.client = get64(request);
        q.number = get64(request + 8);
    }
    cell_msg_recv(asset_session, 1);
    if (cell_msg_send(asset_session, &q, sizeof q, NULL, 0, SYS_MSG_NOW) < 0) {
        retire_asset_session();
        return;
    }
    pin_recovery.op = op;
    pin_recovery.until = build_now() + FS_WAIT_NS;
}
/* Reopen the entry from a fresh reader after each reply. A foreground retry
 * can clear its rows or record the accepted mirror commit between replies. */
static void advance_pin_handoffs(int completed) {
    uint32_t seek_len = 25;
    if (completed == FGRANT_INFO) {
        save_key_prefix(pin_recovery.reply.filesystem);
    } else {
        memcpy(save_key, pin_recovery.key, sizeof save_key);
        seek_len = sizeof save_key;
        int found = load_edit();
        if (found < 0)
            return;
        if (found && edit.count) {
            if (edit.state != (completed == FCOMPLETE_SAVE ? SAVE_DONE : SAVE_ABANDONED)
                || pin_recovery.row >= edit.count)
                return;
            if (++pin_recovery.row < edit.count) {
                send_pin_request(completed, edit.rows[pin_recovery.row].request);
                return;
            }
            if (!clear_terminal_rows())
                return;
        }
    }

    struct kv_cursor c;
    int64_t          r = kv_seek(graph.s, graph.r1, &c, save_key, seek_len);
    while (!r && c.key_len == sizeof save_key && !memcmp(c.key, save_key, 25)) {
        if (c.value_len >= offsetof(struct save_intent, rows)
            && c.value[offsetof(struct save_intent, state)] != SAVE_PENDING
            && c.value[offsetof(struct save_intent, count)] != 0)
        {
            memcpy(save_key, c.key, sizeof save_key);
            if (load_edit() != 1)
                return;
            memcpy(pin_recovery.key, save_key, sizeof save_key);
            pin_recovery.row = 0;
            send_pin_request(
                edit.state == SAVE_DONE ? FCOMPLETE_SAVE : FRELEASE_SAVE, edit.rows[0].request);
            return;
        }
        r = kv_next(graph.s, &c);
    }
    if (!r || r == KV_E_NOTFOUND)
        recover_asset_pins = 0;
}
static void poll_pin_handoffs(void) {
    uint64_t now = build_now();
    if (pin_recovery.until) {
        if (now < pin_recovery.until)
            return;
        if (fs_receive(&pin_recovery.reply, NULL, 0))
            pin_recovery.until = 0;
    }
    if (!asset_session) {
        if (asset_updates)
            request_asset_session(now);
        return;
    }
    if (!pin_recovery.op) {
        send_pin_request(FGRANT_INFO, NULL);
        return;
    }
    int completed = pin_recovery.op;
    pin_recovery.op = 0;
    if (pin_recovery.reply.status
        || (completed == FGRANT_INFO && pin_recovery.reply.id != asset_scope))
        return;
    if (graph_begin(&graph))
        advance_pin_handoffs(completed);
    graph_end(&graph, 0);
}
static int save_outcome(struct graph* g, int64_t w, const struct session* s) {
    int checkout = 0;
    if (edit.mirror && memcmp(edit.base, edit.before_base, 32)) {
        struct commit base;
        if (!graph_commit_get(g, g->r0, s->base, &base))
            return 0;
        checkout = !memcmp(s->root, base.root, 32);
    }
    /* A retry may have merged the selection across an unrelated commit.
     * The conditional mirror commit belongs to this accepted session. */
    memcpy(edit.base, s->base, 32);
    memcpy(edit.other, s->other, 32);
    return (!edit.mirror || graph_conflicts_delete(g, w, edit.session))
        && write_provenance(g, w, checkout) && proof_version(g, w, edit.proof_version)
        && kv_put(
               g->s, w, save_key, sizeof save_key, (const uint8_t*)&edit, (uint32_t)intent_size())
               >= 0;
}
static int verify_saved_rows(void) {
    pending_count = 0;
    for (unsigned i = 0; i < edit.count; i++) {
        const struct save_row* row = &edit.rows[i];
        struct provenance*     p = &pending_assets[pending_count++];
        sha256(row->name, strlen(row->name), pending_declarations[i]);
        *p = row->next;
        struct fs_result r;
        if (!saved_receipt(row->request, FVERIFY_SAVE, &r) || r.status || r.id < 1
            || memcmp(r.filesystem, p->key + 9, 16) || memcmp(r.descriptor, "GRDNBLB1", 8)
            || memcmp(r.descriptor + 32, p->key + 57, 32)
            || get64(r.descriptor + 8) != get64(p->key + 89)
            || (get64(p->value) && (uint64_t)r.id != get64(p->value)))
            return 0;
        put64(p->value, (uint64_t)r.id);
        memcpy(p->value + 8, r.blob, 32);
    }
    return 1;
}
static int finish_edit(int abandon) {
    struct graph*  g = &graph;
    struct kv_stat before;
    kv_stat(g->s, &before);
    if (edit.state == SAVE_PENDING && abandon) {
        edit.state = SAVE_ABANDONED;
        if (!write_intent() || !sync_edit(&before))
            return save_error("could not record abandonment");
    }
    if (edit.state != SAVE_PENDING) {
        if (!close_pending_pins())
            return save_error("save outcome recorded; pending pin release needs retry");
        if (edit.state == SAVE_DONE) {
            graph_print_hash(g, edit.result);
            return 0;
        }
        return abandon ? 0 : save_error("save abandoned");
    }
    struct session s;
    if (!graph_session_named(g, edit.session, &s) || strcmp(s.ref, "main")
        || memcmp(s.other, edit.other, 32))
        return save_error("file saved. Source update pending: working tree changed");
    int moving_base = memcmp(edit.before_base, edit.base, 32) != 0;
    if (moving_base
        && (memcmp(s.base, edit.before_base, 32) || memcmp(s.root, edit.expected, 32)
            || private_edits(g, &s, NULL) != 0))
        return save_error("file saved. Source update pending: mirror base changed");
    if (graph_tree_read(g, s.root, 1))
        return 2;
    for (unsigned i = 0; i < edit.count; i++) {
        uint8_t           sig[32];
        struct provenance p;
        if (!prior_binding(edit.rows[i].name, sig, &p) || memcmp(sig, edit.rows[i].prior, 32)
            || memcmp(&p, &edit.rows[i].before, sizeof p))
            return save_error("file saved. Source update pending: selected declaration changed");
    }
    memcpy(edit.result, edit.proposed, 32);
    if (memcmp(s.root, edit.expected, 32)) {
        uint8_t roots[3][32];
        memcpy(roots[0], edit.expected, 32);
        memcpy(roots[1], s.root, 32);
        memcpy(roots[2], edit.proposed, 32);
        if (!graph_merge_edit(g, roots))
            return save_error("file saved. Source update pending: conflicting edit");
        int64_t w = kvt_begin_write(&g->t, 0, g->now_ms);
        if (w < 0)
            return 2;
        if (!graph_tree_store(g, SOURCE_BOUND, edit.result)) {
            kvt_abort(&g->t, w);
            return 2;
        }
        if (kvt_commit(&g->t, w) < 0)
            return 2;
        g->changed = 1;
    }
    if (!verify_saved_rows())
        return save_error("source update pending: saved revision unavailable");
    memcpy(s.root, edit.result, 32);
    if (moving_base)
        memcpy(s.base, edit.base, 32);
    edit.state = SAVE_DONE;
    g->save_assets = save_outcome;
    int published = graph_session_put(g, &s);
    g->save_assets = NULL;
    if (!published || !sync_edit(&before))
        return 2;
    if (!close_pending_pins())
        return save_error("source updated; pending pin release needs retry");
    graph_print_hash(g, edit.result);
    return 0;
}
static int publish_editor_file(const struct source_request* q) {
    struct fs_result r;
    if (!saved_receipt(save_key + 25, FRECOVER, &r) || r.status > FMISSING)
        return save_error("cannot recover file close receipt");
    if (!r.status)
        return verify_saved_rows() ? 0 : save_error("saved revision unavailable");
    /* The intent reached disk before the close. Its input hash
     * covers the selection framing and the exact trailing bytes. */
    const struct save_row* row = &edit.rows[0];
    uint64_t               length = get64(row->next.key + 89);
    if (!edit.count || length >= q->text || !get64(row->next.value))
        return save_error("damaged editor intent");
    struct fs_result previous = { .id = (int64_t)get64(row->next.value) };
    memcpy(previous.filesystem, row->next.key + 9, 16);
    memcpy(&previous.revision, row->revision, sizeof previous.revision);
    const uint8_t* bytes = (const uint8_t*)transfer + q->text - length;
    int            closed = write_asset(NULL, bytes, (uint32_t)length, &previous, row->request);
    if (closed == 1)
        return 0;
    if (!saved_receipt(row->request, FRECOVER, &r) || r.status > FMISSING)
        return save_error("file close outcome unknown; recover the save request");
    if (!r.status)
        return verify_saved_rows() ? 0 : save_error("saved revision unavailable");
    if (!closed && finish_edit(1) == 0)
        return save_error("file close failed; source unchanged");
    return save_error("file close incomplete; recover the save request");
}
static int wanted_name(const char* name) {
    if (importing_mirror)
        return 1;
    for (uint32_t i = 0; i < selected_count; i++)
        if (!strcmp(name, selected_names[i]))
            return 1;
    return 0;
}
static int prepare_files(uint32_t primary[RESOURCES_MAX]) {
    for (uint32_t i = 0; i < import_asset_count; i++) {
        const struct imported_asset* a = &import_assets[i];
        primary[i] = i;
        if (!a->binding.bound)
            continue;
        char path[ASSET_PATH_MAX + 1];
        memcpy(path, a->path, a->path_len);
        path[a->path_len] = 0;
        struct fs_message open =
            importing_mirror
                ? (struct fs_message){ .op = FOPEN, .mode = FREAD }
                : (struct fs_message){ .op = FLOOKUP, .offset = editor_file };
        struct fs_result* f = &file_before[i];
        struct fs_result  closed;
        if (!fs_call(&open, importing_mirror ? path : NULL, f, NULL) || f->status > FMISSING
            || (!f->status && !close_asset(f->file, 0, &closed))
            || (!importing_mirror
                && (f->status || f->id != editor_file || memcmp(f->filesystem, save_key + 9, 16))))
            return save_error("cannot prepare files under the working-tree grant");
        if (f->status == FMISSING)
            continue;
        /* Different mirror paths can follow aliases to the same existing
         * file. One observed revision accepts one conditional close. */
        for (uint32_t j = 0; j < i; j++) {
            const struct imported_asset* other = &import_assets[j];
            if (!other->binding.bound || file_before[j].status || file_before[j].id != f->id)
                continue;
            if (a->size != other->size || memcmp(a->binding.digest, other->binding.digest, 32))
                return save_error("mirror paths select one FileRef with different bytes");
            if (memcmp(&file_before[j].revision, &f->revision, sizeof f->revision))
                return save_error("file changed during mirror preparation");
            primary[i] = primary[j];
            break;
        }
    }
    return 0;
}
/* Files whose selected bindings already match need no new publication.
 * Every other selected file has a recoverable, releasable publishing close. */
static int plan_closes(const uint32_t files[RESOURCES_MAX]) {
    uint8_t needs[RESOURCES_MAX] = { 0 };
    for (unsigned j = 0; j < edit.count; j++) {
        const struct save_row* row = &edit.rows[j];
        if (!edit.mirror || memcmp(&row->before, &row->next, sizeof row->before))
            needs[files[j]] = 1;
    }
    memset(file_requests, 0, sizeof file_requests);
    unsigned saves = 0;
    for (unsigned i = 0; i < import_asset_count; i++) {
        if (!needs[i])
            continue;
        if (!saves)
            memcpy(file_requests[i], save_key + 25, 16);
        else {
            uint8_t seed[20], digest[32];
            memcpy(seed, save_key + 25, 16);
            put32(seed + 16, saves);
            sha256(seed, sizeof seed, digest);
            memcpy(file_requests[i], digest, 16);
        }
        struct fs_result receipt;
        if (!saved_receipt(file_requests[i], FRECOVER, &receipt) || receipt.status != FMISSING)
            return 0;
        saves++;
    }
    unsigned count = 0;
    for (unsigned j = 0; j < edit.count; j++) {
        if (!needs[files[j]])
            continue;
        memcpy(edit.rows[j].request, file_requests[files[j]], 16);
        if (count != j)
            edit.rows[count] = edit.rows[j];
        count++;
    }
    edit.count = (uint8_t)count;
    return 1;
}
/* A repeated multi-file import supplies any bytes whose close never ran.
 * For published files even the lookup is by receipt. Missing closes retain
 * their original conditional revision (or exclusive creation). */
static int resume_import(const uint8_t root[32]) {
    if (!edit.mirror || memcmp(edit.proposed, root, 32))
        return save_error("request ID belongs to a different import");
    if (edit.state != SAVE_PENDING)
        return finish_edit(0);
    for (uint32_t i = 0; i < import_asset_count; i++) {
        struct imported_asset* a = &import_assets[i];
        if (!a->binding.bound)
            continue;
        uint8_t path_hash[32];
        sha256(a->path, a->path_len, path_hash);
        for (unsigned j = 0; j < edit.count; j++) {
            const struct save_row* row = &edit.rows[j];
            if (memcmp(path_hash, row->next.key + 25, 32))
                continue;
            struct fs_result r;
            if (!saved_receipt(row->request, FRECOVER, &r) || r.status > FMISSING)
                return save_error("cannot recover import receipt");
            if (r.status == FMISSING) {
                char path[ASSET_PATH_MAX + 1];
                memcpy(path, a->path, a->path_len);
                path[a->path_len] = 0;
                struct fs_result previous = { .id = (int64_t)get64(row->next.value) };
                previous.status = previous.id ? 0 : FMISSING;
                memcpy(&previous.revision, row->revision, 24);
                if (write_asset(path, a->bytes, a->size, &previous, row->request) != 1)
                    return save_error("file close incomplete; recover the save request");
            }
            break;
        }
    }
    return finish_edit(0);
}
static int stage_save(struct graph* g, struct session* s, const uint8_t root[32]) {
    g->stage_assets = NULL;
    if (strcmp(s->ref, "main") || strcmp(s->name, "mirror")
        || !grant_key(importing_mirror ? asset_request->name : asset_request->where))
        return save_error("asset save needs a request ID and the working-tree grant");
    struct kv_stat before;
    kv_stat(g->s, &before);
    int found = load_edit();
    if (found)
        return found > 0 ? resume_import(root) : save_error("damaged editor intent");
    memset(&edit, 0, sizeof edit);
    memcpy(edit.magic, "GRDNSAV1", 8);
    memcpy(edit.session, s->name, strlen(s->name));
    memcpy(edit.expected, s->root, 32);
    memcpy(edit.proposed, root, 32);
    edit.mirror = (uint8_t)importing_mirror;
    if (!edit.mirror)
        sha256(transfer, asset_request->text, edit.input);
    memcpy(edit.base, s->base, 32);
    memcpy(edit.other, s->other, 32);
    struct session old;
    uint32_t       primary[RESOURCES_MAX];
    if (!graph_session_named(g, s->name, &old) || prepare_files(primary))
        return 2;
    memcpy(edit.before_base, old.base, 32);
    uint32_t files[RESOURCES_MAX];
    for (uint32_t d = 1; d < g->ck->def_count; d++) {
        const struct node* n = &g->u.nodes[g->ck->defs[d].node];
        char               name[DEF_STR_MAX], path[ASSET_PATH_MAX + 1];
        if (n->kind != N_RESOURCE || !wanted_name(def_str(g->ck, d, name)))
            continue;
        if (!asset_path(&g->u, n, path) || edit.count == RESOURCES_MAX)
            return 2;
        uint32_t i = 0;
        if (importing_mirror)
            while (i < import_asset_count
                   && (strlen(path) != import_assets[i].path_len
                       || memcmp(path, import_assets[i].path, strlen(path))))
                i++;
        if (i == import_asset_count)
            return 2;
        files[edit.count] = primary[i];
        struct save_row* row = &edit.rows[edit.count++];
        memcpy(row->name, name, strlen(name) + 1);
        path_provenance(row->next.key, save_key + 9, path, &g->u.assets[n->b]);
        put64(row->next.value, file_before[i].status ? 0 : (uint64_t)file_before[i].id);
        memcpy(row->next.value + 8, file_before[i].blob, 32);
        memcpy(row->revision, &file_before[i].revision, 24);
    }
    if (graph_tree_read(g, old.root, 1))
        return 2;
    for (unsigned i = 0; i < edit.count; i++) {
        struct provenance p;
        struct save_row*  row = &edit.rows[i];
        if (!prior_binding(row->name, row->prior, &p))
            return save_error("cannot verify prior binding");
        row->before = p;
        if (p.key[0] && !memcmp(p.key + 25, row->next.key + 25, 32)
            && get64(p.value) != get64(row->next.value))
            return save_error(
                "the path selects a different file; explicitly rebind its declaration first");
    }
    if (!plan_closes(files))
        return save_error("cannot reserve file close request IDs");
    if (!edit.count && zero(s->other, 32) && !memcmp(old.root, root, 32)
        && !memcmp(old.base, s->base, 32))
    {
        edit.state = SAVE_DONE;
        memcpy(edit.result, root, 32);
        if (!proof_version(g, g->r1, edit.proof_version) || !write_intent())
            return save_error("could not record unchanged import");
        graph_print_hash(g, root);
        return 0;
    }
    if (!write_intent() || !sync_edit(&before))
        return save_error("could not persist editor intent");
    if (!importing_mirror)
        return asset_request->kind == SOURCE_SAVE_INTENT ? 0 : publish_editor_file(asset_request);
    for (uint32_t i = 0; i < import_asset_count; i++) {
        const struct imported_asset* a = &import_assets[i];
        if (!a->binding.bound || zero(file_requests[i], 16))
            continue;
        char path[ASSET_PATH_MAX + 1];
        memcpy(path, a->path, a->path_len);
        path[a->path_len] = 0;
        int closed = write_asset(path, a->bytes, a->size, &file_before[i], file_requests[i]);
        if (closed == 0) {
            if (finish_edit(1))
                return 2;
            return save_error("file close failed; source unchanged");
        }
        if (closed < 0)
            return save_error("file close outcome unknown; recover the save request");
    }
    return finish_edit(0);
}
static int editor_save(const struct source_request* q, struct session* s) {
    selected_count = 0;
    editor_file = 0;
    const uint8_t* p = (const uint8_t*)transfer;
    uint32_t       left = q->text;
    static char    first_path[ASSET_PATH_MAX + 1];
    while (left && *p) {
        const uint8_t* end = memchr(p, 0, left);
        if (!end || selected_count == RESOURCES_MAX || !graph_full_word(p, (uint32_t)(end - p))
            || (size_t)(end - p) >= SOURCE_NAME_SIZE)
            return save_error("invalid selected declaration");
        char* name = selected_names[selected_count++];
        memcpy(name, p, (size_t)(end - p) + 1);
        struct provenance proof;
        uint8_t           sig[32];
        if (!prior_binding(name, sig, &proof) || !proof.key[0])
            return save_error("missing selected resource");
        int64_t  id = (int64_t)get64(proof.value);
        uint32_t d = names_full(graph.ck, name);
        if (editor_file && editor_file != id)
            return save_error("selection names different logical files");
        if (!editor_file
            && !asset_path(&graph.u, &graph.u.nodes[graph.ck->defs[d].node], first_path))
            return 2;
        editor_file = id;
        left -= (uint32_t)(end - p) + 1;
        p = end + 1;
    }
    if (!left || !selected_count)
        return save_error("save needs selected declarations and bytes");
    struct imported_asset* a = &import_assets[0];
    *a = (struct imported_asset){
        .path = (const uint8_t*)first_path,
        .path_len = (uint32_t)strlen(first_path),
        .bytes = p + 1,
        .size = left - 1
    };
    sha256(a->bytes, a->size, a->binding.digest);
    a->binding.length = a->size;
    a->binding.bound = 1;
    import_asset_count = 1;
    for (uint32_t i = 0; i < selected_count; i++) {
        uint32_t d = names_full(graph.ck, selected_names[i]);
        graph.u.assets[graph.u.nodes[graph.ck->defs[d].node].b] = a->binding;
    }
    graph.stage_assets = stage_save;
    return graph_session_store(&graph, s, 0);
}
static int list_saves(void) {
    struct kv_cursor c;
    for (int64_t r = kv_seek(graph.s, graph.r1, &c, save_key, 25); !r; r = kv_next(graph.s, &c)) {
        if (c.key_len != sizeof save_key || memcmp(save_key, c.key, 25))
            break;
        if (c.value_len < offsetof(struct save_intent, rows))
            return 2;
        if (c.value[offsetof(struct save_intent, state)] == SAVE_PENDING
            || c.value[offsetof(struct save_intent, count)])
        {
            uint8_t h[32] = { 0 };
            char    id[65];
            memcpy(h, c.key + 25, 16);
            graph_hex(h, id);
            id[32] = 0;
            out_put3(graph.out, id, "\n", "");
        }
    }
    return 0;
}
static int resource_op(const struct source_request* q) {
    int query = q->kind == SOURCE_USERS || q->kind == SOURCE_BINDING || q->kind == SOURCE_SAVES;
    if (strcmp(q->session, "mirror") || !grant_key(query ? NULL : q->where))
        return save_error("need a valid request and the working-tree grant");
    if (q->kind == SOURCE_SAVES)
        return list_saves();
    if (q->kind == SOURCE_REBIND || q->kind == SOURCE_ABANDON) {
        if (load_edit() != 1)
            return save_error("no such save under the working-tree grant");
        return finish_edit(q->kind == SOURCE_ABANDON);
    }
    if (q->kind == SOURCE_SAVE_FILE || q->kind == SOURCE_SAVE_INTENT) {
        int found = load_edit();
        if (found) {
            uint8_t input[32];
            sha256(transfer, q->text, input);
            if (found < 0 || edit.mirror || memcmp(edit.input, input, 32))
                return save_error("request ID belongs to a different save");
            if (edit.state == SAVE_ABANDONED)
                return save_error("save abandoned");
            if (edit.state == SAVE_DONE || q->kind == SOURCE_SAVE_INTENT)
                return 0;
            return publish_editor_file(q);
        }
    }
    struct session s;
    if (!graph_session_named(&graph, q->session, &s) || strcmp(s.ref, "main")
        || graph_tree_read(&graph, s.root, 1))
        return 2;
    if (q->kind == SOURCE_SAVE_FILE || q->kind == SOURCE_SAVE_INTENT)
        return editor_save(q, &s);
    uint8_t digest[32] = { 0 };
    char    mount[65];
    memcpy(digest, save_key + 9, 16);
    graph_hex(digest, mount);
    mount[32] = 0;
    if (q->kind == SOURCE_BINDING) {
        struct provenance p;
        if (!prior_binding(q->name, digest, &p) || !p.key[0])
            return save_error("missing logical file binding");
        char descriptor[65], raw[65];
        graph_hex(p.value + 8, descriptor);
        graph_hex(p.key + 57, raw);
        out_printf(
            graph.out,
            "%s/%llu %s %s %llu\n",
            mount,
            (unsigned long long)get64(p.value),
            descriptor,
            raw,
            (unsigned long long)get64(p.key + 89));
        return 0;
    }
    int      by_file = !strcmp(q->where, "file");
    uint64_t file = 0;
    if (by_file) {
        if (strncmp(q->name, mount, 32) || q->name[32] != '/' || !q->name[33])
            return save_error("expected a FileRef on the working-tree filesystem");
        for (const char* c = q->name + 33; *c; c++) {
            if (*c < '0' || *c > '9' || file > ((uint64_t)INT64_MAX - (unsigned)(*c - '0')) / 10)
                return save_error("invalid File ID");
            file = file * 10 + (unsigned)(*c - '0');
        }
        if (!file)
            return save_error("invalid File ID");
    } else if (strcmp(q->where, "digest") || !graph_unhex(q->name, digest))
        return save_error("expected file or digest");
    for (uint32_t d = 1; d < graph.ck->def_count; d++) {
        const struct node* n = &graph.u.nodes[graph.ck->defs[d].node];
        char               name[DEF_STR_MAX];
        if (n->kind != N_RESOURCE)
            continue;
        def_str(graph.ck, d, name);
        if (by_file) {
            struct provenance p;
            uint8_t           sig[32];
            if (!prior_binding(name, sig, &p))
                return 2;
            if (get64(p.value) != file)
                continue;
        } else if (memcmp(graph.u.assets[n->b].digest, digest, 32))
            continue;
        out_put3(graph.out, name, "\n", "");
    }
    return 0;
}
static int record_import_commit(struct graph* g, int64_t w, const struct session* s) {
    if (!settle_declarations(g, w, s))
        return 0;
    if (!zero(s->other, 32))
        return 1; /* a public merge is still unresolved */
    edit.commit_state = IMPORT_COMMITTED;
    memcpy(edit.committed, s->base, 32);
    return kv_put(
               g->s, w, save_key, sizeof save_key, (const uint8_t*)&edit, (uint32_t)intent_size())
        >= 0;
}
/* A negative result continues to the ordinary graph commit. Its session
 * writer records the accepted public commit so replay cannot move a ref. */
static int prepare_import_commit(const struct source_request* q) {
    struct graph* g = &graph;
    if (!graph_begin(g))
        return graph_end(g, 2);
    uint8_t        version[8];
    struct session s;
    if (strcmp(q->session, "mirror") || !grant_key(q->name) || load_edit() != 1 || !edit.mirror
        || edit.state != SAVE_DONE || memcmp(edit.result, q->base, 32)
        || !proof_version(g, g->r1, version) || memcmp(edit.proof_version, version, 8)
        || !graph_session_named(g, q->session, &s) || strcmp(s.ref, "main"))
        return graph_end(g, save_error("working tree or grant changed after import"));
    struct commit base;
    if (!zero(s.base, 32) && !graph_commit_get(g, g->r0, s.base, &base))
        return graph_end(g, 2);
    if (edit.commit_state) {
        if (memcmp(s.base, edit.committed, 32) || !zero(s.other, 32)
            || memcmp(s.root, base.root, 32))
            return graph_end(g, save_error("working tree changed after import"));
        if (edit.commit_state == IMPORT_COMMITTED) {
            graph_print_hash(g, edit.committed);
            return graph_end(g, 0);
        }
    } else {
        if (memcmp(s.base, edit.base, 32) || memcmp(s.other, edit.other, 32)
            || memcmp(s.root, edit.result, 32))
            return graph_end(g, save_error("working tree changed after import"));
        if (zero(s.base, 32) || !zero(s.other, 32) || memcmp(s.root, base.root, 32)
            || private_edits(g, &s, NULL) != 0)
        {
            g->save_assets = record_import_commit;
            return graph_end(g, -1);
        }
        struct kv_stat before;
        kv_stat(g->s, &before);
        edit.commit_state = IMPORT_UNCHANGED;
        memcpy(edit.committed, s.base, 32);
        if (!write_intent() || !sync_edit(&before))
            return graph_end(g, save_error("could not record unchanged mirror commit"));
    }
    return graph_end(g, save_error("nothing to commit: the session's root is its base's"));
}
static int resource_request(const struct source_request* q) {
    int status = graph_begin(&graph) ? resource_op(q) : 2;
    return graph_end(&graph, status);
}
