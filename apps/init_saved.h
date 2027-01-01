/* Saved programs (docs/store.md, "Saved programs"). A named start keeps
 * everything the program can start: its binaries, the packed catalog of
 * their blobs and the runtimes they are linked against. The record is the
 * version 4 slot header of that choice with no root, Bedrock or init, under
 * its own binding S. Opening one asks no compiled row, Source or compiler. */

/* The runtime artifact of this Bedrock, which no store has to hold for it,
 * rebuilt from the page it is mapped in (tools/cell-runtime.py). The length
 * of its code is the one whose digest is the runtime's. */
static int64_t keep_embedded(uint8_t kind) {
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    const uint8_t* id = boot + SYS_BINARY_RUNTIME;
    int64_t        r = entry_sound(kind, id);
    if (r)
        return r < 0 ? r : 0;
    static uint8_t bytes[SYS_RUNTIME_MAX];
    const struct {
        char     name[7];
        uint64_t address;
    } symbols[] = {
        { "memcmp", (uintptr_t)&memcmp },
        { "memcpy", (uintptr_t)&memcpy },
        { "memset", (uintptr_t)&memset }
    };
    uint8_t* p = bytes;
    memcpy(p, SYS_RUNTIME_TAG, sizeof SYS_RUNTIME_TAG);
    p += sizeof SYS_RUNTIME_TAG;
    memcpy(p, boot + SYS_BINARY_ISA, 4);
    p += 4;
    for (uint32_t i = 0; i < 3; i++) {
        memcpy(p, symbols[i].name, 7);
        memcpy(p + 7, &symbols[i].address, 8);
        p += 15;
    }
    cell_assert(p == bytes + SYS_RUNTIME_HEADER);
    memcpy(p, (const uint8_t*)(uintptr_t)SYS_RUNTIME_IPA, SYS_PAGE_SIZE);
    struct sha256 sum;
    sha256_init(&sum);
    sha256_update(&sum, bytes, SYS_RUNTIME_HEADER);
    for (uint32_t n = SYS_RUNTIME_HEADER; n < SYS_RUNTIME_MAX; n++) {
        sha256_update(&sum, bytes + n, 1);
        struct sha256 whole = sum;
        uint8_t       digest[32];
        sha256_final(&whole, digest);
        if (!memcmp(digest, id, 32))
            return entry_add(kind, id, bytes, n + 1);
    }
    return SYS_E_UNSUPPORTED;
}

static int64_t keep_runtime(uint8_t kind, const uint8_t id[32], int64_t keep) {
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    return memcmp(id, boot + SYS_BINARY_RUNTIME, 32)
             ? entry_copy(kind, id, keep)
             : keep_embedded(kind);
}

/* A binary started by its bytes alone, in object o. Nothing says which
 * children it would start. Another Garden's Bedrock can have another
 * runtime, so keep this one's beside it. The start itself needs neither. */
static int64_t keep_bytes(int64_t o) {
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    uint8_t        prefix[CACHE_PREFIX];
    if (objects[o].size < sizeof prefix
        || !cell_mem_copy(objects[o].mem, 0, prefix, sizeof prefix, SYS_RIGHT_READ)
        || memcmp(prefix + SYS_BINARY_RUNTIME, boot + SYS_BINARY_RUNTIME, 32))
        return o;
    preparing_object = o;
    if (keep_embedded(BINARY_ENTRY) < 0)
        SAY("init: no room to keep the runtime of a program started by its hash\n");
    preparing_object = -1;
    return o;
}

/* The row that says the binary hash in object o is a build of its code. */
static int64_t linked_row(int64_t o, const uint8_t hash[32], struct build_result* result) {
    struct sys_program trailer;
    if (!installation_granted)
        return INIT_E_COMPILER;
    if (objects[o].size < sizeof trailer)
        return INIT_E_BUILD;
    object_trailer(o, &trailer);
    if (memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 8))
        return INIT_E_BUILD;
    uint8_t key[COMPILED_KEY];
    compiled_key(key, trailer.key.code, active_toolchain);
    int64_t r = compiled_row(key, result);
    if (r < 0)
        return r;
    return memcmp(result->meta.binary, hash, 32) || result->meta.size != objects[o].size
                || !compatible_build(&result->meta)
             ? INIT_E_BUILD
             : 0;
}

static int64_t incomplete(int64_t r) {
    return r == INIT_E_NOBINARY || r == KV_E_NOTFOUND || r == KV_E_CORRUPT || r == INIT_E_ASSETS
             ? INIT_E_INCOMPLETE
             : r;
}

