/* G owned fields. The durable slot is an id. Keep the original and current
 * document of each touched child until their transaction succeeds. */
#include "cell/obj.h"
#include "lib/schema.h"
#include "lib/sha256.h"

/* A field object uses the persistent object header. Kind 1 separates
 * field payloads from the separately managed roots of kind 0. */
struct header {
    uint8_t  version, kind;
    uint16_t schema_len;
    uint32_t offset;
    uint8_t  hash[32];
    uint64_t table[2], reserved;
};
_Static_assert(sizeof(struct header) == 64, "persistent object header");
static uint32_t value_offset(uint32_t len) {
    return (uint32_t)sizeof(struct header) + ((len + 63u) & ~63u);
}

struct child {
    struct cell_obj_id          id;
    uint32_t                    original, root;
    const struct cell_obj_id*   field;
    int64_t                     space;
    struct header*              base;
    uint8_t                     open, selected, run;
    uint64_t                    capacity, blocks;
    const struct cell_obj_type* type;
};
/* Publishing all dirty children already costs one space per child. An
 * additional delete list can retire that many previously published ids. */
#define CHILD_MAX (SYS_TX_SPACES_MAX + SYS_TX_DELETES_MAX)
static struct child children[CHILD_MAX];
/* A conversion or a second replacement can change the id after a move.
 * Keep its document pair until both fields are durable. */
static struct transfer {
    uint32_t from, to;
    int      selected;
} moves[CHILD_MAX];
static unsigned nmoves;

#define REQUIRE(test, message)                                                  \
    do {                                                                        \
        if (!(test)) {                                                          \
            cell_write("obj: " message "\n", sizeof("obj: " message "\n") - 1); \
            cell_exit(1);                                                       \
        }                                                                       \
    } while (0)

static void forget(struct child* c) {
    cell_assert(c->open == 0 && c->space > 0);
    if (c->run)
        cell_space_run_unmap(c->space);
    cell_assert(cell_space_close(c->space) == 0);
    memset(c, 0, sizeof *c);
}

static struct child* available(void) {
    for (unsigned i = 0; i < CHILD_MAX; i++)
        if (!children[i].space)
            return &children[i];
    REQUIRE(0, "too many children touched before commit");
    return NULL;
}

static void* value(const struct child* c) {
    return (uint8_t*)c->base + c->base->offset;
}

/* A variable-size value can grow in its run. Give it at least 32 blocks
 * (64 MiB) and a guard long enough for a single append. Larger existing
 * values keep all their blocks. The next open can establish a larger run. */
static void map_value(struct child* c, uint64_t blocks, uint32_t guard) {
    uint64_t slots = guard && blocks < 32 ? 32 : blocks;
    REQUIRE(
        slots && slots <= SYS_SPACE_SLOTS && guard <= SYS_SPACE_SLOTS - slots,
        "child exceeds its mapping capacity");
    if (guard) {
        uint64_t              va;
        struct sys_space_info info;
        REQUIRE(
            cell_space_run(c->space, slots, guard, "obj", 3, &va, &info) == 0,
            "cannot reserve the child's growing run");
        c->run = 1;
        c->base = (struct header*)(uintptr_t)va;
    } else {
        c->base = cell_space_map(c->space, 0, blocks);
        REQUIRE(c->base, "cannot map the child");
    }
    c->capacity = slots * SYS_BLOCK_SIZE;
}

static void unmap_value(struct child* c) {
    /* The transaction keeps the space handle (and its dirty data). Only
     * an open G handle needs an address and growing-run registration. */
    if (c->run) {
        c->blocks = cell_space_run_unmap(c->space);
        c->run = 0;
    } else {
        cell_space_unmap(c->space);
    }
    c->base = NULL;
}

static struct schema stored_schema, program_schema;
static char          reason[SCHEMA_WHY_MAX];

static void valid_value(const struct child* c, const struct cell_obj_type* type, uint64_t end) {
    REQUIRE(c->base->offset <= end, "child header outside its space");
    uint64_t room = end - c->base->offset;
    if (type->check) {
        REQUIRE(type->size <= room && type->check(value(c), type->size), "invalid child value");
    } else {
        REQUIRE(
            schema_parse(&program_schema, type->schema, type->schema_len) == 0,
            "bad program schema");
        int64_t n = schema_value_prefix(&program_schema, value(c), room, 0);
        REQUIRE(n >= 0 && (uint64_t)n <= room, "child grows past its space");
    }
}

/* Verify the table and the stored schema before interpreting payload bytes.
 * An unread or retired record needs only its immutable first block. */
