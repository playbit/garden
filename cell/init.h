/* cell/init.h: the records on the Channel between the gateway and init
 * (docs/source.md 8): what the gateway asks of the System's holder of
 * WRITE for the agent, and init's answers. A request is a struct
 * init_request in one message; a START's image is the message's one
 * capability, a Memory object with READ, which init drops once the cell
 * runs. Every request but HALT gets one struct init_reply; a HALT ends the
 * run. Both ends are ours; init checks every field. */
#ifndef CELL_INIT_H
#define CELL_INIT_H

#include <stdint.h>

#include "cell/sys.h"

#define INIT_START 1 /* CELL_START of the image under name, a client of the compositor */
                     /* with SYS_CELL_CLIENT, an owner under a replicator, as at boot */
#define INIT_STOP 2  /* CELL_STOP of cell, unless it is the compositor, the gateway or */
                     /* the replicator: SYS_E_INVALID */
#define INIT_HALT 3  /* HALT: the run ends */

struct init_request {
    uint32_t kind;                    /* INIT_* */
    uint32_t flags;                   /* START: SYS_CELL_CLIENT or 0 */
    uint64_t cell;                    /* STOP: the cell's index */
    uint64_t size;                    /* START: the image's bytes */
    char     name[SYS_BOOT_PATH_MAX]; /* START: the cell's name, NUL-terminated */
};

struct init_reply {
    uint32_t kind; /* the request's */
    uint32_t reserved;
    int64_t  result; /* the op's result: START the cell's index, or SYS_E_* */
};

_Static_assert(sizeof(struct init_request) == 256, "a request to init is 256 bytes");
_Static_assert(sizeof(struct init_reply) == 16, "init's reply is 16 bytes");

#endif /* CELL_INIT_H */
