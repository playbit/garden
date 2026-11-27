/* lib/schema.h: a persistent root's schema, the shape of its type kept
 * with its value (docs/lang.md 3, "A type that changed"; docs/store.md, "A
 * persistent root's schema"): the bytes, their parse with C's layout of
 * the type, and the one walk over two schemas that reads a value of one
 * as the other. The compiler writes a root's schema (lang/croot.c) and
 * holds the layout here to the C compiler's; the runtime it emits parses
 * an entry's at a start and converts the entry's value into the program's
 * shape, and the program's into the shape a commit writes. Freestanding,
 * no I/O, no allocation: the caller owns every struct schema. Tier A. */
#ifndef LIB_SCHEMA_H
#define LIB_SCHEMA_H

#include <stdint.h>

/* A schema is at most SCHEMA_BYTES_MAX bytes, so at most as many nodes,
 * every node being one byte at least, and at most SCHEMA_DEPTH_MAX nodes
 * deep; a name is 1 to 255 bytes. */
#define SCHEMA_BYTES_MAX 4096u
#define SCHEMA_NODES_MAX 4096u
#define SCHEMA_DEPTH_MAX 64u
#define SCHEMA_WHY_MAX   256u /* a line that says what differs, NUL included */

/* A node's kind byte (docs/store.md, "A persistent root's schema"), named
 * in the words of docs/lang.md 2, "Types": ARRN is `arr n T`, BUFN
 * `buffer n T` and BUF `buffer T`. SLICE is a 16-byte header and an element node. VARIANT is no
 * byte: the parse's node for an enum's variant. */
enum {
    SCHEMA_INT = 1,
    SCHEMA_BYTE = 2,
    SCHEMA_FLOAT = 3,
    SCHEMA_BOOL = 4,
    SCHEMA_I8 = 5,
    SCHEMA_I16 = 6,
    SCHEMA_I32 = 7,
    SCHEMA_U16 = 8,
    SCHEMA_U32 = 9,
    SCHEMA_U64 = 10,
    SCHEMA_F32 = 11,
    SCHEMA_PROG = 12,
    SCHEMA_REC = 16,
    SCHEMA_ENUM = 17,
    SCHEMA_ARRN = 18,
    SCHEMA_BUFN = 19,
    SCHEMA_ARR = 20,
    SCHEMA_BUF = 21,
    SCHEMA_OPT = 22,
    SCHEMA_LINK = 23,
    SCHEMA_PACKED = 24,
    SCHEMA_SLICE = 25,
    SCHEMA_BACK = 26,
    SCHEMA_ENUM_U32 = 27,
    SCHEMA_OBJ = 28, /* a 16-byte id followed in the schema by its payload type */
    SCHEMA_VARIANT = 64,
};

#define SCHEMA_E_ORDER   (-2) /* retry a disordered holder with an extent bitmap */
#define SCHEMA_E_FORM    (-1) /* the bytes are no schema */
#define SCHEMA_E_SHAPE   (-3) /* two schemas neither of which reads as the other */
#define SCHEMA_E_VALUE   (-4) /* bytes that are no value of the schema */
#define SCHEMA_E_UNKNOWN (-5) /* a value the other shape cannot hold */
#define SCHEMA_E_OWNER   (-7) /* an overlay would clear a branch with an owning field */
#define SCHEMA_E_LIMIT   (-6) /* a union past SCHEMA_BYTES_MAX, a size past 32 bits */

/* A node of a parsed schema; node 0 is none and node 1 the root. A field
 * is the node of its type with the field's name; so is a variant, of kind
 * VARIANT, whose children are its fields. The layout is C's on aarch64
 * with natural alignment (docs/lang.md 3, "What the compiler settles"):
 * size is sizeof, for a variable-size value its fixed part; off is a
 * field's offset in its rec, a variant field's in its enum, a variant's
 * its union's. */
struct schema_node {
    uint8_t  kind;
    uint8_t  name_len;    /* the field's or the variant's name; 0 for none */
    uint8_t  var;         /* its value is variable-size */
    uint8_t  check;       /* it holds a bool, a tag, a length or a link */
    uint8_t  link : 1;    /* it holds a link */
    uint8_t  owns : 1;    /* a live value of this node can contain an owning field */
    uint8_t  slices : 1;  /* its live value may own slice elements */
    uint8_t  tagged : 1;  /* a variant with an explicit u32 tag */
    uint8_t  no_zero : 1; /* all-zero bytes do not form a value of this type */
    uint8_t  depth;       /* the root's is 0 */
    uint16_t count;       /* a rec's fields, an enum's variants, a variant's fields */
    uint32_t name;        /* where the name's bytes begin in the schema */
    uint32_t n;           /* the count of ARRN and BUFN, or an explicit variant tag */
    uint32_t child;       /* the first field or variant, the element, the value;
                             a back reference's: the rec or enum it names */
    uint32_t next;        /* the next field or variant of the parent */
    uint32_t start;       /* the node's bytes in the schema, its name not among them */
    uint32_t end;
    uint32_t size;
    uint32_t align;
    uint32_t off;
};

struct schema {
    const uint8_t*     bytes;
    uint32_t           len;
    uint32_t           count; /* nodes, from 1 */
    struct schema_node nodes[SCHEMA_NODES_MAX + 1];
};

/* The schema in len bytes, which may be another Garden's: every count,
 * name, depth, back reference and size checked. 0, or SCHEMA_E_FORM,
 * or SCHEMA_E_LIMIT. s keeps the bytes' address. */
