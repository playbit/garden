/* apps/replicator: the replicator cell (docs/kvr.md 3), named by
 * replicator=<cell>. It holds the Channel to the peer port and the Instance;
 * it finds every store whose root 0 is a tree, keeps a snapshot of its
 * block 0 to hear REVISION when it commits and to read its root from the
 * meta page there (docs/snapshots.md 4), serves the other Garden's
 * pulls from a snapshot of the whole store, and pulls the other Garden's
 * changes into stores no live cell holds, straight, as one transaction,
 * or into a held one through its cell's runtime, as batches of leaves in
 * a Memory object over the cell's sync Channel (docs/kvr.md 5).
 * Two replicators talk in rounds the lower identity leads: OPEN a store
 * by id, HAVE or NONE, the engine's frames to BYE, the next, OVER; then
 * the other side's turn. A REVISION at home is a CHANGED hint to the
 * other side, which pulls that tree in its turn. */
#include "cell/cell.h"
#include "cell/kvr.h"

#define KVR_STORES_MAX 64
/* The owners at once: the cells whose sync Channels the replicator holds,
 * each found by its cell's index, which is a key and no place (owner_of).
 * As many as the stores it follows: an owner is there for a pull into a
 * store its cell holds, and a cell has one default store. An OWNER past
 * them is refused with a line (owner_add). */
#define KVR_OWNERS_MAX 64
#define KVR_VERSION    1
#define SAY(s)         cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

/* The replicator's own frames, beside the engine's 1 to 8 (docs/kvr.md 3). */
#define R_HELLO   100
#define R_OPEN    101
#define R_HAVE    102
#define R_NONE    103
#define R_OVER    104
#define R_CHANGED 105
#define R_ERROR   106

enum phase { IDLE, MY_TURN, THEIR_TURN };

struct store {
    uint64_t id[2];
    int64_t  watch;      /* a snapshot of block 0: the REVISION events, and the root */
    uint64_t page;       /* where the watch maps it: the meta page */
    uint8_t  root[32];   /* the committed root, as last read */
    uint8_t  hinted[32]; /* the root last told to the other side */
    uint8_t  remote[32]; /* the other side's root, as last hinted */
    uint8_t  pulled[32]; /* the remote root at the last pull */
    uint32_t has_remote;
    uint32_t has_pulled;
    uint32_t tree; /* root 0 is a tree; a space is watched until it becomes one */
    uint32_t want; /* pull it in my turn */
    uint32_t none; /* the other side has no such store, until a hint says otherwise */
    /* Who holds it, as a turn's step last looked (store_holder). */
    uint32_t object; /* Bedrock's object of its space, which the watch names */
    uint32_t others; /* the capabilities to it that are not this cell's */
    int64_t  owner;  /* the owner of the lowest index that holds it, or -1 */
};

static struct store      stores[KVR_STORES_MAX];
static uint32_t          store_count;
static int64_t           boot_cap;
static uint32_t          self_index; /* this cell's, from the PEER message */
static int64_t           peer;       /* the Channel to the other Garden */
static int64_t           instance_;  /* the Instance, READ */
static uint8_t           identity[16];
static uint8_t           peer_identity[16];
static int               leader;
static int               said_hello;
static int               heard_hello;
static enum phase        phase;
static int               round_wanted;       /* leader: start a round when idle */
static uint8_t           session_remote[32]; /* the remote root a pull is of: what it records */
static uint32_t          turn_next;          /* my turn: the next store to consider */
static int               pulling;            /* a pull session on stores[session_store] */
static int               serving;            /* a serve session */
static uint32_t          session_store;
static int64_t           session_handle;
static struct kv         skv; /* the session's store, a snapshot or the store itself */
static struct kvt        st;
static struct kvts_pull  pull;
static struct kvts_serve serve;
static uint8_t           in[KVTS_FRAME_MAX]; /* the stream's frames, reassembled here */
static uint32_t          in_len;
/* Paired transport uses the same engine, but drains one complete frame per message. */
static uint8_t piece[KVTS_FRAME_MAX];
enum retry_work { NO_RETRY, RETRY_HINT, RETRY_PULL }; /* A pull also repeats the hint. */
static struct {
    int             enabled, failed, owner_closed, stale_ack, full, served_pull;
    enum retry_work storage_retry;
    int64_t         selection, control, grant;
    uint64_t        generation, pair, pair_account_generation, id[2];
} account;
/* INSTANCE_INSPECT's buffer: a page of 256 spaces or of 341 capabilities. */
static uint8_t inspect_buf[16384];
/* The owner path (docs/kvr.md 5): each cell's sync Channel from its OWNER
 * message, the Memory object the batches ride in, and the pull going
 * through a cell's runtime. */
struct owner {
    uint32_t used;
    uint32_t cell;    /* its index, as init's OWNER and EXITED name it */
    int64_t  channel; /* the replicator's end of its sync Channel */
    int      hello;   /* SYNC_HELLO went out on it */
};
static struct owner owners[KVR_OWNERS_MAX];
static int64_t      batch_handle;
static uint8_t*     batch;
static uint32_t     batch_count;
static uint64_t     batch_bytes;
static int          owner_path;    /* the pull in progress goes through an owner */
static uint32_t     owner_cell;    /* which */
static int          waiting_ack;   /* an APPLY is out */
static int64_t      owner_applied; /* applied count, or the first refused batch's error */
static uint64_t     session_t0;    /* the pull's OPEN, in ticks */

