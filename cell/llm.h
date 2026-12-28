/* cell/llm.h: what init gives the llm cell (docs/llm_plan.md, sys.llm.Grant)
 * on its boot Channel, once, at its start. Programs talk to the cell with
 * the records of src/std/llm.g. */
#ifndef GARDEN_LLM_H
#define GARDEN_LLM_H
#include "cell/sys.h"

/* Opens: RECV on the Channel that programs open conversations on. Init
 * keeps SEND and gives each Home a clone. Gputx and gpurx: its Channel to
 * the gpu cell as a GPU client, of depth 0, as a compositor's (docs/m7.md
 * 4), as a clone with SEND and one with RECV. The model is a blob constant
 * of the cell's (sys.llm.MODEL), which init grants at its start as any
 * program's and the cell maps at its first read. */
struct llm_grant {
    struct sys_cap_slot opens;
    struct sys_cap_slot gputx, gpurx;
};

/* Conversations waiting for the cell to take them. A program that opens
 * one more waits. */
#define LLM_OPENS_DEPTH 4u

_Static_assert(sizeof(struct llm_grant) == 48, "sys.llm.Grant");
#endif