static struct child* lookup(uint32_t root, struct cell_obj_id* field) {
    if (!(field->words[0] | field->words[1]))
        return NULL;
    for (unsigned i = 0; i < CHILD_MAX; i++) {
        struct child* c = &children[i];
        if (c->space && !memcmp(&c->id, field, sizeof *field)) {
            REQUIRE(c->field == field && c->root == root, "two fields claim the same object");
            return c;
        }
    }
    struct child* c = available();
    c->space = cell_space_open(cell_store_handle(), field->words);
    REQUIRE(c->space > 0, "the field's child is absent from its table");
    uint64_t              va = cell_space_reserve(c->space, 1);
    struct sys_space_info info;
    REQUIRE(va && cell_space_map_at(c->space, 0, 1, va, &info) >= 0, "cannot read child header");
    c->blocks = info.blocks;
    c->base = (struct header*)(uintptr_t)va;
    struct header* h = c->base;
    uint64_t       table[2];
    cell_store_id(table);
    REQUIRE(
        (info.flags & SYS_SPACE_DELETABLE) && !(info.flags & SYS_SPACE_DELETING) && h->version == 2
            && h->kind == 1 && !h->reserved && h->schema_len && h->schema_len <= SCHEMA_BYTES_MAX
            && h->offset == value_offset(h->schema_len) && !memcmp(h->table, table, sizeof table),
        "invalid field object header or table");
    uint8_t hash[32];
    sha256(h + 1, h->schema_len, hash);
    REQUIRE(!memcmp(hash, h->hash, sizeof hash), "invalid payload schema hash");
    c->id = *field;
    c->field = field;
    c->original = c->root = root;
    return c;
}

static void detach(struct child* old) {
    if (!old)
        return;
    old->root = 0;
    old->field = NULL;
    if (!old->original && !old->open)
        forget(old);
}

