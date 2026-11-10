/* apps/init: the cell first=<cell> names (docs/source.md 8). sv gives it
 * every root capability on its boot endpoint, the Display, the Input to
 * read and to write, the System, the ports' Channels and the GPU ring,
 * then the role words of the line and the line's other images, and it
 * does the wiring with ordinary ops: it starts the replicator, the
 * compositor, the gateway, the GPU's cell, the peer cell and then the rest, each in the slot of its
 * place on the line, and moves to each what its role needs; under a compositor the rest are its
 * clients, under a replicator every cell is an owner. Then it hears every cell's end from sv and
 * tells the compositor, the gateway and the replicator, and serves the gateway's requests
 * (cell/init.h): stops, halts, and the image cache of docs/source.md 9,
 * kept in init's default store (docs/store.md, "The image cache"), with
 * its pushes, starts by hash, pins, listing and collection. It exits when
 * every cell it started has ended and there is no gateway, with the first
 * nonzero code it heard; a role cell that ends badly ends the run. A
 * message goes on a Channel only after the end that receives it has moved
 * to its cell, and init is counted with no credit on every end it makes
 * for others: it never takes their messages. An EXITED names the cell by
 * slot and incarnation, so that one that comes after the slot was reused
 * is not taken for the new cell's; a START that gets a slot whose last
 * cell init has not heard end yet is wired once it has. While wiring the
 * line a failure ends the run, as sv's did; while serving the gateway,
 * every failure is the request's answer, with what was made undone.
 *   ./run.sh compositor=0 _build/apps/compositor.bin _build/apps/rects.bin
 * appends this image and first=2 to the line. */
#include "cell/cell.h"
#include "cell/init.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define NONE   (-1)

struct image {
    int      present;
    int64_t  mem; /* the Memory object holding it, READ */
    uint64_t size;
    char     path[SYS_BOOT_PATH_MAX];
};

static int64_t      boot_cap;
static struct image images[SYS_CELLS_MAX];
static uint32_t     image_count;
static int64_t      images_wanted = -1; /* from WORDS */
static char         words[SYS_BOOT_PATH_MAX];
static int64_t      display, input_read, input_write, system_, agent, peer;
static int64_t      gpu, gpu_ring; /* the GPU port's Channel and the ring (docs/m7.md 3) */
static int64_t      compositor = NONE, gateway = NONE, replicator = NONE, peer_cell = NONE;
static int64_t      gpu_cell = NONE;
#define ROLES 5 /* compositor, gateway, peer, replicator, gpu */
static int64_t  to_compositor, to_gateway, to_replicator; /* init's ends, SEND */
static int64_t  requests;                                 /* init's end of INIT, SEND and RECV */
static int64_t  tree, tree_read;
static int64_t  client_boot[SYS_CELLS_MAX]; /* a boot client's end, until it starts */
static uint8_t  live[SYS_CELLS_MAX];
static uint32_t incarnation[SYS_CELLS_MAX]; /* of the live cell init started there */
static uint8_t  client[SYS_CELLS_MAX];

static uint32_t latest[SYS_CELLS_MAX]; /* the latest cell init started there, live or pending */

/* A START that landed in a slot whose latest cell init has not heard end
 * yet: that EXITED is queued behind the request, so the new cell is wired
 * and told once it has been handled. A chain of them in one slot is wired
 * in the order the starts were made, each waiting for the one before. */
#define PENDING_MAX 8
struct pending {
    int      used;
    uint32_t slot;
    uint32_t incarnation; /* its own cell's */
    uint32_t waits;       /* the incarnation whose EXITED it waits for */
    uint32_t flags;
    uint32_t object; /* 1 + the image object it was started from (below) */
    int64_t  e0;     /* the compositor's end of a client's Channel, or 0 */
    int64_t  o1;     /* the replicator's end of an owner's Channel, or 0 */
    char     name[SYS_BOOT_PATH_MAX];
};
static struct pending pending[PENDING_MAX];
static uint32_t       live_count;
static int64_t        first_code;

static void put_u64(uint64_t v) {
    char     out[20];
    uint64_t i = sizeof out;
    do {
        out[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(out + i, sizeof out - i);
}

static uint64_t length(const char* s, uint64_t max) {
    uint64_t n = 0;
    while (n < max && s[n] != 0) {
        n++;
    }
    return n;
}

static void put_str(const char* s) {
    cell_write(s, length(s, SYS_BOOT_PATH_MAX));
}

static void fail(const char* what) {
    SAY("init: FAILED: ");
    put_str(what);
    SAY("\n");
    cell_exit(1);
}

static void say_cell(int64_t cell, const char* what) {
    SAY("init: cell ");
    put_u64((uint64_t)cell);
    SAY(" ");
    put_str(what);
    SAY("\n");
}

static void drop(int64_t handle) {
    if (handle != 0 && cell_cap_drop(handle) != 0) {
        fail("CAP_DROP");
    }
}

/* A boot message of kind on endpoint, with the capability when it is not 0,
 * which moves when the send succeeds: 0, a seq, or the send's error. */
static int64_t tell(
    int64_t endpoint, uint32_t kind, int64_t cell, uint32_t flags, const char* path, int64_t cap) {
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = kind;
    m.cell = (uint32_t)cell;
    m.flags = flags;
    if (path != NULL) {
        memcpy(m.path, path, length(path, sizeof m.path - 1));
    }
    return cell_msg_send(endpoint, &m, sizeof m, cap == 0 ? NULL : &cap, cap == 0 ? 0 : 1, 0);
}

static void tell_or_fail(
    int64_t endpoint, uint32_t kind, int64_t cell, uint32_t flags, const char* path, int64_t cap) {
    if (tell(endpoint, kind, cell, flags, path, cap) < 0) {
        fail("a boot message to a cell init wires");
    }
}

/* Init never takes on this end: counted there, with no credit. */
static int64_t uncounted(int64_t endpoint) {
    return hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)endpoint, 0, 0, 0, 0, 0);
}

/* A Channel between two other cells: both ends SEND and RECV, neither
 * taken from while init holds it. 0, or the error with nothing held. */
static int64_t pair(int64_t* e0, int64_t* e1) {
    int64_t b;
    int64_t a = cell_channel_create(
        SYS_CHANNEL_DEPTH, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_RECV, &b);
    *e0 = *e1 = 0;
    if (a < 0) {
        return a;
    }
    int64_t r = uncounted(a);
    if (r == 0) {
        r = uncounted(b);
    }
    if (r < 0) {
        drop(a);
        drop(b);
        return r;
    }
    *e0 = a;
    *e1 = b;
    return 0;
}

static void pair_or_fail(int64_t* e0, int64_t* e1) {
    if (pair(e0, e1) < 0) {
        fail("CHANNEL_CREATE");
    }
}

/* A cell's boot Channel: init's end SEND only, so that what the cell sends
 * on it is refused, as on an end sv keeps; the cell's in *child. At boot. */
static int64_t boot_channel(int64_t* child) {
    int64_t mine = cell_channel_create(
        SYS_CHANNEL_DEPTH, SYS_RIGHT_SEND, SYS_RIGHT_SEND | SYS_RIGHT_RECV, child);
    if (mine < 0) {
        fail("CHANNEL_CREATE");
    }
    return mine;
}

/* CELL_START of an image in slot (or SYS_CELL_ANY), boot and sync moved
 * on success: the index and *inc the cell's incarnation, or sv's error. */
static int64_t cell_start(
    uint64_t    slot,
    uint32_t    flags,
    int64_t     mem,
    uint64_t    size,
    const char* name,
    int64_t     boot,
    int64_t     sync,
    uint32_t*   inc) {
    struct sys_cell_start a;
    memset(&a, 0, sizeof a);
    a.image = (uint64_t)mem;
    a.size = size;
    a.boot = (uint64_t)boot;
    a.sync = (uint64_t)sync;
    a.flags = flags;
    a.slot = slot;
    memcpy(a.name, name, length(name, sizeof a.name - 1));
    int64_t r = hcall(SYS_OP_CELL_START, (uint64_t)system_, (uint64_t)&a, 0, 0, 0, 0);
    *inc = (uint32_t)a.incarnation;
    return r;
}

