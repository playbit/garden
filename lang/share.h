/* One ordered source transfer. Codec v2 is specified in docs/source-pack.md. */
#ifndef LANG_SHARE_H
#define LANG_SHARE_H
#include "lang/graph.h"

/* A desktop including the services reaches over 10,000 objects and
 * nearly 4 MiB. Leave room to grow within one v2 WANT and one KV value. */
#define SHARE_OBJECTS 16384u
#define SHARE_BYTES   (8u << 20)
#define SHARE_BATCH   32u
#define SHARE_FRAME   4096u
#define SHARE_HEADER  10u

struct share_entry {
    uint8_t  hash[32];
    uint32_t size;
};
#define SHARE_PINS_MAX 16u

/* A public blob's Blob ID: SHA-256 of its zero-time v1 or v2 descriptor. */

struct share_asset {
    uint8_t id[32];
};
/* The distinct blobs a closure's blob constants name, in bytewise order. */
struct share_assets {
    struct share_asset entries[BLOBS_MAX];
    uint32_t           count;
};
struct share_inventory {
    struct share_assets assets;
    struct share_entry* entries;
    uint32_t            count, bytes, max_group;
};

/* Objects in the order of their hashes, for a graph with no store. */
struct share_table {
    uint32_t count;
    struct {
        uint8_t  hash[32];
        uint32_t at, size; /* the object's bytes, from the table's start */
    } entries[];
};

/* Lookup and walk require the caller's graph readers. Lookup returns the
 * encoded size, zero on a miss, or -1 for corrupt data. Walk leaves the
 * verified private tree in g->u. Its inventory borrows g->walk until the
 * next graph operation. Only a missing object warrants a fetch. */
int share_lookup(struct graph* g, const uint8_t hash[32], const uint8_t** bytes);
/* Read the union of the closures of count consecutive 32-byte roots. This neither checks the
 * program nor verifies bindings. The caller must check both before using the code. */
enum share_result share_source(
    struct graph* g, const uint8_t* roots, uint32_t count, struct share_inventory* inv);
/* As above, loading the union into the compiler model for resolution.
 * The caller must verify the bindings before using any definition. */
enum share_result share_bind(
    struct graph* g, const uint8_t* roots, uint32_t count, struct share_inventory* inv);
/* Verify a function, constant or flat namespace. Only a function sets the
 * checker's program root. Only a namespace has an empty name. */
enum share_result share_snapshot(
    struct graph* g, const uint8_t root[32], struct share_inventory* inv, char name[DEF_STR_MAX]);
/* As above, requiring a program. */
enum share_result share_walk(
    struct graph* g, const uint8_t root[32], struct share_inventory* inv, char name[DEF_STR_MAX]);
/* The closure of count definitions, at most three, by their full names in the
 * stored tree at root, read as graph_tree_read(g, root, 0) reads the whole
 * tree: 0, or the status said. Every definition read is the one the tree
 * has under its name. A tree of text-only definitions is read whole. */
int share_named(
    struct graph*           g,
    const uint8_t           root[32],
    const char* const*      names,
    uint32_t                count,
    struct share_inventory* inv);
struct share_roots {
    uint8_t  id[SHARE_PINS_MAX][32];
    uint8_t  flags[SHARE_PINS_MAX];
    uint32_t count;
};
int               share_roots(struct graph* g, struct share_roots* roots);
int               share_pinned(struct graph* g, const uint8_t root[32], enum share_pin flag);
enum share_result share_pin(
    struct graph* g, const uint8_t root[32], enum share_pin flag, struct share_inventory* work);

/* Forget the other versions of root's name that are kept only to run on demand, and
 * give them in dropped. One that is also published stays pinned for that. */
int share_drop_versions(struct graph* g, const uint8_t root[32], struct share_roots* dropped);

/* For a pinned run in the open readers. A miss requires a full check. */
int share_run_assets(struct graph* g, const uint8_t root[32], struct share_assets* assets);
int share_restore_runs(struct graph* g, struct share_inventory* inv);
int share_list_installed(struct graph* g);
int share_collect(struct graph* g, struct share_inventory* work, uint32_t* removed);
int share_pending(struct graph* g, const struct share_inventory* inv);
int share_pending_root(struct graph* g, const uint8_t root[32]);
int share_cache(struct graph* g, const uint8_t hash[32], const uint8_t* bytes, uint32_t size);

enum share_type {
    SHARE_GET = 1,
    SHARE_OFFER,
    SHARE_WANT,
    SHARE_PACK,
    SHARE_END,
    SHARE_REFUSED,
    SHARE_ASSETS
};
typedef int (*share_send)(void* arg, const uint8_t* frame, uint32_t size);
/* The embedder replaces a buffer on request, keeping it until the
 * corresponding offer or fetch ends. Each direction can be active. */
enum share_buffer { SHARE_OUTGOING, SHARE_INCOMING, SHARE_RECORD };
struct share_peer {
    struct graph* g;
    share_send    send;
    void* (*reserve)(void* arg, enum share_buffer which, uint32_t size);
    void*                  arg;
    struct share_inventory offer, receive;
    uint64_t               offering, fetching;
    int                    on_demand; /* selected locally for this fetch */
    uint32_t               total, next, used, objects, bytes;
    uint8_t                root[32], missing[(SHARE_OBJECTS + 7) / 8];
    uint8_t*               object;
};
/* A nonzero conversation id is fresh at each request. A retry discards all
 * partial wire state. Accepted objects are in the local store. */
int share_install_received(struct share_peer* p);
int share_drop(struct share_peer* p, const uint8_t root[32]);
int share_fetch(struct share_peer* p, uint64_t id, const uint8_t root[32]);
/* Accepted receive frames advance this fetch. Serving a request or ignoring
 * a stale conversation is handled without advancing it. */
enum share_frame_result { SHARE_INVALID, SHARE_HANDLED, SHARE_RECEIVED };
enum share_frame_result share_frame(struct share_peer* p, const uint8_t* frame, uint32_t size);
/* Byte link only. 0xc0 delimits a length-prefixed, escaped frame. */
#define SHARE_WIRE_MAX (2u + 2u * (2u + SHARE_FRAME))
struct share_stream {
    uint8_t  bytes[2 + SHARE_FRAME];
    uint32_t used;
    int      started, escape, bad;
};
uint32_t share_encode(const uint8_t* frame, uint32_t size, uint8_t wire[SHARE_WIRE_MAX]);
void     share_feed(
    struct share_stream* s, const uint8_t* bytes, uint32_t len, share_send frame, void* arg);
#endif
