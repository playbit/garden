/* first= test starter. Use init's ordinary boot-message reader and the
 * binaries that Bedrock gave it. See tests/start/check.py. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

static int64_t root(const char* label, uint32_t kind) {
    return hcall(
        SYS_OP_SPACE_OPEN,
        instance_,
        (uintptr_t)label,
        length(label, SYS_BOOT_PATH_MAX),
        kind,
        0,
        0);
}

/* The Cell handle of the root this starter made in each slot, kept until
 * its EXITED is read: its drop ends the cell. */
static int64_t made[SYS_BOOT_BINARIES_MAX];

static int64_t spawn(struct sys_cell_spawn* a) {
    return hcall(SYS_OP_CELL_SPAWN, (uintptr_t)a, sizeof *a, 0, 0, 0, 0);
}

/* A root from a: its index, with its handle kept, or Bedrock's error with both
 * out fields as they were. */
static int64_t start(struct sys_cell_spawn* a) {
    int64_t r = spawn(a);
    if (r < 0) {
        cell_assert(!a->index && !a->incarnation);
        return r;
    }
    cell_assert(r > 0 && a->index < SYS_BOOT_BINARIES_MAX && !made[a->index] && a->incarnation);
    made[a->index] = r;
    return (int64_t)a->index;
}

static struct sys_attachment moved(int64_t handle) {
    return (struct sys_attachment){ .handle = (uint64_t)handle, .rights = SYS_RIGHT_SAME };
}

static struct sys_cell_spawn args(uint32_t bin, int64_t heap, int64_t store) {
    return (struct sys_cell_spawn){
        .instance = (uint64_t)instance_,
        .binary = (uint64_t)binaries[bin].mem,
        .size = binaries[bin].size,
        .heap = (uint64_t)heap,
        .store = (uint64_t)store,
        .slot = 0,
        .spawn_root = { 11, 22 },
        .name = "printed name"
    };
}

static int64_t exit_code(uint32_t slot, uint32_t incarnation) {
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->endpoint == (uint64_t)boot_cap && e->kind == SYS_EVENT_MESSAGE) {
            struct sys_boot_message m;
            cell_msg_recv(boot_cap, 1);
            boot_message(e, &m);
            cell_event_done();
            if (m.kind == SYS_BOOT_EXITED && m.cell == slot && m.incarnation == incarnation) {
                cell_assert(m.exited.incarnation && (uint32_t)m.exited.incarnation == incarnation);
                drop(made[slot]); /* inert by now, or dropped already: 0 */
                made[slot] = 0;
                return m.code;
            }
        } else {
            cell_event_done();
        }
    }
}

static void wait_exit(uint32_t slot, uint32_t incarnation) {
    cell_assert(exit_code(slot, incarnation) == 0);
}

static void open_arguments(void) {
    static const char label[] = "a\0b";
    uint64_t          at = (uintptr_t)label;
    cell_assert(hcall(SYS_OP_SPACE_OPEN, instance_, at, 1, 3, 0, 0) == SYS_E_INVALID);
    cell_assert(hcall(SYS_OP_SPACE_OPEN, instance_, at, 0, 1, 0, 0) == SYS_E_INVALID);
    cell_assert(
        hcall(SYS_OP_SPACE_OPEN, instance_, at, SYS_BOOT_PATH_MAX, 1, 0, 0) == SYS_E_INVALID);
    cell_assert(hcall(SYS_OP_SPACE_OPEN, instance_, at, 3, 1, 0, 0) == SYS_E_INVALID);
    cell_assert(hcall(SYS_OP_SPACE_OPEN, instance_, UINT64_MAX, 1, 1, 0, 0) == SYS_E_BOUNDS);
    cell_assert(hcall_flags(SYS_OP_SPACE_OPEN, 1, instance_, at, 1, 1, 0, 0) == SYS_E_INVALID);
}

/* What the struct's kind refuses, on a root's arguments that would start:
 * a child with a root's field, a root with a child's, an out field set, a
 * lent or absent endpoint with rights, and an Instance without WRITE. Each
 * leaves a as it was. */