/* The runtime that the binary with the entry key names into id, read in
 * transaction t: 0, INIT_E_INCOMPLETE without one or with a header that
 * cannot be read, or the store's error. */
static int64_t entry_runtime(int64_t t, const uint8_t key[BINARY_KEY], uint8_t id[32]) {
    uint8_t        prefix[CACHE_PREFIX];
    int64_t        size = cache_prefix(cache, t, key, prefix);
    const uint8_t* at = size > 0 ? runtime_digest(prefix, (uint64_t)size) : NULL;
    if (!at)
        return size < 0 && size != SYS_E_IO ? size : INIT_E_INCOMPLETE;
    memcpy(id, at, 32);
    return 0;
}

/* The same for the entry of kind under hash. */
static int64_t binary_runtime(uint8_t kind, const uint8_t hash[32], uint8_t id[32]) {
    uint8_t key[BINARY_KEY];
    cache_key(key, kind, hash);
    int64_t t = cache_read();
    if (t < 0)
        return t;
    int64_t r = entry_runtime(t, key, id);
    (void)kv_end_read(cache, t);
    return r;
}

/* Whether every part of h has an entry of its own, which no older init can
 * delete: 0, INIT_E_INCOMPLETE, or the store's error. Reads the index and
 * the binaries' headers. */
static int64_t saved_whole(const struct sys_boot_slot* h) {
    int64_t t = cache_read(), r = t < 0 ? t : 0;
    for (uint32_t i = 0; i < h->program_count && r == 0; i++) { /* Bound: BOOT_PROGRAMS_MAX */
        const struct sys_boot_program* p = &h->programs[i];
        uint8_t                        key[BINARY_KEY], id[32];
        const uint8_t*                 value;
        cache_key(key, SAVED_ENTRY, p->binary);
        r = kv_get(cache, t, key, sizeof key, &value);
        if (r < 0 || i >= h->program_count - h->has_catalog || !memcmp(p->code, p->binary, 32)) {
            r = r < 0 ? r : 0;
            continue;
        }
        r = entry_runtime(t, key, id);
        if (r < 0)
            continue;
        cache_key(key, SAVED_ENTRY, id);
        r = kv_get(cache, t, key, sizeof key, &value);
        r = r < 0 ? r : 0;
    }
    if (t >= 0)
        (void)kv_end_read(cache, t);
    return incomplete(r);
}

/* The pin that names a saved program: app/<label> of a named start or
 * offline/<source>/<declaration> of a hold. */
struct saved_name {
    char     at[INIT_PIN_NAME_MAX + 1];
    uint32_t len;
};

static struct saved_name label_name(const char* label) {
    struct saved_name name = { 0 };
    name.len = app_pin(name.at, label);
    return name;
}

/* The saved program under name into h and its binding into id: 0,
 * KV_E_NOTFOUND when the name has none, or INIT_E_INCOMPLETE. */
static int64_t saved_named(const struct saved_name* name, struct sys_boot_slot* h, uint8_t id[32]) {
    int64_t r = pins_read();
    if (r < 0)
        return r;
    int64_t i = pin_find(name->at, name->len);
    if (i < 0)
        return KV_E_NOTFOUND;
    memcpy(id, pins[i].hash, 32);
    int64_t t = cache_read();
    if (t < 0)
        return t;
    r = saved_find(cache, t, id, h);
    (void)kv_end_read(cache, t);
    return r;
}

/* The blobs and the runtime that one chosen binary names. */
static int64_t saved_needs(
    struct staging_roots* c, const struct prepared_entry* p, struct boot_blobs* blobs) {
    int64_t             o = object_holding(p->binary), r = 0;
    struct binary_entry e = { .size = o >= 0 ? objects[o].size : 0 };
    if (o < 0)
        r = entry_get(p->binary, &e);
    int64_t mem =
        r < 0    ? r
        : o >= 0 ? objects[o].mem
                 : frozen_copy(p->binary, &e, preparing_object);
    if (mem == KV_E_CORRUPT)
        (void)entry_drop(p->binary);
    if (mem < 0)
        return mem;
    const uint8_t*             image = cell_mem_frozen(mem, NULL);
    struct cell_asset_manifest m;
    const uint8_t*             id = image ? runtime_digest(image, e.size) : NULL;
    if (!image)
        r = SYS_E_FULL;
    else if (p->kind == BUILD_CODE)
        r = !id || !cell_assets(image, e.size, &m) ? INIT_E_BUILD : require_blobs(blobs, &m);
    uint32_t k = 0;
    while (r == 0 && id && k < c->runtime_count && memcmp(c->runtimes[k], id, 32))
        k++;
    if (r == 0 && id && k == c->runtime_count && p->kind == BUILD_CODE)
        memcpy(c->runtimes[c->runtime_count++], id, 32);
    if (o < 0)
        drop(mem);
    return r;
}

