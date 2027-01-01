/* cell/init.h: the records on the Channel between the gateway and init
 * (docs/source.md 8, 9): what the gateway asks of the Instance's holder of
 * WRITE and of the binary cache for the agent, and init's answers. A
 * request is a struct init_request in one message. Replies start with
 * struct init_reply except for HALT, which ends the run, and the drain
 * below. Init can send one unsolicited uint32_t INIT_COMPLETIONS notice
 * between replies. The matching request drains one message containing
 * 1 to 32 struct agent_completed records (cell/agent.h), with no header.
 * Init checks every field: the ones a request's kind does not use, and a
 * name's bytes after its NUL, are zero, else SYS_E_INVALID.
 *
 * Two Memory objects of INIT_TRANSFER_SIZE carry what does not fit a
 * message, each mapped once per side for the run, since a mapping's window
 * is not given back (docs/mailbox.md 5): the gateway's, which it writes a
 * PUSH's piece into and whose READ clone is the first PUSH's one
 * capability, and init's, which it writes a BINARIES listing into and whose
 * READ clone is the first BINARIES reply's. Init reads the gateway's object
 * only while it serves a PUSH, and writes its own only while it serves a
 * BINARIES, ROOTS or STAGE, so the gateway may read the listing until its
 * next request.
 *
 * STAGE, CHOOSE, ACTIVATE, GOOD and ROOTS are the boot space's (docs/store.md,
 * "The boot space"): init holds it from Bedrock's WORDS message, maps it at
 * the first of them, or at a boot from it, whose line it reads there,
 * and commits it with SYNC, with its own store, at every change. A
 * root's line is words one space apart, each a role and a binary's hash,
 * 64 lowercase hexadecimal digits: compositor=, gateway=, replicator=,
 * source=, gpu=, home=, clipboard=, quic=, gardenap=, vault=, fs=,
 * fsclient=, storeowner= and llm=, each at most once. A root requires a
 * gateway. The AP requires source, QUIC and the vault. A replicator beside
 * AP uses a free slot and can have a fixture storeowner. A raw replicator
 * uses slot 2. A filesystem client requires the filesystem. The llm cell
 * requires the filesystem and the GPU and takes the free slot after those. The line fits
 * below SYS_BOOT_LINE_MAX bytes (docs/store.md,
 * "The boot space").
 *
 * A root's home is the one cell beside the gateway that reaches what the
 * gateway serves: init makes a Channel between the two, the gateway's end
 * in a CLIENT naming the home after INIT and SOURCE, the home's in the
 * second message on the home's boot endpoint. The first carries display-owner
 * control or the remote compositor Channel. Init then sends the clipboard
 * Channel if configured, followed by the account Channel, the vault's
 * control Channel and the llm cell's Channel if configured.
 * It queues these grants before starting Home (apps/init.c, make_home_boot). */
#ifndef CELL_INIT_H
#define CELL_INIT_H

#include <stdint.h>

#include "cell/sys.h"
#include "lib/kv.h"
#include "lib/sha256.h"

/* Direct Home's first bootstrap record (std.gateway.Boot). Init gives the owner a RECV end
 * for display grants and a SEND end for its first-frame acknowledgement.
 * A remote Home sees ordinary CLIENT messages with this slot empty. */
struct init_home_control {
    uint8_t             header[offsetof(struct sys_boot_message, display)];
    struct sys_cap_slot control;
    struct sys_cap_slot ready;
    struct sys_cap_slot unused[3];
    struct sys_cap_slot prepare; /* gpu_send: optional SEND-only preparation service */
    struct sys_cap_slot reserved[2];
};
_Static_assert(
    sizeof(struct init_home_control) == sizeof(struct sys_boot_message), "Home boot record");

#define INIT_START_LINKED    128 /* gateway linked the default runtime in this turn */
#define INIT_START_PREVIEW   32  /* init-only: disposable heap and default store */
#define INIT_START_VAULT     16  /* init-only: a private port for the program data label */
#define INIT_START_CLIPBOARD 8   /* init-only: give the cell a session clipboard port at boot */

