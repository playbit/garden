/* cell/agent.h: the records on the agent port (docs/m6.md 2 and 3): what
 * the Mac's `garden` sends the gateway cell and what the gateway answers.
 * Both ends are ours; host/macos/cli mirrors this file in Swift as vzrun
 * mirrors virtio. A record is a header and size payload bytes. The port is
 * a byte stream, so a record may arrive in pieces, which the gateway
 * reassembles, and a reply is written whole, in order. */
#ifndef CELL_AGENT_H
#define CELL_AGENT_H

#include <stdint.h>

#include "cell/sys.h"

/* The longest record either way: a binary, and the gateway's buffer. A
 * longer one is an ERROR and its payload is skipped. */
#define AGENT_RECORD_MAX 0x100000

struct agent_header {
    uint32_t type; /* AGENT_* */
    uint32_t size; /* payload bytes that follow */
};

/* From the agent. */
#define AGENT_PING  1 /* 8 bytes the agent chose; a PONG carries them back */
#define AGENT_INPUT 2 /* 1 to SYS_INPUT_WRITE_MAX struct sys_input, time_ns 0: INPUT_WRITE of */
                      /* them, answered with DONE carrying its result (docs/m6.md 4) */
#define AGENT_STOP 4  /* a uint32_t, the cell: CELL_STOP of it, answered with DONE */
#define AGENT_CELLS \
    5 /* no payload: INSPECT of the cells, every page (docs/m6.md 6): a CELL per slot, in */
      /* the order of the indices, then DONE with the count */
#define AGENT_CAPS 6 /* a uint32_t, the cell: a CAP per capability of it, then DONE */
#define AGENT_TREE \
    7 /* no payload: the compositor's tree (docs/m6.md 6), a TREE_HEADER, a NODE per */
      /* record, then DONE with the count; SYS_E_INVALID with no compositor, */
      /* SYS_E_FULL when three reads found the compositor writing it */
#define AGENT_HALT   8 /* no payload: the gateway answers DONE and the run ends */
#define AGENT_SPACES 9 /* no payload: a SPACE per space in the store, every page, then DONE */
/* The binary cache (docs/source.md 9, cell/init.h), each asked of init. */
#define AGENT_PUSH 10     /* the binary's bytes: a BINARY with its hash and size, then DONE, */
                          /* 0 stored, 1 held already, or INIT_E_TOOBIG, SYS_E_FULL */
#define AGENT_START 11    /* a struct agent_start: DONE, its result the cell's index, or */
                          /* INIT_E_NOBINARY when the cache does not hold the hash */
#define AGENT_PIN      12 /* a struct agent_pin: DONE */
#define AGENT_UNPIN    13 /* the name, 1 to INIT_PIN_NAME_MAX bytes, no NUL: DONE */
#define AGENT_BINARIES 14 /* no payload: a BINARY per entry, a PINNED per pin, then DONE with */
                          /* the count of binaries */
#define AGENT_COLLECT 15  /* no payload: DONE with the count of entries deleted */
/* The boot space (docs/store.md, "The boot space"), each asked of init. */
#define AGENT_STAGE 16    /* a struct agent_stage: a ROOT, the trial slot as staged, then */
                          /* DONE, 0, or INIT_E_NOBINARY, INIT_E_TOOBIG, SYS_E_INVALID */
#define AGENT_ACTIVATE 17 /* a root's hash, 32 bytes: DONE 0, and the run restarts, which */
                          /* may end it before the DONE goes out; or INIT_E_NOBINARY */
#define AGENT_GOOD 18     /* no payload: DONE, 0, or SYS_E_INVALID when the run was not */
                          /* booted from current */
#define AGENT_ROOTS 19    /* no payload: a ROOT per slot, then DONE with their count */
/* The display's pixels (docs/m6.md 6). A shot is taken whole, in one
 * INSPECT, or from the picture the compositor keeps in the tree object
 * when it draws on a window's surface (cell/scene.h, "The picture"), and
 * kept by the gateway until the next SHOT, whichever connection asks;
 * its rows are asked for after, a record at a time, so that what the
 * port holds waiting stays one record for an agent that reads each DONE
 * before it asks again, as garden does. One that asks and does not read
 * fills the port's buffer, which ends the gateway, as with any reply
 * (apps/gateway.c, flush). */
#define AGENT_SHOT 20 /* a struct agent_rect, zeros for the whole display: the rectangle of */
                      /* the picture, or of the frame presented last, taken and kept: a    */
                      /* SHOT_TAKEN, then DONE with its rows, 0 when nothing was presented  */
                      /* yet; SYS_E_INVALID for a rectangle not within the display or a     */
                      /* picture that is not cell/scene.h's, SYS_E_FULL for a rectangle of  */
                      /* more than AGENT_SHOT_MAX bytes, SYS_E_BUSY for a picture that was  */
                      /* being written, or that does not hold the rectangle and is behind   */
                      /* the tree: ask again                                                */
#define AGENT_ROWS 21 /* a struct agent_rows: those rows of the shot kept, as one PIXELS,   */
                      /* then DONE with their count; SYS_E_INVALID for rows the shot has    */
                      /* not, SYS_E_FULL for more than a record holds                       */
/* The source graph (docs/source.md 6), asked of the source cell. */
#define AGENT_SOURCE 22 /* a struct source_request and its text's bytes (cell/source.h): */
                        /* SOURCE_OUT, _ERR, _FILE and _BASE records as the operation says */
                        /* them, then DONE with its status, 0, 1, 2 or 3 (lang/graph.h); */
                        /* SYS_E_INVALID for a request that is not one, or no source cell; */
                        /* SYS_E_CLOSED when the source cell ended during the request */

