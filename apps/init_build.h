/* The compiled cache key is i || checked program || active toolchain. Its
 * row is a tag, the metadata and the counted edges. The executable is the
 * byte-hash cache's binary B, under its own shorter key. Readers
 * authenticate the exact key and counted metadata before using B or
 * following any edge. */
#define COMPILED_KEY   65u
#define BUILD_TAG_SIZE 32u
static const uint8_t no_bedrock[32];

static void compiled_key(
    uint8_t key[COMPILED_KEY], const uint8_t program[32], const uint8_t toolchain[32]) {
    binary_key(key, program);
    memcpy(key + BINARY_KEY, toolchain, 32);
}

/* HMAC-SHA-256 under the installation key. Domains have one length, and
 * a's length is fixed within a domain, so no two uses share a message. */
static void keyed_tag(
    const char     domain[18],
    const uint8_t* a,
    uint32_t       a_len,
    const uint8_t* b,
    uint32_t       b_len,
    uint8_t        tag[32]) {
    struct sha256 h;
    uint8_t       pad[64], inner[32];
    memset(pad, 0x36, sizeof pad);
    for (uint32_t i = 0; i < sizeof cache_secret; i++)
        pad[i] ^= cache_secret[i];
    sha256_init(&h);
    sha256_update(&h, pad, sizeof pad);
    sha256_update(&h, domain, 18);
    sha256_update(&h, a, a_len);
    sha256_update(&h, b, b_len);
    sha256_final(&h, inner);
    for (uint32_t i = 0; i < sizeof pad; i++)
        pad[i] ^= 0x36 ^ 0x5c;
    sha256_init(&h);
    sha256_update(&h, pad, sizeof pad);
    sha256_update(&h, inner, sizeof inner);
    sha256_final(&h, tag);
}

static bool same_tag(const uint8_t a[32], const uint8_t b[32]) {
    uint8_t diff = 0;
    for (uint32_t i = 0; i < 32; i++)
        diff |= a[i] ^ b[i];
    return diff == 0;
}

static void binding_tag(
    const uint8_t key[COMPILED_KEY], const uint8_t* metadata, uint32_t len, uint8_t tag[32]) {
    keyed_tag("garden-g2-cache-v2", key, COMPILED_KEY, metadata, len, tag);
}

/* What init says of a version 5 selection, in its slot. PREPARED: this
 * installation's init built it from the source its header names. CHOSEN:
 * the owner then asked for it by CHOOSE or ACTIVATE. The binding covers
 * the foundation, every program's P and B, their order and their edges. */
enum approval { PREPARED = 'p', CHOSEN = 'c' };

static void approval_tag(enum approval kind, const uint8_t binding[32], uint8_t tag[32]) {
    uint8_t who[1 + sizeof installation] = { (uint8_t)kind };
    memcpy(who + 1, installation, sizeof installation);
    keyed_tag("garden-selection-1", who, sizeof who, binding, 32, tag);
}

/* False too when this boot has no key to check with. */
static bool tagged(const struct sys_boot_slot* s, enum approval kind) {
    if (!installation_granted || s->version != SYS_BOOT_SLOT_APPROVED)
        return false;
    uint8_t tag[32];
    approval_tag(kind, s->binding, tag);
    return same_tag(tag, s->approval);
}

static bool vouched(const struct sys_boot_slot* s) {
    return tagged(s, PREPARED) || tagged(s, CHOSEN);
}

static uint32_t metadata_size(const struct build_metadata* m) {
    if (m->version != 2 || !m->size || m->count > BUILD_EDGES_MAX)
        return 0;
    return sizeof *m + m->count * sizeof(struct build_edge);
}

static int authenticated(
    const uint8_t key[COMPILED_KEY], const uint8_t* row, int64_t len, struct build_metadata* m) {
    if (!installation_granted || len < (int64_t)(BUILD_TAG_SIZE + sizeof *m))
        return 0;
    memcpy(m, row + BUILD_TAG_SIZE, sizeof *m);
    uint32_t n = metadata_size(m);
    if (!n || (uint64_t)len != BUILD_TAG_SIZE + n)
        return 0;
    uint8_t tag[32];
    binding_tag(key, row + BUILD_TAG_SIZE, n, tag);
    return same_tag(tag, row);
}

