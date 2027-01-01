/* Init and its checked source role share one build at a time. The job
 * endpoint is private. A per-request reply endpoint retires on timeout.
 * The source cell answers a request there with a struct build_result or
 * a struct build_error_reply. A result carries the Memory that the
 * compiler wrote the binary in, with READ. Init reads it only while
 * nothing can write it, which SYS_MAP_FROZEN checks, and keeps a copy. */
#ifndef CELL_BUILD_CACHE_H
#define CELL_BUILD_CACHE_H
#include "cell/build.h"
#include "cell/init.h"
#include "cell/sys.h"
#include "lib/sha256.h"

/* What a build's bytes depend on besides the program: the Source binary,
 * which checks it and holds the target, the bootstrap page and the ordered
 * objects, and the compiler. */
static inline void build_toolchain(
    const uint8_t source[32], const uint8_t compiler[32], uint8_t id[32]) {
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, "garden-g2-v3", 12);
    sha256_update(&h, source, 32);
    sha256_update(&h, compiler, 32);
    sha256_final(&h, id);
}

/* Source's explicit builds on the private channel. The reply end is the
 * first capability. EXPORT_RUNTIME brings its Memory as the second.
 * EXPORT_PROGRAM returns verified bytes.
 * EXPORT_HASH and EXPORT_LINK return just their digest for START. Only
 * EXPORT_LINK needs verified runtime addresses on a miss. */
enum export_kind { EXPORT_PROGRAM, EXPORT_RUNTIME, EXPORT_LINK, EXPORT_HASH };
struct build_export {
    uint32_t kind, size;
    uint8_t  program[32], runtime[32];
};
struct build_link {
    uint64_t address[3];
};
/* On the same channel, an empty message asks init to start the approved
 * compiler. It carries the compiler's Job, the request with READ and a
 * reply writer, then the end to answer on. The answer is an int64_t status,
 * with the Cell if it is 0. The holder ends the compiler by dropping it. */
#define BUILD_JOB_CAPS 3

static inline void link_toolchain(
    const uint8_t toolchain[32], const uint8_t runtime[32], uint8_t id[32]) {
    struct sha256 h;
    sha256_init(&h);
    sha256_update(&h, "garden-link-v1", 14);
    sha256_update(&h, toolchain, 32);
    sha256_update(&h, runtime, 32);
    sha256_final(&h, id);
}

struct build_identity {
    uint8_t program[32], toolchain[32];
};
/* On the same private endpoint a 32-byte source hash asks for the checked
 * root of that exact closure. The reply is a build_root or an int64_t error. */
struct build_root {
    uint8_t  code[32];
    uint32_t offline; /* 1 for the G startup record, 0 for the C writer */
};
/* A caller-selected entry. Both are bound source identities. The
 * private reply carries the sys_program_key or a negative status. */
struct build_choice {
    uint8_t source[32], declaration[32];
};
/* On Home's preparation Channel a build_choice alone opens its program. One
 * with an op holds what it can start for good (docs/store.md, "Saved
 * programs"), or asks after that hold and builds nothing. */
struct build_hold {
    struct build_choice choice;
    uint32_t            op, zero;
};
#define BUILD_HOLD            1u  /* 0 once the hold is complete and on disk */
#define BUILD_HOLD_STATUS     2u  /* 1 for a complete hold, 0 for none */
#define BUILD_RECEIPT_SECONDS 90u /* local filesystem verification during an install */
#define BUILD_REQUEST_NS      ((BUILD_SECONDS + 30) * UINT64_C(1000000000))
struct build_request {
    struct build_identity identity;
    uint8_t               source[32]; /* restrict lookup to this checked closure */
    uint64_t              deadline;   /* absolute SYS_OP_CLOCK nanoseconds from init */
};

/* Counted edges follow the fixed header in the cache. Only these bytes,
 * up to the count, enter its authenticator. */
#define BUILD_EDGES_MAX 64
enum build_edge_kind { BUILD_CODE = 1, BUILD_CONTENT };
struct build_edge {
    uint8_t kind, hash[32];
};
struct build_metadata {
    uint32_t version, size, count;
    uint8_t  binary[32], bedrock[32];
};
struct build_error_reply {
    int64_t status;
    char    diagnostic[INIT_DIAGNOSTIC_MAX];
};
struct build_result {
    struct build_identity identity;
    struct build_metadata meta;
    struct build_edge     edges[BUILD_EDGES_MAX];
};
_Static_assert(sizeof(struct build_root) == 36, "checked source root reply");
_Static_assert(sizeof(struct build_export) == 72, "private cache lookup");
_Static_assert(sizeof(struct build_link) == 24, "link addresses distinct from a hash or status");
_Static_assert(sizeof(struct build_metadata) == 76, "cache metadata layout");
_Static_assert(sizeof(struct build_edge) == 33, "typed cache edge");
_Static_assert(sizeof(struct build_result) <= SYS_MSG_MAX, "one private build reply");
#endif