/* A started cell wired: CLIENT to the compositor with e0 (0 when the
 * compositor heard of it before it started), OWNER to the replicator with
 * o1, and the cell in init's table. The index, or the error of what could
 * not be sent, the cell then stopped and its EXITED handled as any. */
static int64_t finish(
    int64_t k, uint32_t flags, uint32_t inc, int64_t e0, int64_t o1, const char* name) {
    int     is_client = (flags & SYS_CELL_CLIENT) != 0;
    int64_t r = 0;
    if (e0 != 0) {
        r = to_compositor == 0
              ? SYS_E_CLOSED
              : tell(to_compositor, SYS_BOOT_CLIENT, k, 0, name, e0);
        if (r >= 0) {
            e0 = 0; /* moved */
        }
    }
    if (r >= 0 && o1 != 0 && to_replicator != 0) {
        r = tell(to_replicator, SYS_BOOT_OWNER, k, 0, name, o1);
        if (r >= 0) {
            o1 = 0;
        }
    }
    live[k] = 1;
    incarnation[k] = inc;
    client[k] = is_client && e0 == 0; /* the compositor knows it: it hears GONE */
    live_count++;
    drop(e0);
    drop(o1); /* not sent, or no replicator left to send it to */
    if (r < 0) {
        (void)hcall(SYS_OP_CELL_STOP, (uint64_t)system_, (uint64_t)k, 0, 0, 0, 0);
        return r;
    }
    if (is_client) {
        say_cell(k, "is a client of the compositor");
    }
    return k;
}

/* An image of the line in its slot, at boot, an owner under a replicator. */
static void start_image(int64_t k, uint32_t flags, int64_t boot) {
    int64_t o0 = 0;
    int64_t o1 = 0;
    if (to_replicator != 0) {
        pair_or_fail(&o0, &o1);
    }
    uint32_t inc;
    if (cell_start(
            (uint64_t)k, flags, images[k].mem, images[k].size, images[k].path, boot, o0, &inc)
        != k)
    {
        fail("CELL_START of an image of the line");
    }
    latest[k] = inc;
    if (finish(k, flags, inc, 0, o1, images[k].path) != k) {
        fail("an image of the line could not be wired");
    }
}

/* ---- The boot messages ------------------------------------------------- */

static void boot_message(const struct sys_event* e, struct sys_boot_message* m) {
    if (e->size != sizeof *m) {
        fail("a message on the boot endpoint that is not sv's: run with first=<this cell>");
    }
    memcpy(m, e->payload, sizeof *m);
    int64_t cap = e->ncaps == 0 ? 0 : (int64_t)e->caps[0];
    switch (m->kind) {
        case SYS_BOOT_DISPLAY: display = cap; return;
        case SYS_BOOT_INPUT:
            if ((m->flags & SYS_BOOT_INPUT_WRITE) != 0) {
                input_write = cap;
            } else {
                input_read = cap;
            }
            return;
        case SYS_BOOT_SYSTEM:   system_ = cap; return;
        case SYS_BOOT_AGENT:    agent = cap; return;
        case SYS_BOOT_PEER:     peer = cap; return;
        case SYS_BOOT_GPU_RING: gpu_ring = cap; return;
        case SYS_BOOT_GPU:      gpu = cap; return;
        case SYS_BOOT_WORDS:
            memcpy(words, m->path, sizeof words);
            words[sizeof words - 1] = 0;
            images_wanted = m->code;
            return;
        case SYS_BOOT_IMAGE:
            if (m->cell >= SYS_CELLS_MAX || cap == 0 || images[m->cell].present) {
                fail("an IMAGE message");
            }
            images[m->cell].present = 1;
            images[m->cell].mem = cap;
            images[m->cell].size = (uint64_t)m->code;
            memcpy(images[m->cell].path, m->path, sizeof m->path);
            images[m->cell].path[SYS_BOOT_PATH_MAX - 1] = 0;
            image_count++;
            return;
        case SYS_BOOT_EXITED: return; /* the caller's */
        default:              fail("a boot message init does not expect");
    }
}

/* The number after key= in the words, or NONE. */
static int64_t role(const char* key) {
    uint64_t klen = length(key, 32);
    for (uint64_t i = 0; words[i] != 0; i++) {
        if ((i != 0 && words[i - 1] != ' ') || memcmp(words + i, key, klen) != 0) {
            continue;
        }
        int64_t  v = 0;
        uint64_t j = i + klen;
        for (; words[j] >= '0' && words[j] <= '9'; j++) {
            v = v * 10 + (words[j] - '0');
        }
        if (j == i + klen || v >= SYS_CELLS_MAX || !images[v].present) {
            SAY("init: ");
            put_str(key);
            SAY(" names no image of the line\n");
            cell_exit(1);
        }
        return v;
    }
    return NONE;
}

static void roles(void) {
    compositor = role("compositor=");
    gateway = role("gateway=");
    peer_cell = role("peer=");
    replicator = role("replicator=");
    gpu_cell = role("gpu=");
    int64_t r[ROLES] = { compositor, gateway, peer_cell, replicator, gpu_cell };
    for (uint32_t i = 0; i < ROLES; i++) {
        for (uint32_t j = i + 1; j < ROLES; j++) {
            if (r[i] != NONE && r[i] == r[j]) {
                fail("one cell named for two roles");
            }
        }
    }
    if (peer_cell != NONE && replicator != NONE) {
        fail("peer= and replicator=: one peer port");
    }
    if ((gateway != NONE && agent == 0) || ((peer_cell != NONE || replicator != NONE) && peer == 0)
        || (gpu_cell != NONE && (gpu == 0 || gpu_ring == 0)))
    {
        fail("a role without its port");
    }
}

/* The names the system cells run under: init's own, from INSPECT while it
 * is the only cell, and the role cells' images'. A label names a heap and
 * a default store, and theirs hold what the system runs on, init's the
 * image cache itself: a START under one of them is refused (system_label). */
#define SYSTEM_NAMES (1 + ROLES)
static char                    system_names[SYSTEM_NAMES][SYS_BOOT_PATH_MAX];
static struct sys_inspect_cell inspect_cells[SYS_CELLS_MAX];

static void system_labels(void) {
    int64_t n = hcall(
        SYS_OP_INSPECT,
        (uint64_t)system_,
        (uint64_t)inspect_cells,
        sizeof inspect_cells,
        SYS_INSPECT_CELLS,
        0,
        0);
    if (n != 1) { /* init alone runs */
        fail("INSPECT of the cells at boot");
    }
    memcpy(system_names[0], inspect_cells[0].name, sizeof inspect_cells[0].name);
    int64_t r[ROLES] = { compositor, gateway, peer_cell, replicator, gpu_cell };
    for (uint32_t i = 0; i < ROLES; i++) {
        if (r[i] != NONE) {
            memcpy(system_names[1 + i], images[r[i]].path, SYS_BOOT_PATH_MAX);
        }
    }
}

/* Init's name as INSPECT gives it fills its field when the name is that
 * long or longer: init cannot see the rest, so a label that begins with
 * those bytes is refused. Every other name is whole, and compared exactly. */
static int system_label(const char* name) {
    uint64_t n = length(name, SYS_BOOT_PATH_MAX);
    uint64_t seen = sizeof inspect_cells[0].name - 1;
    if (length(system_names[0], SYS_BOOT_PATH_MAX) == seen && n >= seen
        && memcmp(system_names[0], name, seen) == 0)
    {
        return 1;
    }
    for (uint32_t i = 0; i < SYSTEM_NAMES; i++) {
        if (system_names[i][0] != 0 && length(system_names[i], SYS_BOOT_PATH_MAX) == n
            && memcmp(system_names[i], name, n) == 0)
        {
            return 1;
        }
    }
    return 0;
}

/* Every message sv queued before init ran: the root capabilities, the
 * words, and as many images as the words say. */
