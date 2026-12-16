/* A fixture owner for the staged storeowner= role. One private child, one
 * random local row per disk. Reboot reopens its recorded ID without editing it. */
#include "cell/cell.h"
#include "cell/kvr.h"

#define SAY(s) cell_write(s, sizeof(s) - 1)
#define CHECK(x)                                  \
    do {                                          \
        if (!(x)) {                               \
            SAY("accountstore: failed " #x "\n"); \
            cell_exit(1);                         \
        }                                         \
    } while (0)

static struct kv  child;
static struct kvt tree;
static struct {
    uint64_t space[2];
    uint64_t marker;
} kept;
static const uint8_t ref_key[] = "selected fixture";
static uint64_t      logical[2];

static int open_tree(void) {
    struct kv*     parent = cell_store();
    const uint8_t* value;
    int64_t        r = kv_begin_read(parent, 0);
    CHECK(r >= 0);
    int64_t n = kv_get(parent, r, ref_key, sizeof ref_key - 1, &value);
    CHECK(n == sizeof kept || n == KV_E_NOTFOUND);
    if (n >= 0)
        memcpy(&kept, value, sizeof kept);
    CHECK(kv_end_read(parent, r) == 0);
    int     fresh = n == KV_E_NOTFOUND;
    int64_t h = fresh ? cell_space_create(parent->host, 1, SYS_SPACE_PRIVATE, kept.space)
                      : cell_space_open(parent->host, kept.space);
    CHECK(h > 0 && cell_kv_open(h, &child) == 0);
    kvt_attach(&tree, &child);
    if (!fresh)
        return 0;
    uint8_t  key[SHA256_SIZE];
    uint64_t unused;
    cell_space_tree_key(logical, key, &unused);
    do {
        CHECK(hcall(SYS_OP_RANDOM, (uintptr_t)&kept.marker, sizeof kept.marker, 0, 0, 0, 0) == 0);
    } while (!kept.marker);
    CHECK(kvt_init(&tree, 0, key, kept.marker, KVT_BRANCH_FACTOR) == 0);
    int64_t w = kvt_begin_write(&tree, 0, kvt_now_ms(cell_time()));
    CHECK(w == KV_WRITER);
    const uint8_t* row = (const uint8_t*)&kept.marker;
    CHECK(kvt_put(&tree, w, row, sizeof kept.marker, row, sizeof kept.marker) == 0);
    CHECK(kvt_commit(&tree, w) > 0);
    w = kv_begin_write(parent, 0);
    CHECK(
        w == KV_WRITER
        && kv_put(parent, w, ref_key, sizeof ref_key - 1, (const uint8_t*)&kept, sizeof kept) == 0);
    CHECK(kv_commit(parent, w) > 0);
    int64_t spaces[] = { parent->host, h };
    CHECK(cell_commit(spaces, 2, SYS_COMMIT_SYNC) > 0);
    return 1;
}

static void hex(char* out, const uint8_t* bytes, unsigned size) {
    static const char digits[] = "0123456789abcdef";
    for (unsigned i = 0; i < size; i++) {
        out[i * 2] = digits[bytes[i] >> 4];
        out[i * 2 + 1] = digits[bytes[i] & 15];
    }
    out[size * 2] = 0;
}

static void report(const char* phase) {
    CHECK(kvt_verify(&tree, 0) == 0);
    int64_t r = kv_begin_read(&child, 0);
    uint8_t root[SHA256_SIZE];
    CHECK(r >= 0 && kvt_root_hash(&tree, r, root) == 0);
    struct kvt_cursor cursor;
    int64_t           status = kvt_seek(&tree, r, &cursor, NULL, 0);
    unsigned          count = 0;
    char              rows[2][17] = { 0 };
    while (status == 0) {
        CHECK(
            count < 2 && cursor.key_len == 8 && cursor.e.value_len == 8
            && !memcmp(cursor.key, cursor.e.value, 8));
        hex(rows[count++], cursor.key, 8);
        status = kvt_next(&tree, &cursor);
    }
    CHECK(status == KV_E_NOTFOUND && count && kv_end_read(&child, r) == 0);
    char digest[65], local[17], line[200];
    hex(digest, root, sizeof root);
    hex(local, (const uint8_t*)&kept.marker, sizeof kept.marker);
    const char* parts[] = {
        "accountstore ", phase,   " local=", local,   " root=", digest,
        " rows=",        rows[0], " ",       rows[1], "\n"
    };
    size_t n = 0;
    for (unsigned i = 0; i < sizeof parts / sizeof parts[0]; i++)
        for (const char* q = parts[i]; *q; q++) {
            CHECK(n < sizeof line);
            line[n++] = *q;
        }
    cell_write(line, n);
}

void cell_main(const struct sys_boot_info* boot) {
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    const struct sys_event* e = cell_event_wait();
    CHECK(
        e->kind == SYS_EVENT_MESSAGE && e->endpoint == boot->boot_cap && !e->size && e->ncaps == 2);
    int64_t select = (int64_t)e->caps[0], admit = (int64_t)e->caps[1];
    cell_event_done();
    /* Logical ID from the Alice account vector in ap/testdata/v3.json. */
    const uint8_t id[] = {
        0x9e, 0xb9, 0xcc, 0xb2, 0xdd, 0xcf, 0xee, 0xe2,
        0x37, 0x53, 0x84, 0x95, 0x6f, 0x89, 0xd5, 0x55
    };
    memcpy(logical, id, sizeof id);
    int fresh = open_tree();
    report(fresh ? "seeded" : "reopened");
    int64_t apply = cell_sync_bind(&child);
    int64_t grant = cell_cap_clone(child.host, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DELEGATE);
    struct sys_attachment gifts[] = {
        { (uint64_t)grant, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE, SYS_CAP_MOVE },
        { (uint64_t)apply, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_CAP_MOVE },
    };
    struct kvr_select msg = { .header = { KVR_SELECT, 0, 1 } };
    memcpy(msg.id, id, sizeof id);
    CHECK(
        grant > 0 && apply > 0
        && cell_msg_send_attached(select, &msg, sizeof msg, gifts, 2, 0) >= 0);
    uint64_t choice[3] = { 1, logical[0], logical[1] };
    CHECK(cell_msg_send(admit, choice, sizeof choice, NULL, 0, 0) >= 0);
    SAY("accountstore selection sent\n");
    for (;;) {
        e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == cell_sync_endpoint()) {
            /* The runtime has applied this batch. Flush the selected child
             * before reporting it; a second boot separately checks the disk. */
            CHECK(cell_commit(&child.host, 1, SYS_COMMIT_SYNC) >= 0);
            report("flushed");
        }
        cell_event_done();
    }
}
