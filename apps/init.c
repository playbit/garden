/* apps/init: the cell first=<cell> names (docs/source.md 8). Bedrock gives it
 * every root capability on its boot endpoint, the Display, the Input to
 * read and to write, the Instance, the ports' Channels and the GPU ring,
 * then the role words of the line and the line's other binaries, and it
 * does the wiring with ordinary ops: it starts the replicator, the
 * compositor, the source cell, the gateway, the GPU's cell, the peer cell and then the rest, each
 * in the slot of its place on the line, and moves to each what its role needs; under a compositor
 * the rest are its
 * clients, with a GPU's cell and no compositor they are that cell's, with both the compositor is
 * the GPU's cell's one client (docs/m7.md 7), and under a replicator
 * every cell is an owner; the home, home=, gets a Channel to the gateway, the one cell beside it
 * that does (start_home). It collects the launches it owns and tells the compositor, the
 * gateway and the GPU's cell, and serves the gateway's requests
 * (cell/init.h): stops, halts, and the binary cache of docs/source.md 9,
 * kept in init's default store (docs/store.md, "The binary cache"), with
 * its pushes, starts by hash, pins, listing and collection, and the boot
 * space of docs/store.md, from Bedrock's WORDS message, which it stages a root
 * into, activates one from, declares one good in and lists. In a boot
 * from the boot space its words are the line of the slot WORDS names,
 * read from the boot space, and it starts the roles from the binary cache
 * by hash, under the labels compositor, gateway, replicator, source and
 * gpu, in slots 0 to 4. The source cell runs under the label source in a test
 * run too (start_source). It exits when
 * every cell it started has ended and there is no gateway, with the first
 * nonzero code it heard; a role cell that ends badly ends the run. A
 * message goes on a Channel only after the end that receives it has moved
 * to its cell, but for the home's two, queued before its start
 * (start_home), and init never pulls from an end it makes
 * for another cell. Each launch is supervised through its owning Cell.
 * Only watched launches send a completion to the gateway.
 * A failure wiring the line ends the run. While serving the gateway,
 * every failure is the request's answer, with what was made undone.
 *   ./run.sh compositor=0 gpu=2 _build/apps/compositor.g.bin _build/tests/rects.bin
 * _build/apps/gpu.g.bin
 * appends this binary and first=3 to the line. */
#include <stdbool.h>

#include "cell/cell.h"
#include "cell/boot_selection.h"
#include "cell/binary_cache.h"
#include "cell/namespace.h"
#include "cell/system_assets.h"
#include "cell/clipboard.h"
#include "cell/init.h"
#include "cell/kv_internal.h"
#include "cell/agent.h"
#include "cell/gpu.h"
#include "cell/llm.h"
#include "cell/quic.h"
#include "cell/source.h"
#include "cell/build.h"
#include "apps/fs_wire.h"

/* Init names Home in std.scene.host.Boot. On desktop recovery it clears
 * only TreeHeader and Picture in the shared inspection object. The gateway
 * uses zero widths to distinguish an unwritten tree and a memory Display. */
#define BOOT_CLIENT_HOME     1u
#define TREE_HEADER_BYTES    128u
#define PICTURE_OFFSET       0x400000u
#define PICTURE_HEADER_BYTES 32u
_Static_assert(
    TREE_HEADER_BYTES <= PICTURE_OFFSET && PICTURE_OFFSET + PICTURE_HEADER_BYTES <= SYS_TREE_SIZE,
    "inspection headers fit the tree loan");

#define SAY(s) cell_write(s, sizeof s - 1)
#define NONE   (-1)

/* A start borrows its Program. Installed services can retain it for the
 * whole boot. Development clients move their hold with the restart plan. */
struct boot_program {
    int64_t                handle;
    struct sys_program_key key;
    uint64_t               size;
    uint16_t               direction;
    bool                   restartable;
};
static struct prepared_selection booted;
static struct boot_program       boot_programs[BOOT_PROGRAMS_MAX];

/* A binary of the line, by its place on it, which is also the slot init
 * starts it in. */
struct binary {
    struct boot_program* program;
    int                  present;
    int64_t              mem; /* the Memory object holding it, READ */
    uint64_t             size;
    uint8_t object;        /* a root's: 1 + the binary object it is in, or 0 (root_binaries) */
    bool    private_store; /* Bound to the binary before a dynamic launch assigns cell indices. */
    uint8_t gpu_client;    /* its cell will be a client of the GPU's cell (start_gpu) */
    bool    started;       /* a role that ends during the wiring leaves no plain binary */
    char    path[SYS_BOOT_PATH_MAX];
};

/* Boot roles are assigned at admission. A later launch can reuse a
 * service's execution slot before we observe the service's completion. */
#define ROOT_ROLES       14
#define ROLE_COMPOSITOR  0
#define ROLE_GATEWAY     1
#define ROLE_REPLICATOR  2
#define ROLE_SOURCE      3
#define ROLE_GPU         4
#define ROLE_HOME        5
#define ROLE_QUIC        6
#define ROLE_GARDENAP    7
#define ROLE_CLIPBOARD   8
#define ROLE_FS          9
#define ROLE_FS_CLIENT   10
#define ROLE_VAULT       11
#define ROLE_STORE_OWNER 12
#define ROLE_LLM         13
/* Internal launches outside the root line. */
#define ROLE_SYSTEM ROOT_ROLES
#define ROLE_PLAIN  UINT8_MAX

/* One record per launch, including completed Cells whose ENDED has
 * not been consumed. 64, as the replicator's table
 * of owners is: a Channel init makes for a cell it wires, a client's or
 * an owner's, is 137 KiB of the share of memory Bedrock gives init's slot
 * (cell/sys.h, SYS_CAP_SLOTS), 9 MiB for 64 of them. A START with no
 * record free is refused with SYS_E_FULL before anything is started. */
#define INIT_CELLS_MAX 64
struct launch {
    struct boot_program program;
    int64_t             mem;
    uint64_t            size, ram_share;
    uint32_t            flags;
    uint8_t             object, role;
    char                name[SYS_BOOT_PATH_MAX];
};

enum { STOP_FOR_LABEL = 1, STOP_FOR_DISPLAY };

struct cell {
    struct launch launch;     /* the exact binary and label for a desktop restart */
    bool          displaced;  /* no longer a control target */
    uint8_t       replacing;  /* stopped for replacement by label or display */
    uint8_t       client;     /* the compositor knows it: it hears GONE */
    uint8_t       gpu_client; /* the GPU's cell hears its GONE (docs/m7.md 4) */
    uint32_t      index;
    uint64_t      incarnation; /* the whole one CELL_SPAWN gave, for incarnation-bound stops */
    int64_t       handle;      /* moved to the G supervisor for a display attempt */
};
struct started {
    uint64_t incarnation;
    int64_t  handle;
    int64_t  owner_error; /* a refused OWNER after a successful spawn */
    bool     prepared_pin;
};
_Static_assert(SYS_BOOT_BINARIES_MAX <= INIT_CELLS_MAX, "a record for every binary of the line");

static int64_t       boot_cap;
static uint32_t      pending_program_assets;
static uint32_t      private_program_assets;  /* entries with a blob the filesystem holds */
static uint32_t      recovery_program_assets; /* catalog entries still to retry after fs returns */
static struct binary binaries[SYS_BOOT_BINARIES_MAX];
static uint32_t      binary_count;
static int64_t       binaries_wanted = -1; /* from WORDS */
static char          words[SYS_BOOT_PATH_MAX];
static int64_t       display, input_read, input_write, instance_, agent, peer, udp;
static int64_t       gpu, gpu_ring; /* the GPU port's Channel and the ring (docs/m7.md 3) */
static int64_t       display_owner = NONE, gateway = NONE, replicator = NONE, peer_cell = NONE;
static int64_t       gpu_cell = NONE;
static int64_t       to_ap;
/* Bedrock's grant to a verified init (SYS_BOOT_INSTALLATION). With it init
 * can tell a binary this installation built from any other, whether or not
 * the image has a compiler or this boot a Source. */
static bool                installation_granted;
static struct sys_manifest approved;
static uint8_t             cache_secret[32], active_toolchain[32];
static int64_t  compiler;      /* sys.compiler.guest.compile_job, prepared to start; 0 for none */
static uint64_t compiler_size; /* of the Memory it holds until compiler_prepare */
static uint8_t  compiler_boot[32];
static bool     promote_source, return_previous, panel_trial;
/* sys.desktop.root.Start. The installed selection chooses the executable
 * and which of its two display workspaces to open, never a storage label. */
struct display_start {
    uint8_t  program[32];
    uint32_t data;
};
enum { DATA_HOME = 1, DATA_DRAWINGS = 2 };

/* A source slot starts #system in slot zero. Its bootstrap writer has no
 * path to the management Channel, even when it names the local gateway. */
static struct {
    int64_t              ready, replies, halt, home_writer, start;
    bool                 confirmed, managed, files, connected;
    struct display_start owner;
    struct cell*         attempt; /* grants only, the G supervisor owns its Cell */
} system_root;
/* What a stage or a named start has chosen so far: roots of a collection
 * while a build or an asset write can run one. */
struct staging_roots {
    struct sys_boot_slot*     slot;
    struct prepared_selection selection;
    uint32_t                  runtime_count;
    uint8_t                   runtimes[BOOT_PROGRAMS_MAX][32];
    bool                      write; /* the record is not in the cache yet */
};
static const struct staging_roots* staging; /* a boot slot's */
static struct staging_roots*       saving;  /* a saved program's (apps/init_saved.h) */
static bool                        unsaved; /* this START's program could not be saved whole */
static int64_t                     saved_put(int64_t writer, const struct sys_boot_slot* h);
static int64_t                     pin_bytes(const uint8_t hash[32]);
static int64_t                     older_copy(const uint8_t hash[32]);
static int64_t                     fs = NONE, fs_client = NONE, fs_accept, fs_first, fs_last;
static uint64_t                    fs_nonce[2], fs_started;
static int                         fs_retried;
static int64_t                     fs_boot(void);
static int                         hex_digit(char c);
static uint8_t                     fs_payload[32];
static char    fs_consent[80]; /* immutable local instruction, outside peer traffic */
static int     fs_pinned;
static int64_t source_asset_session, source_asset_updates, fs_root;
static int64_t blob_provider, blob_requests, blob_fs_root, blob_fs_accept;
static int64_t blob_read_port;
static int64_t fs_number(const char** cursor);
static void    fs_selection(const char* p);
static int64_t clipboard = NONE, clipboard_device, clipboard_admin;
static bool    compositor_clipboard; /* offered to the current display owner, once */
/* While the display boot queue is full: its private receive handle or a negative refusal. */
static int64_t display_clipboard_reply;
static uint8_t clipboard_busy[CLIPBOARD_PEERS_MAX]; /* one grant until its reader retires */
static int64_t home_account;                        /* Private Channel to the AP client. */
static int64_t quic = NONE, quic_client = NONE;
static int     ap_client, ap_setup;
static int64_t ap_setup_reader, vault_open_reader;
static int64_t store_owner = NONE;
static int64_t owner_select, owner_admit; /* SEND, held by init until an owner starts */
static int64_t ap_control, ap_selection;  /* AP's SEND to KVR and RECV from owner */
/* The vault (docs/vault.md): its cell, the unlock source's Channel from Bedrock,
 * init's end of its boot Channel, on which every later grant goes, and the
 * ends of the Channels it serves, each until it is sent to its holder. */
static int64_t vault = NONE, vault_port, to_vault, ap_vault, home_vault, fs_vault_pending;
static int64_t fs_notice_pending; /* SEND, moves with the matching filesystem grant */
/* The llm cell (docs/llm_plan.md, cell/llm.h): its cell, SEND on the
 * Channel programs open conversations with it on, Home's clone of that
 * until Home's boot carries it (send_home_boot), and its end of its
 * Channel to the GPU's cell until its grant carries it (start_gpu,
 * start_llm). */
static int64_t llm_cell = NONE, llm_models, home_llm, llm_gpu;
/* Home's way to the hosting service through the AP client (std.service): the
 * writer kept for the next Home, the reader until the AP client has it and
 * the clone that Home's boot carries. */
static int64_t service_opens, service_reader, home_service;
static int64_t home_peer; /* the peer port, which every Home gets a clone of */
/* Slot zero is the AP client's when present. Only init assigns a reader a
 * slot. Only that launch owns it. */
#define VAULT_CLIENTS 4 /* sys.vault.PROGRAM_SLOTS */
static struct vault_client {
    int64_t  cell;
    uint64_t incarnation;
    int64_t  server; /* held here until finish wires this incarnation */
    char     label[SYS_BOOT_PATH_MAX];
} vault_clients[VAULT_CLIENTS];
static unsigned vault_ending; /* one unsent END per slot */
/* std.start.Grants, in attachment order. Each connection occupies two
 * optional Channel slots, writer then reader. */
struct program_grants {
    struct sys_cap_slot scene[2], clipboard[2], vault[2];
};
_Static_assert(sizeof(struct program_grants) == 6 * sizeof(struct sys_cap_slot), "six grant slots");

struct program_offer {
    struct program_grants value;
    struct sys_attachment caps[6];
    int64_t               server;
    int                   slot;
    uint32_t              count;
    bool                  ready;
};
static int64_t program_prepare(
    int64_t scene, uint32_t flags, const char* label, struct program_offer* o);
static int64_t wire_vault_client(int64_t cell, uint64_t incarnation);
static void    end_vault_client(int slot);
/* The vault's data follows its first role label across binary paths and staged
 * roots. Erase must always reach the same rows as the grant that wrote them. */
static struct init_data {
    char vault_label[SYS_BOOT_PATH_MAX];
    char retiring[SYS_BOOT_PATH_MAX];
}*             init_data;
static int64_t ap_source;          /* local end of the codec channel for a Garden AP client */
static int64_t source_cell = NONE; /* the source cell (docs/source.md 6) */
static int64_t home_cell = NONE;   /* the home, home=: the compositor's client that is on */
                                   /* screen when nothing else is (start_home) */
static int64_t source_end;         /* the gateway's end of the source cell's Channel */
static int64_t gateway_home; /* gateway's end, delivered after all desktop clients have started */
static int64_t home_gateway; /* the home's end of its Channel to the gateway, until it is */
                             /* sent (start_gateway, start_home) */
#define ROLES                                                                                      \
    14 /* fs, fs_client, display_owner, gateway, peer, replicator, gpu, source, quic, quic_client, \
          clipboard, vault, store_owner, llm_cell */
static int64_t     to_display, to_gateway, to_replicator; /* init's ends, SEND */
static int64_t     to_gpu;                                /* the same, to the GPU's cell */
static int64_t     requests;                              /* init's end of INIT, SEND and RECV */
static int64_t     tree, tree_read;
static int64_t     boot_space;      /* with WORDS: the boot space, READ and WRITE */
static uint8_t     bank;            /* 0 standalone, 1 or 2 on a shared desktop */
static int         root_boot;       /* WORDS said SYS_BOOT_WORDS_ROOT: a boot from the boot space */
static uint32_t    root_slot;       /* the slot it booted, SYS_BOOT_SLOT_* */
static uint64_t    installation[2]; /* store identity, independent of the selected build */
static uint8_t     launch_build[32]; /* packaged root or Source binding at launch */
static int64_t     client_boot[SYS_BOOT_BINARIES_MAX]; /* a boot client's end, until it starts */
static struct cell cells[INIT_CELLS_MAX];
/* Keep the failed compositor and its clients' launch records rooted until
 * each replacement starts. An unrelated incarnation can reuse any old slot. */
struct restart {
    struct launch launch;
    uint32_t      index;
    int           home;
};
static struct restart desktop[INIT_CELLS_MAX];
static struct {
    struct restart previous;
    int64_t        boot;
    uint64_t       next, deadline;
} fs_restarting;
/* A disposable link carries one author's epoch in one subtree, birth range
 * and direction per grant (sys.fs.peer.Grant). A zero author is the mount
 * that writes that direction. */
#define FS_PEER_GRANTS 8
struct fs_peer_grant {
    uint64_t author[2];
    int64_t  scope, first, last, pulling;
};
static struct fs_peer_grant fs_pair[FS_PEER_GRANTS];
static int64_t              fs_peer_local;
static void                 fs_pairing(const char* p);

static uint32_t desktop_count, desktop_next;
/* One prepared start survives a busy reply: boot has not moved,
 * and no duplicate grant is sent to Home, the gateway or the AP on retry. */
static struct {
    int64_t              boot, scene;
    struct program_offer offer;
    uint64_t             retry_at, retry_delay, deadline;
} restarting;
static int         display_away, tree_away; /* Packaged loans owned by init. */
static int         awaiting_frame;
static const char* display_name;

static uint32_t live_count;
static int64_t  first_code;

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

/* A slot identifies the current control target only. A displaced
 * launch still has a result, attachments and its own binary hold. */
static struct cell* cell_of(int64_t k) {
    for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
        struct cell* c = &cells[i];
        if (c->handle && c->index == k && !c->displaced)
            return c;
    }
    return NULL;
}

/* Whether the table has a record for one more cell. */
static int cell_room(void) {
    for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
        if (!cells[i].incarnation) {
            return 1;
        }
    }
    return 0;
}

static struct cell* cell_add(int64_t k, const struct started* made) {
    cell_assert(k >= 0 && k <= UINT32_MAX && made->handle && made->incarnation);
    struct cell* previous = cell_of(k);
    if (previous)
        previous->displaced = true;
    for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
        if (!cells[i].incarnation) {
            memset(&cells[i], 0, sizeof cells[i]);
            cells[i].index = (uint32_t)k;
            cells[i].launch.role = ROLE_PLAIN;
            cells[i].incarnation = made->incarnation;
            cells[i].handle = made->handle;
            return &cells[i];
        }
    }
    return NULL;
}

/* A boot message of kind on endpoint, with the capability when it is not 0,
 * which moves when the send succeeds: 0, a seq, or the send's error. The
 * capability goes in its kind's slot (cell/sys.h, sys_boot_slots); a
 * CLIENT's and a GPU_CELL's, an end of a Channel with SEND and RECV, goes
 * as two, a clone with SEND and one with RECV, which a compositor in the
 * language holds as a wchan and an rchan, and the end itself is dropped
 * once they went. */
static int64_t tell(
    int64_t     endpoint,
    uint32_t    kind,
    int64_t     cell,
    uint32_t    flags,
    const char* path,
    int64_t     cap,
    uint64_t    inc) {
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = kind;
    m.cell = (uint32_t)cell;
    m.code = (int64_t)inc;
    m.flags = flags;
    if (path != NULL) {
        memcpy(m.path, path, length(path, sizeof m.path - 1));
    }
    int64_t  caps[2] = { cap, 0 };
    uint32_t n = cap == 0 ? 0 : 1;
    int      split = (kind == SYS_BOOT_CLIENT || kind == SYS_BOOT_GPU_CELL) && cap != 0
                  && flags != SYS_BOOT_CLIENT_LLM && flags != SYS_BOOT_CLIENT_SERVICE;
    if (split) {
        caps[0] = cell_cap_clone(cap, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        caps[1] = cell_cap_clone(cap, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        if (caps[0] < 0 || caps[1] < 0) {
            if (caps[0] >= 0)
                drop(caps[0]);
            if (caps[1] >= 0)
                drop(caps[1]);
            return caps[0] < 0 ? caps[0] : caps[1];
        }
        n = 2;
    }
    if (sys_boot_slots(&m, n) < 0) {
        fail("a boot message with capabilities its kind's slots do not hold");
    }
    /* The gateway and raw replicator read these grants in typed slots. A duplex port
     * stays one capability, as it is in an existing stored root. */
    if (endpoint == to_replicator && n == 1) {
        if (kind == SYS_BOOT_INSTANCE)
            m.display.tag = 1;
        if (kind == SYS_BOOT_PEER)
            m.gpu_send.tag = 1;
    }
    if (endpoint == to_gateway && n == 1) {
        if (kind == SYS_BOOT_INSTANCE)
            m.display.tag = 1;
        if (kind == SYS_BOOT_AGENT || kind == SYS_BOOT_INIT || kind == SYS_BOOT_SOURCE)
            m.gpu_send.tag = 1;
    }
    int64_t r;
    if (kind == SYS_BOOT_GPU_RING) {
        struct sys_attachment ring = {
            (uint64_t)cap, SYS_RIGHT_READ | SYS_RIGHT_WRITE, SYS_CAP_MOVE
        };
        r = cell_msg_send_attached(endpoint, &m, sizeof m, &ring, 1, 0);
    } else if (endpoint == to_gateway && n == 1 && (system_root.ready || kind == SYS_BOOT_AGENT)) {
        /* A source-selected gateway cannot delegate these grants. The agent
         * port always has a single reader for batched receives. */
        uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
        if (kind == SYS_BOOT_INSTANCE || kind == SYS_BOOT_TREE)
            rights = SYS_RIGHT_READ;
        else if (kind == SYS_BOOT_INPUT)
            rights = SYS_RIGHT_WRITE;
        struct sys_attachment grant = { (uint64_t)cap, rights, SYS_CAP_MOVE };
        r = cell_msg_send_attached(endpoint, &m, sizeof m, &grant, 1, 0);
    } else if (split && kind == SYS_BOOT_CLIENT && flags == SYS_BOOT_CLIENT_CLIPBOARD) {
        /* A desktop session port belongs to this incarnation, so its exit
         * always retires the port. Local G channel clones still share it. */
        struct sys_attachment a[2] = {
            { .handle = (uint64_t)caps[0], .rights = SYS_RIGHT_SEND, .disposition = SYS_CAP_MOVE },
            { .handle = (uint64_t)caps[1], .rights = SYS_RIGHT_RECV, .disposition = SYS_CAP_MOVE }
        };
        r = cell_msg_send_attached(endpoint, &m, sizeof m, a, 2, 0);
    } else {
        r = cell_msg_send(
            endpoint,
            &m,
            sizeof m,
            n == 0 ? NULL : caps,
            n,
            system_root.ready && endpoint == to_display ? SYS_MSG_NOW : 0);
    }
    if (split) {
        drop(r >= 0 ? cap : caps[0]); /* the end went as its clones, or they go */
        if (r < 0) {
            drop(caps[1]);
        }
    }
    return r;
}

static void tell_or_fail(
    int64_t endpoint, uint32_t kind, int64_t cell, uint32_t flags, const char* path, int64_t cap) {
    if (tell(endpoint, kind, cell, flags, path, cap, 0) < 0) {
        fail("a boot message to a cell init wires");
    }
}

/* Stop waiting for an RPC reply when its deadline passes. */
static int64_t cancel_reply(int64_t endpoint) {
    return hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)endpoint, 0, 0, 0, 0, 0);
}

/* A Channel of that depth between two other cells: both ends SEND and
 * RECV, neither taken from while init holds it. 0, or the error with
 * nothing held. */
static int64_t pair_of(uint64_t depth, int64_t* e0, int64_t* e1) {
    int64_t b;
    int64_t a = cell_channel_create(
        depth,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &b);
    *e0 = *e1 = 0;
    if (a < 0) {
        return a;
    }
    *e0 = a;
    *e1 = b;
    return 0;
}

static int64_t pair(int64_t* e0, int64_t* e1) {
    return pair_of(SYS_CHANNEL_DEPTH, e0, e1);
}

static void pair_or_fail(int64_t* e0, int64_t* e1) {
    if (pair(e0, e1) < 0) {
        fail("CHANNEL_CREATE");
    }
}

/* A cell's boot Channel: init's end SEND only, so that what the cell sends
 * on it is refused, as on an end Bedrock keeps; the cell's in *child. At boot. */
static int64_t try_boot_channel(int64_t* child) {
    return cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        child);
}

static int64_t boot_channel(int64_t* child) {
    int64_t mine = try_boot_channel(child);
    if (mine < 0) {
        fail("CHANNEL_CREATE");
    }
    return mine;
}

static void lifecycle(const struct sys_event* e);
static int  target_request(const struct sys_event*, uint32_t, int);
enum request_mode { REQUEST_OUTER, REQUEST_LOOKUP, REQUEST_ERASE };
static int request(const struct sys_event* e, uint32_t index, enum request_mode mode);

/* Only init's starts participate. Spawned cells can have the same printable
 * name and a different table of their own. START validates and pads name. */
static struct cell* live_label(const char* name) {
    for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
        if (cells[i].incarnation && !memcmp(cells[i].launch.name, name, SYS_BOOT_PATH_MAX))
            return &cells[i];
    }
    return NULL;
}

static int64_t retire_label(
    const char* name, const uint8_t hash[SHA256_SIZE], struct started* made);

enum service_reply { GRANT_REPLY, PAGE_REPLY, MAP_REPLY, ERASE_REPLY };

/* sys.fs's answer to SHARE_GRANT or SHARE_MAP: the Space holding a public
 * blob's record or the Memory holding the requested body,
 * and the record's size into *record, 0 and no size for a blob of no
 * bytes, or the error: SYS_E_RIGHTS for a blob this instance lacks. */
static int64_t grant_reply(const struct sys_event* e, int64_t* record, enum service_reply kind) {
    static struct fs_reply reply;
    int64_t                r = SYS_E_CLOSED;
    if (e->kind == SYS_EVENT_MESSAGE && e->size >= sizeof reply) {
        memcpy(&reply, e->payload, sizeof reply);
        uint32_t status = reply.head.status;
        r = status == FS_OK      ? 0
          : status == FS_MISSING ? SYS_E_RIGHTS
          : status == FS_FULL    ? SYS_E_FULL
          : status == FS_BUSY
              ? SYS_E_BUSY
              : SYS_E_INVALID;
        bool page = kind == PAGE_REPLY;
        if (r == 0 && kind == MAP_REPLY) {
            int64_t size;
            memcpy(&size, reply.head.descriptor + 8, sizeof size);
            if (memcmp(reply.head.descriptor, "GRDNBLB1", 8) || size != reply.count || size < 0
                || size > FS_WINDOW)
                r = INIT_E_ASSETS;
            else if (size && e->ncaps == 1 && reply.memory.tag) {
                *record = size;
                return (int64_t)e->caps[0];
            } else if (size || e->ncaps)
                r = SYS_E_INVALID;
        }
        if (r == 0 && page && !e->ncaps && !reply.count
            && !memcmp(reply.head.descriptor, "GRDNBLB2", 8))
        {
            memcpy(record, reply.head.descriptor + 8, sizeof *record);
            return *record >= 0 ? 0 : SYS_E_INVALID;
        }
        if (r == 0 && page && memcmp(reply.head.descriptor, "GRDNBLB1", 8))
            r = SYS_E_INVALID;
        if (r == 0 && e->ncaps == 1 && reply.space.tag && reply.count) {
            *record = reply.count;
            return (int64_t)e->caps[0];
        }
        if (r == 0 && (e->ncaps || reply.count))
            r = SYS_E_INVALID;
        *record = 0;
    }
    for (uint32_t j = 0; j < e->ncaps; j++)
        drop((int64_t)e->caps[j]);
    return r;
}

/* A service reply on mine: a fresh, depth-one endpoint that this consumes,
 * or for a grant the file-system session of one launch, the caller's to
 * drop. Arm the credit only once the request has been sent. A reply or
 * closure already queued is still seen. */
static int64_t await_service(int64_t mine, enum service_reply kind, int64_t* record) {
    cell_msg_recv(mine, 1);
    uint64_t deadline = cell_ticks() + (kind != ERASE_REPLY ? 10 : 5) * cell_ticks_per_second();
    for (;;) {
        int64_t canceled = 0;
        if ((kind != ERASE_REPLY && (fs_restarting.deadline || fs == NONE))
            || (kind == ERASE_REPLY && !to_vault))
            canceled = SYS_E_CLOSED;
        else if (cell_ticks() >= deadline)
            canceled = SYS_E_BUSY;
        /* Cancel credit, then consume any completion published before cancellation. */
        if (canceled && cancel_reply(mine) < 0)
            fail("cancel service reply credit");
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)mine) {
                if (canceled)
                    continue;
                if (e->kind == SYS_EVENT_MESSAGE && requests && e->endpoint == (uint64_t)requests) {
                    /* A recovery lookup can overlap gateway control. A START
                     * that needs its own lookup stays queued for the outer loop. */
                    if (request(e, i, kind == ERASE_REPLY ? REQUEST_ERASE : REQUEST_LOOKUP))
                        break;
                    continue;
                }
                if (target_request(e, i, 0))
                    break;
                lifecycle(e);
                cell_event_remove(i);
                break;
            }
            if (kind != ERASE_REPLY) {
                int64_t r = grant_reply(e, record, kind);
                cell_event_remove(i);
                return r;
            }
            int64_t status = SYS_E_CLOSED;
            if (canceled != SYS_E_CLOSED && e->kind == SYS_EVENT_MESSAGE
                && e->size == sizeof status)
                memcpy(&status, e->payload, sizeof status);
            for (uint32_t j = 0; j < e->ncaps; j++)
                drop((int64_t)e->caps[j]);
            int64_t r = status == 0 && !e->ncaps ? 0 : status < 0 ? status : SYS_E_INVALID;
            cell_event_remove(i);
            drop(mine);
            return r;
        }
        if (canceled) {
            if (kind == ERASE_REPLY)
                drop(mine);
            return canceled;
        }
        cell_assert(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0);
    }
}

static struct cell_asset_catalog catalog;
static int64_t                   system_catalog, catalog_size;

/* Each installed range's table slot only addresses that range's inbox. Init
 * keeps both ends so a restarted filesystem can serve already running cells. */
static struct installed_range {
    uint8_t  id[32];
    uint64_t length;
    int64_t  send, receive;
} installed[CELL_ASSET_RANGES_MAX];
static uint32_t installed_count;

static int64_t fs_session_open(
    int64_t                       root,
    const uint8_t*                blob,
    bool                          acknowledge,
    int64_t*                      pager,
    const struct installed_range* range);
static int64_t fs_session(int64_t root, const uint8_t* blob) {
    return fs_session_open(root, blob, false, NULL, NULL);
}

/* The Space the public blob id's record is in, sys.fs's answer on session,
 * and the record's size; 0 for a blob of no bytes. sys.fs vouches for the
 * blob: init reads none of it, and the store checks each block a cell
 * reads (docs/file_system.md, "Blob constants in G"). */
static int64_t grant_blob(int64_t session, const uint8_t id[32], int64_t* record) {
    static struct fs_message q; /* outside the stack: a message's payload is read from RAM */
    memset(&q, 0, sizeof q);
    q.op = FSHARE_GRANT;
    memcpy(q.data, id, 32);
    int64_t r = cell_msg_send(session, &q, sizeof q, NULL, 0, SYS_MSG_NOW);
    return r < 0 ? r : await_service(session, GRANT_REPLY, record);
}

/* object bound to table, the blob table being written, after the objects
 * bound to it already, and dropped: Bedrock holds it from here on,
 * so that init holds one grant at a time, and not a program's every one. */
static int64_t bind_object(int64_t table, int64_t object) {
    static int64_t handle; /* outside the stack: Bedrock reads the list from RAM */
    handle = object;
    int64_t r = hcall(
        SYS_OP_ASSETS_BIND, (uint64_t)instance_, (uint64_t)table, (uintptr_t)&handle, 1, 0, 0);
    drop(object);
    return r;
}

/* Resolve the declared ID without a lease. Only a nonempty v2 descriptor
 * needs a live pager. Admission must confirm the same authenticated size. */
static int64_t resolve_blob(const uint8_t id[32], int64_t* record, bool* paged) {
    int64_t meta = fs_session_open(blob_fs_root, id, true, NULL, NULL);
    if (meta < 0)
        return meta;
    int64_t r = await_service(meta, PAGE_REPLY, record);
    drop(meta);
    if (r != 0 || !*record)
        return r;
    int64_t pager = 0, length = 0;
    meta = fs_session_open(blob_fs_root, id, true, &pager, NULL);
    if (meta < 0)
        return meta;
    r = await_service(meta, PAGE_REPLY, &length);
    drop(meta);
    if (r == 0 && length == *record) {
        *paged = true;
        return pager;
    }
    if (r > 0)
        drop(r);
    drop(pager);
    return r < 0 ? r : SYS_E_INVALID;
}

/* Bind each checked slot's catalog, local Space or scoped pager to table.
 * Every lookup has a reply channel private to this launch. Return the
 * number of bound objects, or the error. */
static int64_t place_blobs(
    const struct cell_asset_manifest* m,
    int64_t                           table,
    struct cell_asset_place*          places,
    bool                              remote,
    bool                              installed_ok,
    const struct cell_asset_catalog*  local) {
    int64_t  session = 0, r = 0;
    uint32_t held = local ? 1 : 0;
    uint64_t in_catalog = CELL_ASSET_EMPTY;
    for (uint32_t i = 0; i < m->count && r >= 0; i++) { /* Bound: SYS_ASSETS_MAX */
        const uint8_t* id = m->slots + i * sizeof(struct sys_asset_slot);
        uint64_t       length;
        places[i] = (struct cell_asset_place){ .object = CELL_ASSET_EMPTY };
        if (local && !cell_asset_find(&catalog, id, &length, 1)
            && (fs == NONE || cell_asset(local, id, &length)))
        {
            places[i].object = 0; /* the verified, manifest-local catalog */
            continue;
        }
        if (system_catalog && cell_asset(&catalog, id, &length)) {
            if (in_catalog == CELL_ASSET_EMPTY) {
                r = cell_cap_clone(system_catalog, SYS_RIGHT_READ);
                if (r < 0 || (r = bind_object(table, r)) < 0)
                    break;
                in_catalog = held++;
            }
            places[i].object = in_catalog;
            continue;
        }
        if (cell_asset_find(&catalog, id, &length, 1)) {
            if (!installed_ok || (!installed_count && fs == NONE))
                continue;
            for (uint32_t j = 0; j < installed_count; j++) {
                if (memcmp(installed[j].id, id, 32))
                    continue;
                r = cell_cap_clone(installed[j].send, SYS_RIGHT_SEND);
                if (r >= 0)
                    r = bind_object(table, r);
                if (r >= 0) {
                    places[i].record = (int64_t)length;
                    places[i].object = (CELL_ASSET_INSTALLED | CELL_ASSET_PAGER) | held++;
                }
                break;
            }
            if (!installed_count && fs != NONE)
                r = SYS_E_BUSY; /* named admission retries after the filesystem starts */
            continue;
        }
        if (fs == NONE || !blob_fs_root || fs_restarting.deadline || !cell_of(fs)) {
            r = SYS_E_RIGHTS;
            break;
        }
        bool paged = false;
        if (remote) {
            r = resolve_blob(id, &places[i].record, &paged);
        } else {
            if (!session) {
                r = session = fs_session(blob_fs_root, NULL);
                if (r < 0)
                    break;
            }
            r = grant_blob(session, id, &places[i].record);
        }
        if (r > 0 && (r = bind_object(table, r)) == 0)
            places[i].object = (paged ? CELL_ASSET_PAGER : 0) | held++;
    }
    if (session > 0)
        drop(session);
    return r < 0 ? r : held;
}

/* A frozen blob table of the manifest's slots (cell/assets.h), its objects
 * bound while it is written: the sole capability to it, as CELL_SPAWN's
 * assets takes one. packed is zero or the manifest's own copy of the blobs
 * that local has, which this takes. A table refused drops what was bound
 * with it. */
static int64_t blob_table(
    const struct cell_asset_manifest* m,
    bool                              remote,
    bool                              installed_ok,
    int64_t                           packed,
    const struct cell_asset_catalog*  local) {
    static struct cell_asset_place places[SYS_ASSETS_MAX];
    uint64_t                       count = m->count;
    int64_t  mem = cell_mem_create(cell_asset_memory_size(cell_asset_least_size(m->count)));
    uint8_t* table = mem < 0 ? NULL : cell_mem_map(mem, NULL);
    int64_t  r = mem < 0 ? mem : table ? 0 : SYS_E_FULL;
    if (packed) {
        if (r < 0)
            drop(packed);
        else
            r = bind_object(mem, packed);
    }
    if (r >= 0)
        r = place_blobs(m, mem, places, remote, installed_ok, packed ? local : NULL);
    if (r >= 0) {
        memcpy(table, CELL_ASSET_TABLE_MAGIC, 8);
        memcpy(table + 8, &count, 8);
        memcpy(table + 16, places, m->count * sizeof places[0]);
        r = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    }
    if (mem >= 0)
        drop(mem);
    return r;
}

/* A source slot can boot before any filesystem, even when the
 * image has no public catalog. Store just the union of its manifests
 * in the existing catalog encoding. The starter is the sole writer. */
static struct cell_asset_catalog      retained;
static const struct sys_boot_program* retained_leaf;

/* Only a public, locally complete body that fits one SHARE_MAP. Never
 * wait on a network fetch. Check the Blob ID on our own copy below. */
static int64_t local_blob(struct cell_asset_entry* entry, const uint8_t** bytes) {
    if (fs == NONE || !blob_fs_root || fs_restarting.deadline || !cell_of(fs))
        return INIT_E_ASSETS;
    int64_t session = fs_session(blob_fs_root, NULL);
    if (session < 0)
        return session;
    static struct fs_message q;
    q = (struct fs_message){ .op = FSHARE_MAP, .count = FS_WINDOW };
    memcpy(q.data, entry->blob, 32);
    int64_t n = 0;
    int64_t r = cell_msg_send(session, &q, sizeof q, NULL, 0, SYS_MSG_NOW);
    if (r >= 0)
        r = await_service(session, MAP_REPLY, &n);
    drop(session);
    if (r <= 0)
        return r == SYS_E_RIGHTS ? INIT_E_ASSETS : r;
    struct sys_mem_info info;
    *bytes = cell_mem_map(r, &info);
    if (!*bytes || n <= 0 || n > FS_WINDOW || (uint64_t)n > info.size) {
        drop(r);
        return INIT_E_ASSETS;
    }
    entry->length = (uint64_t)n;
    return r;
}

/* Staging alone can look outside the retained selection. */
static int64_t pack_blobs(struct boot_blobs* set, uint64_t* size) {
    int64_t handles[SYS_ASSETS_MAX] = { 0 };
    int64_t r = 0;
    for (uint32_t i = 0; i < set->count; i++) {
        struct cell_asset_entry* e = &set->entries[i];
        set->bodies[i] = boot_blob(&retained, e);
        if (!set->bodies[i])
            set->bodies[i] = boot_blob(&catalog, e);
        if (!set->bodies[i]) {
            r = local_blob(e, &set->bodies[i]);
            if (r < 0)
                break;
            handles[i] = r;
        }
    }
    if (r >= 0)
        r = cell_pack_blobs(set, size);
    for (uint32_t i = 0; i < set->count; i++)
        drop(handles[i]);
    return r;
}

/* The blob Memory an image is started with, or zero when it names no blob:
 * borrow the image's public catalog, copy the selected build's retained
 * slots or bind a blob table with the filesystem. */
static int64_t binary_assets(
    int64_t mem, uint64_t size, uint32_t catalog_entry, bool remote, bool installed_ok) {
    struct sys_mem_info        info;
    const uint8_t*             image = cell_mem_map(mem, &info);
    struct cell_asset_manifest m;
    if (!image || size > info.size || !cell_assets(image, size, &m))
        return SYS_E_INVALID;
    if (!m.count)
        return 0;
    /* With a pager, a descriptor alone cannot satisfy a range. */
    bool descriptors = fs == NONE || !installed_ok;
    if (cell_public_assets(&catalog, &m, descriptors))
        return cell_cap_clone(system_catalog, SYS_RIGHT_READ);
    if (retained_leaf && cell_public_assets(&retained, &m, descriptors))
        return cell_manifest_blobs(&retained, &m);
    private_program_assets |= catalog_entry;
    return blob_table(&m, remote, installed_ok, 0, NULL);
}

/* Each catalog entry has its own admission result. Keep attempting later
 * entries when one pin or quota is unavailable. A spawn of the failed
 * entry gets that error; a different executable can run immediately. */
static void catalog_assets(uint32_t entries) {
    recovery_program_assets &= ~entries;
    for (uint32_t i = 0; i < SYS_BOOT_PROGRAMS_MAX; i++) {
        if (!(entries & (1u << i)))
            continue;
        uint64_t size = 0;
        int64_t  mem = hcall(
            SYS_OP_PROGRAM_ASSETS, (uint64_t)instance_, i, 0, (uint64_t)&size, 0, 0);
        int64_t result = mem;
        if (mem >= 0) {
            int64_t grant = binary_assets(mem, size, 1u << i, false, true);
            drop(mem);
            result = grant < 0 ? grant : SYS_E_INVALID;
            if (grant > 0) {
                result = hcall(
                    SYS_OP_PROGRAM_ASSETS, (uint64_t)instance_, i, (uint64_t)grant, 0, 0, 0);
                drop(grant);
            }
        }
        if (result == 0) {
            pending_program_assets &= ~(1u << i);
        } else {
            if (result < SYS_E_CLOSED || result > SYS_E_INVALID)
                result = SYS_E_INVALID;
            if (hcall(SYS_OP_PROGRAM_ASSETS, (uint64_t)instance_, i, (uint64_t)result, 0, 0, 0) < 0)
                fail("record named program resource refusal");
        }
    }
}

/* A start's share of memory when it names none, in bytes (cell_start): a
 * half of init's own limit, which is the machine's room at startup
 * (bedrock/main.c, boot_limits_set), in whole blocks. A half, so that a program
 * may hold most of a GiB on a machine of 2 GiB with no start that names a
 * share, and one whose RAM runs away, or that makes objects or cells
 * without end, leaves the other half to the cells beside it, less what the
 * block pool holds, which keeps up to a half of the machine too (bedrock/space.c,
 * space_init). Two that run away at once, or one beside a full pool, take
 * all of it. Bedrock holds no fraction; this is the one, and a start that names
 * its share is given that instead. */
#define START_SHARE_PART 2
static uint64_t start_share;

static int64_t runtime_for(int64_t binary, uint64_t size, uint64_t* bytes);

/* Publish OWNER before the scene connection. */
enum owner_policy { NO_OWNER, OFFER_OWNER, REPLACE_OWNER };

static int64_t spawn_root(
    struct sys_cell_spawn* a,
    int64_t                runtime,
    uint64_t               bytes,
    enum owner_policy      policy,
    struct started*        made) {
    int64_t sync = 0, peer = 0, proof = 0;
    if (to_replicator && policy != NO_OWNER) {
        int64_t r = pair_of(2, &sync, &peer); /* HELLO and one APPLY */
        if (r < 0)
            return r;
        proof = cell_cap_clone((int64_t)a->store, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_TRANSFER);
        if (proof < 0) {
            drop(sync);
            drop(peer);
            return proof;
        }
        a->sync = (struct sys_attachment){
            (uint64_t)sync, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_CAP_MOVE
        };
    }
    int64_t r = hcall(SYS_OP_CELL_SPAWN, (uint64_t)a, sizeof *a, runtime, bytes, 0, 0);
    if (!peer)
        return r;
    if (r < 0 || (a->flags & SYS_CELL_CHECK)) {
        drop(sync);
        a->sync = (struct sys_attachment){ 0 };
    } else {
        struct sys_boot_message msg = {
            .kind = SYS_BOOT_OWNER,
            .cell = (uint32_t)a->index,
            .flags = policy == REPLACE_OWNER ? SYS_BOOT_OWNER_REPLACE : 0,
            .recv.tag = 1,
            .gpu_send.tag = 1
        };
        struct sys_attachment caps[] = {
            { (uint64_t)proof, SYS_RIGHT_SNAPSHOT, SYS_CAP_MOVE },
            { (uint64_t)peer, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_CAP_MOVE }
        };
        int64_t sent = cell_msg_send_attached(to_replicator, &msg, sizeof msg, caps, 2, 0);
        if (sent >= 0)
            return r;
        made->owner_error = sent; /* finish stops the unwired cell */
    }
    drop(peer);
    drop(proof);
    return r;
}

static void offer_drop(struct program_offer* o) {
    for (uint32_t i = 0; i < o->count; i++)
        drop((int64_t)o->caps[i].handle);
    drop(o->server);
    *o = (struct program_offer){ 0 };
}

/* This starter can supply a native peer or std.start.Grants. Check the
 * argument before retiring a live label or creating a service session. */
static int64_t check_argument(
    int64_t mem, uint64_t size, int64_t peer, uint32_t flags, bool* services) {
    /* Structural argument digest of a desktop client (tests.vault_client.window). */
    static const uint8_t desktop[32] = {
        0x68, 0x46, 0xd4, 0xd2, 0x13, 0x08, 0xea, 0x3f, 0xb9, 0x8b, 0x3a,
        0x75, 0x41, 0x40, 0x3d, 0x2c, 0x99, 0x27, 0x3c, 0xc8, 0xc3, 0xec,
        0x78, 0x82, 0xd1, 0x9f, 0xd7, 0xee, 0x62, 0x1f, 0x37, 0x7c
    };
    *services = false;
    struct sys_program trailer;
    if (size >= sizeof trailer) {
        if (!cell_mem_copy(
                mem,
                (int64_t)(size - sizeof trailer),
                (uint8_t*)&trailer,
                sizeof trailer,
                SYS_RIGHT_READ))
            return SYS_E_INVALID;
        if (!memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 6)) {
            if (memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 8))
                return SYS_E_INVALID;
            if (trailer.direction == SYS_PROGRAM_VALUE) {
                if (memcmp(trailer.key.boot, desktop, sizeof desktop))
                    return SYS_E_INVALID;
                *services = true;
            } else if (
                (trailer.direction & ~(SYS_RIGHT_SEND | SYS_RIGHT_RECV))
                || (trailer.direction && !peer))
                return SYS_E_INVALID;
        }
    }
    if (!*services && (flags & (INIT_START_CLIPBOARD | INIT_START_VAULT)))
        return SYS_E_INVALID;
    return 0;
}

/* CELL_SPAWN of a root from a binary in slot (or SYS_CELL_ANY), boot
 * moved on success, its slot's share of RAM ram_share bytes or 0 for
 * init's part of its own (start_share): the index, with *made the cell's incarnation and its Cell
 * handle, or Bedrock's error. */
static int64_t cell_start(
    uint64_t                   slot,
    uint8_t                    role,
    uint32_t                   flags,
    int64_t                    mem,
    uint64_t                   size,
    const struct boot_program* program,
    const char*                name,
    int64_t                    boot,
    bool                       private_display_boot,
    enum owner_policy          policy,
    uint64_t                   ram_share,
    struct started*            made,
    bool*                      resource_refused,
    const uint8_t*             replace_hash,
    struct program_offer*      reusable,
    uint32_t                   store_kind) {
    struct sys_cell_spawn a;
    memset(&a, 0, sizeof a);
    memset(made, 0, sizeof *made);
    a.instance = (uint64_t)instance_;
    a.binary = (uint64_t)mem;
    a.size = size;
    if (boot)
        a.boot = (struct sys_attachment){
            .handle = (uint64_t)boot,
            .rights = private_display_boot ? SYS_RIGHT_SEND | SYS_RIGHT_RECV : SYS_RIGHT_SAME
        };
    /* A preview uses the linked runtime but replaces no writer.
     * Temporary stores are ineligible for replication. */
    if (flags & INIT_START_PREVIEW) {
        store_kind = SYS_SPACE_OPEN_TEMPORARY;
        policy = NO_OWNER;
    }
    a.flags = flags & ~(uint32_t)(INIT_START_CLIPBOARD | INIT_START_VAULT | INIT_START_PREVIEW);
    /* A test has a bound on its time, which holds for all that it starts. */
    if ((flags & (INIT_START_PREVIEW | SYS_CELL_CLIENT)) == INIT_START_PREVIEW)
        a.flags |= SYS_CELL_GROUP;
    a.slot = slot;
    if (start_share == 0)
        fail("bug: a start before init knew its own share (self_look)");
    a.ram_share = ram_share != 0 ? ram_share : start_share;
    if (resource_refused)
        *resource_refused = false;
    uint64_t n = length(name, sizeof a.name);
    if (cell_start_label(&a, name, n) < 0)
        return SYS_E_INVALID;
    if (init_data && !memcmp(init_data->retiring, name, n + 1))
        return SYS_E_BUSY;
    /* A pager cannot serve the filesystem, transport or credential service
     * on which it depends. Catalog admission also runs during bootstrap. */
    bool remote =
        store_kind != SYS_SPACE_OPEN_PRIVATE_STORE
        && (slot == SYS_CELL_ANY
            || ((int64_t)slot != fs && (int64_t)slot != quic && (int64_t)slot != quic_client));
    /* Home's optional model must be present locally. A remote lookup here
     * would wait for the AP client that wire_session starts after the model. */
    int64_t assets = program ? 0 : binary_assets(mem, size, 0, remote && role != ROLE_LLM, remote);
    if (assets < 0) {
        if (resource_refused)
            *resource_refused = true;
        SAY("init: required executable resources unavailable\n");
        return assets;
    }
    /* Hold the exact same frozen artifact across CHECK and retirement.
     * Slot and catalog boots still use Bedrock's bootstrap page. */
    uint64_t runtime_bytes = 0;
    int64_t  runtime =
        !program && (replace_hash || reusable) ? runtime_for(mem, size, &runtime_bytes) : 0;
    if (runtime < 0) {
        drop(assets);
        return runtime;
    }
    bool                  services = false;
    uint64_t              argument = 0;
    struct sys_attachment peer;
    if ((!program || mem) && check_argument(mem, size, boot, flags, &services) < 0) {
        drop(runtime);
        drop(assets);
        return SYS_E_INVALID;
    }
    if (program) {
        cell_assert(!runtime && program->handle > 0);
        peer = a.boot;
        a.boot = (struct sys_attachment){ 0 };
        a.binary = (uint64_t)program->handle;
        a.size = 0;
        memcpy(a.key.boot, program->key.boot, 32);
    }
    if (program && services) {
        /* CHECK needs a value, but must not start a service session. */
        a.payload = (uintptr_t)&argument;
        a.bytes = sizeof argument;
    } else if (program && program->direction) {
        /* The sole attachment carries the declared Channel direction.
         * A private display boot cannot delegate. The raw Mailbox keeps
         * both directions. Readiness already carries only SEND. */
        if (!boot || (program->direction & ~(SYS_RIGHT_SEND | SYS_RIGHT_RECV)))
            return SYS_E_INVALID;
        if (program->direction == SYS_RIGHT_RECV || (mem && program->direction == SYS_RIGHT_SEND))
            peer.rights = program->direction | (private_display_boot ? 0 : SYS_RIGHT_DELEGATE);
        a.payload = (uintptr_t)&argument;
        a.bytes = sizeof argument;
        a.caps = (uintptr_t)&peer;
        a.ncaps = 1;
    }
    if (flags & INIT_START_PREVIEW)
        replace_hash = NULL;
    bool    check = replace_hash && live_label(name);
    int64_t r = 0;
    if (replace_hash && !check)
        r = retire_label(name, replace_hash, made);
    while (r == 0) {
        int64_t heap, store;
        r = cell_start_spaces(instance_, a.name, n, store_kind, &heap, &store);
        if (r < 0)
            break;
        a.heap = (uint64_t)heap;
        a.store = (uint64_t)store;
        struct program_offer  local = { 0 };
        struct program_offer* offer = reusable ? reusable : &local;
        if (!check && services) {
            if (!offer->ready)
                r = program_prepare(boot, flags, a.name, offer);
            if (r >= 0) {
                a.boot = (struct sys_attachment){ 0 };
                a.payload = (uintptr_t)&offer->value;
                a.bytes = sizeof offer->value;
                a.ncaps = offer->count;
                a.caps = offer->count ? (uintptr_t)offer->caps : 0;
            }
        }
        if (r >= 0) {
            a.assets = (uint64_t)assets;
            a.flags = check ? a.flags | SYS_CELL_CHECK : a.flags & ~(uint64_t)SYS_CELL_CHECK;
            r = spawn_root(&a, runtime, runtime_bytes, policy, made);
        }
        if (!check && r >= 0) {
            made->handle = r;
            made->incarnation = a.incarnation;
            r = (int64_t)a.index;
            /* A prepared argumentless client leaves the peer here,
             * just as the raw entry drops an unused boot endpoint. */
            if (services || (program && !program->direction))
                drop(boot);
            if (offer->server) {
                struct vault_client* v = &vault_clients[offer->slot];
                v->cell = r;
                v->incarnation = a.incarnation;
                v->server = offer->server;
                memcpy(v->label, a.name, n + 1);
            }
            *offer = (struct program_offer){ 0 };
            break; /* Bedrock moved both Spaces and any supplied argument. */
        }
        if (!reusable) {
            offer_drop(offer);
        }
        drop(store);
        drop(heap);
        if (!check || r < 0)
            break;
        /* Last close at teardown discards the outgoing writer's uncommitted pages. */
        check = false;
        r = retire_label(name, replace_hash, made);
    }
    drop(runtime);
    drop(assets);
    return r;
}

/* Stop this incarnation only. Keep its Cell even when wiring failed or
 * the slot has already been reused. The result still owns cleanup. */
static int64_t stop_launch(struct cell* c) {
    cell_assert(c->handle && c->incarnation);
    int64_t r = hcall(SYS_OP_CELL_STOP, instance_, c->index, c->incarnation, 0, 0, 0);
    if (r < 0 && r != SYS_E_INVALID)
        fail("cannot stop a launch");
    return r;
}

static int64_t finish(
    struct cell* c, uint32_t flags, const struct started* made, int64_t e0, const char* name) {
    int     is_client = (flags & SYS_CELL_CLIENT) != 0;
    int64_t k = c->index;
    int64_t r = made->owner_error;
    if (r >= 0 && e0 != 0) {
        r = !to_display
              ? SYS_E_CLOSED
              : tell(to_display, SYS_BOOT_CLIENT, k, 0, name, e0, made->incarnation);
        if (r >= 0) {
            e0 = 0; /* moved */
        }
    }
    c->client = is_client && e0 == 0 && r >= 0; /* the compositor knows it: it hears GONE */
    live_count++;
    drop(e0);
    if (r < 0) {
        stop_launch(c);
        return r;
    }
    if (is_client) {
        say_cell(k, "is a client of the compositor");
    }
    return k;
}

static int  plain(int64_t k);
static void tell_or_say(
    int64_t endpoint, uint32_t kind, int64_t cell, const struct sys_boot_message* m);

/* A binary of the line in its slot, at boot, an owner under a replicator.
 * A plain one that Bedrock refuses with SYS_E_BUSY is said and left: Bedrock's line
 * before reports a counted WRITE to the store (SYS_BINARY_ONE_WRITER)
 * or a writable replicator window on the heap or store. A plain program
 * missing its resources also skips launch and sets a failing exit status.
 * Notify the compositor and GPU of the skipped client so neither waits for it.
 * The llm cell is left the same way, its model a blob the store may lack,
 * and its role is gone (start_llm). A refused role or any other refusal
 * ends init. */
static int64_t start_binary(int64_t k, uint32_t flags, int64_t boot, uint8_t role) {
    /* Only a packaged line binds binary indices to physical slots. The G
     * root starts first at zero and may spawn children before its services. */
    bool dynamic = system_root.ready && k != 0;
    /* Public allocations can become available between two boot-line parents.
     * Private lookups get one pass after the filesystem starts, within the boot deadline. */
    uint32_t public_entries = pending_program_assets & ~private_program_assets;
    if (public_entries)
        catalog_assets(public_entries);
    struct started made;
    bool           resource_refused;
    int64_t        r = cell_start(
        dynamic ? SYS_CELL_ANY : (uint64_t)k,
        role,
        flags,
        binaries[k].mem,
        binaries[k].size,
        binaries[k].program,
        binaries[k].path,
        boot,
        /* The source owner's initial queue holds both private readers. */
        system_root.home_writer || (k == display_owner && k != home_cell && clipboard_admin),
        k == clipboard || k == vault ? NO_OWNER : OFFER_OWNER,
        0,
        &made,
        &resource_refused,
        NULL,
        NULL,
        binaries[k].private_store ? SYS_SPACE_OPEN_PRIVATE_STORE : SYS_SPACE_OPEN_DEFAULT_STORE);
    if ((r == SYS_E_BUSY || resource_refused) && (plain(k) || k == llm_cell)) {
        if (resource_refused && !first_code)
            first_code = 1;
        say_cell(
            k,
            resource_refused
                ? "is not started: required resources unavailable"
                : "is not started: Bedrock refused it, busy, as Bedrock's line above says why");
        drop(boot); /* left in this table, as every handle of a refused start */
        if (to_display != 0 && plain(k)) {
            tell_or_say(to_display, SYS_BOOT_GONE, k, NULL);
        }
        if (binaries[k].gpu_client && to_gpu != 0) {
            tell_or_say(to_gpu, SYS_BOOT_GONE, k, NULL);
        }
        return NONE;
    }
    if (r < 0 || (!dynamic && r != k)) {
        fail("CELL_SPAWN of a boot binary");
    }
    struct cell* c = cell_add(r, &made);
    if (c == NULL) {
        fail("bug: no record for a binary of the line");
    }
    binaries[k].started = true;
    struct boot_program* program = binaries[k].program;
    if (program && !program->restartable) {
        drop(program->handle);
        program->handle = 0;
    } else if (program) {
        c->launch.program = *program;
    }
    c->launch.role = role;
    c->launch.mem = binaries[k].mem;
    c->launch.size = binaries[k].size;
    c->launch.flags = flags;
    c->launch.object = binaries[k].object;
    memcpy(c->launch.name, binaries[k].path, sizeof c->launch.name);
    c->gpu_client = binaries[k].gpu_client;
    if (finish(c, flags, &made, 0, binaries[k].path) != r) {
        fail("a boot binary could not be wired");
    }
    return r;
}

/* ---- The boot messages ------------------------------------------------- */

static void installation_message(const struct sys_event* e) {
    struct sys_boot_installation m;
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_INSTALLATION || installation_granted
        || e->ncaps != (m.compiler_size ? 1u : 0u))
        fail("INSTALLATION: not the one grant of a verified init");
    installation_granted = true;
    approved = m.manifest;
    compiler = e->ncaps ? (int64_t)e->caps[0] : 0;
    compiler_size = m.compiler_size;
    memcpy(cache_secret, m.key, sizeof cache_secret);
    build_toolchain(approved.source, approved.compiler, active_toolchain);
}

static void boot_message(const struct sys_event* e, struct sys_boot_message* m) {
    if (e->size == sizeof(struct sys_boot_installation)) {
        installation_message(e);
        m->kind = SYS_BOOT_INSTALLATION;
        return;
    }
    if (e->size != sizeof *m) {
        fail("a message on the boot endpoint that is not Bedrock's: run with first=<this cell>");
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
        case SYS_BOOT_INSTANCE:
            if (e->ncaps != 1 && e->ncaps != 2) {
                fail("INSTANCE: expected the Instance and optionally the UDP Channel");
            }
            instance_ = cap;
            udp = e->ncaps == 2 ? (int64_t)e->caps[1] : 0;
            return;
        case SYS_BOOT_SYSTEM_ASSETS:
            if (system_catalog || e->ncaps != 1 || m->code <= 0
                || !system_assets_open(&catalog, cap, (uint64_t)m->code))
                fail("invalid public resource catalog");
            system_catalog = cap;
            catalog_size = m->code;
            return;
        case SYS_BOOT_FS_CONSENT: {
            size_t n = length(m->path, sizeof m->path);
            if (cap || fs_consent[0] || n < 21 || n >= sizeof fs_consent
                || (memcmp(m->path, "offer.", 6) && memcmp(m->path, "share.", 6)
                    && memcmp(m->path, "join.", 5) && memcmp(m->path, "deliver.", 8)
                    && memcmp(m->path, "install.", 8) && memcmp(m->path, "remove.", 7)
                    && memcmp(m->path, "advance.", 8) && memcmp(m->path, "replace.", 8)
                    && memcmp(m->path, "notify.", 7)))
                fail("invalid filesystem invitation action");
            memcpy(fs_consent, m->path, n);
            return;
        }
        case SYS_BOOT_FS_PAYLOAD:
            if (cap || fs_pinned || length(m->path, sizeof m->path) != 64)
                fail("fspayload=: expected descriptor ID");
            for (uint32_t i = 0; i < sizeof fs_payload; i++) {
                int hi = hex_digit(m->path[2 * i]), lo = hex_digit(m->path[2 * i + 1]);
                if (hi < 0 || lo < 0)
                    fail("fspayload=: invalid hex");
                fs_payload[i] = (uint8_t)(hi * 16 + lo);
            }
            fs_pinned = 1;
            return;
        case SYS_BOOT_FS_PEER:
            if (cap || fs_pair[0].scope || m->path[sizeof m->path - 1])
                fail("invalid fspeer grant");
            fs_pairing(m->path);
            return;
        case SYS_BOOT_FS_MOUNT: {
            const char* p = m->path + sizeof fs_nonce;
            if (cap || fs_nonce[0] || fs_nonce[1] || m->path[sizeof m->path - 1])
                fail("invalid fsids grant");
            memcpy(fs_nonce, m->path, sizeof fs_nonce);
            fs_selection(p);
            return;
        }
        case SYS_BOOT_CLIPBOARD: clipboard_device = cap; return;
        case SYS_BOOT_AGENT:     agent = cap; return;
        case SYS_BOOT_PEER:      peer = cap; return;
        case SYS_BOOT_VAULT:     vault_port = cap; return;
        case SYS_BOOT_BLOB_READ: blob_read_port = cap; return;
        case SYS_BOOT_GPU_RING:  gpu_ring = cap; return;
        case SYS_BOOT_GPU:       gpu = cap; return;
        case SYS_BOOT_WORDS:
            memcpy(words, m->path, sizeof words);
            words[sizeof words - 1] = 0;
            if (cap == 0) {
                fail("a WORDS message without the boot space: a Bedrock older than this init");
            }
            boot_space = cap;
            bank = (m->flags & (SYS_BOOT_WORDS_BANK_A | SYS_BOOT_WORDS_BANK_B))
                 / SYS_BOOT_WORDS_BANK_A;
            if (bank > 2)
                fail("invalid desktop bank");
            binaries_wanted = m->code;
            root_boot = (m->flags & SYS_BOOT_WORDS_ROOT) != 0;
            ap_setup = (m->flags & SYS_BOOT_WORDS_AP_SETUP) != 0;
            root_slot = m->cell;
            return_previous = (m->flags & SYS_BOOT_WORDS_PREVIOUS) != 0;
            promote_source = (m->flags & SYS_BOOT_WORDS_PROMOTE) != 0;
            panel_trial = (m->flags & SYS_BOOT_WORDS_PANEL) != 0;
            pending_program_assets = m->flags >> SYS_BOOT_PROGRAM_SHIFT;
            if (root_boot && (root_slot >= SYS_BOOT_SLOTS || binaries_wanted != 0 || words[0] != 0))
            {
                fail("a WORDS message of a root");
            }
            return;
        case SYS_BOOT_BINARY:
            if (m->cell >= SYS_BOOT_BINARIES_MAX || cap == 0 || binaries[m->cell].present) {
                fail("a BINARY message");
            }
            binaries[m->cell].present = 1;
            binaries[m->cell].mem = cap;
            binaries[m->cell].size = (uint64_t)m->code;
            memcpy(binaries[m->cell].path, m->path, sizeof m->path);
            binaries[m->cell].path[SYS_BOOT_PATH_MAX - 1] = 0;
            binary_count++;
            return;
        case SYS_BOOT_EXITED: return; /* the caller's */
        default:              fail("a boot message init does not expect");
    }
}

/* The number after key= in the words, or NONE. */
static int64_t fs_number(const char** cursor) {
    const char* p = *cursor;
    int64_t     n = 0;
    if (*p < '0' || *p > '9')
        fail("fsids=: expected a positive File ID");
    while (*p >= '0' && *p <= '9') {
        int d = *p++ - '0';
        if (n > (INT64_MAX - d) / 10)
            fail("fsids=: File ID overflow");
        n = n * 10 + d;
    }
    *cursor = p;
    return n;
}

static uint8_t  fs_key[28] = "fs.mount.1";
static uint32_t fs_key_len = 10;

static uint8_t fs_branch[16];
static bool    fs_branched;
static bool    fs_collection;
static enum { FS_REOPEN, FS_BASE } fs_branch_mode;

static const char* fs_selector(const char* p, uint8_t id[16]) {
    if (length(p, 32) != 32)
        fail("fsids=: short project or branch selector");
    uint32_t any = 0;
    for (uint32_t i = 0; i < 16; i++) {
        int hi = hex_digit(*p++), lo = hex_digit(*p++);
        if (hi < 0 || lo < 0)
            fail("fsids=: expected a hexadecimal selector");
        id[i] = (uint8_t)(hi * 16 + lo);
        any |= id[i];
    }
    if (!any || (*p && (*p != ':' || !p[1])))
        fail("fsids=: invalid selector");
    return *p ? p + 1 : p;
}

/* Only the project selects the PRIVATE space. A branch selects a
 * history inside it, with the same audience and File ID ledger. */
static void fs_selection(const char* p) {
    if (length(p, 8) == 8 && !memcmp(p, "project:", 8)) {
        memcpy(fs_key, "fs.project.1", 12);
        fs_key_len = sizeof fs_key;
        p = fs_selector(p + 8, fs_key + 12);
        if (length(p, 5) == 5 && !memcmp(p, "base:", 5))
            fs_branch_mode = FS_BASE;
        else
            fs_branch_mode = FS_REOPEN;
        /* Every project has branches. This makes their catalogue the root. */
        if (length(p, 8) == 8 && !memcmp(p, "branches", 8) && (!p[8] || (p[8] == ':' && p[9]))) {
            fs_collection = true;
            p += p[8] ? 9 : 8;
        }
        fs_branched =
            fs_branch_mode != FS_REOPEN || (length(p, 7) == 7 && !memcmp(p, "branch:", 7));
        if (fs_branched)
            p = fs_selector(p + (fs_branch_mode == FS_REOPEN ? 7 : 5), fs_branch);
    }
    if (!*p)
        return;
    fs_first = fs_number(&p);
    if (*p++ != '-')
        fail("fsids=: expected first-last");
    fs_last = fs_number(&p);
    if (*p || fs_first < 2 || fs_last < fs_first || fs_last == INT64_MAX)
        fail("fsids=: invalid allocation interval");
}

static const char* fs_author(const char* p, struct fs_peer_grant* g) {
    const char* own = g->pulling ? "peer" : "self";
    if (length(p, 4) == 4 && !memcmp(p, own, 4))
        return p + 4;
    if (length(p, 32) < 32)
        fail("fspeer=: invalid scope, interval or author");
    for (uint32_t i = 0; i < 32; i++) {
        int d = hex_digit(p[i]);
        if (d < 0)
            fail("fspeer=: expected a hexadecimal epoch");
        g->author[i / 16] = g->author[i / 16] * 16 + (uint32_t)d;
    }
    if (!(g->author[0] | g->author[1]))
        fail("fspeer=: expected a hexadecimal epoch");
    return p + 32;
}

/* ROLE,SCOPE,FIRST-LAST,AUTHOR[/AUTHOR...] and further grants after +. */
static void fs_pairing(const char* p) {
    uint32_t n = 0;
    for (;;) { /* Bound: the grants, or the end of the message */
        struct fs_peer_grant g = { 0 };
        if (length(p, 6) < 6 || (memcmp(p, "pull,", 5) && memcmp(p, "send,", 5)))
            fail("fspeer=: expected pull or send");
        g.pulling = *p == 'p';
        p += 5;
        g.scope = fs_number(&p);
        if (*p++ != ',')
            fail("fspeer=: expected allocation interval");
        g.first = fs_number(&p);
        if (*p++ != '-')
            fail("fspeer=: expected first-last");
        g.last = fs_number(&p);
        if (*p != ',' || g.scope < 1 || g.first < 2 || g.last < g.first)
            fail("fspeer=: invalid scope, interval or author");
        do {
            if (n == FS_PEER_GRANTS)
                fail("fspeer=: too many authors");
            g.author[0] = g.author[1] = 0;
            p = fs_author(p + 1, &g);
            for (uint32_t i = 0; i < n; i++)
                if (fs_pair[i].pulling == g.pulling && fs_pair[i].scope == g.scope
                    && !memcmp(fs_pair[i].author, g.author, sizeof g.author))
                    fail("fspeer=: one author twice");
            fs_pair[n++] = g;
        } while (*p == '/');
        if (*p != '+')
            break;
        p++;
    }
    if (*p)
        fail("fspeer=: unexpected text after epoch");
}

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
        if (j == i + klen || v >= SYS_BOOT_BINARIES_MAX || !binaries[v].present) {
            SAY("init: ");
            put_str(key);
            SAY(" names no binary of the line\n");
            cell_exit(1);
        }
        return v;
    }
    return NONE;
}

static void roles(void) {
    fs = role("fs=");
    fs_client = role("fsclient=");
    if (fs != NONE && !(fs_nonce[0] | fs_nonce[1]))
        fail("fs needs a Bedrock mount nonce");
    if (fs_pinned && fs_client == NONE)
        fail("fspayload= needs fsclient=");
    if (fs_client != NONE && fs == NONE)
        fail("fsclient= needs fs=");
    clipboard = role("clipboard=");
    display_owner = role("compositor=");
    gateway = role("gateway=");
    peer_cell = role("peer=");
    for (uint32_t i = 0; i < FS_PEER_GRANTS; i++) {
        const struct fs_peer_grant* g = &fs_pair[i];
        if (g->scope
            && (peer_cell == NONE || fs == NONE
                || (g->pulling && fs_first && fs_first <= g->last && g->first <= fs_last)))
            fail("fspeer= needs a peer, a filesystem and disjoint writer intervals");
    }
    replicator = role("replicator=");
    gpu_cell = role("gpu=");
    source_cell = role("source=");
    if (source_cell != NONE && fs_pair[0].scope)
        fail("fspeer= and source= would share one draft of the filesystem's");
    quic = role("quic=");
    quic_client = role("quic_client=");
    vault = role("vault=");
    if (fs_key_len == sizeof fs_key
        && (fs == NONE || vault != NONE || replicator != NONE || source_cell != NONE))
        fail("fsids=: a project needs an explicit standalone filesystem");
    store_owner = role("storeowner=");
    home_cell = role("home="); /* a root's too, as root_binaries wrote the words */
    llm_cell = role("llm=");
    if (llm_cell != NONE && (fs == NONE || gpu_cell == NONE))
        fail(
            "llm= needs fs= and gpu=: the llm cell reads its model from the filesystem and runs "
            "it on the GPU");
    if (source_cell != NONE) { /* its label, before system_labels takes the names (start_source) */
        memset(binaries[source_cell].path, 0, sizeof binaries[source_cell].path);
        memcpy(binaries[source_cell].path, "source", 6);
    }
    int64_t ap = role("gardenap=");
    ap_client = ap != NONE;
    if (ap_client) {
        if (quic_client != NONE || peer_cell != NONE)
            fail("gardenap= owns the QUIC client and source connection");
        quic_client = ap;
    }
    if (ap_client && source_cell == NONE)
        fail("the Garden AP client needs a source owner");
    if (vault != NONE && replicator != NONE && !ap_client)
        fail("the vault needs a local store without the raw replicator");
    if (store_owner != NONE && (!ap_client || replicator == NONE))
        fail("storeowner= needs an AP and a selected-store replicator");
    /* The AP client keeps its credential in the account compartment. */
    if (ap_client && vault == NONE)
        fail("the Garden AP client needs vault=");
    int64_t plain_peer = peer_cell == source_cell || peer_cell == home_cell ? NONE : peer_cell;
    int64_t r[ROLES] = {
        display_owner, gateway,   plain_peer, replicator, gpu_cell, source_cell, quic,
        quic_client,   clipboard, fs,         fs_client,  vault,    store_owner, llm_cell
    };
    for (uint32_t i = 0; i < ROLES; i++) {
        for (uint32_t j = i + 1; j < ROLES; j++) {
            if (r[i] != NONE && r[i] == r[j]) {
                fail("one cell named for two roles");
            }
        }
        if (r[i] != NONE && r[i] == home_cell) {
            fail("one cell named for two roles");
        }
    }
    if ((quic != NONE) != (quic_client != NONE) || (quic != NONE) != (udp != 0)) {
        fail("quic= needs a UDP Channel and a Garden AP or QUIC client");
    }
    if (fs_consent[0]
        && (fs == NONE || vault == NONE || !peer || peer_cell != NONE || replicator != NONE
            || (ap_client && memcmp(fs_consent, "deliver.", 8)) || fs_pair[0].scope
            || blob_read_port))
        fail("filesystem invitation needs its own port and vault");
    if (fs_pair[0].scope && fs_branched)
        fail("fsids=: branches are local");
    if (fs_pair[0].scope && (peer_cell == source_cell || peer_cell == home_cell || ap_client))
        fail("filesystem pair needs its own port");
    if (peer_cell != NONE && replicator != NONE) {
        fail("peer= and replicator=: one peer port");
    }
    if (source_cell != NONE && gateway == NONE) {
        fail("source= without gateway=: nothing would ask the source cell anything");
    }
    if (home_cell != NONE && display_owner == NONE) {
        if (gpu_cell == NONE)
            fail("a Home display owner needs gpu=");
        display_owner = home_cell;
    }
    if ((gateway != NONE && agent == 0 && home_cell == NONE)
        || ((peer_cell != NONE || (replicator != NONE && !ap_client)) && peer == 0)
        || (gpu_cell != NONE && (gpu == 0 || gpu_ring == 0)))
    {
        fail("a role without its port");
    }
    if (home_cell != NONE && peer_cell == home_cell) {
        say_cell(peer_cell, "is Home and holds the peer port");
        home_peer = peer;
        peer = 0;
        peer_cell = NONE;
    }
}

/* The names the system cells run under: init's own, from INSTANCE_INSPECT while it
 * is the only cell, and the role cells' binaries'. A label names a heap and
 * a default store, and theirs hold what the system runs on, init's the
 * binary cache itself: a START under one of them is refused (system_label). */
#define SYSTEM_NAMES (2 + ROLES) /* init's own, the roles', a root's home's */
static char system_names[SYSTEM_NAMES][SYS_BOOT_PATH_MAX];
/* INSTANCE_INSPECT's buffer at boot: init's own record, and room for a second
 * that must not be there. */
static struct sys_inspect_cell inspect_cells[2];
static uint32_t                self_index; /* init's own, from that record */
static int                     self_known; /* self_look ran: self_index is init's */

/* Init's own index and name, from INSTANCE_INSPECT while it is the only cell:
 * before anything asks Bedrock about init's own table (objects_held), which a
 * root's binaries do before the roles are known (root_binaries). */
static void self_look(void) {
    int64_t n = hcall(
        SYS_OP_INSTANCE_INSPECT,
        (uint64_t)instance_,
        (uint64_t)inspect_cells,
        sizeof inspect_cells,
        SYS_INSPECT_CELLS,
        0,
        0);
    if (n != 1) { /* init alone runs */
        fail("INSTANCE_INSPECT of the cells at boot");
    }
    self_index = inspect_cells[0].index;
    self_known = 1;
    start_share = inspect_cells[0].limit / START_SHARE_PART / SYS_BLOCK_SIZE * SYS_BLOCK_SIZE;
    if (inspect_cells[0].share != self_index || start_share == 0) {
        fail("init's own share of memory, which a start's is part of");
    }
    memcpy(system_names[0], inspect_cells[0].name, sizeof inspect_cells[0].name);
}

static void system_labels(void) {
    if (!self_known) {
        fail("bug: the system's names before init's own");
    }
    int64_t r[ROLES] = {
        display_owner, gateway,   peer_cell, replicator, gpu_cell, source_cell, quic,
        quic_client,   clipboard, fs,        fs_client,  vault,    store_owner, llm_cell
    };
    for (uint32_t i = 0; i < ROLES; i++) {
        if (r[i] != NONE) {
            memcpy(system_names[1 + i], binaries[r[i]].path, SYS_BOOT_PATH_MAX);
        }
    }
    if (home_cell != NONE) {
        memcpy(system_names[1 + ROLES], binaries[home_cell].path, SYS_BOOT_PATH_MAX);
    }
}

/* The original independent data grants. Keep them reserved even on
 * a trial and when the selected desktop leaves a service out. */
static const char home_data[] = "/garden/_build/apps/home.g.bin";
static const char drawing_data[] = "/garden/_build/programs/sys/home/drawings.g.bin";
static const char file_data[] = "/garden/_build/apps/fs.g.bin";

/* Init's name as INSTANCE_INSPECT gives it fills its field when the name is that
 * long or longer: init cannot see the rest, so a label that begins with
 * those bytes is refused. Every other name is whole, and compared exactly. */
static int system_label(const char* name) {
    uint64_t n = length(name, SYS_BOOT_PATH_MAX);
    if (system_root.ready) {
        const char* reserved[] = {
            "gateway", "vault", "clipboard", home_data, drawing_data, file_data
        };
        for (uint32_t i = 0; i < sizeof reserved / sizeof reserved[0]; i++)
            if (length(reserved[i], SYS_BOOT_PATH_MAX) == n && !memcmp(name, reserved[i], n))
                return 1;
    }
    if (init_data && !memcmp(init_data->vault_label, name, n + 1))
        return 1;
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

/* Pull the initial grants through WORDS and the binaries it announces.
 * Bedrock can still be filling the queue as init makes room. */
static void read_boot(void) {
    while (binaries_wanted < 0 || binary_count < (uint64_t)binaries_wanted || instance_ == 0
           || boot_space == 0)
    {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap) {
            struct sys_boot_message m;
            cell_msg_recv(boot_cap, 1);
            boot_message(e, &m);
            if (m.kind == SYS_BOOT_EXITED) {
                fail("an EXITED message before init started a cell");
            }
        } else if (e->kind != SYS_EVENT_INPUT) { /* the Input's records, until it moves */
            fail("an event init does not expect at boot");
        }
        cell_event_done();
    }
    if (root_boot && fs_key_len == sizeof fs_key)
        fail("fsids=: installed roots cannot select a project");
    if (!root_boot) { /* a root's words are made from its line (root_binaries) */
        SAY("init: ");
        put_u64(binary_count);
        SAY(" binaries; the words: ");
        put_str(words);
        SAY("\n");
    }
}

/* ---- The wiring -------------------------------------------------------- */

/* Only init holds TRANSFER. Each recipient gets one direction on delivery. */
static int64_t selection_channel(int64_t* reader) {
    int64_t writer = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER,
        SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER,
        reader);
    if (writer < 0)
        fail("creating a selected-store Channel");
    return writer;
}

static void start_paired_replicator(void) {
    int64_t selection, control, child;
    owner_select = selection_channel(&selection);
    ap_control = selection_channel(&control);
    owner_admit = selection_channel(&ap_selection);
    int64_t boot = boot_channel(&child);
    start_binary(replicator, 0, child, ROLE_REPLICATOR);
    const struct sys_attachment inputs[] = {
        { (uint64_t)selection, SYS_RIGHT_RECV, SYS_CAP_MOVE },
        { (uint64_t)control, SYS_RIGHT_RECV, SYS_CAP_MOVE },
    };
    if (cell_msg_send_attached(boot, NULL, 0, inputs, 2, 0) < 0)
        fail("the selected replicator bootstrap");
    drop(boot);
    say_cell(replicator, "is the selected replicator: selection and AP control Channels");
    if (store_owner != NONE) {
        boot = boot_channel(&child);
        start_binary(store_owner, 0, child, ROLE_PLAIN);
        const struct sys_attachment outputs[] = {
            { (uint64_t)owner_select, SYS_RIGHT_SEND, SYS_CAP_MOVE },
            { (uint64_t)owner_admit, SYS_RIGHT_SEND, SYS_CAP_MOVE },
        };
        if (cell_msg_send_attached(boot, NULL, 0, outputs, 2, 0) < 0)
            fail("the selected store owner's Channels");
        owner_select = owner_admit = 0;
        drop(boot);
    }
}

static void start_replicator(void) {
    int64_t child;
    int64_t mine = boot_channel(&child);
    start_binary(replicator, SYS_CELL_REPLICATOR, child, ROLE_REPLICATOR);
    to_replicator = mine;
    tell_or_fail(mine, SYS_BOOT_PEER, replicator, 0, NULL, peer);
    tell_or_fail(
        mine,
        SYS_BOOT_INSTANCE,
        replicator,
        0,
        NULL,
        cell_cap_clone(instance_, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE));
    peer = 0;
    say_cell(replicator, "is the replicator: the peer port and the Instance");
}

/* Is k a binary without a role? */
static int plain(int64_t k) {
    return !system_root.ready && binaries[k].present && !binaries[k].started && k != display_owner
        && k != gateway && k != peer_cell && k != replicator && k != gpu_cell && k != source_cell
        && k != quic && k != quic_client && k != clipboard && k != fs && k != fs_client
        && k != vault && k != store_owner && k != llm_cell;
}

/* The display's owner runs before its grants are sent. SYS_E_CLOSED says
 * that its boot Channel has no receiver: it has ended, or runs on without
 * the Channel. A refused send leaves its capability here: a loan stays home
 * and a move is dropped. What follows is as if the owner had closed the
 * Channel just after the grants: when it ends, ENDED decides. */
static bool display_took(int64_t sent, int64_t moved) {
    if (sent >= 0)
        return true;
    if (sent != SYS_E_CLOSED)
        fail("a grant to the display's owner");
    drop(moved);
    return false;
}

/* The compositor, and every plain binary as its client: the CLIENT
 * messages before the clients start, so that it knows them all at once,
 * the home's with BOOT_CLIENT_HOME, the one client that
 * has the whole display.
 * On a line with a GPU's cell its DISPLAY says so and its end of the
 * Channel to that cell follows the Input and the tree, before the first
 * client, so before anything it could draw for: it is that cell's
 * client (gpu_clients). A holder of the Display that reads its first two
 * messages and no more, as tests/framebuffer does, never meets it. */
static bool display_cap(int64_t cap, uint32_t kind, uint32_t flags, uint32_t disposition) {
    struct sys_boot_message m = { .kind = kind, .cell = (uint32_t)display_owner, .flags = flags };
    const struct sys_attachment a = {
        .handle = (uint64_t)cap,
        .rights = kind == SYS_BOOT_INPUT ? SYS_RIGHT_READ : SYS_RIGHT_SAME,
        .disposition = disposition
    };
    if (sys_boot_slots(&m, 1) < 0)
        fail("device grant to the compositor");
    return display_took(
        cell_msg_send_attached(to_display, &m, sizeof m, &a, 1, 0),
        disposition == SYS_CAP_MOVE ? cap : 0);
}

/* A CLIENT or GPU_CELL message, with the end of a Channel that moves. */
static void tell_display(
    uint32_t kind, int64_t cell, uint32_t flags, const char* path, int64_t end) {
    display_took(tell(to_display, kind, cell, flags, path, end, 0), end);
}

static int64_t display_inbox(void) {
    int64_t child;
    to_display = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &child);
    if (to_display < 0)
        fail("compositor boot Channel");
    cell_msg_recv(to_display, 1);
    return child;
}

static void grant_display(void) {
    int64_t display_gpu = 0;
    /* Both initial and replacement displays now have their live cell index. */
    if (to_gpu) {
        int64_t peer;
        if (pair_of(0, &peer, &display_gpu) < 0)
            fail("GPU display Channel");
        if (!system_root.replies)
            cell_of(display_owner)->gpu_client = 1;
        tell_or_fail(to_gpu, SYS_BOOT_CLIENT, display_owner, 0, display_name, peer);
    }
    compositor_clipboard = display_owner != home_cell && clipboard_admin != 0;
    if (display) { /* Packaged boot keeps both owners in init. */
        display_away = display_cap(
            display,
            SYS_BOOT_DISPLAY,
            (gateway != NONE ? SYS_BOOT_DISPLAY_STAY : 0)
                | (display_gpu != 0 ? SYS_BOOT_DISPLAY_GPU : 0)
                | (compositor_clipboard ? SYS_BOOT_DISPLAY_CLIPBOARD : 0),
            SYS_CAP_LEND);
    }
    int64_t input = cell_cap_clone(input_read, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    if (input < 0)
        fail("clone compositor Input");
    bool took = display_cap(input, SYS_BOOT_INPUT, 0, SYS_CAP_MOVE);
    if (tree != 0)
        tree_away = display_cap(tree, SYS_BOOT_TREE, 0, SYS_CAP_LEND);
    if (display_gpu != 0)
        tell_display(SYS_BOOT_GPU_CELL, display_owner, 0, NULL, display_gpu);
    say_cell(
        display_owner,
        !took ? "closed its boot Channel before it took its grants"
        : display_owner == home_cell
            ? "is Home: the Display and the Input"
            : "is the compositor: the Display and the Input");
}

static int64_t make_home_boot(int64_t end, int direct);

static void start_display(void) {
    display_name = binaries[display_owner].path;
    if (system_root.replies) {
        /* sys.desktop.root.Reply. Keep the gateway's read clone separate.
         * The supervisor can lend both originals, but cannot duplicate them. */
        struct sys_cap_slot   devices[2] = { { .tag = 1 }, { .tag = 1 } };
        uint32_t              rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER;
        struct sys_attachment caps[] = {
            { (uint64_t)display, rights, SYS_CAP_MOVE }, { (uint64_t)tree, rights, SYS_CAP_MOVE }
        };
        if (cell_msg_send_attached(
                system_root.replies, devices, sizeof devices, caps, 2, SYS_MSG_NOW)
            < 0)
            fail("cannot deliver desktop devices");
        display = tree = 0;
        return;
    }
    int64_t child = display_inbox();
    bool    direct = display_owner == home_cell;
    if (direct)
        child = make_home_boot(child, 1);
    display_owner = start_binary(display_owner, 0, child, ROLE_COMPOSITOR);
    if (direct)
        home_cell = display_owner;
    grant_display();
    for (int64_t k = 0; k < SYS_BOOT_BINARIES_MAX; k++) {
        if (plain(k)) {
            int64_t e0;
            pair_or_fail(&e0, &client_boot[k]);
            uint32_t flags = k == home_cell ? BOOT_CLIENT_HOME : 0;
            tell_display(SYS_BOOT_CLIENT, k, flags, binaries[k].path, e0);
        }
    }
}

/* The source cell (docs/source.md 6): its boot capability is its end of a
 * Channel whose other end the gateway gets in SOURCE, SEND and RECV each.
 * It runs under the label source whatever its binary's path, in a test
 * run as in a root's boot: the graph is its default store, whose id Bedrock
 * derives from the cell's name (bedrock/space.c, boot_space_id), so that one
 * name keeps one graph from boot to boot and makes it the same tree in
 * every Garden, which is what the replicator pairs (cell_store_tree_key).
 * Under a replicator it is an owner, as every cell is: its sync Channel is
 * where the replicator's notice arrives (docs/kvr.md 5). */
static int64_t build_jobs; /* the private Channel to the approved Source */
static bool    source_approved;
static int64_t home_prepare; /* loaned to each direct Home incarnation */
static bool    home_prepare_away;
static int64_t preparations; /* read end of the explicit preparation service */

static uint64_t build_now(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* Turn the image's compiler into a Program that any number of jobs start
 * from. PROGRAM_IMAGE checks its bytes against the boot manifest. An Image's
 * Memory is charged to init and has no writer, so copy them once. */
static bool compiler_prepare(void) {
    uint64_t    size = compiler_size;
    int64_t     mem = compiler;
    const void* from = cell_mem_map(mem, NULL);
    int64_t     writer = cell_mem_create((size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
    uint8_t*    to = writer < 0 ? NULL : cell_mem_map(writer, NULL);
    bool        copied = from && to && size >= sizeof(struct sys_program);
    compiler = 0;
    if (copied)
        memcpy(to, from, size);
    drop(mem);
    if (!copied) {
        if (writer > 0)
            drop(writer);
        return false;
    }
    struct sys_program  trailer;
    struct sys_image_id id;
    memcpy(&trailer, to + size - sizeof trailer, sizeof trailer);
    memcpy(id.code, trailer.key.code, 32);
    memcpy(id.binary, approved.compiler, 32);
    memcpy(compiler_boot, trailer.key.boot, 32);
    mem = cell_cap_clone(writer, SYS_RIGHT_READ);
    drop(writer);
    if (mem < 0)
        return false;
    int64_t image = hcall(
        SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&id, (uint64_t)mem, size, 0, 0);
    drop(mem);
    if (image < 0)
        return false;
    struct sys_program_row row = { .image = (uint64_t)image };
    int64_t                program = hcall(
        SYS_OP_PROGRAM_SELECT, instance_, (uintptr_t)&row, 1, (uintptr_t)&trailer.key, 0, 0);
    drop(image);
    if (program < 0)
        return false;
    compiler = program;
    return true;
}

/* Start the approved compiler on a Job from Source (cell/build_cache.h).
 * It gets its own share of memory and two Spaces that no label names and
 * that end with it. Source gets the Cell, so the job ends with either. */
static bool compiler_start(const struct sys_event* e) {
    if (!build_jobs || e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)build_jobs
        || e->size || e->ncaps != BUILD_JOB_CAPS)
        return false;
    static const char     name[] = "#compiler"; /* no person's label has a # */
    uint64_t              job[2] = { 0 };
    struct sys_attachment caps[2] = {
        { e->caps[0], SYS_RIGHT_READ, SYS_CAP_MOVE }, { e->caps[1], SYS_RIGHT_SEND, SYS_CAP_MOVE }
    };
    int64_t reply = (int64_t)e->caps[2];
    cell_msg_recv(build_jobs, 1);
    struct sys_cell_spawn a;
    memset(&a, 0, sizeof a);
    a.instance = (uint64_t)instance_;
    a.binary = (uint64_t)compiler;
    a.slot = SYS_CELL_ANY;
    a.ram_share = start_share;
    a.payload = (uintptr_t)job;
    a.bytes = sizeof job;
    a.caps = (uintptr_t)caps;
    a.ncaps = 2;
    memcpy(a.key.boot, compiler_boot, 32);
    memcpy(a.name, name, sizeof name);
    int64_t heap, store;
    int64_t r =
        !compiler
            ? INIT_E_COMPILER
            : cell_start_spaces(
                  instance_, name, sizeof name - 1, SYS_SPACE_OPEN_TEMPORARY, &heap, &store);
    if (r >= 0) {
        a.heap = (uint64_t)heap;
        a.store = (uint64_t)store;
        r = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 0, 0, 0, 0);
        if (r < 0) {
            drop(store);
            drop(heap);
        }
    }
    if (r < 0) {
        drop((int64_t)caps[0].handle);
        drop((int64_t)caps[1].handle);
        SAY("init: compiler refused: -");
        put_u64((uint64_t)-r);
        SAY("\n");
    }
    int64_t status = r < 0 ? r : 0;
    int64_t sent = cell_msg_send(
        reply, &status, sizeof status, r < 0 ? NULL : &r, r >= 0, SYS_MSG_NOW);
    if (sent < 0 && r >= 0)
        drop(r); /* Source gave up */
    drop(reply);
    return true;
}

static void source_catalog(void) {
    if (system_catalog) {
        struct sys_boot_message m = { .kind = SYS_BOOT_SYSTEM_ASSETS, .code = catalog_size };
        int64_t cap = cell_cap_clone(system_catalog, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
        if (cap < 0 || cell_msg_send(source_end, &m, sizeof m, &cap, 1, 0) < 0)
            fail("source public resource catalog");
    }
}

/* Give the approved Source its private job Channel. Direct boots and
 * root_binaries both start it from this private Memory. The grant is queued
 * before the gateway gets its Channel. */
static void grant_source(void) {
    const struct binary* b = &binaries[source_cell];
    struct sys_mem_info  info;
    const void*          bytes = cell_mem_map(b->mem, &info);
    uint8_t              digest[32];
    if (bytes && b->size <= info.size) {
        sha256(bytes, b->size, digest);
        source_approved = !memcmp(digest, approved.source, sizeof digest);
    }
    if (!source_approved) {
        SAY("init: builds withheld: source differs from the boot manifest\n");
        return;
    }
    if (compiler && !compiler_prepare())
        SAY("init: the compiler could not be prepared: only kept builds start\n");
    struct sys_boot_message m = { .kind = SYS_BOOT_BUILD };
    memcpy(m.path, active_toolchain, 32);
    int64_t jobs;
    pair_or_fail(&build_jobs, &jobs);
    cell_msg_recv(build_jobs, 1);
    struct sys_attachment cap = {
        .handle = (uint64_t)jobs,
        .rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV,
        .disposition = SYS_CAP_MOVE
    };
    if (cell_msg_send_attached(source_end, &m, sizeof m, &cap, 1, 0) < 0)
        fail("could not grant the build Channel");
}

static int64_t start_source(void) {
    int64_t child;
    pair_or_fail(&source_end, &child);
    if (source_asset_session) {
        struct sys_boot_message m = { .kind = SYS_BOOT_SOURCE_ASSETS };
        int64_t                 updates;
        source_asset_updates = cell_channel_create(
            1,
            SYS_RIGHT_SEND | SYS_RIGHT_RECV,
            SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            &updates);
        int64_t caps[] = { source_asset_session, updates };
        if (source_asset_updates < 0 || cell_msg_send(source_end, &m, sizeof m, caps, 2, 0) < 0)
            fail("source asset grant");
        cell_msg_recv(source_asset_updates, 1);
        source_asset_session = 0;
    }
    source_catalog();
    if (installation_granted)
        grant_source();
    int64_t index = start_binary(source_cell, 0, child, ROLE_SOURCE);
    if (ap_client) {
        int64_t source;
        pair_or_fail(&source, &ap_source);
        tell_or_fail(source_end, SYS_BOOT_PEER, source_cell, SOURCE_PEER_AP, NULL, source);
    } else if (peer_cell == source_cell) {
        tell_or_fail(source_end, SYS_BOOT_PEER, source_cell, 0, NULL, peer);
        peer_cell = NONE;
        peer = 0;
    }
    say_cell(index, "is the source cell: the source graph, its default store");
    return index;
}

static void start_gateway(void) {
    int64_t child;
    to_gateway = boot_channel(&child);
    gateway = start_binary(gateway, 0, child, ROLE_GATEWAY);
    /* Queue the services before letting the gateway read the agent port. */
    tell_or_fail(
        to_gateway,
        SYS_BOOT_INSTANCE,
        gateway,
        0,
        NULL,
        cell_cap_clone(instance_, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE));
    if (agent)
        tell_or_fail(to_gateway, SYS_BOOT_INPUT, gateway, SYS_BOOT_INPUT_WRITE, NULL, input_write);
    if (tree_read != 0) {
        tell_or_fail(to_gateway, SYS_BOOT_TREE, gateway, 0, NULL, tree_read);
    }
    int64_t theirs;
    if (!system_root.ready || system_root.managed) {
        requests = cell_channel_create(
            SYS_CHANNEL_DEPTH,
            SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            &theirs);
        if (requests < 0)
            fail("CHANNEL_CREATE");
        cell_msg_recv(requests, 1);
        tell_or_fail(to_gateway, SYS_BOOT_INIT, gateway, 0, NULL, theirs);
    } else if (agent) {
        system_root.halt = cell_channel_create(
            1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &theirs);
        struct sys_boot_message m = { .kind = SYS_BOOT_INIT, .send.tag = 1 };
        struct sys_attachment   grant = { (uint64_t)theirs, SYS_RIGHT_SEND, SYS_CAP_MOVE };
        if (system_root.halt > 0)
            cell_msg_recv(system_root.halt, 1);
        if (system_root.halt < 0
            || cell_msg_send_attached(to_gateway, &m, sizeof m, &grant, 1, 0) < 0)
            fail("gateway halt grant");
    }
    if (ap_setup && ap_client) {
        int64_t writer = cell_channel_create(
            SYS_CHANNEL_DEPTH,
            SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER,
            SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER,
            &ap_setup_reader);
        if (writer < 0)
            fail("AP setup Channel");
        struct sys_boot_message m = { .kind = SYS_BOOT_AP_SETUP, .cell = (uint32_t)quic_client };
        m.send.tag = 1;
        const struct sys_attachment grant = { (uint64_t)writer, SYS_RIGHT_SEND, SYS_CAP_MOVE };
        if (cell_msg_send_attached(to_gateway, &m, sizeof m, &grant, 1, 0) < 0)
            fail("the gateway's AP setup grant");
    }
    if (source_end != 0) {
        /* The writer alone can request a prepared entry. It conveys no
         * authority to edit source, manage cells or choose a boot. What is
         * held opens on a boot without a compiler too. */
        int64_t writer;
        preparations = cell_channel_create(
            SYS_CHANNEL_DEPTH, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &writer);
        if (preparations < 0)
            fail("preparation Channel");
        if (home_cell != NONE && home_cell == display_owner) {
            home_prepare = cell_cap_clone(writer, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER);
            if (home_prepare < 0)
                fail("Home preparation writer");
        }
        struct sys_boot_message m = {
            .kind = SYS_BOOT_SOURCE, .cell = (uint32_t)source_cell, .send.tag = 1, .gpu_send.tag = 1
        };
        struct sys_attachment caps[] = {
            { (uint64_t)writer, SYS_RIGHT_SAME, SYS_CAP_MOVE },
            { (uint64_t)source_end,
              system_root.ready ? SYS_RIGHT_SEND | SYS_RIGHT_RECV : SYS_RIGHT_SAME,
              SYS_CAP_MOVE }
        };
        if (cell_msg_send_attached(to_gateway, &m, sizeof m, caps, 2, 0) < 0)
            fail("Source and preparation grants");
        cell_msg_recv(preparations, 1);
        source_end = 0;
    }
    /* A root's home: a Channel between it and the gateway, the gateway's
     * end as a CLIENT naming the home, which the gateway serves as it
     * serves the agent port (src/sys/gateway.g); the home's end waits for
     * the home's start (start_home). Half the queue may hold requests
     * before a send from the home waits. In the other direction a single
     * gateway writer waits on a pending send, so a slow home leaves the
     * operator port available. Only the home gets this Channel. */
    if (home_cell != NONE && pair_of(SYS_CHANNEL_DEPTH / 2, &gateway_home, &home_gateway) < 0)
        fail("CHANNEL_CREATE");
    tell_or_fail(to_gateway, SYS_BOOT_AGENT, gateway, 0, NULL, agent);
    if (!agent)
        drop(input_write);
    say_cell(
        gateway,
        agent ? "is the gateway: the agent port, the Instance and the Input"
              : "is the local gateway for Home");
    agent = input_write = tree_read = 0;
}

/* Mark the GPU clients while the role indices still name binaries.
 * Without a display owner each plain binary gets a Channel as its boot
 * capability. Otherwise the display owner gets its Channel after DISPLAY
 * (grant_display). The llm cell gets one in its grant (start_llm). Each has
 * depth 0, so that a note of cell/gpu.h's that the other side cannot take
 * yet is a pending send, which a TAKEN ends, and never one more message
 * in a buffer that fills. */
static void gpu_clients(void) {
    for (int64_t k = 0; k < SYS_BOOT_BINARIES_MAX; k++) {
        binaries[k].gpu_client =
            (display_owner == NONE ? plain(k) : k == display_owner) || k == llm_cell;
    }
}

/* The GPU's cell (docs/m7.md 3, 4): the ring first, then the port's
 * Channel, after which vzrun's knock may arrive, with the number of its
 * clients, then a CLIENT message for each (gpu_clients). */
static void start_gpu(void) {
    int64_t child;
    to_gpu = boot_channel(&child);
    gpu_cell = start_binary(gpu_cell, 0, child, ROLE_GPU);
    struct sys_boot_message m;
    memset(&m, 0, sizeof m);
    m.kind = SYS_BOOT_GPU;
    m.gpu_send.tag = 1; /* the relay receives the duplex port as one Mailbox */
    m.flags = display_owner == NONE ? 0 : GPU_BOOT_DESKTOP;
    m.cell = (uint32_t)gpu_cell;
    for (int64_t k = 0; k < SYS_BOOT_BINARIES_MAX; k++) {
        m.code += binaries[k].gpu_client;
    }
    tell_or_fail(to_gpu, SYS_BOOT_GPU_RING, gpu_cell, 0, NULL, gpu_ring);
    struct sys_attachment port = { (uint64_t)gpu, SYS_RIGHT_SEND | SYS_RIGHT_RECV, SYS_CAP_MOVE };
    if (cell_msg_send_attached(to_gpu, &m, sizeof m, &port, 1, 0) < 0) {
        fail("a boot message to a cell init wires");
    }
    gpu = gpu_ring = 0;
    say_cell(gpu_cell, "holds the GPU: the ring and the GPU port");
    for (int64_t k = 0; k < SYS_BOOT_BINARIES_MAX; k++) {
        if (binaries[k].gpu_client && k != display_owner) {
            int64_t e0;
            if (pair_of(0, &e0, k == llm_cell ? &llm_gpu : &client_boot[k]) < 0)
                fail("CHANNEL_CREATE");
            tell_or_fail(to_gpu, SYS_BOOT_CLIENT, k, 0, binaries[k].path, e0);
            say_cell(k, "is a client of the GPU's cell");
        }
    }
}

/* Each grant becomes one private port of the session clipboard. Init alone
 * can attach the host or register a client; a provider stays connected when
 * the compositor is replaced. Payload layout is sys.clipboard.Grant. */
struct clipboard_grants {
    struct sys_cap_slot device, tx, rx;
    int64_t             slot;
};

static int clipboard_slot(int home) {
    if (home)
        return clipboard_busy[1] ? -1 : 1;
    for (int i = 2; i < CLIPBOARD_PEERS_MAX; i++) {
        if (!clipboard_busy[i])
            return i;
    }
    return -1;
}

static int64_t clipboard_grant(int64_t endpoint, int slot) {
    struct clipboard_grants grant = { .tx.tag = 1, .rx.tag = 1, .slot = slot };
    int64_t                 caps[2] = {
        cell_cap_clone(endpoint, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
        cell_cap_clone(endpoint, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE)
    };
    int64_t result = caps[0] < 0 ? caps[0] : caps[1];
    if (result >= 0)
        result = cell_msg_send(clipboard_admin, &grant, sizeof grant, caps, 2, 0);
    if (result < 0) {
        if (caps[0] >= 0)
            drop(caps[0]);
        if (caps[1] >= 0)
            drop(caps[1]);
    }
    drop(endpoint);
    return result;
}

static int64_t clipboard_client(int home) {
    int slot = clipboard_slot(home);
    if (slot < 0)
        return SYS_E_FULL;
    int64_t client, server;
    /* A producer parks on TAKEN beyond four buffered packets, before the queue fills. */
    int64_t result = pair_of(4, &client, &server);
    if (result < 0)
        return result;
    result = clipboard_grant(server, slot);
    if (result < 0) {
        drop(client);
        return result;
    }
    /* Only the service may return this slot, even if startup fails. */
    clipboard_busy[slot] = 1;
    return client;
}

static int64_t offer_clipboard(int64_t boot, int home) {
    int64_t client = clipboard_client(home);
    if (client < 0)
        return client;
    int64_t r = tell(boot, SYS_BOOT_CLIENT, clipboard, SYS_BOOT_CLIENT_CLIPBOARD, NULL, client, 0);
    if (r < 0)
        drop(client);
    return r;
}

/* Deliver the ordinary grant through a one-shot inbox created by init. Its only
 * receiver moves onto the current display boot channel without TRANSFER or DUPLICATE. */
static int64_t prepare_display_clipboard(void) {
    if (!clipboard_admin)
        return SYS_E_CLOSED;
    int64_t reader;
    int64_t writer = cell_channel_create(
        1, SYS_RIGHT_SEND, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER, &reader);
    if (writer < 0)
        return writer;
    int64_t result = offer_clipboard(writer, 0);
    drop(writer);
    if (result >= 0)
        return reader;
    drop(reader);
    return result;
}

static void deliver_display_clipboard(void) {
    int64_t                 reply = display_clipboard_reply;
    struct sys_boot_message m = {
        .kind = SYS_BOOT_CLIENT, .flags = SYS_BOOT_CLIENT_CLIPBOARD, .code = reply < 0 ? reply : 0
    };
    struct sys_attachment a = {
        .handle = (uint64_t)reply, .rights = SYS_RIGHT_RECV, .disposition = SYS_CAP_MOVE
    };
    uint32_t count = reply > 0 ? 1 : 0;
    if (sys_boot_slots(&m, count) != (int)count)
        fail("clipboard display reply slot");
    int64_t result = cell_msg_send_attached(to_display, &m, sizeof m, count ? &a : NULL, count, 0);
    if (result == SYS_E_FULL)
        return;
    if (result < 0 && reply > 0) {
        drop(reply);
        display_clipboard_reply = result == SYS_E_CLOSED ? 0 : result;
        return;
    }
    if (result < 0 && result != SYS_E_CLOSED)
        fail("refusal on the display boot channel");
    display_clipboard_reply = 0;
}

static void start_clipboard(void) {
    int64_t child;
    clipboard_admin = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &child);
    if (clipboard_admin > 0)
        cell_msg_recv(clipboard_admin, 1);
    if (clipboard_admin < 0)
        fail("clipboard administration Channel");
    clipboard = start_binary(clipboard, 0, child, ROLE_CLIPBOARD);
    if (clipboard_device != 0) {
        const struct clipboard_grants grant = { .device.tag = 1 };
        uint32_t                      rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE;
        int64_t bridge = cell_cap_clone(clipboard_device, rights | SYS_RIGHT_TRANSFER);
        const struct sys_attachment device = { (uint64_t)bridge, rights, SYS_CAP_MOVE };
        if (bridge < 0
            || cell_msg_send_attached(clipboard_admin, &grant, sizeof grant, &device, 1, 0) < 0)
            fail("could not grant the clipboard device to the session service");
    }
}

/* Init queues Home's typed grants (src/std/gateway.g). The first
 * gives a direct Home its display control and acknowledgement channels, or gives
 * a separate Home its scene channel. The second names the gateway and carries Home's
 * end of that channel (start_gateway), or no capability when there is no gateway.
 * Optional CLIENT grants carry the private session clipboard, the Garden AP account channel,
 * the vault's control channel, the llm cell's writer, the hosting service's,
 * the peer port and a vault compartment for what the port needs.
 * A packaged Home gets the reader at start. A source Home holds the
 * checked private reader and waits for Input after these grants. */
static int64_t home_pairs(void);

static void send_home_boot(int64_t mine, int64_t end, int direct) {
    if (direct) {
        struct init_home_control grant = { .control.tag = 1, .ready.tag = 1 };
        int64_t                  tx = cell_cap_clone(end, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER);
        struct sys_attachment    caps[] = {
            { (uint64_t)end, SYS_RIGHT_RECV, SYS_CAP_MOVE },
            { (uint64_t)tx, SYS_RIGHT_SEND, SYS_CAP_MOVE },
            { (uint64_t)home_prepare, SYS_RIGHT_SEND, SYS_CAP_LEND }
        };
        grant.prepare.tag = home_prepare != 0;
        if (tx < 0
            || cell_msg_send_attached(mine, &grant, sizeof grant, caps, home_prepare ? 3 : 2, 0)
                   < 0)
            fail("Home display control grant");
        home_prepare_away = home_prepare != 0;
    } else {
        tell_or_fail(mine, SYS_BOOT_CLIENT, display_owner, 0, display_name, end);
    }
    /* Name the gateway when it can start previews. In the other direction
     * connect_home still withholds the management identity of a G Home. */
    int64_t peer = home_gateway && requests ? gateway : NONE;
    tell_or_fail(
        mine,
        SYS_BOOT_CLIENT,
        peer,
        0,
        peer == NONE ? NULL : cell_of(peer)->launch.name,
        home_gateway);
    home_gateway = 0;
    if (clipboard_admin != 0 && offer_clipboard(mine, 1) < 0)
        fail("could not grant Home a clipboard port");
    if (home_account != 0) {
        tell_or_fail(
            mine, SYS_BOOT_CLIENT, quic_client, 0, binaries[quic_client].path, home_account);
        home_account = 0;
    }
    if (home_vault != 0) {
        tell_or_fail(mine, SYS_BOOT_CLIENT, vault, SYS_BOOT_CLIENT_VAULT, NULL, home_vault);
        home_vault = 0;
    }
    if (home_llm != 0) {
        tell_or_fail(mine, SYS_BOOT_CLIENT, llm_cell, SYS_BOOT_CLIENT_LLM, NULL, home_llm);
        home_llm = 0;
    }
    if (home_service != 0) {
        tell_or_fail(
            mine, SYS_BOOT_CLIENT, quic_client, SYS_BOOT_CLIENT_SERVICE, NULL, home_service);
        home_service = 0;
    }
    if (home_peer != 0) {
        /* Home links the projects it mounts itself. A clone, for the next Home. */
        int64_t port = cell_cap_clone(
            home_peer, SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        tell_or_fail(mine, SYS_BOOT_CLIENT, NONE, SYS_BOOT_CLIENT_PEER, NULL, port);
        int64_t pairs = home_pairs();
        if (pairs)
            tell_or_fail(mine, SYS_BOOT_CLIENT, vault, SYS_BOOT_CLIENT_PAIRS, NULL, pairs);
    }
    drop(mine);
}

static int64_t make_home_boot(int64_t end, int direct) {
    int64_t child;
    int64_t mine = boot_channel(&child);
    send_home_boot(mine, end, direct);
    return child;
}

static void start_home(void) {
    int64_t child = make_home_boot(client_boot[home_cell], 0);
    client_boot[home_cell] = 0;
    start_binary(home_cell, SYS_CELL_CLIENT, child, ROLE_HOME);
    if (cell_of(home_cell) == NULL) { /* Bedrock refused it, busy, as start_binary said */
        return;
    }
    say_cell(
        home_cell,
        gateway != NONE ? "is the home: the compositor's client, with a Channel to the gateway"
                        : "is the home: the compositor's client, with no gateway");
}

/* A grant to the vault, on its boot Channel (src/sys/vault.g, Grant): the
 * unlock source's Channel, a client's compartment or Home's control
 * Channel, as the vault's two directions of its end. */
struct vault_grant {
    int64_t             kind, slot;
    struct sys_cap_slot tx, rx;
    char                label[SYS_BOOT_PATH_MAX];
    struct sys_cap_slot fs_notice;
};
#define VAULT_GRANT_PORT       1
#define VAULT_GRANT_ACCOUNT    2
#define VAULT_GRANT_CONTROL    3
#define VAULT_GRANT_END        4
#define VAULT_GRANT_ERASE      5
#define VAULT_GRANT_PROGRAM    6
#define VAULT_GRANT_SELECTION  7
#define VAULT_GRANT_NOTIFY     8
#define VAULT_GRANT_OPEN       9
#define VAULT_GRANT_FILESYSTEM 10

/* end goes to the vault as a clone with SEND and one with RECV and is
 * dropped; 0 sends the grant bare, which says of the port that there is
 * none. 0, or the error with end dropped all the same. */
static int64_t vault_grant(int64_t kind, int64_t end, const char* label, int slot) {
    struct vault_grant g = { .kind = kind, .slot = slot };
    int64_t            caps[3] = { 0 };
    int64_t            r = 0;
    if (label != NULL)
        memcpy(g.label, label, length(label, sizeof g.label - 1));
    if (end != 0) {
        g.tx.tag = g.rx.tag = 1;
        caps[0] = cell_cap_clone(end, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        caps[1] = cell_cap_clone(end, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        r = caps[0] < 0 ? caps[0] : caps[1] < 0 ? caps[1] : 0;
    }
    uint32_t n = end != 0 ? 2 : 0;
    if (kind == VAULT_GRANT_FILESYSTEM) {
        cell_assert(end && fs_notice_pending);
        g.fs_notice.tag = 1;
        caps[n++] = fs_notice_pending;
        fs_notice_pending = 0;
    }
    if (r == 0)
        r = cell_msg_send(to_vault, &g, sizeof g, caps, n, 0);
    if (r < 0) {
        if (caps[0] > 0)
            drop(caps[0]);
        if (caps[1] > 0)
            drop(caps[1]);
        if (caps[2] > 0)
            drop(caps[2]);
    }
    drop(end);
    return r < 0 ? r : 0;
}

static int vault_place(const char* label) {
    int free = -1;
    for (int i = ap_client && quic_client != NONE ? 1 : 0; i < VAULT_CLIENTS; i++) {
        if (vault_clients[i].label[0]
            && !memcmp(vault_clients[i].label, label, length(label, SYS_BOOT_PATH_MAX) + 1))
            return vault_ending & (1u << i) ? SYS_E_BUSY : i;
        if (!vault_clients[i].label[0] && !(vault_ending & (1u << i)) && free < 0)
            free = i;
    }
    return free < 0 ? SYS_E_FULL : free;
}

/* END and the next grant are ordered on init's Channel, even when the
 * old reader was waiting for unlock or its peer never read the boot. */
static void end_vault_client(int slot) {
    if (vault_clients[slot].server) {
        drop(vault_clients[slot].server);
    } else if (to_vault) {
        int64_t r = vault_grant(VAULT_GRANT_END, 0, NULL, slot);
        if (r == SYS_E_FULL) {
            vault_ending |= 1u << slot;
            return;
        }
        if (r < 0 && r != SYS_E_CLOSED)
            fail("ending a vault client");
    }
    vault_ending &= ~(1u << slot);
    memset(&vault_clients[slot], 0, sizeof vault_clients[slot]);
}

/* Publish only after Bedrock has started the exact incarnation. finish stops a
 * cell whose wiring fails. Match both parts of the target. */
static int64_t wire_vault_client(int64_t cell, uint64_t incarnation) {
    for (int i = 0; i < VAULT_CLIENTS; i++) {
        struct vault_client* v = &vault_clients[i];
        if (v->server && v->cell == cell && v->incarnation == incarnation) {
            int64_t r = vault_grant(VAULT_GRANT_PROGRAM, v->server, v->label, i);
            v->server = 0;
            if (r < 0)
                memset(v, 0, sizeof *v);
            return r;
        }
    }
    return SYS_E_CLOSED;
}

/* The secrets this Garden shares with other Gardens, for the Home that holds
 * the peer port (docs/vault.md). It is one of the vault's program slots, under
 * a label that no operator can start or retire (it has a '#'), so every Home
 * finds the same items. A trial Home gets none. Neither does one without an
 * open slot or a vault, and it then pairs with nobody. */
#define PAIRS_LABEL "#pairs"
static int64_t home_pairs(void) {
    if (!to_vault || root_slot == SYS_BOOT_SLOT_TRIAL)
        return 0;
    int place = vault_place(PAIRS_LABEL);
    if (place < 0)
        return 0;
    struct vault_client* v = &vault_clients[place];
    /* The Home before this one had the slot. Its reader is over. */
    if (v->label[0] && vault_grant(VAULT_GRANT_END, 0, NULL, place) < 0)
        return 0;
    memcpy(v->label, PAIRS_LABEL, sizeof PAIRS_LABEL);
    v->cell = NONE; /* no cell's exit frees it */
    int64_t client, server;
    if (pair(&client, &server) < 0)
        return 0;
    if (vault_grant(VAULT_GRANT_PROGRAM, server, PAIRS_LABEL, place) < 0) {
        drop(client);
        return 0;
    }
    return client;
}

static int64_t program_link(
    int64_t                end,
    uint32_t               delegate,
    struct sys_cap_slot    slots[2],
    struct sys_attachment* caps,
    uint32_t*              count) {
    for (unsigned i = 0; i < 2; i++) {
        uint32_t rights = (i == 0 ? SYS_RIGHT_SEND : SYS_RIGHT_RECV) | delegate;
        int64_t  copy = cell_cap_clone(end, rights | SYS_RIGHT_TRANSFER);
        if (copy < 0)
            return copy;
        slots[i].tag = 1;
        caps[(*count)++] = (struct sys_attachment){ (uint64_t)copy, rights, SYS_CAP_MOVE };
    }
    return 0;
}

static int64_t program_prepare(
    int64_t scene, uint32_t flags, const char* label, struct program_offer* o) {
    o->slot = -1;
    if (flags & INIT_START_VAULT) {
        if (!to_vault)
            return SYS_E_CLOSED;
        int place = vault_place(label);
        if (place < 0)
            return place;
        if (vault_clients[place].label[0])
            return SYS_E_BUSY;
        o->slot = place;
    }
    int64_t r = 0;
    /* The caller keeps scene for retry. Only scene may leave the child. */
    if (r >= 0 && scene)
        r = program_link(scene, SYS_RIGHT_DELEGATE, o->value.scene, o->caps, &o->count);
    if (r >= 0 && (flags & INIT_START_CLIPBOARD)) {
        int64_t client = clipboard_client(0);
        if (client < 0)
            r = client;
        else {
            r = program_link(client, 0, o->value.clipboard, o->caps, &o->count);
            drop(client);
        }
    }
    if (r >= 0 && (flags & INIT_START_VAULT)) {
        int64_t client;
        r = pair(&client, &o->server);
        if (r >= 0) {
            r = program_link(client, 0, o->value.vault, o->caps, &o->count);
            drop(client);
        }
    }
    if (r < 0)
        offer_drop(o);
    else
        o->ready = true;
    return r;
}

/* Home's control Channel to the vault: Home's end in home_vault until its
 * boot carries it (send_home_boot). A vault that has ended gives none, and
 * neither does one whose boot endpoint is closed: its cell ended and its
 * ENDED is still queued. The run goes on without it, as after role_ended.
 * A full queue leaves no offer behind; recovery can try again. */
static int64_t vault_control(void) {
    int64_t end;
    if (to_vault == 0 || system_root.ready)
        return 0; /* A source-selected Home never receives vault control. */
    pair_or_fail(&home_vault, &end);
    int64_t r = vault_grant(VAULT_GRANT_CONTROL, end, NULL, 0);
    if (r < 0) {
        drop(home_vault);
        home_vault = 0;
        if (r == SYS_E_CLOSED) {
            SAY("init: the vault has ended: Home has no control Channel to it\n");
            return 0;
        }
    }
    return r;
}

/* Move a writer to the vault, with only SEND on delivery. */
static void vault_writer_grant(int64_t kind, int64_t end) {
    struct vault_grant          g = { .kind = kind, .tx.tag = 1 };
    const struct sys_attachment grant = { (uint64_t)end, SYS_RIGHT_SEND, SYS_CAP_MOVE };
    if (cell_msg_send_attached(to_vault, &g, sizeof g, &grant, 1, 0) < 0)
        fail("the vault's writer grant");
}

/* The vault starts before AP. Its boot Channel holds the unlock source first,
 * followed by any store selection, AP compartment and Home control grants.
 * All are queued before the start: the run goes on without a vault, and one
 * that ends at once takes them with it as one that ends later does. */
static void start_vault(void) {
    int64_t child, end;
    to_vault = boot_channel(&child);
    if (vault_grant(VAULT_GRANT_PORT, vault_port, NULL, 0) < 0)
        fail("the vault's unlock source");
    vault_port = 0;
    if (owner_select) {
        vault_writer_grant(VAULT_GRANT_SELECTION, owner_select);
        vault_writer_grant(VAULT_GRANT_NOTIFY, owner_admit);
        owner_select = owner_admit = 0;
    }
    if (fs_vault_pending) {
        if (vault_grant(VAULT_GRANT_FILESYSTEM, fs_vault_pending, "fs", 0) < 0)
            fail("the filesystem's vault compartment");
        fs_vault_pending = 0;
    }
    if (ap_client) {
        if (!ap_setup) {
            pair_or_fail(&end, &vault_open_reader);
            vault_writer_grant(VAULT_GRANT_OPEN, end);
        }
        pair_or_fail(&ap_vault, &end);
        if (vault_grant(VAULT_GRANT_ACCOUNT, end, "gardenap", 1) < 0)
            fail("the AP client's compartment");
    }
    if (home_cell != NONE && vault_control() < 0)
        fail("the vault's initial control grant");
    vault = start_binary(vault, 0, child, ROLE_VAULT);
    say_cell(vault, "is the vault: the unlock source and compartment Channels");
}

/* Home's right to open conversations with the llm cell, a clone in home_llm
 * until its boot carries it (send_home_boot). When the cell has ended, Home
 * starts without it. */
static void llm_client(void) {
    if (llm_models == 0)
        return;
    home_llm = cell_cap_clone(llm_models, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    if (home_llm < 0)
        fail("Home's clone of the llm cell's Channel");
}

/* Home's right to ask the AP client for the hosting service. The AP client
 * names the account and the service. Home can name neither. */
static void service_client(void) {
    if (service_opens == 0)
        return;
    home_service = cell_cap_clone(service_opens, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    if (home_service < 0)
        fail("Home's clone of the service Channel");
}

/* The llm cell (docs/llm_plan.md): its Channel to the GPU's cell
 * (start_gpu) and the reader of the conversations opened with it, in one
 * struct llm_grant queued before the cell starts (start_vault). Its model
 * is a blob constant, which the start places as any program's
 * (place_blobs): a store without the blob, or a start Bedrock refuses as
 * busy, starts no cell, as start_binary says, and the role is gone, as
 * after role_ended: Home starts with no Channel to it, and the outside
 * agent answers its threads. wire forgets the role's slot once the plain
 * binaries have started. */
static void start_llm(void) {
    int64_t child, opens;
    int64_t mine = boot_channel(&child);
    llm_models = cell_channel_create(
        LLM_OPENS_DEPTH,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &opens);
    if (llm_models < 0)
        fail("CHANNEL_CREATE");
    const struct llm_grant g = { .opens.tag = 1, .gputx.tag = 1, .gpurx.tag = 1 };
    int64_t                caps[3] = {
        opens,
        cell_cap_clone(llm_gpu, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
        cell_cap_clone(llm_gpu, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE)
    };
    if (caps[1] < 0 || caps[2] < 0 || cell_msg_send(mine, &g, sizeof g, caps, 3, 0) < 0)
        fail("the llm cell's grant");
    drop(mine);
    drop(llm_gpu);
    llm_gpu = 0;
    start_binary(llm_cell, 0, child, ROLE_LLM);
    if (cell_of(llm_cell) == NULL) { /* start_binary dropped the grant with child */
        drop(llm_models);
        llm_models = 0;
        return;
    }
    if (home_cell != NONE)
        llm_client();
    say_cell(llm_cell, "is the llm cell: the GPU and the Channel for conversations");
}

/* The AP client's grants (src/sys/ap.g, Boot): the QUIC service, the source
 * Channel's two directions, the optional setup Channel, Home's account Channel's two
 * and the blob requests in its boot message, then its compartment Channel's
 * two, the optional selected-store control and notification handles and the
 * reader of Home's requests for the hosting service in a second message.
 * Each message uses the same ten option slots. */
#define AP_BOOT_SLOTS    10
#define AP_FIRST_GRANTS  7
#define AP_SECOND_GRANTS 6
_Static_assert(
    AP_FIRST_GRANTS <= SYS_MSG_CAPS && AP_SECOND_GRANTS <= SYS_MSG_CAPS,
    "the AP client's boot message moves its grants");

/* The second message carries the compartment, optional store controls, and
 * the built-in profile's one-shot notification when the vault opens. */
static void ap_compartment(int64_t boot) {
    struct sys_cap_slot   slots[AP_BOOT_SLOTS] = { [7].tag = 1, [8].tag = 1 };
    struct sys_attachment grants[AP_SECOND_GRANTS];
    uint32_t              n = 0;
    if (ap_control) {
        slots[1].tag = slots[2].tag = 1;
        grants[n++] = (struct sys_attachment){ (uint64_t)ap_control, SYS_RIGHT_SEND, SYS_CAP_MOVE };
        grants[n++] =
            (struct sys_attachment){ (uint64_t)ap_selection, SYS_RIGHT_RECV, SYS_CAP_MOVE };
    }
    if (vault_open_reader) {
        slots[3].tag = 1;
        grants[n++] =
            (struct sys_attachment){ (uint64_t)vault_open_reader, SYS_RIGHT_RECV, SYS_CAP_MOVE };
        vault_open_reader = 0;
    }
    int64_t tx = cell_cap_clone(ap_vault, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    int64_t rx = cell_cap_clone(ap_vault, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    if (tx < 0 || rx < 0)
        fail("the AP client's vault grant");
    grants[n++] = (struct sys_attachment){ (uint64_t)tx, SYS_RIGHT_SAME, SYS_CAP_MOVE };
    grants[n++] = (struct sys_attachment){ (uint64_t)rx, SYS_RIGHT_SAME, SYS_CAP_MOVE };
    if (service_reader) {
        slots[9].tag = 1;
        grants[n++] =
            (struct sys_attachment){ (uint64_t)service_reader, SYS_RIGHT_RECV, SYS_CAP_MOVE };
        service_reader = 0;
    }
    if (cell_msg_send_attached(boot, slots, sizeof slots, grants, n, 0) < 0)
        fail("the AP client's compartment and store Channels");
    ap_control = ap_selection = 0;
    drop(ap_vault);
    ap_vault = 0;
}

/* The QUIC provider, then its client. Each one's grants are queued before it
 * starts (start_vault). */
static void start_quic(void) {
    int64_t child, service, client;
    int64_t boot = boot_channel(&child);
    service = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &client);
    if (service < 0) {
        fail("the QUIC service Channel");
    }
    const struct quic_grants m = { 0 };
    int64_t                  caps[] = {
        cell_cap_clone(udp, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
        cell_cap_clone(udp, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE),
        service
    };
    if (caps[0] < 0 || caps[1] < 0 || cell_msg_send(boot, &m, sizeof m, caps, 3, 0) < 0) {
        fail("the QUIC provider grants");
    }
    drop(udp);
    udp = 0;
    drop(boot);
    start_binary(quic, 0, child, ROLE_QUIC);
    if (!ap_source) {
        start_binary(quic_client, 0, client, ROLE_GARDENAP);
        return;
    }
    /* Account provisioning is independent of desktop clipboard access. */
    int64_t inbox;
    boot = boot_channel(&inbox);
    struct sys_cap_slot slots[AP_BOOT_SLOTS] = { { .tag = 1 }, { .tag = 1 }, { .tag = 1 } };
    int64_t             grants[AP_FIRST_GRANTS] = {
        client,
        cell_cap_clone(ap_source, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
        cell_cap_clone(ap_source, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE)
    };
    uint32_t count = 3;
    if (ap_setup_reader) {
        slots[3].tag = 1;
        grants[count++] = ap_setup_reader;
        ap_setup_reader = 0;
    }
    if (home_cell != NONE) {
        int64_t account;
        pair_or_fail(&home_account, &account);
        slots[4].tag = slots[5].tag = 1;
        grants[count++] = cell_cap_clone(account, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        grants[count++] = cell_cap_clone(account, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        drop(account);
        /* One conversation at a time, so one request waits at most. */
        service_opens = cell_channel_create(
            1,
            SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
            SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            &service_reader);
        if (service_opens < 0)
            fail("the hosting service's Channel");
        service_client();
    }
    if (blob_requests) {
        slots[6].tag = 1;
        grants[count++] = cell_cap_clone(blob_requests, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        drop(blob_requests);
        blob_requests = 0;
    }
    struct sys_attachment attachments[AP_FIRST_GRANTS];
    for (uint32_t i = 0; i < count; i++) {
        if (grants[i] < 0)
            fail("AP client grant");
        attachments[i] =
            (struct sys_attachment){ (uint64_t)grants[i], SYS_RIGHT_SAME, SYS_CAP_MOVE };
    }
    if (slots[3].tag)
        attachments[3].rights = SYS_RIGHT_RECV;
    if (cell_msg_send_attached(boot, slots, sizeof slots, attachments, count, 0) < 0)
        fail("AP client boot");
    ap_compartment(boot);
    drop(ap_source);
    ap_source = 0;
    start_binary(quic_client, 0, inbox, ROLE_GARDENAP);
    if (home_cell != NONE)
        to_ap = boot;
    else
        drop(boot);
}

/* An eager Home can already have queued its first cell-list request.
 * The gateway may serve it once every boot or recovery client is visible to INSTANCE_INSPECT. */
static void connect_home(void) {
    if (gateway_home != 0) {
        tell_or_fail(
            to_gateway,
            SYS_BOOT_CLIENT,
            system_root.ready ? NONE : home_cell,
            0,
            NULL,
            gateway_home);
        gateway_home = 0;
    }
}

/* An ordinary Attach introduces a pinned or public session. On the public
 * root an acknowledged blob Attach requests one reply: its grant or size,
 * or, with a page endpoint, admission to serve that range. */
static int64_t fs_session_open(
    int64_t                       root,
    const uint8_t*                blob,
    bool                          acknowledge,
    int64_t*                      pager,
    const struct installed_range* range) {
    int64_t server, client;
    int64_t r = pair(&server, &client);
    if (r < 0)
        return r;
    /* std.fs.Attach and std.fs.Access. Init opens only ordinary and payload sessions. */
    enum { FS_ORDINARY = 0, FS_PAYLOAD = 1, FS_READ_ONLY = 2 };
    struct {
        int64_t             rx, tx;
        uint8_t             access, blob[32], acknowledge, pad[6];
        int64_t             scope;
        struct sys_cap_slot pages;
    } attach = { .access = blob ? FS_PAYLOAD : FS_ORDINARY, .acknowledge = acknowledge };
    _Static_assert(sizeof(attach) == 80, "std.fs.Attach");
    if (blob)
        memcpy(attach.blob, blob, sizeof attach.blob);
    int64_t caps[3] = {
        cell_cap_clone(server, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE),
        cell_cap_clone(server, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
    };
    r = caps[0] < 0 ? caps[0] : caps[1];
    if (r >= 0 && range) {
        attach.scope = -(int64_t)range->length;
        attach.pages.tag = 1;
        r = caps[2] = cell_cap_clone(range->receive, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    } else if (r >= 0 && pager) {
        *pager = cell_channel_create(
            SYS_CHANNEL_DEPTH,
            SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
            SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            &caps[2]);
        r = *pager;
        attach.pages.tag = 1;
    }
    if (r >= 0)
        r = cell_msg_send(root, &attach, sizeof attach, caps, pager || range ? 3 : 2, SYS_MSG_NOW);
    drop(server);
    if (r >= 0)
        return client;
    if (range && caps[0] >= 0 && caps[1] >= 0 && caps[2] > 0)
        drop(caps[2]);
    if (pager && *pager > 0) {
        drop(*pager);
        drop(caps[2]);
    }
    if (caps[0] > 0)
        drop(caps[0]);
    if (caps[1] > 0)
        drop(caps[1]);
    drop(client);
    return r;
}

/* Installed range inboxes outlive any one filesystem. Open them before
 * sealing a boot Image. Until a mount, closing a page reply gives the
 * reader the same empty slice as a descriptor without a pager. */
static void prepare_installed_ranges(bool before_mount) {
    if (installed_count)
        return;
    const uint8_t* row = catalog.entries;
    for (uint32_t i = 0; i < catalog.count; i++, row += sizeof(struct cell_asset_entry)) {
        struct cell_asset_entry e;
        memcpy(&e, row, sizeof e);
        if (!(e.length & CELL_ASSET_DESCRIPTOR))
            continue;
        cell_assert(installed_count < CELL_ASSET_RANGES_MAX);
        struct installed_range* range = &installed[installed_count++];
        memcpy(range->id, e.blob, 32);
        range->length = e.length ^ CELL_ASSET_DESCRIPTOR;
        range->send = cell_channel_create(
            SYS_CHANNEL_DEPTH,
            SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
            SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            &range->receive);
        if (range->send < 0)
            fail("installed range inbox");
        if (before_mount)
            cell_msg_recv(range->receive, 1);
    }
}

static void serve_installed_ranges(void) {
    prepare_installed_ranges(false);
    for (uint32_t i = 0; i < installed_count; i++) {
        struct installed_range* range = &installed[i];
        if (cancel_reply(range->receive) < 0)
            fail("release installed range inbox");
        int64_t r = fs_session_open(blob_fs_root, range->id, false, NULL, range);
        if (r < 0)
            fail("installed range receiver");
        drop(r);
    }
}

static int64_t fs_payload_boot(int64_t root) {
    int64_t child, caps[2];
    int64_t client = fs_session(root, fs_payload);
    if (client < 0)
        fail("fs payload session");
    caps[0] = cell_cap_clone(client, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    caps[1] = cell_cap_clone(client, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    int64_t boot = boot_channel(&child);
    /* std.fs.Session holds both optional channel ends and starts idle. */
    const struct {
        struct sys_cap_slot tx, rx;
        uint64_t            busy;
    } session = { .tx.tag = 1, .rx.tag = 1 };
    if (caps[0] < 0 || caps[1] < 0 || cell_msg_send(boot, &session, sizeof session, caps, 2, 0) < 0)
        fail("fs payload grant");
    drop(boot);
    drop(client);
    return child;
}

static void prepare_roles(void) {
    if (vault != NONE) {
        binaries[vault].private_store = true;
        if (!init_data) {
            init_data = cell_set_root(cell_palloc(sizeof *init_data));
            memcpy(init_data->vault_label, binaries[vault].path, SYS_BOOT_PATH_MAX);
            if (cell_commit(&cell_heap, 1, SYS_COMMIT_SYNC) < 0)
                fail("record the vault's data label");
        }
        memcpy(binaries[vault].path, init_data->vault_label, SYS_BOOT_PATH_MAX);
    }
    system_labels();
    /* A local Home gateway has no inspector. Without this loan the
     * compositor can skip the tree and the second, HDR readback.
     * The source supervisor still receives the pair of devices. */
    if (display_owner != NONE && gateway != NONE && (agent || system_root.ready)) {
        tree = cell_mem_create(SYS_TREE_SIZE);
        tree_read = tree < 0 ? -1 : cell_cap_clone(tree, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
        if (tree_read < 0) {
            fail("the tree object");
        }
        SAY("init: the tree object: the compositor writes it, the gateway reads it\n");
    }
    if (gpu_cell != NONE)
        gpu_clients();
}

static void wire_session(void);

static int64_t start_filesystem(void) {
    pair_or_fail(&blob_fs_root, &blob_fs_accept); /* sessions for public blobs: init's, source's */
    if (ap_client)
        pair_or_fail(&blob_provider, &blob_requests);
    pair_or_fail(&fs_root, &fs_accept);
    int64_t boot = fs_boot();
    if (boot < 0)
        fail("prepare filesystem boot");
    int64_t index = start_binary(fs, 0, boot, ROLE_FS);
    serve_installed_ranges();
    fs_started = cell_ticks();
    if (source_cell != NONE) {
        source_asset_session = fs_session(blob_fs_root, NULL);
        if (source_asset_session < 0)
            fail("source filesystem session");
    }
    if (private_program_assets)
        catalog_assets(pending_program_assets & private_program_assets);
    return index;
}

static void wire(void) {
    prepare_roles();
    if (replicator != NONE) {
        if (ap_client)
            start_paired_replicator();
        else
            start_replicator();
    }
    if (fs != NONE)
        start_filesystem();
    /* The replicator, fs and source are the bootstrap closure. Other roles
     * may consume resources, including a separate compositor or fsclient. */
    if (source_cell != NONE)
        start_source();
    if (fs_client != NONE) {
        int64_t grant =
            fs_pinned
                ? fs_payload_boot(fs_root)
                : cell_cap_clone(fs_root, SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        if (grant < 0)
            fail("fs root grant");
        start_binary(fs_client, 0, grant, ROLE_PLAIN);
    }
    wire_session();
}

/* The packaged line and the source slot have selected their programs.
 * Only the display and its graphical clients are replaced on a fault. */
static void wire_session(void) {
    if (clipboard != NONE)
        start_clipboard();
    if (gpu_cell != NONE)
        start_gpu();
    if (display_owner != NONE && display_owner != home_cell)
        start_display();
    if (gateway != NONE)
        start_gateway();
    if (vault != NONE) {
        start_vault();
    }
    if (llm_cell != NONE) {
        start_llm();
    }
    if (quic != NONE) {
        start_quic();
    }
    if (peer_cell != NONE) {
        if (fs_pair[0].scope) {
            int64_t child, admin = boot_channel(&child);
            int64_t caps[] = { peer, fs_peer_local };
            /* sys.fs.transport.Boot */
            struct {
                struct sys_cap_slot port, owner;
            } boot = { .port.tag = 1, .owner.tag = 1 };
            if (cell_msg_send(admin, &boot, sizeof boot, caps, 2, 0) < 0)
                fail("filesystem peer boot");
            drop(admin);
            fs_peer_local = 0;
            start_binary(peer_cell, 0, child, ROLE_PLAIN);
        } else
            start_binary(peer_cell, 0, peer, ROLE_PLAIN);
        peer = 0;
        say_cell(peer_cell, "holds the peer Channel: the other Garden, through the peer port");
    }
    if (home_cell != NONE && display_owner == home_cell)
        start_display();
    /* The boot Channel of docs/m1.md 2.1: without a compositor and without
     * a GPU's cell, whose clients the plain binaries then are, binaries 0 and
     * 1, when neither has a role, each hold one end as their boot endpoint,
     * as Bedrock gave them in the bare form. */
    if (display_owner == NONE && gpu_cell == NONE && plain(0) && plain(1)) {
        pair_or_fail(&client_boot[0], &client_boot[1]);
        SAY("init: boot channel: cell 0 holds endpoint 0, cell 1 holds endpoint 1\n");
    }
    for (int64_t k = 0; k < SYS_BOOT_BINARIES_MAX; k++) {
        if (plain(k) && k == home_cell) {
            start_home();
        } else if (plain(k)) {
            start_binary(k, to_display != 0 ? SYS_CELL_CLIENT : 0, client_boot[k], ROLE_PLAIN);
            client_boot[k] = 0;
        }
    }
    /* An llm cell that did not start (start_llm) holds no slot: from here
     * a slot is the role's only while the cell runs, as after role_ended. */
    if (llm_cell != NONE && cell_of(llm_cell) == NULL)
        llm_cell = NONE;
    if (!system_root.replies)
        connect_home();
    /* What no role took: nobody holds the Display or reads the Input. */
    if (display_owner == NONE) {
        drop(display);
        drop(input_read);
        display = input_read = 0;
    }
    if (system_root.replies) {
        home_cell = display_owner = NONE; /* Waiting for the G supervisor's start. */
        if (!fs_consent[0]) {
            home_peer = peer; /* An installed Home links the projects a person shares. */
            peer = 0;
        }
    }
    if (!build_jobs) { /* No verified Source has a use for the compiler. */
        drop(compiler);
        compiler = 0;
    }
    drop(input_write);
    drop(agent);
    /* A replacement invitation cell receives fresh ends of the same operator port. */
    if (!fs_consent[0]) {
        drop(peer);
        peer = 0;
    }
    drop(gpu);
    drop(gpu_ring);
    input_write = agent = gpu = gpu_ring = 0;
}

/* ---- The binary cache (docs/source.md 9) -------------------------------- */

/* Init's default store, root 0, a plain map, so that the replicator leaves
 * it alone (docs/kvr.md 3). Its keys and values are docs/store.md, "The
 * binary cache": 'i' and a binary's SHA-256 to a struct binary_entry, which
 * names the private Space of this store that holds the binary's bytes; 'p'
 * and a name to a pinned hash; 'r' (shared banks 'A' and 'B') and a build binding to the previous
 * source header. An entry and its Space are committed
 * together where a binary is stored (draft_commit), and what else changed
 * at a COLLECT and a HALT (cache_commit). */

/* The cache's two caps, which bound the writes that add, a binary stored
 * and a pin (room). The binaries' bytes together, BINARY_CACHE_BYTES: each
 * is in a Space of its own, so nothing of the store's bounds them sooner.
 * And BINARY_CACHE_BLOCKS of the store itself in use, which holds the
 * entries, the pins and the compiled rows: well under the 512 MiB a store
 * may grow to, since a store is mapped whole and one that fills to its
 * last block cannot be compacted again. At either cap init collects, which
 * compacts, when something may have become garbage since the last
 * collection, and refuses the write when the cache is still at the cap. A
 * delete, an unpin or the drop of a corrupt entry, is never refused by a
 * cap: it needs a page, the store may grow to 256 blocks, and it is what
 * makes room. A write takes at most one block more (docs/kv.md 3, room),
 * and the store may grow past the cap for a compaction's copy, so a
 * compaction always has room. */
#define BINARY_CACHE_BYTES  (SYS_U64(1) << 30)
#define BINARY_CACHE_BLOCKS 32
/* Explicit pins and the app/<label> pin written by START share this table.
 * They root cached binaries alongside running cells and boot slots. */
#define PINS_MAX 64
/* The binary objects: a pool of frozen Memory objects keyed by the hash
 * of the binary each holds. A binary is filled into a new object of its
 * own size, a READ capability cloned and the WRITE one dropped, so that
 * the object has no writer and Bedrock maps its code into every cell that
 * runs it instead of copying it (bedrock/cell.c, cell_binary_shared). Bedrock
 * names the object for each cell's life, because a CELL_FORK starts from it
 * again, and gives a spawned cell its parent's object, which the spawned
 * cell may outlive. So an object is dropped only when no cell runs from
 * it, and Bedrock says so exactly: it holds the object once for every such
 * cell, started or spawned, from where the cell is made to where it ends,
 * so the object's count of capabilities is more than init's own to it
 * (objects_held). A dropped object is freed by Bedrock with its last
 * capability; a slot whose object is dropped takes the next binary. */
#define OBJECTS_MAX 16
/* A bound on any walk of the store: an entry takes 64 bytes of a leaf at
 * least, its node's header, its slot and a key of 33 bytes or a short one. */
#define ENTRIES_MAX ((uint64_t)KV_PAGES_MAX * (KV_PAGE_SIZE / 64))

struct object {
    uint8_t  hash[SHA256_SIZE]; /* the binary it holds */
    int64_t  mem;               /* no WRITE, frozen; 0 for an empty slot */
    uint64_t size;              /* the binary's bytes; 0 for an empty slot */
    uint64_t last_use;          /* the start that last took it */
};
static struct object objects[OBJECTS_MAX];
static uint64_t      starts; /* the clock of last_use */
_Static_assert(OBJECTS_MAX < UINT8_MAX, "1 + an object's index fits a record's from");

struct pin {
    uint8_t  hash[SHA256_SIZE];
    uint8_t  root[SHA256_SIZE]; /* a saved program's root binary, else hash: what a listing names */
    uint32_t len;
    char     name[INIT_PIN_NAME_MAX + 8];
};
/* Live pins first, followed by names still to delete from the index.
 * Removing a pin always fits, even when only retirement can make room. */
static struct pin pins[PINS_MAX];
static uint32_t   pin_count;
static uint32_t   unpins;

static const uint8_t* transfer;      /* the gateway's object, READ, from the first PUSH */
static uint8_t*       listing;       /* init's object for BINARIES, mapped with WRITE */
static int64_t        listing_clone; /* its READ clone, until a reply carries it */

/* Durability. A binary stored is committed there and then, its entry and
 * its Space in one COMMIT without SYNC, since a Space exists from the
 * first COMMIT that names it (draft_commit). A pin, an unpin and the row
 * that names a build for its program change the store in memory and set
 * dirty, and are committed with the next binary stored, at the end of a
 * COLLECT (a write at a cap runs one), or before a halt. The cache is
 * derived from binaries that exist elsewhere, so a crash or a killed VM
 * costs the pins and compiles since again. STAGE, ACTIVATE and GOOD commit it with
 * the boot space, with SYNC (slots_commit): a root's binaries are the
 * first thing that must not be lost. */
static int dirty;
/* Something may have become garbage since the last collection: a push that
 * stored, a pin moved or removed, a cell init started from the cache that
 * ended, a pin or a push refused after its collection kept an entry that
 * nothing else names (request). Set at boot, since the last run's changes
 * are unknown, and left set by a collection whose sweep stopped before
 * the last entry; room collects only while it is set. */
static int garbage = 1;
/* The hash the request being served is about, a root for a collection it
 * runs (rooted): a PIN's, a PUSH's. NULL between requests. */
static const uint8_t* held;

static int64_t write_unpins(void);

/* A KV abort restores the index but keeps successful write grants.
 * Settle that index even if writing the pending unpins just failed.
 * Their names remain in memory for the next attempt. */
static int64_t cache_settle(int64_t result) {
    int64_t handle = cell_store_handle();
    int64_t g = cell_commit(&handle, 1, 0);
    if (g >= 0)
        dirty = unpins != 0;
    return g < 0 ? g : result;
}

static int64_t cache_commit(void) {
    int64_t r = write_unpins();
    return r < 0 ? r : cache_settle(0);
}

/* A change made in memory, committed later (above). */
static int64_t changed(void) {
    dirty = 1;
    return 0;
}

/* Before init's own end, a halt or an exit: the cache committed if dirty. */
static void commit_if_dirty(void) {
    if (dirty && cache_commit() < 0) {
        SAY("init: the binary cache's commit at the end failed: its changes are lost\n");
    }
}

static _Noreturn void leave(int64_t code) {
    commit_if_dirty();
    cell_exit(code);
}

/* End the run, or with SYS_HALT_RESTART boot again. The row that names a
 * new build for its program waits for a commit, so every halt makes one. */
static void halt(uint32_t flags) {
    commit_if_dirty();
    hcall(SYS_OP_INSTANCE_HALT, (uint64_t)instance_, flags, 0, 0, 0, 0);
    fail("INSTANCE_HALT returned");
}

/* The store's errors as the gateway's: KV_E_FULL is the cache full. */
static int64_t store_error(int64_t r) {
    return r == KV_E_FULL ? SYS_E_FULL : r;
}

/* Whether *e, zero before the read that filled or refused it, names a
 * Space: a value of this version's shape does, whatever else of it is not
 * as it should be, a size past a bound that was larger once included. A
 * deletion retires that Space with the entry. */
static int entry_spaced(const struct binary_entry* e) {
    return e->version == ENTRY_VERSION && (e->space[0] | e->space[1]) != 0;
}

/* Init is the only writer. Use the checked view even for the first
 * listing, which may have to format a blank cache. */
static struct kv* cache;

static int64_t cache_open(void) {
    if (cache)
        return 0;
    int64_t r = cell_store_checked(&cache);
    if (!r)
        cache->prepare = cell_space_prepare;
    return r;
}

static int64_t cache_read(void) {
    int64_t r = cache_open();
    return r < 0 ? r : kv_begin_read(cache, 0);
}

/* The entry of kind under hash into *e: 0, INIT_E_NOBINARY when the cache
 * holds none, KV_E_CORRUPT for a value that is no entry of this version,
 * or the store's error. */
static int64_t entry_at(uint8_t kind, const uint8_t hash[SHA256_SIZE], struct binary_entry* e) {
    uint8_t key[BINARY_KEY];
    int64_t t = cache_read();
    if (t < 0) {
        return t;
    }
    const uint8_t* value;
    cache_key(key, kind, hash);
    int64_t n = kv_get(cache, t, key, sizeof key, &value);
    int64_t r = n == KV_E_NOTFOUND ? INIT_E_NOBINARY : n < 0 ? n : entry_read(value, n, e);
    (void)kv_end_read(cache, t);
    return r < 0 ? r : 0;
}

/* A saved program's entry before the one that older inits read. */
static int64_t entry_get(const uint8_t hash[SHA256_SIZE], struct binary_entry* e) {
    int64_t r = entry_at(SAVED_ENTRY, hash, e);
    return r == INIT_E_NOBINARY ? entry_at(BINARY_ENTRY, hash, e) : r;
}

static bool saved_header(
    const uint8_t* value, int64_t len, const uint8_t id[32], struct sys_boot_slot* h) {
    if (len != sizeof *h)
        return false;
    memcpy(h, value, sizeof *h);
    return h->magic == SYS_BOOT_SLOT_MAGIC && h->state == SYS_BOOT_SLOT_ROOT
        && h->version == SYS_BOOT_SLOT_SELECTION && boot_bound(h) && !memcmp(h->binding, id, 32);
}

/* The record under id: 0, KV_E_NOTFOUND for none, INIT_E_INCOMPLETE for one
 * that is not what its key says, or the store's error. */
static int64_t saved_find(struct kv* s, int64_t t, const uint8_t id[32], struct sys_boot_slot* h) {
    uint8_t key[BINARY_KEY];
    cache_key(key, SAVED_RECORD, id);
    const uint8_t* value;
    int64_t        n = kv_get(s, t, key, sizeof key, &value);
    return n < 0 ? n : saved_header(value, n, id, h) ? 0 : INIT_E_INCOMPLETE;
}

/* Every pin into pins[], in transaction txn: 0, or SYS_E_FULL for more
 * than PINS_MAX, which the requests never make. A value that is not a
 * hash is not a pin. */
static int64_t pins_load(struct kv* s, int64_t txn) {
    if (unpins)
        return 0; /* the live prefix already excludes the pending deletions */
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
            struct sys_boot_slot h;
            memcpy(q->root, saved_find(s, txn, q->hash, &h) ? q->hash : h.programs[0].binary, 32);
            q->len = c.key_len - 1;
            memcpy(q->name, c.key + 1, q->len);
        }
        r = kv_next(s, &c);
    }
    return r == 0 || r == KV_E_NOTFOUND ? 0 : r;
}

static int64_t pins_read(void) {
    int64_t t = cache_read();
    if (t < 0) {
        return t;
    }
    int64_t r = pins_load(cache, t);
    (void)kv_end_read(cache, t);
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

static int64_t cache_abort(int64_t writer, int64_t result) {
    cell_assert(kv_abort(cache, writer) == 0);
    return cache_settle(result);
}

/* Flush the suffix before another writer can change the pin set or
 * publish the cache. A failed batch leaves all its names pending. */
static int64_t write_unpins(void) {
    if (!unpins)
        return 0;
    cell_assert(pin_count + unpins <= PINS_MAX);
    int64_t w = kv_begin_write(cache, 0);
    if (w < 0)
        return w;
    uint8_t key[1 + INIT_PIN_NAME_MAX] = { 'p' };
    for (uint32_t i = pin_count; i < pin_count + unpins; i++) {
        memcpy(key + 1, pins[i].name, pins[i].len);
        int64_t r = kv_del(cache, w, key, 1 + pins[i].len);
        if (r < 0)
            return cache_abort(w, store_error(r));
    }
    cell_assert(kv_commit(cache, w) >= 0);
    unpins = 0;
    return changed();
}

static int64_t cache_writer(void) {
    int64_t r = write_unpins();
    return r < 0 ? r : kv_begin_write(cache, 0);
}

/* The bytes of the binaries the cache holds, as its entries say them, or
 * the store's error. */
static int64_t cache_bytes(struct kv* s) {
    int64_t t = kv_begin_read(s, 0);
    if (t < 0) {
        return t;
    }
    struct kv_cursor c;
    uint8_t          i = BINARY_ENTRY;
    int64_t          bytes = 0;
    int64_t          r = kv_seek(s, t, &c, &i, 1);
    for (uint64_t turn = 0; r == 0 && turn < ENTRIES_MAX && c.key[0] <= SAVED_ENTRY; turn++) {
        struct binary_entry e;
        if (c.key_len == BINARY_KEY && entry_read(c.value, c.value_len, &e) > 0) {
            bytes += (int64_t)e.size;
        }
        r = kv_next(s, &c);
    }
    (void)kv_end_read(s, t);
    return r < 0 && r != KV_E_NOTFOUND ? r : bytes;
}

/* Whether the cache is at a cap: the store's blocks in use, or with bytes
 * not 0 its binaries' bytes and those. 1, 0, or the store's error. */
static int64_t cache_full(struct kv* s, uint64_t bytes) {
    struct kv_stat st;
    kv_stat(s, &st);
    if (st.blocks - st.free_blocks >= BINARY_CACHE_BLOCKS) {
        return 1;
    }
    int64_t kept = bytes != 0 ? cache_bytes(s) : 0;
    return kept < 0 ? kept : (uint64_t)kept + bytes > BINARY_CACHE_BYTES;
}

/* Room under the caps for a write that adds, with bytes not 0 a binary of
 * them: 0, or SYS_E_FULL at a cap when nothing became garbage since the
 * last collection or a collection leaves the cache there, or the
 * collection's error. A collection leaves pins[] as the store has them. */
static int64_t room(uint64_t bytes) {
    cell_assert(cache != NULL);
    int64_t full = cache_full(cache, bytes);
    if (full <= 0) {
        return full;
    }
    int64_t r = garbage ? collect() : SYS_E_FULL;
    if (r < 0) {
        return r;
    }
    full = cache_full(cache, bytes);
    return full < 0 ? full : full ? SYS_E_FULL : 0;
}

/* The archive is an init-owned PRIVATE space. Publish its birth and ID together.
 * Reopening an existing archive leaves the filesystem and init's store clean. */
static int64_t fs_archive(uint64_t id[2]) {
    int64_t owner = cell_store_handle(), t = cache_read();
    if (t < 0)
        return t;
    const uint8_t* bytes;
    int64_t        n = kv_get(cache, t, fs_key, fs_key_len, &bytes);
    if (n == 16)
        memcpy(id, bytes, 16);
    cell_assert(kv_end_read(cache, t) == 0);
    if (n == 16)
        return cell_space_open(owner, id);
    if (n != KV_E_NOTFOUND)
        return n < 0 ? n : KV_E_FORMAT;
    if (fs_branched)
        return KV_E_NOTFOUND;
    /* A new selector adds a persistent row. A standalone boot can
     * compact the index without the installation's key, which collect needs. */
    if (fs_key_len == sizeof fs_key && cache_full(cache, 0)) {
        int64_t compacted = kv_compact(cache);
        int64_t settled = cache_commit();
        if (compacted < 0 || settled < 0)
            return compacted < 0 ? store_error(compacted) : settled;
        if (cache_full(cache, 0))
            return SYS_E_FULL;
    }
    int64_t archive = cell_space_create(owner, 1, SYS_SPACE_PRIVATE, id);
    if (archive < 0)
        return archive;
    int64_t r = cache_writer();
    if (r >= 0) {
        int64_t w = r;
        r = kv_put(cache, w, fs_key, fs_key_len, (const uint8_t*)id, 16);
        if (r < 0) {
            r = cache_abort(w, r);
        } else {
            uint8_t before[KV_PAGE_SIZE];
            memcpy(before, cache->base, sizeof before);
            cell_assert(kv_commit(cache, w) >= 0);
            int64_t both[2] = { owner, archive };
            r = cell_commit(both, 2, SYS_COMMIT_SYNC);
            if (r < 0) {
                memcpy(cache->base, before, sizeof before);
                w = kv_begin_write(cache, 0);
                cell_assert(w >= 0);
                r = cache_abort(w, r);
            }
        }
    }
    if (r < 0) {
        drop(archive);
        return r;
    }
    return archive;
}

/* Keep the installed Mount layout. Negative results are errors, zero
 * selects the default filesystem, one a project and two a project whose
 * root is the catalogue of its branches (src/sys/fs.g, Mount). */
#define FS_MOUNT_PROJECT    1
#define FS_MOUNT_COLLECTION 2
struct fs_mount {
    struct sys_cap_slot archive;
    uint64_t            root, id[2], epoch[2];
    int64_t             first, last, error;
    uint8_t             copy_domain[SHA256_SIZE];
    struct sys_cap_slot provider, source, web_send, web_recv, vault_notices;
};

static int64_t send_fs_mount(
    int64_t admin, const struct fs_mount* m, int64_t caps[SYS_MSG_CAPS], uint32_t n) {
    if (fs_consent[0]) {
        struct {
            struct fs_mount     mount;
            char                instruction[80];
            struct sys_cap_slot rx, tx;
        } boot = { .mount = *m, .rx.tag = 1, .tx.tag = 1 };
        memcpy(boot.instruction, fs_consent, sizeof fs_consent);
        cell_assert(n <= SYS_MSG_CAPS - 2);
        int64_t rx = cell_cap_clone(peer, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        int64_t tx = cell_cap_clone(peer, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        int64_t sent = rx < 0 ? rx : tx;
        if (sent >= 0) {
            caps[n] = rx;
            caps[n + 1] = tx;
            sent = cell_msg_send(admin, &boot, sizeof boot, caps, n + 2, 0);
        }
        if (sent < 0) {
            if (rx > 0)
                drop(rx);
            if (tx > 0)
                drop(tx);
        }
        return sent;
    }
    if (fs_branched) {
        struct {
            struct fs_mount mount;
            uint8_t         branch[16];
            int64_t         mode;
        } boot = { .mount = *m, .mode = fs_branch_mode };
        memcpy(boot.branch, fs_branch, sizeof fs_branch);
        return cell_msg_send(admin, &boot, sizeof boot, caps, n, 0);
    }
    if (!fs_pair[0].scope)
        return cell_msg_send(admin, m, sizeof *m, caps, n, 0);
    cell_assert(n <= SYS_MSG_CAPS - 2);
    int64_t service, client;
    int64_t r = pair(&service, &client);
    if (r < 0)
        return r;
    struct {
        struct fs_mount      mount;
        struct fs_peer_grant grants[FS_PEER_GRANTS];
        struct sys_cap_slot  rx, tx;
    } paired = { .mount = *m, .rx.tag = 1, .tx.tag = 1 };
    memcpy(paired.grants, fs_pair, sizeof fs_pair);
    uint32_t count = n;
    r = cell_cap_clone(service, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    if (r >= 0) {
        caps[count++] = r;
        r = cell_cap_clone(service, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    }
    if (r >= 0) {
        caps[count++] = r;
        r = cell_msg_send(admin, &paired, sizeof paired, caps, count, 0);
    }
    drop(service);
    if (r < 0) {
        while (count > n)
            drop(caps[--count]);
    }
    if (r < 0 || fs_restarting.deadline)
        drop(client);
    else
        fs_peer_local = client;
    return r;
}

static int64_t fs_boot(void) {
    static uint64_t mounts;
    uint64_t        id[2] = { 0 };
    int64_t         child, admin = try_boot_channel(&child);
    if (admin < 0)
        return admin;
    int64_t r = cell_cap_clone(fs_accept, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    if (r < 0) {
        drop(admin);
        drop(child);
        return r;
    }
    int64_t archive = fs_archive(id);
    /* A mounted filesystem is already known to exist. Retry a temporary
     * refusal before launching a replacement with a failed mount. */
    if (fs_restarting.deadline
        && (archive == SYS_E_FULL || archive == KV_E_FULL || archive == SYS_E_BUSY
            || archive == KV_E_BUSY))
    {
        drop(r);
        drop(child);
        drop(admin);
        return archive == KV_E_BUSY ? SYS_E_BUSY : store_error(archive);
    }
    cell_assert(mounts < UINT64_MAX);
    uint64_t seed[3] = { fs_nonce[0], fs_nonce[1], ++mounts };
    uint8_t  digest[SHA256_SIZE];
    sha256(seed, sizeof seed, digest);
    struct fs_mount m = {
        .archive.tag = archive > 0,
        .id = { id[0], id[1] },
        .first = fs_first,
        .last = fs_last,
        .error = archive < 0 ? archive : 0
    };
    memcpy(m.epoch, digest, sizeof m.epoch);
    if (fs_key_len == sizeof fs_key) {
        if (archive > 0)
            m.error = fs_collection ? FS_MOUNT_COLLECTION : FS_MOUNT_PROJECT;
        sha256(fs_key, fs_key_len, digest);
        memcpy(m.id, digest, sizeof m.id);
        cell_assert(m.id[0] || m.id[1]);
    }
    /* Mount counters start at one. Counter zero gives this boot's trusted
     * fs cells a private key for authenticating physical copy snapshots. */
    seed[2] = 0;
    sha256(seed, sizeof seed, m.copy_domain);
    int64_t  caps[SYS_MSG_CAPS];
    uint32_t n = 0;
    if (archive > 0)
        caps[n++] = archive;
    caps[n++] = r;
    if (blob_provider) {
        r = cell_cap_clone(blob_provider, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        if (r >= 0) {
            caps[n++] = r;
            m.provider.tag = 1;
        }
    }
    if (r >= 0 && blob_fs_accept) {
        r = cell_cap_clone(blob_fs_accept, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        if (r >= 0) {
            caps[n++] = r;
            m.source.tag = 1;
        }
    }
    if (r >= 0 && blob_read_port && blob_fs_accept) {
        r = cell_cap_clone(blob_read_port, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        if (r >= 0) {
            caps[n++] = r;
            m.web_send.tag = 1;
            r = cell_cap_clone(blob_read_port, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        }
        if (r >= 0) {
            caps[n++] = r;
            m.web_recv.tag = 1;
        }
    }
    /* The source desktop mounts the archive without vault access, even
     * on recovery after the vault starts. A paired mount uses its remaining
     * slots for its externally configured peer. */
    int64_t server = 0, client = 0, notice = 0;
    if (r >= 0 && !system_root.ready && vault != NONE && !fs_pair[0].scope) {
        /* One notice channel carries the initial RPC grant, then selection
         * invalidations. Even a mount with web and source fits SYS_MSG_CAPS. */
        cell_assert(n < SYS_MSG_CAPS);
        int64_t reader = 0;
        r = pair(&client, &server);
        if (r >= 0) {
            r = cell_channel_create(
                SYS_CHANNEL_DEPTH,
                SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
                SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
                &reader);
            if (r >= 0)
                notice = r;
        }
        if (r >= 0) {
            struct sys_cap_slot grant[2] = { { .tag = 1 }, { .tag = 1 } };
            int64_t             ends[2] = {
                cell_cap_clone(client, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
                cell_cap_clone(client, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE),
            };
            r = ends[0] < 0 ? ends[0] : ends[1];
            if (r >= 0)
                r = cell_msg_send(notice, grant, sizeof grant, ends, 2, 0);
            if (r < 0) {
                if (ends[0] > 0)
                    drop(ends[0]);
                if (ends[1] > 0)
                    drop(ends[1]);
            }
        }
        drop(client);
        if (r >= 0) {
            caps[n++] = reader;
            m.vault_notices.tag = 1;
        } else {
            drop(reader);
        }
    }
    if (r >= 0)
        r = send_fs_mount(admin, &m, caps, n);
    drop(admin);
    if (r >= 0 && server) {
        cell_assert(!fs_notice_pending);
        fs_notice_pending = notice;
        if (to_vault) {
            r = vault_grant(VAULT_GRANT_FILESYSTEM, server, "fs", 0);
            /* The vault may exit before init consumes its exit event. A closed
             * compartment denies private mounts. Legacy mounts can continue. */
            if (r == SYS_E_CLOSED)
                r = 0;
            if (r < 0) {
                drop(child);
                return r;
            }
        } else {
            cell_assert(!fs_vault_pending);
            fs_vault_pending = server;
        }
    } else if (server) {
        drop(server);
        drop(notice);
    }
    if (r < 0) {
        for (uint32_t i = 0; i < n; i++)
            drop(caps[i]);
        drop(child);
        return r;
    }
    return child;
}

/* One put (value not NULL), after room, or delete of key, which the cap
 * never refuses, in its own transaction: 0, KV_E_NOTFOUND for a delete of
 * nothing, or the error with the store as it was. */
static int64_t cache_write(
    const uint8_t* key, uint32_t key_len, const uint8_t* value, uint32_t len) {
    int64_t opened = cache_open();
    if (opened < 0)
        return opened;
    int64_t r = value != NULL ? room(0) : 0;
    if (r < 0) {
        return r;
    }
    int64_t w = cache_writer();
    if (w < 0) {
        return w;
    }
    r = value != NULL ? kv_put(cache, w, key, key_len, value, len) : kv_del(cache, w, key, key_len);
    if (r < 0)
        return cache_abort(w, store_error(r));
    r = kv_commit(cache, w);
    return r < 0 ? r : changed();
}

/* Stage the pin before publishing a grant. Return its open writer, zero
 * for an unchanged pin, or the error with the store as it was. */
static int64_t prepare_pin(const char* name, uint32_t len, const uint8_t hash[SHA256_SIZE]) {
    int64_t r = pins_read();
    if (r < 0) {
        return r;
    }
    int64_t i = pin_find(name, len);
    bool    saves = saving && saving->write && !memcmp(hash, saving->slot->binding, SHA256_SIZE);
    if (!saves && i >= 0 && memcmp(pins[i].hash, hash, SHA256_SIZE) == 0) {
        return 0;
    }
    if (i < 0 && pin_count == PINS_MAX) {
        return SYS_E_FULL;
    }
    r = saves ? 0 : pin_bytes(hash);
    if (r < 0)
        return r;
    uint8_t key[1 + INIT_PIN_NAME_MAX];
    key[0] = 'p';
    memcpy(key + 1, name, len);
    /* A pending delete can use the last block under the cap. Check
     * room on that frontier both before retirement and at installation. */
    r = write_unpins();
    if (r < 0)
        return r;
    r = room(0);
    if (r < 0)
        return r;
    int64_t writer = kv_begin_write(cache, 0);
    if (writer < 0)
        return writer;
    r = kv_put(cache, writer, key, 1 + len, hash, SHA256_SIZE);
    if (r >= 0 && saves)
        r = saved_put(writer, saving->slot);
    if (r < 0)
        return cache_abort(writer, store_error(r));
    garbage |= i >= 0;
    return writer;
}

/* The store's meta page before a change whose COMMIT can be refused. */
static uint8_t meta_before[KV_PAGE_SIZE];
static int64_t entries_restore(struct kv* s, int64_t result);

/* A saved program is on disk, whole and under its name, before its start
 * is answered. Any other pin waits for the cache's next commit. */
static int64_t finish_pin(int64_t writer, int64_t result) {
    if (writer <= 0)
        return writer < 0 ? writer : result;
    if (result < 0)
        return cache_abort(writer, result);
    memcpy(meta_before, cache->base, sizeof meta_before);
    cell_assert(kv_commit(cache, writer) >= 0);
    changed();
    if (saving && saving->write) {
        int64_t store = cell_store_handle();
        int64_t r = cell_commit(&store, 1, SYS_COMMIT_SYNC);
        if (r < 0)
            return entries_restore(cache, r);
        dirty = 0;
    }
    return result;
}

/* The pin name deleted: 0, INIT_E_NOBINARY for no such pin, or the error. */
static int64_t pin_del(const char* name, uint32_t len) {
    int64_t r = pins_read();
    if (r < 0)
        return r;
    int64_t i = pin_find(name, len);
    if (i < 0)
        return INIT_E_NOBINARY;
    struct pin removed = pins[i];
    pin_count--;
    pins[i] = pins[pin_count];
    pins[pin_count] = removed;
    unpins++;
    garbage = 1;
    return changed();
}

static uint32_t app_pin(char pin[INIT_PIN_NAME_MAX], const char* label) {
    _Static_assert(4 + SYS_BOOT_PATH_MAX - 1 <= INIT_PIN_NAME_MAX, "every label has a pin");
    uint32_t n = (uint32_t)length(label, SYS_BOOT_PATH_MAX - 1);
    memcpy(pin, "app/", 4);
    memcpy(pin + 4, label, n);
    return 4 + n;
}

/* Exercise the actual pin edit before stopping a writer. Keep its Space
 * grants for finish_start, but leave no KV writer open while we handle
 * launch completions and recovery requests. */
static int64_t retire_label(
    const char* name, const uint8_t hash[SHA256_SIZE], struct started* made) {
    if (desktop_count)
        return SYS_E_BUSY;
    char     pin[INIT_PIN_NAME_MAX];
    uint32_t n = app_pin(pin, name);
    int64_t  r = prepare_pin(pin, n, hash);
    if (r < 0)
        return r;
    if (r > 0) {
        cell_assert(!kv_abort(cache, r));
        made->prepared_pin = true;
    }
    for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
        struct cell* c = &cells[i];
        if (c->handle && !memcmp(c->launch.name, name, SYS_BOOT_PATH_MAX) && stop_launch(c) == 0)
            c->replacing = STOP_FOR_LABEL;
    }
    uint64_t until = cell_ticks() + 5 * cell_ticks_per_second();
    while (live_label(name)) {
        if (desktop_count || cell_ticks() >= until)
            return SYS_E_BUSY;
        const struct sys_event* e = cell_event_next();
        if (!e) {
            cell_assert(hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0) == 0);
            continue;
        }
        if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)requests) {
            request(e, 0, REQUEST_LOOKUP);
        } else if (!target_request(e, 0, 0)) {
            lifecycle(e);
            cell_event_done();
        }
    }
    return desktop_count ? SYS_E_BUSY : 0;
}

/* A development start holds the root while preparing its direct edges. */
static int64_t preparing_object = -1;

/* Live launches and retained restart plans both pin their binary. */
static uint32_t object_users(uint32_t o) {
    uint32_t n = preparing_object == o;
    for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
        n += cells[i].launch.object == o + 1;
    }
    for (uint32_t i = 0; i < desktop_count; i++) {
        n += desktop[i].launch.object == o + 1;
    }
    n += fs_restarting.deadline && fs_restarting.previous.launch.object == o + 1;
    return n;
}

/* How many live or waiting cells init started from the binary hash. */
static uint32_t cells_running(const uint8_t hash[SHA256_SIZE]) {
    for (uint32_t o = 0; o < OBJECTS_MAX; o++) {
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

/* The pins a listing shows on the binary or program hash. */
static uint32_t pins_showing(const uint8_t hash[SHA256_SIZE]) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < pin_count; i++)
        n += memcmp(pins[i].root, hash, SHA256_SIZE) == 0;
    return n;
}

static int64_t objects_held(void);
static uint8_t object_held[OBJECTS_MAX];
static int     slot_named(const uint8_t hash[SHA256_SIZE]);
static int64_t slot_hashes_load(void);

/* The collection's roots: a pin's hash, a running cell's, a hash a slot of
 * the boot space names, or the hash the request that runs the collection
 * is about. */
static int running_binary(const uint8_t hash[SHA256_SIZE]) {
    for (uint32_t i = 0; i < OBJECTS_MAX; i++)
        if (object_held[i] && objects[i].size && !memcmp(objects[i].hash, hash, 32))
            return 1;
    return cells_running(hash) != 0;
}

static bool candidate_named(const uint8_t hash[32]) {
    const struct staging_roots* c = saving ? saving : staging;
    if (!c)
        return false;
    const struct sys_boot_slot*      h = c->slot;
    const struct prepared_selection* s = &c->selection;
    if (!memcmp(hash, h->init_hash, 32) || !memcmp(hash, h->bedrock_hash, 32))
        return true;
    for (uint32_t i = 0; i < s->count; i++)
        if (!memcmp(hash, s->entries[i].binary, 32) || !memcmp(hash, s->entries[i].code, 32))
            return true;
    for (uint32_t i = 0; i < c->runtime_count; i++)
        if (!memcmp(hash, c->runtimes[i], 32))
            return true;
    return h->program_count > s->count /* packed assets */
        && !memcmp(hash, h->programs[s->count].binary, 32);
}

/* What this request uses, and copies from one entry to the other. */
static bool request_names(const uint8_t hash[SHA256_SIZE]) {
    return candidate_named(hash) || (held != NULL && memcmp(held, hash, SHA256_SIZE) == 0);
}

/* What an older init, or Bedrock's boot of a slot, can look up by itself. */
static bool older_needs(const uint8_t hash[SHA256_SIZE]) {
    return pins_naming(hash) != 0 || slot_named(hash);
}

static bool rooted(const uint8_t hash[SHA256_SIZE]) {
    return request_names(hash) || older_needs(hash) || running_binary(hash);
}

static int64_t object_holding(const uint8_t hash[SHA256_SIZE]);
/* A complete draft may need a collection before its own entry exists. */
static const uint8_t* draft_runtime;
static bool           draft_kept_runtime; /* this draft alone marked its runtime */

#include "apps/init_build.h"

/* An entry a sweep deletes: its key, and for a binary's entry whose Space
 * opened, the handle that retires it. */
struct doomed {
    uint8_t  key[KV_KEY_MAX];
    uint32_t key_len;
    int64_t  space; /* 0: a compiled row, a value that is no entry, or a Space gone already */
};
static struct doomed doomed[SYS_TX_DELETES_MAX];

/* The next entries a sweep deletes, strictly after at, into doomed[],
 * SYS_TX_DELETES_MAX at the most: an entry that is not a binary's valid
 * entry that is marked, nor a compiled row or a saved program's record that
 * is.
 * Keep the last key even when the batch has to be deferred. An empty
 * cursor starts at the first index key. Errors keep no handle. */
static int64_t sweep_pick(struct kv* s, uint8_t at[KV_KEY_MAX], uint32_t* at_len) {
    int64_t t = kv_begin_read(s, 0);
    if (t < 0) {
        return t;
    }
    struct kv_cursor c;
    uint32_t         n = 0;
    int64_t          r = kv_seek(s, t, &c, at, *at_len ? *at_len : 1);
    if (!r && *at_len && c.key_len == *at_len && !memcmp(c.key, at, *at_len))
        r = kv_next(s, &c);
    for (uint64_t turn = 0; r == 0 && n < SYS_TX_DELETES_MAX && c.key[0] <= SAVED_RECORD; turn++) {
        if (turn == ENTRIES_MAX) {
            fail("a sweep past ENTRIES_MAX");
        }
        struct binary_entry e = { 0 };
        uint32_t            len = c.key_len;
        bool                record = c.key[0] == SAVED_RECORD;
        int64_t size = len == BINARY_KEY && !record ? entry_read(c.value, c.value_len, &e) : 0;
        int     keeps = (size > 0 || record || len == COMPILED_KEY) && marked(c.key, len);
        memcpy(at, c.key, len);
        *at_len = len;
        if (!keeps) {
            int64_t h = entry_spaced(&e) ? cell_space_open(cell_store_handle(), e.space) : 0;
            if (h < 0 && h != SYS_E_INVALID) {
                r = h;
                break;
            }
            memcpy(doomed[n].key, c.key, len);
            doomed[n].key_len = len;
            doomed[n].space = h > 0 ? h : 0;
            n++;
        }
        r = kv_next(s, &c);
    }
    (void)kv_end_read(s, t);
    if (r < 0 && r != KV_E_NOTFOUND) {
        for (uint32_t i = 0; i < n; i++) {
            if (doomed[i].space != 0) {
                cell_assert(cell_space_close(doomed[i].space) == 0);
            }
        }
        return r;
    }
    return n;
}

/* doomed[]'s first n keys deleted in one transaction of the store, in
 * memory: 0, or the error with the store as it was. The meta page as it
 * was before is kept, for entries_restore. */
static int64_t entries_delete(struct kv* s, uint32_t n) {
    int64_t w = cache_writer();
    int64_t r = w;
    for (uint32_t i = 0; i < n && r >= 0; i++) {
        r = kv_del(s, w, doomed[i].key, doomed[i].key_len);
    }
    if (r < 0)
        return w < 0 ? store_error(r) : cache_abort(w, store_error(r));
    memcpy(meta_before, s->base, sizeof meta_before);
    cell_assert(kv_commit(s, w) >= 0);
    return 0;
}

/* The store as it was before the entries_delete that just ran, whose
 * COMMIT was refused: its meta page put back, as fs_archive does. */
static int64_t entries_restore(struct kv* s, int64_t result) {
    memcpy(s->base, meta_before, sizeof meta_before);
    int64_t w = kv_begin_write(s, 0);
    cell_assert(w >= 0);
    return cache_abort(w, result);
}

/* doomed[]'s first n on a device with no room for the store's own write:
 * the Spaces retired first, a COMMIT each, and then the entries deleted in
 * memory, for the store's next COMMIT. A COMMIT that only retires needs
 * the floor and a share for each Space (lib/ostore.h, OSTORE_FLOOR,
 * OSTORE_OWED_DELETE), which the smallest device's reserve holds for
 * fewer than a round's, hence one each. The entries before the first
 * Space that could not be retired are deleted: their count when there
 * are any and that refusal was for room, else the refusal. Every handle
 * is consumed or closed. */
static int64_t sweep_delete_full(struct kv* s, uint32_t n) {
    uint32_t done = 0;
    int64_t  r = 0;
    while (done < n) { /* Bound: SYS_TX_DELETES_MAX */
        r = doomed[done].space != 0 ? cell_commit_delete(NULL, 0, &doomed[done].space, 1, 0) : 0;
        if (r < 0) {
            break;
        }
        done++;
    }
    for (uint32_t i = done; i < n; i++) {
        if (doomed[i].space != 0) {
            cell_assert(cell_space_close(doomed[i].space) == 0);
        }
    }
    if (done == 0) {
        return r;
    }
    int64_t d = entries_delete(s, done);
    if (d < 0) {
        SAY("init: entries whose Spaces a collection retired could not be deleted\n");
        return d;
    }
    (void)changed();
    return r < 0 && r != SYS_E_FULL ? r : done;
}

/* doomed[]'s first n deleted: the entries in one transaction of the
 * store, and that with their Spaces' retirement in one COMMIT, so that
 * neither a Space is left that no entry names nor an entry whose Space is
 * gone, whatever stops the run. With no Space among them the entries are
 * deleted in memory, for the store's next COMMIT.
 *
 * That COMMIT writes the store, which needs the device's reserve, and a
 * collection is what makes room on a full device. So when it is refused
 * for room the Spaces are retired alone, first (sweep_delete_full). Only
 * there can an entry be left whose Space is gone, when the run ends
 * before the store is written: one a start, a stage or a push of its hash
 * drops, and the next collection deletes unless something roots it.
 *
 * The count deleted, n but for a full device, or the error with every
 * handle closed or consumed; nothing is deleted then but what a full
 * device's path retired before its error. */
static int64_t sweep_delete(struct kv* s, uint32_t n) {
    int64_t  retire[SYS_TX_DELETES_MAX];
    uint32_t spaces = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (doomed[i].space != 0) {
            retire[spaces++] = doomed[i].space;
        }
    }
    int64_t r = entries_delete(s, n);
    if (r == 0 && spaces == 0) {
        (void)changed();
        return n;
    }
    if (r == 0) {
        int64_t store = cell_store_handle();
        r = cell_commit_delete(&store, 1, retire, spaces, 0);
        if (r >= 0) {
            dirty = 0; /* the store went with it */
            return n;
        }
        r = entries_restore(s, r);
    }
    /* Admission can fail before the first KV page is modified. Only
     * retirement needs to fit below the ordinary write reserve. */
    if (spaces && r == SYS_E_FULL)
        return sweep_delete_full(s, n);
    for (uint32_t i = 0; i < spaces; i++) {
        cell_assert(cell_space_close(retire[i]) == 0);
    }
    return r;
}

/* Every binary, compiled row and saved record that no root reaches
 * deleted, with the Space of each binary's entry: the count of binaries'
 * entries deleted, which a compiled row is not, or the first error, what
 * was deleted before it staying deleted. On a device too full to retire
 * another Space the sweep stops, with its count when it deleted any: the
 * next collection goes on once the store has reclaimed the pages. *whole
 * says whether the sweep reached the last entry. An entry whose key
 * is not a hash's, or that is not a valid entry of this version, is
 * deleted whatever names it (docs/store.md, "The binary cache"). */
static int64_t sweep(struct kv* s, int* whole) {
    *whole = 0;
    int64_t t = kv_begin_read(s, 0);
    if (t < 0) {
        return t;
    }
    int64_t r = mark_cache(s, t);
    (void)kv_end_read(s, t);
    if (r < 0) {
        return r;
    }
    int64_t deleted = 0;
    /* A batch of compiled rows or already retired Spaces cannot pay
     * for its own index write. Advance past it to find a Space that can,
     * then revisit deferred entries once, with the same mark set. */
    for (unsigned pass = 0; pass < 2; pass++) {
        uint8_t  at[KV_KEY_MAX] = { BINARY_ENTRY };
        uint32_t at_len = 0;
        bool     deferred = false;
        int64_t  n = SYS_TX_DELETES_MAX;
        for (uint64_t round = 0; n == SYS_TX_DELETES_MAX; round++) {
            if (round > ENTRIES_MAX / SYS_TX_DELETES_MAX)
                fail("a sweep past ENTRIES_MAX");
            n = sweep_pick(s, at, &at_len);
            r = n > 0 ? sweep_delete(s, (uint32_t)n) : n;
            if (n > 0 && r == SYS_E_FULL && !pass) {
                deferred = true;
                continue;
            }
            if (r < 0)
                return r == SYS_E_FULL && deleted > 0 ? deleted : r;
            for (int64_t i = 0; i < r; i++)
                deleted += doomed[i].key_len == BINARY_KEY && doomed[i].key[0] != SAVED_RECORD;
            if (r < n)
                return deleted;
        }
        if (!deferred)
            break;
    }
    *whole = 1;
    return deleted;
}

/* COLLECT: mark (the pins, the running cells and the boot space's slots),
 * sweep, compact, commit.
 * The count deleted, or the first error; deletions made stay, since what
 * they deleted was garbage. The count too when binaries were deleted and
 * only the compaction or the store's last COMMIT has no room yet on a
 * full device, where retiring their Spaces is what makes it. Nothing is deleted when the mark
 * cannot be made whole: a slot this init cannot read (slot_hashes_load). */
static int collected_held; /* a collection ran inside the request being served, keeping held */

static int64_t collect(void) {
    int64_t r = slot_hashes_load(); /* without them a root's binaries would be garbage */
    if (r == 0) {
        r = pins_read();
    }
    if (r == 0)
        r = objects_held();
    int     whole = 0; /* the sweep reached the last entry: none is left that it would delete */
    int64_t deleted = r < 0 ? r : sweep(cache, &whole);
    if (deleted < 0) {
        return deleted;
    }
    r = kv_compact(cache);
    int64_t c = cache_commit();
    if (r >= 0 && c >= 0 && whole) {
        garbage = 0;
    }
    collected_held |= held != NULL;
    if (deleted > 0 && (r >= 0 || store_error(r) == SYS_E_FULL) && (c >= 0 || c == SYS_E_FULL)) {
        return deleted; /* their Spaces are retired; the store's COMMIT follows (sweep_delete) */
    }
    return r < 0 ? store_error(r) : c < 0 ? c : deleted;
}

/* Whether the store holds an entry under hash's key, whatever it holds:
 * 1, or 0, an error included, since the one caller only asks whether a
 * collection could free something. */
static int cache_keyed(const uint8_t hash[SHA256_SIZE]) {
    uint8_t key[BINARY_KEY];
    binary_key(key, hash);
    int64_t t = cache_read();
    if (t < 0) {
        return 0;
    }
    struct kv_cursor c;
    int64_t          r = kv_seek(cache, t, &c, key, sizeof key);
    int              found = !r && c.key_len >= sizeof key && !memcmp(c.key, key, sizeof key);
    (void)kv_end_read(cache, t);
    return found || (r < 0 && r != KV_E_NOTFOUND);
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

/* INSTANCE_INSPECT's buffer for a page of init's own table; and for each object of
 * the pool what objects_held found: the object its capability names, how
 * many capabilities name that object, how many of those are init's, and
 * whether anyone but init holds it. */
static struct sys_inspect_cap inspect_caps[256];
static struct {
    uint32_t object; /* Bedrock's index; SYS_INSPECT_NO_OBJECT until its record is found */
    uint32_t holds;
    uint32_t own;
} binary_caps[OBJECTS_MAX];

/* One walk of init's own table, a page of INSTANCE_INSPECT at a time: each binary
 * object's own record noted, its object and how many hold it, or with
 * count_own each record that names such an object counted as init's. 0,
 * or Bedrock's error. */
static int64_t own_walk(bool count_own) {
    uint64_t from = 0;
    while (from <= UINT16_MAX) { /* Bound: a page starts past the one before */
        int64_t n = hcall(
            SYS_OP_INSTANCE_INSPECT,
            (uint64_t)instance_,
            (uint64_t)inspect_caps,
            sizeof inspect_caps,
            SYS_INSPECT_CAPS,
            self_index,
            from);
        if (n <= 0) {
            return n;
        }
        for (int64_t i = 0; i < n; i++) { /* Bound: the page */
            const struct sys_inspect_cap* r = &inspect_caps[i];
            from = (uint64_t)r->slot + 1;
            for (uint32_t o = 0; o < OBJECTS_MAX; o++) { /* Bound: OBJECTS_MAX */
                if (objects[o].mem == 0) {
                    continue; /* an empty slot */
                } else if (count_own) {
                    binary_caps[o].own += r->object == binary_caps[o].object;
                } else if (r->slot == SYS_HANDLE_INDEX((uint64_t)objects[o].mem)) {
                    if (r->kind != SYS_OBJ_MEMORY) {
                        fail("bug: a binary object's capability is no Memory capability");
                    }
                    binary_caps[o].object = r->object;
                    binary_caps[o].holds = r->holds;
                }
            }
        }
    }
    return 0;
}

/* object_held filled, by two walks of init's own table: 0, or Bedrock's
 * error. External holds include a prepared Image and Bedrock's own
 * capability to a running cell's binary, taken where the cell is
 * made, by CELL_SPAWN or by CELL_FORK from its parent's, and released where it
 * ends (bedrock/cell.c, cell_prepare and cell_finish). That is the object's
 * count of capabilities past init's own. The count is read with the
 * object's own record, under Bedrock's lock, so of one moment; a cell spawned
 * after it has a parent that ran then, from the same object. Init's own
 * capabilities to a binary object change only by init's ops, none of
 * which runs between the pages, so the second walk counts them as they
 * were then. Source gets a clone for an explicit build (export_request).
 * While that is in its table or inside a message the object counts as
 * held, which is right: it is not init's alone to drop. Nothing to walk
 * while the pool is empty. */
static int64_t objects_held(void) {
    bool filled = false;
    for (uint32_t o = 0; o < OBJECTS_MAX; o++) {
        object_held[o] = 0;
        filled |= objects[o].mem != 0;
    }
    if (!filled) {
        return 0;
    }
    if (!self_known) {
        fail("bug: init's own table asked for before init knows its index");
    }
    for (uint32_t o = 0; o < OBJECTS_MAX; o++) {
        binary_caps[o].object = SYS_INSPECT_NO_OBJECT;
        binary_caps[o].holds = 0;
        binary_caps[o].own = 0;
    }
    int64_t r = own_walk(false);
    if (r == 0) {
        r = own_walk(true);
    }
    if (r < 0) {
        return r;
    }
    for (uint32_t o = 0; o < OBJECTS_MAX; o++) {
        if (objects[o].mem == 0) {
            continue;
        }
        if (binary_caps[o].object == SYS_INSPECT_NO_OBJECT) {
            fail("bug: a binary object's capability is not in init's table");
        }
        object_held[o] = binary_caps[o].holds > binary_caps[o].own;
    }
    return 0;
}

/* Whether object o holds a binary of the booted root: binaries[] keeps
 * its capability for init's life (root_binaries), so it is never dropped. */
static bool root_object(uint32_t o) {
    for (uint32_t k = 0; k < SYS_BOOT_BINARIES_MAX; k++) {
        if (binaries[k].present && binaries[k].object == o + 1) {
            return true;
        }
    }
    return false;
}

/* Whether object o may be dropped, after objects_held: no cell runs from
 * it, and none init started from it is live or waiting in init's own
 * tables (object_users). The second is init's, not Bedrock's: a cell that has
 * ended and whose ENDED init has not handled yet still has its record,
 * which names the object for the binary it ran (cells_running), so the
 * object keeps that binary until the record is gone. And it is no root's
 * (root_object). */
static int object_free(uint32_t o) {
    return object_users(o) == 0 && !object_held[o] && !root_object(o);
}

/* The filled object that may be dropped (object_free) whose last use is
 * oldest, after objects_held, and that is not keep: its index, or -1 when
 * a cell runs from every other one. */
static int64_t object_oldest(int64_t keep) {
    int64_t best = -1;
    for (uint32_t i = 0; i < OBJECTS_MAX; i++) {
        if (objects[i].mem != 0 && i != keep && object_free(i)
            && (best < 0 || objects[i].last_use < objects[best].last_use))
        {
            best = i;
        }
    }
    return best;
}

/* Drop init's pool hold. A live prepared image keeps its own hold. */
static void object_drop(int64_t o) {
    drop(objects[o].mem);
    memset(&objects[o], 0, sizeof objects[o]);
}

/* A slot for a new binary: an empty one, else the one object_oldest
 * names, its object dropped. Its index, or SYS_E_FULL when a cell runs
 * from every object, or the error. */
static int64_t object_take(void) {
    int64_t held_error = objects_held();
    if (held_error < 0) {
        return held_error;
    }
    for (uint32_t i = 0; i < OBJECTS_MAX; i++) {
        if (objects[i].mem == 0 && object_free(i)) {
            return i;
        }
    }
    int64_t o = object_oldest(-1);
    if (o < 0) {
        return SYS_E_FULL; /* a cell runs from every object */
    }
    object_drop(o);
    return o;
}

/* A Memory object for a binary of size bytes, with WRITE. The pool's
 * objects are charged to init's slot, so when Bedrock has no room for this one,
 * the objects no cell runs from are dropped, the oldest first and never
 * keep, until it has. The handle, SYS_E_FULL when none is left to drop,
 * or the error. */
static int64_t binary_memory(uint64_t size, int64_t keep) {
    uint64_t bytes = (size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1);
    for (uint32_t turn = 0; turn <= OBJECTS_MAX; turn++) { /* Bound: each turn drops an object */
        int64_t m = cell_mem_create(bytes);
        if (m != SYS_E_FULL) {
            return m;
        }
        int64_t r = objects_held();
        int64_t o = r < 0 ? r : object_oldest(keep);
        if (o < 0) {
            return r < 0 ? r : SYS_E_FULL;
        }
        object_drop(o);
    }
    return SYS_E_FULL;
}

/* A frozen copy of the binary hash that entry e names: a new Memory
 * object of its size filled from the entry's Space, its bytes hashed on
 * the way (cell_binary_read), and a READ capability kept, which can be
 * cloned and sent, while the one that writes is dropped. The capability, or
 * the error. */
static int64_t frozen_copy(
    const uint8_t hash[SHA256_SIZE], const struct binary_entry* e, int64_t keep) {
    int64_t writer = binary_memory(e->size, keep);
    if (writer < 0) {
        return writer;
    }
    int64_t r = cell_binary_read(e, hash, writer, NULL);
    int64_t frozen = r < 0 ? r : cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    drop(writer);
    return frozen;
}

/* The trailer of the binary in pool object o, which has room for one. */
static void object_trailer(int64_t o, struct sys_program* trailer) {
    int64_t at = (int64_t)(objects[o].size - sizeof *trailer);
    if (objects[o].size < sizeof *trailer
        || !cell_mem_copy(objects[o].mem, at, (uint8_t*)trailer, sizeof *trailer, SYS_RIGHT_READ))
    {
        fail("bug: MEM_COPY out of a binary object init holds refused");
    }
}

/* The slot that holds the binary hash already, or -1. */
static int64_t object_holding(const uint8_t hash[SHA256_SIZE]) {
    for (uint32_t i = 0; i < OBJECTS_MAX; i++) {
        if (objects[i].mem != 0 && memcmp(objects[i].hash, hash, SHA256_SIZE) == 0) {
            return i;
        }
    }
    return -1;
}

/* The entry of kind under hash deleted and its Space retired, in one COMMIT
 * (sweep_delete), after a read found it is not what its key names; the
 * pins stay, since a pin may name a hash the cache does not hold. No
 * sweep is under way where a read drops an entry, so doomed[] is free.
 * 0, or the error with the entry as it was. */
static int64_t entry_drop_at(uint8_t kind, const uint8_t hash[SHA256_SIZE]) {
    struct binary_entry e = { 0 };
    int64_t             t = entry_at(kind, hash, &e);
    if (t < 0 && t != INIT_E_NOBINARY && t != KV_E_CORRUPT)
        return t;
    cache_key(doomed[0].key, kind, hash);
    doomed[0].key_len = BINARY_KEY;
    int64_t h = entry_spaced(&e) ? cell_space_open(cell_store_handle(), e.space) : 0;
    doomed[0].space = h > 0 ? h : 0;
    int64_t r = h < 0 && h != SYS_E_INVALID ? h : sweep_delete(cache, 1);
    if (r < 0 && r != KV_E_NOTFOUND) { /* else 1, the entry deleted, or there was none */
        SAY("init: a corrupt binary entry could not be deleted\n");
        return r;
    }
    garbage = 1; /* its pages are a compaction's to free */
    return 0;
}

/* The entry that entry_get finds, whose bytes are not the hash's. */
static int64_t entry_drop(const uint8_t hash[SHA256_SIZE]) {
    struct binary_entry e;
    return entry_drop_at(
        entry_at(SAVED_ENTRY, hash, &e) == INIT_E_NOBINARY ? BINARY_ENTRY : SAVED_ENTRY, hash);
}

/* 1 when the entry of kind under hash reads as the hash's bytes, 0 when
 * there is none, or one that did not and is now deleted, or the error. */
static int64_t entry_sound(uint8_t kind, const uint8_t hash[SHA256_SIZE]) {
    struct binary_entry e;
    int64_t             r = entry_at(kind, hash, &e);
    if (r == 0)
        r = cell_binary_read(&e, hash, 0, NULL);
    if (r == KV_E_CORRUPT)
        return entry_drop_at(kind, hash);
    return r == INIT_E_NOBINARY ? 0 : r < 0 ? r : 1;
}

/* A direct app's runtime is an ordinary byte hash, available through
 * PUSH. Protect the pending app from eviction while reading this second
 * object. No lifetime in the binary pool is needed for the temporary copy. */
static int64_t runtime_for(int64_t binary, uint64_t size, uint64_t* bytes) {
    const uint8_t* image = cell_mem_map(binary, NULL);
    if (!image || size < SYS_BINARY_SHARED + sizeof(uint64_t))
        return SYS_E_INVALID;
    const uint8_t* id = image + SYS_BINARY_RUNTIME;
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    if (!memcmp(id, boot + SYS_BINARY_RUNTIME, SHA256_SIZE))
        return 0;
    struct binary_entry e;
    int64_t             r = entry_get(id, &e);
    if (r == 0) {
        if (e.size <= SYS_RUNTIME_HEADER || e.size > SYS_RUNTIME_MAX)
            return SYS_E_INVALID;
        int64_t keep = -1;
        for (uint32_t i = 0; i < OBJECTS_MAX; i++)
            if (objects[i].mem == binary)
                keep = i;
        r = frozen_copy(id, &e, keep);
        if (r >= 0)
            *bytes = e.size;
    }
    if (r == KV_E_CORRUPT)
        (void)entry_drop(id);
    return r == INIT_E_NOBINARY ? SYS_E_INVALID : r;
}

/* The object holding the cached binary hash: one that holds it already, or
 * a frozen copy of the entry's bytes (frozen_copy) in a slot taken for it.
 * Its index, or INIT_E_NOBINARY when the cache does not hold the hash,
 * KV_E_CORRUPT for an entry that is not this version's or not the binary
 * its key names (deleted), SYS_E_FULL, or the error. */
static int64_t object_for(const uint8_t hash[SHA256_SIZE]) {
    struct binary_entry e;
    int64_t             r = entry_get(hash, &e);
    if (r == KV_E_CORRUPT) {
        (void)entry_drop(hash);
    }
    if (r < 0) {
        return r;
    }
    int64_t o = object_holding(hash); /* filled from bytes that hashed to it */
    if (o < 0) {
        o = object_take();
        int64_t frozen = o < 0 ? o : frozen_copy(hash, &e, -1);
        if (frozen == KV_E_CORRUPT) {
            (void)entry_drop(hash);
        }
        if (frozen < 0) {
            return frozen;
        }
        objects[o].mem = frozen;
        objects[o].size = e.size;
        memcpy(objects[o].hash, hash, SHA256_SIZE);
    }
    objects[o].last_use = ++starts;
    return o;
}

/* A binary being stored: a new Space of its size, mapped whole and written
 * from its byte 0 on, each write hashed from init's own copy of it. A Space
 * no COMMIT has named goes with its last handle (cell/sys.h, SPACE_CREATE),
 * so a draft dropped leaves nothing. Its birth and cache entry publish together. */
struct draft {
    int64_t       space; /* its handle; 0 for no draft */
    uint64_t      id[2];
    uint8_t*      base;
    uint64_t      size;     /* the binary's bytes */
    uint64_t      at;       /* those written */
    uint64_t      prepared; /* its blocks made ready for a write, from the first */
    struct sha256 sum;      /* of the bytes written */
};
/* A push's, kept between its pieces: one, so a push that begins ends the
 * one before it, and one that stops short keeps its blocks until the next
 * begins or the run ends. And a build's, begun and ended inside its START. */
static struct draft pushed, built_draft;

static void draft_drop(struct draft* d) {
    if (d->space != 0) {
        cell_assert(cell_space_close(d->space) == 0);
    }
    memset(d, 0, sizeof *d);
}

/* Draft d of size bytes begun, the one before it dropped: 0, SYS_E_INVALID
 * for no byte, INIT_E_TOOBIG past INIT_BINARY_MAX, SYS_E_FULL when init
 * has no run of slots that long, or Bedrock's error. The caps are met where
 * the draft is stored (draft_store), once its hash says whether the cache
 * holds it already. */
static int64_t draft_begin(struct draft* d, uint64_t size) {
    draft_drop(d);
    if (size == 0 || size > INIT_BINARY_MAX) {
        return size == 0 ? SYS_E_INVALID : INIT_E_TOOBIG;
    }
    uint64_t blocks = (size - 1) / SYS_BLOCK_SIZE + 1;
    int64_t  h = cell_space_create(cell_store_handle(), blocks, SYS_SPACE_PRIVATE, d->id);
    uint8_t* base = h < 0 ? NULL : cell_space_map(h, 0, blocks);
    if (base == NULL) {
        if (h > 0) {
            cell_assert(cell_space_close(h) == 0);
        }
        memset(d, 0, sizeof *d);
        return h < 0 ? h : SYS_E_FULL;
    }
    d->space = h;
    d->base = base;
    d->size = size;
    sha256_init(&d->sum);
    return 0;
}

/* n more bytes of draft d, from src. Each block is made ready before its
 * first byte (cell/sys.h, SPACE_PREPARE), where having no room is a
 * result: a store into a block Bedrock has no room for would end init. 0,
 * SYS_E_INVALID with no draft or past its size, or Bedrock's refusal. */
static int64_t draft_write(struct draft* d, const uint8_t* src, uint64_t n) {
    if (d->space == 0 || n == 0 || n > d->size - d->at) {
        return SYS_E_INVALID;
    }
    while (d->prepared * SYS_BLOCK_SIZE < d->at + n) { /* Bound: the draft's blocks */
        int64_t r = cell_space_prepare(d->base + d->prepared * SYS_BLOCK_SIZE);
        if (r < 0) {
            return r;
        }
        d->prepared++;
    }
    memcpy(d->base + d->at, src, n);
    sha256_update(&d->sum, d->base + d->at, n);
    d->at += n;
    return 0;
}

/* Draft d's entry put under hash and committed with its Space, in one
 * COMMIT without SYNC: 0, or the error with the entry taken back. An
 * entry that could not be taken back names a Space that goes with the
 * draft, and is dropped where it is next read. */
static int64_t draft_commit(struct draft* d, uint8_t kind, const uint8_t hash[SHA256_SIZE]) {
    struct binary_entry e = {
        .version = ENTRY_VERSION, .size = d->size, .space = { d->id[0], d->id[1] }
    };
    uint8_t key[BINARY_KEY];
    cache_key(key, kind, hash);
    int64_t r = cache_write(key, BINARY_KEY, (const uint8_t*)&e, sizeof e);
    if (r < 0) {
        return r;
    }
    int64_t handles[2] = { cell_store_handle(), d->space };
    int64_t g = cell_commit(handles, 2, 0);
    if (g < 0) {
        if (cache_write(key, BINARY_KEY, NULL, 0) < 0) {
            SAY("init: the entry of a binary whose commit was refused could not be deleted\n");
        }
        return g;
    }
    dirty = 0;   /* the store went with it */
    garbage = 1; /* unpinned, the binary is garbage once nothing runs it */
    return 0;
}

static int64_t saved_needed(const uint8_t hash[32], uint64_t size);
static int64_t entry_has(uint8_t kind, const uint8_t hash[32]);
static int64_t entry_copy(uint8_t kind, const uint8_t hash[32], int64_t keep);

/* The entries that draft d's bytes lack under hash: a bit for the one that
 * older inits read, whatever they reach it by, and one for a saved
 * program's when one needs it. Or the error. A damaged entry is deleted
 * here, and so lacked. */
enum { LACKS_OLDER = 1, LACKS_SAVED = 2 };
static int64_t draft_lacks(const struct draft* d, const uint8_t hash[SHA256_SIZE]) {
    int64_t older = entry_sound(BINARY_ENTRY, hash);
    int64_t own = older < 0 ? older : entry_sound(SAVED_ENTRY, hash);
    int64_t needed = own < 0 ? own : saved_needed(hash, d->size);
    if (needed < 0)
        return needed;
    return (older ? 0 : LACKS_OLDER) | (own || !needed ? 0 : LACKS_SAVED);
}

/* The whole draft d, whose bytes are hash's, stored under hash, and the
 * draft ended: 1 when the cache holds those bytes already in each entry
 * they need. Else what is damaged or missing is written, so that a push
 * repairs, when the caps have room for it (room): 0. Or the error. */
static int64_t draft_store(struct draft* d, const uint8_t hash[SHA256_SIZE]) {
    int64_t lacks = d->space != 0 && d->at == d->size ? draft_lacks(d, hash) : SYS_E_INVALID;
    if (lacks <= 0) {
        draft_drop(d);
        return lacks < 0 ? lacks : 1;
    }
    draft_runtime = runtime_digest(d->base, d->size);
    draft_kept_runtime = false;
    int64_t r = room(d->size);
    if (r == 0)
        r = draft_commit(d, lacks & LACKS_SAVED ? SAVED_ENTRY : BINARY_ENTRY, hash);
    /* A refused draft never installs the edge that just protected
     * this runtime. Let the next write reclaim it under pressure. */
    if (r < 0 && draft_kept_runtime)
        garbage = 1;
    draft_runtime = NULL;
    draft_drop(d);
    if (r == 0 && lacks == (LACKS_OLDER | LACKS_SAVED))
        r = entry_copy(BINARY_ENTRY, hash, preparing_object);
    /* room answers INIT_E_COMPILER where a collection needs the compiler. */
    if ((r == SYS_E_FULL || r == INIT_E_COMPILER) && entry_has(SAVED_ENTRY, hash) > 0) {
        SAY("init: no room for the copy of a binary that an older Garden reads\n");
        r = lacks & LACKS_SAVED ? 0 : 1; /* the saved program is whole all the same */
    }
    return r;
}

/* Store an exact content leaf independently of the compiler cache. */
static int64_t store_artifact(const uint8_t* bytes, uint64_t size, const uint8_t hash[32]) {
    struct draft* d = &built_draft;
    int64_t       r = draft_begin(d, size);
    if (!r)
        r = draft_write(d, bytes, size);
    if (!r) {
        uint8_t digest[32];
        sha256_final(&d->sum, digest);
        if (!memcmp(digest, hash, 32)) {
            r = draft_store(d, digest);
            return r < 0 ? r : 0;
        }
        r = SYS_E_INVALID;
    }
    draft_drop(d);
    return r;
}

static int64_t entry_has(uint8_t kind, const uint8_t hash[32]) {
    uint8_t key[BINARY_KEY];
    cache_key(key, kind, hash);
    int64_t t = cache_read();
    if (t < 0)
        return t;
    const uint8_t* value;
    int64_t        n = kv_get(cache, t, key, sizeof key, &value);
    (void)kv_end_read(cache, t);
    return n >= 0 ? 1 : n == KV_E_NOTFOUND ? 0 : n;
}

/* Bytes that hash to hash, committed under a key of kind that is free. */
static int64_t entry_add(
    uint8_t kind, const uint8_t hash[32], const uint8_t* bytes, uint64_t size) {
    struct draft* d = &built_draft;
    int64_t       r = draft_begin(d, size);
    if (!r)
        r = draft_write(d, bytes, size);
    if (!r)
        r = room(size);
    if (!r)
        r = draft_commit(d, kind, hash);
    draft_drop(d);
    return r;
}

/* The binary under hash in an entry of kind too, its bytes checked. A
 * saved program and an older init each delete their own entry. One that is
 * there is read, since nothing else may do so before the other is gone. */
static int64_t entry_copy(uint8_t kind, const uint8_t hash[32], int64_t keep) {
    int64_t r = entry_sound(kind, hash);
    if (r)
        return r < 0 ? r : 0;
    struct binary_entry e;
    r = entry_get(hash, &e);
    int64_t mem = r < 0 ? r : frozen_copy(hash, &e, keep);
    if (mem == KV_E_CORRUPT)
        (void)entry_drop(hash);
    if (mem < 0)
        return mem;
    const uint8_t* bytes = cell_mem_frozen(mem, NULL);
    r = bytes ? entry_add(kind, hash, bytes, e.size) : SYS_E_FULL;
    drop(mem);
    return r;
}

/* PUSH: a piece of a binary (cell/init.h). Its header is copied out of
 * the gateway's reach before it is read, and its bytes into the draft,
 * where what init hashes is its own copy. The piece at offset 0 begins a
 * draft, ending the push before it that was not whole, and the last
 * stores it under the hash of its bytes (draft_store): 0 stored, 1 held,
 * the hash in hash. INIT_PUSH_MORE for a piece that is not the last, or
 * the error with the draft dropped. */
static int64_t push(const struct init_request* q, uint8_t hash[SHA256_SIZE]) {
    struct init_push p;
    if (transfer == NULL || q->size <= sizeof p || q->size > INIT_TRANSFER_SIZE) {
        return SYS_E_INVALID;
    }
    memcpy(&p, transfer, sizeof p);
    struct draft* d = &pushed;
    int64_t       r = p.offset == 0 ? draft_begin(d, p.total) : 0;
    if (r == 0 && (d->space == 0 || p.total != d->size || p.offset != d->at)) {
        r = SYS_E_INVALID;
    }
    if (r == 0) {
        r = draft_write(d, transfer + sizeof p, q->size - sizeof p);
    }
    if (r < 0) {
        draft_drop(d);
        return r;
    }
    if (d->at < d->size) {
        return INIT_PUSH_MORE;
    }
    sha256_final(&d->sum, hash);
    held = hash; /* until the request ends: not the collection's to delete */
    return draft_store(d, hash);
}

/* Whether the binary in pool object o carries program's code identity in
 * its trailer, or has no trailer (trailer_matches). */
static int object_matches(int64_t o, const uint8_t program[32]) {
    struct sys_program trailer;
    if (objects[o].size < sizeof trailer) {
        return 1;
    }
    object_trailer(o, &trailer);
    return trailer_matches(&trailer, program);
}

static struct build_error_reply build_failure;
static uint32_t                 diagnostic_size;
_Static_assert(
    sizeof(struct build_error_reply) < sizeof(struct build_result),
    "a result's size tells it apart");

/* The next message of a build's reply Channel, on which init has a credit,
 * into msg, of at most max bytes: its size, or INIT_E_BUILD for what is no
 * such message. It can bring one capability if there is a mem to put it
 * in. What else arrives is served as between requests. Once the deadline
 * has passed or the source cell has gone the credit is taken back:
 * INIT_E_BUILD with a diagnostic, or INIT_E_COMPILER. */
static int64_t build_await(int64_t mine, uint64_t deadline, void* msg, uint32_t max, int64_t* mem) {
    bool full = false;
    for (;;) {
        int source_gone = !cell_of(source_cell);
        int expired = full || build_now() >= deadline || source_gone;
        if (expired && cancel_reply(mine) < 0)
            fail("cancel build reply credit");
        uint32_t head = cell_event_head();
        bool     handled = false;
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)mine) {
                if (expired)
                    continue;
                if (target_request(e, i, 0)) {
                    handled = true;
                    break;
                }
                if (e->kind == SYS_EVENT_MESSAGE && requests && e->endpoint == (uint64_t)requests) {
                    if (request(e, i, REQUEST_LOOKUP)) {
                        handled = true;
                        break;
                    }
                    continue;
                }
                lifecycle(e);
                cell_event_remove(i);
                handled = true;
                break;
            }
            int64_t n = INIT_E_BUILD;
            if (e->kind == SYS_EVENT_MESSAGE && e->ncaps <= (mem ? 1u : 0u) && e->size <= max) {
                memcpy(msg, e->payload, e->size);
                n = e->size;
                if (e->ncaps)
                    *mem = (int64_t)e->caps[0];
            } else {
                for (uint32_t c = 0; c < e->ncaps; c++)
                    drop((int64_t)e->caps[c]);
            }
            cell_event_remove(i);
            return n;
        }
        if (expired) {
            if (full)
                return SYS_E_FULL;
            static const char timeout[] = "source: build deadline expired";
            if (!source_gone) {
                memcpy(build_failure.diagnostic, timeout, sizeof timeout - 1);
                diagnostic_size = sizeof timeout - 1;
            }
            return source_gone ? INIT_E_COMPILER : INIT_E_BUILD;
        }
        if (!handled)
            full = cell_wait_after(head, deadline) == SYS_E_FULL;
    }
}

/* A build's bytes into the cache under hash, from the Memory that Source
 * checked them in. Read them only if no capability can write them any more.
 * program is the code hash that their trailer has to name, or NULL. Drops mem. */
static int64_t store_memory(
    int64_t mem, uint64_t size, const uint8_t hash[32], const uint8_t* program) {
    struct sys_mem_info info;
    const uint8_t*      bytes = cell_mem_frozen(mem, &info);
    int64_t             r = INIT_E_BUILD;
    if (bytes && size <= info.size && (!program || program_matches(bytes, (uint32_t)size, program)))
        r = store_artifact(bytes, size, hash);
    drop(mem);
    return r;
}

static bool compatible_build(const struct build_metadata* meta) {
    return !memcmp(meta->bedrock, no_bedrock, 32) || !memcmp(meta->bedrock, approved.bedrock, 32);
}

static int64_t store_build(
    int64_t mine, const struct build_request* q, const uint8_t key[COMPILED_KEY], bool starting) {
    int64_t             r;
    struct build_result built = { 0 };
    int64_t             mem = 0;
    r = build_await(mine, q->deadline, &built, sizeof built, &mem);
    if (r >= (int64_t)sizeof r && r <= (int64_t)sizeof build_failure) {
        memcpy(&build_failure, &built, (size_t)r);
        diagnostic_size = (uint32_t)r - sizeof r;
        r = build_failure.status < 0 ? build_failure.status : INIT_E_BUILD;
    } else if (r >= 0 && r != sizeof built) {
        r = INIT_E_BUILD;
    }
    uint32_t n = r < 0 ? 0 : metadata_size(&built.meta);
    if (r >= 0)
        r = n && mem ? 0 : INIT_E_BUILD;
    if (r == 0 && built.meta.size > BUILD_BINARY_MAX)
        r = INIT_E_TOOBIG; /* more than a build's result carries */
    if (r == 0 && memcmp(&q->identity, &built.identity, sizeof q->identity))
        r = INIT_E_BUILD;
    for (uint32_t i = 0; r == 0 && i < built.meta.count; i++)
        if (built.edges[i].kind != BUILD_CODE && built.edges[i].kind != BUILD_CONTENT)
            r = INIT_E_BUILD;
    /* The executable is the cache's binary under its own hash, and the row
     * is what names it for P and T. */
    if (r == 0)
        r = store_memory(mem, built.meta.size, built.meta.binary, q->identity.program);
    else if (mem)
        drop(mem);
    if (r < 0)
        return r;
    static uint8_t row[BUILD_TAG_SIZE + sizeof built.meta + sizeof built.edges];
    memcpy(row + BUILD_TAG_SIZE, &built.meta, sizeof built.meta);
    memcpy(row + BUILD_TAG_SIZE + sizeof built.meta, built.edges, n - sizeof built.meta);
    binding_tag(key, row + BUILD_TAG_SIZE, n, row);
    /* Until its row is there nothing names the binary but this: a write at
     * the cap collects. */
    const uint8_t* asked = held;
    held = built.meta.binary;
    r = cache_write(key, COMPILED_KEY, row, BUILD_TAG_SIZE + n);
    held = asked;
    garbage |= r >= 0;
    /* A build may be exported for another Bedrock. Never authorize a
     * start on this one just because the cache admitted the bytes. */
    if (r >= 0 && starting && !compatible_build(&built.meta))
        return SYS_E_UNSUPPORTED;
    return r;
}

static int64_t build_on_miss(const uint8_t key[COMPILED_KEY], const uint8_t* source) {
    if (!build_jobs || !compiler)
        return INIT_E_COMPILER;
    struct build_request q = { 0 };
    if (source)
        memcpy(q.source, source, 32);
    memcpy(&q.identity, key + 1, sizeof q.identity);
    q.deadline = build_now() + BUILD_REQUEST_NS;
    int64_t mine, reply_end;
    int64_t r = pair_of(1, &mine, &reply_end);
    if (r < 0)
        return r;
    cell_msg_recv(mine, 1);
    r = cell_msg_send(build_jobs, &q, sizeof q, &reply_end, 1, SYS_MSG_NOW);
    if (r < 0) {
        drop(mine);
        drop(reply_end);
        return r == SYS_E_FULL ? SYS_E_BUSY : r == SYS_E_CLOSED ? INIT_E_COMPILER : r;
    }
    r = store_build(mine, &q, key, true);
    drop(mine);
    return r;
}

/* Read just the authenticated choice and its direct edges. */
static int64_t compiled_row(const uint8_t key[COMPILED_KEY], struct build_result* result) {
    int64_t t = cache_read();
    if (t < 0)
        return t;
    const uint8_t*         row;
    int64_t                len = kv_get(cache, t, key, COMPILED_KEY, &row);
    struct build_metadata* m = &result->meta;
    bool                   found = len >= 0 && authenticated(key, row, len, m);
    if (found)
        memcpy(result->edges, row + BUILD_TAG_SIZE + sizeof *m, m->count * sizeof *result->edges);
    (void)kv_end_read(cache, t);
    if (!found)
        return len < 0 && len != KV_E_NOTFOUND ? len : INIT_E_NOBINARY;
    return 0;
}

static int64_t compiled_payload(const uint8_t key[COMPILED_KEY], const struct build_metadata* m) {
    int64_t o = object_for(m->binary);
    if (o >= 0 && (objects[o].size != m->size || !object_matches(o, key + 1)))
        o = KV_E_CORRUPT;
    if (o == KV_E_CORRUPT || o == INIT_E_NOBINARY) {
        int64_t removed = cache_write(key, COMPILED_KEY, NULL, 0);
        garbage |= removed >= 0; /* compaction can reclaim the rejected row */
        return removed < 0 ? removed : o;
    }
    return o;
}

/* The pool object of the compiled row key, its metadata and edges into
 * result. Even a pool hit requires an authenticated P,T -> B lookup. The
 * executable is the cache's binary B (object_for), which hashes it where
 * it fills an object, and its trailer carries P's code identity.
 * INIT_E_NOBINARY for no row, one that does not authenticate, or one
 * whose binary the cache holds no longer, which is deleted: the caller
 * builds. KV_E_CORRUPT for a row whose binary is not B's bytes, not the
 * size it says or not P's, deleted too. */
static int64_t compiled_object(const uint8_t key[COMPILED_KEY], struct build_result* result) {
    int64_t r = compiled_row(key, result);
    if (r < 0)
        return r;
    return compiled_payload(key, &result->meta);
}

static int64_t resolve_code(
    const uint8_t hash[32], const uint8_t* source, struct build_result* result) {
    if (!installation_granted)
        return INIT_E_COMPILER;
    uint8_t key[COMPILED_KEY];
    compiled_key(key, hash, active_toolchain);
    int64_t o = compiled_object(key, result);
    if (o == INIT_E_NOBINARY) {
        int64_t r = build_on_miss(key, source);
        o = r < 0 ? r : compiled_object(key, result);
    }
    if (o >= 0 && !compatible_build(&result->meta))
        return SYS_E_UNSUPPORTED;
    return o;
}

/* The binaries that the compiled rows of this toolchain name, marked: a
 * listing has each of those under its program's hash. The store's error,
 * or 0; past MARKS_MAX rows the rest are not marked, and are listed. */
static int64_t mark_built(struct kv* s, int64_t t) {
    struct kv_cursor c;
    uint8_t          i = BINARY_ENTRY;
    int64_t          r = kv_seek(s, t, &c, &i, 1);
    mark_count = 0;
    for (uint64_t turn = 0; r == 0 && turn < ENTRIES_MAX && c.key[0] == i; turn++) {
        struct build_metadata meta;
        uint8_t               binary[BINARY_KEY];
        if (c.key_len == COMPILED_KEY && !memcmp(c.key + BINARY_KEY, active_toolchain, 32)
            && authenticated(c.key, c.value, c.value_len, &meta))
        {
            binary_key(binary, meta.binary);
            (void)mark_key(binary, BINARY_KEY);
        }
        r = kv_next(s, &c);
    }
    return r == KV_E_NOTFOUND ? 0 : r;
}

/* The listing into init's object, made at the first BINARIES with its READ
 * clone for the reply: the count of binaries, or SYS_E_FULL when they do not
 * fit, or the error. An entry that is not this version's is not listed. A
 * binary has one line: a compiled one is listed as its program, or as its
 * bytes once a pin shows those. */
static int64_t list_binaries(struct kv* s, int64_t t, uint64_t* at) {
    struct kv_cursor c;
    uint8_t          i = BINARY_ENTRY;
    int64_t          n = 0;
    int64_t          r = mark_built(s, t);
    r = r < 0 ? r : kv_seek(s, t, &c, &i, 1);
    for (uint64_t turn = 0; r == 0 && turn < ENTRIES_MAX; turn++) {
        if (c.key[0] > SAVED_ENTRY) {
            break;
        }
        uint8_t key[BINARY_KEY];
        if (c.key[0] == SAVED_ENTRY && c.key_len == BINARY_KEY) {
            const uint8_t* other;
            binary_key(key, c.key + 1);
            if (kv_get(s, t, key, sizeof key, &other) >= 0) {
                r = kv_next(s, &c); /* both entries of one binary are one line */
                continue;
            }
        }
        struct binary_entry   e;
        int64_t               size = entry_read(c.value, c.value_len, &e);
        struct build_metadata meta;
        int                   compiled =
            c.key_len == COMPILED_KEY && !memcmp(c.key + BINARY_KEY, active_toolchain, 32)
            && authenticated(c.key, c.value, c.value_len, &meta);
        if (compiled) {
            const uint8_t* own;
            size = meta.size;
            binary_key(key, meta.binary);
            bool held = kv_get(s, t, key, sizeof key, &own) >= 0;
            key[0] = SAVED_ENTRY;
            if (pins_showing(meta.binary) && (held || kv_get(s, t, key, sizeof key, &own) >= 0))
                size = 0;
        }
        if (c.key_len == BINARY_KEY)
            binary_key(key, c.key + 1);
        int built =
            c.key_len == BINARY_KEY && marked(key, BINARY_KEY) && pins_showing(c.key + 1) == 0;
        if ((c.key_len == BINARY_KEY || compiled) && size > 0 && !built) {
            struct init_binary m = { .size = (uint64_t)size };
            memcpy(m.hash, c.key + 1, SHA256_SIZE);
            m.pins = pins_showing(m.hash);
            m.cells = cells_running(compiled ? meta.binary : m.hash);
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

/* Init's listing object, made at the first request that writes it with its
 * READ clone for the reply: 0, or the error with nothing made. */
static int64_t listing_make(void) {
    if (listing != NULL) {
        return 0;
    }
    int64_t m = cell_mem_create(INIT_TRANSFER_SIZE);
    int64_t clone = m < 0 ? m : cell_cap_clone(m, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    listing = clone < 0 ? NULL : cell_mem_map(m, NULL);
    if (listing == NULL) {
        drop(m > 0 ? m : 0);
        drop(clone > 0 ? clone : 0);
        return m < 0 ? m : clone < 0 ? clone : SYS_E_FULL;
    }
    listing_clone = clone;
    return 0;
}

static int64_t binaries_request(void) {
    int64_t made = listing_make();
    if (made < 0) {
        return made;
    }
    int64_t t = cache_read();
    if (t < 0) {
        return t;
    }
    uint64_t at = sizeof(struct init_list);
    int64_t  r = pins_load(cache, t);
    int64_t  n = r < 0 ? r : list_binaries(cache, t, &at);
    (void)kv_end_read(cache, t);
    if (n < 0) {
        return n;
    }
    for (uint32_t i = 0; i < pin_count; i++) { /* room checked by list_binaries */
        struct init_pin p;
        memset(&p, 0, sizeof p);
        memcpy(p.hash, pins[i].root, SHA256_SIZE);
        memcpy(p.name, pins[i].name, pins[i].len);
        memcpy(listing + at, &p, sizeof p);
        at += sizeof p;
    }
    struct init_list l = { .binaries = (uint32_t)n, .pins = pin_count };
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
             ? finish_pin(prepare_pin(q->name, (uint32_t)n, q->hash), 0)
             : pin_del(q->name, (uint32_t)n);
}

/* ---- The boot space (docs/store.md, "The boot space") ----------------- */

/* A root's line names these roles; in a boot from the boot space each runs
 * under its label in the slot of its index. The home= role names the
 * binary that is on screen when nothing else is (src/sys/home.g), the
 * compositor's client as a plain binary is, with a Channel to the gateway
 * (start_home); a test run's line names it with the same word. */
static const char* const root_keys[ROOT_ROLES] = {
    "compositor=", "gateway=",   "replicator=", "source=",   "gpu=",   "home=",       "quic=",
    "gardenap=",   "clipboard=", "fs=",         "fsclient=", "vault=", "storeowner=", "llm="
};
static const char* const root_labels[ROOT_ROLES] = {
    "compositor", "gateway",   "replicator", "source",   "gpu",   "home",       "quic",
    "gardenap",   "clipboard", "fs",         "fsclient", "vault", "storeowner", "llm"
};

struct root_line {
    uint8_t has[ROOT_ROLES];
    uint8_t hash[ROOT_ROLES][SHA256_SIZE];
};

static uint8_t* slots; /* the boot space's blocks, mapped at a boot from it (root_binaries), */
                       /* or else at the first request that needs them */
static uint8_t slot_save[SYS_BLOCK_SIZE]; /* a slot as it was, until the commit that changed it */
static uint8_t slot_hashes[2 * (SYS_BOOT_SLOTS + 1) * (2 + 2 * BOOT_PROGRAMS_MAX)][SHA256_SIZE];
_Static_assert(BOOT_PROGRAMS_MAX >= ROOT_ROLES, "room for either slot format");
static uint32_t slot_hash_count; /* the hashes the slots name, for a collection */

static int hex_digit(char c) {
    return c >= '0' && c <= '9' ? c - '0' : c >= 'a' && c <= 'f' ? c - 'a' + 10 : -1;
}

/* A root's line of len bytes (cell/init.h): 0 with r filled, or
 * SYS_E_INVALID. Bound: a word per role. */
static int64_t line_parse(const char* line, uint64_t len, struct root_line* r) {
    memset(r, 0, sizeof *r);
    uint64_t i = 0;
    for (uint32_t w = 0; w < ROOT_ROLES && i < len; w++) {
        if (w != 0 && (line[i] != ' ' || ++i == len)) {
            return SYS_E_INVALID;
        }
        uint32_t k = 0;
        uint64_t klen = 0;
        for (; k < ROOT_ROLES; k++) {
            klen = length(root_keys[k], 16);
            if (len - i >= klen && memcmp(line + i, root_keys[k], klen) == 0) {
                break;
            }
        }
        if (k == ROOT_ROLES || r->has[k] || len - i - klen < 2 * SHA256_SIZE) {
            return SYS_E_INVALID;
        }
        i += klen;
        for (uint32_t d = 0; d < 2 * SHA256_SIZE; d++) {
            int v = hex_digit(line[i + d]);
            if (v < 0) {
                return SYS_E_INVALID;
            }
            r->hash[k][d / 2] = (uint8_t)(d % 2 == 0 ? v << 4 : r->hash[k][d / 2] | v);
        }
        i += 2 * SHA256_SIZE;
        r->has[k] = 1;
    }
    uint32_t count = 0;
    for (uint32_t k = 0; k < ROOT_ROLES; k++)
        count += r->has[k];
    if (count > SYS_BOOT_BINARIES_MAX || (r->has[ROLE_FS_CLIENT] && !r->has[ROLE_FS]))
        return SYS_E_INVALID;
    if (i != len || !r->has[ROLE_GATEWAY] || r->has[ROLE_QUIC] != r->has[ROLE_GARDENAP]
        || (r->has[ROLE_VAULT] && r->has[ROLE_REPLICATOR] && !r->has[ROLE_GARDENAP])
        || (r->has[ROLE_GARDENAP] && !r->has[ROLE_VAULT])
        || (r->has[ROLE_GARDENAP] && !r->has[ROLE_SOURCE])
        || (r->has[ROLE_STORE_OWNER] && (!r->has[ROLE_GARDENAP] || !r->has[ROLE_REPLICATOR]))
        || (r->has[ROLE_LLM] && (!r->has[ROLE_FS] || !r->has[ROLE_GPU])))
        return SYS_E_INVALID;
    return 0;
}

/* The boot space's slots, mapped: NULL when the map is refused. */
static uint8_t* slots_map(void) {
    if (slots == NULL) {
        slots = cell_space_map(boot_space, 0, bank ? 2 * SYS_BOOT_SLOTS : SYS_BOOT_SLOTS);
    }
    return slots;
}

static struct sys_boot_slot* bank_slot(uint8_t which, uint32_t k) {
    uint32_t block = which == 2 ? SYS_BOOT_SLOTS + k : k;
    return (struct sys_boot_slot*)(slots + (uint64_t)block * SYS_BLOCK_SIZE);
}

static struct sys_boot_slot* slot_at(uint32_t k) {
    return bank_slot(bank, k);
}

/* Whether slot k's header says it holds a root; Bedrock checks the rest. */
static int root_header(const struct sys_boot_slot* s) {
    if (s->magic != SYS_BOOT_SLOT_MAGIC || s->state != SYS_BOOT_SLOT_ROOT)
        return 0;
    if (boot_source(s))
        return boot_bound(s);
    return s->version == SYS_BOOT_SLOT_VERSION && s->line_len < SYS_BOOT_LINE_MAX;
}

static int slot_root(uint32_t k) {
    return root_header(slot_at(k));
}

/* A slot may have been replaced while its original build still runs. */
static bool running_slot(uint32_t k) {
    const struct sys_boot_slot* s = slot_at(k);
    bool                        source = boot_source(s);
    return source == (system_root.ready != 0) && root_header(s)
        && !memcmp(launch_build, source ? s->binding : s->root, 32);
}

/* Only a change of program on the same foundation. Bedrock already
 * checked both inline binaries in good. Reuse them in place. */
static bool same_owner(const struct sys_boot_slot* a, const struct sys_boot_slot* b) {
    return boot_source(a) && a->version == b->version && a->bedrock_size == b->bedrock_size
        && a->init_size == b->init_size && !memcmp(a->bedrock_hash, b->bedrock_hash, 32)
        && !memcmp(a->init_hash, b->init_hash, 32);
}

/* One entry in init's index, outside the binary and public pin prefixes.
 * Only a confirmation writes it. Key by the successor's exact binding
 * so a different owner changing good cannot make a stale choice live. */
static uint8_t previous_prefix(uint8_t which) {
    return which == 0 ? 'r' : which == 1 ? 'A' : 'B';
}

static int64_t previous_read(uint8_t which, struct sys_boot_slot* previous) {
    const struct sys_boot_slot* good = bank_slot(which, SYS_BOOT_SLOT_GOOD);
    if (!boot_source(good) || !root_header(good))
        return KV_E_NOTFOUND;
    int64_t t = cache_read();
    if (t < 0)
        return t;
    uint8_t key[33] = { previous_prefix(which) };
    memcpy(key + 1, good->binding, 32);
    const uint8_t* value;
    int64_t        n = kv_get(cache, t, key, sizeof key, &value);
    if (n == sizeof *previous)
        memcpy(previous, value, sizeof *previous);
    cell_assert(kv_end_read(cache, t) == 0);
    if (n < 0)
        return n;
    if (n != sizeof *previous || !root_header(previous) || previous->attempts
        || !same_owner(previous, good) || !memcmp(previous->binding, good->binding, 32))
        return KV_E_CORRUPT;
    return 0;
}

/* A boot from the boot space: the line of the slot Bedrock booted, read from
 * the boot space, which nothing has written since Bedrock checked the slot and
 * counted its attempt; the line's binaries from the cache, each in an object
 * of its own; the words of a test run made from it, a role and a slot
 * each, so that the roles are wired as a test run's are. The pool is
 * fresh, so each object is a new one, and the binary keeps it for its
 * cell's record (start_binary). */
/* QUIC owns slot 2 in every AP root. The raw replicator owns it on a raw
 * link. A combined root places ordinary KVR after all the AP-only roles,
 * and the llm cell after those. */
#define ROOT_SLOT_FREE 255
static const uint8_t root_slot_for_role[ROOT_ROLES] = {
    0, 1, 2, 3, 4, 5, 2, 6, 7, ROOT_SLOT_FREE, ROOT_SLOT_FREE, 8, ROOT_SLOT_FREE, ROOT_SLOT_FREE
};
_Static_assert(SYS_BOOT_BINARIES_MAX >= 11, "nine slots of fixed roles and the filesystem's two");
static void root_binary(uint32_t slot, int64_t o, const char* label) {
    struct binary* b = &binaries[slot];
    b->present = 1;
    b->mem = objects[o].mem;
    b->size = objects[o].size;
    memcpy(b->path, label, length(label, SYS_BOOT_PATH_MAX - 1) + 1);
    b->object = (uint8_t)(o + 1);
    binary_count++;
}

static void root_binaries(void) {
    if (slots_map() == NULL || !slot_root(root_slot)) {
        fail("the slot Bedrock booted is not a root in the boot space");
    }
    const struct sys_boot_slot* s = slot_at(root_slot);
    memcpy(launch_build, s->root, 32);
    struct root_line r;
    if (line_parse(s->line, s->line_len, &r) < 0) {
        fail("the root's line");
    }
    memset(words, 0, sizeof words);
    uint64_t n = 0;
    uint8_t  slots_for_role[ROOT_ROLES];
    memcpy(slots_for_role, root_slot_for_role, sizeof slots_for_role);
    if (r.has[ROLE_GARDENAP])
        slots_for_role[ROLE_REPLICATOR] = ROOT_SLOT_FREE;
    uint32_t occupied = 0;
    for (uint32_t k = 0; k < ROOT_ROLES; k++) {
        if (r.has[k] && slots_for_role[k] != ROOT_SLOT_FREE)
            occupied |= 1u << slots_for_role[k];
    }
    /* Place the whole AP-only root first, including both filesystem roles. */
    static const uint8_t extra[] = {
        ROLE_FS, ROLE_FS_CLIENT, ROLE_REPLICATOR, ROLE_STORE_OWNER, ROLE_LLM
    };
    for (uint32_t i = 0; i < sizeof extra; i++) {
        uint32_t k = extra[i];
        if (!r.has[k] || slots_for_role[k] != ROOT_SLOT_FREE)
            continue;
        uint32_t slot = 0;
        while (slot < SYS_BOOT_BINARIES_MAX && (occupied & (1u << slot)))
            slot++;
        if (slot == SYS_BOOT_BINARIES_MAX)
            fail("a staged root exceeds the binary limit");
        slots_for_role[k] = (uint8_t)slot;
        occupied |= 1u << slot;
    }
    for (uint32_t k = 0; k < ROOT_ROLES; k++) {
        if (!r.has[k])
            continue;
        int64_t o = object_for(r.hash[k]);
        if (o < 0) {
            SAY("init: the binary of the root's ");
            put_str(root_keys[k]);
            SAY(" is not in the binary cache\n");
            cell_exit(1);
        }
        uint32_t slot = slots_for_role[k];
        root_binary(slot, o, root_labels[k]);
        const char* word = root_keys[k];
        memcpy(words + n, word, length(word, 16));
        n += length(word, 16);
        if (slot >= 10)
            words[n++] = (char)('0' + slot / 10);
        words[n++] = (char)('0' + slot % 10);
        words[n++] = ' ';
    }
    SAY("init: a root from slot ");
    put_u64(root_slot);
    SAY(": its binaries from the cache; the words: ");
    put_str(words);
    SAY("\n");
}

/* The boot space and the cache, committed with SYNC: 0, or the error. */
static int64_t slots_commit(void) {
    int64_t r = write_unpins();
    if (r < 0)
        return r;
    int64_t handles[2] = { boot_space, cell_store_handle() };
    int64_t g = cell_commit(handles, 2, SYS_COMMIT_SYNC);
    if (g >= 0) {
        dirty = 0;
    }
    return g < 0 ? g : 0;
}

/* Init keeps the boot handle. Once the old bytes are back, settle just
 * that Space to release every successful PREPARE on a refused request. */
static int64_t slots_restored(int64_t error) {
    int64_t g = cell_commit(&boot_space, 1, 0);
    return g < 0 ? g : error;
}

/* Every hash the slots name, their binaries' and their lines', for a
 * collection: 0, the map's refusal, or SYS_E_INVALID when a slot holds
 * what this init cannot read whole, a header of another version or a line
 * with a word it does not know. What such a root names is not known here,
 * and a collection that went on would delete it as garbage: a later
 * init's root, booted back from, would find its binaries gone. */
static int64_t bank_hashes_load(uint8_t which) {
    struct sys_boot_slot previous;
    int64_t              found = previous_read(which, &previous);
    if (found < 0 && found != KV_E_NOTFOUND)
        return found;
    for (uint32_t k = 0; k < SYS_BOOT_SLOTS + (found == 0); k++) {
        const struct sys_boot_slot* s = k == SYS_BOOT_SLOTS ? &previous : bank_slot(which, k);
        if (s->magic == 0 && s->state == SYS_BOOT_SLOT_EMPTY)
            continue;
        if (!root_header(s) || (which && !boot_source(s)))
            return SYS_E_INVALID;
        struct root_line r;
        memcpy(slot_hashes[slot_hash_count++], s->bedrock_hash, SHA256_SIZE);
        memcpy(slot_hashes[slot_hash_count++], s->init_hash, SHA256_SIZE);
        if (boot_source(s)) {
            for (uint32_t i = 0; i < s->program_count; i++) {
                const struct sys_boot_program* p = &s->programs[i];
                memcpy(slot_hashes[slot_hash_count++], p->binary, 32);
                /* No boot reads these services' build rows. They stay
                 * until collection stops following rows
                 * (docs/source_plan.md). */
                if (!memcmp(p->code, approved.gateway, 32) || !memcmp(p->code, approved.vault, 32)
                    || !memcmp(p->code, approved.clipboard, 32))
                    memcpy(slot_hashes[slot_hash_count++], p->code, 32);
            }
            continue;
        }
        if (line_parse(s->line, s->line_len, &r) < 0) {
            return SYS_E_INVALID; /* a line with a word this init does not know */
        }
        for (uint32_t i = 0; i < ROOT_ROLES; i++) {
            if (r.has[i]) {
                memcpy(slot_hashes[slot_hash_count++], r.hash[i], SHA256_SIZE);
            }
        }
    }
    return 0;
}

static int64_t slot_hashes_load(void) {
    slot_hash_count = 0;
    if (!slots_map())
        return SYS_E_FULL;
    int64_t r = bank_hashes_load(bank);
    if (r < 0 || !bank)
        return r;
    return bank_hashes_load(bank == 1 ? 2 : 1);
}

static int slot_named(const uint8_t hash[SHA256_SIZE]) {
    for (uint32_t i = 0; i < slot_hash_count; i++) {
        if (memcmp(slot_hashes[i], hash, SHA256_SIZE) == 0) {
            return 1;
        }
    }
    return 0;
}

/* A root's hash (cell/sys.h): over GRDNROOT, the version, the two binary
 * hashes and the line. */
static void root_hash(const struct sys_boot_slot* s, uint8_t out[SHA256_SIZE]) {
    uint64_t      magic = SYS_ROOT_MAGIC;
    uint32_t      version = SYS_ROOT_VERSION;
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, &magic, sizeof magic);
    sha256_update(&h, &version, sizeof version);
    sha256_update(&h, s->bedrock_hash, SHA256_SIZE);
    sha256_update(&h, s->init_hash, SHA256_SIZE);
    sha256_update(&h, &s->line_len, sizeof s->line_len);
    sha256_update(&h, s->line, s->line_len);
    sha256_final(&h, out);
}

/* The cached binary hash read into optional dst, a slot's region of max
 * bytes, and checked against hash (cell_binary_read): its size, or
 * INIT_E_NOBINARY, INIT_E_TOOBIG, KV_E_CORRUPT (with *corrupt the hash, an
 * entry to drop), or the error. */
static int64_t stage_binary(
    const uint8_t hash[SHA256_SIZE], uint64_t max, uint8_t* dst, const uint8_t** corrupt) {
    struct binary_entry e;
    int64_t             r = entry_get(hash, &e);
    if (r == 0) {
        r = e.size > max ? INIT_E_TOOBIG : cell_binary_read(&e, hash, 0, dst);
    }
    if (r == KV_E_CORRUPT) {
        *corrupt = hash;
    }
    return r < 0 ? r : (int64_t)e.size;
}

/* The rest of the slot is private until all builds have succeeded. Restore
 * the old trial on a cache read or commit failure. */
static int64_t stage_write(struct sys_boot_slot* h) {
    const uint8_t* corrupt = NULL;
    if (bank
        && (!boot_source(h) || memcmp(h->init_hash, approved.init, 32)
            || memcmp(h->bedrock_hash, approved.bedrock, 32)))
        return SYS_E_UNSUPPORTED;
    uint8_t* b = (uint8_t*)slot_at(SYS_BOOT_SLOT_TRIAL);
    int64_t  r = cell_space_prepare(b);
    if (r < 0)
        return r;
    memcpy(slot_save, b, SYS_BLOCK_SIZE);
    memset(b, 0, SYS_BLOCK_SIZE);
    int64_t bedrock_size = stage_binary(
        h->bedrock_hash, SYS_BOOT_SLOT_BEDROCK_MAX, b + SYS_BOOT_SLOT_BEDROCK, &corrupt);
    int64_t init_size =
        bedrock_size < 0
            ? bedrock_size
            : stage_binary(h->init_hash, SYS_BOOT_SLOT_INIT_MAX, b + SYS_BOOT_SLOT_INIT, &corrupt);
    if (init_size < 0) {
        memcpy(b, slot_save, SYS_BLOCK_SIZE);
        r = slots_restored(init_size);
        if (corrupt)
            (void)entry_drop(corrupt);
        return r;
    }
    h->bedrock_size = (uint64_t)bedrock_size;
    h->init_size = (uint64_t)init_size;
    memcpy(b, h, sizeof *h);
    r = slots_commit();
    if (r < 0) {
        memcpy(b, slot_save, SYS_BLOCK_SIZE);
        return slots_restored(r);
    }
    return r;
}

struct boot_image {
    struct sys_program         trailer;
    struct cell_asset_manifest manifest;
};

static bool boot_runtime(const uint8_t* image, uint64_t size) {
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    return size >= SYS_BINARY_RUNTIME + SHA256_SIZE
        && !memcmp(image + SYS_BINARY_RUNTIME, boot + SYS_BINARY_RUNTIME, SHA256_SIZE);
}

static int64_t check_boot_image(
    int64_t mem, uint64_t size, const uint8_t code[32], bool root, struct boot_image* out) {
    if (size > SYS_PROGRAM_SIZE_MAX)
        return INIT_E_TOOBIG;
    struct sys_mem_info info;
    const uint8_t*      image = cell_mem_map(mem, &info);
    if (!image)
        return SYS_E_FULL;
    if (size > info.size || size < sizeof out->trailer)
        return INIT_E_BUILD;
    if (!boot_runtime(image, size))
        return SYS_E_UNSUPPORTED;
    memcpy(&out->trailer, image + size - sizeof out->trailer, sizeof out->trailer);
    if (memcmp(out->trailer.magic, SYS_PROGRAM_MAGIC, 8) || memcmp(out->trailer.key.code, code, 32))
        return INIT_E_BUILD;
    struct sys_namespace_access access;
    if (root && !cell_namespace_access(image, size, 0, &access, NULL))
        return INIT_E_BUILD;
    if (root && (access.reads & ~1u))
        return SYS_E_RIGHTS; /* a direct start supplies no external namespace bindings */
    return cell_assets(image, size, &out->manifest) ? 0 : INIT_E_ASSETS;
}

/* Only the verified native Source can satisfy a content edge. Its live
 * cell index need not be the binary index after a source boot. In that
 * case verify the retained copy instead of making another draft. */
static int64_t prepare_content(const uint8_t hash[32]) {
    if (source_cell == NONE || memcmp(hash, approved.source, 32))
        return SYS_E_UNSUPPORTED;
    if (system_root.ready) {
        const uint8_t* corrupt = NULL;
        return stage_binary(hash, SYS_PROGRAM_SIZE_MAX, NULL, &corrupt);
    }
    const struct binary* source = &binaries[source_cell];
    if (source->size > SYS_PROGRAM_SIZE_MAX)
        return INIT_E_TOOBIG;
    const uint8_t* bytes = cell_mem_map(source->mem, NULL);
    return bytes ? store_artifact(bytes, source->size, hash) : SYS_E_FULL;
}

/* The growing table is the work list. A cache hit still has to supply
 * the selected bytes, trailer, runtime and asset bindings. */
static int64_t prepare_selection(
    struct staging_roots* candidate, const struct build_root* root, struct boot_blobs* blobs) {
    struct prepared_selection* s = &candidate->selection;
    selection_begin(s, root->code);
    for (uint32_t i = 0; i < s->count; i++) {
        const struct prepared_entry* p = &s->entries[i];
        if (p->kind == BUILD_CONTENT) {
            int64_t r = prepare_content(p->code);
            if (r >= 0)
                r = selection_bind(s, i, p->code, NULL, 0);
            if (r < 0)
                return r;
            continue;
        }
        struct build_result build;
        int64_t             o = resolve_code(p->code, candidate->slot->root, &build);
        if (o < 0)
            return o;
        if (!i && !memcmp(build.meta.bedrock, no_bedrock, 32))
            return SYS_E_UNSUPPORTED;
        struct boot_image image;
        int64_t r = check_boot_image(objects[o].mem, objects[o].size, p->code, i == 0, &image);
        if (r < 0)
            return r;
        r = require_blobs(blobs, &image.manifest);
        if (r < 0)
            return r;
        r = selection_bind(s, i, build.meta.binary, build.edges, build.meta.count);
        if (r < 0)
            return r;
        if (s->count > BOOT_PROGRAMS_MAX)
            return INIT_E_TOOBIG;
    }
    return selection_complete(s) ? 0 : INIT_E_BUILD;
}

/* One private reply endpoint per request. No subsequent request
 * can consume this answer, including after timeout or abandonment. */
static int64_t ask_source(const void* request, uint32_t size, void* answer, uint32_t capacity) {
    if (!build_jobs)
        return INIT_E_COMPILER;
    int64_t mine, reply;
    int64_t r = pair_of(1, &mine, &reply);
    if (r < 0)
        return r;
    cell_msg_recv(mine, 1);
    r = cell_msg_send(build_jobs, request, size, &reply, 1, SYS_MSG_NOW);
    if (r < 0)
        drop(reply);
    else {
        /* Allow the source lookup its receipt budget plus time to check
         * the graph, commit the pin and reply. */
        uint64_t until = build_now() + (30 + BUILD_RECEIPT_SECONDS) * UINT64_C(1000000000);
        r = build_await(mine, until, answer, capacity, NULL);
    }
    drop(mine);
    if (r == sizeof(int64_t)) {
        int64_t error;
        memcpy(&error, answer, sizeof error);
        return error < 0 ? error : INIT_E_BUILD;
    }
    return r < 0 ? r : r == capacity ? 0 : INIT_E_BUILD;
}

/* The header of a complete choice, with its blobs packed into one stored
 * leaf after the programs, and the binding over all of it. */
static int64_t retain_choice(
    struct sys_boot_slot* h, const struct prepared_selection* s, struct boot_blobs* blobs) {
    int64_t r = boot_retain(h, s);
    if (r < 0)
        return r;
    if (blobs->count) {
        if (h->program_count == BOOT_PROGRAMS_MAX)
            return INIT_E_TOOBIG;
        uint64_t size;
        int64_t  mem = pack_blobs(blobs, &size);
        if (mem < 0)
            return mem;
        struct cell_asset_catalog checked;
        if (!system_assets_open(&checked, mem, size)) {
            drop(mem);
            return INIT_E_ASSETS;
        }
        const uint8_t* bytes = checked.entries - 16;
        h->has_catalog = 1;
        struct sys_boot_program* leaf = &h->programs[h->program_count++];
        sha256(bytes, size, leaf->binary);
        memcpy(leaf->code, leaf->binary, 32);
        r = store_artifact(bytes, size, leaf->binary);
        drop(mem);
        if (r < 0)
            return r;
    }
    boot_binding(h, h->binding);
    return 0;
}

/* Ask only the verified Source on init's private build endpoint. A PUSH
 * and a self-reported binary trailer cannot identify a source closure. */
static int64_t stage_programs(struct staging_roots* candidate) {
    struct sys_boot_slot* h = candidate->slot;
    struct build_root     root;
    int64_t               r = ask_source(h->root, 32, &root, sizeof root);
    if (r < 0 || root.offline > 1)
        return r < 0 ? r : INIT_E_BUILD;
    memcpy(h->bedrock_hash, approved.bedrock, 32);
    memcpy(h->init_hash, root.offline ? approved.offline : approved.init, 32);
    /* Ask for just the selected image before building. A listed image
     * may have lost its Space during a full-disk sweep. A normal push
     * repairs it. Stage still checks the final copy. */
    const uint8_t* corrupt = NULL;
    r = stage_binary(h->init_hash, SYS_BOOT_SLOT_INIT_MAX, NULL, &corrupt);
    if (r == INIT_E_NOBINARY || r == KV_E_CORRUPT || r == INIT_E_TOOBIG)
        return root.offline ? INIT_E_NOGBOOT : INIT_E_NOBINARY;
    if (r < 0)
        return r;
    struct boot_blobs blobs = { 0 };
    r = prepare_selection(candidate, &root, &blobs);
    if (r == 0)
        r = retain_choice(h, &candidate->selection, &blobs);
    if (r == 0) { /* A saved program is the same choice without an approval. */
        h->version = SYS_BOOT_SLOT_APPROVED;
        approval_tag(PREPARED, h->binding, h->approval);
    }
    /* A slot can boot an older init, which has no saved entries. */
    for (uint32_t i = 0; i < h->program_count && r == 0; i++)
        r = older_copy(h->programs[i].binary);
    return r;
}

/* A stays in good even after the operator chooses B. Only a verified
 * gateway on a confirmed current boot may manage the next selection. */
static bool live_boot_owner(void) {
    return system_root.managed && system_root.confirmed && root_slot == SYS_BOOT_SLOT_CURRENT
        && running_slot(SYS_BOOT_SLOT_GOOD);
}

/* The sole writer holds this request through commit. A stage reviews a
 * Source hash. A choice additionally binds the actual launch and names
 * the exact build, even for a rebuild of the same Source hash. */
static bool reviewed(const struct init_request* q) {
    struct sha256 review;
    uint8_t       digest[32];
    sha256_init(&review);
    sha256_update(&review, installation, sizeof installation);
    if (q->kind == INIT_CHOOSE)
        sha256_update(&review, launch_build, 32);
    sha256_update(&review, q->hash, 32);
    sha256_update(&review, slot_at(SYS_BOOT_SLOT_CURRENT), sizeof(struct sys_boot_slot));
    sha256_update(&review, slot_at(SYS_BOOT_SLOT_TRIAL), sizeof(struct sys_boot_slot));
    sha256_final(&review, digest);
    return !memcmp(q->expected, digest, sizeof digest)
        && !memcmp(
            slot_at(SYS_BOOT_SLOT_CURRENT),
            slot_at(SYS_BOOT_SLOT_GOOD),
            sizeof(struct sys_boot_slot));
}

static int64_t stage(const struct init_request* q, uint8_t root[32]) {
    struct sys_boot_slot h = { .magic = SYS_BOOT_SLOT_MAGIC, .state = SYS_BOOT_SLOT_ROOT };
    int64_t              made = listing_make();
    if (made < 0 || !slots_map())
        return made < 0 ? made : SYS_E_FULL;
    if (q->kind == INIT_STAGE_SOURCE) {
        if (q->flags == INIT_STAGE_IF && !reviewed(q))
            return INIT_E_CHANGED;
        memcpy(h.root, q->hash, 32);
        struct staging_roots candidate = { .slot = &h };
        staging = &candidate;
        int64_t r = stage_programs(&candidate);
        staging = NULL;
        if (r < 0)
            return r;
    } else {
        struct root_line r;
        uint64_t         len = length(q->name, sizeof q->name);
        if (len >= SYS_BOOT_LINE_MAX || line_parse(q->name, len, &r) < 0
            || ((r.has[ROLE_COMPOSITOR] || r.has[ROLE_HOME]) && !r.has[ROLE_GPU]))
            return SYS_E_INVALID;
        memcpy(h.bedrock_hash, q->hash, 32);
        memcpy(h.init_hash, q->init_hash, 32);
        /* A copy can collect. The roles before it stay. */
        struct staging_roots candidate = { .slot = &h };
        for (uint32_t k = 0; k < ROOT_ROLES; k++)
            if (r.has[k])
                memcpy(
                    candidate.selection.entries[candidate.selection.count++].binary, r.hash[k], 32);
        staging = &candidate;
        int64_t kept = 0;
        for (uint32_t k = 0; k < ROOT_ROLES && kept == 0; k++) {
            struct binary_entry e;
            kept = r.has[k] ? entry_get(r.hash[k], &e) : 0;
            if (kept == KV_E_CORRUPT) {
                (void)entry_drop(r.hash[k]);
            }
            if (kept == 0 && r.has[k])
                kept = older_copy(r.hash[k]);
        }
        staging = NULL;
        if (kept < 0)
            return kept;
        h.version = SYS_BOOT_SLOT_VERSION;
        h.line_len = (uint32_t)len;
        memcpy(h.line, q->name, len);
        root_hash(&h, h.root);
    }
    memcpy(root, h.root, 32);
    return stage_write(&h);
}

/* Replacing just the header requires identical, checked inline regions.
 * The target's approval goes with it unless the caller has another. */
static int64_t write_current(
    const struct sys_boot_slot* target, uint64_t bytes, const uint8_t* approval) {
    struct sys_boot_slot* current = slot_at(SYS_BOOT_SLOT_CURRENT);
    int64_t               res = cell_space_prepare(current);
    if (res < 0)
        return res;
    memcpy(slot_save, current, bytes);
    if (current != target)
        memcpy(current, target, bytes);
    if (approval)
        memcpy(current->approval, approval, sizeof current->approval);
    current->attempts = 0;
    res = slots_commit();
    if (res < 0) {
        memcpy(current, slot_save, bytes);
        return slots_restored(res);
    }
    return res;
}

/* Only the final content leaf can be a public catalog. Return its
 * frozen Memory, zero for no catalog, or a refusal. The caller keeps
 * the Memory alive for as long as it uses the catalog. */
static int64_t open_boot_assets(const struct sys_boot_slot* s, struct cell_asset_catalog* out) {
    if (boot_edges(s) && !s->has_catalog)
        return 0;
    const struct sys_boot_program* p = &s->programs[s->program_count - 1];
    if (s->program_count == 1 || memcmp(p->code, p->binary, 32))
        return 0;
    struct binary_entry e;
    int64_t             mem = entry_get(p->binary, &e);
    if (!mem)
        mem = frozen_copy(p->binary, &e, -1);
    if (mem < 0)
        return mem == INIT_E_NOBINARY || mem == KV_E_CORRUPT ? INIT_E_ASSETS : mem;
    const uint8_t* bytes = cell_mem_frozen(mem, NULL);
    if (!bytes) {
        drop(mem);
        return SYS_E_FULL;
    }
    if (e.size < 8 || memcmp(bytes, CELL_ASSET_CATALOG_MAGIC, 8)) {
        drop(mem);
        return boot_edges(s) ? INIT_E_ASSETS : 0;
    }
    if (!system_assets_open(out, mem, e.size)) {
        drop(mem);
        return INIT_E_ASSETS;
    }
    return mem;
}

/* Check the candidate against its own committed assets without
 * disturbing the running system's catalog or repairing cache entries. */
static int64_t check_build(const struct sys_boot_slot* target) {
    struct cell_asset_catalog assets = { 0 };
    int64_t                   held_assets = open_boot_assets(target, &assets);
    if (held_assets < 0)
        return held_assets;
    uint32_t count = target->program_count - (held_assets != 0);
    int64_t  r = 0;
    for (uint32_t i = 0; i < count && !r; i++) {
        const struct sys_boot_program* p = &target->programs[i];
        int64_t                        size;
        int64_t                        mem = cell_cached_program(p->binary, &size);
        if (mem < 0) {
            r = mem == KV_E_NOTFOUND || mem == KV_E_CORRUPT ? INIT_E_NOBINARY : mem;
            break;
        }
        if (i && !memcmp(p->code, p->binary, 32)) {
            const uint8_t* image = cell_mem_map(mem, NULL);
            if (!image)
                r = SYS_E_FULL;
            else if (!boot_runtime(image, size))
                r = SYS_E_UNSUPPORTED;
        } else {
            struct boot_image checked;
            r = check_boot_image(mem, (uint64_t)size, p->code, i == 0, &checked);
            if (!r && !cell_public_assets(&assets, &checked.manifest, true))
                r = INIT_E_ASSETS;
            if (!r && !i && checked.trailer.direction != SYS_RIGHT_SEND)
                r = SYS_E_RIGHTS;
        }
        drop(mem);
    }
    drop(held_assets);
    return r;
}

/* An approved good is kept: only another approved selection may take its
 * place. Many disks have a key for one boot only, and one can be lost.
 * Then nothing in the slots verifies and there is nothing to keep. */
static bool good_approved(void) {
    return root_header(slot_at(SYS_BOOT_SLOT_GOOD)) && tagged(slot_at(SYS_BOOT_SLOT_GOOD), CHOSEN);
}

/* Only the owner's own requests come here, for target's build. said is a
 * copy of it whose approval counts, often target itself. Recovery and a
 * return install an earlier choice, with the approval it has. What init did
 * not prepare under this key it does not approve: it refuses, or without an
 * approved good to keep installs a selection that gets no services. Another
 * init gets no key from this image and its selections stay as they are. */
static int64_t write_chosen(
    const struct sys_boot_slot* target, const struct sys_boot_slot* said, uint64_t bytes) {
    if (target->version != SYS_BOOT_SLOT_APPROVED)
        return write_current(target, bytes, NULL);
    uint8_t tag[32]; /* said can be current, which the copy overwrites */
    memcpy(tag, said->approval, sizeof tag);
    if (!memcmp(target->init_hash, approved.init, 32)) {
        if (vouched(said))
            approval_tag(CHOSEN, target->binding, tag);
        else if (good_approved())
            return INIT_E_UNTAGGED;
    }
    return write_current(target, bytes, tag);
}

/* Keep the checked inline bytes of the running system. Selection spends
 * no attempt and does not authorize a restart or confirmation. */
static int64_t choose(const struct init_request* q) {
    const struct sys_boot_slot* trial = slot_at(SYS_BOOT_SLOT_TRIAL);
    if (!reviewed(q) || memcmp(q->hash, trial->binding, 32))
        return INIT_E_CHANGED;
    if (!root_header(trial) || !same_owner(trial, slot_at(SYS_BOOT_SLOT_GOOD))
        || !memcmp(trial->binding, launch_build, 32))
        return SYS_E_INVALID;
    int64_t r = check_build(trial);
    return r < 0 ? r : write_chosen(trial, trial, sizeof *trial);
}

/* A boot from good normally leaves the failed selection for inspection.
 * The standalone panel must also be able to review the next repair.
 * Only restore after a successful frame, for this exact installation.
 * Leave the source, trial and previous selections untouched. */
static void recover_panel(void) {
    struct sys_boot_slot* current = slot_at(SYS_BOOT_SLOT_CURRENT);
    struct sys_boot_slot* saved = slot_at(SYS_BOOT_SLOT_GOOD);
    if (!running_slot(SYS_BOOT_SLOT_GOOD) || !root_header(current) || !same_owner(current, saved)
        || current->attempts != SYS_BOOT_ATTEMPTS_MAX || saved->attempts
        || write_current(saved, sizeof *saved, NULL) < 0)
    {
        SAY("init: running good without changing current\n");
        return;
    }
    root_slot = SYS_BOOT_SLOT_CURRENT;
    SAY("init: restored good to current\n");
}

static void restore_previous(void) {
    struct sys_boot_slot target;
    if (!root_boot || root_slot != SYS_BOOT_SLOT_GOOD || !slots_map()
        || memcmp(slot_at(SYS_BOOT_SLOT_CURRENT), slot_at(SYS_BOOT_SLOT_GOOD), SYS_BLOCK_SIZE))
        fail("previous requires confirmed current");
    if (previous_read(bank, &target) < 0)
        fail("no previous build for good");
    int64_t r = check_build(&target);
    if (r == INIT_E_NOBINARY)
        fail("previous executable missing or corrupt");
    if (r == INIT_E_ASSETS)
        fail("boot dependency missing or invalid");
    if (r < 0)
        fail("previous program unavailable");
    if (write_current(&target, sizeof target, NULL) < 0)
        fail("cannot commit previous build");
    SAY("init: previous build installed in current\n");
    halt(SYS_HALT_RESTART);
}

/* ACTIVATE: the slot holding root, trial, good or current, copied to
 * current with no attempts and committed: 0, or the refusal with current
 * as it was. The caller restarts the run. */
static int64_t activate(const uint8_t hash[SHA256_SIZE]) {
    if (slots_map() == NULL) {
        return SYS_E_FULL;
    }
    /* A source hash can name several builds and the owner means one. Copy it
     * from trial, else good, since current's own bytes can be damaged. Of
     * the approvals its copies have, take one that verifies now. Without the
     * key none does, so what current says stays, then good. */
    const struct sys_boot_slot *target = NULL, *said = NULL;
    for (uint32_t i = 0; i < SYS_BOOT_SLOTS; i++) { /* current, good, trial */
        const struct sys_boot_slot* s = slot_at(i);
        if (!slot_root(i)
            || (memcmp(s->root, hash, SHA256_SIZE)
                && (!boot_source(s) || memcmp(s->binding, hash, SHA256_SIZE))))
            continue;
        if (target && memcmp(target->binding, s->binding, SHA256_SIZE))
            return INIT_E_BUILDS;
        if (!said || (!vouched(said) && vouched(s)))
            said = s;
        target = s;
    }
    return target ? write_chosen(target, said, SYS_BLOCK_SIZE) : INIT_E_NOBINARY;
}

/* Rotate the single previous header in the same SYNC as good. Return
 * one when the index needs rollback on refusal, zero for no change.
 * Even a packaged predecessor may have left a stale key for current. */
static int64_t remember_previous(
    const struct sys_boot_slot* current, const struct sys_boot_slot* good) {
    if (!boot_source(current)
        || (boot_source(good) && !memcmp(current->binding, good->binding, 32)))
        return 0;

    int64_t t = cache_read();
    if (t < 0)
        return t;
    struct kv_cursor c;
    uint8_t          key[33] = { previous_prefix(bank) };
    int64_t          r = kv_seek(cache, t, &c, key, 1);
    bool             replace = !r && c.key[0] == key[0];
    if (replace) {
        if (c.key_len == sizeof key)
            memcpy(key, c.key, sizeof key);
        else
            r = KV_E_FORMAT;
    }
    cell_assert(kv_end_read(cache, t) == 0);
    if (r < 0 && r != KV_E_NOTFOUND)
        return r;
    bool keep = same_owner(current, good) && root_header(good) && !good->attempts;
    if (!keep && !replace)
        return 0;

    /* Repeated offline confirmations generate obsolete KV pages. At
     * the cap compact the index alone. Sweeping needs the installation's key. */
    if (keep && cache_full(cache, 0)) {
        r = kv_compact(cache);
        int64_t settled = cache_commit();
        if (r < 0 || settled < 0)
            return r < 0 ? store_error(r) : settled;
        if (cache_full(cache, 0))
            return SYS_E_FULL;
    }

    int64_t w = cache_writer();
    if (w < 0)
        return w;
    if (replace) {
        r = kv_del(cache, w, key, sizeof key);
        if (r < 0)
            return cache_abort(w, r);
    }
    if (keep) {
        memcpy(key + 1, current->binding, 32);
        r = kv_put(cache, w, key, sizeof key, (const uint8_t*)good, sizeof *good);
        if (r < 0)
            return cache_abort(w, r);
    }
    memcpy(meta_before, cache->base, sizeof meta_before);
    cell_assert(kv_commit(cache, w) >= 0);
    return 1;
}

/* GOOD: current copied to good, both with no attempts, committed: 0, or
 * the refusal with both as they were; SYS_E_INVALID unless this run was
 * booted from current. */
static int64_t good(void) {
    if (!root_boot || root_slot != SYS_BOOT_SLOT_CURRENT) {
        return SYS_E_INVALID;
    }
    if (slots_map() == NULL) {
        return SYS_E_FULL;
    }
    if (!running_slot(SYS_BOOT_SLOT_CURRENT))
        return SYS_E_BUSY;
    struct sys_boot_slot* current = slot_at(SYS_BOOT_SLOT_CURRENT);
    uint8_t*              g = (uint8_t*)slot_at(SYS_BOOT_SLOT_GOOD);
    int64_t               res = cell_space_prepare(current);
    if (res < 0)
        return res;
    res = cell_space_prepare(g);
    if (res < 0)
        return slots_restored(res);
    int64_t rotated = remember_previous(current, slot_at(SYS_BOOT_SLOT_GOOD));
    if (rotated < 0)
        return slots_restored(rotated);
    uint32_t attempts = current->attempts;
    memcpy(slot_save, g, SYS_BLOCK_SIZE);
    memcpy(g, current, SYS_BLOCK_SIZE);
    slot_at(SYS_BOOT_SLOT_GOOD)->attempts = 0;
    current->attempts = 0;
    res = slots_commit();
    if (res < 0) {
        memcpy(g, slot_save, SYS_BLOCK_SIZE);
        current->attempts = attempts;
        if (rotated)
            res = entries_restore(cache, res);
        return slots_restored(res);
    }
    return res;
}

/* ROOTS marks the slot holding the running build. */
static int64_t roots_request(void) {
    int64_t made = listing_make();
    if (made < 0 || slots_map() == NULL) {
        return made < 0 ? made : SYS_E_FULL;
    }
    struct init_roots l;
    memset(&l, 0, sizeof l);
    l.booted = INIT_ROOTS_NONE;
    for (uint32_t k = 0; k < SYS_BOOT_SLOTS; k++) {
        if (root_boot && (l.booted == INIT_ROOTS_NONE || k == root_slot) && running_slot(k))
            l.booted = k;
        memcpy(&l.slots[k], slot_at(k), sizeof l.slots[k]);
    }
    memcpy(listing, &l, sizeof l);
    return SYS_BOOT_SLOTS;
}

/* ---- Running ----------------------------------------------------------- */

/* The reply to a request of the gateway's, with the listing's READ clone
 * on the first BINARIES that succeeds. A gateway that ended hears none. */
static void reply(uint32_t kind, int64_t result, const uint8_t* hash, uint64_t inc) {
    struct init_start_error answer = { 0 };
    struct init_reply       r = { 0 };
    r.kind = kind;
    r.result = result;
    r.incarnation = result >= 0 ? inc : 0;
    r.flags = kind == INIT_START && result >= 0 && unsaved ? INIT_REPLY_UNSAVED : 0;
    if (hash != NULL) {
        memcpy(r.hash, hash, SHA256_SIZE);
    }
    int carry =
        (kind == INIT_BINARIES || kind == INIT_ROOTS || kind == INIT_STAGE
         || kind == INIT_STAGE_SOURCE)
        && result >= 0 && listing_clone != 0;
    if (requests == 0) {
        return;
    }
    answer.reply = r;
    uint32_t n = kind == INIT_START && result < 0 ? diagnostic_size : 0;
    memcpy(answer.diagnostic, build_failure.diagnostic, n);
    if (cell_msg_send(
            requests, &answer, sizeof r + n, carry ? &listing_clone : NULL, carry ? 1 : 0, 0)
        < 0)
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
                          : tell(endpoint, kind, cell, 0, NULL, 0, 0);
    if (r < 0) {
        SAY("init: a message to the ");
        put_str(endpoint == to_display ? "compositor" : "GPU's cell");
        SAY(" dropped\n");
    }
}

/* One ordinary reply and at most one notice can be queued to the gateway.
 * The results stay here until the gateway asks for the batch. A watch
 * owns no Cell and survives reuse of its slot. */
#define WATCH_MAX 32
static struct agent_completed watches[WATCH_MAX];
static bool                   notified;
#define WATCH_PENDING UINT64_MAX
_Static_assert(sizeof watches <= SYS_MSG_MAX, "all watched results fit one message");

static struct agent_completed* watch_for(uint64_t cell, uint64_t incarnation) {
    for (unsigned i = 0; i < WATCH_MAX; i++) {
        struct agent_target t = watches[i].target;
        if (t.cell == cell && t.incarnation == incarnation)
            return &watches[i];
    }
    return NULL;
}

static void complete_launch(uint32_t cell, uint64_t incarnation, struct sys_ended end) {
    struct agent_completed* w = watch_for(cell, incarnation);
    if (!w)
        return;
    cell_assert(w->end.flags == WATCH_PENDING);
    w->end = end;
    if (!notified) {
        uint32_t kind = INIT_COMPLETIONS;
        int64_t  sent = cell_msg_send(requests, &kind, sizeof kind, NULL, 0, SYS_MSG_NOW);
        if (sent == SYS_E_CLOSED)
            return; /* role_ended releases this gateway's waits */
        if (sent < 0)
            fail("gateway completion notice");
        notified = true;
    }
}

static void drain_completions(void) {
    struct agent_completed batch[WATCH_MAX];
    unsigned               n = 0;
    for (unsigned i = 0; i < WATCH_MAX; i++) {
        struct agent_completed* w = &watches[i];
        if (w->target.incarnation && w->end.flags != WATCH_PENDING) {
            batch[n++] = *w;
            *w = (struct agent_completed){ 0 };
        }
    }
    cell_assert(n && notified);
    notified = false;
    int64_t sent = cell_msg_send(requests, batch, n * sizeof *batch, NULL, 0, SYS_MSG_NOW);
    if (sent < 0 && sent != SYS_E_CLOSED)
        fail("gateway completion batch");
}

/* A role cell ended, or a root's home: badly, and the run ends; else its
 * role is gone. The home is watched as a role is: a root whose home ends
 * badly has nothing on screen, which is a root that failed, to fall back
 * from as from any other (docs/store.md, "The boot space"). */
static void role_ended(const struct cell* c, int64_t code) {
    int64_t k = c->index;
    uint8_t role = c->launch.role;
    if (code < 0 && ap_client && (role == ROLE_QUIC || role == ROLE_GARDENAP)) {
        say_cell(k, "stopped serving Garden AP, local source stays available");
    } else if (code < 0 && role == ROLE_VAULT) {
        say_cell(k, "was the vault: its items stay sealed until the next boot");
    } else if (role == ROLE_LLM) {
        say_cell(k, "was the llm cell: Home asks no model until the next boot");
    } else if (code < 0) {
        say_cell(
            k,
            role == ROLE_CLIPBOARD    ? "was the clipboard: it ended badly, and the run ends"
            : role == ROLE_COMPOSITOR ? "was the compositor: it ended badly, and the run ends"
            : role == ROLE_GATEWAY    ? "was the gateway: it ended badly, and the run ends"
            : role == ROLE_GPU        ? "held the GPU: it ended badly, and the run ends"
            : role == ROLE_HOME       ? "was the home: it ended badly, and the run ends"
            : role == ROLE_QUIC       ? "was the QUIC provider: it faulted, and the run ends"
            : role == ROLE_GARDENAP   ? "was the QUIC client: it faulted, and the run ends"
            : role == ROLE_SOURCE
                ? "was the source cell: it ended badly, and the run ends"
                : "was the replicator: it ended badly, and the run ends");
        leave(1);
    }
    if (k == home_cell && !system_root.replies) { /* The G supervisor starts another. */
        drop(home_peer);
        home_peer = 0;
    }
    if (role == ROLE_COMPOSITOR) {
        drop(to_display);
        to_display = 0;
        display_owner = NONE;
        if (k == home_cell)
            home_cell = NONE;
    } else if (role == ROLE_GATEWAY) {
        drop(to_gateway);
        drop(requests);
        memset(watches, 0, sizeof watches);
        notified = false;
        to_gateway = requests = 0;
        gateway = NONE;
    } else if (role == ROLE_GPU) {
        drop(to_gpu);
        to_gpu = 0;
        gpu_cell = NONE;
    } else if (role == ROLE_SOURCE) {
        drop(source_asset_updates);
        source_asset_updates = 0;
        source_cell = NONE; /* the gateway drains the Channel to EOF */
    } else if (role == ROLE_QUIC) {
        quic = NONE;
    } else if (role == ROLE_GARDENAP) {
        if (ap_client)
            end_vault_client(0);
        drop(to_ap);
        drop(home_account); /* a Home not started yet gets no Channel to it */
        to_ap = home_account = 0;
        quic_client = NONE;
    } else if (role == ROLE_CLIPBOARD) {
        drop(clipboard_admin);
        clipboard_admin = 0;
        clipboard = NONE;
    } else if (role == ROLE_VAULT) {
        drop(to_vault);
        to_vault = 0;
        vault = NONE;
    } else if (role == ROLE_LLM) {
        drop(llm_models);
        llm_models = 0;
        llm_cell = NONE;
    } else if (role == ROLE_HOME) {
        home_cell = NONE; /* the compositor heard GONE, as of any client */
    } else {
        cell_assert(role == ROLE_REPLICATOR);
        drop(to_replicator);
        to_replicator = 0;
        replicator = NONE;
    }
}

/* A started cell wired (finish) and marked as started from object o: the
 * index, or an error with a stop requested for this incarnation. */
static int64_t finish_start(
    struct cell*          c,
    uint32_t              flags,
    const struct started* made,
    int64_t               e0,
    const char*           name,
    const uint8_t         hash[SHA256_SIZE],
    uint32_t              o,
    uint64_t              ram_share) {
    c->launch = (struct launch){
        .mem = objects[o].mem,
        .size = objects[o].size,
        .ram_share = ram_share,
        .flags = flags,
        .role = ROLE_PLAIN,
        .object = (uint8_t)(o + 1)
    };
    memcpy(c->launch.name, name, length(name, sizeof c->launch.name - 1));
    int64_t r = finish(c, flags, made, e0, name); /* live in its record either way */
    if (r < 0)
        return cache_settle(r);
    /* The running cell already roots its binary. A disposable start
     * has no named application to retain after exit. */
    if (flags & INIT_START_PREVIEW)
        return c->index;
    char     pin[INIT_PIN_NAME_MAX];
    uint32_t n = app_pin(pin, name);
    int64_t  writer = prepare_pin(pin, n, hash);
    if (writer >= 0 && (flags & INIT_START_VAULT))
        r = wire_vault_client(c->index, made->incarnation);
    r = finish_pin(writer, r);
    if (r < 0) {
        stop_launch(c);
        return r;
    }
    return c->index;
}

static bool attempt_live(bool require_display);

/* A client waiting for a frame can fault on the closed scene Channel
 * before the supervisor asks for a replacement. Keep just its launch.
 * Entry zero is for the display. Only its supervisor starts recovery. */
static void remember_client(struct cell* c) {
    /* Once replay begins, every attached client is already in the plan.
     * A fault during that replay must never enqueue a second start. */
    if (desktop_next)
        return;
    if (!desktop_count) {
        desktop[0] = (struct restart){ 0 };
        desktop_count = 1;
    }
    cell_assert(desktop_count < INIT_CELLS_MAX);
    desktop[desktop_count++] = (struct restart){
        .launch = c->launch, .index = c->index, .home = c->launch.role == ROLE_HOME
    };
    c->launch.program.handle = 0;
}

static void retire_desktop(struct cell* comp) {
    /* A saved client may precede G's request. Never replace a partial replay. */
    if (awaiting_frame || desktop_next || (desktop_count && !system_root.replies)) {
        SAY("init: the replacement compositor failed during startup\n");
        leave(1);
    }
    desktop[0] = (struct restart){
        .launch = comp->launch, .index = comp->index, .home = comp->index == home_cell
    };
    if (!desktop_count)
        desktop_count = 1;
    for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
        struct cell* c = &cells[i];
        if (c->client && stop_launch(c) == 0)
            c->replacing = STOP_FOR_DISPLAY;
    }
    drop(to_display);
    to_display = 0;
    display_owner = NONE;
    home_cell = NONE;
}

/* Prefer the original slot. If another cell or one of its shares still
 * occupies it, walk possible slots. Skip cells whose ENDED is in init's
 * inbox so this start never overtakes another incarnation's accounting. */
static int64_t restart_slot(
    struct restart* r, int64_t boot, struct started* made, struct program_offer* offer) {
    uint32_t next = 0;
    uint32_t k = r->index;
    for (;;) {
        int64_t result = SYS_E_INVALID;
        if (cell_of(k) == NULL) {
            struct launch* b = &r->launch;
            result = cell_start(
                k,
                b->role,
                b->flags,
                b->mem,
                b->size,
                b->program.handle ? &b->program : NULL,
                b->name,
                boot,
                r == &desktop[0] && (system_root.replies || (!r->home && clipboard_admin)),
                REPLACE_OWNER,
                b->ram_share,
                made,
                NULL,
                NULL,
                offer,
                SYS_SPACE_OPEN_DEFAULT_STORE);
            if (result >= 0)
                return result;
            if (result != SYS_E_INVALID && result != SYS_E_FULL)
                return result;
        }
        if (k != r->index) {
            struct sys_inspect_cell cell;
            int64_t                 n = hcall(
                SYS_OP_INSTANCE_INSPECT,
                (uint64_t)instance_,
                (uint64_t)&cell,
                sizeof cell,
                SYS_INSPECT_CELLS,
                k,
                0);
            if (n <= 0)
                return n < 0 ? n : result; /* even the next unused slot failed */
        }
        if (next == r->index)
            next++;
        if (next >= SYS_CELL_INDEX_LIMIT)
            return SYS_E_FULL;
        k = next++;
    }
}

static int record_restart(struct restart* r, int64_t k, const struct started* made) {
    struct cell* c = cell_add(k, made);
    if (c == NULL)
        fail("no record for a restarted cell");
    c->launch = r->launch;
    r->launch.program.handle = 0;
    return finish(c, c->launch.flags, made, 0, c->launch.name) == k;
}

/* Init handles one event at a time. Check tracking room immediately before
 * starting; a gateway request may have used the last record since a retry. */
static int64_t try_restart_fs(struct started* made) {
    if (desktop_count || !cell_room())
        return SYS_E_FULL;
    if (!fs_restarting.boot) {
        int64_t boot = fs_boot();
        if (boot < 0)
            return boot;
        fs_restarting.boot = boot;
    }
    return restart_slot(&fs_restarting.previous, fs_restarting.boot, made, NULL);
}

/* A restarted filesystem gets the source cell a fresh session for public
 * blobs. A failed delivery leaves the next source operation free to retry. */
static void renew_source_assets(void) {
    int64_t session = fs_session(blob_fs_root, NULL);
    if (session < 0) {
        SAY("init: source filesystem session unavailable\n");
        return;
    }
    if (cell_msg_send(source_asset_updates, NULL, 0, &session, 1, SYS_MSG_NOW) < 0) {
        drop(session);
        SAY("init: source filesystem session delivery refused\n");
    }
}

/* A mapping can hold the old slot after the service exits. Give a client time
 * to release it. Exhaustion of all slots leaves the other boot roles running. */
static void restore_fs(void) {
    if (!fs_restarting.deadline || cell_ticks() < fs_restarting.next)
        return;
    struct started made;
    int64_t        k = try_restart_fs(&made);
    if ((k == SYS_E_FULL || k == SYS_E_BUSY) && cell_ticks() < fs_restarting.deadline) {
        if (!fs_restarting.next)
            SAY("init: waiting for a filesystem restart slot\n");
        fs_restarting.next = cell_ticks() + cell_ticks_per_second() / 20;
        return;
    }
    if (k >= 0) {
        if (record_restart(&fs_restarting.previous, k, &made)) {
            fs = k;
            serve_installed_ranges();
            fs_started = cell_ticks();
            if (source_asset_updates)
                renew_source_assets();
        } else {
            /* finish stopped the unwired cell. */
            SAY("init: filesystem unavailable after wiring refusal\n");
            drop(fs_accept);
            fs_accept = 0;
        }
    } else {
        SAY("init: filesystem unavailable after restart refusal -");
        put_u64((uint64_t)-k);
        SAY("\n");
        drop(fs_restarting.boot);
        drop(fs_accept);
        fs_accept = 0;
    }
    memset(&fs_restarting, 0, sizeof fs_restarting);
    recovery_program_assets = fs_accept ? pending_program_assets : 0;
}

static int64_t restart_cell(struct restart* r) {
    struct started made;
    int64_t        k = restart_slot(r, restarting.boot, &made, &restarting.offer);
    if (k == SYS_E_BUSY && to_replicator) {
        uint64_t now = cell_ticks();
        uint64_t second = cell_ticks_per_second();
        if (!restarting.deadline) {
            SAY("init: waiting for a busy desktop store\n");
            restarting.deadline = now + 5 * second;
            restarting.retry_delay = second / 100; /* 10 ms; back off to 160 ms */
        }
        if (now < restarting.deadline) {
            restarting.retry_at = now + restarting.retry_delay;
            if (restarting.retry_delay < 16 * (second / 100))
                restarting.retry_delay *= 2;
            return k;
        }
    }
    if (k == SYS_E_CLOSED && (r->launch.flags & INIT_START_VAULT))
        return k;
    if (k < 0) {
        say_cell(r->index, "could not be restarted");
        leave(1);
    }
    restarting.boot = 0; /* moved into the new cell */
    if (!record_restart(r, k, &made))
        leave(1);
    if (r->launch.flags & INIT_START_VAULT) {
        int64_t wired = wire_vault_client(k, made.incarnation);
        if (wired < 0) {
            struct cell* c = cell_of(k);
            c->client = 0; /* no scene grant was announced */
            stop_launch(c);
            return wired;
        }
    }
    return k;
}

/* Rebind Home to the surviving AP session. Its profile, key and current
 * transport stay with that cell; only the two client grants change. An AP
 * client whose boot endpoint is closed gives Home none, as after role_ended. */
static void rebind_account(void) {
    if (!to_ap)
        return;
    int64_t account;
    pair_or_fail(&home_account, &account);
    struct sys_cap_slot slots[AP_BOOT_SLOTS] = { [4].tag = 1, [5].tag = 1 };
    int64_t             ends[] = { cell_cap_clone(account, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
                                   cell_cap_clone(account, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE) };
    if (ends[0] < 0 || ends[1] < 0)
        fail("AP Home rebind");
    int64_t r = cell_msg_send(to_ap, slots, sizeof slots, ends, 2, 0);
    if (r == SYS_E_CLOSED) {
        drop(ends[0]);
        drop(ends[1]);
        drop(home_account);
        home_account = 0;
    } else if (r < 0) {
        fail("AP Home rebind");
    }
    drop(account);
}

static void prepare_restart(struct restart* r) {
    if (desktop_next == 0) {
        SAY("init: recovering the desktop after compositor failure\n");
        if (tree) {
            uint8_t* bytes = cell_mem_map(tree, NULL);
            if (!bytes)
                fail("clear the old inspection tree");
            memset(bytes, 0, TREE_HEADER_BYTES);
            memset(bytes + PICTURE_OFFSET, 0, PICTURE_HEADER_BYTES);
            /* The new loan removes this writable mapping. */
        }
        if (!system_root.replies)
            restarting.boot = display_inbox();
    } else {
        pair_or_fail(&restarting.scene, &restarting.boot);
    }
    if (r->home) {
        if (to_gateway && pair_of(SYS_CHANNEL_DEPTH / 2, &gateway_home, &home_gateway) < 0)
            fail("new Home gateway Channel");
        rebind_account();
        llm_client();
        service_client();
        if (!system_root.replies)
            restarting.boot = make_home_boot(restarting.boot, desktop_next == 0);
    }
}

static void wire_home(void);

static void restore_desktop(void) {
    if (!desktop_count)
        return;
    if (desktop_next == 0) {
        if (system_root.replies && to_display)
            return; /* G has not requested another attempt. */
        /* A queued packaged boot already holds the new loan during a store retry. */
        if (!restarting.boot && home_prepare_away)
            return;
        /* The G parent alone decides whether to offer another Home. */
        if (system_root.replies ? !system_root.connected : display_away || tree_away)
            return;
        /* No new client can attach until we wire the next display. */
        for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
            if (cells[i].client)
                return;
        }
    }
    while (desktop_next < desktop_count) {
        struct restart* r = &desktop[desktop_next];
        int64_t         k = SYS_E_CLOSED;
        if (!(r->launch.flags & INIT_START_VAULT) || to_vault) {
            if (restarting.retry_at && cell_ticks() < restarting.retry_at)
                return;
            if (!restarting.boot) {
                if (((r->home && clipboard_admin) || (r->launch.flags & INIT_START_CLIPBOARD))
                    && clipboard_slot(r->home) < 0)
                    return;
                if ((r->launch.flags & INIT_START_VAULT) && vault_ending)
                    return;
                if (r->home) {
                    /* A retry already has the next loan queued in restarting.boot. */
                    if (home_prepare_away)
                        return;
                    k = vault_control();
                    if (k == SYS_E_FULL) {
                        restarting.retry_at = cell_ticks() + cell_ticks_per_second() / 100;
                        return;
                    }
                    if (k < 0)
                        fail("the vault's control grant");
                    restarting.retry_at = 0;
                }
                prepare_restart(r);
            }
            if (system_root.replies && r->home) {
                wire_home();
                desktop_next++;
                continue;
            }
            k = restart_cell(r);
        }
        if (k == SYS_E_BUSY)
            return;
        if (k < 0) {
            say_cell(r->index, "could not recover its vault grant; continuing the desktop restart");
            drop(r->launch.program.handle);
            drop(restarting.scene);
            drop(restarting.boot);
            offer_drop(&restarting.offer);
            memset(&restarting, 0, sizeof restarting);
            desktop_next++;
            continue;
        }
        if (r->home)
            home_cell = k;
        if (desktop_next == 0) {
            display_owner = k;
            awaiting_frame = 1;
            grant_display();
        } else {
            tell_display(
                SYS_BOOT_CLIENT,
                k,
                r->home ? BOOT_CLIENT_HOME : 0,
                r->launch.name,
                restarting.scene);
        }
        memset(&restarting, 0, sizeof restarting);
        desktop_next++;
    }
    connect_home();
    desktop_count = desktop_next = 0;
}

static bool holds_role(const struct cell* c) {
    return c && c->launch.role != ROLE_PLAIN && c->launch.role != ROLE_FS;
}

static void completed(struct cell* c, struct sys_ended end) {
    complete_launch(c->index, c->incarnation, end);
    int64_t k = c->index;
    uint8_t role = c->launch.role;
    bool    is_display = role == ROLE_COMPOSITOR;
    if (system_root.ready) {
        if (role == ROLE_SYSTEM)
            leave(system_root.confirmed && !end.code ? 0 : 1);
        if (role == ROLE_SOURCE)
            fail("Source ended");
        if (role == ROLE_GATEWAY)
            fail("desktop: gateway ended");
        if (role == ROLE_GPU)
            fail("desktop: GPU stream ended");
    }
    for (int i = 0; i < VAULT_CLIENTS; i++) {
        if (vault_clients[i].label[0] && vault_clients[i].cell == k
            && vault_clients[i].incarnation == c->incarnation)
            end_vault_client(i);
    }
    if (is_display) {
        if (display_clipboard_reply > 0)
            drop(display_clipboard_reply);
        display_clipboard_reply = 0;
    }
    int recovering = 0;
    if (is_display && end.code != 0 && end.code != SYS_EXIT_STOPPED) {
        retire_desktop(c);
        recovering = 1;
    } else if (is_display && (awaiting_frame || desktop_count)) {
        leave(1);
    }
    if (c->client) {
        /* A stop can be accepted while Bedrock is reaping a clean exit.
         * Only the result tells us whether we actually stopped this client. */
        bool stopped = c->replacing == STOP_FOR_DISPLAY && end.code == SYS_EXIT_STOPPED;
        bool lost = end.code == SYS_EXIT_FAULTED && c->replacing != STOP_FOR_LABEL
                 && ((!to_display && desktop_count)
                     || (system_root.attempt && to_display && !attempt_live(false)));
        if (stopped || lost)
            remember_client(c);
        recovering = lost || (desktop_count && !to_display);
    }
    garbage |= c->launch.object != 0; /* its binary may be no root now */
    live_count--;
    int            replace_fs = role == ROLE_FS;
    struct restart previous_fs;
    if (replace_fs) {
        int early =
            end.code != SYS_EXIT_STOPPED && cell_ticks() - fs_started < cell_ticks_per_second();
        if (early && fs_retried) {
            SAY("init: filesystem replacement failed during startup\n");
            drop(fs_accept);
            fs_accept = 0;
            replace_fs = 0;
        }
        fs = NONE;
        fs_retried = early;
        previous_fs = (struct restart){ .index = c->index, .launch = c->launch };
        recovering = 1;
    }
    if (!recovering && !(c->replacing && end.code == SYS_EXIT_STOPPED) && end.code != 0
        && first_code == 0)
    {
        first_code = end.code < 0 ? 1 : end.code;
    }
    if (c->client && !c->displaced && to_display != 0 && !recovering) {
        tell_or_say(to_display, SYS_BOOT_GONE, k, NULL);
    }
    if (c->gpu_client && to_gpu != 0) {
        struct sys_boot_message gone = {
            .kind = SYS_BOOT_GONE, .cell = (uint32_t)k, .flags = is_display ? GPU_GONE_FINAL : 0
        };
        if (recovering) {
            tell_or_fail(to_gpu, SYS_BOOT_GONE, k, 0, NULL, 0);
        } else {
            /* A finite GPU run may have noticed its last peer's closure and exited.
             */
            tell_or_say(to_gpu, 0, k, &gone);
        }
    }
    if (!recovering && holds_role(c))
        role_ended(c, end.code);
    if (!c->launch.program.restartable)
        drop(c->launch.program.handle);
    drop(c->handle);
    memset(c, 0, sizeof *c);
    if (replace_fs) {
        fs_restarting.previous = previous_fs;
        fs_restarting.deadline = cell_ticks() + 5 * cell_ticks_per_second();
    }
}

/* An acknowledgement belongs only to this erase. On timeout the durable
 * intent still fences the label and a retry repeats the idempotent erase. */
static int64_t erase_compartment(const char* name) {
    int64_t mine, other;
    int64_t r = pair_of(1, &mine, &other);
    if (r < 0)
        return r;
    r = vault_grant(VAULT_GRANT_ERASE, other, name, 0);
    if (r < 0) {
        drop(mine);
        return r;
    }
    return await_service(mine, ERASE_REPLY, NULL);
}

static int64_t retire_data(const char* name) {
    uint64_t n = length(name, SYS_BOOT_PATH_MAX);
    if (!n || n == SYS_BOOT_PATH_MAX || system_label(name) || !to_vault)
        return SYS_E_INVALID;
    for (uint64_t i = 0; i < n; i++)
        if (name[i] == '#')
            return SYS_E_INVALID;
    if (live_label(name) || desktop_count
        || (init_data->retiring[0] && memcmp(init_data->retiring, name, n + 1)))
        return SYS_E_BUSY;
    int64_t roots[2] = { 0 };
    int64_t r = 0;
    for (int i = 0; i < 2; i++) {
        uint64_t kind = i ? SYS_SPACE_OPEN_DEFAULT_STORE : SYS_SPACE_OPEN_HEAP;
        r = hcall(
            SYS_OP_SPACE_OPEN, instance_, (uint64_t)name, n, kind | SYS_SPACE_OPEN_RETIRE, 0, 0);
        if (r < 0)
            break;
        roots[i] = r;
    }
    /* Init's only heap allocation follows the header in block zero.
     * Committing the intent releases its grant before the erase. */
    if (r >= 0 && !init_data->retiring[0])
        r = cell_space_prepare((void*)SYS_HEAP_VA);
    if (r >= 0 && !init_data->retiring[0]) {
        memcpy(init_data->retiring, name, n + 1);
        r = cell_commit(&cell_heap, 1, SYS_COMMIT_SYNC);
        if (r < 0)
            init_data->retiring[0] = 0;
    }
    if (r >= 0)
        r = erase_compartment(name);
    if (r == 0)
        r = cell_space_prepare((void*)SYS_HEAP_VA);
    if (r == 0) {
        init_data->retiring[0] = 0;
        r = cell_commit_delete(&cell_heap, 1, roots, 2, SYS_COMMIT_SYNC);
        if (r >= 0)
            return 0;
        init_data->retiring[0] = name[0];
    }
    drop(roots[0]);
    drop(roots[1]);
    return init_data->retiring[0] ? INIT_E_RETIRING : r;
}

static int64_t prepare_target(
    const struct sys_program_key*, const struct build_choice*, struct prepared_selection*);

#include "apps/init_saved.h"

/* The binary object of a start by name or hash and, when it starts
 * others, a Program that holds them all. What was chosen is saved, and
 * pinned becomes its name. A start by the hash of a binary that this label
 * did not save keeps those bytes and their runtime alone. */
static int64_t start_choice(
    const struct init_request* q, bool linked, struct boot_program* program, uint8_t pinned[32]) {
    int64_t             o = object_for(q->hash);
    struct build_result result;
    bool                preview = (q->flags & INIT_START_PREVIEW) != 0;
    /* A replacement was linked for the running cell it names. */
    if (!linked && o >= 0 && q->incarnation)
        linked = linked_row(o, q->hash, &result) == 0;
    if (!linked) {
        /* A raw byte start never consults the compiler. Only a missing
         * byte hash can be a request to build a program by code hash. */
        if (o >= 0 && !preview)
            return keep_bytes(o);
        if (o != INIT_E_NOBINARY || q->incarnation || preview)
            return o;
        o = resolve_code(q->hash, NULL, &result);
    }
    if (o < 0)
        return o;
    if (linked) {
        /* The gateway has just linked by name. Authenticate P -> B
         * before following any edges from the returned byte hash. */
        int64_t r = linked_row(o, q->hash, &result);
        if (r < 0)
            return r;
    }
    struct sys_program trailer;
    if (objects[o].size < sizeof trailer)
        return INIT_E_BUILD;
    object_trailer(o, &trailer);
    if (memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 8)
        || (!linked && memcmp(trailer.key.code, q->hash, 32)))
        return INIT_E_BUILD;
    preparing_object = o;
    int64_t r = chosen_program(preview ? NULL : q->name, &trailer.key, &result, pinned);
    preparing_object = -1;
    if (r < 0)
        return r;
    if (r > 0)
        *program = (struct boot_program){
            .handle = r, .key = trailer.key, .direction = trailer.direction
        };
    return o;
}

/* START's checks before anything is made, then its binary object: its
 * index, or the refusal. A label with '#' is refused, so that a name
 * with one is an unnamed spawned cell's alone, its parent's, '#' and the
 * entry. A label equal to a named spawned cell's name, its spawner's,
 * '.' and a word, is not refused: the two print one name and reach no
 * space of each other, since
 * a named cell's table is chained from its start's name and its words
 * (bedrock/space.c, space_table_id); a
 * system cell's label is refused, since its heap and store are the
 * system's. */
static int64_t start_prepare(
    const struct init_request* q, bool linked, struct boot_program* program, uint8_t pinned[32]) {
    uint64_t n = length(q->name, sizeof q->name);
    int      hash_sign = 0;
    for (uint64_t i = 0; i < n; i++) {
        hash_sign |= q->name[i] == '#';
    }
    if (n == 0 || n >= SYS_BOOT_PATH_MAX
        || (q->flags
            & ~(uint32_t)(SYS_CELL_CLIENT | SYS_CELL_DISCARD | INIT_START_CLIPBOARD
                          | INIT_START_VAULT | INIT_START_PREVIEW))
               != 0
        || ((q->flags & INIT_START_PREVIEW)
            /* A preview is a client in init's usual share, or a test without
             * a window in the share that the gateway names. */
            && ((q->flags & ~(uint32_t)SYS_CELL_CLIENT) != INIT_START_PREVIEW
                || !(q->flags & SYS_CELL_CLIENT) != (q->size != 0) || live_label(q->name)))
        || hash_sign || system_label(q->name))
    {
        return SYS_E_INVALID;
    }
    if (init_data && !memcmp(init_data->retiring, q->name, n + 1)) {
        int64_t r = retire_data(q->name);
        if (r < 0)
            return r;
    }
    if (q->flags & INIT_START_VAULT) {
        if (!to_vault)
            return SYS_E_INVALID;
        int place = vault_place(q->name);
        if (place < 0)
            return place;
    }
    if (q->flags & INIT_START_CLIPBOARD) {
        if (!clipboard_admin)
            return SYS_E_INVALID;
        if (clipboard_slot(0) < 0)
            return SYS_E_FULL;
    }
    if ((q->flags & SYS_CELL_CLIENT) != 0 && to_display == 0) {
        return SYS_E_INVALID; /* a client of nobody would wait forever */
    }
    if (!cell_room() && !live_label(q->name)) {
        return SYS_E_FULL; /* INIT_CELLS_MAX cells of init's run: no record for one more */
    }
    memcpy(pinned, q->hash, 32);
    bool    preview = (q->flags & INIT_START_PREVIEW) != 0;
    int64_t o =
        linked || preview ? KV_E_NOTFOUND : saved_start(q->name, q->hash, false, program, pinned);
    if (o != KV_E_NOTFOUND)
        return o;
    o = start_choice(q, linked, program, pinned);
    /* The code under this name is saved and nothing here can build it. */
    if (o == INIT_E_COMPILER && !linked && !preview) {
        int64_t saved = saved_start(q->name, q->hash, true, program, pinned);
        o = saved == KV_E_NOTFOUND ? o : saved;
    }
    return o;
}

/* START replies as soon as this launch is wired. */
static int64_t start_request(struct init_request* q, uint64_t* incarnation) {
    /* START is serialized. Reserve before start_prepare can replace an app,
     * and commit the row only if this launch is accepted. */
    struct agent_completed* watch = NULL;
    if (q->flags & AGENT_START_WATCH) {
        if (q->incarnation || (q->flags & INIT_START_PREVIEW))
            return SYS_E_INVALID;
        q->flags &= ~(uint32_t)AGENT_START_WATCH;
        watch = watch_for(0, 0);
        if (!watch)
            return SYS_E_FULL;
    }
    /* Reserve the display record before the first CLIENT. */
    if (desktop_count || (system_root.replies && !to_display))
        return SYS_E_BUSY;
    if (q->incarnation) {
        /* A build can outlive the app selected in Home. Never follow a
         * reused slot, replay DISCARD, or transfer service grants. */
        if (q->cell > UINT32_MAX || q->size || q->flags || q->name[0])
            return SYS_E_INVALID;
        struct cell* c = cell_of((int64_t)q->cell);
        if (!c || c->replacing || c->incarnation != q->incarnation)
            return SYS_E_CLOSED;
        if (!c->launch.object || holds_role(c)
            || (c->launch.flags & ~(uint32_t)(SYS_CELL_CLIENT | SYS_CELL_DISCARD)))
            return INIT_E_ROLE;
        memcpy(q->name, c->launch.name, sizeof c->launch.name);
        q->flags = c->launch.flags & SYS_CELL_CLIENT;
        q->size = c->launch.ram_share;
    }
    struct boot_program program = { 0 };
    bool                linked = (q->flags & INIT_START_LINKED) != 0;
    q->flags &= ~(uint32_t)INIT_START_LINKED;
    uint8_t pinned[32];
    int64_t o = start_prepare(q, linked, &program, pinned);
    if (o < 0) {
        return o;
    }
    if (pending_program_assets)
        catalog_assets(pending_program_assets);
    int            is_client = (q->flags & SYS_CELL_CLIENT) != 0;
    int64_t        e0 = 0, e1 = 0;
    int64_t        r = is_client ? pair(&e0, &e1) : 0;
    struct started made = { 0 };
    if (r == 0) {
        bool resource_refused;
        r = cell_start(
            SYS_CELL_ANY,
            ROLE_PLAIN,
            q->flags,
            objects[o].mem,
            objects[o].size,
            program.handle ? &program : NULL,
            q->name,
            e1,
            false,
            REPLACE_OWNER,
            q->size,
            &made,
            &resource_refused,
            pinned,
            NULL,
            SYS_SPACE_OPEN_DEFAULT_STORE);
        if (resource_refused)
            r = INIT_E_ASSETS;
    }
    if (r < 0) {
        drop(program.handle);
        drop(e0);
        drop(e1);
        return made.prepared_pin ? cache_settle(r) : r;
    }
    struct cell* prior = cell_of(r);
    /* The scene still identifies GONE by slot. Reuse proves teardown,
     * so retire that attachment before publishing the next CLIENT. */
    if (prior && prior->client && to_display)
        tell_or_say(to_display, SYS_BOOT_GONE, r, NULL);
    struct cell* c = cell_add(r, &made);
    if (c == NULL) {
        fail("bug: no record for a started cell after start_prepare found one");
    }
    *incarnation = made.incarnation;
    r = finish_start(c, q->flags, &made, e0, q->name, pinned, (uint32_t)o, q->size);
    if (is_client)
        c->launch.program = program;
    else
        drop(program.handle);
    if (watch && r >= 0) {
        watch->target = (struct agent_target){ .cell = c->index, .incarnation = c->incarnation };
        watch->end.flags = WATCH_PENDING;
    }
    return r;
}

/* Whether the fields the request's kind does not use are zero, and a used
 * name's bytes after its NUL (cell/init.h). */
static int request_fields(const struct init_request* q) {
    static const uint8_t zero[sizeof q->name];
    uint32_t             k = q->kind;
    int                  uses_name =
        k == INIT_START || k == INIT_PIN || k == INIT_UNPIN || k == INIT_RETIRE || k == INIT_STAGE;
    int uses_hash = k == INIT_START || k == INIT_PIN || k == INIT_STAGE || k == INIT_STAGE_SOURCE
                 || k == INIT_ACTIVATE || k == INIT_CHOOSE || k == INIT_RELEASE;
    uint64_t n = uses_name ? length(q->name, sizeof q->name) : 0;
    bool     conditional = k == INIT_STAGE_SOURCE && q->flags == INIT_STAGE_IF;
    return (conditional || k == INIT_START || q->flags == 0
            || (k == INIT_HALT && q->flags == SYS_HALT_RESTART)
            || (k == INIT_ACTIVATE && q->flags == INIT_ACTIVATE_ACK))
        && (k == INIT_STOP || k == INIT_PAUSE || k == INIT_RESUME
            || ((k == INIT_START || k == INIT_FORGET) && q->incarnation)
            || (q->cell | q->incarnation) == 0)
        && (k == INIT_PUSH || k == INIT_START || q->size == 0)
        && (uses_hash || memcmp(q->hash, zero, sizeof q->hash) == 0)
        && (conditional || k == INIT_STAGE || k == INIT_CHOOSE
            || memcmp(q->init_hash, zero, sizeof q->init_hash) == 0)
        && (n == sizeof q->name || memcmp(q->name + n, zero, sizeof q->name - n) == 0);
}

/* A request of the gateway's, and its reply. The first PUSH carries the
 * gateway's transfer object; any other capability is dropped. */
static int request(const struct sys_event* e, uint32_t index, enum request_mode mode) {
    static bool         activated;
    struct init_request q;
    if (e->size != sizeof q) {
        SAY("init: a request that is not cell/init.h's, refused\n");
        memset(&q, 0, sizeof q);
    } else {
        memcpy(&q, e->payload, sizeof q);
    }
    /* A recovery lookup between requests can leave a new START for the
     * outer loop. While a start or publication holds a cache root, answer
     * competing requests before their caller's deadline. */
    if (mode == REQUEST_LOOKUP && !held && (q.kind == INIT_START || q.kind == INIT_RETIRE))
        return 0;
    for (uint32_t i = 0; i < e->ncaps; i++) {
        if (i == 0 && e->ncaps == 1 && q.kind == INIT_PUSH && transfer == NULL) {
            adopt_transfer((int64_t)e->caps[0]);
        } else {
            drop((int64_t)e->caps[i]);
        }
    }
    cell_event_remove(index);
    cell_msg_recv(requests, 1);
    uint32_t kind = request_fields(&q) ? q.kind : 0;
    /* After choosing, the operator can inspect the result but cannot
     * prepare another trial or mark the replacement good from this run. */
    if (system_root.ready) {
        if ((kind == INIT_START && (q.flags & INIT_START_PREVIEW) && !system_root.confirmed)
            || kind == INIT_STAGE || kind == INIT_ACTIVATE
            || ((kind == INIT_ROOTS || kind == INIT_STAGE_SOURCE || kind == INIT_CHOOSE)
                && !live_boot_owner())
            || (kind == INIT_STAGE_SOURCE && q.flags != INIT_STAGE_IF))
            kind = 0;
    } else if (kind == INIT_CHOOSE || (kind == INIT_STAGE_SOURCE && q.flags))
        kind = 0;
    if (kind == INIT_COMPLETIONS && notified) {
        drain_completions();
        return 1;
    }
    if (kind == INIT_FORGET && q.incarnation) {
        struct agent_completed* w = watch_for(q.cell, q.incarnation);
        /* A queued result already belongs to the next batch. */
        if (w && w->end.flags == WATCH_PENDING)
            *w = (struct agent_completed){ 0 };
        reply(kind, 0, NULL, 0);
        return 1;
    }
    if (kind == INIT_HALT) {
        if (q.flags && !activated) {
            reply(q.kind, SYS_E_INVALID, NULL, 0);
            return 1;
        }
        halt(q.flags);
    }
    if (kind == INIT_STOP || kind == INIT_PAUSE || kind == INIT_RESUME) {
        int64_t      r = INIT_E_ROLE;
        struct cell* target = cell_of((int64_t)q.cell);
        if (!holds_role(target) && (!system_root.ready || (q.cell && target))) {
            /* ENDED can still be in our queue after a G child took
             * this slot. Never apply a control to that new occupant. */
            if (system_root.ready) {
                if (q.incarnation && q.incarnation != target->incarnation) {
                    reply(q.kind, SYS_E_INVALID, NULL, 0);
                    return 1;
                }
                q.incarnation = target->incarnation;
            }
            if (kind == INIT_STOP)
                r = hcall(SYS_OP_CELL_STOP, (uint64_t)instance_, q.cell, q.incarnation, 0, 0, 0);
            else if (q.cell != self_index)
                r = hcall(
                    SYS_OP_CELL_PAUSE,
                    (uint64_t)instance_,
                    q.cell,
                    kind == INIT_PAUSE ? SYS_PAUSE : SYS_RESUME,
                    q.incarnation,
                    0,
                    0);
        }
        reply(q.kind, r, NULL, 0);
        return 1;
    }
    if (mode == REQUEST_ERASE || (mode == REQUEST_LOOKUP && held)) {
        diagnostic_size = 0;
        reply(q.kind, kind ? SYS_E_BUSY : SYS_E_INVALID, NULL, 0);
        return 1;
    }
    uint8_t  hash[SHA256_SIZE] = { 0 };
    int64_t  result = SYS_E_INVALID;
    uint64_t incarnation = 0;
    held = q.kind == INIT_START || q.kind == INIT_PIN || q.kind == INIT_STAGE_SOURCE
             ? q.hash
             : NULL; /* a PUSH sets its own */
    collected_held = 0;
    diagnostic_size = 0;
    switch (kind) {
        case INIT_RETIRE: result = retire_data(q.name); break;
        case INIT_START:
            unsaved = false;
            result = start_request(&q, &incarnation);
            if (result < 0 && saving && collected_held)
                garbage = 1; /* the copies of a save that failed after it */
            saving = NULL;
            break;
        case INIT_PUSH:         result = push(&q, hash); break;
        case INIT_PIN:
        case INIT_UNPIN:        result = pin_request(&q); break;
        case INIT_RELEASE:      result = hold_release(q.hash); break;
        case INIT_BINARIES:     result = binaries_request(); break;
        case INIT_COLLECT:      result = collect(); break;
        case INIT_STAGE_SOURCE:
        case INIT_STAGE:        result = stage(&q, hash); break;
        case INIT_CHOOSE:       result = choose(&q); break;
        case INIT_ACTIVATE:
            result = activate(q.hash);
            if (result == 0)
                activated = true; /* this init no longer runs the build in current */
            if (result == 0 && !q.flags) {
                reply(q.kind, 0, NULL, 0);
                SAY("init: a root is current: the run restarts\n");
                halt(SYS_HALT_RESTART);
            }
            break;
        case INIT_GOOD:
            if (activated || (live_boot_owner() && !running_slot(SYS_BOOT_SLOT_CURRENT)))
                result = SYS_E_BUSY;
            else if (!system_root.ready)
                result = good();
            break;
        case INIT_ROOTS: result = roots_request(); break;
        default:         break;
    }
    if ((q.kind == INIT_STAGE || q.kind == INIT_STAGE_SOURCE) && result == 0 && roots_request() < 0)
    {
        fail("bug: the roots after a stage"); /* the listing and the map were made before it */
    }
    held = NULL;
    if (result < 0 && collected_held
        && (q.kind == INIT_START || q.kind == INIT_PIN || q.kind == INIT_PUSH))
    {
        /* A collection ran inside this request and kept what is under the
         * request's hash as the request's own, and the request was then
         * refused. If the store holds an entry there that nothing else
         * names (the binary a refused pin named; an entry a refused push
         * was to replace), it is garbage the collection did not count,
         * and the flag it cleared is set again. Only then: a refused
         * request that left none must not make the next one collect. */
        const uint8_t* h = q.kind == INIT_PUSH ? hash : q.hash;
        if (cache_keyed(h) && !rooted(h)) {
            garbage = 1;
        }
    }
    reply(q.kind, result, q.kind == INIT_PUSH || q.kind == INIT_STAGE ? hash : NULL, incarnation);
    return 1;
}

/* Ask only for a B authorized by this request. A hit already owns its
 * verified bytes and asset bindings. On a miss Bedrock keeps the frozen
 * object itself. Leave the pool slot only for independent init users. */
static int64_t managed_image(
    const struct sys_image_id* id, const uint8_t* key, const struct build_metadata* meta) {
    bool                content = !meta;
    int64_t             r = hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)id, 0, 0, 0, content);
    struct binary_entry e;
    if (r > 0 && saving && entry_get(id->binary, &e) == INIT_E_NOBINARY) {
        drop(r); /* live, but without the bytes that a saved program has to keep */
        r = 0;
    }
    if (r)
        return r;
    if (content && (r = prepare_content(id->binary)) < 0)
        return r;
    bool    pooled = object_holding(id->binary) >= 0;
    int64_t o = content ? object_for(id->binary) : compiled_payload(key, meta);
    if (o < 0)
        return o;
    /* An independent same-image fork can outlive init's start record.
     * Check its hold before the new Image itself counts as a holder. */
    if (pooled && (r = objects_held()) < 0)
        return r;
    bool                 release = !pooled || object_free(o);
    const struct object* obj = &objects[o];
    int64_t              assets = content ? 0 : binary_assets(obj->mem, obj->size, 0, false, true);
    r = assets < 0
          ? assets
          : hcall(
                SYS_OP_PROGRAM_IMAGE,
                instance_,
                (uintptr_t)id,
                obj->mem,
                obj->size,
                assets,
                content);
    if (assets > 0)
        drop(assets);
    if (release)
        object_drop(o);
    return r;
}

/* Use the same authenticated rows, work list and direct indexes as staging.
 * A missing payload invalidates its compiled row. Try the compiler once. */
static int64_t managed_entry(struct prepared_selection* s, uint32_t i, const uint8_t* source) {
    const struct prepared_entry* p = &s->entries[i];
    struct sys_image_id          id;
    memcpy(id.code, p->code, 32);
    if (p->kind == BUILD_CONTENT) {
        memcpy(id.binary, id.code, 32);
        int64_t r = selection_bind(s, i, p->code, NULL, 0);
        return r < 0 ? r : managed_image(&id, NULL, NULL);
    }
    uint8_t key[COMPILED_KEY];
    compiled_key(key, p->code, active_toolchain);
    for (uint32_t attempt = 0; attempt < 2; attempt++) {
        struct build_result build;
        int64_t             r = compiled_row(key, &build);
        if (!r) {
            if (!compatible_build(&build.meta))
                return SYS_E_UNSUPPORTED;
            memcpy(id.binary, build.meta.binary, 32);
            r = managed_image(&id, key, &build.meta);
            if (r > 0) {
                int64_t bound = selection_bind(s, i, id.binary, build.edges, build.meta.count);
                if (bound < 0) {
                    drop(r);
                    return bound;
                }
                return r;
            }
        }
        if (attempt || r != INIT_E_NOBINARY)
            return r;
        r = build_on_miss(key, source);
        if (r < 0)
            return r;
    }
    return INIT_E_NOBINARY;
}

/* Open the exact bindings while all Images are held. A selected caller
 * also needs a final authorization from Source after any compilation. */
static int64_t prepare_target(
    const struct sys_program_key* key,
    const struct build_choice*    choice,
    struct prepared_selection*    s) {
    if (!installation_granted)
        return INIT_E_COMPILER;
    struct sys_program_row rows[SYS_SELECTION_MAX];
    selection_begin(s, key->code);
    int64_t  r = INIT_E_BUILD;
    uint32_t n = 0;
    for (; n < s->count; n++) {
        r = managed_entry(s, n, choice ? choice->source : NULL);
        if (r < 0)
            break;
        rows[n].image = (uint64_t)r;
    }
    if (n == s->count && choice) {
        struct sys_program_key current;
        r = ask_source(choice, sizeof *choice, &current, sizeof current);
        if (!r && memcmp(&current, key, sizeof current))
            r = INIT_E_CHANGED;
    }
    if (n == s->count && r >= 0)
        r = cell_selection_select(instance_, s, key, rows);
    while (n)
        drop(rows[--n].image);
    return r;
}

/* The Program Home opens an installed revision with: exactly what a hold
 * keeps, else the current build. */
static int64_t prepare_choice(const struct build_choice* choice) {
    int64_t r = hold_open(choice);
    if (r != KV_E_NOTFOUND)
        return r;
    struct sys_program_key    key;
    struct prepared_selection chosen;
    r = ask_source(choice, sizeof *choice, &key, sizeof key);
    if (r < 0)
        return r;
    held = key.code;
    r = prepare_target(&key, choice, &chosen);
    held = NULL;
    return r;
}

/* One private reply writer per request. A closed or full destination
 * must never retain an unsent Program or affect another caller. */
static void prepare_request(const struct sys_event* e, uint32_t index, bool available) {
    struct build_hold q = { 0 };
    if ((e->size != sizeof q.choice && e->size != sizeof q) || e->ncaps != 1) {
        for (uint32_t i = 0; i < e->ncaps; i++)
            drop((int64_t)e->caps[i]);
        cell_event_remove(index);
        cell_msg_recv(preparations, 1);
        return;
    }
    bool opens = e->size == sizeof q.choice;
    memcpy(&q, e->payload, e->size);
    int64_t reply = (int64_t)e->caps[0];
    cell_event_remove(index);
    int64_t r = SYS_E_INVALID, status, program = 0;
    if (!opens && q.op == BUILD_HOLD_STATUS && !q.zero)
        r = hold_status(&q.choice);
    else if (!available)
        r = SYS_E_BUSY;
    else if (opens)
        r = program = prepare_choice(&q.choice);
    else if (q.op == BUILD_HOLD && !q.zero)
        r = hold_make(&q.choice);
    status = program > 0 ? 0 : r;
    struct {
        uint8_t             source[32];
        int64_t             status;
        struct sys_cap_slot program;
    } answer = { .status = status, .program.tag = program > 0 };
    _Static_assert(sizeof answer == 56, "one optional Program");
    memcpy(answer.source, q.choice.source, sizeof answer.source);
    struct sys_attachment a = {
        (uint64_t)program, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER, SYS_CAP_MOVE
    };
    int64_t sent = cell_msg_send_attached(
        reply, &answer, sizeof answer, program > 0 ? &a : NULL, program > 0, SYS_MSG_NOW);
    if (sent < 0 && program > 0)
        drop(program);
    drop(reply);
    cell_msg_recv(preparations, 1);
}

static int target_request(const struct sys_event* e, uint32_t index, int available) {
    if (preparations && e->endpoint == (uint64_t)preparations && e->kind == SYS_EVENT_MESSAGE) {
        prepare_request(e, index, available);
        return 1;
    }
    struct sys_boot_message m;
    if (e->endpoint != (uint64_t)boot_cap || e->kind != SYS_EVENT_MESSAGE || e->size != sizeof m)
        return 0;
    memcpy(&m, e->payload, sizeof m);
    if (m.kind != SYS_BOOT_PROGRAM_REQUEST)
        return 0;
    if (e->ncaps != 1)
        fail("invalid program lookup from Bedrock");
    int64_t reply = (int64_t)e->caps[0];
    cell_event_remove(index);
    cell_msg_recv(boot_cap, 1);
    struct sys_program_key key;
    memcpy(&key, m.path, sizeof key);
    int64_t r = SYS_E_BUSY;
    if (available) {
        struct prepared_selection chosen;
        held = key.code;
        r = prepare_target(&key, NULL, &chosen);
        held = NULL;
    }
    struct sys_attachment a = { (uint64_t)r, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER, SYS_CAP_MOVE };
    int64_t               status = r > 0 ? 0 : r;
    int64_t               sent = cell_msg_send_attached(
        reply, &status, sizeof status, r > 0 ? &a : NULL, r > 0, SYS_MSG_NOW);
    if (sent < 0 && r > 0)
        drop(r);
    if (sent < 0 && sent != SYS_E_CLOSED)
        fail("prepared program reply");
    drop(reply);
    return 1;
}

/* Read the exact dependency, even for a cache hit. A push may have
 * stored arbitrary bytes. Bedrock independently verifies the pair at start. */
static int64_t link_runtime(const uint8_t id[32], struct build_link* link) {
    struct binary_entry e;
    int64_t             r = entry_get(id, &e);
    if (!r) {
        if (e.size < SYS_RUNTIME_HEADER + 4 || e.size > SYS_RUNTIME_MAX)
            return SYS_E_INVALID;
        r = frozen_copy(id, &e, -1);
    }
    if (r == KV_E_CORRUPT)
        (void)entry_drop(id);
    if (r < 0)
        return r == INIT_E_NOBINARY ? SYS_E_INVALID : r;
    int64_t frozen = r;
    uint8_t header[SYS_RUNTIME_HEADER];
    int     ok = cell_mem_copy(frozen, 0, header, sizeof header, SYS_RIGHT_READ);
    drop(frozen);
    const uint8_t* boot = (const uint8_t*)(uintptr_t)SYS_CELL_ENTRY_IPA;
    if (!ok || memcmp(header, SYS_RUNTIME_TAG, sizeof SYS_RUNTIME_TAG)
        || memcmp(header + sizeof SYS_RUNTIME_TAG, boot + SYS_BINARY_ISA, 4))
        return SYS_E_INVALID;
    static const char names[3][7] = { "memcmp", "memcpy", "memset" };
    const uint8_t*    p = header + sizeof SYS_RUNTIME_TAG + 4;
    for (uint32_t i = 0; i < 3; i++) {
        if (memcmp(p, names[i], 7))
            return SYS_E_INVALID;
        uint64_t a;
        memcpy(&a, p + 7, 8);
        if (a % 4 || a - SYS_RUNTIME_IPA > e.size - SYS_RUNTIME_HEADER - 4)
            return SYS_E_INVALID;
        for (uint32_t j = 0; j < i; j++)
            if (a == link->address[j])
                return SYS_E_INVALID;
        link->address[i] = a;
        p += 15;
    }
    return 0;
}

/* Source has selected a program in a snapshot. A hit returns the pool's
 * frozen object, read-only, for export or its digest for START. On a miss
 * keep this cache key held through admission and acknowledge only after the
 * authenticated row is committed. */
static int export_request(const struct sys_event* e) {
    if (compiler_start(e)) {
        cell_event_done();
        return 1;
    }
    if (!build_jobs || e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)build_jobs)
        return 0;
    struct build_export x;
    if (e->size != sizeof x)
        fail("invalid private cache lookup");
    memcpy(&x, e->payload, sizeof x);
    if (e->ncaps != (x.kind == EXPORT_RUNTIME ? 2u : 1u))
        fail("invalid private cache lookup");
    struct build_request q = { 0 };
    memcpy(q.identity.program, x.program, 32);
    memcpy(q.identity.toolchain, active_toolchain, 32);
    q.deadline = build_now() + BUILD_REQUEST_NS;
    int64_t reply = (int64_t)e->caps[0];
    int64_t made = e->ncaps == 2 ? (int64_t)e->caps[1] : 0;
    cell_event_done();
    cell_msg_recv(build_jobs, 1);
    int64_t             r, cap = 0;
    struct build_result built;
    uint8_t             key[COMPILED_KEY];
    struct build_link   link;
    const void*         answer = &r;
    uint32_t            size = sizeof r;
    if (x.kind == EXPORT_RUNTIME) {
        if (x.size < SYS_RUNTIME_HEADER + 4 || x.size > SYS_RUNTIME_MAX) {
            drop(made);
            r = SYS_E_INVALID;
        } else {
            r = store_memory(made, x.size, x.runtime, NULL);
        }
        goto done;
    }
    if (x.kind == EXPORT_LINK) {
        r = link_runtime(x.runtime, &link);
        if (r < 0)
            goto done;
        link_toolchain(active_toolchain, x.runtime, q.identity.toolchain);
    } else if (x.kind != EXPORT_PROGRAM && x.kind != EXPORT_HASH) {
        r = SYS_E_INVALID;
        goto done;
    }
    held = q.identity.program;
    compiled_key(key, held, q.identity.toolchain);
    bool    starting = x.kind != EXPORT_PROGRAM;
    int64_t o = compiled_object(key, &built);
    if (o == INIT_E_NOBINARY && !compiler) {
        r = INIT_E_COMPILER; /* before Source prepares a build that cannot start */
    } else if (o == INIT_E_NOBINARY) {
        cell_msg_recv(reply, 1);
        int64_t miss = INIT_E_NOBINARY;
        r = x.kind == EXPORT_LINK
              ? cell_msg_send(reply, &link, sizeof link, NULL, 0, 0)
              : cell_msg_send(reply, &miss, sizeof miss, NULL, 0, 0);
        if (!r)
            r = store_build(reply, &q, key, starting);
    } else if (o >= 0 && starting && !compatible_build(&built.meta)) {
        r = SYS_E_UNSUPPORTED;
    } else if (o >= 0 && starting) {
        answer = built.meta.binary;
        size = sizeof built.meta.binary;
    } else if (o >= 0) {
        cap = cell_cap_clone(objects[o].mem, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
        r = cap < 0 ? cap : (int64_t)built.meta.size;
    } else {
        r = o;
    }
done:
    held = NULL;
    int64_t sent = cell_msg_send(reply, answer, size, cap > 0 ? &cap : NULL, cap > 0, 0);
    if (sent < 0 && cap > 0)
        drop(cap);
    if (sent < 0 && sent != SYS_E_CLOSED)
        fail("cache export status");
    drop(reply);
    return 1;
}

static bool source_event(const struct sys_event* e);

static void lifecycle(const struct sys_event* e) {
    if (preparations && e->endpoint == (uint64_t)preparations && e->kind == SYS_EVENT_CLOSED) {
        drop(preparations);
        preparations = 0;
        return;
    }
    /* A final pull can finish before the owning Cell reports completion. */
    if (e->kind == SYS_EVENT_CLOSED && e->size == sizeof(uint64_t)) {
        uint64_t sent;
        memcpy(&sent, e->payload, sizeof sent);
        if (!sent)
            return;
    }
    if (system_root.ready && source_event(e))
        return;
    if (compiler_start(e)) /* for the build that init awaits, or a runtime's */
        return;
    if (build_jobs && e->endpoint == (uint64_t)build_jobs && e->kind == SYS_EVENT_MESSAGE) {
        if (e->size != sizeof(struct build_export) || !e->ncaps || e->ncaps > 2)
            fail("invalid competing cache lookup");
        int64_t reply = (int64_t)e->caps[0], busy = SYS_E_BUSY;
        if (e->ncaps == 2)
            drop((int64_t)e->caps[1]);
        (void)cell_msg_send(reply, &busy, sizeof busy, NULL, 0, SYS_MSG_NOW);
        drop(reply);
        cell_msg_recv(build_jobs, 1);
        return;
    }
    if (e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap) {
        struct sys_boot_message m;
        cell_msg_recv(boot_cap, 1);
        boot_message(e, &m);
        if (m.kind != SYS_BOOT_EXITED) {
            fail("a boot message after boot that is not EXITED");
        }
        /* Drain the legacy boot queue. Launches complete on their owning Cells. */
    } else if (
        e->kind == SYS_EVENT_MESSAGE && source_asset_updates
        && e->endpoint == (uint64_t)source_asset_updates)
    {
        for (uint32_t i = 0; i < e->ncaps; i++)
            drop((int64_t)e->caps[i]);
        cell_msg_recv(source_asset_updates, 1);
        if (!e->size && !e->ncaps && fs != NONE && !fs_restarting.deadline)
            renew_source_assets();
    } else if (
        e->kind == SYS_EVENT_MESSAGE && clipboard_admin != 0
        && e->endpoint == (uint64_t)clipboard_admin)
    {
        cell_msg_recv(clipboard_admin, 1);
        /* The private service returns a slot only after the reader and
         * its channels have retired. Foreign attachments confer nothing. */
        for (uint32_t i = 0; i < e->ncaps; i++)
            drop((int64_t)e->caps[i]);
        struct clipboard_grants g;
        if (!e->ncaps && e->size == sizeof g) {
            memcpy(&g, e->payload, sizeof g);
            if (g.slot > 0 && g.slot < CLIPBOARD_PEERS_MAX && !g.device.tag && !g.tx.tag
                && !g.rx.tag)
                clipboard_busy[g.slot] = 0;
        }
    } else if (e->kind == SYS_EVENT_RETURNED && e->endpoint == (uint64_t)display && display_away) {
        display_away = 0;
        SAY("init: Display loan returned on handle ");
        put_u64((uint64_t)display);
        SAY("\n");
    } else if (e->kind == SYS_EVENT_RETURNED && e->endpoint == (uint64_t)tree && tree_away) {
        tree_away = 0;
    } else if (
        e->kind == SYS_EVENT_RETURNED && e->endpoint == (uint64_t)home_prepare && home_prepare_away)
    {
        home_prepare_away = false;
    } else if (e->kind == SYS_EVENT_MESSAGE) {
        /* Only the current standalone display owner can claim this incarnation's
         * session. Readers that only consume DISPLAY and INPUT keep the usual boot. */
        if (to_display && e->endpoint == (uint64_t)to_display)
            cell_msg_recv(to_display, 1);
        const uint32_t clipboard_request = SYS_BOOT_CLIENT_CLIPBOARD;
        if (compositor_clipboard && e->endpoint == (uint64_t)to_display && !e->ncaps
            && e->size == sizeof clipboard_request
            && memcmp(e->payload, &clipboard_request, sizeof clipboard_request) == 0)
        {
            compositor_clipboard = false;
            display_clipboard_reply = prepare_display_clipboard();
        }
        /* Only the current compositor's exact, empty boot record acknowledges a frame.
         * It is an ordinary cell: even a malformed reply may carry live handles. */
        static const struct sys_boot_message ready = { 0 };
        if (awaiting_frame && e->endpoint == (uint64_t)to_display && !e->ncaps
            && e->size == sizeof ready && memcmp(e->payload, &ready, sizeof ready) == 0)
        {
            if (system_root.replies) {
                struct sys_cap_slot shown[2] = { 0 };
                if (cell_msg_send(system_root.replies, shown, sizeof shown, NULL, 0, SYS_MSG_NOW)
                    < 0)
                    fail("cannot acknowledge desktop presentation");
            } else {
                SAY("init: replacement compositor presented its first frame\n");
            }
            awaiting_frame = 0;
        }
        for (uint32_t i = 0; i < e->ncaps; i++)
            drop((int64_t)e->caps[i]);
    } else {
        switch (e->kind) {
            case SYS_EVENT_INPUT:
            case SYS_EVENT_COMMITTED: break;
            case SYS_EVENT_READY:     break;
            case SYS_EVENT_ENDED:     {
                struct sys_ended end;
                cell_assert(e->size == sizeof end);
                memcpy(&end, e->payload, sizeof end);
                for (uint32_t i = 0; i < INIT_CELLS_MAX; i++) {
                    if (cells[i].handle && (uint64_t)cells[i].handle == e->endpoint) {
                        completed(&cells[i], end);
                        break;
                    }
                }
                break; /* a notice may predate transfer or drop */
            }
            default: fail("an event init does not expect");
        }
    }
}

/* A managed minimal root can declare readiness without taking the port.
 * Only then answer the bridge's PING and HALT here. The byte stream may
 * split or combine records. Consume refused payloads without buffering. */
static void source_agent(const struct sys_event* e) {
    static struct agent_header header;
    static uint64_t            have;
    static uint64_t            nonce;
    const uint8_t*             bytes = e->payload;
    uint32_t                   left = e->size;
    while (left) {
        if (have < sizeof header) {
            uint32_t n = (uint32_t)(sizeof header - have);
            if (n > left)
                n = left;
            memcpy((uint8_t*)&header + have, bytes, n);
            have += n;
            bytes += n;
            left -= n;
            if (have < sizeof header)
                break;
        }
        uint32_t offset = (uint32_t)(have - sizeof header);
        uint32_t n = header.size - offset;
        if (n > left)
            n = left;
        int ping = header.type == AGENT_PING && header.size == sizeof nonce;
        if (ping)
            memcpy((uint8_t*)&nonce + offset, bytes, n);
        have += n;
        bytes += n;
        left -= n;
        if (offset + n < header.size)
            break;
        have = 0;
        if (ping) {
            struct {
                struct agent_header h;
                uint64_t            nonce;
            } pong = { { AGENT_PONG, sizeof nonce }, nonce };
            if (cell_msg_send(agent, &pong, sizeof pong, NULL, 0, 0) < 0)
                fail("cannot answer agent ping");
        } else if (header.type == AGENT_HALT && !header.size) {
            struct {
                struct agent_header h;
                struct agent_done   done;
            } reply = { { AGENT_DONE, sizeof(struct agent_done) }, { AGENT_HALT, 0, 0 } };
            if (cell_msg_send(agent, &reply, sizeof reply, NULL, 0, 0) < 0)
                fail("cannot acknowledge agent halt");
            halt(0);
        } else {
            uint32_t reason =
                header.type == AGENT_HALT || header.type == AGENT_PING
                        || header.size > AGENT_RECORD_MAX
                    ? AGENT_E_SIZE
                    : AGENT_E_TYPE;
            struct {
                struct agent_header h;
                struct agent_error  error;
            } reply = { { AGENT_ERROR, sizeof(struct agent_error) }, { header, reason, 0 } };
            if (cell_msg_send(agent, &reply, sizeof reply, NULL, 0, 0) < 0)
                fail("cannot refuse agent request");
        }
    }
    cell_msg_recv(agent, 1);
}

/* Project the service's reachable entries into first-discovery order.
 * The original selection is immutable, including when current changes.
 * Each old index enters the work list once, even across a back edge. */
static void service_selection(uint32_t root, struct prepared_selection* s) {
    uint8_t order[BOOT_PROGRAMS_MAX], index[BOOT_PROGRAMS_MAX];
    cell_assert(root < booted.count && booted.count <= BOOT_PROGRAMS_MAX);
    memset(index, UINT8_MAX, sizeof index);
    index[root] = 0;
    order[0] = (uint8_t)root;
    s->count = 1;
    for (uint32_t i = 0; i < s->count; i++) {
        const struct prepared_entry* from = &booted.entries[order[i]];
        struct prepared_entry*       to = &s->entries[i];
        *to = *from;
        to->direct = 0;
        for (uint32_t j = 0; j < booted.count; j++) {
            if (!(from->direct & (UINT64_C(1) << j)))
                continue;
            if (index[j] == UINT8_MAX) {
                index[j] = (uint8_t)s->count;
                order[s->count++] = (uint8_t)j;
            }
            to->direct |= UINT64_C(1) << index[j];
        }
    }
    s->bound = s->count;
}

static void boot_binary(uint32_t slot, uint32_t i, const char* label) {
    struct binary* b = &binaries[slot];
    cell_assert(!b->present && boot_programs[i].handle > 0);
    b->present = 1;
    b->program = &boot_programs[i];
    memcpy(b->path, label, length(label, SYS_BOOT_PATH_MAX - 1) + 1);
    binary_count++;
}

static int64_t source_role(uint32_t role, const uint8_t code[32], const char* label) {
    for (uint32_t i = 1; i < booted.count; i++) {
        const struct prepared_entry* p = &booted.entries[i];
        if (memcmp(p->code, code, 32))
            continue;
        if ((role == ROLE_SOURCE) != (p->kind == BUILD_CONTENT))
            break;
        uint32_t slot = role == ROLE_FS ? SYS_BOOT_BINARIES_MAX - 1 : root_slot_for_role[role];
        if (role == ROLE_SOURCE) {
            int64_t o = object_for(p->binary);
            if (o < 0)
                break;
            root_binary(slot, o, label);
        } else {
            /* The running supervisor already holds every verified Image. */
            struct prepared_selection service;
            service_selection(i, &service);
            struct boot_program* program = &boot_programs[i];
            if (program->handle)
                break;
            int64_t handle = cell_selection_open(instance_, &service, &program->key, NULL, NULL);
            if (handle <= 0)
                break;
            program->handle = handle;
            program->restartable = role == ROLE_HOME || role == ROLE_FS;
            boot_binary(slot, i, label);
        }
        return slot;
    }
    fail("missing or invalid desktop service");
    return NONE;
}

/* The owner's decision about the running selection. The boot line itself
 * names an explicit trial, so there init's own preparation is enough. */
static bool selection_approved(void) {
    return tagged(slot_at(root_slot), root_slot == SYS_BOOT_SLOT_TRIAL ? PREPARED : CHOSEN);
}

/* sys.desktop.root.Services. Init keeps the administration channels. */
struct services {
    uint8_t source[32], gateway[32], vault[32], clipboard[32], gpu[32];
};

static void source_services(const struct services* q) {
    if (!gpu || !gpu_ring)
        fail("source root needs a GPU port (display=1 or offscreen=1)");
    source_cell = source_role(ROLE_SOURCE, q->source, "source");
    gateway = source_role(ROLE_GATEWAY, q->gateway, "#gateway");
    clipboard = source_role(ROLE_CLIPBOARD, q->clipboard, "#clipboard");
    gpu_cell = source_role(ROLE_GPU, q->gpu, "#gpu");
    /* Count the display stream before the owner gets a live index. */
    home_cell = display_owner = root_slot_for_role[ROLE_HOME];
    int64_t mounted = fs != NONE ? start_filesystem() : NONE;
    int64_t index = start_source();
    /* A slot pins bytes. To grant authority, additionally require the
     * owner's approval of the whole selection and the image's own service. */
    bool chosen = source_approved && selection_approved();
    system_root.managed = agent && chosen && !memcmp(q->gateway, approved.gateway, 32);
    /* An offline desktop can run a local session. Only the authenticated
     * service may receive the device or serve operator-launched clients. */
    if (!chosen || memcmp(q->clipboard, approved.clipboard, 32)) {
        if (system_root.managed)
            fail("clipboard differs from boot manifest");
        drop(clipboard_device);
        clipboard_device = 0;
    }
    if (system_root.managed && vault_port) {
        vault = source_role(ROLE_VAULT, q->vault, "vault");
        if (memcmp(q->vault, approved.vault, 32))
            fail("vault differs from boot manifest");
    }
    /* Reserve labels before switching from binary to live indices. */
    prepare_roles();
    source_cell = index;
    fs = mounted;
}

/* A filesystem cannot use a pager served by that same filesystem. */
static const uint8_t mount_type[32] = {
    0xcc, 0xff, 0x0f, 0xa7, 0xc3, 0x75, 0x03, 0xa4, 0xad, 0x00, 0x23, 0xed, 0x86, 0x5c, 0x8c, 0xdd,
    0x9a, 0xcc, 0xcb, 0x7c, 0x62, 0x39, 0x05, 0x0b, 0xe2, 0x19, 0xf5, 0x99, 0xc6, 0xcd, 0x2f, 0xcd
};

/* A raw message on the root Channel cannot prove the G argument type.
 * Check the selected slot's exact executable before opening any data. */
static int64_t data_program(uint32_t role, const uint8_t code[32], const char* label) {
    /* Structural digest of rchan sys.home.Attempt. */
    static const uint8_t attempt[32] = {
        0x19, 0x6f, 0xbb, 0xa9, 0xac, 0x25, 0x83, 0x42, 0xdd, 0x3e, 0xde,
        0xa7, 0xfb, 0xde, 0x9e, 0x53, 0x68, 0x1a, 0x64, 0x8d, 0x68, 0x2b,
        0xb5, 0xc2, 0x9f, 0xde, 0x91, 0x96, 0x14, 0xac, 0x77, 0x97
    };
    int64_t                    slot = source_role(role, code, label);
    const struct boot_program* program = binaries[slot].program;
    if (program->direction != SYS_RIGHT_RECV
        || memcmp(program->key.boot, role == ROLE_FS ? mount_type : attempt, 32))
        fail("invalid desktop argument");
    return slot;
}

static void select_owner(const struct display_start* q) {
    if (binaries[root_slot_for_role[ROLE_HOME]].present) {
        if (memcmp(&system_root.owner, q, sizeof *q))
            fail("changed desktop during recovery");
        return;
    }
    const char* label;
    switch (q->data) {
        case DATA_HOME:     label = home_data; break;
        case DATA_DRAWINGS: label = drawing_data; break;
        default:            fail("unknown desktop data grant");
    }
    data_program(ROLE_HOME, q->program, root_slot == SYS_BOOT_SLOT_TRIAL ? "#display" : label);
    system_root.owner = *q;
}

/* Start on the installation's data grant, never on a caller-supplied
 * label. The G supervisor gets the Cell and the unbuffered loan writer.
 * Init keeps the incarnation to authenticate the device recipient. */
static void start_owner(void) {
    /* sys.home.Attempt. Only this incarnation can receive the session
     * grants. The G supervisor supplies the loans on a separate Channel. */
    int64_t reader, loans, grants;
    int64_t boot = boot_channel(&reader);
    int64_t writer = cell_channel_create(
        0, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER, &loans);
    system_root.home_writer = cell_channel_create(
        SYS_CHANNEL_DEPTH, SYS_RIGHT_SEND, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER, &grants);
    struct {
        uint64_t            loans;
        struct sys_cap_slot boot;
    } attempt = { .boot.tag = 1 };
    struct sys_attachment ends[] = {
        { (uint64_t)loans, SYS_RIGHT_RECV, SYS_CAP_MOVE },
        { (uint64_t)grants, SYS_RIGHT_RECV, SYS_CAP_MOVE }
    };
    if (writer < 0 || system_root.home_writer < 0
        || cell_msg_send_attached(boot, &attempt, sizeof attempt, ends, 2, SYS_MSG_NOW) < 0)
        fail("desktop startup readers");
    drop(boot);
    if (desktop_count) {
        struct started made;
        int64_t        k = restart_slot(&desktop[0], reader, &made, NULL);
        if (k < 0 || !record_restart(&desktop[0], k, &made))
            fail("cannot restart desktop");
        home_cell = display_owner = k;
    } else {
        home_cell = display_owner = start_binary(
            root_slot_for_role[ROLE_HOME], 0, reader, ROLE_HOME);
    }
    struct cell*        c = cell_of(home_cell);
    struct sys_cap_slot started[2] = { { .tag = 1 }, { .tag = 1 } };
    int64_t             caps[] = { c->handle, writer };
    if (cell_msg_send(system_root.start, started, sizeof started, caps, 2, SYS_MSG_NOW) < 0)
        fail("cannot deliver desktop Cell");
    c->handle = 0;
    live_count--;
    system_root.attempt = c;
    drop(system_root.start);
    system_root.start = 0;
}

/* Authenticate the recipient, including at the first-frame boundary. */
static bool attempt_live(bool require_display) {
    struct sys_inspect_cell live;
    struct cell*            c = system_root.attempt;
    if (!c)
        return false;
    int64_t n = hcall(
        SYS_OP_INSTANCE_INSPECT,
        instance_,
        (uint64_t)&live,
        sizeof live,
        SYS_INSPECT_CELLS,
        c->index,
        0);
    if (n < 0)
        fail("cannot inspect display attempt");
    if (!n || live.index != c->index || live.incarnation != c->incarnation)
        return false;
    if (!require_display && live.state == SYS_CELL_STATE_PAUSED)
        return true;
    return (live.state == SYS_CELL_STATE_RUNNABLE || live.state == SYS_CELL_STATE_WAITING)
        && (!require_display || (live.flags & SYS_INSPECT_HOLDS_DISPLAY));
}

static void wire_home(void) {
    display_name = system_root.attempt->launch.name;
    system_root.connected = false;
    send_home_boot(system_root.home_writer, display_inbox(), 1);
    system_root.home_writer = 0;
    awaiting_frame = 1;
    grant_display();
}

static bool source_event(const struct sys_event* e) {
    if (system_root.replies && !to_gateway && e->kind == SYS_EVENT_READY) {
        struct cell* source = cell_of(source_cell);
        if (source && e->endpoint == (uint64_t)source->handle) {
            wire_session();
            return true;
        }
    }
    if (e->kind != SYS_EVENT_MESSAGE)
        return false;
    for (uint32_t i = 0; i < installed_count; i++) {
        if (e->endpoint != (uint64_t)installed[i].receive)
            continue;
        cell_assert(e->ncaps == 1 && e->size == sizeof(struct sys_asset_page));
        drop((int64_t)e->caps[0]);
        if (!blob_fs_root)
            cell_msg_recv(installed[i].receive, 1);
        return true;
    }
    if (system_root.halt && e->endpoint == (uint64_t)system_root.halt) {
        static const struct init_request ask = { .kind = INIT_HALT };
        if (e->ncaps || e->size != sizeof ask || memcmp(e->payload, &ask, sizeof ask))
            fail("invalid source halt request");
        halt(0);
    }
    if (agent && e->endpoint == (uint64_t)agent) {
        source_agent(e);
        return true;
    }
    if (e->endpoint != (uint64_t)system_root.ready)
        return false;
    cell_msg_recv(system_root.ready, 1);
    int64_t signal = 0;
    if (e->size == sizeof signal)
        memcpy(&signal, e->payload, sizeof signal);
    if (e->size == 32 && !e->ncaps && !system_root.replies && !system_root.files
        && !system_root.confirmed)
    {
        if (root_slot != SYS_BOOT_SLOT_TRIAL) {
            fs = data_program(ROLE_FS, e->payload, file_data);
            if (hcall(SYS_OP_RANDOM, (uintptr_t)fs_nonce, sizeof fs_nonce, 0, 0, 0, 0) != 0)
                fail("filesystem mount nonce");
        }
        system_root.files = true;
        return true;
    }
    /* Only the G supervisor requests another attempt after collecting its Cell. */
    if (e->size == sizeof(struct display_start) && e->ncaps == 1 && system_root.replies
        && to_gateway && !system_root.start && !system_root.home_writer)
    {
        struct display_start q;
        memcpy(&q, e->payload, sizeof q);
        select_owner(&q);
        if (system_root.attempt) {
            if (!system_root.confirmed || !to_display || attempt_live(false))
                fail("invalid display replacement");
            struct cell* old = system_root.attempt;
            if (to_gpu)
                tell_or_fail(to_gpu, SYS_BOOT_GONE, old->index, 0, NULL, 0);
            retire_desktop(old);
            memset(old, 0, sizeof *old);
            system_root.attempt = NULL;
        }
        system_root.start = (int64_t)e->caps[0];
        return true;
    }
    if (signal == 2 && !e->ncaps && system_root.home_writer && !system_root.connected) {
        if (!attempt_live(true))
            fail("Home does not hold the Display");
        system_root.connected = true;
        return true;
    }
    if (system_root.confirmed)
        fail("unexpected source root message");
    if (e->size == sizeof(struct services) && e->ncaps == 1 && !system_root.replies) {
        struct services q;
        memcpy(&q, e->payload, sizeof q);
        system_root.replies = (int64_t)e->caps[0];
        source_services(&q);
        return true;
    }
    if (signal != 1 || e->ncaps || ((system_root.files || panel_trial) && !system_root.replies)
        || (system_root.replies && (!to_display || awaiting_frame || !attempt_live(true))))
        fail("invalid source root message");
    /* An unapproved selection spends its attempts, and an approved good
     * stays a way back. With none, or no key to check with, what ran is
     * confirmed. A selection approved again, after a lost key or an offline
     * confirmation, takes its new approval to the good that holds it. */
    if (selection_approved())
        promote_source |=
            root_slot == SYS_BOOT_SLOT_CURRENT && running_slot(SYS_BOOT_SLOT_GOOD)
            && memcmp(
                slot_at(SYS_BOOT_SLOT_CURRENT)->approval,
                slot_at(SYS_BOOT_SLOT_GOOD)->approval,
                32);
    else if (promote_source && good_approved()) {
        SAY("init: current was not chosen on this installation: good is unchanged\n");
        promote_source = false;
    }
    if (promote_source && good() < 0)
        fail("cannot commit good source root");
    if (panel_trial && root_slot == SYS_BOOT_SLOT_GOOD)
        recover_panel();
    SAY("init: G root ready");
    if (promote_source)
        SAY(", current copied to good");
    SAY("\n");
    system_root.confirmed = true;
    if (agent)
        cell_msg_recv(agent, 1);
    return true;
}

/* A replacement image may install a different set of optional ranges.
 * Only a matching descriptor can make use of a scoped page channel. */
static bool has_installed_range(const struct cell_asset_manifest* manifest) {
    for (uint32_t i = 0; i < manifest->count; i++) {
        const uint8_t* id = manifest->slots + i * sizeof(struct sys_asset_slot);
        uint64_t       length;
        if (cell_asset_find(&catalog, id, &length, 1))
            return true;
    }
    return false;
}

/* The slot's own packed catalog supplies every declared asset. Only the
 * initial open reaches here. Later service starts borrow the same Images. */
static int64_t boot_assets(
    void* context, const struct prepared_entry* p, int64_t mem, int64_t size) {
    (void)context;
    uint32_t          i = (uint32_t)(p - booted.entries);
    struct boot_image image;
    int64_t           r = check_boot_image(mem, size, p->code, !i, &image);
    if (r < 0)
        return r;
    if (!i && image.trailer.direction != SYS_RIGHT_SEND)
        return SYS_E_RIGHTS;
    if (!cell_public_assets(&retained, &image.manifest, true))
        return INIT_E_ASSETS;
    boot_programs[i].key = image.trailer.key;
    boot_programs[i].direction = image.trailer.direction;
    boot_programs[i].size = (uint64_t)size;
    if (!image.manifest.count)
        return 0;
    /* Never wait for a pager in the supervisor or the filesystem itself.
     * Other Images can bind installed inboxes before mount. A mixed
     * manifest takes its other slots from a private copy of its own IDs. */
    bool ranges =
        i && root_slot != SYS_BOOT_SLOT_TRIAL && memcmp(image.trailer.key.boot, mount_type, 32)
        && has_installed_range(&image.manifest);
    if (ranges) {
        prepare_installed_ranges(true);
        if (cell_public_assets(&catalog, &image.manifest, true))
            return blob_table(&image.manifest, false, true, 0, NULL);
    }
    r = cell_manifest_blobs(&retained, &image.manifest);
    return r > 0 && ranges ? blob_table(&image.manifest, false, true, r, &retained) : r;
}

static void source_boot(const struct sys_boot_slot* s) {
    if (boot_selection(s, &booted) < 0)
        fail("invalid boot selection");
    memcpy(launch_build, s->binding, 32);
    int64_t assets = open_boot_assets(s, &retained);
    if (assets < 0)
        fail("boot dependency missing or invalid");
    if (assets)
        retained_leaf = &s->programs[s->program_count - 1];
    int64_t root = cell_selection_open(
        instance_, &booted, &boot_programs[0].key, boot_assets, NULL);
    if (root == INIT_E_ASSETS)
        fail("incomplete boot assets");
    if (root < 0)
        fail("source slot binary missing or corrupt");
    boot_programs[0].handle = root;
    boot_binary(0, 0, "#system");
    int64_t child;
    system_root.ready = cell_channel_create(
        1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &child);
    if (system_root.ready < 0)
        fail("cannot create source root readiness channel");
    cell_msg_recv(system_root.ready, 1);
    start_binary(0, 0, child, ROLE_SYSTEM);
    SAY("init: started G root\n");
}

void cell_main(const struct sys_boot_info* boot) {
    memcpy(installation, boot->identity, sizeof installation);
    boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot endpoint: run with first=<this cell>");
    }
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    self_look();
    init_data = cell_root();
    if (return_previous)
        restore_previous();
    if (root_boot && slots_map() && slot_root(root_slot) && boot_source(slot_at(root_slot))) {
        source_boot(slot_at(root_slot));
    } else {
        if (root_boot)
            root_binaries();
        roles();
        wire();
    }
    for (;;) { /* Bound: every cell's end, or a HALT */
        if ((live_count == 0
             || (live_count == 1 && fs != NONE && (fs_client != NONE || fs_pair[0].scope)
                 && cell_of(fs)))
            && gateway == NONE && !desktop_count)
        {
            leave(first_code);
        }
        /* Poll while a restart or catalog retry is pending. Between private
         * catalog lookups, let the outer loop take even a new START. */
        const struct sys_event* e;
        if (vault_ending || restarting.retry_at || fs_restarting.deadline
            || recovery_program_assets)
        {
            e = cell_event_next();
        } else if (display_clipboard_reply != 0) {
            /* A full boot queue has no ROOM event. Sleep between attempts unless
             * another event needs init, including the display incarnation's exit. */
            int64_t now = hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
            cell_assert(now >= 0);
            (void)cell_wait_until((uint64_t)now + 10000000);
            e = cell_event_next();
        } else {
            e = cell_event_wait();
        }
        if (e) {
            if (e->kind == SYS_EVENT_MESSAGE && requests && e->endpoint == (uint64_t)requests) {
                request(e, 0, REQUEST_OUTER); /* release the request before a start waits for the
                                                 filesystem */
            } else if (!export_request(e) && !target_request(e, 0, 1)) {
                lifecycle(e);
                cell_event_done();
            }
        }
        for (int i = 0; i < VAULT_CLIENTS; i++)
            if (vault_ending & (1u << i))
                end_vault_client(i);
        restore_fs();
        if (system_root.start && !to_display && !home_prepare_away && cell_room())
            start_owner();
        if (!desktop_count && !to_display && system_root.connected) {
            wire_home();
            connect_home();
        }
        restore_desktop();
        if (display_clipboard_reply != 0)
            deliver_display_clipboard();
        if (recovery_program_assets && !fs_restarting.deadline) {
            uint32_t entry = recovery_program_assets & -recovery_program_assets;
            catalog_assets(entry);
        }
    }
}
