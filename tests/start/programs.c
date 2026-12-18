/* As in tests/start/init.c, supply the receiver's own approved bytes. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

enum {
    PLAYER,
    EXPORTER,
    GAIN,
    TONE,
    ALTERNATE,
    RECIPIENT,
    TYPED,
    EDITOR,
    QUIET,
    DATA,
    MODEL,
    COUNT
};
static struct sys_program_key keys[COUNT];
static struct sys_image_id    ids[COUNT];
static int64_t                backing[COUNT], images[COUNT];

static struct sys_inspect_cap inspect(int64_t h) {
    uint64_t slot = SYS_HANDLE_INDEX((uint64_t)h);
    int64_t  n = hcall(
        SYS_OP_INSTANCE_INSPECT,
        instance_,
        (uintptr_t)inspect_caps,
        sizeof inspect_caps,
        SYS_INSPECT_CAPS,
        self_index,
        slot);
    cell_assert(n > 0 && inspect_caps[0].slot == slot);
    return inspect_caps[0];
}

static int64_t probe(uint32_t i) {
    return hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&ids[i], 0, 0, 0, 0);
}

static int64_t seal(uint32_t i, int64_t assets) {
    return hcall(
        SYS_OP_PROGRAM_IMAGE,
        instance_,
        (uintptr_t)&ids[i],
        backing[i],
        binaries[i].size,
        assets,
        0);
}

static void prepare(uint32_t i) {
    const struct binary* b = &binaries[i];
    int64_t              writer = cell_mem_create(
        (b->size + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1));
    cell_assert(writer > 0);
    const uint8_t* bytes = cell_mem_map(b->mem, NULL);
    cell_assert(bytes && b->size >= sizeof(struct sys_program));
    struct sys_program t;
    memcpy(&t, bytes + b->size - sizeof t, sizeof t);
    keys[i] = t.key;
    memcpy(ids[i].code, t.key.code, 32);
    sha256(bytes, b->size, ids[i].binary);
    cell_assert(!probe(i));
    uint8_t* copy = cell_mem_map(writer, NULL);
    cell_assert(copy != NULL);
    memcpy(copy, bytes, b->size);
    backing[i] = cell_cap_clone(writer, SYS_RIGHT_READ);
    cell_assert(backing[i] > 0);
    cell_assert(seal(i, 0) == SYS_E_RIGHTS);
    drop(writer);
    ids[i].binary[0] ^= 1;
    cell_assert(seal(i, 0) == SYS_E_INVALID);
    ids[i].binary[0] ^= 1;
    int64_t assets = 0;
    if (i == PLAYER) {
        /* Give the Image a private binding, shared by all the roots below. */
        struct cell_asset_manifest manifest;
        struct boot_blobs          blobs = { 0 };
        uint64_t                   size;
        cell_assert(cell_assets(bytes, b->size, &manifest) && manifest.count == 1);
        cell_assert(!require_blobs(&blobs, &manifest));
        assets = pack_blobs(&blobs, &size);
        cell_assert(assets > 0);
    }
    images[i] = seal(i, assets);
    drop(assets);
    cell_assert(images[i] > 0);
    int64_t h = probe(i);
    cell_assert(h > 0 && inspect(h).object == inspect(images[i]).object);
    drop(h);
}

/* The player reaches the worker and tone. Both workers reach gain and tone. */
static int64_t select_player(uint32_t worker, uint64_t direct) {
    struct sys_program_row rows[] = {
        { images[PLAYER], direct }, { images[worker], 12 }, { images[GAIN], 0 }, { images[TONE], 0 }
    };
    return hcall(
        SYS_OP_PROGRAM_SELECT, instance_, (uintptr_t)rows, 4, (uintptr_t)&keys[PLAYER], 0, 0);
}

struct play {
    int64_t cell, gate;
};

