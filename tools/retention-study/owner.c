/* A disposable first cell. The driver writes init.c beside this file, the
 * production source with three hooks. Root boots run the production path
 * whole. A bare boot runs the plan carried by its only binary. */
#include "cell/cell.h"
struct kv;
static int64_t study_mark(struct kv* s, int64_t t); /* in place of sweep's mark_cache */
static void    study_batch(void);                   /* after each batch a sweep deletes */
static void    study(void);                         /* before the first start */
#include "init.c"
#include "cell/boot_selection.h"

enum { CONTROL, CANDIDATE, IGNORE_LIVE };
enum { CUT_NONE, CUT_MEMORY, CUT_SYNCED, CUT_BATCH, CUT_NOW };
static uint32_t mode, cut_at;

static void cut(uint32_t point) {
    if (cut_at != point)
        return;
    SAY("study cut\n");
    for (;;)
        (void)cell_wait_until(UINT64_MAX);
}

static void study_batch(void) {
    if (cut_at != CUT_BATCH)
        return;
    /* A batch commits without SYNC. Make it durable, then cut. */
    int64_t store = cell_store_handle();
    cell_assert(cell_commit(&store, 1, SYS_COMMIT_SYNC) >= 0);
    cut(CUT_BATCH);
}

static void put_hash(const uint8_t hash[32]) {
    char out[64];
    for (uint32_t i = 0; i < sizeof out; i++)
        out[i] = "0123456789abcdef"[(hash[i / 2] >> (i % 2 ? 0 : 4)) & 15];
    cell_write(out, sizeof out);
}

static void put_i64(int64_t v) {
    if (v < 0)
        SAY("-");
    put_u64(v < 0 ? 0 - (uint64_t)v : (uint64_t)v);
}

/* ---- The candidate: collection from selections ------------------------- */

/* One record per named owner, s || name. Its value is the v4 header a boot
 * slot already holds, so slots, previous and names share one reader. */
#define HOLD_KEY_MAX (1 + INIT_PIN_NAME_MAX)

/* A start between its choice and its record, and a cell that runs. */
struct use {
    bool                 used, running;
    char                 name[INIT_PIN_NAME_MAX];
    struct sys_boot_slot choice;
    int64_t              owner, ready;
};
static struct use uses[4];

static const char* refused; /* what a mark could not validate */

static int64_t refuse(const char* why, int64_t r) {
    refused = why;
    return r;
}

/* The bytes B, which have to be held when required. */
static int64_t mark_bytes(struct kv* s, int64_t t, const uint8_t hash[32], bool required) {
    uint8_t             key[BINARY_KEY];
    const uint8_t*      value;
    struct binary_entry e;
    binary_key(key, hash);
    int64_t n = kv_get(s, t, key, BINARY_KEY, &value);
    if (n < 0 && n != KV_E_NOTFOUND)
        return n;
    if (n < 0 || entry_read(value, n, &e) < 0)
        return required ? refuse("bytes a root names are missing", INIT_E_NOBINARY) : 0;
    return mark_key(key, BINARY_KEY) ? 0 : SYS_E_FULL;
}

/* The slot carries its own Bedrock and init. Their cache entries only
 * serve another stage, so a slot does not require them. */
static int64_t mark_choice(struct kv* s, int64_t t, const struct sys_boot_slot* h) {
    if (!root_header(h))
        return refuse("a selection does not validate", SYS_E_INVALID);
    int64_t r = mark_bytes(s, t, h->bedrock_hash, false);
    if (!r)
        r = mark_bytes(s, t, h->init_hash, false);
    if (boot_source(h)) {
        for (uint32_t i = 0; !r && i < h->program_count; i++)
            r = mark_bytes(s, t, h->programs[i].binary, true);
        return r;
    }
    struct root_line line;
    if (line_parse(h->line, h->line_len, &line) < 0)
        return refuse("a packaged line does not validate", SYS_E_INVALID);
    for (uint32_t i = 0; !r && i < ROOT_ROLES; i++)
        if (line.has[i])
            r = mark_bytes(s, t, line.hash[i], true);
    return r;
}

