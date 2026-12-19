/* Included only in the export's init. One trusted choice (expected, body_size)
 * from the image build. The named pin expresses retention, never authority. */
bool            study_mapped;
extern uint64_t study_hash, study_copy;
static bool     record_mode;

static void sync_index(void) {
    int64_t owner = cell_store_handle();
    cell_assert(cache_commit() >= 0);
    cell_assert(cell_commit(&owner, 1, SYS_COMMIT_SYNC) >= 0);
}

static void cut(void) {
    SAY("study cut\n");
    for (;;)
        (void)cell_wait_until(UINT64_MAX);
}

static void install(char op) {
    const uint8_t* src = cell_mem_map(binaries[0].mem, NULL);
    cell_assert(src && binaries[0].size == body_size);
    SAY("meter\n");
    if (record_mode) {
        cell_assert(!cell_record_stage(body_size + 64));
        cell_assert(!cell_record_write(0, descriptor, 64));
        cell_assert(!cell_record_write(64, src, body_size / 2));
        if (op == 'h')
            cut();
        cell_assert(
            !cell_record_write(64 + body_size / 2, src + body_size / 2, body_size - body_size / 2));
        uint8_t got[32];
        cell_assert(cell_record_hash(NULL, 0, 64, body_size, got) == body_size + 64);
        cell_assert(!memcmp(got, expected, 32));
        if (op == 'x') { /* Simulate substituting bytes under a valid descriptor. */
            uint8_t bad = src[0] ^ 1;
            cell_assert(!cell_record_write(64, &bad, 1));
        }
        cell_assert(cell_record_finish(blob_id, 32, SYS_COMMIT_SYNC) >= 0);
    } else {
        if (op == 'h') {
            cell_assert(!draft_begin(&pushed, body_size));
            cell_assert(!draft_write(&pushed, src, body_size / 2));
            cut();
        }
        cell_assert(!store_artifact(src, body_size, expected));
        sync_index();
    }
    if (op == 'p')
        cut();
    cell_assert(!finish_pin(prepare_pin("study", 5, expected), 0));
    sync_index();
    if (op == 'a')
        cut();
    SAY("study installed\n");
    leave(0);
}

static int64_t record_object(void) {
    int64_t o = object_holding(expected);
    if (o >= 0)
        return o;
    uint8_t prefix[64], id[32];
    if (cell_record_read(blob_id, 32, 0, prefix, 64) != body_size + 64)
        return KV_E_CORRUPT;
    sha256(prefix, 64, id);
    study_hash += 64;
    study_copy += 64;
    if (memcmp(id, blob_id, 32) || memcmp(prefix, descriptor, 64))
        return KV_E_CORRUPT;
    o = object_take();
    cell_assert(o >= 0);
    int64_t  writer = binary_memory(body_size, -1);
    uint8_t* dst = cell_mem_map(writer, NULL);
    cell_assert(writer > 0 && dst);
    int64_t n = cell_record_read(blob_id, 32, 64, dst, body_size);
    if (n == body_size + 64) {
        sha256(dst, body_size, id);
        study_hash += body_size;
        study_copy += body_size;
    }
    if (n != body_size + 64 || memcmp(id, expected, 32)) {
        drop(writer);
        return KV_E_CORRUPT;
    }
    int64_t frozen = cell_cap_clone(writer, SYS_RIGHT_READ);
    drop(writer);
    cell_assert(frozen > 0);
    objects[o] = (struct object){ .mem = frozen, .size = body_size, .last_use = ++starts };
    memcpy(objects[o].hash, expected, 32);
    return o;
}

static int64_t select_fs(const uint8_t choice[32]) {
    if (memcmp(choice, expected, 32))
        return SYS_E_RIGHTS;
    cell_assert(!pins_read());
    int64_t p = pin_find("study", 5);
    if (p < 0 || memcmp(pins[p].hash, choice, 32))
        return SYS_E_RIGHTS;
    return record_mode ? record_object() : object_for(choice);
}

/* The fixture has one candidate and no external runtime. Refresh the real
 * pin, slot and running sets before considering its private record. */
static int64_t sweep_fs(void) {
    int64_t n = collect();
    cell_assert(n >= 0);
    if (!record_mode || rooted(expected))
        return n;
    int64_t r = cell_record_drop(blob_id, 32);
    return r == KV_E_NOTFOUND ? 0 : r < 0 ? r : 1;
}