static void wait_for(int64_t handle, uint32_t kind) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        bool                    match = e->kind == kind && e->endpoint == (uint64_t)handle;
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap)
            cell_msg_recv(boot_cap, 1);
        if (match && kind == SYS_EVENT_MESSAGE) {
            int64_t sample;
            cell_assert(e->size == sizeof sample);
            memcpy(&sample, e->payload, sizeof sample);
            cell_assert(sample == 1320);
        }
        if (match && kind == SYS_EVENT_ENDED) {
            struct sys_ended ended;
            memcpy(&ended, e->payload, sizeof ended);
            cell_assert(!ended.code && ended.flags == SYS_ENDED_READY);
        }
        cell_event_done();
        if (match)
            return;
    }
}

static void check_worker(const struct sys_cell_spawn* root, const char* name) {
    struct sys_inspect_cell cells[16];
    int64_t                 n = hcall(
        SYS_OP_INSTANCE_INSPECT,
        instance_,
        (uintptr_t)cells,
        sizeof cells,
        SYS_INSPECT_CELLS,
        0,
        0);
    uint32_t found = 0;
    for (int64_t i = 0; i < n; i++) {
        if (!memcmp(cells[i].name, name, length(name, sizeof cells[i].name - 1) + 1)) {
            cell_assert(
                cells[i].share == root->index && cells[i].share != self_index
                && (!root->ram_share || cells[i].limit == root->ram_share)
                && !(cells[i].flags & SYS_INSPECT_HOLDS_INSTANCE));
            found++;
        }
    }
    cell_assert(found == 1);
}

static int64_t spawn(struct sys_cell_spawn* a) {
    int64_t r = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)a, sizeof *a, 0, 0, 0, 0);
    if (r <= 0)
        cell_assert(!a->index && !a->incarnation);
    return r;
}

static void check_root(struct sys_cell_spawn a) {
    a.flags = SYS_CELL_CHECK;
    cell_assert(spawn(&a) == SYS_E_INVALID); /* redundant P */
    memset(a.key.code, 0, sizeof a.key.code);
    int64_t reader = cell_cap_clone(instance_, SYS_RIGHT_READ);
    cell_assert(reader > 0);
    a.instance = reader;
    cell_assert(spawn(&a) == SYS_E_RIGHTS);
    drop(reader);
    a.instance = instance_;
    a.key.boot[0] ^= 1;
    cell_assert(spawn(&a) == SYS_E_INVALID);
    a.key.boot[0] ^= 1;
    a.size = binaries[PLAYER].size;
    cell_assert(spawn(&a) == SYS_E_INVALID);
    a.size = 0;
    a.assets = system_catalog;
    cell_assert(spawn(&a) == SYS_E_INVALID);
    a.assets = 0;
    /* A Memory start checks the runtime writer. A Program must refuse
     * the override itself, before reading any artifact. */
    int64_t writer = cell_mem_create(SYS_PAGE_SIZE);
    cell_assert(writer > 0);
    struct sys_cell_spawn raw = a;
    raw.binary = binaries[PLAYER].mem;
    raw.size = binaries[PLAYER].size;
    memset(&raw.key, 0, sizeof raw.key);
    uint64_t size = SYS_RUNTIME_HEADER + 4;
    cell_assert(
        hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&raw, sizeof raw, writer, size, 0, 0) == SYS_E_RIGHTS);
    cell_assert(
        hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, writer, size, 0, 0) == SYS_E_INVALID);
    drop(writer);
    struct sys_cell_spawn empty = a;
    empty.payload = empty.bytes = empty.caps = empty.ncaps = 0;
    cell_assert(spawn(&empty) == SYS_E_INVALID);
    a.ncaps = 3; /* the borrowed Program cannot move */
    cell_assert(spawn(&a) == SYS_E_INVALID);
    a.ncaps = 2;
    cell_assert(!spawn(&a) && !a.size);
    a.flags = 0;
    a.ram_share = SYS_BLOCK_SIZE;
    cell_assert(spawn(&a) == SYS_E_FULL);
}