/* Today's admission of the three privileged services still reads their
 * authenticated rows. Keep those rows as they are and follow no edge. */
static int64_t mark_admission(struct kv* s, int64_t t, const struct sys_boot_slot* h) {
    for (uint32_t i = 0; boot_source(h) && i < h->program_count; i++) {
        const uint8_t* code = h->programs[i].code;
        if (memcmp(code, gateway_code, 32) && memcmp(code, vault_code, 32)
            && memcmp(code, clipboard_code, 32))
            continue;
        struct kv_cursor c;
        uint8_t          key[BINARY_KEY];
        binary_key(key, code);
        int64_t r = kv_seek(s, t, &c, key, sizeof key);
        for (; !r && !memcmp(c.key, key, sizeof key); r = kv_next(s, &c))
            if (c.key_len == COMPILED_KEY && !mark_key(c.key, c.key_len))
                return SYS_E_FULL;
        if (r < 0 && r != KV_E_NOTFOUND)
            return r;
    }
    return 0;
}

static int64_t mark_slots(struct kv* s, int64_t t) {
    struct sys_boot_slot previous;
    int64_t              found = previous_read(0, &previous);
    if (found < 0 && found != KV_E_NOTFOUND)
        return refuse("the previous choice does not validate", found);
    for (uint32_t k = 0; k < SYS_BOOT_SLOTS + (found == 0); k++) {
        const struct sys_boot_slot* h = k == SYS_BOOT_SLOTS ? &previous : slot_at(k);
        if (h->magic == 0 && h->state == SYS_BOOT_SLOT_EMPTY)
            continue;
        int64_t r = mark_choice(s, t, h);
        if (!r)
            r = mark_admission(s, t, h);
        if (r < 0)
            return r;
    }
    return 0;
}

static int64_t mark_holds(struct kv* s, int64_t t) {
    struct kv_cursor c;
    uint8_t          prefix = 's';
    int64_t          r = kv_seek(s, t, &c, &prefix, 1);
    for (uint32_t n = 0; !r && c.key[0] == prefix; n++) {
        struct sys_boot_slot h;
        if (n == PINS_MAX || c.key_len < 2 || c.key_len > HOLD_KEY_MAX || c.value_len != sizeof h)
            return refuse("a hold of an unknown shape", SYS_E_INVALID);
        memcpy(&h, c.value, sizeof h);
        if (!boot_source(&h))
            return refuse("a hold of an unknown version", SYS_E_INVALID);
        r = mark_choice(s, t, &h);
        if (!r)
            r = kv_next(s, &c);
    }
    return r == KV_E_NOTFOUND ? 0 : r;
}

static bool app_name(const struct pin* p) {
    return p->len > 4 && !memcmp(p->name, "app/", 4);
}

/* A cached G program: its trailer. Zero for other bytes. */
static bool program_trailer(const uint8_t hash[32], struct sys_program* out) {
    int64_t size, mem = cell_cached_program(hash, &size);
    if (mem < 0)
        return false;
    bool program = size >= (int64_t)sizeof *out;
    if (program) {
        memcpy(out, (const uint8_t*)cell_mem_frozen(mem, NULL) + size - sizeof *out, sizeof *out);
        program = !memcmp(out->magic, SYS_PROGRAM_MAGIC, 8);
    }
    drop(mem);
    return program;
}

/* A name that needs a selection: an app whose value is a G program, by P
 * or by B, has children that only a selection names. Any other value is a
 * hold on exact bytes, which have to be there. */
static bool names_program(const struct pin* p, struct sys_program* trailer) {
    struct binary_entry e;
    return entry_get(p->hash, &e) != 0 || (app_name(p) && program_trailer(p->hash, trailer));
}

