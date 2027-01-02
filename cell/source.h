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
#define SOURCE_OPEN 1 /* session; where: the ref */
#define SOURCE_SESSIONS \
    2                  /* list all, or session: ref, base, tree and merge parent (zero for none) */
#define SOURCE_ABORT 3 /* session */
#define SOURCE_PUT   4 /* session; name: the namespace; other: the entry after (AFTER); text */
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
#define SOURCE_HASH        17 /* where; name, empty for the tree root */
#define SOURCE_LOG         18 /* where, optionally HEAD */
#define SOURCE_DIFF        19 /* where; other: the second where; IF_SESSION: session vs its base */
#define SOURCE_EXPORT      20 /* where: AGENT_SOURCE_FILE per file, then AGENT_SOURCE_BASE */
#define SOURCE_PUBLISH     22 /* where: source hash, enable serving its verified closure */
#define SOURCE_ADD         23 /* where: source hash, install locally or start a peer fetch */
#define SOURCE_STATUS      24 /* where: source hash, installed/published/fetch state */
#define SOURCE_DROP        25 /* where: source hash, remove pin and cancel pending fetch */
#define SOURCE_COLLECT     26 /* collect unreachable source cache objects */
#define SOURCE_PIN_TREE \
    27 /* where: installed or on-demand hash; OUT logical name, FILE per namespace */
#define SOURCE_PREVIEW   28 /* where: verified local function name, empty on a cache miss */
#define SOURCE_INSTALLED 29 /* installed programs only, hash and name or <unavailable> */
#define SOURCE_BUILD     30 /* where, name: checked flat binary bytes on OUT */
#define SOURCE_BLOB_PUT                                                       \
    31 /* text: a source_blob_part and its bytes; the blob's base58 id on OUT \
        */
#define SOURCE_BLOB_READ                                                                         \
    32 /* where: a base58 ID; socket text: u64 offset. The broker appends its u64 client number. \
        */
#define SOURCE_ON_DEMAND    33 /* where: source hash, prepare to run with first-touch assets */
#define SOURCE_EXPORT_RANGE 34 /* where: base58 public blob ID; OUT retained range ID */
#define SOURCE_DERIVE       35 /* name, base: SHA256 of the selected file frames, text (CHUNK) */
#define SOURCE_REVIEW       36 /* base: SHA256 of the text, text (CHUNK): a source_review */
#define SOURCE_KINDS        36
/* DERIVE with LINK installs nothing. Its last PART or DONE has one OUT, the
 * linked binary's hash, as BUILD with LINK returns, which the START of the
 * same gateway turn runs. Once the files are checked, a PART of its own has an
 * OUT before that: a struct source_unformatted, then size bytes of paths, a
 * line each. They are G files whose bytes are not what `lang fmt` writes.
 * With BINARY it says the same, and then the program's bytes in place of the
 * hash, as BUILD without LINK does. Nothing is installed, and nothing starts.
 * A program with artwork, with other programs of its own or for one Bedrock is
 * refused, since its bytes alone do not run or do not say what they need.
 *
 * DERIVE with FORMAT builds and installs nothing either. Its name is the path of
 * one of the G files, and OUT has what `lang fmt` writes for it. As there, all
 * of them have to parse, and a name of nothing stays as it is written. */
struct source_unformatted {
    uint32_t count; /* every such file, also those that size has no room for */
    uint32_t size;
};
/* A test's result keeps them beside the program's name and output, and Home
 * gets that from another cell in one message (SYS_MSG_MAX). */
#define SOURCE_UNFORMATTED_MAX 512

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
/* IMPORT: base holds the exported commit. SHOW/LIST/OPEN: base is a pinned
 * function, constant or namespace hash. Read its closure without a ref, or seed
 * a fresh session on an unborn ref. SHOW with empty name requires a definition
 * pin and prefixes the entry's definition with its qualified name. */
#define SOURCE_BASE    0x2
#define SOURCE_SESSION 0x4 /* MERGE: session names the merge session to make if it is not clean */
#define SOURCE_CHUNK   0x8 /* IMPORT, DERIVE, REVIEW: text is a source_import_chunk and its bytes */
#define SOURCE_IF_ROOT 0x10 /* COMMIT, EXPORT, SHOW, BUILD: require the root in base */
/* SHOW: return the namespace's own editable G text, including comments.
 * Empty name selects the root. Child namespaces have their own text. */
