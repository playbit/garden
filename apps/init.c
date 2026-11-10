/* apps/init: the cell first=<cell> names (docs/source.md 8). sv gives it
 * every root capability on its boot endpoint, the Display, the Input to
 * read and to write, the System and the ports' Channels, then the role
 * words of the line and the line's other images, and it does the wiring
 * with ordinary ops: it starts the replicator, the compositor, the
 * gateway, the peer cell and then the rest, each in the slot of its place
 * on the line, and moves to each what its role needs; under a compositor
 * the rest are its clients, under a replicator every cell is an owner.
 * Then it hears every cell's end from sv and tells the compositor, the
 * gateway and the replicator, and serves the gateway's starts, stops and
 * halts (cell/init.h). It exits when every cell it started has ended and
 * there is no gateway, with the first nonzero code it heard; a role cell
 * that ends badly ends the run. A message goes on a Channel only after the
 * end that receives it has moved to its cell, and init is counted with no
 * credit on every end it makes for others: it never takes their messages.
 * An EXITED names the cell by slot and incarnation, so that one that comes
 * after the slot was reused is not taken for the new cell's; a START that
 * gets a slot whose last cell init has not heard end yet is wired once it
 * has. While wiring the line a failure ends the run, as sv's did; while
 * serving the gateway, every failure is the request's answer, with what
 * was made undone.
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
static int64_t      compositor = NONE, gateway = NONE, replicator = NONE, peer_cell = NONE;
static int64_t      to_compositor, to_gateway, to_replicator; /* init's ends, SEND */
static int64_t      requests; /* init's end of INIT, SEND and RECV */
static int64_t      tree, tree_read;
static int64_t      client_boot[SYS_CELLS_MAX]; /* a boot client's end, until it starts */
static uint8_t      live[SYS_CELLS_MAX];
static uint32_t     incarnation[SYS_CELLS_MAX]; /* of the live cell init started there */
static uint8_t      client[SYS_CELLS_MAX];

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
    int64_t  e0; /* the compositor's end of a client's Channel, or 0 */
    int64_t  o1; /* the replicator's end of an owner's Channel, or 0 */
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
        case SYS_BOOT_SYSTEM: system_ = cap; return;
        case SYS_BOOT_AGENT:  agent = cap; return;
        case SYS_BOOT_PEER:   peer = cap; return;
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
    int64_t r[4] = { compositor, gateway, peer_cell, replicator };
    for (uint32_t i = 0; i < 4; i++) {
        for (uint32_t j = i + 1; j < 4; j++) {
            if (r[i] != NONE && r[i] == r[j]) {
                fail("one cell named for two roles");
            }
        }
    }
    if (peer_cell != NONE && replicator != NONE) {
        fail("peer= and replicator=: one peer port");
    }
    if ((gateway != NONE && agent == 0) || ((peer_cell != NONE || replicator != NONE) && peer == 0))
    {
        fail("a role without its port");
    }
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
    return images[k].present && k != compositor && k != gateway && k != peer_cell
        && k != replicator;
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
    display = input_read = input_write = agent = peer = 0;
}

/* ---- Running ----------------------------------------------------------- */