static int64_t mark_pins(struct kv* s, int64_t t) {
    for (uint32_t i = 0; i < pin_count; i++) {
        struct sys_program trailer;
        if (names_program(&pins[i], &trailer))
            return refuse("a pin names no selection", INIT_E_NOBINARY);
        int64_t r = mark_bytes(s, t, pins[i].hash, true);
        if (r < 0)
            return r;
    }
    return 0;
}

/* The production walk's last step over the marks from first on. For a named
 * owner a runtime neither embedded nor held refuses the sweep: nothing here
 * could start those bytes. A slot may name one its own Bedrock embeds. */
static int64_t mark_runtimes(struct kv* s, int64_t t, uint32_t first, bool required) {
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA + SYS_BINARY_RUNTIME;
    for (uint32_t i = first, count = mark_count; i < count; i++) {
        if (marks[i].len != BINARY_KEY)
            continue;
        uint8_t prefix[CACHE_PREFIX], key[BINARY_KEY];
        int64_t size = cache_prefix(s, t, marks[i].key, prefix);
        if (size < 0)
            return size;
        const uint8_t* id = runtime_digest(prefix, (uint64_t)size);
        int64_t        r = mark_runtime(s, t, id);
        if (r < 0)
            return r;
        if (!required || !id || !memcmp(id, boot, 32))
            continue;
        binary_key(key, id);
        if (!marked(key, BINARY_KEY))
            return refuse("a runtime is missing", INIT_E_NOBINARY);
    }
    return 0;
}

static int64_t mark_selections(struct kv* s, int64_t t) {
    mark_count = 0;
    int64_t r = mark_holds(s, t);
    if (!r)
        r = mark_pins(s, t);
    for (uint32_t i = 0; !r && i < sizeof uses / sizeof uses[0]; i++)
        if (uses[i].used && !(uses[i].running && mode == IGNORE_LIVE))
            r = mark_choice(s, t, &uses[i].choice);
    if (!r)
        r = mark_runtimes(s, t, 0, true);
    uint32_t named = mark_count;
    if (!r)
        r = mark_slots(s, t);
    return r < 0 ? r : mark_runtimes(s, t, named, false);
}

static int64_t study_mark(struct kv* s, int64_t t) {
    refused = NULL;
    uint64_t begin = build_now();
    int64_t  r = mode == CONTROL ? mark_cache(s, t) : mark_selections(s, t);
    uint64_t elapsed = build_now() - begin;
    uint64_t bytes = 0;
    for (uint32_t i = 0; i < mark_count; i++) {
        const uint8_t*      value;
        struct binary_entry e;
        int64_t             n = kv_get(s, t, marks[i].key, marks[i].len, &value);
        if (marks[i].len == BINARY_KEY && n >= 0 && entry_read(value, n, &e) > 0)
            bytes += e.size;
    }
    SAY("study marked ");
    put_u64(mark_count);
    SAY(" keys ");
    put_u64(bytes);
    SAY(" bytes in ");
    put_u64(elapsed);
    SAY(" ns\n");
    return r;
}

/* ---- Publication and conversion ---------------------------------------- */

static uint32_t hold_key(uint8_t key[HOLD_KEY_MAX], uint8_t prefix, const char* name) {
    uint32_t n = (uint32_t)length(name, INIT_PIN_NAME_MAX);
    key[0] = prefix;
    memcpy(key + 1, name, n);
    return 1 + n;
}

/* The record replaces the name's pin in one transaction, durable before
 * the caller learns of it. A NULL choice deletes the record. */
static int64_t publish(const char* name, const struct sys_boot_slot* h) {
    uint8_t  key[HOLD_KEY_MAX];
    uint32_t n = hold_key(key, 's', name);
    int64_t  w = cache_writer();
    if (w < 0)
        return w;
    int64_t r =
        h ? kv_put(cache, w, key, n, (const uint8_t*)h, sizeof *h) : kv_del(cache, w, key, n);
    if (!r && h) {
        hold_key(key, 'p', name);
        r = kv_del(cache, w, key, n);
        r = r == KV_E_NOTFOUND ? 0 : r;
    }
    if (r < 0)
        return cache_abort(w, store_error(r));
    cell_assert(kv_commit(cache, w) >= 0);
    cut(CUT_MEMORY);
    garbage = 1;
    int64_t store = cell_store_handle();
    r = cell_commit(&store, 1, SYS_COMMIT_SYNC);
    if (r >= 0)
        cut(CUT_SYNCED);
    return r < 0 ? r : pins_read();
}