static void put_hash(const uint8_t hash[32]) {
    char hex[65] = { 0 };
    for (uint32_t i = 0; i < 64; i++)
        hex[i] = "0123456789abcdef"[hash[i / 2] >> (i % 2 ? 0 : 4) & 15];
    put_str(hex);
}

/* The part of name's program that hash names, read whole and put back from
 * an older init's entry when its own is gone or damaged: 0, or the error
 * with a part that is nowhere named on the console. */
static int64_t part_mend(
    const struct saved_name* name, const char* part, const uint8_t hash[32], bool runtime) {
    int64_t r = incomplete(
        runtime ? keep_runtime(SAVED_ENTRY, hash, preparing_object)
                : entry_copy(SAVED_ENTRY, hash, preparing_object));
    if (r != INIT_E_INCOMPLETE)
        return r;
    SAY("init: ");
    put_str(name->at);
    SAY(" is saved without its ");
    put_str(part);
    put_hash(hash);
    SAY("\n");
    return r;
}

/* The same for the runtimes that h's binaries name. */
static int64_t runtimes_mend(const struct saved_name* name, const struct sys_boot_slot* h) {
    uint8_t last[32] = { 0 }, id[32];
    int64_t r = 0;
    for (uint32_t i = 0; i < h->program_count - h->has_catalog && r == 0; i++) {
        const struct sys_boot_program* p = &h->programs[i];
        if (!memcmp(p->code, p->binary, 32))
            continue;
        r = binary_runtime(SAVED_ENTRY, p->binary, id);
        if (r == 0 && memcmp(id, last, 32)) /* the programs share one, as a rule */
            r = part_mend(name, "runtime ", id, true);
        memcpy(last, id, 32);
    }
    return r;
}

/* Mend the parts of h and name those that only a push of the same bytes or
 * a new save can put back: 0 when it is whole, INIT_E_INCOMPLETE, or what
 * kept a part from being written. */
static int64_t saved_mend(const struct saved_name* name, const struct sys_boot_slot* h) {
    /* A write can collect, which spares the older entry of a part only
     * once its own is gone. So drop what is damaged before the first. */
    for (uint32_t i = 0; i < h->program_count; i++) { /* Bound: BOOT_PROGRAMS_MAX */
        int64_t r = entry_sound(SAVED_ENTRY, h->programs[i].binary);
        if (r < 0)
            return r;
    }
    int64_t whole = 0;
    for (uint32_t i = 0; i < h->program_count; i++) {
        int64_t r = part_mend(name, "binary ", h->programs[i].binary, false);
        if (r < 0 && whole != INIT_E_INCOMPLETE)
            whole = r;
    }
    return whole ? whole : runtimes_mend(name, h);
}

/* The choice in saving, made ready to be saved under name: every part in an
 * entry of its own. An entry that older inits read is left as it is: the
 * next collection takes it unless one of them can still look it up. What
 * remains for the pin's own transaction is the record (saved_put). */
static int64_t save_prepare(const struct saved_name* name) {
    struct staging_roots*      c = saving;
    struct sys_boot_slot       before, *h = c->slot;
    struct prepared_selection *s = &c->selection, kept;
    uint8_t                    id[32];
    if (s->count > BOOT_PROGRAMS_MAX)
        return INIT_E_TOOBIG;
    /* The same choice needs only its copies read. */
    if (saved_named(name, &before, id) == 0 && boot_selection(&before, &kept) == 0
        && kept.count == s->count)
    {
        uint32_t i = 0;
        while (i < s->count && !memcmp(kept.entries[i].code, s->entries[i].code, 32)
               && !memcmp(kept.entries[i].binary, s->entries[i].binary, 32)
               && kept.entries[i].direct == s->entries[i].direct)
            i++;
        if (i == s->count && saved_mend(name, &before) == 0) {
            *h = before;
            return 0;
        }
    }
    struct boot_blobs blobs = { 0 };
    int64_t           r = 0;
    for (uint32_t i = 0; i < s->count && r == 0; i++)
        r = saved_needs(c, &s->entries[i], &blobs);
    if (r == 0)
        r = retain_choice(h, s, &blobs);
    for (uint32_t i = 0; i < h->program_count && r == 0; i++)
        r = entry_copy(SAVED_ENTRY, h->programs[i].binary, preparing_object);
    for (uint32_t i = 0; i < c->runtime_count && r == 0; i++)
        r = keep_runtime(SAVED_ENTRY, c->runtimes[i], preparing_object);
    c->write = r == 0;
    return r;
}