static int64_t reader_open(const uint8_t** bytes) {
    if (record_mode) {
        int64_t size = 0, h = cell_record_grant(blob_id, 32, &size);
        if (h < 0)
            return h;
        cell_assert(size == body_size + 64);
        cell_assert(cell_record_map(h, size, bytes) == body_size);
        return h;
    }
    struct binary_entry e;
    int64_t             r = entry_get(expected, &e);
    if (r == INIT_E_NOBINARY)
        return KV_E_NOTFOUND;
    cell_assert(!r && e.size == body_size);
    int64_t h = cell_space_open(cell_store_handle(), e.space);
    cell_assert(h > 0);
    int64_t read = cell_cap_clone(h, SYS_RIGHT_READ);
    cell_assert(read > 0 && !cell_space_close(h));
    h = read;
    *bytes = cell_space_map(h, 0, (body_size + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE);
    cell_assert(*bytes != NULL);
    return h;
}

static void stop_one(int64_t k) {
    struct cell* c = cell_of(k);
    cell_assert(c && c->live);
    cell_assert(!hcall(SYS_OP_CELL_STOP, instance_, k, c->incarnation, 0, 0, 0));
    while (cell_of(k) && cell_of(k)->live) {
        const struct sys_event* e = cell_event_wait();
        lifecycle(e);
        cell_event_done();
    }
}

static void use_slot(int64_t k, int64_t o, const char* name) {
    drop(binaries[k].mem);
    binaries[k] = (struct binary){ 0 };
    binary_count--;
    root_binary((uint32_t)k, o, name);
}

/* Two real FS cells held at recv Mount. No competing archive writers. */
static void overlap(int64_t o, char op) {
    const uint8_t *a, *b;
    int64_t        first = reader_open(&a), second = reader_open(&b);
    cell_assert(first > 0 && second > 0 && first != second);
    uint8_t digest[32];
    sha256(a, body_size, digest);
    cell_assert(!memcmp(digest, expected, 32) && !memcmp(a, b, body_size));
    int64_t admin[2];
    for (int64_t k = 0; k < 2; k++) {
        int64_t child;
        admin[k] = boot_channel(&child);
        use_slot(k, o, k ? "study-second" : "study-first");
        cell_assert(start_binary(k, 0, child, ROLE_PLAIN) == k);
    }
    cell_assert(!pin_del("study", 5));
    sync_index();
    cell_assert(!sweep_fs() && cells_running(expected) == 2);
    cell_assert(binary_caps[o].holds >= binary_caps[o].own + 2);
    SAY("study simultaneous holds ");
    put_u64(binary_caps[o].holds - binary_caps[o].own);
    SAY("\n");
    if (op == 'u')
        cut();
    cell_assert(!cell_space_close(first));
    stop_one(0);
    cell_assert(!sweep_fs() && cells_running(expected) == 1);
    if (op == 'r')
        cell_assert(!cell_space_close(second));
    stop_one(1);
    cell_assert(!cells_running(expected));
    int64_t result = sweep_fs();
    if (op != 'r') {
        cell_assert(result == (record_mode ? SYS_E_BUSY : 1));
        uint8_t got[32];
        sha256(b, body_size, got);
        cell_assert(!memcmp(got, expected, 32));
        cell_assert(!cell_space_close(second));
        result = sweep_fs();
        cell_assert(result == (record_mode ? 1 : 0));
    } else {
        cell_assert(result == 1);
    }
    drop(admin[0]);
    drop(admin[1]);
    sync_index();
    if (op == 't')
        cut();
    cell_assert(reader_open(&a) == KV_E_NOTFOUND);
    SAY("study released\n");
    leave(0);
}

static void study(void) {
    /* /v-N is v3, /m-N is its mapped control, /b-N is a blob. */
    const char* name = binaries[0].path;
    cell_assert(binary_count == 2 && name[0] == '/' && name[2] == '-');
    char op = name[3];
    record_mode = name[1] == 'b';
    study_mapped = name[1] == 'm';
    cell_assert(record_mode || study_mapped || name[1] == 'v');
    if (op == 's' || op == 'a' || op == 'p' || op == 'h' || op == 'x')
        install(op);
    if (op == 'z') {
        cell_assert(!cache_open());
        sync_index();
        SAY("study empty\n");
        leave(0);
    }
    if (op == 'e' || op == 'g') {
        const uint8_t* bytes;
        cell_assert(select_fs(expected) == SYS_E_RIGHTS);
        int64_t h = reader_open(&bytes);
        if (op == 'g') {
            cell_assert(h > 0);
            cell_assert(!cell_space_close(h));
            cell_assert(sweep_fs() == 1);
            sync_index();
        } else {
            cell_assert(h == KV_E_NOTFOUND);
        }
        cell_assert(reader_open(&bytes) == KV_E_NOTFOUND);
        SAY("study absent\n");
        leave(0);
    }
    cell_assert(!live_count && select_fs(blob_id) == SYS_E_RIGHTS);
    SAY("meter\n");
    uint64_t start = cell_ticks();
    int64_t  o = select_fs(expected);
    uint64_t elapsed = cell_ticks() - start;
    if (op == 'd') {
        cell_assert(o == KV_E_CORRUPT && object_holding(expected) < 0);
        SAY("study rejected\n");
        leave(0);
    }
    cell_assert(o >= 0 && objects[o].size == body_size);
    SAY("meter\n");
    SAY("fill_ns ");
    put_u64(elapsed * 1000000000 / cell_ticks_per_second());
    SAY(" hash ");
    put_u64(study_hash);
    SAY(" copy ");
    put_u64(study_copy);
    SAY("\n");
    if (op != 'f') {
        uint64_t hashed = study_hash, copied = study_copy;
        cell_assert(select_fs(expected) == o && hashed == study_hash && copied == study_copy);
        overlap(o, op);
    }
    use_slot(0, o, "study-fs");
    /* Return to ordinary roles(), wire(), fs_boot(), start_binary(). */
}