/* The complete selection the rows of one toolchain give code: every edge
 * authenticated, all bytes held. Or those bytes alone, with no edge. Its
 * public blobs travel with it. */
static int64_t historical(
    const uint8_t         code[32],
    const uint8_t*        toolchain,
    const uint8_t*        alone,
    struct sys_boot_slot* h) {
    static struct prepared_selection s;
    static struct build_result       build;
    struct boot_blobs                blobs = { 0 };
    selection_begin(&s, code);
    for (uint32_t i = 0; i < s.count; i++) {
        uint8_t             key[COMPILED_KEY];
        struct binary_entry e;
        int64_t             r;
        if (s.entries[i].kind == BUILD_CONTENT) {
            r = entry_get(s.entries[i].code, &e);
            if (!r)
                r = selection_bind(&s, i, s.entries[i].code, NULL, 0);
            if (r < 0)
                return r;
            continue;
        }
        if (alone) {
            memset(&build.meta, 0, sizeof build.meta);
            memcpy(build.meta.binary, alone, 32);
            r = 0;
        } else {
            compiled_key(key, s.entries[i].code, toolchain);
            r = compiled_row(key, &build);
        }
        if (!r)
            r = selection_bind(&s, i, build.meta.binary, build.edges, build.meta.count);
        int64_t size, mem = r < 0 ? r : cell_cached_program(build.meta.binary, &size);
        if (mem < 0)
            return mem;
        struct cell_asset_manifest m;
        r = cell_assets(cell_mem_frozen(mem, NULL), (uint64_t)size, &m)
              ? require_blobs(&blobs, &m)
              : INIT_E_ASSETS;
        drop(mem);
        if (r < 0)
            return r;
    }
    *h = (struct sys_boot_slot){ .magic = SYS_BOOT_SLOT_MAGIC, .state = SYS_BOOT_SLOT_ROOT };
    int64_t r = boot_retain(h, &s);
    if (r < 0)
        return r;
    if (blobs.count) {
        if (h->program_count == BOOT_PROGRAMS_MAX)
            return INIT_E_TOOBIG;
        uint64_t size;
        int64_t  mem = pack_blobs(&blobs, &size);
        if (mem < 0)
            return mem;
        struct sys_boot_program* leaf = &h->programs[h->program_count++];
        const uint8_t*           bytes = cell_mem_map(mem, NULL);
        sha256(bytes, size, leaf->binary);
        memcpy(leaf->code, leaf->binary, 32);
        h->has_catalog = 1;
        r = store_artifact(bytes, size, leaf->binary);
        drop(mem);
        if (r < 0)
            return r;
    }
    boot_binding(h, h->binding);
    return 0;
}

/* Rows of code in key order, strictly after at. */
static int64_t next_toolchain(const uint8_t code[32], uint8_t at[COMPILED_KEY], bool first) {
    int64_t t = cache_read();
    if (t < 0)
        return t;
    struct kv_cursor c;
    int64_t          r = kv_seek(cache, t, &c, at, first ? BINARY_KEY : COMPILED_KEY);
    while (!r && (c.key_len != COMPILED_KEY || (!first && !memcmp(c.key, at, COMPILED_KEY))))
        r = kv_next(cache, &c);
    if (!r && (c.key[0] != 'i' || memcmp(c.key + 1, code, 32)))
        r = KV_E_NOTFOUND;
    if (!r)
        memcpy(at, c.key, COMPILED_KEY);
    (void)kv_end_read(cache, t);
    return r;
}