#define INIT_START 1    /* CELL_SPAWN of the cached binary hash under name, a client of */
                        /* the compositor with SYS_CELL_CLIENT, a development start with */
                        /* SYS_CELL_DISCARD, an owner under a replicator, */
                        /* as at boot. Replaces the cell at name and saves the program */
                        /* under the pin app/<name> with all it can start (docs/store.md, */
                        /* "Saved programs"); the hash of what is saved there starts that */
                        /* same choice, INIT_E_INCOMPLETE when a part of it is gone. A */
                        /* program that cannot be saved whole runs all the same, with */
                        /* INIT_REPLY_UNSAVED in the reply. The */
                        /* cell's index and incarnation; SYS_E_INVALID */
                        /* for a system cell's name or one with '#', KV_E_CORRUPT for an */
                        /* entry whose bytes are not the hash's (deleted), SYS_E_FULL with */
                        /* no slot, every binary object in use, or as many cells of init's */
                        /* running as its table holds (apps/init.c, INIT_CELLS_MAX), */
                        /* SYS_E_BUSY while init reserves the desktop's records during */
                        /* recovery, or when Bedrock refuses a one-writer program or a space */
                        /* the replicator is writing (cell/sys.h, CELL_SPAWN) */
#define INIT_STOP 2     /* CELL_STOP of cell and incarnation, unless it holds a role: the  */
                        /* compositor, the gateway, the replicator, the GPU's cell or the */
                        /* source cell, or is a root's home: INIT_E_ROLE, which tells it  */
                        /* from Bedrock's SYS_E_INVALID for a cell not running or not of that  */
                        /* incarnation                                                    */
#define INIT_HALT 3     /* HALT: the run ends; SYS_HALT_RESTART after a successful ACTIVATE */
#define INIT_PUSH 4     /* a piece of a binary, the size bytes in the gateway's object: a */
                        /* struct init_push and the piece's bytes. The piece at offset 0 */
                        /* begins a binary and ends the one before it that was not whole; */
                        /* each later one starts where the last ended. INIT_PUSH_MORE for a */
                        /* piece that is not the last; for the last the hash in the reply */
                        /* and 0 stored, 1 held already, its bytes the hash's. */
                        /* SYS_E_INVALID for a piece out of order or past the total, */
                        /* INIT_E_TOOBIG for a total past INIT_BINARY_MAX, SYS_E_FULL at the */
                        /* cache's cap, for the refusal of the collection that would have */
                        /* made room (COLLECT), or with no room for the bytes */
#define INIT_PIN 5      /* name pinned to hash, which need not be cached: 0; SYS_E_FULL for */
                        /* a 65th pin or at the cache's cap, or that collection's refusal. */
#define INIT_UNPIN 6    /* the pin name deleted: 0, or INIT_E_NOBINARY for no such pin; never */
                        /* refused by the cap */
#define INIT_BINARIES 7 /* the listing into init's object: the count of binaries */
#define INIT_COLLECT  8 /* mark and sweep of the cache, then a compaction: the binaries deleted, */
                        /* each copy counted (docs/store.md, "Saved programs"); */
                        /* the roots are the pins, the running cells and every hash a slot */
                        /* of the boot space names; SYS_E_INVALID, with nothing deleted, */
                        /* when a slot holds a root this init cannot read, another */
                        /* version's or one whose line it cannot read. INIT_E_COMPILER */
                        /* when the trusted grant for compiled rows is absent. */
                        /* INIT_E_INCOMPLETE when a saved program's record is damaged. SYS_E_FULL */
                        /* when it deleted no binary and the store's device has no room */
                        /* to retire a binary's Space or to write init's store, or when */
                        /* the compiled rows reach more keys than a collection marks. */
#define INIT_STAGE                                                            \
    9 /* a root into the trial slot: hash Bedrock's binary, init_hash init's, \
       */
      /* name the line, each binary in the cache: 0 and the root's hash, the */
      /* listing then ROOTS's; INIT_E_NOBINARY for a binary the cache does */
      /* not hold, INIT_E_TOOBIG for a binary larger than its region of the */
      /* slot, KV_E_CORRUPT for an entry that is not its binary (deleted), */
      /* SYS_E_INVALID for a bad line or a display owner without a GPU */
#define INIT_ACTIVATE                                                           \
    10 /* the slot holding root hash, trial, good or current, copied to current \
        */
       /* with no attempts, committed: 0, then restart; INIT_E_NOBINARY for no slot */
/* With ACK, init returns the commit result. Gateway requests restart on the activating client's
 * receipt. */
#define INIT_ACTIVATE_ACK 1
#define INIT_GOOD         11 /* current copied to good, both with no attempts, committed: 0; */
                             /* SYS_E_INVALID unless booted from current; SYS_E_BUSY after */
                             /* this init committed a replacement current */