#define SOURCE_NAMESPACE 0x80
/* SHOW: only the editable definition. PUT with IF_SESSION: replace just
 * the existing definition identified by its full name. */
#define SOURCE_DEFINITION 0x10000
/* ON_DEMAND: first forget the versions of the same full name that are kept only
 * to run on demand. For a program of which Home uses just the last. */
#define SOURCE_ONE_VERSION 0x20000
#define SOURCE_FORMAT      0x40000 /* DERIVE: one file in the standard layout */
#define SOURCE_TREE        0x4000  /* SHOW with NAMESPACE: read the exact tree in base */
#define SOURCE_HEAD        0x8000  /* LOG: only the first commit hash, empty if none */
#define SOURCE_REFS        0x2000  /* FIND: include places that refer to each match */
#define SOURCE_RESUME      0x1000  /* OPEN: resume a draft, following its ref only if clean */
/* SHOW, LIST, PUT, REPLACE_ALL, IMPORT, CHECK, HASH, DIFF, COMMIT, ABORT, BUILD with LINK: require
 * an ordinary draft on ref where with base = SHA-256(base commit || working tree), each 32 bytes,
 * zero for an unborn base. Reads use that session. A mismatch returns SOURCE_CHANGED. */
#define SOURCE_IF_SESSION 0x40
/* PUBLISH: export reachable bytes to the public blob provider. */
#define SOURCE_EXPORT_PUBLIC 0x100
#define SOURCE_BUILD_PINNED \
    0x200 /* BUILD: checked installed or on-demand closure at the source hash in where */
/* HASH with BUILD_PINNED checks the retained entry at where. Name must
 * identify its single, non-generic parameter declaration. Return the code
 * hash and that declaration's source hash as two hex words. */
/* BUILD with BUILD_PINNED derives the entry name from the closure. Leave name empty.
 * RUNTIME builds sys.runtime at where and returns its hex digest on OUT.
 * LINK returns the executable's 32-byte digest on OUT for START. A named
 * program may select a runtime digest in other. Empty uses the active SDK. */
#define SOURCE_RUNTIME     0x400
#define SOURCE_LINK        0x800
#define SOURCE_BINARY      0x80000 /* DERIVE: the program's bytes, to run on another machine */
#define SOURCE_EXPORT_TEXT 0x20    /* EXPORT: for a build, so a tree past the import limit too */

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
    uint8_t base[32]; /* BASE: exported commit; IF_ROOT: tree; IF_SESSION: draft digest */
    char    session[SOURCE_WORD_SIZE]; /* a session's name */
    char    where[SOURCE_WORD_SIZE];   /* a session, a ref or a commit; MERGE: the ref */
    char    name[SOURCE_NAME_SIZE];    /* a full name, or a namespace's */
    char    other[SOURCE_NAME_SIZE];   /* the operation's second name, as the kind says */
};

/* The longest text in one AGENT_SOURCE record after its request. */
#define SOURCE_TEXT_MAX (AGENT_RECORD_MAX - sizeof(struct source_request))

/* A larger full-tree import sends consecutive pieces of the same byte
 * stream. The digest names all its bytes. Offset zero starts a transfer.
 * Only the verified final piece imports into the session; an unfinished
 * transfer is replaceable and has changed nothing. */
struct source_import_chunk {
    uint32_t offset;
    uint32_t total;
    uint8_t  digest[32];
};
#define SOURCE_CONTINUE 4 /* DONE for a nonfinal piece of an import or a blob put */
#define SOURCE_CHANGED  5 /* the guarded session changed before this operation */
#define SOURCE_UNLIKE   6 /* REVIEW: compare these files whole */
_Static_assert(sizeof(struct source_import_chunk) == 40, "import chunk header");