/* The one selection a pin can mean. The active toolchain's is what a start
 * would open. Without it, a single complete choice of an older toolchain.
 * Two of those say nothing about which one the person ran. */
static int64_t choice_of(const struct pin* p, struct sys_boot_slot* out) {
    struct sys_program trailer;
    uint8_t            code[32];
    bool               by_bytes = app_name(p) && program_trailer(p->hash, &trailer);
    memcpy(code, by_bytes ? trailer.key.code : p->hash, 32);
    uint8_t at[COMPILED_KEY];
    binary_key(at, code);
    uint32_t found = 0;
    bool     unclear = false;
    for (bool first = true;; first = false) {
        int64_t r = next_toolchain(code, at, first);
        if (r == KV_E_NOTFOUND)
            break;
        if (r < 0)
            return r;
        struct sys_boot_slot h;
        if (historical(code, at + BINARY_KEY, NULL, &h) < 0) {
            unclear = true;
            continue;
        }
        if (by_bytes && memcmp(h.programs[0].binary, p->hash, 32))
            continue;
        bool active = !memcmp(at + BINARY_KEY, active_toolchain, 32);
        if (active || !found || memcmp(h.binding, out->binding, 32))
            found++;
        *out = h;
        if (active)
            return 0;
    }
    /* A start by bytes binds no child, so those bytes are the whole choice.
     * A linked app whose row was collected looks the same. Its child is gone. */
    if (!found && !unclear && by_bytes)
        return historical(code, NULL, p->hash, out);
    return found == 1 ? 0 : found ? SYS_E_BUSY : INIT_E_NOBINARY;
}

static void convert(void) {
    cell_assert(!pins_read());
    static struct pin old[PINS_MAX];
    uint32_t          count = pin_count;
    memcpy(old, pins, sizeof old);
    for (uint32_t i = 0; i < count; i++) {
        struct sys_program   trailer;
        struct sys_boot_slot h;
        if (!names_program(&old[i], &trailer))
            continue;
        int64_t r = choice_of(&old[i], &h);
        if (!r)
            r = publish(old[i].name, &h);
        SAY("study convert ");
        cell_write(old[i].name, old[i].len);
        SAY(" ");
        put_i64(r);
        SAY("\n");
    }
}

/* ---- Starts from a record ----------------------------------------------- */

static int64_t hold_read(const char* name, struct sys_boot_slot* h) {
    uint8_t  key[HOLD_KEY_MAX];
    uint32_t n = hold_key(key, 's', name);
    int64_t  t = cache_read();
    if (t < 0)
        return t;
    const uint8_t* value;
    int64_t        len = kv_get(cache, t, key, n, &value);
    if (len == sizeof *h)
        memcpy(h, value, sizeof *h);
    (void)kv_end_read(cache, t);
    return len == sizeof *h ? 0 : len < 0 ? len : SYS_E_INVALID;
}

static struct use* use_named(const char* name) {
    for (uint32_t i = 0; i < sizeof uses / sizeof uses[0]; i++)
        if (uses[i].used && !memcmp(uses[i].name, name, sizeof uses[i].name))
            return &uses[i];
    return NULL;
}

struct opening {
    struct cell_asset_catalog assets;
    const char*               release; /* drop this record and collect once, mid-open */
};

static void collection(uint32_t how) {
    mode = how;
    uint64_t begin = build_now();
    int64_t  r = collect();
    uint64_t elapsed = build_now() - begin;
    SAY("study collect ");
    put_u64(how);
    SAY(" result ");
    put_i64(r);
    SAY(" ns ");
    put_u64(elapsed);
    if (refused) {
        SAY(" refused: ");
        put_str(refused);
    }
    SAY("\n");
}

static int64_t bind_assets(
    void* context, const struct prepared_entry* p, int64_t mem, int64_t size) {
    struct opening* o = context;
    (void)p;
    if (o->release) {
        const char* name = o->release;
        o->release = NULL;
        cell_assert(publish(name, NULL) >= 0);
        collection(CANDIDATE);
    }
    struct cell_asset_manifest m;
    if (!cell_assets(cell_mem_frozen(mem, NULL), (uint64_t)size, &m))
        return INIT_E_BUILD;
    return cell_manifest_blobs(&o->assets, &m);
}