static _Noreturn void fail(const char* what) {
    SAY("replicator: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_hex(const uint8_t* b, uint32_t n) {
    static const char digits[] = "0123456789abcdef";
    for (uint32_t i = 0; i < n; i++) {
        char two[2] = { digits[b[i] >> 4], digits[b[i] & 15] };
        cell_write(two, 2);
    }
}

static void put_str(const char* str) {
    uint64_t n = 0;
    while (str[n] != 0) {
        n++;
    }
    cell_write(str, n);
}

static void put_id(const uint64_t id[2]) {
    put_hex((const uint8_t*)id, 8);
}

static void put_us_since(uint64_t t0) {
    put_u64((cell_ticks() - t0) * 1000000u / cell_ticks_per_second());
    SAY(" us");
}

/* ---- The stream ----------------------------------------------------------- */

/* Transient frame Memory never consumes a permanent VA in either cell's
 * monotonic Memory window. Both frame buffers live in private cell RAM. */
static int frame_copy(int64_t h, uint8_t* bytes, uint32_t n, uint32_t right) {
    for (uint32_t offset = 0; offset < n;) {
        uint32_t chunk = n - offset;
        if (chunk > SYS_MEM_COPY_MAX)
            chunk = SYS_MEM_COPY_MAX;
        if (!cell_mem_copy(h, offset, bytes + offset, chunk, right))
            return 0;
        offset += chunk;
    }
    return 1;
}

static void send_bytes(uint8_t* p, uint32_t n) {
    if (account.enabled) {
        if (account.failed)
            return;
        int64_t rc;
        if (n <= SYS_MSG_MAX) {
            rc = cell_msg_send(peer, p, n, NULL, 0, 0);
        } else {
            uint64_t size = (n + SYS_PAGE_SIZE - 1) & ~(uint64_t)(SYS_PAGE_SIZE - 1);
            int64_t  h = cell_mem_create(size);
            rc = SYS_E_FULL;
            if (h > 0 && frame_copy(h, p, n, SYS_RIGHT_WRITE)) {
                struct sys_attachment a = { (uint64_t)h, SYS_RIGHT_READ, SYS_CAP_MOVE };
                rc = cell_msg_send_attached(peer, &n, sizeof n, &a, 1, 0);
            }
            if (rc < 0 && h > 0)
                cell_cap_drop(h);
        }
        account.failed = rc < 0;
        return;
    }
    while (n != 0) { /* Bound: n */
        uint32_t k = n < SYS_MSG_MAX ? n : SYS_MSG_MAX;
        EXPECT(cell_msg_send(peer, p, k, NULL, 0, 0) == 0, "a message to the other Garden");
        p += k;
        n -= k;
    }
}

/* A frame of the replicator's: the header of docs/kvts.md 2 and the payload. */
static void send_frame(uint16_t type, const uint8_t* payload, uint32_t len) {
    uint8_t f[8 + 64];
    EXPECT(len <= 64, "a replicator frame fits");
    uint32_t size = 8 + len;
    f[0] = (uint8_t)size;
    f[1] = (uint8_t)(size >> 8);
    f[2] = (uint8_t)(size >> 16);
    f[3] = (uint8_t)(size >> 24);
    f[4] = (uint8_t)type;
    f[5] = (uint8_t)(type >> 8);
    f[6] = 0;
    f[7] = 0;
    memcpy(f + 8, payload, len);
    send_bytes(f, size);
}

static void send_id_frame(uint16_t type, const uint64_t id[2], const uint8_t root[32]) {
    uint8_t p[48];
    memcpy(p, id, 16);
    if (root != NULL) {
        memcpy(p + 16, root, 32);
    }
    send_frame(type, p, root != NULL ? 48 : 16);
}

/* The engine's bytes out, in pieces. */
static void flush_engine(void) {
    uint32_t n;
    uint32_t cap = account.enabled ? sizeof piece : SYS_MSG_MAX;
    while (pulling && (n = kvts_pull_out(&pull, piece, cap)) != 0) {
        send_bytes(piece, n);
    }
    while (serving && (n = kvts_serve_out(&serve, piece, cap)) != 0) {
        send_bytes(piece, n);
    }
}

/* ---- The stores ------------------------------------------------------------ */

static struct store* store_by_id(const uint64_t id[2]) {
    for (uint32_t i = 0; i < store_count; i++) {
        if (stores[i].watch && stores[i].id[0] == id[0] && stores[i].id[1] == id[1]) {
            return &stores[i];
        }
    }
    return NULL;
}

/* The store whose watch is handle, or NULL: a session's snapshot, or a
 * watch already remapped, whose event is stale, since the new watch had
 * its window at that commit and hears for it. */
static struct store* store_by_watch(int64_t handle) {
    for (uint32_t i = 0; i < store_count; i++) {
        if (stores[i].watch == handle) {
            return &stores[i];
        }
    }
    return NULL;
}

/* Only the raw-link cell can discover a Space by id. Both selected
 * mappings descend from the owner's committed-only grant. */
static int64_t snapshot_handle(const uint64_t id[2]) {
    if (!account.enabled)
        return cell_space_open(0, id);
    if (!account.grant || memcmp(id, account.id, sizeof account.id))
        return SYS_E_RIGHTS;
    return cell_cap_clone(account.grant, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE);
}

/* The store at its committed revision, opened for reading into kv: the
 * handle; a commit between the snapshot's maps is tried again. 0, or kv's
 * error for an absent or uncommitted store. Retirement can race an open. */
static int64_t open_snapshot(const uint64_t id[2], int64_t* handle, struct kv* kv) {
    for (uint32_t tries = 0; tries < 8; tries++) {
        *handle = snapshot_handle(id);
        if (*handle < 0)
            return *handle;
        int64_t r = cell_kv_open_snapshot(*handle, kv, NULL);
        if (r == 0 && account.enabled) {
            struct kvt      tree;
            struct kvt_info info;
            uint8_t         key[SHA256_SIZE];
            uint64_t        replica;
            cell_space_tree_key(id, key, &replica);
            kvt_attach(&tree, kv);
            int64_t reader = kv_begin_read(kv, 0);
            int valid = reader >= 0 && kvt_info(&tree, reader, &info) == 0 && info.meta.replica_id
                     && info.meta.branch_factor == KVT_BRANCH_FACTOR
                     && !memcmp(info.meta.hash_key, key, sizeof key);
            if (reader >= 0)
                kv_end_read(kv, reader);
            if (!valid) {
                EXPECT(cell_kv_close(kv) == 0, "the incompatible snapshot closes");
                *handle = 0;
                return KVTS_E_KEY;
            }
        }
        if (r != KV_E_BUSY) {
            if (r < 0) {
                EXPECT(cell_space_close(*handle) == 0, "the handle closes");
                *handle = 0;
            }
            return r;
        }
        EXPECT(cell_space_close(*handle) == 0, "the handle closes after a busy open");
    }
    *handle = 0;
    return KV_E_BUSY;
}

/* The watch: a snapshot of the store's block 0 through a handle of its
 * own, the meta page at s->page. A REVISION remaps it for the new
 * revision (docs/kvr.md 2). 0, or Bedrock's error with nothing mapped: a pool
 * with no unit for the committed content, or a block that fails to
 * verify, which the store reports. */
static int64_t watch_map(struct store* s) {
    int64_t handle = snapshot_handle(s->id);
    if (handle < 0)
        return handle;
    uint64_t page = cell_space_reserve(handle, 1);
    if (!page) {
        EXPECT(cell_space_close(handle) == 0, "the handle closes after a full watch window");
        return SYS_E_FULL;
    }
    struct sys_space_info info;
    int64_t               r = cell_space_snapshot_at(handle, 0, 1, page, &info);
    if (r >= 0 && (info.flags & SYS_SPACE_DELETING))
        r = SYS_E_INVALID;
    const uint64_t private_child = SYS_SPACE_PRIVATE | SYS_SPACE_DELETABLE;
    if (r >= 0 && account.enabled
        && ((info.flags & (SYS_SPACE_NEW | private_child)) != private_child || !info.generation))
        r = SYS_E_INVALID;
    if (r < 0) {
        EXPECT(cell_space_close(handle) == 0, "the handle closes after a failed watch");
        return r;
    }
    s->watch = handle;
    s->page = page;
    return 0;
}

/* Whether the store at its committed revision is a tree: its root into
 * out, from the root entry of the meta page the watch maps (docs/snapshots.md
 * 3): no store opened, no snapshot of the whole store. */
static int tree_root(const struct store* s, uint8_t out[32]) {
    uint32_t flags = 0;
    return kv_root_hash((const uint8_t*)(uintptr_t)s->page, 0, &flags, out) == 0
        && (flags & KV_ROOT_TREE) != 0;
}

/* A space joins the table, with a snapshot of its block 0 for the
 * REVISION events, and is looked at only once the watch is in place: a
 * commit before the watch shows here, one after it as a REVISION, and
 * none is lost between an INSTANCE_INSPECT and the watch. A tree store, or a
 * space watched until it becomes one. */
static void store_add(const uint64_t id[2]) {
    uint32_t i = 0;
    while (i < store_count
           && (stores[i].watch || (i == session_store && (phase == MY_TURN || serving))))
        i++;
    if (i == KVR_STORES_MAX) { /* a fixed table: the space is not watched */
        SAY("replicator: the table of stores is full; ");
        put_id(id);
        SAY(" is not watched\n");
        return;
    }
    if (i == store_count)
        store_count++;
    struct store* s = &stores[i];
    memset(s, 0, sizeof *s);
    s->id[0] = id[0];
    s->id[1] = id[1];
    if (watch_map(s) < 0) { /* unwatched until the next scan, when it may map */
        SAY("replicator: store ");
        put_id(id);
        SAY(" cannot be watched now; the next scan tries again\n");
        memset(s, 0, sizeof *s);
        return;
    }
    uint8_t root[32];
    if (tree_root(s, root)) {
        s->tree = 1;
        s->want = 1;                 /* never pulled */
        round_wanted |= heard_hello; /* a tree after HELLO: a round for it */
        memcpy(s->root, root, 32);
        SAY("replicator: store ");
        put_id(id);
        SAY(" is a tree, root ");
        put_hex(root, 8);
        SAY("\n");
    }
}

/* INSTANCE_INSPECT of what into inspect_buf: the records' count. which is the
 * index to start from for SPACES, the cell for CAPS: this cell's or an
 * owner's, which Bedrock knows; from the slot to start from for CAPS, 0 for
 * SPACES. */
static int64_t inspect(uint64_t what, uint64_t which, uint64_t from) {
    int64_t n = hcall(
        SYS_OP_INSTANCE_INSPECT,
        (uint64_t)instance_,
        (uint64_t)inspect_buf,
        sizeof inspect_buf,
        what,
        which,
        from);
    EXPECT(n >= 0, "INSTANCE_INSPECT of the spaces or of a cell's capabilities");
    return n;
}

/* The index of the space after the last of a page of n records: where
 * the next page starts (cell/sys.h, SYS_INSPECT_SPACES). */
static uint64_t page_end(int64_t n) {
    struct sys_inspect_space r;
    memcpy(&r, inspect_buf + (uint64_t)(n - 1) * sizeof r, sizeof r);
    return (uint64_t)r.index + 1;
}

/* Every space of the Garden looked at, a page at a time until a page is
 * empty (docs/m6.md 6): one not in the table joins it, unless it is new,
 * which may never exist, or being deleted, which is found by no id
 * (docs/store_plan.md 13): a watch would hold it whole. */
static void scan(void) {
    uint64_t start = 0;
    while (start <= UINT32_MAX) { /* Bound: a page starts past the one before */
        int64_t n = inspect(SYS_INSPECT_SPACES, start, 0);
        if (n == 0) {
            return;
        }
        for (int64_t i = 0; i < n; i++) { /* Bound: the page */
            struct sys_inspect_space r;
            memcpy(&r, inspect_buf + (uint64_t)i * sizeof r, sizeof r);
            if ((r.flags & (SYS_SPACE_NEW | SYS_SPACE_DELETING | SYS_SPACE_PRIVATE)) == 0
                && store_by_id(r.id) == NULL)
            {
                store_add(r.id);
            }
        }
        start = page_end(n);
    }
}

/* The owner that is the cell of that index, or NULL. */
static struct owner* owner_of(uint32_t cell) {
    for (uint32_t i = 0; i < KVR_OWNERS_MAX; i++) {
        if (owners[i].used && owners[i].cell == cell) {
            return &owners[i];
        }
    }
    return NULL;
}

/* An OWNER: the cell's sync Channel kept under its index, in place of one
 * still held under it. With the table full the cell is no owner: the
 * Channel is dropped, and its stores are pulled once it has ended, as
 * those of any holder without a sync Channel (store_holder's -2). */
static void owner_add(uint32_t cell, int64_t channel) {
    struct owner* o = owner_of(cell);
    if (o != NULL) {
        EXPECT(cell_cap_drop(o->channel) == 0, "the old owner's Channel drops");
    }
    for (uint32_t i = 0; o == NULL && i < KVR_OWNERS_MAX; i++) {
        if (!owners[i].used) {
            o = &owners[i];
        }
    }
    if (o == NULL) {
        SAY("replicator: cell ");
        put_u64(cell);
        SAY(": the table of owners is full; its stores are pulled when it has ended\n");
        EXPECT(cell_cap_drop(channel) == 0, "a refused owner's Channel drops");
        return;
    }
    o->used = 1;
    o->cell = cell;
    o->channel = channel;
    o->hello = 0;
}

/* ---- Who holds a store (docs/kvr.md 3) ---------------------------------------
 *
 * Bedrock says of a space how many capabilities name it and of a cell's table
 * what its capabilities name, each by the object's index, and walks no
 * cell for either (docs/m6.md 6): which cells hold a store is the
 * replicator's to join, from its own table and its owners'. */

/* The store whose space's object is that one, or NULL. */
static struct store* store_by_object(uint32_t object) {
    for (uint32_t i = 0; i < store_count; i++) {
        if (stores[i].object == object) {
            return &stores[i];
        }
    }
    return NULL;
}

/* Every store's object and the capabilities to it that are not this
 * cell's: the spaces' records, a page at a time, for the object and its
 * holds, then this cell's own table, each of whose capabilities to a
 * store's object is one of those and is taken off. What is left is other
 * cells' tables' and what waits inside a message, which Bedrock's exclusion
 * rule counts as held too (docs/kvr.md 2). */
static void holders_look(void) {
    for (uint32_t i = 0; i < store_count; i++) {
        stores[i].object = SYS_INSPECT_NO_OBJECT;
        stores[i].others = 0;
        stores[i].owner = -1;
    }
    uint64_t start = 0;
    while (start <= UINT32_MAX) { /* Bound: a page starts past the one before */
        int64_t n = inspect(SYS_INSPECT_SPACES, start, 0);
        if (n == 0) {
            break;
        }
        for (int64_t i = 0; i < n; i++) { /* Bound: the page */
            struct sys_inspect_space r;
            memcpy(&r, inspect_buf + (uint64_t)i * sizeof r, sizeof r);
            struct store* s = store_by_id(r.id);
            if (s != NULL) {
                s->object = r.object;
                s->others = r.holds;
            }
        }
        start = page_end(n);
    }
    uint64_t from = 0;
    while (from <= UINT16_MAX) { /* Bound: a page starts past the one before */
        int64_t n = inspect(SYS_INSPECT_CAPS, self_index, from);
        if (n == 0) {
            break;
        }
        for (int64_t i = 0; i < n; i++) { /* Bound: the page */
            struct sys_inspect_cap r;
            memcpy(&r, inspect_buf + (uint64_t)i * sizeof r, sizeof r);
            from = (uint64_t)r.slot + 1;
            struct store* s = r.kind == SYS_OBJ_SPACE ? store_by_object(r.object) : NULL;
            /* The spaces' records and this table's pages are of several
             * moments: a capability made and delivered to this cell
             * between them is in this table and not in the holds read
             * before. Then one too many would be taken off, and the count
             * stays at none. A count that is wrong picks the wrong way for
             * this step and no more: too low, the store is opened directly
             * and Bedrock's exclusion rule refuses the map (docs/kvr.md 2); too
             * high, the pull waits for a holder that is not there. Either
             * way the store is kept for the next change, as after a look a
             * holder came or went behind. */
            if (s != NULL && s->others != 0) {
                s->others--;
            }
        }
    }
}

/* Of every store another holds, the owner of the lowest index that does:
 * each owner's table asked for once. An owner's index is a cell's that
 * init named, so Bedrock knows it; the table of one that has ended since is
 * empty, or the next cell's of its slot, as its bit was. */
static void owners_look(void) {
    for (uint32_t k = 0; k < KVR_OWNERS_MAX; k++) {
        if (!owners[k].used) {
            continue;
        }
        uint64_t from = 0;
        while (from <= UINT16_MAX) { /* Bound: a page starts past the one before */
            int64_t n = inspect(SYS_INSPECT_CAPS, owners[k].cell, from);
            if (n == 0) {
                break;
            }
            for (int64_t i = 0; i < n; i++) { /* Bound: the page */
                struct sys_inspect_cap r;
                memcpy(&r, inspect_buf + (uint64_t)i * sizeof r, sizeof r);
                from = (uint64_t)r.slot + 1;
                struct store* s = r.kind == SYS_OBJ_SPACE ? store_by_object(r.object) : NULL;
                if (s != NULL && s->others != 0 && (s->owner < 0 || owners[k].cell < s->owner)) {
                    s->owner = owners[k].cell;
                }
            }
        }
    }
}

/* How far a turn's step has looked: Bedrock is asked once a step, and for the
 * owners' tables only when a store it considers has another holder. Not
 * kept from step to step: a pull lies between two, cells start and end
 * meanwhile, and a pull through an owner that has ended fails. */
enum looked { LOOKED_NOWHERE, LOOKED_AT_HOLDS, LOOKED_AT_OWNERS };

/* The live cell other than this one that holds the store: an owner's
 * index, the lowest; -1 for none; -2 for a holder without a sync Channel,
 * or a capability on its way inside a message. */
static int64_t store_holder(const struct store* s, enum looked* looked) {
    if (*looked == LOOKED_NOWHERE) {
        holders_look();
        *looked = LOOKED_AT_HOLDS;
    }
    if (s->others == 0) {
        return -1;
    }
    if (*looked == LOOKED_AT_HOLDS) {
        owners_look();
        *looked = LOOKED_AT_OWNERS;
    }
    return s->owner >= 0 ? s->owner : -2;
}

/* ---- The owner path (docs/kvr.md 5) ----------------------------------------- */

/* SYNC_HELLO to the cell: the Memory object the batches ride in, READ. */
static void owner_say_hello(struct owner* o) {
    if (!batch) {
        batch_handle = cell_mem_create(SYNC_BATCH_SIZE);
        batch = batch_handle > 0 ? cell_mem_map(batch_handle, NULL) : NULL;
        if (!batch && account.enabled) {
            if (batch_handle > 0)
                cell_cap_drop(batch_handle);
            batch_handle = 0;
            account.failed = 1;
            return;
        }
        EXPECT(batch, "the batch object maps");
    }
    struct sync_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYNC_HELLO;
    int64_t ro = cell_cap_clone(
        batch_handle, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER); /* moves with the message */
    if (ro < 0 && account.enabled) {
        account.failed = 1;
        return;
    }
    EXPECT(ro > 0, "a READ clone of the batch object");
    struct sys_attachment a = { (uint64_t)ro, SYS_RIGHT_READ, SYS_CAP_MOVE };
    int64_t               rc = cell_msg_send_attached(o->channel, &m, sizeof m, &a, 1, 0);
    if (account.enabled && rc < 0) {
        cell_cap_drop(ro);
        account.owner_closed = rc == SYS_E_CLOSED;
        account.failed = 1;
        return;
    }
    EXPECT(rc >= 0, "HELLO to the owner");
    o->hello = 1;
}

/* The engine's leaf into the batch: 1, or 0 when the batch has no room. */
static int leaf_to_batch(void) {
    const struct kvts_leaf* l = &pull.leaf;
    uint64_t                n = sizeof(struct sync_entry) + l->key_len + l->entry_len;
    uint64_t                need = (n + 7) & ~(uint64_t)7;
    if (batch_bytes + need > SYNC_BATCH_SIZE) {
        EXPECT(batch_count != 0, "a leaf fits an empty batch");
        return 0;
    }
    struct sync_entry h = { l->key_len, l->entry_len };
    memcpy(batch + batch_bytes, &h, sizeof h);
    memcpy(batch + batch_bytes + sizeof h, l->key, l->key_len);
    memcpy(batch + batch_bytes + sizeof h + l->key_len, l->entry, l->entry_len);
    batch_bytes += need;
    batch_count++;
    return 1;
}

static void batch_send(void) {
    struct sync_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYNC_APPLY;
    m.count = batch_count;
    m.bytes = batch_bytes;
    const struct owner* o = owner_of(owner_cell); /* NULL when it ended during the pull */
    int64_t             rc = o ? cell_msg_send(o->channel, &m, sizeof m, NULL, 0, 0) : SYS_E_CLOSED;
    if (account.enabled && rc < 0) {
        account.owner_closed = rc == SYS_E_CLOSED;
        account.failed = 1;
        return;
    }
    EXPECT(rc >= 0, "APPLY to the owner");
    waiting_ack = 1;
}

/* ---- Rounds (docs/kvr.md 3) ------------------------------------------------- */

static void hint(struct store* s, int repeat) {
    if (!repeat && memcmp(s->root, s->hinted, 32) == 0) {
        return;
    }
    memcpy(s->hinted, s->root, 32);
    send_id_frame(R_CHANGED, s->id, s->root);
}

static void turn_step(void);

/* The pull of stores[session_store] ends: committed when done, the root
 * read again, the store closed; through an owner, the snapshot closed and
 * the owner's commits to come as REVISION. */
static void pull_end(void) {
    struct store* s = &stores[session_store];
    uint64_t      frames = pull.io.frames_in;
    uint64_t      bytes = pull.io.bytes_in;
    int64_t       applied = kvts_pull_finish(&pull);
    pulling = 0;
    if (owner_path) {
        owner_path = 0;
        EXPECT(cell_kv_close(&skv) == 0, "the pulled snapshot closes");
        if (owner_applied < 0)
            applied = owner_applied;
        if (applied >= 0) {
            s->has_pulled = 1;
            memcpy(s->pulled, session_remote, 32);
            s->want = memcmp(s->remote, s->pulled, 32) != 0; /* a hint mid-session: again */
            SAY("replicator: pulled ");
            put_u64((uint64_t)applied);
            SAY(" entries of ");
            put_id(s->id);
            SAY(" through cell ");
            put_u64(owner_cell);
            SAY(", ");
            put_u64((uint64_t)owner_applied);
            SAY(" applied there, in ");
            put_u64(frames);
            SAY(" frames, ");
            put_u64(bytes);
            SAY(" bytes, ");
            put_us_since(session_t0);
            SAY(" from OPEN to the last ACK\n");
        } else {
            s->want = 1;
            SAY("replicator: a pull through cell ");
            put_u64(owner_cell);
            SAY(" ended in error ");
            put_u64((uint64_t)-applied);
            SAY("; kept for the next change\n");
        }
        turn_step();
        return;
    }
    if (applied >= 0) {
        int64_t generation = cell_commit(&session_handle, 1, 0);
        if (generation == SYS_E_INVALID) {
            EXPECT(cell_kv_close(&skv) == 0, "the retired pull closes");
            turn_step();
            return;
        }
        EXPECT(generation > 0, "the pull's commit");
        int64_t r = kv_begin_read(&skv, 0);
        EXPECT(r >= 0 && kvt_root_hash(&st, r, s->root) == 0, "the root after the pull");
        EXPECT(kv_end_read(&skv, r) == 0, "the reader ends");
        s->has_pulled = 1;
        memcpy(s->pulled, session_remote, 32);
        s->want = memcmp(s->remote, s->pulled, 32) != 0; /* a hint mid-session: again */
        SAY("replicator: pulled ");
        put_u64((uint64_t)applied);
        SAY(" entries of ");
        put_id(s->id);
        SAY(" in ");
        put_u64(frames);
        SAY(" frames, ");
        put_u64(bytes);
        SAY(" bytes, root ");
        put_hex(s->root, 8);
        SAY(", ");
        put_us_since(session_t0);
        SAY(" from OPEN to the commit\n");
    } else {
        SAY("replicator: a pull of ");
        put_id(s->id);
        SAY(" ended in error ");
        put_u64((uint64_t)-applied);
        SAY("; kept for the next change\n");
    }
    EXPECT(cell_kv_close(&skv) == 0, "the pulled store closes");
    turn_step();
}

static int temporary_storage_error(int64_t r) {
    return r == SYS_E_BUSY || r == SYS_E_FULL || r == KV_E_BUSY || r == KV_E_FULL;
}

/* One timer per pair. A temporary failure is retried by the side that
 * observed it; NONE alone cannot distinguish a busy peer from a bad tree. */
static void storage_retry_after_delay(enum retry_work work) {
    if (!account.storage_retry) {
        uint8_t tick = KVR_STORAGE_RETRY;
        send_bytes(&tick, sizeof tick);
    }
    if (account.storage_retry < work)
        account.storage_retry = work;
}

/* The pull of s cannot start: r from the store's open or the engine's
 * begin. A cell holding it now, or a pool with no unit, keeps it wanted for
 * the next change; a page that says a tree over a store that does not open
 * as one, or whose blocks fail to verify, leaves it alone, unwanted, until
 * its page changes, since nothing a program keeps in its own store ends
 * the replicator (docs/kvr.md 8, acceptance 7). The server's session ends
 * with an ERROR frame either way, and the turn goes on. */
static void pull_refused(struct store* s, int64_t r, const char* what) {
    uint8_t err[2] = { 0, 0 };
    send_frame(KVTS_ERROR, err, 2); /* the server ends its session */
    SAY("replicator: store ");
    put_id(s->id);
    if (r == SYS_E_BUSY || r == SYS_E_FULL || (account.enabled && temporary_storage_error(r))) {
        if (account.enabled)
            storage_retry_after_delay(RETRY_PULL);
        if (r == SYS_E_BUSY || r == KV_E_BUSY) {
            SAY(": a cell holds it now; kept for the next change\n");
        } else {
            SAY(": the pool has no unit for it now; kept for the next change\n");
        }
    } else {
        SAY(": ");
        put_str(what);
        SAY(" (");
        put_u64((uint64_t)-r);
        SAY("): left alone until its page changes\n");
        s->tree = 0;
        s->want = 0;
    }
    turn_step();
}

/* HAVE: the other side serves the store OPENed; pull it straight into the
 * store, which no live cell holds, or end the session when one does now. */
static void pull_start(void) {
    struct store* s = &stores[session_store];
    uint8_t       key[32];
    uint64_t      replica;
    cell_space_tree_key(s->id, key, &replica);
    memcpy(session_remote, s->remote, 32); /* a hint mid-session names a later root */
    if (owner_path) { /* collect mode over a snapshot; the leaves go to the owner */
        int64_t r = open_snapshot(s->id, &session_handle, &skv);
        if (r < 0) {
            pull_refused(s, r, "its snapshot does not open as a store");
            return;
        }
        kvt_attach(&st, &skv);
        r = kvts_pull_begin_collect(&pull, &st, 0, kvt_now_ms(cell_time()), replica);
        if (r < 0) {
            EXPECT(cell_kv_close(&skv) == 0, "the snapshot closes after a refused begin");
            pull_refused(s, r, "its tree does not begin");
            return;
        }
        batch_count = 0;
        batch_bytes = 0;
        owner_applied = 0;
        waiting_ack = 0;
        struct owner* o = owner_of(owner_cell); /* NULL when it ended since the OPEN */
        if (o != NULL && !o->hello) {
            owner_say_hello(o);
        }
        pulling = 1;
        flush_engine();
        return;
    }
    session_handle = cell_space_open(0, s->id);
    if (session_handle < 0) {
        pull_refused(s, session_handle, "the store was retired");
        return;
    }
    int64_t r = cell_kv_open(session_handle, &skv);
    if (r < 0) {
        EXPECT(cell_space_close(session_handle) == 0, "the handle closes after a refused open");
        pull_refused(s, r, "it does not open as a store");
        return;
    }
    kvt_attach(&st, &skv);
    r = kvts_pull_begin(&pull, &st, 0, kvt_now_ms(cell_time()), replica);
    if (r < 0) {
        EXPECT(cell_kv_close(&skv) == 0, "the store closes after a refused begin");
        pull_refused(s, r, "its tree does not begin");
        return;
    }
    pulling = 1;
    flush_engine();
}

/* The engine run on: bytes out, leaves into the batch in collect mode, and
 * the end, after the last batch's ACK on the owner path. */
static void pull_drain(void) {
    for (;;) { /* Bound: the frame's leaves */
        int64_t status = kvts_pull_status(&pull);
        if (account.enabled && status < 0) {
            account.failed = 1;
            return;
        }
        flush_engine();
        if (status == KVTS_LEAF) {
            if (account.stale_ack)
                return;             /* The previous Pair still owns the batch bytes. */
            if (!leaf_to_batch()) { /* no room: the batch goes first, the leaf waits */
                batch_send();
                return;
            }
            /* Resume validates the rest of this frame. Its status at the
             * top of the loop covers errors after a winning leaf too. */
            (void)kvts_pull_resume(&pull);
            continue;
        }
        if (status == KVTS_WORKING) {
            return;
        }
        if (owner_path && status == KVTS_DONE && batch_count != 0) {
            batch_send(); /* pull_end after its ACK */
            return;
        }
        pull_end();
        return;
    }
}

/* ACK from the owner: the batch is in; the leaf that waited, or the end. */
static void owner_message(uint32_t k, const struct sys_event* e) {
    struct sync_message m;
    EXPECT(e->size == sizeof m, "a message of the sync Channel");
    memcpy(&m, e->payload, sizeof m);
    EXPECT(
        m.kind == SYNC_ACK && waiting_ack && owner_path && k == owner_cell,
        "an ACK for the APPLY out");
    waiting_ack = 0;
    if (account.enabled && m.count) {
        account.full = 1;
        owner_applied = SYS_E_FULL; /* leave the remote root wanted */
    }
    if (m.applied < 0) {
        if (account.enabled) {
            if (m.applied != SYS_E_FULL && m.applied != KV_E_FULL) {
                account.failed = 1;
                return;
            }
            account.full = 1;
            storage_retry_after_delay(RETRY_PULL);
        }
        if (owner_applied >= 0)
            owner_applied = m.applied;
        SAY("replicator: cell ");
        put_u64(k);
        SAY(" refused a batch, error ");
        put_u64((uint64_t)-m.applied);
        SAY("\n");
    } else if (owner_applied >= 0) {
        owner_applied += m.applied;
    }
    batch_count = 0;
    batch_bytes = 0;
    /* The engine either holds the next leaf or has sent its final BYE. */
    pull_drain();
}

/* My turn: the next store wanted and not held is OPENed; none left: OVER. */
static void turn_step(void) {
    enum looked looked = LOOKED_NOWHERE;
    for (; turn_next < store_count; turn_next++) { /* Bound: the table */
        struct store* s = &stores[turn_next];
        if (!s->watch || !s->want || s->none || (!s->tree && !s->has_remote)) {
            continue; /* a space that is no tree pulls only what a hint names: it adopts */
        }
        int64_t holder = account.enabled ? 0 : store_holder(s, &looked);
        if (holder == -2 || (holder >= 0 && !s->tree)) {
            SAY("replicator: a cell holds ");
            put_id(s->id);
            SAY("; its pull waits for the next change\n");
            continue;
        }
        session_store = turn_next++;
        owner_path = holder >= 0;
        owner_cell = holder >= 0 ? (uint32_t)holder : 0;
        session_t0 = cell_ticks();
        send_id_frame(R_OPEN, s->id, NULL);
        return;
    }
    if (account.full) {
        SAY("replicator: selected owner full; catch-up pending\n");
        account.full = 0;
    }
    send_frame(R_OVER, NULL, 0);
    phase = leader ? THEIR_TURN : IDLE;
}

static void round_start(void) {
    round_wanted = 0;
    phase = MY_TURN;
    turn_next = 0;
    turn_step();
}

/* The leader starts a round for a change, nothing going on: a REVISION at
 * home, a hint from the other side, the first round after HELLO. Never
 * for a store kept from the round before alone, which a store that cannot
 * be pulled would turn into a round every few milliseconds; such a store
 * is tried again at the next change. */
static void round_maybe(void) {
    if (!leader || phase != IDLE || !heard_hello || !said_hello) {
        return;
    }
    if (round_wanted) {
        round_start();
    }
}

/* OPEN from the other side: serve the store from a snapshot, or NONE. */
static void serve_start(const uint64_t id[2]) {
    if (account.enabled && (!account.grant || memcmp(id, account.id, sizeof account.id))) {
        send_frame(R_NONE, NULL, 0);
        return;
    }
    struct store* s = store_by_id(id);
    if (s == NULL || !s->tree) {
        send_frame(R_NONE, NULL, 0);
        return;
    }
    int64_t opened = open_snapshot(id, &session_handle, &skv);
    if (opened < 0) { /* the page says a tree; the store does not open as one */
        SAY("replicator: store ");
        put_id(id);
        SAY(": its snapshot does not open as a store (");
        put_u64((uint64_t)-opened);
        SAY("); NONE\n");
        send_frame(R_NONE, NULL, 0);
        if (account.enabled && temporary_storage_error(opened))
            storage_retry_after_delay(RETRY_HINT);
        return;
    }
    kvt_attach(&st, &skv);
    int64_t r = kvts_serve_begin(&serve, &st, 0);
    if (r < 0) { /* the page says a tree; the tree does not begin (its meta entry, say) */
        EXPECT(cell_kv_close(&skv) == 0, "the snapshot closes after a refused serve");
        SAY("replicator: store ");
        put_id(id);
        SAY(": its tree does not begin (");
        put_u64((uint64_t)-r);
        SAY("); NONE\n");
        send_frame(R_NONE, NULL, 0);
        if (account.enabled && temporary_storage_error(r))
            storage_retry_after_delay(RETRY_HINT);
        return;
    }
    session_store = (uint32_t)(s - stores);
    serving = 1;
    account.served_pull = 0;
    send_frame(R_HAVE, NULL, 0);
}

static void serve_end(void) {
    uint64_t frames = serve.io.frames_out;
    uint64_t bytes = serve.io.bytes_out;
    int64_t  r = kvts_serve_end(&serve);
    serving = 0;
    EXPECT(cell_kv_close(&skv) == 0, "the served snapshot closes");
    SAY("replicator: served ");
    put_u64(frames);
    SAY(" frames, ");
    put_u64(bytes);
    SAY(" bytes");
    if (r < 0) {
        SAY(", the session ended in error ");
        put_u64((uint64_t)-r);
    }
    SAY("\n");
}

/* A bad paired conversation retires only its endpoint. */
static void bad_frame(const char* reason) {
    if (!account.enabled)
        fail(reason);
    account.failed = 1;
    SAY("replicator: ending Pair: ");
    put_str(reason);
    SAY("\n");
}

static void start_peer_rounds(void) {
    leader = memcmp(identity, peer_identity, 16) < 0;
    if (leader) {
        SAY("replicator: the lower identity: leading the rounds\n");
    } else {
        SAY("replicator: the higher identity: following\n");
    }
    for (uint32_t i = 0; i < store_count; i++) {
        stores[i].want = stores[i].tree; /* the first round pulls everything */
        stores[i].none = 0;
    }
    round_wanted = 1;
    round_maybe();
}

/* A frame of the replicator's own, outside the engine's sessions. */
static void replicator_frame(uint16_t type, const uint8_t* p, uint32_t len) {
    if (type == R_HELLO) {
        if (heard_hello || len != 18 || p[16] != (account.enabled ? KVR_PAIR_VERSION : KVR_VERSION)
            || p[17] || !memcmp(identity, p, 16)
            || (account.enabled && memcmp(peer_identity, p, 16)))
        {
            bad_frame("invalid HELLO identity or version");
            return;
        }
        if (!account.enabled)
            memcpy(peer_identity, p, 16);
        heard_hello = 1;
        /* The peer can speak first on a future account's pending endpoint. */
        if (!account.enabled || said_hello)
            start_peer_rounds();
        return;
    }
    if (!heard_hello || !said_hello) {
        bad_frame("a frame before HELLO");
        return;
    }
    if (type == R_CHANGED) {
        if (len != 48) {
            bad_frame("CHANGED size");
            return;
        }
        uint64_t id[2];
        memcpy(id, p, 16);
        struct store* s = store_by_id(id);
        if (s != NULL) {
            memcpy(s->remote, p + 16, 32);
            s->has_remote = 1;
            s->none = 0;
            s->want = !s->has_pulled || memcmp(s->remote, s->pulled, 32) != 0;
            round_wanted |=
                s->want || account.enabled; /* a selected follower may have gained capacity */
        }
        round_maybe();
    } else if (type == R_OPEN) {
        if (len != 16 || pulling || serving || phase != (leader ? THEIR_TURN : IDLE)) {
            bad_frame("OPEN out of turn or wrong size");
            return;
        }
        uint64_t id[2];
        memcpy(id, p, 16);
        serve_start(id);
    } else if (type == R_HAVE || type == R_NONE) {
        if (len || phase != MY_TURN || pulling || serving) {
            bad_frame("invalid answer to OPEN");
            return;
        }
        if (type == R_HAVE) {
            pull_start();
        } else {
            stores[session_store].none = 1;
            stores[session_store].want = 0;
            turn_step();
        }
    } else if (type == R_OVER) {
        if (len || pulling || serving || phase != (leader ? THEIR_TURN : IDLE)) {
            bad_frame("invalid OVER");
            return;
        }
        if (leader) {
            phase = IDLE;
            round_maybe();
        } else {
            round_start(); /* my turn */
        }
    } else if (type == R_ERROR) {
        bad_frame("the other side said ERROR");
    } else {
        bad_frame("unknown frame type");
    }
}

/* A whole frame from the stream: the engine's inside a session, ours outside. */
static void frame(const uint8_t* f, uint32_t size) {
    uint16_t type = (uint16_t)(f[4] | f[5] << 8);
    if (type >= 1 && type <= 8) {
        /* End on the next request/response boundary. A reply already in
         * flight still belongs to this session until that boundary. */
        if ((pulling || serving) && !stores[session_store].watch) {
            /* ROOT(SNAPSHOT) and the first LEAVES answer one PULL. Abort
             * on the LEAVES frame so it cannot escape into the next turn. */
            int closed = type == KVTS_BYE || type == KVTS_ERROR;
            if (pulling && type == KVTS_ROOT && size > KVTS_HEADER) {
                if (f[KVTS_HEADER] == KVTS_SNAPSHOT)
                    return;
                closed = f[KVTS_HEADER] == KVTS_REFUSED; /* the server already ended */
            }
            const uint8_t error[] = { 10, 0, 0, 0, KVTS_ERROR, 0, 0, 0, 0, 0 };
            if (!closed)
                send_frame(KVTS_ERROR, error + KVTS_HEADER, 2);
            if (pulling) {
                kvts_pull_in(&pull, error, sizeof error);
                pull_end();
            } else {
                kvts_serve_in(&serve, error, sizeof error);
                serve_end();
            }
            return;
        }
        if (pulling) {
            if (waiting_ack || kvts_pull_status(&pull) != KVTS_WORKING) {
                bad_frame("unexpected engine frame");
                return;
            }
            (void)kvts_pull_in(&pull, f, size);
            pull_drain();
        } else if (serving) {
            /* The requester can decline HAVE before sending its first PULL
             * when its local snapshot will not open (pull_refused). */
            if (account.enabled && !account.served_pull && type == KVTS_ERROR && f[KVTS_HEADER] == 0
                && f[KVTS_HEADER + 1] == 0)
            {
                serve_end();
                return;
            }
            if (account.enabled && type != KVTS_ERROR
                && (type == KVTS_PULL) == (account.served_pull != 0))
            {
                bad_frame("out-of-turn request to the server");
                return;
            }
            if (account.enabled && type == KVTS_PULL && size >= KVTS_HEADER + 12) {
                /* Raw KVTS can adopt the sender's tree. A selected peer must
                 * already have initialized root 0 with its logical store key. */
                const uint8_t no_key[8] = { 0 };
                if (f[KVTS_HEADER + 3] && !memcmp(f + KVTS_HEADER + 4, no_key, sizeof no_key)) {
                    bad_frame("an uninitialized paired puller");
                    return;
                }
            }
            account.served_pull = 1;
            if (kvts_serve_in(&serve, f, size) < 0 && account.enabled) {
                account.failed = 1;
                return;
            }
            flush_engine();
            if (kvts_serve_status(&serve) != KVTS_WORKING) {
                serve_end();
            }
        } else {
            bad_frame("an engine frame outside a session");
        }
        return;
    }
    replicator_frame(type, f + 8, size - 8);
}

/* Bytes from the other Garden, in whatever pieces: whole frames out of them. */
static void feed(const uint8_t* b, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) { /* Bound: n */
        EXPECT(in_len < sizeof in, "a frame within KVTS_FRAME_MAX");
        in[in_len++] = b[i];
        if (in_len < 4) {
            continue;
        }
        uint32_t size =
            (uint32_t)in[0] | (uint32_t)in[1] << 8 | (uint32_t)in[2] << 16 | (uint32_t)in[3] << 24;
        EXPECT(size >= 8 && size <= sizeof in, "a frame's size");
        if (in_len == size) {
            in_len = 0;
            frame(in, size);
        }
    }
}