static void kinds(struct sys_cell_spawn* a) {
    struct sys_cell_spawn b = *a;
    b.instance = 0;
    cell_assert(start(&b) == SYS_E_RIGHTS);
    b = *a;
    b.names_count = 1;
    cell_assert(start(&b) == SYS_E_INVALID);
    b = *a;
    b.key.code[31] = 1;
    cell_assert(start(&b) == SYS_E_INVALID);
    b = *a;
    b.index = 1;
    cell_assert(spawn(&b) == SYS_E_INVALID && b.index == 1 && !b.incarnation);
    b = *a;
    b.incarnation = 1;
    cell_assert(spawn(&b) == SYS_E_INVALID && !b.index && b.incarnation == 1);
    b = *a;
    b.boot.disposition = SYS_CAP_LEND;
    cell_assert(start(&b) == SYS_E_INVALID);
    b = *a;
    b.sync = (struct sys_attachment){ .rights = SYS_RIGHT_SAME };
    cell_assert(start(&b) == SYS_E_INVALID);
    b = *a;
    b.sync = b.boot; /* one endpoint twice */
    cell_assert(start(&b) == SYS_E_INVALID);
    b = *a;
    b.payload = (uintptr_t)&b;
    cell_assert(start(&b) == SYS_E_INVALID); /* boot and payload */
    b.boot = (struct sys_attachment){ 0 };
    b.caps = (uintptr_t)&b.sync;
    b.ncaps = 1;
    cell_assert(start(&b) == SYS_E_INVALID); /* sync in the argument too */
    int64_t reader = cell_cap_clone(instance_, SYS_RIGHT_READ);
    cell_assert(reader > 0);
    b = *a;
    b.instance = (uint64_t)reader;
    cell_assert(start(&b) == SYS_E_RIGHTS);
    drop(reader);
}

/* The replication endpoint occupies no place in the argument. Check
 * the full width before moving and require all nine moves on success. */
static void argument_and_sync(void) {
    struct sys_cell_spawn a = args(
        0, root("heap C", SYS_SPACE_OPEN_HEAP), root("store C", SYS_SPACE_OPEN_DEFAULT_STORE));
    struct sys_attachment caps[SYS_MSG_CAPS];
    int64_t               peers[SYS_MSG_CAPS + 1], end;
    for (uint32_t i = 0; i < SYS_MSG_CAPS; i++) {
        pair_or_fail(&peers[i], &end);
        caps[i] = moved(end);
        caps[i].rights = SYS_RIGHT_SEND;
    }
    pair_or_fail(&peers[SYS_MSG_CAPS], &end);
    a.sync = moved(end);
    a.payload = (uintptr_t)&a;
    a.caps = (uintptr_t)caps;
    a.ncaps = SYS_MSG_CAPS;
    a.flags = SYS_CELL_CHECK;
    cell_assert(spawn(&a) == 0 && !a.index && !a.incarnation);
    a.flags = 0;
    cell_assert(start(&a) == 0);
    for (uint32_t i = 0; i < SYS_MSG_CAPS; i++)
        cell_assert(cell_cap_drop((int64_t)caps[i].handle) == SYS_E_INVALID);
    cell_assert(cell_cap_drop(end) == SYS_E_INVALID);
    wait_exit(0, (uint32_t)a.incarnation);
    for (uint32_t i = 0; i <= SYS_MSG_CAPS; i++)
        drop(peers[i]);
    SAY("start: full argument alongside sync\n");
}

/* A binary with blobs. CHECK needs a frozen table of sufficient size.
 * Its Memory cannot also move in the argument. Another Memory can. */
