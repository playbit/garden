/* cell/source.h: the records on the Channel between the gateway and the
 * source cell (docs/source.md 6): an operation on the source graph, and
 * the source cell's answers. A request is a struct source_request in one
 * message, the same bytes the agent sent in AGENT_SOURCE (cell/agent.h),
 * which the gateway forwards having checked its size, its text's length
 * and that its kind is an operation's. The source cell checks every field: a field the request's
 * kind does not use is zero, a name is NUL-terminated with zeros after it, a flag is one the kind
 * takes, else SYS_E_INVALID and nothing runs. Both ends are ours; the gateway is the only cell that
 * holds the Channel.
 *
 * A text, a put's or a replace-all's, a commit's message or an import's files,
 * is in the gateway's transfer object (cell/init.h, INIT_TRANSFER_SIZE),
 * which also carries a PUSH's binary to init: its READ clone moves with
 * the gateway's first request, and the source cell reads it only while
 * it serves a request whose text is not zero, while the gateway waits.
 *
 * What the source cell answers is agent records, AGENT_SOURCE_OUT, _ERR,
 * _FILE and _BASE (cell/agent.h): the operation's output and its
 * diagnostics, through lang's sinks (lang/out.h), and an export's files.
 * It writes them into its reply object, of SOURCE_REPLY_SIZE, whose READ
 * clone moves with its first answer. When the next record does not fit it
 * sends PART with the bytes written and waits for the gateway's TAKEN
 * before it writes the object again; DONE ends the request with the last
 * bytes and the status. The gateway reads the object only between a PART
 * or a DONE and its own next message, and checks every record's header
 * before it copies the record to the port. */
#ifndef CELL_SOURCE_H
#define CELL_SOURCE_H

#include <stdint.h>

#include "cell/agent.h"
#include "cell/init.h"
#include "lang/mirror_format.h"

/* SYS_BOOT_PEER flags for the source owner. Zero selects the direct
 * byte link. This flag selects the private channel to the Garden AP. */
#define SOURCE_PEER_AP 1u

enum source_ap_op {
    AP_PUBLISH = 1,
    AP_FETCH,
    AP_RECORD,
    AP_READY,
    AP_GAP,
    AP_DROP,
    AP_FAILED,
    AP_IDLE
};

/* The operations (docs/source.md 6), a request's kind. The fields each
 * uses: session, where, name, other and the text, as below. */
#define SOURCE_OPEN     1 /* session; where: the ref */
#define SOURCE_SESSIONS 2 /* nothing */
#define SOURCE_ABORT    3 /* session */
#define SOURCE_PUT      4 /* session; name: the namespace; other: the entry after (AFTER); text */
#define SOURCE_REPLACE_ALL 5  /* session; name: the namespace; text */
#define SOURCE_DELETE      6  /* session; name */
#define SOURCE_MOVE        7  /* session; name; other: the new name */
#define SOURCE_PLACE       8  /* session; name; other: the entry after (AFTER) */
#define SOURCE_IMPORT      9  /* session; base (BASE); text: the files, each a struct source_file */
#define SOURCE_COMMIT      10 /* session; other: the author, at most 255 bytes; text: the message */
#define SOURCE_MERGE       11 /* where: the ref; other: where merged in; session (SESSION) */
#define SOURCE_CONFLICTS   12 /* session */
#define SOURCE_SHOW        13 /* where; name; columns, or 0 */
#define SOURCE_LIST        14 /* where; name: the namespace, empty for the root */
#define SOURCE_FIND        15 /* where; name */
#define SOURCE_CHECK       16 /* where */
#define SOURCE_HASH        17 /* where; name */
#define SOURCE_LOG         18 /* where */
#define SOURCE_DIFF        19 /* where; other: the second where */
#define SOURCE_EXPORT      20 /* where: AGENT_SOURCE_FILE per file, then AGENT_SOURCE_BASE */
#define SOURCE_APPS        21 /* where: the ref, whose head's app index is listed */
#define SOURCE_PUBLISH     22 /* where: source hash, enable serving its verified closure */
#define SOURCE_ADD         23 /* where: source hash, install locally or start a peer fetch */
#define SOURCE_STATUS      24 /* where: source hash, installed/published/fetch state */
#define SOURCE_DROP        25 /* where: source hash, remove pin and cancel pending fetch */
#define SOURCE_COLLECT     26 /* collect unreachable source cache objects */
#define SOURCE_PIN_TREE    27 /* where: installed hash; OUT logical name, FILE per namespace */
#define SOURCE_PREVIEW     28 /* where: verified local function name, empty on a cache miss */
#define SOURCE_INSTALLED   29 /* local installed pins: source hash and verified name per line */
#define SOURCE_BUILD       30 /* where, name: checked flat binary bytes on OUT */
#define SOURCE_BIND_BINARY 31 /* SDK: base = exact binary hash, other = compiled manifest hash */
#define SOURCE_SAVE_FILE   32 /* session, where: request ID, text: selected names then file bytes */
#define SOURCE_REBIND      33 /* session, where: request ID */
#define SOURCE_ABANDON     34 /* session, where: request ID */
#define SOURCE_USERS       35 /* session, where: file or digest, name: declaration or SHA-256 */
#define SOURCE_SAVES       36 /* session: list pending requests under the live grant */
#define SOURCE_SAVE_INTENT 37 /* prepare selection before the editor sends its own fs close */
#define SOURCE_BINDING     38 /* session, name: local FileRef, descriptor ID, digest and length */
#define SOURCE_KINDS       38