#define INIT_ROOTS 12        /* the three slots' headers into the listing: SYS_BOOT_SLOTS */

/* CELL_PAUSE of cell and incarnation (cell/sys.h, "Pausing a cell"), any
 * cell a STOP may end: 0, or 1 when it was paused already, or for RESUME
 * not paused; INIT_E_ROLE for a cell that holds a role STOP refuses, or
 * init's own; SYS_E_INVALID for a slot not running or a cell not of that
 * incarnation. */
#define INIT_PAUSE  13
#define INIT_RESUME 14
/* Erase the inactive data label and its ordinary vault compartment. */
#define INIT_RETIRE 15

#define INIT_STAGE_SOURCE 16 /* stage the verified local G closure named by hash */
#define INIT_STAGE_IF     1  /* STAGE_SOURCE from a live system: require the observed headers */

/* CHOOSE: trial binding in hash, SHA-256 of installation, running binding, hash,
 * current and trial headers in expected. Commit current without restart. */
#define INIT_CHOOSE      17
#define INIT_COMPLETIONS 18 /* u32 notice, then one request for all ready agent_completed rows */
#define INIT_FORGET      19 /* stop watching this exact launch */

/* The holds of the source closure hash deleted, as by UNPIN: 0, also for none. */
#define INIT_RELEASE 20

/* ROOTS: no slot holds the running build. */
#define INIT_ROOTS_NONE SYS_BOOT_SLOTS

/* Results of init's own, outside Bedrock's (-1 to -8) and the store's (-65 to -71). */
#define INIT_E_INCOMPLETE (-45) /* a saved program lacks a part, or its record is damaged */
#define INIT_E_BUILDS     (-44) /* ACTIVATE: slots hold two builds of this source. Name one */
#define INIT_E_UNTAGGED \
    (-43) /* CHOOSE, ACTIVATE: not prepared under this key, and good is approved */
#define INIT_E_CHANGED   (-42) /* selection or slots changed since review */
#define INIT_E_NOGBOOT   (-41) /* STAGE_SOURCE: supply the pinned G first cell */
#define INIT_E_SOURCEPIN (-40) /* STAGE_SOURCE: could not retain a pending verified closure */
#define INIT_E_NOSOURCE  (-39) /* STAGE_SOURCE: a source closure object or receipt is missing */
#define INIT_E_RETIRING  (-38) /* retirement recorded; this label waits for completion */
#define INIT_E_COMPILER  (-36) /* no kept build, and none can be made on this boot */
#define INIT_E_BUILD     (-37) /* the checked build failed; diagnostic in the console */
#define INIT_E_ASSETS    (-35) /* START: required executable resources could not be verified */
#define INIT_E_NOBINARY  (-32) /* START, STAGE: the cache holds no such hash; UNPIN: no such */
                               /* pin; ACTIVATE: no slot holds the root */
#define INIT_E_TOOBIG (-33)    /* PUSH: a total of more than INIT_BINARY_MAX bytes; STAGE: a */
                               /* binary larger than its region of the slot; START: a built */
                               /* binary of more than BUILD_BINARY_MAX bytes (cell/build.h) */
#define INIT_E_ROLE (-34)      /* STOP, PAUSE, RESUME: the cell is a role of the root, the */
                               /* compositor, the gateway, the replicator, the GPU's cell, the */
                               /* source cell or the home, or for a pause init itself: what */
                               /* runs the system is neither stopped nor paused through it */

/* Bedrock's binary_blocks requires the initial RAM to hold the image
 * and at least SYS_POOL_MIN beyond it. The declared RAM, actual Memory
 * backing and available storage are checked separately. */
#define INIT_BINARY_MAX (SYS_RAM_BLOCKS_MAX * SYS_BLOCK_SIZE - SYS_POOL_MIN)
/* Each transfer object: the longest record of cell/agent.h, which a PUSH's
 * piece comes in, and a listing of 21,000 binaries. */
#define INIT_TRANSFER_SIZE 0x100000
/* A PUSH's piece, at the start of the gateway's object: where its bytes,
 * which follow, lie in the binary, and the binary's size, the same in
 * every piece of it. */
struct init_push {
    uint64_t total;  /* the binary's bytes, 1 to INIT_BINARY_MAX */
    uint64_t offset; /* of this piece's first byte */
};
#define INIT_PUSH_MORE 2 /* PUSH's result for a piece taken that is not the binary's last */
/* A pin's name: 1 to 240 bytes, so that its key, 'p' and the name, fits
 * KV_KEY_MAX with room. A store holds 64 pins at most (docs/store.md). */