static void selection_begin(struct prepared_selection* s, const uint8_t code[32]) {
    *s = (struct prepared_selection){ .count = 1 };
    s->entries[0].kind = BUILD_CODE;
    memcpy(s->entries[0].code, code, 32);
}

/* Bind the next entry once. Reserve children before visiting them so
 * self, mutual and shared references all reuse the first index. Discard
 * the whole candidate on any error. */
static int64_t selection_bind(
    struct prepared_selection* s,
    uint32_t                   i,
    const uint8_t              binary[32],
    const struct build_edge*   edges,
    uint32_t                   count) {
    if (i != s->bound || i >= s->count || count > BUILD_EDGES_MAX)
        return INIT_E_BUILD;
    struct prepared_entry* p = &s->entries[i];
    bool                   content = p->kind == BUILD_CONTENT;
    if (content != !memcmp(p->code, binary, 32) || (content && count))
        return INIT_E_BUILD;
    memcpy(p->binary, binary, 32);
    for (uint32_t j = 0; j < count; j++) {
        const struct build_edge* edge = &edges[j];
        if (edge->kind != BUILD_CODE && edge->kind != BUILD_CONTENT)
            return SYS_E_UNSUPPORTED;
        uint32_t k = 0;
        while (k < s->count && memcmp(s->entries[k].code, edge->hash, 32))
            k++;
        if (k == s->count) {
            if (k == SYS_SELECTION_MAX)
                return INIT_E_TOOBIG;
            memcpy(s->entries[k].code, edge->hash, 32);
            s->entries[k].kind = edge->kind;
            s->count++;
        } else if (s->entries[k].kind != edge->kind) {
            return INIT_E_BUILD;
        }
        p->direct |= UINT64_C(1) << k;
    }
    s->bound++;
    return 0;
}

/* A binary's trailer is the compiler's (cell/sys.h, struct sys_program) and
 * names program, or is no trailer: C that needs none. */
static int trailer_matches(const struct sys_program* trailer, const uint8_t program[32]) {
    if (memcmp(trailer->magic, SYS_PROGRAM_MAGIC, 6))
        return 1; /* no G program trailer */
    return !memcmp(trailer->magic, SYS_PROGRAM_MAGIC, 8) && !memcmp(trailer->key.code, program, 32);
}

static int program_matches(const uint8_t* image, uint32_t size, const uint8_t program[32]) {
    if (size < sizeof(struct sys_program))
        return 1;
    struct sys_program trailer;
    memcpy(&trailer, image + size - sizeof trailer, sizeof trailer);
    return trailer_matches(&trailer, program);
}

/* At most this many reachable keys in one collection. Refuse the collection
 * before any deletion if the frontier does not fit. */
#define MARKS_MAX 4096u
struct build_mark {
    uint8_t len, key[COMPILED_KEY];
};
static struct build_mark marks[MARKS_MAX];
static uint32_t          mark_count;
static int               marked(const uint8_t* key, uint32_t len) {
    for (uint32_t i = 0; i < mark_count; i++) /* Bound: MARKS_MAX */
        if (marks[i].len == len && !memcmp(marks[i].key, key, len))
            return 1;
    return 0;
}
static int mark_key(const uint8_t* key, uint32_t len) {
    if (marked(key, len))
        return 1;
    if (mark_count == MARKS_MAX)
        return 0;
    struct build_mark* m = &marks[mark_count++];
    m->len = (uint8_t)len;
    memcpy(m->key, key, len);
    return 1;
}

/* The cache also holds Bedrock processes, arbitrary PUSH bytes and runtime
 * artifacts. Only a possible flat binary has a runtime dependency. Use
 * the size words Bedrock checks, independent of the current target and ISA. */