/* ---- Events ---------------------------------------------------------------- */

static void boot_message(const struct sys_event* e) {
    struct sys_boot_message m;
    EXPECT(e->size == sizeof m, "a message on the boot endpoint that is init's");
    memcpy(&m, e->payload, sizeof m);
    switch (m.kind) {
        case SYS_BOOT_PEER:
            peer = (int64_t)e->caps[0];
            self_index = m.cell;
            break;
        case SYS_BOOT_INSTANCE: instance_ = (int64_t)e->caps[0]; break;
        case SYS_BOOT_OWNER:
            EXPECT(e->ncaps != 0, "an OWNER with its Channel");
            owner_add(m.cell, (int64_t)e->caps[0]);
            if (instance_ != 0) {
                scan(); /* its stores may be new */
            }
            for (uint32_t i = 0; i < store_count; i++) {
                round_wanted |= stores[i].want; /* a holder now: a kept store may pull through it */
            }
            round_maybe();
            return;
        case SYS_BOOT_EXITED: {
            SAY("replicator: cell ");
            put_u64(m.cell);
            SAY(" ended; its stores may be pulled now\n");
            struct owner* o = owner_of(m.cell); /* NULL: a cell that was no owner */
            if (o != NULL) {
                EXPECT(cell_cap_drop(o->channel) == 0, "the owner's Channel drops");
                memset(o, 0, sizeof *o);
            }
            if (instance_ != 0) {
                scan();
            }
            round_wanted = 1;
            round_maybe();
            return;
        }
        default: fail("a boot message the replicator does not expect");
    }
    if (peer != 0 && instance_ != 0 && !said_hello) {
        SAY("replicator: the peer port and the Instance are held\n");
        scan();
        uint8_t p[18];
        memcpy(p, identity, 16);
        p[16] = KVR_VERSION;
        p[17] = 0;
        send_frame(R_HELLO, p, sizeof p);
        said_hello = 1;
        round_maybe();
    }
}