#define INIT_PIN_NAME_MAX 240

struct init_request {
    uint32_t kind;  /* INIT_* */
    uint32_t flags; /* START: client, discard, service grants and/or AGENT_START_WATCH */
    /* STOP, PAUSE, RESUME, FORGET (exact only) and targeted START. A nonzero incarnation
     * on START selects that live app's label, client flag and RAM share.
     * The caller supplies only the target and new binary hash. */
    uint64_t cell;
    uint64_t incarnation;      /* STOP, PAUSE, RESUME: the one the cell must be, as */
                               /* the inspector said it, or 0 for any (cell/sys.h, */
                               /* CELL_STOP) */
    uint64_t size;             /* PUSH: the piece's bytes with its struct init_push; */
                               /* START: its slot's share */
                               /* of RAM in bytes, 0 for init's, a half of the */
                               /* machine (apps/init.c, START_SHARE_PART) */
    uint8_t hash[SHA256_SIZE]; /* START, PIN; STAGE: Bedrock's; ACTIVATE: the root's */
    union {
        uint8_t init_hash[SHA256_SIZE]; /* STAGE: init's binary */
        uint8_t expected[SHA256_SIZE]; /* STAGE_IF: SHA-256 of installation, hash, current and trial
                                          headers */
    };
    char name[SYS_BOOT_LINE_MAX]; /* START: the cell's name, below SYS_BOOT_PATH_MAX */
                                  /* bytes; PIN, UNPIN: the pin's, INIT_PIN_NAME_MAX */
                                  /* at most; STAGE: the line, below SYS_BOOT_LINE_MAX; */
                                  /* NUL-terminated */
};

#define INIT_DIAGNOSTIC_MAX 512u
#define INIT_REPLY_UNSAVED  1u /* START success: the program runs and could not be saved whole */
struct init_reply {
    uint32_t kind;              /* the request's */
    uint32_t flags;             /* INIT_REPLY_UNSAVED, or zero */
    int64_t  result;            /* the op's result, as each request says, or a negative error */
    uint64_t incarnation;       /* START success: the exact cell started */
    uint8_t  hash[SHA256_SIZE]; /* PUSH: the binary's; STAGE: the root's */
};

/* A failed checked START may append diagnostic bytes to the fixed reply. */
struct init_start_error {
    struct init_reply reply;
    char              diagnostic[INIT_DIAGNOSTIC_MAX];
};

/* The listing of ROOTS and of a STAGE that succeeded. */
struct init_roots {
    uint32_t             booted; /* slot holding the running build, or INIT_ROOTS_NONE */
    uint32_t             reserved;
    struct sys_boot_slot slots[SYS_BOOT_SLOTS]; /* as the boot space holds them */
};

/* The listing in init's object: this, then binaries struct init_binary, then
 * pins struct init_pin. */
struct init_list {
    uint32_t binaries;
    uint32_t pins;
};

struct init_binary {
    uint8_t  hash[SHA256_SIZE];
    uint64_t size;  /* the binary's bytes */
    uint32_t pins;  /* pins naming it */
    uint32_t cells; /* cells running that init started from it */
};

struct init_pin {
    uint8_t hash[SHA256_SIZE];           /* a saved program's by its entry binary */
    char    name[INIT_PIN_NAME_MAX + 8]; /* NUL-terminated */
};

_Static_assert(sizeof(struct init_request) == 1120, "a request to init is 1,120 bytes");
_Static_assert(sizeof(struct init_request) <= SYS_MSG_MAX, "a request to init is one message");
_Static_assert(INIT_PIN_NAME_MAX < SYS_BOOT_LINE_MAX, "a pin's name fits a request's name");
_Static_assert(sizeof(struct init_roots) <= INIT_TRANSFER_SIZE, "the roots fit the listing");
_Static_assert(sizeof(struct init_reply) == 56, "init's reply is 56 bytes");
_Static_assert(sizeof(struct init_push) == 16, "a piece's header is 16 bytes");
_Static_assert(sizeof(struct init_binary) == 48, "a listed binary is 48 bytes");
_Static_assert(sizeof(struct init_pin) == 280, "a listed pin is 280 bytes");
_Static_assert(1 + INIT_PIN_NAME_MAX <= KV_KEY_MAX, "a pin's key fits the store's");

#endif /* CELL_INIT_H */