/* REVIEW compares two revisions of one selection with the one they share
 * and holds nothing afterwards. The text is this header, each set's
 * source_file frames as DERIVE takes them and the picks, 32-byte keys of
 * the conflicts that take the source's side. A selected file other than
 * G names its path alone: its bytes are the caller's to compare. After the
 * base's set, a file with the bytes that the base has by that path can leave
 * them out. Its len is then SOURCE_ABSENT.
 *
 * OUT is the items, about the candidate supplied or the one planned here.
 * A plan's changed files come among them, in path order.
 * A plan is read with every side's assets, and the caller merges those. So
 * review the plan itself, as the candidate it becomes, before trusting it.
 * DONE: 0, 1 when the candidate does not check and ERR says why, 2 when
 * a side names what is not here, SOURCE_UNLIKE when these files cannot be
 * compared by definition, or their base cannot be read any more, and a
 * caller compares them whole. */
enum { SOURCE_REVIEW_BASE, SOURCE_REVIEW_TARGET, SOURCE_REVIEW_SOURCE, SOURCE_REVIEW_CANDIDATE };
struct source_review {
    uint32_t sets[4]; /* bytes of each set, zero for no candidate */
    uint32_t picks;
    uint32_t reserved;
};
/* A G file or bindings where a plan differs from the target. Its candidate
 * piece is the whole file, or absent when the plan deletes it. */
#define SOURCE_REVIEW_FILE 0
/* A function of the candidate that a window can run. Its argument is
 * std.start.Grants. Only DONE 0 says that the candidate checks. */
#define SOURCE_REVIEW_PROGRAM 8
/* A project constant that is not written the same in all four revisions or
 * does not come to the same value. WRITTEN has its text, but for a side
 * that writes what the candidate does. VALUE comes next and has what it is
 * worth on each side that has it, empty where it does not check. Neither
 * has a key, since they ask nothing. */
#define SOURCE_REVIEW_WRITTEN 9
#define SOURCE_REVIEW_VALUE   10
/* The other kinds are lang/edit_review.h's, which says what each means and what
 * the pieces hold. The name, then the present pieces, then zeros to 8. */
#define SOURCE_ABSENT UINT32_MAX
struct source_review_item {
    uint32_t bytes; /* this header and what follows it */
    uint32_t kind;
    uint32_t header; /* the name is a file's, and this is a comment of its own */
    uint32_t name;
    uint32_t pieces[4]; /* base, target, source, candidate */
    uint8_t  key[32];
    uint8_t  holds[32];
};
_Static_assert(sizeof(struct source_review) == 24, "a review's header");
_Static_assert(sizeof(struct source_review_item) == 96, "a review item's header");

/* A blob put is its bytes in order, each request a piece: where the piece's
 * bytes go, how long the blob is and a number the sender picks for this
 * put and repeats in each piece, then the bytes. Offset zero starts a
 * put, and a blob of no bytes is one piece with none. The piece that
 * reaches total seals the blob and answers its id, which the sender checks
 * against its own hash of what it sent. One put runs at a time: SYS_E_BUSY
 * while another has the file system's draft, or when a piece is out of
 * place or its put lost the draft to another. */
struct source_blob_part {
    uint64_t offset;
    uint64_t total;
    uint64_t put;
};
_Static_assert(sizeof(struct source_blob_part) == 24, "blob part header");
/* The most bytes one BLOB_READ answers: one range of the filesystem's
 * (apps/fs_wire.h, FS_WINDOW). A reader asks on from where the last
 * answer ended until one is shorter than this, so it takes a blob at its
 * own pace. The gateway streams each record in pieces and waits for
 * room when the agent port fills. */
#define SOURCE_BLOB_RANGE   (UINT64_C(2) << 20)
#define SOURCE_BLOB_READERS 32 /* one ongoing read per agent-port client */

struct source_reply {
    uint32_t kind;  /* SOURCE_PART, SOURCE_DONE */
    uint32_t bytes; /* of records in the reply object, from its first byte */
    /* DONE: graph status (0–3), SOURCE_CHANGED, SOURCE_UNLIKE, SOURCE_CONTINUE for another piece,
     * or a negative error for a refused request. */
    int64_t status;
};

_Static_assert(sizeof(struct source_request) == 1376, "a source request is 1,376 bytes");
_Static_assert(sizeof(struct source_request) <= SYS_MSG_MAX, "a source request is one message");
_Static_assert(sizeof(struct source_reply) == 16, "a source reply is 16 bytes");
_Static_assert(SOURCE_TEXT_MAX <= INIT_TRANSFER_SIZE, "a text fits the gateway's transfer object");

#endif /* CELL_SOURCE_H */