/* The reply to a request of the gateway's. A gateway that ended hears none. */
static void reply(uint32_t kind, int64_t result) {
    struct init_reply r = { .kind = kind, .reserved = 0, .result = result };
    if (requests != 0 && cell_msg_send(requests, &r, sizeof r, NULL, 0, 0) < 0) {
        SAY("init: a reply to the gateway dropped\n");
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
        cell_exit(1);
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
            reply(INIT_START, finish(k, p->flags, p->incarnation, p->e0, p->o1, p->name));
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

/* The start in slot r parked behind the latest cell there: 0, or with the
 * table full the cell stopped, what was made dropped, and SYS_E_FULL. */
static int64_t park(
    int64_t r, uint32_t flags, uint32_t inc, int64_t e0, int64_t o1, const char* name) {
    for (uint32_t i = 0; i < PENDING_MAX; i++) {
        struct pending* p = &pending[i];
        if (!p->used) {
            p->used = 1;
            p->slot = (uint32_t)r;
            p->incarnation = inc;
            p->waits = latest[r];
            p->flags = flags;
            p->e0 = e0;
            p->o1 = o1;
            memcpy(p->name, name, sizeof p->name);
            latest[r] = inc;
            return 0;
        }
    }
    (void)hcall(SYS_OP_CELL_STOP, (uint64_t)system_, (uint64_t)r, 0, 0, 0, 0);
    drop(e0);
    drop(o1);
    return SYS_E_FULL;
}

/* START: a cell from the image the message carries, wired as at boot.
 * The result, or 1 in *later when the slot's last cell has not been heard
 * to end yet: the reply comes once it has (exited). */
static int64_t start_request(const struct init_request* q, int64_t image, int* later) {
    uint64_t n = length(q->name, sizeof q->name);
    if (image == 0 || n == 0 || n == sizeof q->name || (q->flags & ~(uint32_t)SYS_CELL_CLIENT) != 0)
    {
        return SYS_E_INVALID;
    }
    int is_client = (q->flags & SYS_CELL_CLIENT) != 0;
    if (is_client && to_compositor == 0) {
        return SYS_E_INVALID; /* a client of nobody would wait forever */
    }
    int64_t e0 = 0, e1 = 0, o0 = 0, o1 = 0;
    int64_t r = is_client ? pair(&e0, &e1) : 0;
    if (r == 0 && to_replicator != 0) {
        r = pair(&o0, &o1);
    }
    uint32_t inc = 0;
    if (r == 0) {
        r = cell_start(SYS_CELL_ANY, q->flags, image, q->size, q->name, e1, o0, &inc);
    }
    if (r < 0) {
        drop(e0);
        drop(e1);
        drop(o0);
        drop(o1);
        return r;
    }
    if (slot_busy(r)) { /* its latest cell's EXITED is queued behind this request */
        int64_t parked = park(r, q->flags, inc, e0, o1, q->name);
        *later = parked == 0;
        return parked;
    }
    latest[r] = inc;
    return finish(r, q->flags, inc, e0, o1, q->name);
}

/* A request of the gateway's, and its reply. */
static void request(const struct sys_event* e) {
    struct init_request q;
    if (e->size != sizeof q) {
        SAY("init: a request that is not cell/init.h's, refused\n");
        memset(&q, 0, sizeof q);
    } else {
        memcpy(&q, e->payload, sizeof q);
    }
    int64_t image = e->ncaps == 1 ? (int64_t)e->caps[0] : 0;
    for (uint32_t i = image != 0 ? 1 : 0; i < e->ncaps; i++) {
        drop((int64_t)e->caps[i]); /* none is asked for */
    }
    int64_t result = SYS_E_INVALID;
    int     later = 0;
    if (q.kind == INIT_START) {
        result = start_request(&q, image, &later);
    } else if (q.kind == INIT_STOP) {
        if ((int64_t)q.cell != compositor && (int64_t)q.cell != gateway
            && (int64_t)q.cell != replicator)
        {
            result = hcall(SYS_OP_CELL_STOP, (uint64_t)system_, q.cell, 0, 0, 0, 0);
        }
    } else if (q.kind == INIT_HALT) {
        hcall(SYS_OP_HALT, (uint64_t)system_, 0, 0, 0, 0, 0);
        fail("HALT returned");
    }
    drop(image); /* CELL_START copied it */
    if (!later) {
        reply(q.kind, result);
    }
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot endpoint: run with first=<this cell>");
    }
    read_boot();
    roles();
    wire();
    for (;;) { /* Bound: every cell's end, or a HALT */
        if (live_count == 0 && gateway == NONE) {
            cell_exit(first_code);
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
        } else if (e->kind != SYS_EVENT_INPUT) {
            fail("an event init does not expect");
        }
        cell_event_done();
    }
}