/* 1 for a changed committed root, 0 for no change, or the mapping error. */
static int64_t refresh_watch(struct store* s) {
    int64_t old = s->watch; /* the new revision's meta page, the old watch kept if it fails */
    int64_t mapped = watch_map(s);
    if (mapped == SYS_E_INVALID) {
        EXPECT(cell_space_close(old) == 0, "the retired watch closes");
        memset(s, 0, sizeof *s);
        return mapped;
    }
    if (mapped < 0) {
        SAY("replicator: store ");
        put_id(s->id);
        SAY(": the watch cannot follow the revision now; the old one stays\n");
        return mapped;
    }
    EXPECT(cell_space_close(old) == 0, "the old watch closes"); /* its pending event with it */
    uint8_t root[32];
    if (!tree_root(s, root))
        return KV_E_FORMAT;
    if (memcmp(root, s->root, 32) == 0)
        return 0;
    if (!s->tree) {
        s->tree = 1;
        s->want = 1; /* never pulled */
        SAY("replicator: store ");
        put_id(s->id);
        SAY(" is a tree now\n");
    }
    memcpy(s->root, root, 32);
    return 1;
}

/* REVISION: a store committed; its root read again and, when it changed,
 * told to the other side. */
static void revision(const struct sys_event* e) {
    int64_t handle;
    memcpy(&handle, e->payload, 8);
    struct store* s = store_by_watch(handle);
    if (s == NULL) {
        return; /* a session's snapshot, or a space that is no store */
    }
    int64_t changed = refresh_watch(s);
    if (account.enabled && temporary_storage_error(changed))
        storage_retry_after_delay(RETRY_HINT);
    if (changed <= 0)
        return;
    if (heard_hello && said_hello) {
        hint(s, 0);
        round_wanted = 1; /* the other side wants its turn */
        round_maybe();
    }
}