/* The other messages, outside the kinds: the gateway's answer to a PART,
 * a struct source_request with every other field zero; the source cell's
 * answers, a struct source_reply. */
#define SOURCE_TAKEN          99
#define SOURCE_PART           100
#define SOURCE_DONE           101
#define SOURCE_STATUS_CHANGED 102 /* one uint32_t: re-read sharing status after a change */

/* A request's flags. */
#define SOURCE_AFTER \
    0x1 /* PUT, PLACE: other names the entry after which; else at the end, or the top */
#define SOURCE_BASE    0x2  /* IMPORT: base holds the commit the files were exported from */
#define SOURCE_SESSION 0x4  /* MERGE: session names the merge session to make if it is not clean */
#define SOURCE_CHUNK   0x8  /* IMPORT: text is a source_import_chunk and its file bytes */
#define SOURCE_IF_ROOT 0x10 /* COMMIT: root in base, optional import ID in name */
#define SOURCE_BIND_INSTALLED 0x80 /* BIND_BINARY: where is the installed source hash */
#define SOURCE_AUTO_ID \
    0x40 /* IMPORT/COMMIT: generated mirror ID; public-only boot needs no FS receipt */
#define SOURCE_EXPORT_PUBLIC                                                                   \
    0x100                       /* PUBLISH: export reachable bytes to the public blob provider \
                                 */
#define SOURCE_EXPORT_TEXT 0x20 /* EXPORT: SDK build requests only the G source files */

/* SHOW's width, in columns: lang's (lang/ast.h, FMT_COLUMNS_MIN and _MAX),
 * from a page too narrow to read code on to one wider than a screen. */
#define SOURCE_COLUMNS_MIN 20
#define SOURCE_COLUMNS_MAX 400

/* A session's name, 1 to 64 bytes of a to z, 0 to 9 and '-' (lang/graph.h,
 * GRAPH_NAME_MAX), a ref's, the same in 1 to 58 (GRAPH_REF_MAX), or a
 * commit's 64 hexadecimal digits, and its NUL, rounded to 8. */
#define SOURCE_WORD_SIZE 72
/* A full name or a namespace's: at most 9 words of 64 bytes and 8 dots,
 * 584 bytes, which lang's names hold (lang/ast.h, NS_DEPTH_MAX and
 * NAME_MAX_BYTES), and its NUL, rounded to 8. */
#define SOURCE_NAME_SIZE 592
/* An import's or an export's path under the tree's root, "tests/clicker.g". */
#define SOURCE_PATH_MAX 1024
/* The source cell's reply object. A record in it, its header included,
 * is at most this, so a record is never split across two PARTs, and its
 * payload is within AGENT_RECORD_MAX, which garden reads. */
#define SOURCE_REPLY_SIZE AGENT_RECORD_MAX

struct source_request {
    uint32_t kind;    /* SOURCE_* */
    uint32_t flags;   /* The flags allowed for this request kind. */
    uint32_t text;    /* bytes of the text in the gateway's transfer object, 0 for none */
    uint32_t columns; /* SHOW: the width its text is laid out at, SOURCE_COLUMNS_MIN to */
                      /* _MAX, or 0 for the canonical form (docs/lang.md 2, "Reading") */
    uint8_t base[32]; /* IMPORT with BASE: a commit; COMMIT with IF_ROOT: the expected tree */
    char    session[SOURCE_WORD_SIZE]; /* a session's name */
    char    where[SOURCE_WORD_SIZE];   /* a session, a ref or a commit; MERGE: the ref */
    char    name[SOURCE_NAME_SIZE];    /* a full name, or a namespace's */
    char    other[SOURCE_NAME_SIZE];   /* the operation's second name, as the kind says */
};

/* The longest text in one AGENT_SOURCE record after its request. */
#define SOURCE_TEXT_MAX (AGENT_RECORD_MAX - sizeof(struct source_request))

/* A larger full-tree import sends consecutive pieces of the same file stream.
 * The digest names all its bytes. Offset zero starts a transfer. Only the
 * verified final piece imports into the session; an unfinished transfer is
 * replaceable and has made no graph change. */
struct source_import_chunk {
    uint32_t offset;
    uint32_t total;
    uint8_t  digest[32];
};
#define SOURCE_CONTINUE 4 /* DONE for a nonfinal import piece */
_Static_assert(sizeof(struct source_import_chunk) == 40, "import chunk header");

struct source_reply {
    uint32_t kind;  /* SOURCE_PART, SOURCE_DONE */
    uint32_t bytes; /* of records in the reply object, from its first byte */
    /* DONE: graph status (0–3), SOURCE_CONTINUE for another import piece,
     * or a negative error for a refused request. */
    int64_t status;
};

_Static_assert(sizeof(struct source_request) == 1376, "a source request is 1,376 bytes");
_Static_assert(sizeof(struct source_request) <= SYS_MSG_MAX, "a source request is one message");
_Static_assert(sizeof(struct source_reply) == 16, "a source reply is 16 bytes");
_Static_assert(SOURCE_TEXT_MAX <= INIT_TRANSFER_SIZE, "a text fits the gateway's transfer object");

#endif /* CELL_SOURCE_H */