static void app_wait(struct use* u, int64_t signal) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)u->ready) {
            int64_t got;
            cell_assert(e->size == sizeof got);
            memcpy(&got, e->payload, sizeof got);
            cell_event_done();
            if (got == signal)
                return;
            cell_msg_recv(u->ready, 1);
        } else if (e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)u->owner) {
            struct sys_ended ended;
            memcpy(&ended, e->payload, sizeof ended);
            cell_event_done();
            cell_assert(!signal && !ended.code);
            return;
        } else {
            cell_event_done();
        }
    }
}

enum { START_RELEASE = 1, START_UNREGISTERED = 2 };
/* The recorded choice alone decides every byte: no row, no compiler. */
static void app_start(const char* name, uint32_t flags) {
    struct use* u = NULL;
    for (uint32_t i = 0; !u && i < sizeof uses / sizeof uses[0]; i++)
        u = uses[i].used ? NULL : &uses[i];
    cell_assert(u && !use_named(name));
    memset(u, 0, sizeof *u);
    memcpy(u->name, name, sizeof u->name);
    int64_t                   r = hold_read(name, &u->choice);
    struct prepared_selection s;
    if (!r)
        r = boot_selection(&u->choice, &s);
    struct opening     o = { .release = flags & START_RELEASE ? name : NULL };
    int64_t            held_assets = r < 0 ? 0 : open_boot_assets(&u->choice, &o.assets);
    struct sys_program trailer;
    if (r < 0 || held_assets < 0 || !program_trailer(u->choice.programs[0].binary, &trailer)) {
        SAY("study start refused\n");
        return;
    }
    u->used = !(flags & START_UNREGISTERED);
    int64_t program = cell_selection_open(instance_, &s, &trailer.key, bind_assets, &o);
    drop(held_assets);
    if (program < 0) {
        u->used = false;
        SAY("study open failed ");
        put_i64(program);
        SAY("\n");
        return;
    }
    int64_t send;
    cell_assert(!pair_of(1, &u->ready, &send));
    struct sys_attachment cap = {
        (uint64_t)send, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE
    };
    uint64_t              payload = 0;
    struct sys_cell_spawn a = {
        .instance = (uint64_t)instance_,
        .ram_share = 64 * SYS_BLOCK_SIZE,
        .slot = SYS_CELL_ANY,
        .binary = (uint64_t)program,
        .payload = (uintptr_t)&payload,
        .bytes = sizeof payload,
        .caps = (uintptr_t)&cap,
        .ncaps = 1
    };
    memcpy(a.key.boot, trailer.key.boot, 32);
    int64_t  heap, store;
    uint64_t n = length(name, INIT_PIN_NAME_MAX);
    cell_assert(
        !cell_start_spaces(instance_, name, n, SYS_SPACE_OPEN_DEFAULT_STORE, &heap, &store));
    a.heap = (uint64_t)heap;
    a.store = (uint64_t)store;
    cell_assert(!cell_start_label(&a, name, n));
    u->owner = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 0, 0, 0, 0);
    cell_assert(u->owner > 0);
    drop(program);
    u->used = u->running = true;
    cell_msg_recv(u->ready, 1);
    app_wait(u, 1);
    SAY("study started ");
    put_str(name);
    SAY("\n");
}

static void app_finish(const char* name) {
    struct use* u = use_named(name);
    cell_assert(u && u->running);
    cell_msg_recv(u->ready, 1);
    app_wait(u, 0);
    drop(u->owner);
    drop(u->ready);
    u->used = false;
    SAY("study finished ");
    put_str(name);
    SAY("\n");
}

/* ---- The plan ------------------------------------------------------------ */