int64_t schema_parse(struct schema* s, const uint8_t* bytes, uint32_t len);

/* Bytes of a stored object to map. If its size needs a tag or length
 * beyond prefix, return the end of that field and ask again with it mapped.
 * A byte copy retains an inactive opt's backing value as G's size does.
 * A conversion reads only its tag. A bad tag or length is SCHEMA_E_VALUE. */
int64_t schema_value_prefix(const struct schema* s, const uint8_t* v, uint64_t prefix, int copy);

/* Whether a value of from reads as one of to by the rules of docs/lang.md
 * 3: the same kinds, counts and names at every node, either side's recs
 * and enums with more fields or variants at their end, a rec or variant
 * whose last field grows with more before that field. A stored int can
 * become a fieldless enum u32, with tag membership checked by conversion.
 * Returns 0 with *more the SCHEMA_MORE bits, or SCHEMA_E_SHAPE with why,
 * a line naming the path from key and what differs, where from is in
 * "its <what>" and to in the program. */
#define SCHEMA_MORE_FROM 1u /* from has fields or variants to lacks */
#define SCHEMA_MORE_TO   2u /* to adds fields or variants, or upgrades an int */
int64_t schema_compare(
    const struct schema* from,
    const struct schema* to,
    const char*          key,
    const char*          what,
    char                 why[SCHEMA_WHY_MAX],
    uint32_t*            more);

/* The schema both read as: the longer list at every rec and enum, the
 * enum for an int upgraded in b. a and b compare with 0. Returns the
 * length written into out, or SCHEMA_E_LIMIT. */
int64_t schema_union(const struct schema* a, const struct schema* b, uint8_t* out, uint32_t max);

/* Whether the n bytes at v are a value of s: every bool 0 or 1, every tag
 * a variant's, an opt's tag 0 or 1, a counted buffer's length within its count, a
 * link landing on a value of its type, not inside a variant, an element
 * past a length or an opt with none. 0 or SCHEMA_E_VALUE. */
int64_t schema_check(const struct schema* s, const uint8_t* v, uint64_t n);

/* Validate a working holder. Long extents must lie in [first,n), but may
 * be out of field order, with dead allocations between them. With marks NULL,
 * disordered extents return SCHEMA_E_ORDER. Retry with one scratch byte per
 * 64 bytes of tail, rounded up, to check for overlap. live counts the live
 * out-of-line element bytes excluding alignment. */
int64_t schema_check_holder(
    const struct schema* s,
    const uint8_t*       v,
    uint64_t             n,
    uint64_t             first,
    uint8_t*             marks,
    uint64_t             mark_bytes,
    uint64_t*            live);

/* The value of from in the n bytes at v written over out, cap bytes, as a
 * value of to, from and to comparing with 0: each field both have
 * converted; a field only out's shape has kept as out holds it, zeroed
 * where the value around it changed (an element past a counted buffer's length, a
 * variant or an opt whose tag changed); a link put at its target's place
 * in to's layout. A variable-size value, an object's (docs/lang.md 3, "A
 * root that is an object"), has every length checked against n before it
 * is read; with out NULL nothing is written, cap still bounds the value,
 * and r says how far a write would reach. An entry's value has passed
 * schema_check; an object's is the program's own (lang.md 3, "What an
 * object is trusted with"), whose links may dangle after a trim: with
 * SCHEMA_LOOSE such an opt link is written None, 0, and counted. 0, or
 * SCHEMA_E_UNKNOWN with why for a value with no destination variant, a link
 * whose target is absent or has the wrong type after conversion, or under
 * SCHEMA_LOOSE a bare link on no value;
 * SCHEMA_E_VALUE for a value that is not one of from in n bytes;
 * SCHEMA_E_LIMIT for one past cap, or SCHEMA_E_OWNER when protecting retained owners. */
#define SCHEMA_LOOSE 1u
/* Overlay on an existing valid entry. Refuse to erase a branch or a counted
 * element that may contain an owner unknown to this program. */
#define SCHEMA_KEEP_OWNERS 2u
struct schema_conv {
    uint64_t end;      /* how far into out the value reaches */
    uint64_t elements; /* the elements of arr and buffer converted */
    uint64_t loose;    /* the links written 0 under SCHEMA_LOOSE */
};
int64_t schema_convert(
    const struct schema* from,
    const uint8_t*       v,
    uint64_t             n,
    const struct schema* to,
    uint8_t*             out,
    uint64_t             cap,
    uint32_t             flags,
    const char*          key,
    char                 why[SCHEMA_WHY_MAX],
    struct schema_conv*  r);

/* Start allocating destination slice elements at tail (relative to out). */
int64_t schema_convert_tail(
    const struct schema* from,
    const uint8_t*       v,
    uint64_t             n,
    const struct schema* to,
    uint8_t*             out,
    uint64_t             cap,
    uint64_t             tail,
    uint32_t             flags,
    const char*          key,
    char                 why[SCHEMA_WHY_MAX],
    struct schema_conv*  r);

/* Exact packed size even when an overlay would exceed the allocation budget.
 * fixed is scratch initialized with the retained entry's fixed part. The
 * caller has validated the input holder and retained entry. */
int64_t schema_overlay_size(
    const struct schema* from,
    const uint8_t*       v,
    uint64_t             n,
    const struct schema* to,
    uint8_t*             fixed,
    const char*          key,
    char                 why[SCHEMA_WHY_MAX]);

#endif /* LIB_SCHEMA_H */