static struct play start_player(int64_t program, char name) {
    struct play p;
    int64_t     output, report, gate;
    cell_assert(!pair_of(1, &output, &report));
    cell_assert(!pair_of(1, &p.gate, &gate));
    int64_t               payload[2] = { 0 };
    struct sys_attachment caps[] = {
        { report, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE },
        { gate, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE },
        { program, SYS_RIGHT_SAME, SYS_CAP_MOVE }
    };
    int64_t heap, store;
    cell_assert(
        !cell_start_spaces(instance_, &name, 1, SYS_SPACE_OPEN_DEFAULT_STORE, &heap, &store));
    struct sys_cell_spawn a = {
        .instance = instance_,
        .ram_share = 128 * SYS_BLOCK_SIZE,
        .heap = heap,
        .store = store,
        .key = keys[PLAYER],
        .slot = SYS_CELL_ANY,
        .binary = program,
        .payload = (uintptr_t)payload,
        .bytes = sizeof payload,
        .caps = (uintptr_t)caps,
        .ncaps = 2
    };
    cell_assert(!cell_start_label(&a, &name, 1));
    uint32_t holds = inspect(program).holds;
    check_root(a);
    cell_assert(inspect(program).holds == holds);
    memset(a.key.code, 0, sizeof a.key.code);
    p.cell = spawn(&a);
    cell_assert(p.cell > 0 && !a.size && a.incarnation && inspect(program).holds == holds + 1);
    cell_assert(cell_cap_drop(heap) == SYS_E_INVALID && cell_cap_drop(store) == SYS_E_INVALID);
    wait_for(p.cell, SYS_EVENT_READY);
    cell_msg_recv(output, 1);
    wait_for(output, SYS_EVENT_MESSAGE);
    char worker[] = "a.exporter";
    worker[0] = name;
    check_worker(&a, worker);
    drop(output);
    return p;
}

static void finish_player(struct play p) {
    int64_t go = 1;
    cell_assert(cell_msg_send(p.gate, &go, sizeof go, NULL, 0, 0) >= 0);
    drop(p.gate);
    wait_for(p.cell, SYS_EVENT_ENDED);
    drop(p.cell);
}

/* The caller's selection includes player -> exporter. The supplied
 * Program says player -> alternate. Both workers will send 1320. */
static void transfer_player(void) {
    struct sys_program_row rows[] = {
        { images[RECIPIENT], 2 },
        { images[PLAYER], 20 },
        { images[EXPORTER], 24 },
        { images[GAIN], 0 },
        { images[TONE], 0 }
    };
    int64_t caller = hcall(
        SYS_OP_PROGRAM_SELECT, instance_, (uintptr_t)rows, 5, (uintptr_t)&keys[RECIPIENT], 0, 0);
    int64_t player = select_player(ALTERNATE, 10);
    cell_assert(caller > 0 && player > 0);
    int64_t rx, tx, output, report, gate, release, heap, store;
    cell_assert(!pair_of(1, &rx, &tx));
    cell_assert(!pair_of(1, &output, &report));
    cell_assert(!pair_of(1, &release, &gate));
    struct sys_attachment move[] = {
        { caller, SYS_RIGHT_SAME, SYS_CAP_MOVE },
        { player, SYS_RIGHT_SAME, SYS_CAP_MOVE },
        { report, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE },
        { gate, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE }
    };
    cell_assert(!cell_msg_send_attached(
        tx, keys[PLAYER].boot, sizeof keys[PLAYER].boot, move, 4, SYS_MSG_NOW));
    drop(tx);
    cell_assert(cell_cap_drop(caller) == SYS_E_INVALID && cell_cap_drop(player) == SYS_E_INVALID);
    cell_assert(
        !cell_start_spaces(instance_, "owner", 5, SYS_SPACE_OPEN_DEFAULT_STORE, &heap, &store));
    struct sys_cell_spawn a = {
        .instance = instance_,
        .slot = SYS_CELL_ANY,
        .name = "owner",
        .heap = heap,
        .store = store,
        .spawn_root = { 3, 4 },
        .binary = binaries[RECIPIENT].mem,
        .size = binaries[RECIPIENT].size,
        .boot = { rx, SYS_RIGHT_RECV, SYS_CAP_MOVE }
    };
    int64_t root = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 0, 0, 0, 0);
    cell_assert(root > 0);
    cell_msg_recv(output, 1);
    wait_for(output, SYS_EVENT_MESSAGE);
    cell_assert(inspect(backing[EXPORTER]).holds == 2 && inspect(backing[ALTERNATE]).holds == 3);
    check_worker(&a, "owner.app.play.exporter");
    drop(output);
    finish_player((struct play){ root, release });
}