static void asset_argument(void) {
    struct sys_cell_spawn a = args(
        0, root("assets", SYS_SPACE_OPEN_HEAP), root("assets", SYS_SPACE_OPEN_DEFAULT_STORE));
    int64_t writable = cell_mem_create(SYS_PAGE_SIZE);
    int64_t other = cell_mem_create(SYS_PAGE_SIZE);
    int64_t table = cell_cap_clone(writable, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    cell_assert(writable > 0 && other > 0 && table > 0);
    drop(writable);
    struct sys_attachment gift = moved(table);
    a.assets = (uint64_t)table;
    a.payload = (uintptr_t)&a;
    a.caps = (uintptr_t)&gift;
    a.ncaps = 1;
    a.flags = SYS_CELL_CHECK;
    cell_assert(spawn(&a) == SYS_E_INVALID);
    gift = moved(other);
    cell_assert(spawn(&a) == 0 && !a.index && !a.incarnation);
    drop(other);
    drop(table);
    SAY("start: asset table excluded from argument\n");
}

/* A root ends at the drop of its Cell handle, as a child does. */
static void dropped(void) {
    int64_t boot, sending, sync, other;
    pair_or_fail(&sending, &boot);
    pair_or_fail(&other, &sync);
    struct sys_cell_spawn a = args(
        0, root("heap B", SYS_SPACE_OPEN_HEAP), root("store B", SYS_SPACE_OPEN_DEFAULT_STORE));
    a.boot = moved(boot);
    a.sync = moved(sync);
    cell_assert(start(&a) == 0);
    drop(made[0]);
    made[0] = 0;
    cell_assert(exit_code(0, (uint32_t)a.incarnation) == SYS_EXIT_STOPPED);
    drop(sending);
    drop(other);
    SAY("start: a root ended at the drop of its Cell handle\n");
}

static void move_and_retry(void) {
    int64_t heap = root("heap A", SYS_SPACE_OPEN_HEAP);
    int64_t store = root("store A", SYS_SPACE_OPEN_DEFAULT_STORE);
    cell_assert(heap > 0 && store > 0 && root("heap A", SYS_SPACE_OPEN_HEAP) == SYS_E_BUSY);
    uint8_t* p = cell_space_map(store, 0, 1);
    cell_assert(p != NULL);
    *p = 41;
    int64_t boot, sending, sync, other;
    pair_or_fail(&sending, &boot);
    pair_or_fail(&other, &sync);
    struct sys_cell_spawn a = args(0, heap, store);
    a.boot = moved(boot);
    a.sync = moved(sync);
    cell_assert(hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, 0, 0, 0, 0, 0) == SYS_E_INVALID);
    cell_assert(hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 1, 0, 0, 0) == SYS_E_INVALID);
    kinds(&a);
    a.assets = a.boot.handle; /* a Channel is no blob table */
    cell_assert(start(&a) == SYS_E_INVALID);
    int64_t writable = cell_mem_create(SYS_PAGE_SIZE);
    int64_t frozen = cell_cap_clone(writable, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    cell_assert(writable > 0 && frozen > 0);
    a.assets = (uint64_t)frozen;
    cell_assert(start(&a) == SYS_E_RIGHTS);
    drop(writable);
    /* A handle in word b is never the struct's size. */
    cell_assert(
        hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, (uint64_t)frozen, 0, 0, 0, 0) == SYS_E_INVALID
        && !a.incarnation);
    int64_t reader = cell_cap_clone(frozen, SYS_RIGHT_READ);
    cell_assert(reader > 0);
    cell_assert(start(&a) == SYS_E_RIGHTS);
    drop(reader);
    /* The private copy declares no resources, so even a frozen payload is refused. */
    cell_assert(start(&a) == SYS_E_INVALID);
    drop(frozen);
    a.assets = 0;
    a.store = a.heap;
    cell_assert(start(&a) == SYS_E_INVALID && !a.incarnation);
    int64_t clone = cell_cap_clone(store, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    cell_assert(clone > 0);
    a.store = (uint64_t)clone;
    cell_assert(start(&a) == SYS_E_RIGHTS && !a.incarnation);
    a.store = a.boot.handle;
    cell_assert(start(&a) == SYS_E_INVALID && !a.incarnation);
    drop(clone);
    a.store = (uint64_t)clone;
    cell_assert(start(&a) == SYS_E_INVALID && !a.incarnation);
    a.store = (uint64_t)store;
    a.flags = SYS_CELL_CHECK;
    cell_assert(spawn(&a) == 0 && !a.index && !a.incarnation);
    a.flags = 0;
    cell_msg_recv(sending, 1);
    cell_assert(start(&a) == 0 && a.incarnation);
    cell_assert(cell_cap_drop(heap) == SYS_E_INVALID && cell_cap_drop(store) == SYS_E_INVALID);
    cell_assert(cell_cap_drop(boot) == SYS_E_INVALID && cell_cap_drop(sync) == SYS_E_INVALID);
    cell_assert(cell_msg_send(sending, NULL, 0, &instance_, 1, 0) == 0);
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_READY) { /* the worker's, on its Cell handle */
        cell_assert(e->endpoint == (uint64_t)made[0]);
        cell_event_done();
        e = cell_event_wait();
    }
    cell_assert(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)sending && e->ncaps == 1);
    instance_ = (int64_t)e->caps[0];
    cell_event_done();
    wait_exit(0, (uint32_t)a.incarnation);
    store = root("store A", SYS_SPACE_OPEN_DEFAULT_STORE);
    p = cell_space_map(store, 0, 1);
    cell_assert(p && *p == 42);
    cell_assert(cell_space_close(store) == 0);
    SAY("start: four grants moved on retry, delegate refused label lookup, independent store kept "
        "42\n");
}