static void drop_attachments(const struct sys_event* e) {
    for (uint32_t i = 0; i < e->ncaps; i++)
        EXPECT(cell_cap_drop((int64_t)e->caps[i]) == 0, "a discarded attachment drops");
}

static void pair_end(void) {
    if (pulling)
        kvts_pull_finish(&pull); /* collect mode owns only a reader */
    if (serving)
        kvts_serve_end(&serve);
    if (pulling || serving)
        EXPECT(cell_kv_close(&skv) == 0, "the abandoned session closes");
    if (stores[0].watch)
        EXPECT(cell_space_close(stores[0].watch) == 0, "the abandoned watch closes");
    if (peer)
        EXPECT(cell_cap_drop(peer) == 0, "the retired endpoint drops");
    memset(&stores[0], 0, sizeof stores[0]);
    store_count = 0;
    peer = 0;
    account.pair_account_generation = 0;
    /* The owner may not yet have copied the bytes. Its ACK still owns
     * this binding's batch, even if several more Pairs come and go. */
    account.stale_ack |= waiting_ack;
    waiting_ack = pulling = serving = owner_path = 0;
    batch_count = batch_bytes = 0;
    account.storage_retry = NO_RETRY;
    account.full = account.failed = 0;
    said_hello = heard_hello = leader = round_wanted = 0;
    phase = IDLE;
}