/* Supply leaf Programs as ordinary optional startup grants. No code
 * identities or compiler service are available to the G receiver. */
static int64_t leaf(uint32_t index) {
    struct sys_program_row row = { images[index], 0 };
    int64_t                program = hcall(
        SYS_OP_PROGRAM_SELECT, instance_, (uintptr_t)&row, 1, (uintptr_t)&keys[index], 0, 0);
    cell_assert(program > 0);
    return program;
}

static void typed_starts(void) {
    int64_t output, report, gate, release, heap, store;
    cell_assert(!pair_of(1, &output, &report));
    cell_assert(!pair_of(1, &release, &gate));
    cell_assert(
        !cell_start_spaces(instance_, "typed", 5, SYS_SPACE_OPEN_DEFAULT_STORE, &heap, &store));
    struct {
        struct sys_cap_slot unused, programs[6];
        uint64_t            reached, proceed;
    } input = { 0 };
    const uint32_t        entries[] = { EDITOR, QUIET, DATA, DATA, DATA, MODEL };
    struct sys_attachment caps[8];
    for (uint32_t i = 0; i < 6; i++) {
        input.programs[i].tag = 1;
        caps[i] = (struct sys_attachment){ leaf(entries[i]), SYS_RIGHT_SAME, SYS_CAP_MOVE };
    }
    caps[6] = (struct sys_attachment){ report, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE };
    caps[7] = (struct sys_attachment){ gate, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE };
    drop(images[DATA]);
    images[DATA] = 0;
    struct sys_cell_spawn a = {
        .instance = instance_,
        .slot = SYS_CELL_ANY,
        .heap = heap,
        .store = store,
        .binary = binaries[TYPED].mem,
        .size = binaries[TYPED].size,
        .payload = (uintptr_t)&input,
        .bytes = sizeof input,
        .caps = (uintptr_t)caps,
        .ncaps = 8
    };
    cell_assert(!cell_start_label(&a, "typed", 5));
    int64_t root = spawn(&a);
    cell_assert(root > 0);
    cell_msg_recv(output, 1);
    wait_for(output, SYS_EVENT_MESSAGE);
    /* The completed, cancelled and abandoned handles to DATA are all gone. */
    cell_assert(!probe(DATA) && inspect(backing[DATA]).holds == 1);
    drop(output);
    finish_player((struct play){ root, release });
}

/* Same shape as a surviving independent fork. Bedrock holds the image
 * but none of init's start records names it. Keep its collection root
 * when a managed launch borrows this exact frozen object. */