static struct child* make(const struct cell_obj_type* type, uint64_t bytes) {
    struct child* c = available();
    uint32_t      off = value_offset(type->schema_len);
    REQUIRE(bytes <= SYS_SPACE_SLOTS * (uint64_t)SYS_BLOCK_SIZE, "child is too large");
    c->blocks = (off + bytes + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    c->space = cell_space_create(cell_store_handle(), c->blocks, 0, c->id.words);
    REQUIRE(c->space > 0, "cannot create the child");
    map_value(c, c->blocks, type->guard);
    struct header* h = c->base;
    h->version = 2;
    h->kind = 1;
    h->schema_len = (uint16_t)type->schema_len;
    h->offset = off;
    memcpy(h->hash, type->hash, sizeof h->hash);
    uint64_t table[2];
    cell_store_id(table);
    memcpy(h->table, table, sizeof table);
    memcpy(h + 1, type->schema, type->schema_len);
    c->type = type;
    return c;
}

static void install(uint32_t root, struct cell_obj_id* field, struct child* old, struct child* c) {
    detach(old);
    c->root = root;
    c->field = field;
    *field = c->id;
}

void cell_obj_new(
    uint32_t                    root,
    struct cell_obj_id*         field,
    const struct cell_obj_type* type,
    const void*                 initial,
    uint64_t                    bytes) {
    struct child* old = lookup(root, field);
    struct child* c = make(type, bytes);
    memcpy(value(c), initial, bytes);
    valid_value(c, type, c->blocks * SYS_BLOCK_SIZE);
    install(root, field, old, c);
    unmap_value(c);
}

/* Opening an earlier payload shape stages its conversion. The doc still
 * names the original on disk until the commit that names and births the
 * converted value. A later shape must be kept whole. */
static struct child* upgrade(struct child* c, const struct cell_obj_type* type) {
    const struct header* h = c->base;
    REQUIRE(
        schema_parse(&stored_schema, (const uint8_t*)(h + 1), h->schema_len) == 0
            && schema_parse(&program_schema, type->schema, type->schema_len) == 0,
        "invalid payload schema");
    uint32_t more = 0;
    REQUIRE(
        schema_compare(&stored_schema, &program_schema, "obj", "payload", reason, &more) == 0
            && !(more & SCHEMA_MORE_FROM),
        "incompatible or later payload schema");
    uint64_t           n = c->capacity - h->offset;
    struct schema_conv m;
    REQUIRE(
        schema_convert(
            &stored_schema,
            value(c),
            n,
            &program_schema,
            NULL,
            (uint64_t)SYS_SPACE_SLOTS * SYS_BLOCK_SIZE,
            SCHEMA_LOOSE,
            "obj",
            reason,
            &m)
            == 0,
        "payload cannot be converted");
    struct child* next = make(type, m.end);
    REQUIRE(
        schema_convert(
            &stored_schema,
            value(c),
            n,
            &program_schema,
            value(next),
            m.end,
            SCHEMA_LOOSE,
            "obj",
            reason,
            NULL)
            == 0,
        "invalid converted payload");
    return next;
}

int64_t cell_obj_open(uint32_t root, struct cell_obj_id* field, const struct cell_obj_type* type) {
    struct child* c = lookup(root, field);
    if (!c)
        return 0;
    REQUIRE(!c->open, "child already has a writable handle");
    if (!c->base) {
        map_value(c, c->blocks, type->guard);
    } else if (!c->type) {
        int same = !memcmp(c->base->hash, type->hash, sizeof type->hash);
        unmap_value(c);
        map_value(c, c->blocks, same ? type->guard : 0);
        if (!same) {
            struct child* next = upgrade(c, type);
            install(root, field, c, next);
            c = next;
        }
        valid_value(c, type, c->blocks * SYS_BLOCK_SIZE);
        c->type = type;
    }
    c->open = 1;
    return c - children + 1;
}

void cell_obj_move(uint32_t from, struct cell_obj_id* src, uint32_t to, struct cell_obj_id* dest) {
    if (src == dest)
        return;
    struct child* c = lookup(from, src);
    REQUIRE(c, "cannot move an empty field");
    if (from != to) {
        unsigned i = 0;
        for (; i < nmoves; i++)
            if ((moves[i].from == from && moves[i].to == to)
                || (moves[i].from == to && moves[i].to == from))
                break;
        if (i == nmoves) {
            REQUIRE(i < CHILD_MAX, "too many document moves before commit");
            moves[nmoves++] = (struct transfer){ from, to, 0 };
        }
    }
    detach(lookup(to, dest));
    *dest = *src;
    memset(src, 0, sizeof *src);
    c->root = to;
    c->field = dest;
}

void* cell_obj_ref(int64_t h) {
    cell_assert(h > 0 && h <= CHILD_MAX && children[h - 1].open);
    return value(&children[h - 1]);
}

void cell_obj_drop(int64_t h) {
    if (!h)
        return;
    cell_assert(h > 0 && h <= CHILD_MAX && children[h - 1].open);
    struct child* c = &children[h - 1];
    c->open = 0;
    if (!c->root && !c->original) {
        forget(c);
        return;
    }
    valid_value(c, c->type, c->capacity);
    unmap_value(c);
}

void cell_obj_prepare(
    const uint32_t* roots,
    uint32_t        count,
    int64_t*        put,
    uint32_t*       nput,
    int64_t*        retire,
    uint32_t*       nretire) {
    for (unsigned i = 0; i < nmoves; i++) {
        int from = 0, to = 0;
        for (uint32_t j = 0; j < count; j++) {
            from |= roots[j] == moves[i].from;
            to |= roots[j] == moves[i].to;
        }
        REQUIRE(from == to, "commit both documents of a move");
        moves[i].selected = from;
    }
    for (unsigned i = 0; i < CHILD_MAX; i++) {
        struct child* c = &children[i];
        if (!c->space)
            continue;
        int was = 0, now = 0;
        for (uint32_t j = 0; j < count; j++) {
            was |= roots[j] == c->original;
            now |= roots[j] == c->root;
        }
        c->selected = was || now;
        if (now) {
            if (c->type && c->base)
                valid_value(c, c->type, c->capacity);
            REQUIRE(*nput < SYS_TX_SPACES_MAX, "too many spaces in one commit");
            put[(*nput)++] = c->space;
        } else if (was) {
            REQUIRE(*nretire < SYS_TX_DELETES_MAX, "too many retirements in one commit");
            /* Retirement consumes this handle. References from an earlier
             * open still use the mapping through c->space. */
            int64_t h = cell_space_open(cell_store_handle(), c->id.words);
            REQUIRE(h > 0, "cannot retire the previous child");
            retire[(*nretire)++] = h;
        }
    }
}

void cell_obj_committed(void) {
    unsigned kept = 0;
    for (unsigned i = 0; i < nmoves; i++)
        if (!moves[i].selected)
            moves[kept++] = moves[i];
    nmoves = kept;
    for (unsigned i = 0; i < CHILD_MAX; i++) {
        struct child* c = &children[i];
        if (!c->selected)
            continue;
        c->selected = 0;
        c->original = c->root;
        if (!c->open)
            forget(c);
    }
}