/* From the gateway. */
#define AGENT_PONG        101 /* the ping's 8 bytes */
#define AGENT_CELL        102 /* a struct sys_inspect_cell */
#define AGENT_CAP         103 /* a struct sys_inspect_cap */
#define AGENT_TREE_HEADER 104 /* a struct scene_tree_header (cell/scene.h) */
#define AGENT_NODE        105 /* a struct scene_tree_node */
#define AGENT_EXITED      106 /* a struct agent_exited, unasked: a cell ended (docs/m6.md 5) */
#define AGENT_DONE        107 /* a struct agent_done: a request is done */
#define AGENT_ERROR       108 /* a struct agent_error: a request was not taken */
#define AGENT_SPACE       109 /* a struct sys_inspect_space */
#define AGENT_BINARY      110 /* a struct agent_binary */
#define AGENT_PINNED      111 /* a struct agent_pin */
#define AGENT_ROOT        112 /* a struct agent_root */
#define AGENT_SHOT_TAKEN  113 /* a struct agent_shot */
#define AGENT_PIXELS      114 /* rows of a shot, its width * 4 bytes each: the bytes of the */
                              /* Display's buffer or the picture, XRGB8888, which is B, G,  */
                              /* R, X in memory                                             */
#define AGENT_SOURCE_OUT  115 /* bytes a source operation said as its output */
#define AGENT_SOURCE_ERR  116 /* bytes it said as what is wrong: diagnostics, refusals */
#define AGENT_SOURCE_FILE 117 /* an export's file: a struct source_file, the path, the bytes; */
                              /* a file longer than a record holds comes in several, in order */
#define AGENT_SOURCE_BASE 118 /* an export's 32 bytes: the commit its tree is, zero for a */
                              /* session on nothing */

/* A shot's pixels at most: a display of 2560 by 1600. */
#define AGENT_SHOT_MAX 0x1000000

struct agent_rect {
    uint16_t x, y, w, h; /* in the display's pixels */
};

struct agent_shot {
    struct sys_inspect_display display; /* its mode, and the frame the shot is of */
    struct agent_rect          rect;    /* the rectangle taken: the request's, or the display */
    uint64_t latest; /* the frame the desktop is at: the tree's, 0 while it is written, for */
                     /* a picture, which is behind while it is another; for the Display's */
                     /* frame, that frame */
};

struct agent_rows {
    uint32_t first; /* from the shot's top */
    uint32_t rows;
};

struct agent_start {
    uint8_t  hash[32];
    uint32_t flags;                /* SYS_CELL_CLIENT, SYS_CELL_DISCARD, or 0 */
    uint32_t ram_mib;              /* its slot's share of memory in MiB, for the cell and */
                                   /* the cells spawned under it, their RAM, their Memory */
                                   /* objects and their capability tables; 0 for the */
                                   /* default, an eighth of the machine (cell/sys.h, */
                                   /* struct sys_cell_start) */
    char label[SYS_BOOT_PATH_MAX]; /* the cell's name, its heap's and default store's */
                                   /* too; NUL-terminated, no '#' */
};

struct agent_pin {
    uint8_t hash[32];
    char    name[248]; /* 1 to 240 bytes, NUL-terminated */
};

struct agent_binary {
    uint8_t  hash[32];
    uint64_t size;  /* the binary's bytes */
    uint32_t pins;  /* pins naming it; 0 in a PUSH's answer */
    uint32_t cells; /* cells running that init started from it; 0 in a PUSH's answer */
};

struct agent_stage {
    uint8_t sv[32];                  /* the sv binary's hash */
    uint8_t init[32];                /* init's binary's hash */
    char    line[SYS_BOOT_LINE_MAX]; /* the root's line (cell/init.h), NUL-terminated */
};

/* A slot of the boot space without its binaries. */
struct agent_root {
    uint32_t             slot;   /* SYS_BOOT_SLOT_* */
    uint32_t             booted; /* 1: this run was booted from it */
    struct sys_boot_slot header; /* as the slot holds it */
};

struct agent_exited {
    uint32_t cell;
    uint32_t flags; /* AGENT_EXITED_* */
    int64_t  code;  /* its exit code, or SYS_EXIT_STOPPED, SYS_EXIT_FAULTED */
    char     name[SYS_BOOT_PATH_MAX];
};
#define AGENT_EXITED_FAULT 1 /* a fault record ended it; code is SYS_EXIT_FAULTED */
#define AGENT_EXITED_START 2 /* it ended in its start, before it rang STARTED */

struct agent_done {
    uint32_t type;     /* the request's */
    uint32_t reserved; /* 0 */
    int64_t  result;   /* sv's result of the operation the request became, 0 when none */
};

struct agent_error {
    struct agent_header request; /* the header as it came */
    uint32_t            reason;  /* AGENT_E_* */
    uint32_t            reserved;
};

#define AGENT_E_TYPE 1 /* a type the gateway does not know */
#define AGENT_E_SIZE 2 /* a payload longer than AGENT_RECORD_MAX, or not the type's size */

_Static_assert(sizeof(struct agent_start) == 272, "a START is 272 bytes");
_Static_assert(sizeof(struct agent_pin) == 280, "a pin is 280 bytes");
_Static_assert(sizeof(struct agent_binary) == 48, "a BINARY is 48 bytes");
_Static_assert(sizeof(struct agent_stage) == 1088, "a STAGE is 1,088 bytes");
_Static_assert(sizeof(struct agent_root) == 1288, "a ROOT is 1,288 bytes");
_Static_assert(sizeof(struct agent_shot) == 48, "a SHOT_TAKEN is 48 bytes");

#endif /* CELL_AGENT_H */
