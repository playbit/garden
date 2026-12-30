/* Test only. tests/compiler/reuse.py includes this in a copy of init and
 * routes the three places where a request can lead to a compiler job
 * through study_row. A policy there can only turn a hit into a miss. The
 * installation key, the rows' tags, collection and the checks that give a
 * service its role are init's own and see every row as before.
 *
 * A pin on the disk names the policy, so one binary runs all three:
 *   study/boot   use a row only if this boot made it
 *   study/kept   as boot, and a running program's child may also come from
 *                a retained selection
 *   neither      use every authenticated row, as init does
 *
 * A retained selection is the closure of an executable that a pin under
 * keep/ names, or of the booted slot. The fixture finds its edges in
 * the authenticated compiler rows of the toolchain that is running, since
 * no table of a selection is stored apart from them yet. It therefore
 * assumes the key, the rows and the compiler of the boot that made the
 * choice. A request by source never uses a retained selection. */
#define STUDY_ROWS 256
enum study_site { STUDY_REQUEST, STUDY_CHILD };
struct study_set {
    uint32_t count;
    uint8_t  key[STUDY_ROWS][COMPILED_KEY];
};
static struct study_set study_made, study_kept;

static bool study_has(const struct study_set* s, const uint8_t key[COMPILED_KEY]) {
    for (uint32_t i = 0; i < s->count; i++)
        if (!memcmp(s->key[i], key, COMPILED_KEY))
            return true;
    return false;
}

static void study_add(struct study_set* s, const uint8_t key[COMPILED_KEY]) {
    if (study_has(s, key))
        return;
    if (s->count == STUDY_ROWS)
        fail("study: too many rows");
    memcpy(s->key[s->count++], key, COMPILED_KEY);
}

static void study_built(const uint8_t key[COMPILED_KEY]) {
    study_add(&study_made, key);
}

static bool study_root(const uint8_t code[32], const uint8_t binary[32]) {
    for (uint32_t i = 0; i < pin_count; i++)
        if (pins[i].len > 5 && !memcmp(pins[i].name, "keep/", 5)
            && !memcmp(pins[i].hash, binary, 32))
            return true;
    for (uint32_t i = 0; i < booted.count; i++)
        if (!memcmp(booted.entries[i].code, code, 32)
            && !memcmp(booted.entries[i].binary, binary, 32))
            return true;
    return false;
}

/* Read again at each lookup: a pin can have moved. */
static void study_retained(void) {
    study_kept.count = 0;
    int64_t t = cache_read();
    if (t < 0 || pins_load(cache, t) < 0)
        fail("study: pins");
    struct kv_cursor c;
    uint8_t          i = 'i';
    int64_t          r = kv_seek(cache, t, &c, &i, 1);
    for (uint64_t turn = 0; r == 0 && turn < ENTRIES_MAX && c.key[0] == 'i'; turn++) {
        struct build_metadata meta;
        if (c.key_len == COMPILED_KEY && !memcmp(c.key + BINARY_KEY, active_toolchain, 32)
            && authenticated(c.key, c.value, c.value_len, &meta)
            && study_root(c.key + 1, meta.binary))
            study_add(&study_kept, c.key);
        r = kv_next(cache, &c);
    }
    (void)kv_end_read(cache, t);
    for (uint32_t n = 0; n < study_kept.count; n++) { /* grows to its closure */
        struct build_result row;
        if (compiled_row(study_kept.key[n], &row))
            continue;
        for (uint32_t e = 0; e < row.meta.count; e++) {
            uint8_t key[COMPILED_KEY];
            compiled_key(key, row.edges[e].hash, active_toolchain);
            if (row.edges[e].kind == BUILD_CODE)
                study_add(&study_kept, key);
        }
    }
}

/* Any compiled_row that a compiler job could follow. */
static int64_t study_row(
    const uint8_t key[COMPILED_KEY], struct build_result* result, enum study_site site) {
    study_retained();
    int64_t r = compiled_row(key, result);
    bool    boot = pin_find("study/boot", 10) >= 0, choice = pin_find("study/kept", 10) >= 0;
    bool    made = study_has(&study_made, key), kept = study_has(&study_kept, key);
    bool    use = !r && ((!boot && !choice) || made || (choice && kept && site == STUDY_CHILD));
    char    line[160] = "study: request ";
    if (site == STUDY_CHILD)
        memcpy(line + 7, "child   ", 8);
    uint32_t n = 15;
    for (uint32_t k = 1; k <= 32; k++) {
        line[n++] = "0123456789abcdef"[key[k] >> 4];
        line[n++] = "0123456789abcdef"[key[k] & 15];
    }
    memcpy(line + n, " row 0 made 0 kept 0 use 0\n", 27);
    line[n + 5] += !r;
    line[n + 12] += made;
    line[n + 19] += kept;
    line[n + 25] += use;
    cell_write(line, n + 27);
    return use || (r && r != INIT_E_NOBINARY) ? r : INIT_E_NOBINARY;
}

static int64_t study_object(const uint8_t key[COMPILED_KEY], struct build_result* result) {
    int64_t r = study_row(key, result, STUDY_REQUEST);
    return r < 0 ? r : compiled_payload(key, &result->meta);
}