/* The record, in the pin's transaction: whatever stops the run, the name
 * has all of it or none. */
static int64_t saved_put(int64_t writer, const struct sys_boot_slot* h) {
    uint8_t        key[BINARY_KEY];
    const uint8_t* value;
    for (uint32_t i = 0; i < h->program_count; i++) { /* Bound: BOOT_PROGRAMS_MAX */
        cache_key(key, SAVED_ENTRY, h->programs[i].binary);
        int64_t n = kv_get(cache, writer, key, sizeof key, &value);
        if (n < 0)
            return incomplete(n);
    }
    cache_key(key, SAVED_RECORD, h->binding);
    return kv_put(cache, writer, key, sizeof key, (const uint8_t*)h, sizeof *h);
}

static struct staging_roots* candidate_begin(void) {
    static struct sys_boot_slot header;
    static struct staging_roots candidate;
    header = (struct sys_boot_slot){ .magic = SYS_BOOT_SLOT_MAGIC, .state = SYS_BOOT_SLOT_ROOT };
    candidate = (struct staging_roots){ .slot = &header };
    return &candidate;
}

/* The Program for the build in result, zero when it starts no other, with
 * the whole choice saved for label's pin. One that cannot be kept whole is
 * started all the same and pinned as every init has pinned it, by the hash
 * asked for: the reply says so, since a collection can take its children. A
 * preview has no label and saves nothing. */
static int64_t chosen_program(
    const char*                   label,
    const struct sys_program_key* key,
    const struct build_result*    result,
    uint8_t                       pinned[32]) {
    struct staging_roots* candidate = candidate_begin();
    if (label)
        saving = candidate;
    int64_t program = 0, r = 0;
    if (result->meta.count) {
        r = program = prepare_target(key, NULL, &candidate->selection);
    } else {
        selection_begin(&candidate->selection, key->code);
        r = selection_bind(&candidate->selection, 0, result->meta.binary, NULL, 0);
    }
    if (r < 0 || !label)
        return r < 0 ? r : program;
    struct saved_name name = label_name(label);
    r = save_prepare(&name);
    if (r == 0) {
        memcpy(pinned, candidate->slot->binding, 32);
        return program;
    }
    candidate->write = false;
    if (r != INIT_E_TOOBIG && r != INIT_E_ASSETS && r != SYS_E_UNSUPPORTED) {
        drop(program);
        return r;
    }
    unsaved = true;
    SAY("init: ");
    put_str(label);
    put_str(
        r == INIT_E_TOOBIG
            ? " starts too many programs to be saved whole\n"
            : " has parts that cannot be saved with it\n");
    return program;
}

/* A saved program's own copy of its blobs. The installed ranges still come
 * from this Garden's pager, as at a boot. */
static int64_t saved_assets(
    void* context, const struct prepared_entry* p, int64_t mem, int64_t size) {
    (void)p;
    const struct cell_asset_catalog* saved = context;
    struct cell_asset_manifest       m;
    const uint8_t*                   image = cell_mem_frozen(mem, NULL);
    if (!image || !cell_assets(image, (uint64_t)size, &m))
        return INIT_E_BUILD;
    if (!m.count)
        return 0;
    if (cell_public_assets(&catalog, &m, fs == NONE))
        return cell_cap_clone(system_catalog, SYS_RIGHT_READ);
    if (!cell_public_assets(saved, &m, true))
        return INIT_E_ASSETS;
    int64_t packed = cell_manifest_blobs(saved, &m);
    return packed < 0 || cell_public_assets(saved, &m, false)
             ? packed
             : blob_table(&m, false, true, packed, saved);
}

