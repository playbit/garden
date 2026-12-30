/* A disposable first cell. Supply explicit fixture requirements at preparation,
 * never on reopen. A and B differ only in the last worker's executable bytes. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main
#include "cell/boot_selection.h"

enum { ROOT, FIRST, SECOND, WORKER, ROWS, OTHER = ROWS, ROCK, INIT, INPUTS };
static int64_t                watch, watch_size;
static uint64_t               read_bytes;
static struct sys_program_key start_key;

static void digest(const uint8_t hash[32]) {
    char out[64];
    for (uint32_t i = 0; i < sizeof out; i++)
        out[i] = "0123456789abcdef"[(hash[i / 2] >> (i % 2 ? 0 : 4)) & 15];
    cell_write(out, sizeof out);
    SAY("\n");
}

static void malformed(struct sys_boot_slot h) {
    struct prepared_selection s;
    /* Both siblings still reachable. Both graphs are valid, but only one is approved. */
    cell_assert(!boot_selection(&h, &s));
    cell_assert(s.count == ROWS && s.entries[ROOT].direct == ((1 << FIRST) | (1 << SECOND)));
    cell_assert(s.entries[FIRST].direct == ((1 << SECOND) | (1 << WORKER)));
    cell_assert(s.entries[SECOND].direct == ((1 << FIRST) | (1 << WORKER)));
    cell_assert(s.entries[WORKER].direct == (1 << WORKER));
    h.direct[FIRST] ^= 1 << SECOND;
    cell_assert(boot_graph(&h) && boot_selection(&h, &s) < 0);
    boot_binding(&h, h.binding);
    cell_assert(!boot_selection(&h, &s));
    cell_assert(s.entries[FIRST].direct == (1 << WORKER));
    h.direct[SECOND] |= 1 << ROWS;
    cell_assert(!boot_graph(&h));
    h.direct[SECOND] = 1 << FIRST;
    h.direct[FIRST] = 0;
    cell_assert(!boot_graph(&h));
    h.direct[FIRST] = 1 << WORKER;
    h.programs[WORKER] = h.programs[FIRST];
    cell_assert(!boot_graph(&h));
    h.programs[WORKER].binary[0] ^= 1;
    cell_assert(!boot_graph(&h));
    memcpy(h.programs[WORKER].code, h.programs[WORKER].binary, 32);
    cell_assert(!boot_graph(&h)); /* a content leaf with a self edge */
    h.direct[WORKER] = 0;
    cell_assert(boot_graph(&h));
    h.has_catalog = 1;
    cell_assert(!boot_graph(&h)); /* edge into the catalog */
    h.has_catalog = 0;
    h.approval[31] = 1;
    boot_binding(&h, h.binding);
    cell_assert(boot_bound(&h));
    h.version = SYS_BOOT_SLOT_SELECTION; /* v4 keeps those bytes zero */
    cell_assert(!boot_bound(&h));
    h.approval[31] = 0;
    cell_assert(boot_bound(&h));
    h.version = SYS_BOOT_SLOT_SOURCE;
    boot_binding(&h, h.binding);
    cell_assert(boot_selection(&h, &s) < 0);
}

/* Write-only size control, never boot this synthetic v3 owner. */
static void seal_fixture(struct sys_boot_slot* h, const struct prepared_selection* s) {
    cell_assert(!boot_retain(h, s));
    if (binary_count > INPUTS) {
        h->version = SYS_BOOT_SLOT_SOURCE;
        memset(h->direct, 0, sizeof h->direct);
    }
    boot_binding(h, h->binding);
}