static void run(struct sys_cell_spawn* a) {
    cell_assert(start(a) == (int64_t)a->slot && a->incarnation);
    wait_exit((uint32_t)a->slot, (uint32_t)a->incarnation);
    a->index = a->incarnation = 0; /* its out fields, for the next spawn from a */
}

static void writers(void) {
    static const char     label[] = "writer store";
    struct sys_cell_spawn a = args(
        0, root("G heap", SYS_SPACE_OPEN_HEAP), root(label, SYS_SPACE_OPEN_DEFAULT_STORE));
    run(&a);
    int64_t store = root(label, SYS_SPACE_OPEN_DEFAULT_STORE);
    int64_t other = root(label, SYS_SPACE_OPEN_DEFAULT_STORE);
    int64_t reader = cell_cap_clone(other, SYS_RIGHT_READ);
    cell_assert(store > 0 && other > 0 && reader > 0);
    a = args(0, root("G heap", SYS_SPACE_OPEN_HEAP), store);
    memcpy(a.name, "other label", sizeof "other label");
    cell_assert(start(&a) == SYS_E_BUSY);
    int64_t sender, receiver;
    pair_or_fail(&sender, &receiver);
    cell_assert(cell_msg_send(sender, NULL, 0, &other, 1, 0) == 0);
    cell_assert(start(&a) == SYS_E_BUSY && !a.incarnation);
    struct sys_cell_spawn unflagged = args(1, root("C heap", SYS_SPACE_OPEN_HEAP), store);
    run(&unflagged);
    a.store = (uint64_t)root(label, SYS_SPACE_OPEN_DEFAULT_STORE);
    drop(receiver);
    drop(sender);
    run(&a);
    drop(reader);
    SAY("start: queued WRITE, unflagged start, READ clone and renamed retry passed\n");
}

static void check_new(int64_t h) {
    uint64_t              va = cell_space_reserve(h, 1);
    struct sys_space_info info;
    cell_assert(h > 0 && va && !cell_space_map_at(h, 0, 1, va, &info));
    cell_assert(info.flags & SYS_SPACE_NEW);
    cell_assert(!cell_space_close(h));
}

static void interrupt_open(const struct sys_boot_info* boot) {
    cell_assert(root("interrupted", SYS_SPACE_OPEN_HEAP) > 0);
    int64_t heap = (int64_t)boot->heap;
    cell_assert(cell_commit(&heap, 1, SYS_COMMIT_SYNC) > 0);
    SAY("start: pending first open flushed\n");
    for (;;)
        cell_event_wait();
}

