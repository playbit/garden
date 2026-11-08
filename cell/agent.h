/* cell/agent.h: the records on the agent port (docs/m6.md 2 and 3): what
 * the Mac's `garden` sends the gateway cell and what the gateway answers.
 * Both ends are ours; tools/garden mirrors this file in Swift as vzrun
 * mirrors virtio. A record is a header and size payload bytes. The port is
 * a byte stream, so a record may arrive in pieces, which the gateway
 * reassembles, and a reply is written whole, in order. */
#ifndef CELL_AGENT_H
#define CELL_AGENT_H

#include <stdint.h>

#include "cell/sys.h"

/* The longest record either way: an image with room, and the gateway's
 * buffer. A longer one is an ERROR and its payload is skipped. */
#define AGENT_RECORD_MAX 0x100000

struct agent_header {
    uint32_t type; /* AGENT_* */
    uint32_t size; /* payload bytes that follow */
};

/* From the agent. */
#define AGENT_PING  1 /* 8 bytes the agent chose; a PONG carries them back */
#define AGENT_INPUT 2 /* 1 to SYS_INPUT_WRITE_MAX struct sys_input, time_ns 0: INPUT_WRITE of */
                      /* them, answered with DONE carrying its result (docs/m6.md 4) */
#define AGENT_LOAD 3  /* a struct agent_load, then the image's bytes: CELL_START of it, */
                      /* answered with DONE whose result is the cell's index (docs/m6.md 5) */
#define AGENT_STOP 4  /* a uint32_t, the cell: CELL_STOP of it, answered with DONE */
#define AGENT_CELLS \
    5 /* no payload: INSPECT of the cells, a CELL per slot, then DONE with the count */
#define AGENT_CAPS 6 /* a uint32_t, the cell: a CAP per capability of it, then DONE */
#define AGENT_TREE \
    7 /* no payload: the compositor's tree (docs/m6.md 6), a TREE_HEADER, a NODE per */
      /* record, then DONE with the count; SYS_E_INVALID with no compositor, */
      /* SYS_E_FULL when three reads found the compositor writing it */
#define AGENT_HALT   8 /* no payload: the gateway answers DONE and the run ends */
#define AGENT_SPACES 9 /* no payload: a SPACE per space in the store, then DONE */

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

struct agent_load {
    char     name[SYS_BOOT_PATH_MAX]; /* the cell's name, its heap's too; NUL-terminated */
    uint32_t flags;                   /* SYS_CELL_CLIENT or 0 */
    uint32_t size;                    /* the image's bytes, which follow */
};

struct agent_exited {
    uint32_t cell;
    uint32_t fault; /* 1: a fault record ended it; code is SYS_EXIT_FAULTED */
    int64_t  code;  /* its exit code, or SYS_EXIT_STOPPED, SYS_EXIT_FAULTED */
    char     name[SYS_BOOT_PATH_MAX];
};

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

#endif /* CELL_AGENT_H */