static const uint8_t* runtime_digest(const uint8_t* image, uint64_t size) {
    if (size < SYS_BINARY_SHARED + sizeof(uint64_t))
        return NULL;
    uint64_t blocks, shared;
    memcpy(&blocks, image + SYS_BINARY_RAM, sizeof blocks);
    memcpy(&shared, image + SYS_BINARY_SHARED, sizeof shared);
    if (blocks > SYS_RAM_BLOCKS_MAX || blocks * SYS_BLOCK_SIZE < size + SYS_POOL_MIN
        || shared > size)
        return NULL;
    return image + SYS_BINARY_RUNTIME;
}

/* The other entry that the binary under key can have. */
static void twin_key(uint8_t other[BINARY_KEY], const uint8_t key[BINARY_KEY]) {
    cache_key(other, key[0] == SAVED_ENTRY ? BINARY_ENTRY : SAVED_ENTRY, key + 1);
}

#define CACHE_PREFIX (SYS_BINARY_SHARED + sizeof(uint64_t))
/* Read only the header. A cold collection needs neither an object pool
 * slot nor the compiler. Keep the verified frozen copy authoritative
 * while a live cell, fork or desktop restart holds it. A positive result
 * is the byte count of the whole artifact. */
static int64_t cache_prefix(
    struct kv* s, int64_t t, const uint8_t key[BINARY_KEY], uint8_t prefix[CACHE_PREFIX]) {
    /* An unused object may outlive its entry after a sweep. Only a
     * stored artifact counts as something the next sweep can free. */
    const uint8_t* value;
    int64_t        n = kv_get(s, t, key, BINARY_KEY, &value);
    if (n < 0)
        return n == KV_E_NOTFOUND ? 0 : n;
    struct binary_entry e;
    if (entry_read(value, n, &e) < (int64_t)CACHE_PREFIX)
        return 0;
    int64_t slot = object_holding(key + 1);
    if (slot >= 0) {
        const struct object* o = &objects[slot];
        if (o->size != e.size)
            return 0;
        if (!cell_mem_copy(o->mem, 0, prefix, CACHE_PREFIX, SYS_RIGHT_READ))
            fail("bug: cannot read a cached binary header");
        return (int64_t)o->size;
    }
    int64_t h = cell_space_open(cell_store_handle(), e.space);
    if (h < 0)
        return h == SYS_E_INVALID ? 0 : h;
    uint64_t va = cell_space_reserve(h, 1);
    int64_t  r = va ? cell_space_snapshot_at(h, 0, 1, va, NULL) : SYS_E_FULL;
    if (r == 0)
        memcpy(prefix, (const uint8_t*)(uintptr_t)va, CACHE_PREFIX);
    cell_assert(cell_space_close(h) == 0);
    return r < 0 ? r : (int64_t)e.size;
}

/* The same for a mark. Both entries of a binary hold the same bytes, so a
 * header that cannot be read in the one is read in the other, and damage to
 * a copy stops no collection. Twin then says that the other has to stay
 * too: only a start or a push reads whole bytes, and mends from it. */
static int64_t mark_prefix(
    struct kv*    s,
    int64_t       t,
    const uint8_t key[BINARY_KEY],
    uint8_t       prefix[CACHE_PREFIX],
    bool*         twin) {
    int64_t size = cache_prefix(s, t, key, prefix);
    *twin = false;
    if (size != SYS_E_IO)
        return size;
    uint8_t other[BINARY_KEY];
    twin_key(other, key);
    int64_t again = cache_prefix(s, t, other, prefix);
    *twin = again > 0;
    return *twin ? again : size;
}

static bool mark_twin(const uint8_t key[BINARY_KEY]) {
    uint8_t other[BINARY_KEY];
    twin_key(other, key);
    return mark_key(other, BINARY_KEY);
}

/* The entry of a binary. An older init finds only a BINARY_ENTRY, so what
 * it can need keeps that one. Anything else is content with a saved
 * program's. A hash the cache does not hold needs no mark. */