static int64_t saved_open(const struct sys_boot_slot* h, struct boot_program* out) {
    struct prepared_selection s;
    if (boot_selection(h, &s) < 0)
        return INIT_E_INCOMPLETE;
    int64_t o = object_for(s.entries[0].binary);
    if (o < 0)
        return o;
    struct sys_program trailer;
    if (objects[o].size < sizeof trailer)
        return INIT_E_BUILD;
    object_trailer(o, &trailer);
    if (memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 8)
        || memcmp(trailer.key.code, s.entries[0].code, 32))
        return INIT_E_BUILD;
    struct cell_asset_catalog blobs = { 0 };
    preparing_object = o;
    int64_t held_assets = open_boot_assets(h, &blobs);
    int64_t r = held_assets < 0
                  ? held_assets
                  : cell_selection_open(instance_, &s, &trailer.key, saved_assets, &blobs);
    preparing_object = -1;
    if (held_assets > 0)
        drop(held_assets);
    if (r < 0)
        return r;
    *out = (struct boot_program){ .handle = r, .key = trailer.key, .direction = trailer.direction };
    return o;
}

/* The saved program h of name opened (saved_open). When a part of its own
 * is gone or damaged it is mended first, or refused with the part named.
 * Nothing is ever taken in place of a part. */
static int64_t saved_run(
    const struct saved_name* name, const struct sys_boot_slot* h, struct boot_program* program) {
    int64_t r = saved_whole(h);
    if (r == 0)
        r = incomplete(saved_open(h, program));
    if (r != INIT_E_INCOMPLETE)
        return r;
    /* Without room for a copy it still runs from the older entry. */
    r = saved_mend(name, h);
    if (r == INIT_E_INCOMPLETE)
        return r;
    r = incomplete(saved_open(h, program));
    if (r == INIT_E_INCOMPLETE) {
        SAY("init: ");
        put_str(name->at);
        SAY(" has its binaries, but they need blobs that are not here\n");
    }
    return r;
}

/* START of what label saved, asked for by its root's binary or, with
 * by_code, its root's code: the object, KV_E_NOTFOUND when label saved
 * something else, or the refusal. */
static int64_t saved_start(
    const char*          label,
    const uint8_t        hash[32],
    bool                 by_code,
    struct boot_program* program,
    uint8_t              pinned[32]) {
    struct sys_boot_slot h;
    uint8_t              id[32];
    struct saved_name    name = label_name(label);
    int64_t              r = saved_named(&name, &h, id);
    /* A damaged record cannot say whether this is its root. By code this is
     * asked only when no build can replace it. Before that, a hash with no
     * bytes here may be code to build. */
    if (r == INIT_E_INCOMPLETE) {
        struct binary_entry e;
        if (!by_code && entry_get(hash, &e) == INIT_E_NOBINARY)
            return KV_E_NOTFOUND;
        SAY("init: ");
        put_str(name.at);
        SAY(" has a damaged record, so only a new save can replace it\n");
        return r;
    }
    if (r < 0)
        return r;
    if (memcmp(by_code ? h.programs[0].code : h.programs[0].binary, hash, 32))
        return KV_E_NOTFOUND;
    r = saved_run(&name, &h, program);
    if (r >= 0)
        memcpy(pinned, id, 32);
    return r;
}

/* The entries that an older init reads: one for the binary under hash and
 * one for the runtime it is linked against. The pool keeps an object of the
 * binary that a start is about to use. */
static int64_t older_copy(const uint8_t hash[32]) {
    uint8_t id[32];
    int64_t keep = object_holding(hash);
    int64_t r = entry_copy(BINARY_ENTRY, hash, keep);
    if (r < 0 || binary_runtime(BINARY_ENTRY, hash, id) < 0)
        return r; /* an asset, a C binary or a runtime names none */
    r = entry_has(SAVED_ENTRY, id);
    return r > 0 ? entry_copy(BINARY_ENTRY, id, keep) : r;
}

/* A pin by hash can name what only a saved program has. */
static int64_t pin_bytes(const uint8_t hash[32]) {
    int64_t r = entry_has(SAVED_ENTRY, hash);
    return r > 0 ? older_copy(hash) : r;
}

/* Whether hash is a binary of the saved program h or, for bytes no larger
 * than a runtime, the runtime of one. */
static bool saved_part(
    int64_t t, const struct sys_boot_slot* h, const uint8_t hash[32], uint64_t size) {
    for (uint32_t i = 0; i < h->program_count; i++) { /* Bound: BOOT_PROGRAMS_MAX */
        uint8_t key[BINARY_KEY], id[32];
        if (!memcmp(h->programs[i].binary, hash, 32))
            return true;
        cache_key(key, SAVED_ENTRY, h->programs[i].binary);
        if (size <= SYS_RUNTIME_MAX && entry_runtime(t, key, id) == 0 && !memcmp(id, hash, 32))
            return true;
    }
    return false;
}

/* Whether a saved program needs the size bytes that hash to hash: 1, 0, or
 * the store's error. */
