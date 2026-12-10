/* lang/hash.h: the two hashes of a definition (lang/hash.c; docs/lang.md 2,
 * "The two hashes"): the text hash over its full form and the code hash
 * over what the emitted code depends on, both SHA-256. Like the passes
 * before it, the hasher is one struct that its caller places after the
 * checker (lang/run.c). */
#ifndef LANG_HASH_H
#define LANG_HASH_H

#include "lang/check.h"
#include "lib/sha256.h"

/* What is hashed for a code hash is a graph: a node per type, constant,
 * global and persistent root, numbered as its definition, and one per
 * function instance after them, followed by structural boot type nodes. HASH_BYTES_MAX holds every
 * node's body. A body writes nodes without their names: the bodies of all of src/ were a sixth of
 * its full forms (622,815 bytes for 3,886,645 in 2026-12), so the unit's text leaves room for an
 * instance of a generic function, a body of its own. HASH_UNIT_MAX bounds the definitions of one
 * cycle, whose hashing takes that many rounds over that many members. */
#define HASH_NODES_MAX (DEFS_MAX + GNODES_MAX + TYPES_MAX)
#define HASH_BYTES_MAX SRC_MAX
#define HASH_EDGES_MAX (1u << 19)
#define HASH_UNIT_MAX  256u

struct hnode {
    uint32_t off; /* its body in hasher.bytes */
    uint32_t len;
    uint32_t edge_first; /* its references, in the order written */
    uint32_t edge_count;
    uint32_t index;  /* the component search: 0 before it is visited */
    uint32_t low;    /* the lowest index it reaches on the stack */
    uint32_t cursor; /* the next reference to follow */
    uint32_t unit;   /* the number of its component, from 1; 0 before it is hashed */
    uint32_t member; /* its number among its unit's members */
    uint8_t  queued; /* its body is written, or waits to be */
    uint8_t  on_stack;
    uint8_t  contextual; /* reaches persistence or program spawn, whose naming is observable */
    uint8_t  hash[SHA256_SIZE]; /* its code hash, once its component is hashed */
};

struct hedge {
    uint32_t off; /* where in hasher.bytes the reference stands */
    uint32_t to;  /* the node referred to */
};

/* Visit a resolved graph's strongly connected components dependency first.
 * The caller supplies zeroed traversal fields and one path/stack slot per node. */
typedef int (*hash_component_fn)(void* arg, uint32_t* members, uint32_t count, uint32_t unit);
int hash_components(
    struct hnode*       nodes,
    const struct hedge* edges,
    uint32_t*           path,
    uint32_t*           stack,
    uint32_t            root,
    hash_component_fn   visit,
    void*               arg);

struct hasher {
    struct checker* ck;
    uint32_t        def;   /* the function whose instance is being written, for its variables */
    uint32_t        scrut; /* the enum the match being written is on, for its arms' variants */
    uint32_t        len;   /* of bytes */
    int             overflow;
    uint32_t        boot_ready;  /* initialized prefix of the boot type nodes */
    int             boot_fields; /* encode a structural child type as a graph edge */
    struct hnode*   writing;     /* body that owns an expression, including its block arguments */
    uint32_t        edge_count;
    uint32_t        work_head;
    uint32_t        work_tail;
    struct hnode    nodes[HASH_NODES_MAX];
    struct hedge    edges[HASH_EDGES_MAX];
    uint32_t        work[HASH_NODES_MAX];  /* nodes whose bodies wait to be written */
    uint32_t        path[HASH_NODES_MAX];  /* the component search: the nodes being followed */
    uint32_t        stack[HASH_NODES_MAX]; /* and those not yet in a component */
    uint8_t         round[HASH_UNIT_MAX][SHA256_SIZE]; /* a unit's members' h of this round */
    uint8_t         next[HASH_UNIT_MAX][SHA256_SIZE];  /* and of the next */
    uint8_t         bytes[HASH_BYTES_MAX];
};

enum { HASH_OK, HASH_NONE, HASH_FAILED };

/* The text hash of the definition whose node is def: SHA-256 over 0x01 and
 * its full form, which is left in u->out. Needs the definition resolved. */
void hash_text(struct unit* u, uint32_t def, uint8_t out[SHA256_SIZE]);

/* The code hash of definition d, which the checker passed with what it
 * reaches. HASH_NONE for a function with type variables or block
 * parameters, a template whose instances have code hashes and which has
 * none of its own, and for a declaration; HASH_FAILED, said, past a limit. */
int hash_code(struct hasher* h, struct checker* ck, uint32_t d, uint8_t out[SHA256_SIZE]);

/* Digest of the boot message shape, including nested program and channel types. */
int hash_boot_type(struct hasher* h, struct checker* ck, uint32_t t, uint8_t out[SHA256_SIZE]);

/* lang hash: one line on out, the text hash, the code hash or "-", and the
 * name. Returns 0, or UINT32_MAX, said, past a limit. */
uint32_t hash_print(
    struct hasher*  h,
    struct checker* ck,
    uint32_t        d,
    const char*     name,
    const uint8_t*  source,
    struct out*     out);

#endif