static void inventory(void) {
    int64_t t = cache_read();
    cell_assert(t >= 0);
    struct kv_cursor c;
    uint8_t          first = 'i';
    uint32_t         rows = 0;
    int64_t          r = kv_seek(cache, t, &c, &first, 1);
    for (; !r; r = kv_next(cache, &c)) {
        struct binary_entry e;
        if (c.key[0] == 'i' && c.key_len == COMPILED_KEY) {
            rows++;
        } else if (c.key[0] == 'i' && c.key_len == BINARY_KEY) {
            cell_assert(entry_read(c.value, c.value_len, &e) > 0);
            SAY("study holds ");
            put_hash(c.key + 1);
            SAY(" ");
            put_u64(e.size);
            SAY("\n");
        } else if (c.key[0] == 'p' || c.key[0] == 's') {
            cell_write(c.key[0] == 'p' ? "study pin " : "study record ", c.key[0] == 'p' ? 10 : 13);
            cell_write((const char*)c.key + 1, c.key_len - 1);
            SAY(" ");
            put_hash(c.key[0] == 'p' ? c.value : ((const struct sys_boot_slot*)c.value)->binding);
            SAY("\n");
        }
    }
    cell_assert(r == KV_E_NOTFOUND);
    (void)kv_end_read(cache, t);
    SAY("study rows ");
    put_u64(rows);
    SAY("\n");
}

struct row {
    uint8_t  program[32], toolchain[32], binary[32];
    uint32_t size, count;
    uint8_t  edges[];
};

static void row_write(const struct row* q) {
    static uint8_t
                          row[BUILD_TAG_SIZE + sizeof(struct build_metadata)
                              + BUILD_EDGES_MAX * sizeof(struct build_edge)];
    uint8_t               key[COMPILED_KEY];
    struct build_metadata m = { .version = 2, .size = q->size, .count = q->count };
    memcpy(m.binary, q->binary, 32);
    memcpy(row + BUILD_TAG_SIZE, &m, sizeof m);
    memcpy(row + BUILD_TAG_SIZE + sizeof m, q->edges, q->count * sizeof(struct build_edge));
    compiled_key(key, q->program, q->toolchain);
    uint32_t n = metadata_size(&m);
    binding_tag(key, row + BUILD_TAG_SIZE, n, row);
    cell_assert(!cache_write(key, sizeof key, row, BUILD_TAG_SIZE + n));
}

/* The production confirmation, as if this run had booted current. */
static void confirm(void) {
    root_boot = 1;
    root_slot = SYS_BOOT_SLOT_CURRENT;
    system_root.ready = 1;
    memcpy(launch_build, slot_at(SYS_BOOT_SLOT_CURRENT)->binding, 32);
    cell_assert(!good());
    system_root.ready = 0;
    root_boot = 0;
}

enum { CLEAR_PREVIOUS = SYS_BOOT_SLOTS };
static void clear(uint32_t k) {
    if (k == CLEAR_PREVIOUS) {
        uint8_t key[33] = { 'r' };
        memcpy(key + 1, slot_at(SYS_BOOT_SLOT_GOOD)->binding, 32);
        cell_assert(!cache_write(key, sizeof key, NULL, 0) && cache_commit() >= 0);
        return;
    }
    memset(slot_at(k), 0, sizeof(struct sys_boot_slot));
    cell_assert(slots_commit() >= 0);
}

enum { SPOIL_SLOT, SPOIL_HOLD, SPOIL_BYTES, SPOIL_SHAPE };
static void spoil(uint32_t what, const uint8_t* arg) {
    uint8_t key[HOLD_KEY_MAX];
    if (what == SPOIL_SLOT) {
        slot_at(SYS_BOOT_SLOT_TRIAL)->programs[0].binary[0] ^= 1;
        cell_assert(slots_commit() >= 0);
    } else if (what == SPOIL_BYTES) {
        cell_assert(!entry_drop(arg));
    } else {
        struct sys_boot_slot h;
        cell_assert(!hold_read((const char*)arg, &h));
        h.programs[0].binary[0] ^= 1;
        uint32_t n = hold_key(key, 's', (const char*)arg);
        cell_assert(!cache_write(key, n, (const uint8_t*)&h, sizeof h - (what == SPOIL_SHAPE)));
    }
    cell_assert(cache_commit() >= 0);
}