static void seed(void) {
    struct sys_boot_slot   h = { .magic = SYS_BOOT_SLOT_MAGIC, .state = SYS_BOOT_SLOT_ROOT };
    struct sys_program_key keys[OTHER + 1];
    uint8_t                hashes[INPUTS][32];
    for (uint32_t i = 0; i < INPUTS; i++) {
        const struct binary* b = &binaries[i];
        const uint8_t*       image = cell_mem_map(b->mem, NULL);
        cell_assert(image && b->size >= sizeof(struct sys_program));
        uint64_t prefix = i == ROCK ? binaries[ROOT].size : 0;
        cell_assert(prefix < b->size);
        sha256(image + prefix, b->size - prefix, hashes[i]);
        cell_assert(!store_artifact(image + prefix, b->size - prefix, hashes[i]));
        if (i <= OTHER) {
            struct sys_program t;
            memcpy(&t, image + b->size - sizeof t, sizeof t);
            keys[i] = t.key;
        }
    }
    cell_assert(!memcmp(&keys[WORKER], &keys[OTHER], sizeof keys[OTHER]));
    memcpy(h.bedrock_hash, hashes[ROCK], 32);
    memcpy(h.init_hash, hashes[INIT], 32);
    sha256("fixture", 7, h.root);
    struct prepared_selection s;
    selection_begin(&s, keys[0].code);
    static const uint8_t children[][2] = {
        { FIRST, SECOND }, { SECOND, WORKER }, { FIRST, WORKER }, { WORKER, WORKER }
    };
    for (uint32_t i = 0; i < ROWS; i++) {
        struct build_edge e[2];
        for (uint32_t j = 0; j < 2; j++) {
            e[j].kind = BUILD_CODE;
            memcpy(e[j].hash, keys[children[i][j]].code, 32);
        }
        cell_assert(!selection_bind(&s, i, hashes[i], e, i == WORKER ? 1 : 2));
    }
    seal_fixture(&h, &s);
    if (h.version == SYS_BOOT_SLOT_APPROVED)
        malformed(h);
    cell_assert(stage_write(&h) >= 0 && activate(h.binding) >= 0);
    memcpy(s.entries[WORKER].binary, hashes[OTHER], 32);
    seal_fixture(&h, &s);
    cell_assert(stage_write(&h) >= 0);
    cell_assert(memcmp(h.binding, slot_at(0)->binding, 32));
    /* Give the working cache the second choice under a fixture-local toolchain.
     * No VM in this test is a verified installation. */
    uint8_t key[COMPILED_KEY],
        row[BUILD_TAG_SIZE + sizeof(struct build_metadata) + sizeof(struct build_edge)];
    compiled_key(key, keys[WORKER].code, active_toolchain);
    struct build_metadata m = { .version = 2, .count = 1, .size = (uint32_t)binaries[OTHER].size };
    struct build_edge     edge = { .kind = BUILD_CODE };
    memcpy(m.binary, hashes[OTHER], 32);
    memcpy(edge.hash, keys[WORKER].code, 32);
    memcpy(row + BUILD_TAG_SIZE, &m, sizeof m);
    memcpy(row + BUILD_TAG_SIZE + sizeof m, &edge, sizeof edge);
    binding_tag(key, row + BUILD_TAG_SIZE, sizeof row - BUILD_TAG_SIZE, row);
    cell_assert(!cache_write(key, sizeof key, row, sizeof row) && cache_commit() >= 0);
    SAY("two choices staged\n");
}

static int64_t sample(void* ctx, const struct prepared_entry* p, int64_t mem, int64_t size) {
    const struct prepared_selection* s = ctx;
    read_bytes += size;
    if (p == s->entries) {
        struct sys_program t;
        const uint8_t*     image = cell_mem_frozen(mem, NULL);
        cell_assert(image && size >= (int64_t)sizeof t);
        memcpy(&t, image + size - sizeof t, sizeof t);
        start_key = t.key;
    }
    if (p == &s->entries[WORKER]) {
        watch = cell_cap_clone(mem, SYS_RIGHT_READ);
        watch_size = size;
        cell_assert(watch > 0);
    }
    return 0;
}