static void no_room(void) {
    /* With cells= one more than init's slot, init has already made the last slot. */
    char label[] = "no room A";
    for (char i = 'A'; i <= 'Z'; i++) {
        label[sizeof label - 2] = i;
        struct started none;
        cell_assert(
            cell_start(
                SYS_BOOT_BINARIES_MAX + 1,
                ROLE_PLAIN,
                0,
                binaries[0].mem,
                binaries[0].size,
                NULL,
                label,
                0,
                0,
                0,
                0,
                &none,
                NULL,
                NULL,
                NULL,
                SYS_SPACE_OPEN_DEFAULT_STORE)
                == SYS_E_FULL
            && !none.incarnation && !none.handle);
        check_new(root(label, SYS_SPACE_OPEN_HEAP));
        check_new(root(label, SYS_SPACE_OPEN_DEFAULT_STORE));
    }
    check_new(root("interrupted", SYS_SPACE_OPEN_HEAP));
    SAY("start: reopened 53 unused grants as NEW\n");
}

static void owned_store(const struct sys_boot_info* boot) {
    uint64_t* saved = cell_root();
    int64_t   store;
    if (!saved) {
        saved = cell_palloc(16);
        cell_set_root(saved);
        uint64_t id[2];
        store = cell_space_create((int64_t)boot->store, 1, 0, id);
        cell_assert(store > 0);
        memcpy(saved, id, sizeof id);
        int64_t heap = (int64_t)boot->heap;
        cell_assert(cell_commit(&heap, 1, SYS_COMMIT_SYNC) > 0);
    } else {
        uint64_t id[2];
        memcpy(id, saved, sizeof id);
        store = cell_space_open((int64_t)boot->store, id);
    }
    struct sys_cell_spawn a = args(0, root("worker", SYS_SPACE_OPEN_HEAP), store);
    run(&a);
    store = root("other", SYS_SPACE_OPEN_DEFAULT_STORE);
    uint8_t* mark = cell_space_map(store, 0, 1);
    cell_assert(mark != NULL);
    *mark = 1;
    a = args(0, root("worker", SYS_SPACE_OPEN_HEAP), store);
    run(&a);
}

/* The named table for "fred" under the test starter's key {11, 22}. */
static const uint64_t fred_id[2] = { 0xc1f32793cffc0cb8ull, 0x53e7c1a29d4500e5ull };

static void spawn_expect(int64_t heap, int64_t store, int64_t expected) {
    int64_t peer, control;
    pair_or_fail(&peer, &control);
    struct sys_cell_spawn a = args(0, heap, store);
    a.boot = moved(control);
    cell_assert(start(&a) == 0);
    cell_assert(!cell_msg_send(peer, &expected, sizeof expected, NULL, 0, 0));
    wait_exit(0, (uint32_t)a.incarnation);
    drop(peer);
}

static void spawn_admission(const struct sys_boot_info* boot) {
    const char* label = "admission owner";
    spawn_expect(root("parent", SYS_SPACE_OPEN_HEAP), root(label, SYS_SPACE_OPEN_DEFAULT_STORE), 0);
    int64_t owner = root(label, SYS_SPACE_OPEN_DEFAULT_STORE);
    int64_t table = cell_space_open(owner, fred_id);
    cell_assert(table > 0);
    int64_t peer, control;
    pair_or_fail(&peer, &control);
    struct sys_cell_spawn holder = args(0, root("holder", SYS_SPACE_OPEN_HEAP), table);
    holder.slot = 4;
    holder.boot = moved(control);
    cell_assert(start(&holder) == 4);
    spawn_expect(root("parent", SYS_SPACE_OPEN_HEAP), owner, SYS_E_BUSY);
    cell_assert(!cell_msg_send(peer, NULL, 0, NULL, 0, 0));
    wait_exit(4, (uint32_t)holder.incarnation);
    drop(peer);
    spawn_expect(root("parent", SYS_SPACE_OPEN_HEAP), root(label, SYS_SPACE_OPEN_DEFAULT_STORE), 0);
    owner = root(label, SYS_SPACE_OPEN_DEFAULT_STORE);
    spawn_expect(cell_space_open(owner, fred_id), owner, SYS_E_INVALID);
    SAY("start: both named spawns retried after writer exit, inherited heap alias refused\n");

    uint64_t              id[2];
    int64_t               store = cell_space_create((int64_t)boot->store, 1, 0, id);
    struct sys_cell_spawn a = args(0, root("parent", SYS_SPACE_OPEN_HEAP), store);
    run(&a);
}