static void read_boot(void) {
    while (images_wanted < 0 || image_count < (uint64_t)images_wanted || system_ == 0) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap) {
            struct sys_boot_message m;
            boot_message(e, &m);
            if (m.kind == SYS_BOOT_EXITED) {
                fail("an EXITED message before init started a cell");
            }
        } else if (e->kind != SYS_EVENT_INPUT) { /* the Input's records, until it moves */
            fail("an event init does not expect at boot");
        }
        cell_event_done();
    }
    SAY("init: ");
    put_u64(image_count);
    SAY(" images; the words: ");
    put_str(words);
    SAY("\n");
}

/* ---- The wiring -------------------------------------------------------- */

static void start_replicator(void) {
    int64_t child;
    int64_t mine = boot_channel(&child);
    start_image(replicator, SYS_CELL_REPLICATOR, child);
    tell_or_fail(mine, SYS_BOOT_PEER, replicator, 0, NULL, peer);
    tell_or_fail(
        mine, SYS_BOOT_SYSTEM, replicator, 0, NULL, cell_cap_clone(system_, SYS_RIGHT_READ));
    peer = 0;
    to_replicator = mine; /* from here every cell started is an owner */
    say_cell(replicator, "is the replicator: the peer port and the System");
}

/* Is k an image without a role? */
static int plain(int64_t k) {
    return images[k].present && k != compositor && k != gateway && k != peer_cell && k != replicator
        && k != gpu_cell;
}

/* The compositor, and every plain image as its client: the CLIENT
 * messages before the clients start, so that it knows them all at once. */
static void start_compositor(void) {
    int64_t child;
    to_compositor = boot_channel(&child);
    start_image(compositor, 0, child);
    tell_or_fail(
        to_compositor,
        SYS_BOOT_DISPLAY,
        compositor,
        gateway != NONE ? SYS_BOOT_DISPLAY_STAY : 0,
        NULL,
        display);
    tell_or_fail(to_compositor, SYS_BOOT_INPUT, compositor, 0, NULL, input_read);
    if (tree != 0) {
        tell_or_fail(to_compositor, SYS_BOOT_TREE, compositor, 0, NULL, tree);
    }
    display = input_read = tree = 0;
    say_cell(compositor, "is the compositor: the Display and the Input");
    for (int64_t k = 0; k < SYS_CELLS_MAX; k++) {
        if (plain(k)) {
            int64_t e0;
            pair_or_fail(&e0, &client_boot[k]);
            tell_or_fail(to_compositor, SYS_BOOT_CLIENT, k, 0, images[k].path, e0);
        }
    }
}

static void start_gateway(void) {
    int64_t child;
    to_gateway = boot_channel(&child);
    start_image(gateway, 0, child);
    int64_t theirs;
    requests = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV,
        &theirs);
    if (requests < 0) {
        fail("CHANNEL_CREATE");
    }
    /* AGENT last: the port's queued bytes reach the gateway right after
     * it, and by then the gateway holds everything it serves them with. */
    tell_or_fail(
        to_gateway, SYS_BOOT_SYSTEM, gateway, 0, NULL, cell_cap_clone(system_, SYS_RIGHT_READ));
    tell_or_fail(to_gateway, SYS_BOOT_INPUT, gateway, SYS_BOOT_INPUT_WRITE, NULL, input_write);
    if (tree_read != 0) {
        tell_or_fail(to_gateway, SYS_BOOT_TREE, gateway, 0, NULL, tree_read);
    }
    tell_or_fail(to_gateway, SYS_BOOT_INIT, gateway, 0, NULL, theirs);
    tell_or_fail(to_gateway, SYS_BOOT_AGENT, gateway, 0, NULL, agent);
    agent = input_write = tree_read = 0;
    say_cell(gateway, "is the gateway: the agent port, the System and the Input");
}

/* The GPU's cell (docs/m7.md 3, 4): the ring first, then the port's
 * Channel, after which vzrun's knock may arrive. */
static void start_gpu(void) {
    int64_t child;
    int64_t mine = boot_channel(&child);
    start_image(gpu_cell, 0, child);
    tell_or_fail(mine, SYS_BOOT_GPU_RING, gpu_cell, 0, NULL, gpu_ring);
    tell_or_fail(mine, SYS_BOOT_GPU, gpu_cell, 0, NULL, gpu);
    gpu = gpu_ring = 0;
    (void)mine; /* kept: its drop would close the cell's boot endpoint, an event it would have to
                   take */
    say_cell(gpu_cell, "holds the GPU: the ring and the GPU port");
}

static void wire(void) {
    if (compositor != NONE && gateway != NONE) {
        tree = cell_mem_create(SYS_TREE_SIZE);
        tree_read = tree < 0 ? -1 : cell_cap_clone(tree, SYS_RIGHT_READ);
        if (tree_read < 0) {
            fail("the tree object");
        }
        SAY("init: the tree object: the compositor writes it, the gateway reads it\n");
    }
    if (replicator != NONE) {
        start_replicator();
    }
    if (compositor != NONE) {
        start_compositor();
    }
    if (gateway != NONE) {
        start_gateway();
    }
    if (gpu_cell != NONE) {
        start_gpu();
    }
    if (peer_cell != NONE) {
        start_image(peer_cell, 0, peer);
        peer = 0;
        say_cell(peer_cell, "holds the peer Channel: the other Garden, through the peer port");
    }
    /* The boot Channel of docs/m1.md 2.1: without a compositor, images 0
     * and 1, when neither has a role, each hold one end as their boot
     * endpoint, as sv gave them in the bare form. */
    if (compositor == NONE && plain(0) && plain(1)) {
        pair_or_fail(&client_boot[0], &client_boot[1]);
        SAY("init: boot channel: cell 0 holds endpoint 0, cell 1 holds endpoint 1\n");
    }
    for (int64_t k = 0; k < SYS_CELLS_MAX; k++) {
        if (plain(k)) {
            start_image(k, to_compositor != 0 ? SYS_CELL_CLIENT : 0, client_boot[k]);
            client_boot[k] = 0;
        }
    }
    /* What no role took: nobody holds the Display or reads the Input. */
    drop(display);
    drop(input_read);
    drop(input_write);
    drop(agent);
    drop(peer);
    drop(gpu);
    drop(gpu_ring);
    display = input_read = input_write = agent = peer = gpu = gpu_ring = 0;
}

/* ---- The image cache (docs/source.md 9) -------------------------------- */

/* Init's default store, root 0, a plain map, so that the replicator leaves
 * it alone (docs/kvr.md 3). Its keys and values are docs/store.md, "The
 * image cache": 'i' and an image's SHA-256 to a struct image_entry and
 * the image's bytes; 'p' and a name to a pinned hash. Committed at a COLLECT
 * and a HALT only (cache_commit). */
struct image_entry {
    uint32_t version; /* ENTRY_VERSION */
    uint32_t flags;   /* 0 */
    uint64_t size;    /* the image's bytes, which follow */
};
#define ENTRY_VERSION 1
#define IMAGE_KEY     (1 + SHA256_SIZE)
_Static_assert(sizeof(struct image_entry) == 16, "an entry's header is 16 bytes");
_Static_assert(
    INIT_IMAGE_MAX == KV_VALUE_MAX - sizeof(struct image_entry), "an entry fits a value");
_Static_assert(INIT_IMAGE_MAX <= INIT_TRANSFER_SIZE, "an image fits the transfer object");

/* The cache's cap: 64 MiB of the store in use, about 500 images of today's
 * size, well under the 512 MiB a store may grow to, since a store is mapped
 * whole. It bounds the writes that add, a push and a pin (room): with this
 * many blocks in use, init collects, which compacts, when something may
 * have become garbage since the last collection, and refuses the write
 * when the store is still at the cap. A delete, an unpin or the drop of a
 * corrupt entry, is never refused by the cap: it needs a page, the store
 * may grow to 256 blocks, and it is what makes room. A write takes at most
 * one block more (docs/kv.md 3, room), and the store may grow past the cap
 * for a compaction's copy, so a compaction always has room. */
#define IMAGE_CACHE_BLOCKS 32
/* Pins, which only PIN and UNPIN write: the images the person keeps, with
 * room for the roots of S3; the collection's roots, held in RAM. */