static void executing(const uint8_t expected[32]) {
    uint32_t slot = SYS_HANDLE_INDEX(watch);
    int64_t  n = hcall(
        SYS_OP_INSTANCE_INSPECT,
        instance_,
        (uintptr_t)inspect_caps,
        sizeof inspect_caps,
        SYS_INSPECT_CAPS,
        self_index,
        slot);
    /* Probe + Image + at least one executing cell. */
    cell_assert(n > 0 && inspect_caps[0].slot == slot && inspect_caps[0].holds >= 3);
    uint8_t        hash[32];
    const uint8_t* bytes = cell_mem_frozen(watch, NULL);
    cell_assert(bytes != NULL);
    sha256(bytes, watch_size, hash);
    cell_assert(!memcmp(hash, expected, 32));
    SAY("executing worker ");
    digest(hash);
}

static void run_root(const struct sys_boot_slot* h) {
    struct prepared_selection s;
    uint64_t                  begin = build_now();
    cell_assert(!boot_selection(h, &s) && s.count == ROWS);
    int64_t program = cell_selection_open(instance_, &s, &start_key, sample, &s);
    if (program == KV_E_NOTFOUND)
        fail("worker absent");
    cell_assert(program > 0);
    uint64_t elapsed = build_now() - begin;
    SAY("cold open ns ");
    put_u64(elapsed);
    SAY(" bytes ");
    put_u64(read_bytes);
    SAY("\n");
    int64_t send;
    cell_assert(!pair_of(1, &system_root.ready, &send));
    struct sys_attachment cap = { send, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE };
    uint64_t              payload = 0;
    struct sys_cell_spawn a = {
        .instance = instance_,
        .ram_share = 128 * SYS_BLOCK_SIZE,
        .slot = SYS_CELL_ANY,
        .binary = program,
        .payload = (uintptr_t)&payload,
        .bytes = sizeof payload,
        .caps = (uintptr_t)&cap,
        .ncaps = 1
    };
    memcpy(a.key.boot, start_key.boot, 32);
    int64_t heap, store;
    cell_assert(
        !cell_start_spaces(instance_, "#system", 7, SYS_SPACE_OPEN_DEFAULT_STORE, &heap, &store));
    a.heap = heap;
    a.store = store;
    cell_assert(!cell_start_label(&a, "#system", 7));
    int64_t owner = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 0, 0, 0, 0);
    cell_assert(owner > 0);
    drop(program);
    cell_msg_recv(system_root.ready, 1);
    uint32_t seen = 0;
    bool     done = false;
    while (!done || seen < 16) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)system_root.ready) {
            if (seen % 8 == 0)
                executing(s.entries[WORKER].binary);
            seen++;
            cell_msg_recv(system_root.ready, 1);
        } else if (e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)owner) {
            struct sys_ended ended;
            memcpy(&ended, e->payload, sizeof ended);
            cell_assert(!ended.code);
            done = true;
        }
        cell_event_done();
    }
    drop(owner);
    drop(watch);
    memcpy(launch_build, h->binding, 32);
    if (promote_source)
        cell_assert(!good());
    SAY("retained ready\n");
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    self_look();
    cell_assert(!installation_granted && slots_map());
    if (return_previous)
        restore_previous();
    if (root_boot) {
        run_root(slot_at(root_slot));
    } else if (binary_count >= INPUTS) {
        seed();
    } else if (binary_count == 1) {
        cell_assert(!activate(slot_at(SYS_BOOT_SLOT_TRIAL)->binding));
        SAY("switched\n");
    } else if (binary_count == 2) {
        slot_at(0)->direct[FIRST] ^= 1 << SECOND;
        cell_assert(slots_commit() >= 0);
        SAY("altered\n");
    } else if (binary_count == 3) {
        struct sys_boot_slot* current = slot_at(0);
        current->programs[WORKER].binary[0] ^= 1;
        boot_binding(current, current->binding);
        cell_assert(slots_commit() >= 0);
        SAY("missing worker trial\n");
    } else {
        uint8_t key[COMPILED_KEY];
        compiled_key(key, slot_at(0)->programs[WORKER].code, active_toolchain);
        int64_t removed = cache_write(key, sizeof key, NULL, 0);
        cell_assert(!removed || removed == KV_E_NOTFOUND);
        if (!removed)
            SAY("evicted build row\n");
        cell_assert(collect() >= 0);
        SAY("collected\n");
    }
}