static void old_tables(void) {
    const char*       path = "/garden/app.bin"; /* original path on the historical disk */
    static const char key[] = "garden table root\0/garden/app.bin";
    uint8_t           digest[SHA256_SIZE];
    sha256(key, sizeof key - 1, digest);
    struct sys_cell_spawn a = args(
        0, root(path, SYS_SPACE_OPEN_HEAP), root(path, SYS_SPACE_OPEN_DEFAULT_STORE));
    memcpy(a.spawn_root, digest, sizeof a.spawn_root);
    run(&a);
    int64_t signal, control;
    pair_or_fail(&signal, &control);
    struct sys_cell_spawn holder = args(
        0, root(path, SYS_SPACE_OPEN_HEAP), root(path, SYS_SPACE_OPEN_DEFAULT_STORE));
    memcpy(holder.spawn_root, digest, sizeof holder.spawn_root);
    holder.boot = moved(control);
    cell_msg_recv(signal, 1);
    cell_assert(start(&holder) == 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        int ready = e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)signal;
        cell_event_done();
        if (ready)
            break;
    }
    a = args(
        0,
        root("another heap", SYS_SPACE_OPEN_HEAP),
        root("another store", SYS_SPACE_OPEN_DEFAULT_STORE));
    memcpy(a.spawn_root, digest, sizeof a.spawn_root);
    int64_t peer, end;
    pair_or_fail(&peer, &end);
    int64_t send = cell_cap_clone(end, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER);
    cell_assert(send > 0);
    drop(end);
    a.boot = moved(send);
    a.slot = 4; /* the holder and its named child occupy 0 and 1 */
    run(&a);
    cell_assert(cell_msg_send(signal, NULL, 0, NULL, 0, 0) == 0);
    wait_exit(0, (uint32_t)holder.incarnation);
    drop(peer);
    drop(signal);
}

static void old_owner(void) {
    static const char snapshot[] = "78cb015444b7a7ab85eb7003529d282c";
    static const char label[] = "/garden/_build/tests/owner.bin";
    /* The heap includes randomly generated child ids. Only the host that
     * made the disk knows its block hash. Print both for the driver. */
    for (uint32_t kind = 1; kind <= 2; kind++) {
        int64_t               h = root(label, kind);
        struct sys_space_info info;
        uint64_t              va = cell_space_reserve(h, 1);
        cell_assert(h > 0 && va && !cell_space_snapshot_at(h, 0, 1, va, &info));
        uint8_t digest[SHA256_SIZE];
        sha256((const void*)(uintptr_t)va, SYS_BLOCK_SIZE, digest);
        char     line[sizeof "old owner: " - 1 + (16 + SHA256_SIZE) * 2 + 1] = "old owner: ";
        uint32_t pos = sizeof "old owner: " - 1;
        for (uint32_t k = 0; k < 16 + SHA256_SIZE; k++) {
            uint8_t           v = k < 16 ? ((uint8_t*)info.id)[k] : digest[k - 16];
            static const char hex[] = "0123456789abcdef";
            line[pos++] = hex[v >> 4];
            line[pos++] = hex[v & 15];
        }
        line[pos] = '\n';
        cell_write(line, sizeof line);
        cell_space_close(h);
    }
    uint64_t id[2];
    for (uint32_t i = 0; i < 16; i++)
        ((uint8_t*)id)[i] =
            (uint8_t)(16 * hex_digit(snapshot[2 * i]) + hex_digit(snapshot[2 * i + 1]));
    cell_assert(
        cell_space_open(instance_, id) == SYS_E_INVALID && cell_space_open(0, id) == SYS_E_INVALID);
    int64_t               h = root(snapshot, SYS_SPACE_OPEN_HEAP);
    uint64_t              va = cell_space_reserve(h, 1);
    struct sys_space_info info;
    cell_assert(va && !cell_space_map_at(h, 0, 1, va, &info));
    static const char hex_label[] =
        "garden heap\0"
        "78cb015444b7a7ab85eb7003529d282c";
    uint8_t expected[SHA256_SIZE];
    sha256(hex_label, sizeof hex_label - 1, expected);
    cell_assert(!memcmp(info.id, expected, sizeof info.id) && !cell_space_close(h));
    struct sys_cell_spawn a = args(
        0, root(label, SYS_SPACE_OPEN_HEAP), root(label, SYS_SPACE_OPEN_DEFAULT_STORE));
    run(&a);
}

