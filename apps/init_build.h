/* The compiled cache key is i || checked program || active toolchain. Its
 * row is a tag, the metadata and the counted edges. The executable is the
 * byte-hash cache's binary B, under its own shorter key. Readers
 * authenticate the exact key and counted metadata before using B or
 * following any edge. */
#define COMPILED_KEY   65u
#define BUILD_TAG_SIZE 32u
static const uint8_t no_supervisor[32];

static void compiled_key(
    uint8_t key[COMPILED_KEY], const uint8_t program[32], const uint8_t toolchain[32]) {
    binary_key(key, program);
    memcpy(key + BINARY_KEY, toolchain, 32);
}

static void binding_tag(
    const uint8_t key[COMPILED_KEY], const uint8_t* metadata, uint32_t len, uint8_t tag[32]) {
    struct sha256 h;
    uint8_t       pad[64], inner[32];
    memset(pad, 0x36, sizeof pad);
    for (uint32_t i = 0; i < sizeof cache_secret; i++)
        pad[i] ^= cache_secret[i];
    sha256_init(&h);
    sha256_update(&h, pad, sizeof pad);
    static const char domain[] = "garden-g2-cache-v2";
    sha256_update(&h, domain, sizeof domain - 1);
    sha256_update(&h, key, COMPILED_KEY);
    sha256_update(&h, metadata, len);
    sha256_final(&h, inner);
    for (uint32_t i = 0; i < sizeof pad; i++)
        pad[i] ^= 0x36 ^ 0x5c;
    sha256_init(&h);
    sha256_update(&h, pad, sizeof pad);
    sha256_update(&h, inner, sizeof inner);
    sha256_final(&h, tag);
}

static uint32_t metadata_size(const struct build_metadata* m) {
    if (m->version != 2 || !m->size || m->count > BUILD_EDGES_MAX)
        return 0;
    return sizeof *m + m->count * sizeof(struct build_edge);
}

static int authenticated(
    const uint8_t key[COMPILED_KEY], const uint8_t* row, int64_t len, struct build_metadata* m) {
    if (!build_jobs || len < (int64_t)(BUILD_TAG_SIZE + sizeof *m))
        return 0;
    memcpy(m, row + BUILD_TAG_SIZE, sizeof *m);
    uint32_t n = metadata_size(m);
    if (!n || (uint64_t)len != BUILD_TAG_SIZE + n)
        return 0;
    uint8_t tag[32], diff = 0;
    binding_tag(key, row + BUILD_TAG_SIZE, n, tag);
    for (uint32_t i = 0; i < sizeof tag; i++)
        diff |= tag[i] ^ row[i];
    return diff == 0;
}

/* A binary's trailer is the compiler's (cell/sys.h, struct sys_program) and
 * names program, or is no trailer: C that needs none. */
static int trailer_matches(const struct sys_program* trailer, const uint8_t program[32]) {
    return memcmp(trailer->magic, SYS_PROGRAM_MAGIC, 8) || !memcmp(trailer->key.code, program, 32);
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
static uint8_t           published[SYS_PROGRAMS_MAX][32];
static uint32_t          published_count;
static int               catalog_names(const uint8_t hash[32]) {
    for (uint32_t i = 0; i < published_count; i++)
        if (!memcmp(published[i], hash, 32))
            return 1;
    return 0;
}
static int marked(const uint8_t* key, uint32_t len) {
    for (uint32_t i = 0; i < mark_count; i++)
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
static int64_t mark_compiled(struct kv* s, int64_t t) {
    mark_count = 0;
    struct kv_cursor c;
    uint8_t          prefix = 'i';
    int64_t          r = kv_seek(s, t, &c, &prefix, 1);
    for (uint64_t entries = 0; !r && c.key[0] == prefix; entries++) {
        if (entries == ENTRIES_MAX)
            return SYS_E_FULL;
        /* Without the authenticated edges even v1 children may be live.
         * Refuse before the sweep writes anything. A v1-only store still collects. */
        if (c.key_len == COMPILED_KEY && !build_jobs)
            return INIT_E_COMPILER;
        struct build_metadata m;
        if (c.key_len == COMPILED_KEY && authenticated(c.key, c.value, c.value_len, &m)
            && (((rooted(c.key + 1) || catalog_names(c.key + 1))
                 && !memcmp(c.key + BINARY_KEY, active_toolchain, 32))
                || running_binary(m.binary)))
        {
            if (!mark_key(c.key, c.key_len))
                return SYS_E_FULL;
        }
        r = kv_next(s, &c);
    }
    if (r < 0 && r != KV_E_NOTFOUND)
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
        uint8_t binary[BINARY_KEY]; /* its executable, the cache's binary under its own hash */
        binary_key(binary, m.binary);
        if (!mark_key(binary, BINARY_KEY))
            return SYS_E_FULL;
        for (uint32_t j = 0; j < m.count; j++) {
            struct build_edge edge;
            memcpy(&edge, row + BUILD_TAG_SIZE + sizeof m + j * sizeof edge, sizeof edge);
            uint8_t key[COMPILED_KEY];
            compiled_key(key, edge.hash, mark->key + BINARY_KEY);
            if (!mark_key(key, edge.kind == BUILD_CODE ? COMPILED_KEY : BINARY_KEY))
                return SYS_E_FULL;
        }
    }
    return 0;
}