#define PINS_MAX 64
/* The image objects: a pool of Memory objects of INIT_TRANSFER_SIZE, so
 * that the largest image fits any, made at their first use and reused,
 * since Memory objects are not freed in a run (docs/m6.md decision 5). sv
 * copies an image out of its object when the cell starts and keeps naming
 * the object for the cell's life, because a SPAWN copies from it again, and
 * gives a spawned cell its parent's object, which the spawned cell may
 * outlive. So an object is never refilled while a cell may name it: one a
 * live or waiting cell init started was started from, which init counts
 * exactly; or one from a label of which a live spawned cell may descend,
 * a spawned cell's name being its parent's, '#' and the entry; and once an
 * object's labels overflow its list, one while any spawned cell lives
 * (object_free). The name does not say which start under a label a
 * spawned cell descends from, so one that outlives its parent holds every
 * object that label was started from until it ends: a parent has to hand
 * its Cell capability away for that, since a spawned cell ends with the
 * cell that holds it. */
#define OBJECTS_MAX   16
#define OBJECT_LABELS 4 /* labels an object remembers; past them, overflow */
/* A bound on any walk of the store: an entry takes 64 bytes of a leaf at
 * least, its node's header, its slot and a key of 33 bytes or a short one. */
#define ENTRIES_MAX ((uint64_t)KV_PAGES_MAX * (KV_PAGE_SIZE / 64))

struct object {
    uint8_t  hash[SHA256_SIZE]; /* the image it holds, when filled */
    int64_t  mem;               /* READ and WRITE, mapped at bytes */
    uint8_t* bytes;
    uint64_t size;     /* the image's bytes; 0 for an object not filled */
    uint64_t last_use; /* the start that last took it */
    uint32_t labels;   /* names init started cells under from it since it was filled */
    uint32_t overflow; /* more than OBJECT_LABELS of them */
    char     label[OBJECT_LABELS][SYS_BOOT_PATH_MAX];
};
static struct object objects[OBJECTS_MAX];
static uint32_t      object_count;        /* made so far */
static uint64_t      starts;              /* the clock of last_use */
static uint8_t       from[SYS_CELLS_MAX]; /* 1 + the object a live cell was started from, or 0 */

struct pin {
    uint8_t  hash[SHA256_SIZE];
    uint32_t len;
    char     name[INIT_PIN_NAME_MAX + 8];
};
static struct pin pins[PINS_MAX]; /* the store's, as pins_load last read them */
static uint32_t   pin_count;

static const uint8_t* transfer;                /* the gateway's object, READ, from the first PUSH */
static uint8_t*       listing;                 /* init's object for IMAGES, mapped with WRITE */
static int64_t        listing_clone;           /* its READ clone, until a reply carries it */
static uint8_t image_copy[INIT_TRANSFER_SIZE]; /* a PUSH's bytes, out of the gateway's reach */

static void image_key(uint8_t key[IMAGE_KEY], const uint8_t hash[SHA256_SIZE]) {
    key[0] = 'i';
    memcpy(key + 1, hash, SHA256_SIZE);
}

/* Durability. A push, a pin and an unpin change the store in memory and
 * set dirty; nothing on the load path commits, since a start after a
 * commit meets sv's flush of the store under its one lock, which made a
 * load several times slower. The store's space is committed, without SYNC,
 * at two points only: at the end of a COLLECT (a push at the cap runs
 * one), and at a HALT when dirty, before sv is asked to halt. The cache is derived from images that
 * exist elsewhere, so a crash or a killed VM losing what was pushed or
 * pinned since the last halt or collection costs a push again; S3 commits
 * with SYNC where a root is staged, the first thing that must not be lost. */
static int dirty;
/* Something may have become garbage since the last collection: a push that
 * stored, a pin moved or removed, a cell init started from the cache that
 * ended, a pin or a push refused after its collection kept an entry that
 * nothing else names (request). Set at boot, since the last run's changes
 * are unknown; room collects only while it is set. */
static int garbage = 1;
/* The hash the request being served is about, a root for a collection it
 * runs (rooted): a PIN's, a PUSH's. NULL between requests. */
static const uint8_t* held;

static int64_t cache_commit(void) {
    int64_t handle = cell_store_handle();
    int64_t g = cell_commit(&handle, 1, 0);
    if (g >= 0) {
        dirty = 0;
    }
    return g < 0 ? g : 0;
}

/* A change made in memory, committed later (above). */
static int64_t changed(void) {
    dirty = 1;
    return 0;
}

/* Before init's own end, a halt or an exit: the cache committed if dirty. */
static void commit_if_dirty(void) {
    if (dirty && cache_commit() < 0) {
        SAY("init: the image cache's commit at the end failed: its changes are lost\n");
    }
}

static _Noreturn void leave(int64_t code) {
    commit_if_dirty();
    cell_exit(code);
}

/* The store's errors as the gateway's: KV_E_FULL is the cache full. */
static int64_t store_error(int64_t r) {
    return r == KV_E_FULL ? SYS_E_FULL : r;
}

/* An entry's value: its image's size, or KV_E_CORRUPT when the header is
 * not this version's or the bytes are not its size. */
static int64_t entry_size(const uint8_t* value, int64_t len) {
    struct image_entry h;
    if (len < (int64_t)sizeof h) {
        return KV_E_CORRUPT;
    }
    memcpy(&h, value, sizeof h);
    if (h.version != ENTRY_VERSION || h.flags != 0 || h.size == 0
        || h.size != (uint64_t)len - sizeof h)
    {
        return KV_E_CORRUPT;
    }
    return (int64_t)h.size;
}

/* Every pin into pins[], in transaction txn: 0, or SYS_E_FULL for more
 * than PINS_MAX, which the requests never make. A value that is not a
 * hash is not a pin. */
static int64_t pins_load(struct kv* s, int64_t txn) {
    struct kv_cursor c;
    uint8_t          p = 'p';
    pin_count = 0;
    int64_t r = kv_seek(s, txn, &c, &p, 1);
    for (uint64_t turn = 0; r == 0 && turn < ENTRIES_MAX; turn++) {
        if (c.key[0] != 'p') {
            break;
        }
        if (c.key_len >= 2 && c.key_len <= 1 + INIT_PIN_NAME_MAX && c.value_len == SHA256_SIZE) {
            if (pin_count == PINS_MAX) {
                return SYS_E_FULL;
            }
            struct pin* q = &pins[pin_count++];
            memset(q, 0, sizeof *q);
            memcpy(q->hash, c.value, SHA256_SIZE);
            q->len = c.key_len - 1;
            memcpy(q->name, c.key + 1, q->len);
        }
        r = kv_next(s, &c);
    }
    return r == 0 || r == KV_E_NOTFOUND ? 0 : r;
}

static int64_t pins_read(struct kv* s) {
    int64_t t = kv_begin_read(s, 0);
    if (t < 0) {
        return t;
    }
    int64_t r = pins_load(s, t);
    (void)kv_end_read(s, t);
    return r;
}

/* The pin name among pins[], or -1. */
static int64_t pin_find(const char* name, uint32_t len) {
    for (uint32_t i = 0; i < pin_count; i++) {
        if (pins[i].len == len && memcmp(pins[i].name, name, len) == 0) {
            return i;
        }
    }
    return -1;
}

static int64_t collect(void);

/* Whether the store has the cap's blocks in use. */
static int cache_full(const struct kv* s) {
    struct kv_stat st;
    kv_stat(s, &st);
    return st.blocks - st.free_blocks >= IMAGE_CACHE_BLOCKS;
}

/* Room under the cap for a write that adds: 0, or SYS_E_FULL at the cap
 * when nothing became garbage since the last collection or a collection
 * leaves the store there, or the collection's error. A collection leaves
 * pins[] as the store has them. */
static int64_t room(void) {
    struct kv* s = cell_store();
    if (!cache_full(s)) {
        return 0;
    }
    int64_t r = garbage ? collect() : SYS_E_FULL;
    return r < 0 ? r : cache_full(s) ? SYS_E_FULL : 0;
}

/* One put (value not NULL), after room, or delete of key, which the cap
 * never refuses, in its own transaction: 0, KV_E_NOTFOUND for a delete of
 * nothing, or the error with the store as it was. */