static int64_t mark_binary(struct kv* s, int64_t t, const uint8_t hash[32], bool older) {
    uint8_t key[BINARY_KEY];
    for (uint32_t i = 0; i < 2; i++) {
        cache_key(key, older == !i ? BINARY_ENTRY : SAVED_ENTRY, hash);
        const uint8_t* value;
        int64_t        n = kv_get(s, t, key, sizeof key, &value);
        if (n >= 0)
            return mark_key(key, sizeof key) ? 0 : SYS_E_FULL;
        if (n != KV_E_NOTFOUND)
            return n;
    }
    return 0;
}

/* Everything a saved program keeps, from its record alone. A pin on a
 * code or byte hash has no record. One that is damaged says nothing of what
 * it kept, so nothing may be deleted until its name is released. */
static int64_t mark_saved(struct kv* s, int64_t t, const uint8_t id[32]) {
    struct sys_boot_slot h;
    uint8_t              key[BINARY_KEY];
    cache_key(key, SAVED_RECORD, id);
    int64_t r = marked(key, sizeof key) ? KV_E_NOTFOUND : saved_find(s, t, id, &h);
    if (r < 0)
        return r == KV_E_NOTFOUND ? 0 : r;
    if (!mark_key(key, sizeof key))
        return SYS_E_FULL;
    for (uint32_t i = 0; i < h.program_count && !r; i++) /* Bound: BOOT_PROGRAMS_MAX */
        r = mark_binary(s, t, h.programs[i].binary, false);
    return r;
}

/* One terminal edge per reachable executable. A digest can name bytes
 * absent from the cache (in particular the embedded runtime). Check the
 * tag before retaining anything. A start still hashes the complete pair
 * and Bedrock validates the ABI. */
static int64_t mark_runtime(struct kv* s, int64_t t, const uint8_t* id, bool older) {
    if (!id)
        return 0;
    uint8_t key[BINARY_KEY], prefix[CACHE_PREFIX];
    bool    twin;
    for (uint32_t i = 0; i < 2; i++) {
        cache_key(key, older == !i ? BINARY_ENTRY : SAVED_ENTRY, id);
        if (marked(key, BINARY_KEY))
            return 0;
        int64_t size = mark_prefix(s, t, key, prefix, &twin);
        if (size < 0)
            return size;
        if (size > SYS_RUNTIME_HEADER && (uint64_t)size <= SYS_RUNTIME_MAX
            && !memcmp(prefix, SYS_RUNTIME_TAG, sizeof SYS_RUNTIME_TAG))
            return mark_key(key, BINARY_KEY) && (!twin || mark_twin(key)) ? 0 : SYS_E_FULL;
    }
    return 0;
}

/* A row that a collection starts from. A pin that is no saved program's can
 * name the code or the bytes of builds by several compilers. Which of them
 * it meant is not known, so it keeps them all. */
static bool rooted_row(const uint8_t key[COMPILED_KEY], const struct build_metadata* m) {
    return (rooted(key + 1) && !memcmp(key + BINARY_KEY, active_toolchain, 32))
        || running_binary(m->binary) || pins_naming(key + 1) || pins_naming(m->binary);
}

static int64_t mark_roots(struct kv* s, int64_t t) {
    struct kv_cursor c;
    uint8_t          prefix = BINARY_ENTRY;
    int64_t          r = kv_seek(s, t, &c, &prefix, 1);
    for (uint64_t entries = 0; !r && c.key[0] <= SAVED_ENTRY; entries++) {
        if (entries == ENTRIES_MAX)
            return SYS_E_FULL;
        /* Without the authenticated edges even v1 children may be live.
         * Refuse before the sweep writes anything. A v1-only store still collects. */
        if (c.key_len == COMPILED_KEY && !installation_granted)
            return INIT_E_COMPILER;
        if (c.key_len == BINARY_KEY && request_names(c.key + 1))
            r = mark_key(c.key, c.key_len) ? 0 : SYS_E_FULL;
        else if (c.key_len == BINARY_KEY && rooted(c.key + 1))
            r = mark_binary(s, t, c.key + 1, older_needs(c.key + 1));
        struct build_metadata m;
        if (c.key_len == COMPILED_KEY && authenticated(c.key, c.value, c.value_len, &m)
            && rooted_row(c.key, &m) && !mark_key(c.key, c.key_len))
            r = SYS_E_FULL;
        if (r < 0)
            return r;
        r = kv_next(s, &c);
    }
    if (r < 0 && r != KV_E_NOTFOUND)
        return r;
    r = 0;
    for (uint32_t i = 0; i < pin_count && !r; i++)
        r = mark_saved(s, t, pins[i].hash);
    return r;
}