static void selection_end(void) {
    /* A later account's endpoint may already be waiting for its Select. */
    if (account.pair_account_generation <= account.generation)
        pair_end();
    if (owners[0].used)
        EXPECT(cell_cap_drop(owners[0].channel) == 0, "the old owner endpoint drops");
    memset(&owners[0], 0, sizeof owners[0]);
    if (account.grant)
        EXPECT(cell_cap_drop(account.grant) == 0, "the selection drops");
    if (batch_handle)
        EXPECT(cell_cap_drop(batch_handle) == 0, "the binding's batch drops");
    account.grant = batch_handle = 0;
    batch = NULL;
    account.stale_ack = account.owner_closed = 0;
}

static void pair_ready(void) {
    if (!peer || !account.grant || said_hello)
        return;
    if (account.pair_account_generation < account.generation) {
        pair_end(); /* Select advanced past a Pair that was waiting. */
        return;
    }
    if (account.pair_account_generation != account.generation)
        return;
    store_add(account.id);
    if (!stores[0].tree) {
        pair_end();
        return;
    }
    uint8_t hello[18];
    memcpy(hello, identity, 16);
    hello[16] = KVR_PAIR_VERSION;
    hello[17] = 0;
    send_frame(R_HELLO, hello, sizeof hello);
    said_hello = 1;
    if (heard_hello)
        start_peer_rounds();
}