/* Leave A's ENDED on the CQ while B takes its slot. The legacy boot
 * reports stay unread until both launches have been collected. */
static struct cell* launch(uint32_t flags, int64_t boot, int64_t refusal) {
    struct started       made;
    const struct binary* b = &binaries[0];
    int64_t              k = cell_start(
        0,
        ROLE_PLAIN,
        flags,
        b->mem,
        b->size,
        NULL,
        b->path,
        boot,
        false,
        NO_OWNER,
        0,
        &made,
        NULL,
        NULL,
        NULL,
        SYS_SPACE_OPEN_DEFAULT_STORE);
    cell_assert(k == 0);
    struct cell* c = cell_add(k, &made);
    cell_assert(c != NULL);
    made.owner_error = refusal;
    cell_assert(finish(c, flags, &made, 0, b->path) == refusal);
    return c;
}

static void ended(struct cell* c, int64_t code, bool ready, bool collect) {
    for (;;) {
        uint32_t head = cell_event_head();
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)c->handle || e->kind != SYS_EVENT_ENDED)
                continue;
            struct sys_ended end;
            cell_assert(e->size == sizeof end);
            memcpy(&end, e->payload, sizeof end);
            cell_assert(end.code == code && end.flags == (ready ? SYS_ENDED_READY : 0));
            if (collect) {
                lifecycle(e);
                cell_event_remove(i);
            }
            return;
        }
        cell_assert(cell_wait_after(head, 0) != SYS_E_FULL);
    }
}