/* This compiler's row of a binary that a saved program keeps, so that a
 * collection does not cost the build again. Its edges keep nothing. */
static int64_t mark_reuse(struct kv* s, int64_t t) {
    struct kv_cursor c;
    uint8_t          prefix = BINARY_ENTRY;
    int64_t          r = kv_seek(s, t, &c, &prefix, 1);
    for (uint64_t entries = 0; !r && c.key[0] == prefix; entries++) {
        if (entries == ENTRIES_MAX)
            return SYS_E_FULL;
        struct build_metadata m;
        uint8_t               key[BINARY_KEY];
        if (c.key_len == COMPILED_KEY && !memcmp(c.key + BINARY_KEY, active_toolchain, 32)
            && authenticated(c.key, c.value, c.value_len, &m))
        {
            cache_key(key, SAVED_ENTRY, m.binary);
            if (marked(key, sizeof key) && !mark_key(c.key, c.key_len))
                return SYS_E_FULL;
        }
        r = kv_next(s, &c);
    }
    return r == KV_E_NOTFOUND ? 0 : r;
}

static int64_t mark_cache(struct kv* s, int64_t t) {
    mark_count = 0;
    int64_t r = mark_roots(s, t);
    if (r < 0)
        return r;
    for (uint32_t i = 0; i < mark_count; i++) {
        struct build_mark* mark = &marks[i];
        if (mark->len != COMPILED_KEY)
            continue;
        const uint8_t* row;
        int64_t        len = kv_get(s, t, mark->key, mark->len, &row);
        if (len == KV_E_NOTFOUND)
            continue;
        if (len < 0)
            return len;
        struct build_metadata m;
        if (!authenticated(mark->key, row, len, &m))
            continue;
        /* An older init follows the same rows, to its own entries. */
        r = mark_binary(s, t, m.binary, true);
        if (r < 0)
            return r;
        for (uint32_t j = 0; j < m.count; j++) {
            struct build_edge edge;
            memcpy(&edge, row + BUILD_TAG_SIZE + sizeof m + j * sizeof edge, sizeof edge);
            uint8_t key[COMPILED_KEY];
            compiled_key(key, edge.hash, mark->key + BINARY_KEY);
            r = edge.kind != BUILD_CODE ? mark_binary(s, t, edge.hash, true)
              : mark_key(key, sizeof key)
                  ? 0
                  : SYS_E_FULL;
            if (r < 0)
                return r;
        }
    }
    /* Stop at the original frontier. Runtime artifacts have no children. */
    uint32_t count = mark_count;
    for (uint32_t i = 0; i < count; i++) {
        if (marks[i].len != BINARY_KEY || marks[i].key[0] == SAVED_RECORD)
            continue;
        uint8_t prefix[CACHE_PREFIX];
        bool    twin;
        int64_t size = mark_prefix(s, t, marks[i].key, prefix, &twin);
        if (size < 0)
            return size;
        if (twin && !mark_twin(marks[i].key))
            return SYS_E_FULL;
        r = mark_runtime(
            s, t, runtime_digest(prefix, (uint64_t)size), marks[i].key[0] == BINARY_ENTRY);
        if (r < 0)
            return r;
    }
    uint32_t stored = mark_count;
    r = mark_runtime(s, t, draft_runtime, true);
    draft_kept_runtime = mark_count > stored;
    return r < 0 ? r : mark_reuse(s, t);
}