/* The owner can signal quota relief; AP paces retries of physical pressure
 * on the current pair. A fresh pair already starts its own first round. */
static void retry_round(enum retry_work work) {
    struct store* s = &stores[0];
    if (!s->watch)
        return;
    int64_t changed = refresh_watch(s);
    if (temporary_storage_error(changed))
        storage_retry_after_delay(work);
    if (changed < 0 || !s->tree || !said_hello || !heard_hello)
        return;
    if (work == RETRY_PULL) {
        s->want = 1;
        s->none = 0;
    }
    /* Either side may have cached NONE while this snapshot was busy. */
    hint(s, 1);
    if (leader) {
        round_wanted = 1;
        round_maybe();
    }
}

static void local_message(const struct sys_event* e) {
    struct kvr_control h;
    if (e->size < sizeof h)
        goto reject;
    memcpy(&h, e->payload, sizeof h);
    if (h.reserved || !h.generation)
        goto reject;
    if ((int64_t)e->endpoint == account.selection) {
        if (h.kind == KVR_RETRY && e->size == sizeof h && !e->ncaps) {
            if (account.grant && h.generation == account.generation)
                retry_round(RETRY_PULL);
            return;
        }
        struct kvr_select m;
        if (h.kind != KVR_SELECT || e->size != sizeof m || e->ncaps != 2
            || h.generation < account.generation)
            goto reject;
        memcpy(&m, e->payload, sizeof m);
        if (h.generation == account.generation && memcmp(m.id, account.id, sizeof m.id))
            goto reject;
        if (account.grant)
            selection_end();
        account.generation = h.generation;
        memcpy(account.id, m.id, sizeof account.id);
        /* Keep only attenuated authority, even if the owner supplied more. */
        account.grant = cell_cap_clone(
            (int64_t)e->caps[0], SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE);
        cell_cap_drop((int64_t)e->caps[0]);
        if (account.grant < 0) {
            account.grant = 0;
            cell_cap_drop((int64_t)e->caps[1]);
            selection_end();
            return;
        }
        owner_add(0, (int64_t)e->caps[1]);
        /* Counted receive reports an owner exit even between rounds. */
        if (hcall(SYS_OP_MSG_RECV, e->caps[1], 1, 0, 0, 0, 0) < 0) {
            selection_end();
            return;
        }
    } else if (h.kind == KVR_END && e->size == sizeof h && !e->ncaps) {
        if (h.generation == account.pair)
            pair_end();
        return;
    } else {
        struct kvr_pair m;
        uint8_t         zero[16] = { 0 };
        if (h.kind != KVR_PAIR || e->size != sizeof m || e->ncaps != 1
            || h.generation <= account.pair)
            goto reject;
        memcpy(&m, e->payload, sizeof m);
        if (!account.selection || !m.account_generation
            || m.account_generation < account.generation)
            goto reject;
        pair_end();
        account.pair = h.generation;
        if (!memcmp(m.local, m.remote, 16) || !memcmp(m.local, zero, 16)
            || !memcmp(m.remote, zero, 16))
            goto reject;
        peer = (int64_t)e->caps[0];
        account.pair_account_generation = m.account_generation;
        memcpy(identity, m.local, sizeof identity);
        memcpy(peer_identity, m.remote, sizeof peer_identity);
        if (hcall(SYS_OP_MSG_RECV, peer, 1, 0, 0, 0, 0) < 0) {
            pair_end();
            return;
        }
    }
    pair_ready();
    return;
reject:
    drop_attachments(e);
}