static int64_t saved_needed(const uint8_t hash[32], uint64_t size) {
    int64_t t = pins_read();
    if (t == 0)
        t = cache_read();
    if (t < 0)
        return t;
    struct kv_cursor c;
    uint8_t          prefix = SAVED_RECORD;
    bool             found = false;
    int64_t          r = kv_seek(cache, t, &c, &prefix, 1);
    for (uint64_t turn = 0; r == 0 && !found && turn < ENTRIES_MAX && c.key[0] == prefix; turn++) {
        struct sys_boot_slot h;
        found = c.key_len == BINARY_KEY && saved_header(c.value, c.value_len, c.key + 1, &h)
             && saved_part(t, &h, hash, size);
        r = kv_next(cache, &c);
    }
    (void)kv_end_read(cache, t);
    return r < 0 && r != KV_E_NOTFOUND ? r : found;
}

/* ---- Holds: a saved program with no cell, for an installed revision ----- */

static struct saved_name hold_name(const struct build_choice* choice) {
    struct saved_name name = { .at = "offline/", .len = 8 };
    for (uint32_t i = 0; i < 64; i++) { /* the source, then the declaration */
        const uint8_t* hash = i < 32 ? choice->source : choice->declaration;
        if (i == 32)
            name.at[name.len++] = '/';
        name.at[name.len++] = "0123456789abcdef"[hash[i % 32] >> 4];
        name.at[name.len++] = "0123456789abcdef"[hash[i % 32] & 15];
    }
    return name;
}

/* The hold under name into h: saved_named, but a hold that lost its record
 * is not one that was never made. */
static int64_t hold_find(const struct saved_name* name, struct sys_boot_slot* h) {
    uint8_t id[32];
    int64_t r = saved_named(name, h, id);
    return r == KV_E_NOTFOUND && pin_find(name->at, name->len) >= 0 ? INIT_E_INCOMPLETE : r;
}

/* 1 for a hold with all its parts, 0 for none, INIT_E_INCOMPLETE. */
static int64_t hold_status(const struct build_choice* choice) {
    struct sys_boot_slot h;
    struct saved_name    name = hold_name(choice);
    int64_t              r = hold_find(&name, &h);
    if (r == 0)
        r = saved_whole(&h);
    return r == 0 ? 1 : r == KV_E_NOTFOUND ? 0 : r;
}

/* The held Program, or KV_E_NOTFOUND without a hold. Source and the
 * compiler were asked when it was made. */
static int64_t hold_open(const struct build_choice* choice) {
    struct sys_boot_slot h;
    struct saved_name    name = hold_name(choice);
    struct boot_program  program = { 0 };
    int64_t              r = hold_find(&name, &h);
    if (r < 0)
        return r;
    r = saved_run(&name, &h, &program);
    return r < 0 ? r : program.handle;
}

/* What the program of choice can start, built where it has to be and on
 * disk. A hold that lacks a part is replaced by a whole one or left alone. */
static int64_t hold_make(const struct build_choice* choice) {
    int64_t r = hold_status(choice);
    if (r == 1)
        return 0;
    struct sys_program_key key;
    r = ask_source(choice, sizeof *choice, &key, sizeof key);
    if (r < 0)
        return r;
    struct saved_name     name = hold_name(choice);
    struct staging_roots* c = candidate_begin();
    held = key.code;
    collected_held = 0;
    saving = c;
    r = prepare_target(&key, choice, &c->selection);
    if (r > 0) {
        drop(r);
        r = save_prepare(&name);
    }
    if (r == 0)
        r = finish_pin(prepare_pin(name.at, name.len, c->slot->binding), 0);
    if (r < 0 && collected_held)
        garbage = 1; /* the copies of a save that failed after it */
    saving = NULL;
    held = NULL;
    return r;
}

/* Every hold of the closure, whatever it declares. */
static int64_t hold_release(const uint8_t source[32]) {
    struct build_choice choice = { 0 };
    memcpy(choice.source, source, 32);
    struct saved_name name = hold_name(&choice);
    uint32_t          n = name.len - 64; /* up to the declaration */
    int64_t           r = pins_read();
    for (uint32_t i = pin_count; r == 0 && i > 0; i--) /* Bound: PINS_MAX */
        if (pins[i - 1].len == name.len && !memcmp(pins[i - 1].name, name.at, n)) {
            memcpy(name.at, pins[i - 1].name, name.len);
            r = pin_del(name.at, name.len);
        }
    return r;
}
