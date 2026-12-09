/* cell/llm.h: the llm cell's records (docs/llm_plan.md), on a client's
 * Channel to the llm cell, Home's, one record a message, little-endian.
 *
 * A client asks with ASK, then the conversation's messages as TEXT, then
 * GO. The answer comes back as PIECEs, its text as the model writes it,
 * and one DONE. A client names an ask by an id of its choice, which the
 * answer carries. The llm cell runs the ask on its engine (src/sys/llm.g),
 * one ask at a time. */
#ifndef GARDEN_LLM_H
#define GARDEN_LLM_H
#include <stdint.h>

#include "cell/sys.h"

#define LLM_MAGIC 0x314d4c47u /* "GLM1" */

#define LLM_ASK   1u
#define LLM_TEXT  2u
#define LLM_GO    3u
#define LLM_PIECE 4u
#define LLM_DONE  5u

#define LLM_SYSTEM    1u
#define LLM_USER      2u
#define LLM_ASSISTANT 3u

#define LLM_STOP   0u /* DONE: the model ended its answer */
#define LLM_LENGTH 1u /* DONE: the answer reached max_tokens or the context */
#define LLM_FAILED 2u /* DONE: the ask was refused or the engine failed; its text says why */
#define LLM_BUSY   3u /* DONE: the client has LLM_ASKS_MAX asks out already */

/* size: the bytes after the header, at most LLM_RECORD_MAX - 16 */
struct llm_header {
    uint32_t magic, kind, id, size;
};
/* ASK: max_tokens, 1 to LLM_TOKENS_MAX */
struct llm_ask {
    uint32_t max_tokens, reserved;
};
/* TEXT: a piece of one message of the conversation, its bytes after it. A
 * message is a TEXT with LLM_TEXT_FIRST and the TEXTs after it without. */
struct llm_text {
    uint32_t role, flags;
};
#define LLM_TEXT_FIRST 1u
/* DONE: then, with LLM_FAILED, why, in a line */
struct llm_done {
    uint32_t status, prompt_tokens, tokens, reserved;
    uint64_t prompt_us, answer_us;
};
/* PIECE and GO have no struct: a PIECE's bytes are text, which may end in
 * the middle of a character whose rest comes with the next; a GO has none. */

/* What init gives the llm cell on its boot Channel (src/sys/llm.g, Grant),
 * each end of a Channel as a clone with SEND and one with RECV, in the
 * slots of the grant's kind, the others empty: its Channel to the gpu cell
 * as a GPU client, of depth 0, as a compositor's (docs/m7.md 4; gputx,
 * gpurx); the Channel on which it asks init for its model (asktx, askrx);
 * then, with home=, a client's Channel (tx, rx). A later CLIENT replaces
 * the client, as after Home's restart. */
struct llm_grant {
    int64_t             kind;
    struct sys_cap_slot tx, rx;
    struct sys_cap_slot gputx, gpurx;
    struct sys_cap_slot asktx, askrx;
};
#define LLM_GRANT_CLIENT 1
#define LLM_GRANT_GPU    2
#define LLM_GRANT_MODEL  3

/* On the MODEL Channel the cell asks with the Blob ID of its model, which
 * its source names; init answers the first ask with a session of that
 * blob alone, read-only and map-only, as fspayload= gives fsclient= one:
 * a std.fs.Session (src/std/fs.g), both slots empty when there is none
 * to give. Init then closes the Channel. A cell that gets no session, or
 * cannot load the model, ends. */
struct llm_model_ask {
    uint8_t blob[32];
};
struct llm_model {
    struct sys_cap_slot tx, rx;
    uint64_t            busy;
};

#define LLM_RECORD_MAX 4000u /* SYS_MSG_MAX: a record is one message on a client's Channel */
/* A conversation's text in all: q4's context of 8,192 tokens at 32 bytes a token. */
#define LLM_CONVERSATION_MAX 0x40000u
#define LLM_MESSAGES_MAX     64u
/* Asks a client may have out, each conversation held in the cell until
 * the engine has answered it: 4 times LLM_CONVERSATION_MAX. */
#define LLM_ASKS_MAX   4u
#define LLM_TOKENS_MAX 8192u /* an ask's max_tokens at most */

_Static_assert(sizeof(struct llm_header) == 16, "GLM1 header");
_Static_assert(sizeof(struct llm_ask) == 8, "GLM1 ask");
_Static_assert(sizeof(struct llm_text) == 8, "GLM1 text");
_Static_assert(sizeof(struct llm_done) == 32, "GLM1 done");
_Static_assert(sizeof(struct llm_grant) == 104, "sys.llm.Grant");
_Static_assert(sizeof(struct llm_model) == 40, "std.fs.Session");
#endif