static int64_t cache_write(
    const uint8_t* key, uint32_t key_len, const uint8_t* value, uint32_t len) {
    int64_t r = value != NULL ? room() : 0;
    if (r < 0) {
        return r;
    }
    struct kv* s = cell_store();
    int64_t    w = kv_begin_write(s, 0);
    if (w < 0) {
        return w;
    }
    r = value != NULL ? kv_put(s, w, key, key_len, value, len) : kv_del(s, w, key, key_len);
    if (r < 0) {
        (void)kv_abort(s, w);
        return store_error(r);
    }
    r = kv_commit(s, w);
    return r < 0 ? r : changed();
}

/* name, len bytes, pinned to hash in memory: 0, with nothing written when
 * the pin names hash already, or the error with the store as it was. */
static int64_t pin_put(const char* name, uint32_t len, const uint8_t hash[SHA256_SIZE]) {
    int64_t r = pins_read(cell_store());
    if (r < 0) {
        return r;
    }
    int64_t i = pin_find(name, len);
    if (i >= 0 && memcmp(pins[i].hash, hash, SHA256_SIZE) == 0) {
        return 0;
    }
    if (i < 0 && pin_count == PINS_MAX) {
        return SYS_E_FULL;
    }
    uint8_t key[1 + INIT_PIN_NAME_MAX];
    key[0] = 'p';
    memcpy(key + 1, name, len);
    r = cache_write(key, 1 + len, hash, SHA256_SIZE);
    garbage |= r == 0 && i >= 0; /* the old hash may be no root now */
    return r;
}

/* The pin name deleted: 0, INIT_E_NOIMAGE for no such pin, or the error. */
static int64_t pin_del(const char* name, uint32_t len) {
    uint8_t key[1 + INIT_PIN_NAME_MAX];
    key[0] = 'p';
    memcpy(key + 1, name, len);
    int64_t r = cache_write(key, 1 + len, NULL, 0);
    garbage |= r == 0;
    return r == KV_E_NOTFOUND ? INIT_E_NOIMAGE : r;
}

/* How many live or waiting cells init started from object o: counted
 * from the tables they are in, so that a cell's EXITED, a failed start and
 * a refused park each lower it by leaving them. */
static uint32_t object_users(uint32_t o) {
    uint32_t n = 0;
    for (uint32_t k = 0; k < SYS_CELLS_MAX; k++) {
        n += live[k] && from[k] == o + 1;
    }
    for (uint32_t i = 0; i < PENDING_MAX; i++) {
        n += pending[i].used && pending[i].object == o + 1;
    }
    return n;
}

/* How many live or waiting cells init started from the image hash. */
static uint32_t cells_running(const uint8_t hash[SHA256_SIZE]) {
    for (uint32_t o = 0; o < object_count; o++) {
        if (objects[o].size != 0 && memcmp(objects[o].hash, hash, SHA256_SIZE) == 0) {
            return object_users(o);
        }
    }
    return 0;
}

static uint32_t pins_naming(const uint8_t hash[SHA256_SIZE]) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < pin_count; i++) {
        n += memcmp(pins[i].hash, hash, SHA256_SIZE) == 0;
    }
    return n;
}

/* The collection's roots: a pin's hash, a running cell's, or the hash the
 * request that runs the collection is about. */
static int rooted(const uint8_t hash[SHA256_SIZE]) {
    return pins_naming(hash) != 0 || cells_running(hash) != 0
        || (held != NULL && memcmp(held, hash, SHA256_SIZE) == 0);
}

/* Every 'i' entry whose hash is no root deleted, in one transaction: the
 * count, or the error with the store as it was. An entry whose key is not
 * a hash's, or that is not a valid entry of this version, is deleted
 * whatever names it (docs/store.md, "The image cache"). */
static int64_t sweep(struct kv* s) {
    int64_t w = kv_begin_write(s, 0);
    if (w < 0) {
        return w;
    }
    uint8_t          at[KV_KEY_MAX + 1] = { 'i' };
    uint32_t         at_len = 1;
    int64_t          deleted = 0;
    int64_t          r = 0;
    struct kv_cursor c;
    uint64_t         turn = 0;
    for (; turn < ENTRIES_MAX; turn++) { /* each turn passes or deletes one entry */
        if (kv_seek(s, w, &c, at, at_len) != 0 || c.key[0] != 'i') {
            break;
        }
        uint32_t n = c.key_len;
        if (n == IMAGE_KEY && entry_size(c.value, c.value_len) > 0 && rooted(c.key + 1)) {
            memcpy(at, c.key, n);
            at[n] = 0; /* the least key after it */
            at_len = n + 1;
            continue;
        }
        memcpy(at, c.key, n);
        at_len = n;
        r = kv_del(s, w, at, n);
        if (r < 0) {
            (void)kv_abort(s, w);
            return store_error(r);
        }
        deleted++;
    }
    if (turn == ENTRIES_MAX) {
        fail("a sweep past ENTRIES_MAX");
    }
    r = kv_commit(s, w);
    return r < 0 ? r : deleted;
}

/* COLLECT: mark (the pins and the running cells), sweep, compact, commit.
 * The count deleted, or the first error; deletions made stay, since what
 * they deleted was garbage. */
static int collected_held; /* a collection ran inside the request being served, keeping held */

static int64_t collect(void) {
    struct kv* s = cell_store();
    int64_t    r = pins_read(s);
    int64_t    deleted = r < 0 ? r : sweep(s);
    if (deleted < 0) {
        return deleted;
    }
    r = kv_compact(s);
    int64_t c = cache_commit();
    if (r >= 0 && c >= 0) {
        garbage = 0;
    }
    collected_held |= held != NULL;
    return r < 0 ? store_error(r) : c < 0 ? c : deleted;
}

/* Whether the store holds key as a valid entry of this version whose
 * bytes are bytes, size of them: 1, 0, or an error. */
static int64_t cache_holds(
    struct kv* s, const uint8_t key[IMAGE_KEY], const uint8_t* bytes, uint64_t size) {
    int64_t t = kv_begin_read(s, 0);
    if (t < 0) {
        return t;
    }
    const uint8_t* value;
    int64_t        n = kv_get(s, t, key, IMAGE_KEY, &value);
    int64_t        r = n == KV_E_NOTFOUND ? 0 : n;
    if (n >= 0) {
        r = entry_size(value, n) == (int64_t)size
         && memcmp(value + sizeof(struct image_entry), bytes, size) == 0;
    }
    (void)kv_end_read(s, t);
    return r;
}

/* Whether the store holds an entry under hash's key, whatever it holds:
 * 1, or 0, an error included, since the one caller only asks whether a
 * collection could free something. */
static int cache_keyed(const uint8_t hash[SHA256_SIZE]) {
    struct kv* s = cell_store();
    uint8_t    key[IMAGE_KEY];
    image_key(key, hash);
    int64_t t = kv_begin_read(s, 0);
    if (t < 0) {
        return 0;
    }
    const uint8_t* value;
    int64_t        n = kv_get(s, t, key, IMAGE_KEY, &value);
    (void)kv_end_read(s, t);
    return n >= 0;
}

/* PUSH: the bytes in the gateway's object copied out of its reach, hashed
 * and put in memory unless the cache holds them, byte for byte, under
 * their hash; an entry under the hash that is anything else is replaced,
 * so a push repairs. 0 stored, 1 held, or the error, the hash in hash. */
static int64_t push(const struct init_request* q, uint8_t hash[SHA256_SIZE]) {
    if (transfer == NULL || q->size == 0 || q->size > INIT_TRANSFER_SIZE) {
        return SYS_E_INVALID;
    }
    if (q->size > INIT_IMAGE_MAX) {
        return INIT_E_TOOBIG;
    }
    memcpy(image_copy, transfer, q->size);
    sha256(image_copy, q->size, hash);
    uint8_t    key[IMAGE_KEY];
    struct kv* s = cell_store();
    image_key(key, hash);
    int64_t r = cache_holds(s, key, image_copy, q->size);
    if (r != 0) {
        return r;
    }
    held = hash; /* until the request ends: not the collection's to delete */
    r = room();
    int64_t w = r < 0 ? r : kv_begin_write(s, 0);
    if (w < 0) {
        return w;
    }
    struct image_entry h = { .version = ENTRY_VERSION, .flags = 0, .size = q->size };
    r = kv_put2(s, w, key, IMAGE_KEY, (const uint8_t*)&h, sizeof h, image_copy, (uint32_t)q->size);
    if (r < 0) {
        (void)kv_abort(s, w);
        return store_error(r);
    }
    r = kv_commit(s, w);
    garbage |= r >= 0; /* unpinned, it is garbage once nothing runs it */
    return r < 0 ? r : changed();
}