enum op {
    OP_PUT = 1,
    OP_STAGE,
    OP_ACTIVATE,
    OP_CONFIRM,
    OP_CLEAR,
    OP_GRANT,
    OP_ROW,
    OP_PIN,
    OP_UNPIN,
    OP_HOLD,
    OP_UNHOLD,
    OP_COLLECT,
    OP_CONVERT,
    OP_INVENTORY,
    OP_START,
    OP_FINISH,
    OP_SPOIL,
    OP_CUT
};
struct step {
    uint32_t op, arg, size, pad;
};

static void perform(const struct step* q, const uint8_t* data) {
    const char* name = (const char*)data; /* INIT_PIN_NAME_MAX bytes, padded with zeros */
    uint32_t    len = (uint32_t)length(name, INIT_PIN_NAME_MAX);
    switch ((enum op)q->op) {
        case OP_PUT: {
            uint8_t hash[32];
            sha256(data, q->size, hash);
            cell_assert(!store_artifact(data, q->size, hash));
            return;
        }
        case OP_STAGE: {
            struct sys_boot_slot h;
            cell_assert(q->size == sizeof h);
            memcpy(&h, data, sizeof h);
            cell_assert(boot_bound(&h) && stage_write(&h) >= 0);
            return;
        }
        case OP_ACTIVATE: cell_assert(!activate(data)); return;
        case OP_CONFIRM:  confirm(); return;
        case OP_CLEAR:    clear(q->arg); return;
        case OP_GRANT:
            build_jobs = q->arg;
            memcpy(active_toolchain, data, 32);
            memcpy(gateway_code, data + 32, 32); /* the host's boot manifest names it */
            return;
        case OP_ROW: row_write((const struct row*)data); return;
        case OP_PIN:
            cell_assert(!finish_pin(prepare_pin(name, len, data + INIT_PIN_NAME_MAX), 0));
            cell_assert(cache_commit() >= 0);
            return;
        case OP_UNPIN: cell_assert(!pin_del(name, len) && cache_commit() >= 0); return;
        case OP_HOLD:  {
            struct sys_boot_slot h;
            memcpy(&h, data + INIT_PIN_NAME_MAX, sizeof h);
            cell_assert(boot_bound(&h) && publish(name, &h) >= 0);
            return;
        }
        case OP_UNHOLD:    cell_assert(publish(name, NULL) >= 0); return;
        case OP_COLLECT:   collection(q->arg); return;
        case OP_CONVERT:   convert(); return;
        case OP_INVENTORY: inventory(); return;
        case OP_START:     app_start(name, q->arg); return;
        case OP_FINISH:    app_finish(name); return;
        case OP_SPOIL:     spoil(q->arg, data); return;
        case OP_CUT:
            cut_at = q->arg;
            cut(CUT_NOW);
            return;
    }
    fail("an unknown step");
}

/* The plan follows a cell binary's bytes, which let Bedrock carry it. Its
 * last 8 bytes give its size. */
static void study(void) {
    if (root_boot)
        return;
    cell_assert(slots_map() && binary_count == 1 && !bank && !cache_open());
    const uint8_t* image = cell_mem_map(binaries[0].mem, NULL);
    uint64_t       size, end = binaries[0].size - sizeof size;
    memcpy(&size, image + end, sizeof size);
    cell_assert(image && size <= end);
    for (uint64_t at = end - size; at < end;) {
        struct step q;
        cell_assert(end - at >= sizeof q);
        memcpy(&q, image + at, sizeof q);
        at += sizeof q;
        cell_assert(q.size <= end - at);
        perform(&q, image + at);
        at += ((uint64_t)q.size + 15) & ~15ull;
    }
    SAY("study done\n");
    leave(0);
}