static void completions(void) {
    struct cell* a = launch(SYS_CELL_DISCARD, 0, 0);
    llm_cell = 0; /* an optional service followed by an ordinary start */
    a->launch.role = ROLE_LLM;
    ended(a, 7, false, false);
    /* The private compiler preface must leave the earlier ENDED queued. */
    struct build_grant grant = { .magic = BUILD_KEY_MAGIC };
    int64_t            worker;
    pair_or_fail(&build_port, &worker);
    cell_assert(cell_msg_send(worker, &grant, sizeof grant, NULL, 0, 0) >= 0);
    cell_assert(receive_build_grant());
    drop(worker);
    drop(build_port);
    build_port = 0;

    struct cell* b = launch(0, 0, 0);
    cell_assert(a != b && a->incarnation != b->incarnation && cell_of(0) == b);
    uint32_t first = (uint32_t)a->incarnation, second = (uint32_t)b->incarnation;
    cell_assert(holds_role(a) && !holds_role(b));
    cell_assert(stop_launch(a) == SYS_E_INVALID);
    ended(b, 9, true, true);
    cell_assert(!cell_of(0) && live_count == 1 && first_code == 9);
    cell_assert(llm_cell == 0);
    ended(a, 7, false, true);
    cell_assert(llm_cell == NONE);
    cell_assert(!live_count && first_code == 9);
    /* The external reports can follow collection of both Cells. */
    cell_assert(exit_code(0, first) == 7 && exit_code(0, second) == 9);

    int64_t tx, rx;
    pair_or_fail(&tx, &rx);
    struct cell* unwired = launch(0, rx, SYS_E_FULL);
    cell_assert(unwired->handle > 0);
    ended(unwired, SYS_EXIT_STOPPED, false, true);
    drop(tx);
    cell_assert(!live_count);
    /* Model a stop accepted during reaping, after the client chose exit 0.
     * Compare with a client actually stopped by display retirement. */
    pair_or_fail(&tx, &rx);
    struct cell* closing = launch(SYS_CELL_DISCARD, rx, 0);
    closing->client = 1;
    closing->replacing = STOP_FOR_DISPLAY;
    desktop_count = 1;
    ended(closing, 0, true, true);
    cell_assert(desktop_count == 1);
    drop(tx);
    desktop_count = 0;
    pair_or_fail(&tx, &rx);
    struct cell* client = launch(0, rx, 0);
    client->client = 1;
    struct cell display_cell = { .index = 1 };
    retire_desktop(&display_cell);
    cell_assert(desktop_count == 1);
    ended(client, SYS_EXIT_STOPPED, false, true);
    cell_assert(desktop_count == 2 && !live_count);
    drop(tx);
    SAY("start: successor collected first, failed wiring collected\n");
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_msg_recv(boot_cap, 1);
    read_boot();
    self_look(); /* init's own share, which a start that names none takes a part of */
    const char* name = binaries[0].path;
    for (const char* p = name; *p; p++)
        if (*p == '/')
            name = p + 1;
    if (!memcmp(name, "completion.bin", sizeof "completion.bin")) {
        completions();
    } else if (!memcmp(name, "cut.bin", sizeof "cut.bin")) {
        interrupt_open(boot);
    } else if (!memcmp(name, "full.bin", sizeof "full.bin")) {
        no_room();
    } else if (!memcmp(name, "drain.bin", sizeof "drain.bin")) {
        int64_t heap = (int64_t)boot->heap;
        cell_assert(cell_commit(&heap, 1, SYS_COMMIT_SYNC) > 0);
        SAY("start: recovered unused grants\n");
    } else if (!memcmp(name, "text.g.bin", sizeof "text.g.bin")) {
        asset_argument();
    } else if (!memcmp(name, "counter.g.bin", sizeof "counter.g.bin")) {
        writers();
    } else if (!memcmp(name, "spawn_count.g.bin", sizeof "spawn_count.g.bin")) {
        /* Reopen the table created by admission.bin as the G parent's heap. */
        int64_t               owner = root("admission owner", SYS_SPACE_OPEN_DEFAULT_STORE);
        struct sys_cell_spawn a = args(0, cell_space_open(owner, fred_id), owner);
        cell_assert(start(&a) == 0 && exit_code(0, (uint32_t)a.incarnation) == SYS_EXIT_FAULTED);
    } else if (!memcmp(name, "admission.bin", sizeof "admission.bin")) {
        spawn_admission(boot);
    } else if (!memcmp(name, "owned.bin", 10)) {
        owned_store(boot);
    } else if (!memcmp(name, "orphan.bin", sizeof "orphan.bin")) {
        struct sys_cell_spawn a = args(
            0,
            root("inspector", SYS_SPACE_OPEN_HEAP),
            root("inspector", SYS_SPACE_OPEN_DEFAULT_STORE));
        a.flags = SYS_CELL_REPLICATOR;
        run(&a);
    } else if (!memcmp(name, "tree.bin", 9)) {
        old_tables();
    } else if (!memcmp(name, "owner.bin", 10)) {
        old_owner();
    } else if (
        !memcmp(name, "spawnbinding.bin", 17)
        || !memcmp(name, "snap_roots.g.bin", sizeof "snap_roots.g.bin"))
    {
        struct sys_cell_spawn a = args(
            0, root(name, SYS_SPACE_OPEN_HEAP), root(name, SYS_SPACE_OPEN_DEFAULT_STORE));
        uint8_t digest[SHA256_SIZE];
        sha256(name, length(name, SYS_BOOT_PATH_MAX), digest);
        memcpy(a.spawn_root, digest, sizeof a.spawn_root);
        run(&a);
    } else {
        open_arguments();
        move_and_retry();
        argument_and_sync();
        dropped();
    }
}