/* The gateway's object, the first PUSH's capability: kept when it maps
 * whole and READ only, else dropped. */
static void adopt_transfer(int64_t cap) {
    struct sys_mem_info info;
    const uint8_t*      p = cell_mem_map(cap, &info);
    if (p == NULL || info.size < INIT_TRANSFER_SIZE || (info.rights & SYS_RIGHT_WRITE) != 0) {
        SAY("init: the gateway's transfer object is not READ and whole, refused\n");
        drop(cap);
        return;
    }
    transfer = p;
}

/* A new object for the pool: its index, or the error. */
static int64_t object_make(void) {
    int64_t  m = cell_mem_create(INIT_TRANSFER_SIZE);
    uint8_t* bytes = m < 0 ? NULL : cell_mem_map(m, NULL);
    if (bytes == NULL) {
        drop(m > 0 ? m : 0);
        return m < 0 ? m : SYS_E_FULL; /* the map's window spent */
    }
    objects[object_count].mem = m;
    objects[object_count].bytes = bytes;
    return object_count++;
}

/* Whether a live cell's name, n bytes as INSPECT gives it, may be label
 * or a cell spawned from it: label, or label, '#' and more. A name that
 * fills INSPECT's field may be longer than it shows, so one the label
 * begins with, or that begins with the label, counts. */
static int name_of_label(const char* n, uint64_t len, const char* label) {
    uint64_t l = length(label, SYS_BOOT_PATH_MAX);
    int      cut = len == sizeof inspect_cells[0].name - 1;
    if (l > len) {
        return cut && memcmp(n, label, len) == 0;
    }
    return memcmp(n, label, l) == 0 && (len == l || n[l] == '#' || cut);
}

/* Whether a live cell's name, n bytes as INSPECT gives it, may be a
 * spawned cell's: it has a '#', which no label has (start_prepare), or it
 * fills INSPECT's field and may have one past what it shows. */
static int spawned_name(const char* n, uint64_t len) {
    if (len == sizeof inspect_cells[0].name - 1) {
        return 1;
    }
    for (uint64_t i = 0; i < len; i++) { /* Bound: the name */
        if (n[i] == '#') {
            return 1;
        }
    }
    return 0;
}

/* Whether object o may be refilled. The cells init started are counted
 * exactly, by object_users: no live or waiting one was started from it. A
 * spawned cell init never hears of, and it runs from its parent's object
 * and may outlive the parent, so those are found by name among the count
 * live cells in inspect_cells: none runs under a name spawned from one of
 * o's labels; with its labels overflowed, none runs at all. Only spawned
 * cells are matched by name: a cell init started under a label says
 * nothing of the other objects that label was ever started from, and
 * matching it kept every build of an app that stays from being refilled. */
static int object_free(uint32_t o, int64_t count) {
    const struct object* b = &objects[o];
    if (object_users(o) != 0) {
        return 0;
    }
    for (int64_t i = 0; i < count; i++) { /* Bound: the slots */
        const struct sys_inspect_cell* c = &inspect_cells[i];
        uint64_t                       len = length(c->name, sizeof c->name);
        if (c->state == SYS_CELL_STATE_FREE || c->state == SYS_CELL_STATE_DONE
            || !spawned_name(c->name, len))
        {
            continue;
        }
        if (b->overflow) {
            return 0;
        }
        for (uint32_t j = 0; j < b->labels; j++) {
            if (name_of_label(c->name, len, b->label[j])) {
                return 0;
            }
        }
    }
    return 1;
}

/* label recorded as one object o started a cell under. */
static void object_label(uint32_t o, const char* label) {
    struct object* b = &objects[o];
    uint64_t       n = length(label, SYS_BOOT_PATH_MAX);
    for (uint32_t j = 0; j < b->labels; j++) {
        if (length(b->label[j], SYS_BOOT_PATH_MAX) == n && memcmp(b->label[j], label, n) == 0) {
            return;
        }
    }
    if (b->labels == OBJECT_LABELS) {
        b->overflow = 1;
        return;
    }
    memset(b->label[b->labels], 0, SYS_BOOT_PATH_MAX);
    memcpy(b->label[b->labels++], label, n);
}

/* An object for a new image: a free one (object_free), preferring one
 * never filled, then a new one while the pool has room, then the one whose
 * last use is oldest; its labels forgotten. Its index, or SYS_E_FULL when
 * every object may be named by a cell, or the error. */
static int64_t object_take(void) {
    int64_t count = hcall(
        SYS_OP_INSPECT,
        (uint64_t)system_,
        (uint64_t)inspect_cells,
        sizeof inspect_cells,
        SYS_INSPECT_CELLS,
        0,
        0);
    if (count < 0) {
        return count;
    }
    int64_t o = -1;
    int64_t best = -1;
    for (uint32_t i = 0; o < 0 && i < object_count; i++) {
        if (!object_free(i, count)) {
            continue;
        }
        if (objects[i].size == 0) {
            o = i;
        } else if (best < 0 || objects[i].last_use < objects[best].last_use) {
            best = i;
        }
    }
    if (o < 0 && object_count < OBJECTS_MAX) {
        int64_t m = object_make();
        if (m < 0) {
            return m;
        }
        o = m;
    }
    if (o < 0) {
        o = best;
    }
    if (o < 0) {
        return SYS_E_FULL; /* every object may be named by a cell */
    }
    objects[o].labels = objects[o].overflow = 0;
    return o;
}

/* The entry under hash deleted, after a start found it is not what its key
 * names; the pins stay, since a pin may name a hash the cache does not hold. */
static void entry_drop(const uint8_t hash[SHA256_SIZE]) {
    uint8_t key[IMAGE_KEY];
    image_key(key, hash);
    int64_t r = cache_write(key, IMAGE_KEY, NULL, 0);
    if (r < 0 && r != KV_E_NOTFOUND) {
        SAY("init: a corrupt image entry could not be deleted\n");
    }
    garbage |= r >= 0; /* its pages are a compaction's to free */
}

/* The object holding the cached image hash: one that holds it already, or
 * one taken and filled from the entry, whose bytes are hashed: what runs is
 * named by its hash, whoever wrote the store. Its index, or INIT_E_NOIMAGE
 * when the cache does not hold the hash, KV_E_CORRUPT for an entry that is
 * not this version's or not the image its key names (deleted), SYS_E_FULL,
 * or the error. */
static int64_t object_for(const uint8_t hash[SHA256_SIZE]) {
    struct kv*     s = cell_store();
    uint8_t        key[IMAGE_KEY];
    const uint8_t* value;
    image_key(key, hash);
    int64_t t = kv_begin_read(s, 0);
    if (t < 0) {
        return t;
    }
    int64_t n = kv_get(s, t, key, IMAGE_KEY, &value);
    int64_t size = n == KV_E_NOTFOUND ? INIT_E_NOIMAGE : n < 0 ? n : entry_size(value, n);
    int64_t o = -1;
    for (uint32_t i = 0; size > 0 && o < 0 && i < object_count; i++) {
        if (objects[i].size != 0 && memcmp(objects[i].hash, hash, SHA256_SIZE) == 0) {
            o = i; /* filled from bytes that hashed to it */
        }
    }
    int fill = size > 0 && o < 0;
    if (fill) {
        o = object_take();
    }
    if (fill && o >= 0) {
        memcpy(objects[o].bytes, value + sizeof(struct image_entry), (uint64_t)size);
        objects[o].size = 0; /* until the bytes are known to be the hash's */
    }
    (void)kv_end_read(s, t);
    if (size < 0 || o < 0) {
        if (size == KV_E_CORRUPT) {
            entry_drop(hash);
        }
        return size < 0 ? size : o;
    }
    if (fill) {
        uint8_t got[SHA256_SIZE];
        sha256(objects[o].bytes, (uint64_t)size, got);
        if (memcmp(got, hash, SHA256_SIZE) != 0) {
            entry_drop(hash);
            return KV_E_CORRUPT;
        }
        memcpy(objects[o].hash, hash, SHA256_SIZE);
        objects[o].size = (uint64_t)size;
    }
    objects[o].last_use = ++starts;
    return o;
}

