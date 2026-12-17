"""Apply only to a private copy of the completed foundation study export."""
from pathlib import Path

if not __debug__ or Path(".git").exists() or not Path("../.foundation-study").is_file():
    raise SystemExit("Expected a disposable foundation-study copy")
path = Path("apps/init.c")
s = path.read_text()
assert "study root " in s and "prepared row " not in s
s = s.replace("static int64_t stage_programs(", """static void study_hash(const uint8_t*);
static int64_t stage_programs(""")
s = s.replace("        memcpy(p->binary, build.meta.binary, 32);", r'''        memcpy(p->binary, build.meta.binary, 32);
        const uint8_t* mapped = cell_mem_map(objects[o].mem, NULL);
        if (!mapped || objects[o].size < SYS_BINARY_RUNTIME + 32)
            return INIT_E_BUILD;
        SAY("prepared row ");
        study_hash(image.trailer.key.code);
        SAY(" ");
        study_hash(p->binary);
        SAY(" ");
        put_u64(objects[o].size);
        SAY(" ");
        study_hash(mapped + SYS_BINARY_RUNTIME);
        SAY(" ");
        study_hash(active_toolchain);
        SAY(" ");
        put_u64(build.meta.count);
        SAY(" ");
        put_u64(image.manifest.count);
        SAY("\n");
        for (uint32_t a = 0; a < image.manifest.count; a++) {
            SAY("prepared asset ");
            study_hash(image.manifest.slots + a * 32);
            SAY("\n");
        }''')
s = s.replace("            bool                     content = edge->kind == BUILD_CONTENT;", r'''            SAY("prepared edge ");
            put_u64(edge->kind);
            SAY(" ");
            study_hash(edge->hash);
            SAY("\n");
            bool content = edge->kind == BUILD_CONTENT;''')
s = s.replace("        r = store_artifact(bytes, size, leaf->binary);",r'''        SAY("prepared catalog ");
        study_hash(leaf->binary);
        SAY(" ");
        put_u64(size);
        SAY("\n");
        r = store_artifact(bytes, size, leaf->binary);''')
# Only the explicit management operation perturbs the disposable cache.
# Verify both the overwrite and subsequent collection. Never touch exact artifacts.
hook = r'''
static int64_t study_collect(void) {
    static uint8_t keys[128][COMPILED_KEY];
    unsigned count = 0;
    int64_t t = cache_read();
    if (t < 0)
        return t;
    struct kv_cursor c;
    uint8_t prefix = 'i';
    int64_t r = kv_seek(cache, t, &c, &prefix, 1);
    for (unsigned i = 0; i < ENTRIES_MAX && !r && c.key[0] == 'i'; i++) {
        if (c.key_len == COMPILED_KEY) {
            if (count == 128) {
                r = SYS_E_FULL;
                break;
            }
            memcpy(keys[count++], c.key, COMPILED_KEY);
        }
        r = kv_next(cache, &c);
    }
    (void)kv_end_read(cache, t);
    if (r < 0 && r != KV_E_NOTFOUND)
        return r;
    const uint8_t stale = 42;
    for (unsigned i = 0; i < count; i++) {
        r = cache_write(keys[i], COMPILED_KEY, &stale, 1);
        if (r < 0)
            return r;
        t = cache_read();
        if (t < 0)
            return t;
        const uint8_t* value;
        int64_t n = kv_get(cache, t, keys[i], COMPILED_KEY, &value);
        int ok = n == 1 && value[0] == stale;
        (void)kv_end_read(cache, t);
        if (!ok)
            return INIT_E_BUILD;
        SAY("prepared changed ");
        study_hash(keys[i] + 1);
        SAY("\n");
    }
    r = collect();
    if (r < 0)
        return r;
    t = cache_read();
    if (t < 0)
        return t;
    for (unsigned i = 0; i < count; i++) {
        const uint8_t* value;
        if (kv_get(cache, t, keys[i], COMPILED_KEY, &value) != KV_E_NOTFOUND) {
            (void)kv_end_read(cache, t);
            return INIT_E_BUILD;
        }
        SAY("prepared evicted ");
        study_hash(keys[i] + 1);
        SAY("\n");
    }
    (void)kv_end_read(cache, t);
    return r;
}

'''
where = s.rindex("static int request(const struct sys_event")
s = s[:where]+hook+s[where:]
s = s.replace("case INIT_COLLECT:      result = collect();", "case INIT_COLLECT:      result = study_collect();")
assert s.count("study_collect") == 2 and "prepared edge" in s
path.write_text(s)