static void paired_frame(const struct sys_event* e) {
    uint32_t n = e->size;
    if (!e->ncaps && n == 1 && e->payload[0] == KVR_STORAGE_RETRY
        && account.storage_retry != NO_RETRY)
    {
        enum retry_work work = account.storage_retry;
        account.storage_retry = NO_RETRY;
        retry_round(work);
        return;
    }
    if (e->ncaps) {
        if (e->size != sizeof n || e->ncaps != 1)
            goto invalid;
        memcpy(&n, e->payload, sizeof n);
        if (n <= SYS_MSG_MAX || n > sizeof in)
            goto invalid;
        if (!frame_copy((int64_t)e->caps[0], in, n, SYS_RIGHT_READ))
            goto invalid;
    } else {
        memcpy(in, e->payload, n);
    }
    uint32_t size;
    if (n < KVTS_HEADER)
        goto invalid;
    memcpy(&size, in, sizeof size);
    uint16_t type = in[4] | (uint16_t)in[5] << 8;
    uint16_t flags = in[6] | (uint16_t)in[7] << 8;
    if ((type == KVTS_BYE && n != KVTS_HEADER) || (type == KVTS_ERROR && n != KVTS_HEADER + 2))
        goto invalid;
    if (size != n
        || (flags && (flags != KVTS_MORE || (type != KVTS_LEAVES && type != KVTS_MEMBERS))))
        goto invalid;
    drop_attachments(e);
    frame(in, n);
    return;
invalid:
    drop_attachments(e);
    bad_frame("invalid paired frame");
}

static void account_event(const struct sys_event* e) {
    int64_t endpoint = (int64_t)e->endpoint;
    if (e->kind == SYS_EVENT_CLOSED) {
        if (endpoint && (endpoint == owners[0].channel || endpoint == account.selection))
            selection_end();
        if (endpoint
            && (endpoint == peer || endpoint == account.control || endpoint == account.selection))
            pair_end();
        if (endpoint && (endpoint == account.control || endpoint == account.selection)) {
            cell_cap_drop(endpoint);
            if (endpoint == account.control)
                account.control = 0;
            else
                account.selection = 0;
        }
    } else if (e->kind == SYS_EVENT_MESSAGE) {
        if (endpoint && (endpoint == account.control || endpoint == account.selection)) {
            cell_msg_recv(endpoint, 1);
            local_message(e);
        } else if (endpoint == peer && peer) {
            cell_msg_recv(endpoint, 1);
            paired_frame(e);
        } else if (owners[0].used && endpoint == owners[0].channel) {
            struct sync_message ack;
            cell_msg_recv(endpoint, 1);
            if (e->size == sizeof ack)
                memcpy(&ack, e->payload, sizeof ack);
            if (e->size != sizeof ack || e->ncaps || ack.kind != SYNC_ACK
                || (!waiting_ack && !account.stale_ack))
            {
                drop_attachments(e);
                selection_end();
            } else if (account.stale_ack) {
                account.stale_ack = 0;
                if (pulling && kvts_pull_status(&pull) == KVTS_LEAF)
                    pull_drain(); /* new leaves now have the batch to themselves */
            } else {
                owner_message(0, e);
            }
        } else {
            drop_attachments(e); /* delivered before the endpoint retired */
        }
    } else if (e->kind == SYS_EVENT_REVISION) {
        revision(e);
    }
    if (account.owner_closed)
        selection_end();
    else if (account.failed)
        pair_end();
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    EXPECT(boot_cap != 0, "a boot endpoint: run with replicator=<this cell>");
    memcpy(identity, boot->identity, 16);
    SAY("replicator: identity ");
    put_hex(identity, 8);
    SAY("\n");
    for (;;) { /* Bound: the run */
        const struct sys_event* e = cell_event_wait();
        if (account.enabled) {
            account_event(e);
            if (!account.selection && !account.control)
                return;
        } else if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == boot_cap) {
            if (!e->size && e->ncaps == 2 && !peer && !instance_) {
                account.enabled = 1;
                account.selection = (int64_t)e->caps[0];
                account.control = (int64_t)e->caps[1];
                cell_msg_recv(account.selection, 1);
                cell_msg_recv(account.control, 1);
            } else {
                boot_message(e);
            }
        } else if (e->kind == SYS_EVENT_MESSAGE && peer != 0 && (int64_t)e->endpoint == peer) {
            feed(e->payload, e->size);
        } else if (e->kind == SYS_EVENT_REVISION) {
            revision(e);
        } else if (e->kind == SYS_EVENT_MESSAGE) {
            uint32_t i = 0;
            while (i < KVR_OWNERS_MAX
                   && (!owners[i].used || (int64_t)e->endpoint != owners[i].channel))
            {
                i++;
            }
            EXPECT(i < KVR_OWNERS_MAX, "a message on an endpoint the replicator does not hold");
            owner_message(owners[i].cell, e);
        }
        cell_event_done();
    }
}