/* The listing into init's object, made at the first IMAGES with its READ
 * clone for the reply: the count of images, or SYS_E_FULL when they do not
 * fit, or the error. An entry that is not this version's is not listed. */
static int64_t list_images(struct kv* s, int64_t t, uint64_t* at) {
    struct kv_cursor c;
    uint8_t          i = 'i';
    int64_t          n = 0;
    int64_t          r = kv_seek(s, t, &c, &i, 1);
    for (uint64_t turn = 0; r == 0 && turn < ENTRIES_MAX; turn++) {
        if (c.key[0] != 'i') {
            break;
        }
        int64_t size = entry_size(c.value, c.value_len);
        if (c.key_len == IMAGE_KEY && size > 0) {
            struct init_image m = { .size = (uint64_t)size };
            memcpy(m.hash, c.key + 1, SHA256_SIZE);
            m.pins = pins_naming(m.hash);
            m.cells = cells_running(m.hash);
            if (*at + sizeof m + pin_count * sizeof(struct init_pin) > INIT_TRANSFER_SIZE) {
                return SYS_E_FULL;
            }
            memcpy(listing + *at, &m, sizeof m);
            *at += sizeof m;
            n++;
        }
        r = kv_next(s, &c);
    }
    return r == 0 || r == KV_E_NOTFOUND ? n : r;
}

static int64_t images_request(void) {
    if (listing == NULL) {
        int64_t m = cell_mem_create(INIT_TRANSFER_SIZE);
        int64_t clone = m < 0 ? m : cell_cap_clone(m, SYS_RIGHT_READ);
        listing = clone < 0 ? NULL : cell_mem_map(m, NULL);
        if (listing == NULL) {
            drop(m > 0 ? m : 0);
            drop(clone > 0 ? clone : 0);
            return m < 0 ? m : clone < 0 ? clone : SYS_E_FULL;
        }
        listing_clone = clone;
    }
    struct kv* s = cell_store();
    int64_t    t = kv_begin_read(s, 0);
    if (t < 0) {
        return t;
    }
    uint64_t at = sizeof(struct init_list);
    int64_t  r = pins_load(s, t);
    int64_t  n = r < 0 ? r : list_images(s, t, &at);
    (void)kv_end_read(s, t);
    if (n < 0) {
        return n;
    }
    for (uint32_t i = 0; i < pin_count; i++) { /* room checked by list_images */
        struct init_pin p;
        memset(&p, 0, sizeof p);
        memcpy(p.hash, pins[i].hash, SHA256_SIZE);
        memcpy(p.name, pins[i].name, pins[i].len);
        memcpy(listing + at, &p, sizeof p);
        at += sizeof p;
    }
    struct init_list l = { .images = (uint32_t)n, .pins = pin_count };
    memcpy(listing, &l, sizeof l);
    return n;
}

/* PIN and UNPIN: the name checked, 1 to INIT_PIN_NAME_MAX bytes. */
static int64_t pin_request(const struct init_request* q) {
    uint64_t n = length(q->name, sizeof q->name);
    if (n == 0 || n > INIT_PIN_NAME_MAX) {
        return SYS_E_INVALID;
    }
    return q->kind == INIT_PIN
             ? pin_put(q->name, (uint32_t)n, q->hash)
             : pin_del(q->name, (uint32_t)n);
}

/* ---- Running ----------------------------------------------------------- */

/* The reply to a request of the gateway's, with the listing's READ clone
 * on the first IMAGES that succeeds. A gateway that ended hears none. */
static void reply(uint32_t kind, int64_t result, const uint8_t* hash) {
    struct init_reply r;
    memset(&r, 0, sizeof r);
    r.kind = kind;
    r.result = result;
    if (hash != NULL) {
        memcpy(r.hash, hash, SHA256_SIZE);
    }
    int carry = kind == INIT_IMAGES && result >= 0 && listing_clone != 0;
    if (requests == 0) {
        return;
    }
    if (cell_msg_send(requests, &r, sizeof r, carry ? &listing_clone : NULL, carry ? 1 : 0, 0) < 0)
    {
        SAY("init: a reply to the gateway dropped\n");
    } else if (carry) {
        listing_clone = 0; /* moved */
    }
}

/* A send at run time that may fail without ending init: it says so. */
static void tell_or_say(
    int64_t endpoint, uint32_t kind, int64_t cell, const struct sys_boot_message* m) {
    int64_t r = m != NULL ? cell_msg_send(endpoint, m, sizeof *m, NULL, 0, 0)
                          : tell(endpoint, kind, cell, 0, NULL, 0);
    if (r < 0) {
        SAY("init: a message to the ");
        put_str(
            endpoint == to_compositor ? "compositor"
            : endpoint == to_gateway
                ? "gateway"
                : "replicator");
        SAY(" dropped\n");
    }
}

/* A role cell ended: badly, and the run ends; else its role is gone. */
static void role_ended(int64_t k, int64_t code) {
    if (code < 0) {
        say_cell(
            k,
            k == compositor ? "was the compositor: it ended badly, and the run ends"
            : k == gateway  ? "was the gateway: it ended badly, and the run ends"
                            : "was the replicator: it ended badly, and the run ends");
        leave(1);
    }
    if (k == compositor) {
        drop(to_compositor);
        to_compositor = 0;
        compositor = NONE;
    } else if (k == gateway) {
        drop(to_gateway);
        drop(requests);
        to_gateway = requests = 0;
        gateway = NONE;
    } else {
        drop(to_replicator);
        to_replicator = 0;
        replicator = NONE;
    }
}

/* A started cell wired (finish) and marked as started from object o: the
 * index, or the error, the cell then stopped. */
static int64_t finish_start(
    int64_t k, uint32_t flags, uint32_t inc, int64_t e0, int64_t o1, const char* name, uint32_t o) {
    int64_t r = finish(k, flags, inc, e0, o1, name); /* in init's table either way */
    from[k] = (uint8_t)(o + 1);
    return r;
}

/* A cell ended. The agent hears of every end; one of a cell in init's
 * table (its slot and incarnation) also means GONE to the compositor for
 * a client and EXITED to the replicator, as sv told them before init; then
 * a start that waited for this slot is wired and answered. */
static void exited(const struct sys_boot_message* m) {
    int64_t k = m->cell;
    if (k >= SYS_CELLS_MAX) {
        fail("an EXITED message for no cell");
    }
    int ours = live[k] && m->incarnation == incarnation[k];
    if (to_gateway != 0 && !(ours && k == gateway)) {
        tell_or_say(to_gateway, 0, k, m);
    }
    if (!ours) {
        return; /* a cell init did not start, or one whose slot was reused */
    }
    live[k] = 0;
    garbage |= from[k] != 0; /* its image may be no root now */
    from[k] = 0;
    live_count--;
    if (m->code != 0 && first_code == 0) {
        first_code = m->code < 0 ? 1 : m->code;
    }
    if (client[k] && to_compositor != 0) {
        tell_or_say(to_compositor, SYS_BOOT_GONE, k, NULL);
    }
    client[k] = 0;
    if (to_replicator != 0 && k != replicator) {
        tell_or_say(to_replicator, 0, k, m);
    }
    if (k == compositor || k == gateway || k == replicator) {
        role_ended(k, m->code);
    }
    for (uint32_t i = 0; i < PENDING_MAX; i++) { /* the start that waited for this cell */
        struct pending* p = &pending[i];
        if (p->used && p->slot == k && p->waits == m->incarnation) {
            p->used = 0;
            reply(
                INIT_START,
                finish_start(k, p->flags, p->incarnation, p->e0, p->o1, p->name, p->object - 1),
                NULL);
            return; /* one waits for each incarnation */
        }
    }
}

