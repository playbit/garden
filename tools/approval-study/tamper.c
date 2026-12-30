/* A foreign first cell on a stopped, disposable copy. It has what anyone
 * who can write the disk has: every byte of the store and the boot space,
 * and no key. The runner's study= word names the edit. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

static bool op(const char* name) {
    uint32_t n = length(name, 32);
    return length(study, sizeof study) == n && !memcmp(study, name, n);
}

static uint32_t find(const uint8_t* bytes, uint64_t size, const char* text) {
    uint32_t n = length(text, 64);
    for (uint64_t i = 0; i + n <= size; i++)
        if (!memcmp(bytes + i, text, n))
            return (uint32_t)i;
    return 0;
}

/* Change the first letter of one diagnostic, wherever it is. Same trailer, same P, and
 * a B that prints the change. Bedrock's and init's checks of the slot are
 * all satisfied: its digest is recomputed like any other byte. */
static uint32_t change(struct sys_boot_slot* s, const char* text, bool bytes) {
    for (uint32_t i = 0; i < s->program_count - s->has_catalog; i++) {
        struct sys_boot_program* p = &s->programs[i];
        int64_t                  size, mem = cell_cached_program(p->binary, &size);
        const uint8_t*           from = mem < 0 ? NULL : cell_mem_frozen(mem, NULL);
        uint32_t                 at = from ? find(from, (uint64_t)size, text) : 0;
        if (at && bytes) {
            int64_t copy = cell_mem_create(
                ((uint64_t)size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
            uint8_t* to = copy < 0 ? NULL : cell_mem_map(copy, NULL);
            cell_assert(to != NULL);
            memcpy(to, from, (uint64_t)size);
            for (uint64_t next = at; next; next = find(to, (uint64_t)size, text))
                to[next] ^= 0x20;
            sha256(to, (uint64_t)size, p->binary);
            cell_assert(!store_artifact(to, (uint64_t)size, p->binary));
            drop(copy);
        }
        if (mem > 0)
            drop(mem);
        if (at)
            return i;
    }
    fail("no program with that text");
    return 0;
}

static uint32_t drop_keys(uint8_t prefix, uint32_t len) {
    uint32_t n = 0;
    for (;;) { /* Bound: each turn deletes one entry */
        struct kv_cursor c;
        uint8_t          key[COMPILED_KEY];
        int64_t          t = cache_read();
        cell_assert(t >= 0);
        int64_t r = kv_seek(cache, t, &c, &prefix, 1);
        while (!r && c.key[0] == prefix && c.key_len != len)
            r = kv_next(cache, &c);
        bool found = !r && c.key[0] == prefix;
        if (found)
            memcpy(key, c.key, len);
        cell_assert(kv_end_read(cache, t) == 0);
        if (!found)
            return n;
        cell_assert(!cache_write(key, len, NULL, 0));
        n++;
    }
}

static uint64_t row_bytes;
static uint32_t count_keys(uint8_t prefix, uint32_t len) {
    struct kv_cursor c;
    uint32_t         n = 0;
    int64_t          t = cache_read();
    cell_assert(t >= 0);
    row_bytes = 0;
    for (int64_t r = kv_seek(cache, t, &c, &prefix, 1); !r && c.key[0] == prefix;
         r = kv_next(cache, &c))
        if (c.key_len == len) {
            n++;
            row_bytes += c.key_len + c.value_len;
        }
    cell_assert(kv_end_read(cache, t) == 0);
    return n;
}

static void approval_put(uint8_t kind, const uint8_t binding[32], const uint8_t tag[32]) {
    uint8_t key[APPROVAL_KEY] = { kind };
    memcpy(key + 1, binding, 32);
    cell_assert(!cache_write(key, sizeof key, tag, 32));
}

void cell_main(const struct sys_boot_info* boot) {
    memcpy(installation, boot->identity, sizeof installation);
    boot_cap = (int64_t)boot->boot_cap;
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    self_look();
    cell_assert(!build_jobs && slots_map());
    struct sys_boot_slot* current = slot_at(SYS_BOOT_SLOT_CURRENT);
    uint8_t               before[32], tag[32] = { 0 };
    memcpy(before, current->binding, 32);
    uint32_t n = 0;
    if (op("rows")) {
        n = drop_keys('i', COMPILED_KEY);
    } else if (op("unseal")) {
        n = drop_keys('a', APPROVAL_KEY) + drop_keys('c', APPROVAL_KEY);
    } else if (op("unprepare")) {
        /* Only the staged selection loses its tag. */
        uint8_t key[APPROVAL_KEY] = { 'a' };
        memcpy(key + 1, slot_at(SYS_BOOT_SLOT_TRIAL)->binding, 32);
        cell_assert(!cache_write(key, sizeof key, NULL, 0));
        n = 1;
    } else if (op("child")) {
        n = change(current, "home: on screen", true);
    } else if (op("gateway")) {
        n = change(current, "gateway: halt: ", true);
    } else if (op("edge")) {
        /* The desktop owner may now start another supervisor. */
        n = change(current, "home: on screen", false);
        cell_assert(n && !(current->direct[n] & 1));
        current->direct[n] |= 1;
    } else if (op("forge") || op("transplant")) {
        n = change(current, "home: on screen", true);
        boot_binding(current, current->binding);
        for (uint32_t i = 0; i < 2; i++) {
            uint8_t        key[APPROVAL_KEY] = { "ac"[i] };
            const uint8_t* value = NULL;
            memcpy(key + 1, before, 32);
            int64_t t = cache_read();
            cell_assert(t >= 0 && kv_get(cache, t, key, sizeof key, &value) == 32);
            memcpy(tag, value, 32);
            cell_assert(kv_end_read(cache, t) == 0);
            /* The best a digest beside the selection can do is this one. */
            if (op("forge"))
                approval_statement(current->binding, tag);
            approval_put("ac"[i], current->binding, tag);
        }
    } else if (op("promote")) {
        /* Call a prepared selection chosen, with the tag that says prepared. */
        uint8_t        key[APPROVAL_KEY] = { 'a' };
        const uint8_t* value = NULL;
        memcpy(current, slot_at(SYS_BOOT_SLOT_TRIAL), SYS_BLOCK_SIZE);
        memcpy(key + 1, current->binding, 32);
        int64_t t = cache_read();
        cell_assert(t >= 0 && kv_get(cache, t, key, sizeof key, &value) == 32);
        memcpy(tag, value, 32);
        cell_assert(kv_end_read(cache, t) == 0);
        approval_put('c', current->binding, tag);
    } else if (op("swap")) {
        /* A selection that was staged and never chosen. */
        memcpy(current, slot_at(SYS_BOOT_SLOT_TRIAL), SYS_BLOCK_SIZE);
    } else if (!op("show")) {
        fail("unknown edit");
    }
    if (boot_source(current))
        boot_binding(current, current->binding);
    if (!op("show"))
        cell_assert(slots_commit() >= 0);
    SAY("tamper: ");
    put_str(study);
    SAY(" ");
    put_u64(n);
    SAY("\n");
    for (uint32_t k = 0; k < SYS_BOOT_SLOTS; k++) {
        SAY("slot ");
        put_u64(k);
        SAY(" ");
        put_hash(slot_at(k)->root);
        SAY(" ");
        put_hash(slot_at(k)->binding);
        SAY(" attempts ");
        put_u64(slot_at(k)->attempts);
        uint8_t        key[APPROVAL_KEY] = { 'a' };
        const uint8_t* value;
        memcpy(key + 1, slot_at(k)->binding, 32);
        int64_t t = cache_read();
        cell_assert(t >= 0);
        put_str(kv_get(cache, t, key, sizeof key, &value) == 32 ? " sealed\n" : " unsealed\n");
        cell_assert(kv_end_read(cache, t) == 0);
    }
    /* How much each kind of evidence holds. */
    if (op("show")) {
        SAY("rows ");
        put_u64(count_keys('i', COMPILED_KEY));
        SAY(" bytes ");
        put_u64(row_bytes);
        SAY(" approvals ");
        uint32_t prepared = count_keys('a', APPROVAL_KEY);
        uint64_t bytes = row_bytes;
        put_u64(prepared + count_keys('c', APPROVAL_KEY));
        SAY(" bytes ");
        put_u64(bytes + row_bytes);
        SAY("\n");
    }
}