static void independent_hold(void) {
    const struct binary*       b = &binaries[GAIN];
    const uint8_t*             bytes = cell_mem_map(b->mem, NULL);
    const struct sys_image_id* id = &ids[GAIN];
    cell_assert(bytes && !store_artifact(bytes, b->size, id->binary));
    int64_t o = object_for(id->binary);
    cell_assert(o >= 0 && !object_users(o) && !root_object(o));
    int64_t mine, send, heap, store;
    cell_assert(!pair_of(0, &mine, &send));
    cell_assert(
        !cell_start_spaces(instance_, "preview", 7, SYS_SPACE_OPEN_DEFAULT_STORE, &heap, &store));
    struct sys_attachment cap = { send, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_CAP_MOVE };
    uint64_t              value = 0;
    struct sys_cell_spawn a = {
        .instance = instance_,
        .slot = SYS_CELL_ANY,
        .name = "preview",
        .heap = heap,
        .store = store,
        .spawn_root = { 1, 2 },
        .binary = objects[o].mem,
        .size = b->size,
        .payload = (uintptr_t)&value,
        .bytes = sizeof value,
        .caps = (uintptr_t)&cap,
        .ncaps = 1
    };
    int64_t cell = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 0, 0, 0, 0);
    cell_assert(cell > 0);
    wait_for(cell, SYS_EVENT_READY);
    struct build_metadata meta = { .size = b->size };
    memcpy(meta.binary, id->binary, 32);
    uint8_t key[COMPILED_KEY];
    compiled_key(key, id->code, active_toolchain);
    int64_t image = managed_image(id, key, &meta);
    cell_assert(image > 0);
    drop(image);
    cell_assert(!objects_held() && running_binary(id->binary));
    cell_msg_recv(mine, 1);
    wait_for(cell, SYS_EVENT_ENDED);
    drop(cell);
    drop(mine);
    cell_assert(!objects_held() && object_free(o));
    object_drop(o);
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_msg_recv(boot_cap, 1);
    read_boot();
    self_look();
    for (uint32_t i = 0; i < COUNT; i++)
        prepare(i);
    cell_assert(!memcmp(&keys[EXPORTER], &keys[ALTERNATE], sizeof keys[0]));
    cell_assert(memcmp(ids[EXPORTER].binary, ids[ALTERNATE].binary, 32));
    keys[PLAYER].boot[0] ^= 1;
    cell_assert(select_player(EXPORTER, 10) == SYS_E_INVALID);
    keys[PLAYER].boot[0] ^= 1;
    cell_assert(select_player(EXPORTER, 16) == SYS_E_INVALID);
    cell_assert(select_player(EXPORTER, 0) == SYS_E_INVALID);
    cell_assert(select_player(PLAYER, 10) == SYS_E_INVALID);
    transfer_player();
    typed_starts();
    int64_t a = select_player(EXPORTER, 10), b = select_player(ALTERNATE, 10);
    cell_assert(a > 0 && b > 0 && inspect(a).object != inspect(b).object);
    int64_t again = select_player(EXPORTER, 10);
    cell_assert(again > 0 && inspect(again).object == inspect(a).object);
    drop(again);
    for (uint32_t i = 0; i < COUNT; i++)
        drop(images[i]);

    /* A Memory hold for our probe, one for its Image, and one for each
     * cell actually executing this B. Both workers report the same 1320. */
    struct play first = start_player(a, 'a');
    cell_assert(inspect(backing[EXPORTER]).holds == 3 && inspect(backing[ALTERNATE]).holds == 2);
    struct play second = start_player(b, 'b');
    cell_assert(inspect(backing[EXPORTER]).holds == 3 && inspect(backing[ALTERNATE]).holds == 3);
    cell_assert(inspect(backing[PLAYER]).holds == 4);
    drop(a);
    finish_player(first);
    cell_assert(!probe(EXPORTER) && inspect(backing[EXPORTER]).holds == 1);
    cell_assert(inspect(backing[ALTERNATE]).holds == 3);
    struct play last = start_player(b, 'c');
    drop(b);
    cell_assert(inspect(backing[ALTERNATE]).holds == 4);
    finish_player(second);
    finish_player(last);
    for (uint32_t i = 0; i < COUNT; i++) {
        cell_assert(!probe(i) && inspect(backing[i]).holds == 1);
        drop(backing[i]);
    }
    independent_hold();
    SAY("programs: both workers and survivor verified\n");
}