/* Is a cell of slot k in init's table, live or waiting to be wired? */
static int slot_busy(int64_t k) {
    if (live[k]) {
        return 1;
    }
    for (uint32_t i = 0; i < PENDING_MAX; i++) {
        if (pending[i].used && pending[i].slot == k) {
            return 1;
        }
    }
    return 0;
}

/* The start in slot r of object o parked behind the latest cell there: 0,
 * or with the table full the cell stopped, what was made dropped, and
 * SYS_E_FULL. */
static int64_t park(
    int64_t r, uint32_t flags, uint32_t inc, int64_t e0, int64_t o1, const char* name, uint32_t o) {
    for (uint32_t i = 0; i < PENDING_MAX; i++) {
        struct pending* p = &pending[i];
        if (!p->used) {
            p->used = 1;
            p->slot = (uint32_t)r;
            p->incarnation = inc;
            p->waits = latest[r];
            p->flags = flags;
            p->object = o + 1;
            p->e0 = e0;
            p->o1 = o1;
            memset(p->name, 0, sizeof p->name);
            memcpy(p->name, name, length(name, sizeof p->name - 1));
            latest[r] = inc;
            return 0;
        }
    }
    (void)hcall(SYS_OP_CELL_STOP, (uint64_t)system_, (uint64_t)r, 0, 0, 0, 0);
    drop(e0);
    drop(o1);
    return SYS_E_FULL;
}

/* START's checks before anything is made, then its image object: its
 * index, or the refusal. A label with '#' is refused, so that a cell
 * spawned from a label is told by its name (object_free); a system cell's
 * label is refused, since its heap and store are the system's. A start
 * pins nothing: a running cell roots its image, and pins are the person's. */
static int64_t start_prepare(const struct init_request* q) {
    uint64_t n = length(q->name, sizeof q->name);
    int      hash_sign = 0;
    for (uint64_t i = 0; i < n; i++) {
        hash_sign |= q->name[i] == '#';
    }
    if (n == 0 || n >= SYS_BOOT_PATH_MAX || (q->flags & ~(uint32_t)SYS_CELL_CLIENT) != 0
        || hash_sign || system_label(q->name))
    {
        return SYS_E_INVALID;
    }
    if ((q->flags & SYS_CELL_CLIENT) != 0 && to_compositor == 0) {
        return SYS_E_INVALID; /* a client of nobody would wait forever */
    }
    return object_for(q->hash);
}

/* START: a cell from the cached image hash, wired as at boot. The result,
 * or 1 in *later when the slot's last cell has not been heard to end yet:
 * the reply comes once it has (exited). */
static int64_t start_request(const struct init_request* q, int* later) {
    int64_t o = start_prepare(q);
    if (o < 0) {
        return o;
    }
    int     is_client = (q->flags & SYS_CELL_CLIENT) != 0;
    int64_t e0 = 0, e1 = 0, o0 = 0, o1 = 0;
    int64_t r = is_client ? pair(&e0, &e1) : 0;
    if (r == 0 && to_replicator != 0) {
        r = pair(&o0, &o1);
    }
    uint32_t inc = 0;
    if (r == 0) {
        r = cell_start(
            SYS_CELL_ANY, q->flags, objects[o].mem, objects[o].size, q->name, e1, o0, &inc);
    }
    if (r < 0) {
        drop(e0);
        drop(e1);
        drop(o0);
        drop(o1);
        return r;
    }
    object_label((uint32_t)o, q->name); /* a cell under it names the object from here */
    if (slot_busy(r)) {                 /* its latest cell's EXITED is queued behind this request */
        int64_t parked = park(r, q->flags, inc, e0, o1, q->name, (uint32_t)o);
        *later = parked == 0;
        return parked;
    }
    latest[r] = inc;
    return finish_start(r, q->flags, inc, e0, o1, q->name, (uint32_t)o);
}

/* Whether the fields the request's kind does not use are zero, and a used
 * name's bytes after its NUL (cell/init.h). */
static int request_fields(const struct init_request* q) {
    static const uint8_t zero[sizeof q->name];
    uint32_t             k = q->kind;
    int                  uses_name = k == INIT_START || k == INIT_PIN || k == INIT_UNPIN;
    int                  uses_hash = k == INIT_START || k == INIT_PIN;
    uint64_t             n = uses_name ? length(q->name, sizeof q->name) : 0;
    return (k == INIT_START || q->flags == 0) && (k == INIT_STOP || q->cell == 0)
        && (k == INIT_PUSH || q->size == 0)
        && (uses_hash || memcmp(q->hash, zero, sizeof q->hash) == 0)
        && (n == sizeof q->name || memcmp(q->name + n, zero, sizeof q->name - n) == 0);
}

/* A request of the gateway's, and its reply. The first PUSH carries the
 * gateway's transfer object; any other capability is dropped. */
static void request(const struct sys_event* e) {
    struct init_request q;
    if (e->size != sizeof q) {
        SAY("init: a request that is not cell/init.h's, refused\n");
        memset(&q, 0, sizeof q);
    } else {
        memcpy(&q, e->payload, sizeof q);
    }
    for (uint32_t i = 0; i < e->ncaps; i++) {
        if (i == 0 && e->ncaps == 1 && q.kind == INIT_PUSH && transfer == NULL) {
            adopt_transfer((int64_t)e->caps[0]);
        } else {
            drop((int64_t)e->caps[i]);
        }
    }
    uint8_t hash[SHA256_SIZE];
    memset(hash, 0, sizeof hash);
    int64_t result = SYS_E_INVALID;
    int     later = 0;
    held = q.kind == INIT_START || q.kind == INIT_PIN ? q.hash : NULL; /* a PUSH sets its own */
    collected_held = 0;
    switch (request_fields(&q) ? q.kind : 0) {
        case INIT_START: result = start_request(&q, &later); break;
        case INIT_STOP:
            if ((int64_t)q.cell != compositor && (int64_t)q.cell != gateway
                && (int64_t)q.cell != replicator)
            {
                result = hcall(SYS_OP_CELL_STOP, (uint64_t)system_, q.cell, 0, 0, 0, 0);
            }
            break;
        case INIT_HALT:
            commit_if_dirty();
            hcall(SYS_OP_HALT, (uint64_t)system_, 0, 0, 0, 0, 0);
            fail("HALT returned");
        case INIT_PUSH:    result = push(&q, hash); break;
        case INIT_PIN:
        case INIT_UNPIN:   result = pin_request(&q); break;
        case INIT_IMAGES:  result = images_request(); break;
        case INIT_COLLECT: result = collect(); break;
        default:           break;
    }
    held = NULL;
    if (result < 0 && collected_held && (q.kind == INIT_PIN || q.kind == INIT_PUSH)) {
        /* A collection ran inside this request and kept what is under the
         * request's hash as the request's own, and the request was then
         * refused. If the store holds an entry there that nothing else
         * names (the image a refused pin named; an entry a refused push
         * was to replace), it is garbage the collection did not count,
         * and the flag it cleared is set again. Only then: a refused
         * request that left none must not make the next one collect. */
        const uint8_t* h = q.kind == INIT_PIN ? q.hash : hash;
        if (cache_keyed(h) && !rooted(h)) {
            garbage = 1;
        }
    }
    if (!later) {
        reply(q.kind, result, q.kind == INIT_PUSH ? hash : NULL);
    }
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot endpoint: run with first=<this cell>");
    }
    read_boot();
    roles();
    system_labels();
    wire();
    for (;;) { /* Bound: every cell's end, or a HALT */
        if (live_count == 0 && gateway == NONE) {
            leave(first_code);
        }
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap) {
            struct sys_boot_message m;
            boot_message(e, &m);
            if (m.kind != SYS_BOOT_EXITED) {
                fail("a boot message after boot that is not EXITED");
            }
            exited(&m);
        } else if (
            e->kind == SYS_EVENT_MESSAGE && requests != 0 && e->endpoint == (uint64_t)requests)
        {
            request(e);
        } else if (e->kind != SYS_EVENT_INPUT && e->kind != SYS_EVENT_COMMITTED) {
            fail("an event init does not expect");
        }
        cell_event_done();
    }
}
