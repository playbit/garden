/* A transaction reads all roots from one snapshot. Retain unfamiliar
 * fields on commit by overlaying the current value on the old document
 * before publishing its replacement. No checked key is a process pointer. */
#include "cell/cell.h"
#include "cell/obj.h"
#include "lib/civil.h"
#include "lib/schema.h"
#include "lib/sha256.h"

enum { HEAD = 40, ROOT_VERSION = 2, ROOT_OWNED = 3 };
static struct kvt    table;
static bool          writing;
static int64_t       reader;
static bool          empty, children;
static struct schema program, stored, merged;
static char          why[SCHEMA_WHY_MAX];
static uint8_t       schema_bytes[SCHEMA_BYTES_MAX], entry[KVT_VALUE_MAX];

static _Noreturn void fail(const char* message) {
    size_t n = 0;
    while (message[n])
        n++;
    cell_write(message, n);
    if (!n || message[n - 1] != '\n')
        cell_write("\n", 1);
    __asm__ volatile("brk #0");
    __builtin_unreachable();
}

static _Noreturn void invalid(const char* key, const char* message) {
    size_t n = 0;
    while (key[n])
        n++;
    cell_write("persist ", 8);
    cell_write(key, n);
    cell_write(": ", 2);
    fail(message);
}

void app_print_bytes(const uint8_t*, int64_t);
void app_print_uint(uint64_t);
void app_print_flush(void);

static int64_t length(const char* text) {
    int64_t n = 0;
    while (text[n])
        n++;
    return n;
}

static void say(const char* text) {
    app_print_bytes((const uint8_t*)text, length(text));
}

static uint32_t padded(uint32_t n) {
    return (n + 7u) & ~7u;
}

static void check_program(const uint8_t* schema, uint32_t n, uint32_t size, uint32_t slot) {
    cell_assert(!schema_parse(&program, schema, n));
    const struct schema_node* root = &program.nodes[1];
    children |= root->owns;
    cell_assert(root->size == size && !root->var && root->slices == !!slot);
}

static bool discards(void) {
    return (((const struct sys_boot_info*)SYS_BOOT_INFO_IPA)->flags & SYS_CELL_DISCARD) != 0;
}

/* A recognized form that this program cannot read. Every other start
 * ends the cell. A development start (docs/lang.md 3, "A type that
 * changed") warns and gives the root its zero value or an empty object.
 * Damage never gets here, its reader ends the cell under both.
 * The compiler puts two texts after its schema, the root's type and the
 * definition's full name, each with a zero at its end. */
static void drop(const char* key, uint32_t len, const char* label, bool owned, const char* reason) {
    if (!discards())
        invalid(key, reason);
    if (owned)
        invalid(key, "cannot discard a document with owned fields");
    int64_t      now = (int64_t)(cell_time() / 1000000000u), second = now % 86400;
    struct civil day = civil_from_days(now / 86400);
    int64_t      parts[6] = {
        day.year, day.month, day.day, second / 3600, second / 60 % 60, second % 60
    };
    for (uint32_t i = 0; i < 6; i++) {
        if (parts[i] < 10)
            app_print_bytes((const uint8_t*)"0", 1);
        app_print_uint((uint64_t)parts[i]);
        app_print_bytes((const uint8_t*)&"--T::Z"[i], 1);
    }
    const char* name = label + length(label) + 1;
    say(": ");
    say(name);
    say(": warning: dropping incompatible data of type ");
    say(label);
    say(" for persist ");
    app_print_bytes((const uint8_t*)key, len);
    say(" (dev mode): ");
    say(reason);
    say("\n");
    app_print_flush();
}

struct document {
    const uint8_t* value;
    uint32_t       size;
    bool           retain, owned;
};

/* Check an entry's version, kind and schema bounds. Return why a
 * recognized entry has another form, or NULL. */
static const char* entry_head(const char* key, const struct kvt_entry* e, uint8_t kind) {
    const uint8_t* b = e->value;
    if (e->value_len < HEAD)
        invalid(key, "its entry is shorter than its header");
    if (b[0] == 1)
        return "its entry is of version 1, which this program does not read";
    if (b[0] != ROOT_VERSION && b[0] != ROOT_OWNED)
        invalid(key, "its entry's version is none a program writes");
    uint32_t n = b[2] | ((uint32_t)b[3] << 8), size;
    memcpy(&size, b + 4, sizeof size);
    if (!n || n > SCHEMA_BYTES_MAX || padded(n) > e->value_len - HEAD)
        invalid(key, "its entry's schema runs past it");
    if (b[1] > 1)
        invalid(key, "its entry's kind is none a program writes");
    if (size != e->value_len - HEAD - padded(n) || (b[1] == 1 && size != 16))
        invalid(
            key, b[1] ? "its entry's object id is not 16 bytes" : "its entry holds another size");
    uint8_t digest[SHA256_SIZE];
    sha256(b + HEAD, n, digest);
    if (memcmp(digest, b + 8, sizeof digest))
        invalid(key, "its entry's schema hash is not its schema's");
    if (b[1] == kind)
        return NULL;
    return kind ? "its entry names no object"
                : "its entry names an object, and the root is fixed-size";
}

/* A tree value can start on any byte. Check the declared lengths
 * before deriving an offset. The schema walk also validates links. */
static const char* lookup(
    int64_t txn, const char* key, uint32_t len, struct document* d, struct kvt_entry* old) {
    *d = (struct document){ 0 };
    int64_t got = kvt_get(&table, txn, (const uint8_t*)key, len, old);
    if (got == KV_E_NOTFOUND)
        return NULL;
    if (got < 0)
        invalid(key, "its entry cannot be read");
    const uint8_t* b = old->value;
    d->owned = old->value_len && b[0] == ROOT_OWNED;
    const char* other = entry_head(key, old, 0);
    if (other)
        return other;
    uint32_t       n = b[2] | ((uint32_t)b[3] << 8), more;
    const uint8_t* value = b + HEAD + padded(n);
    uint32_t       size = old->value_len - HEAD - padded(n);
    if (schema_parse(&stored, b + HEAD, n) || stored.nodes[1].var)
        invalid(key, "its entry's schema cannot be read");
    if (schema_check(&stored, value, size))
        invalid(key, "its entry is not a value of its type");
    if (schema_compare(&stored, &program, key, "entry", why, &more))
        return why;
    d->value = value;
    d->size = size;
    d->retain = (more & SCHEMA_MORE_FROM) != 0;
    return NULL;
}

/* Form the schema that keeps the fields this program does not know. */
static const char* unite(const char* key) {
    int64_t n = schema_union(&stored, &program, schema_bytes, sizeof schema_bytes);
    if (n < 0)
        return "its entry's form and the program's need a schema past 4096 bytes";
    if (!n || schema_parse(&merged, schema_bytes, (uint32_t)n) || merged.nodes[1].var)
        invalid(key, "cannot form retained entry");
    return NULL;
}

/* A commit must be able to write back what startup accepted. Convert
 * into the entry buffer, which has no other use before the first commit. */
static const char* retainable(const char* key, struct document old) {
    const char* other = unite(key);
    if (other)
        return other;
    struct schema_conv result;
    int64_t            r = schema_convert(
        &stored, old.value, old.size, &merged, NULL, INT64_MAX, 0, key, why, &result);
    if (!r && HEAD + padded(merged.len) + result.end > KVT_VALUE_MAX)
        return "its entry's form and the program's together are larger than an entry";
    if (!r)
        r = schema_convert(
            &stored, old.value, old.size, &merged, entry, result.end, 0, key, why, &result);
    if (r && r != SCHEMA_E_UNKNOWN)
        invalid(key, "its value cannot be retained");
    return r ? why : NULL;
}

/* Read bound keys from one committed revision after the cell's own
 * roots. A new, unformatted table is a valid empty snapshot. */
static struct kv             snapshot;
static int64_t               binding;
static struct sys_space_info revision;
static void                  startup(void);

void app_snapshot_begin(const struct sys_boot_info* boot) {
    binding = (int64_t)boot->binding;
    int64_t r = KV_E_BUSY;
    for (unsigned i = 0; i < 8 && r == KV_E_BUSY; i++)
        r = cell_kv_open_snapshot(binding, &snapshot, &revision);
    if (r && r != KV_E_READONLY)
        fail("persist: cannot open committed namespace\n");
    table.s = NULL;
    empty = r == KV_E_READONLY;
}

void app_snapshot_end(void) {
    if (table.s)
        cell_space_unmap(binding);
    kvt_attach(&table, cell_store());
    startup();
    if (cell_space_close(binding))
        fail("persist: cannot close committed namespace\n");
    binding = 0;
}

/* docs/store.md, "A persistent root's object". The table carries an id,
 * not a copy of a growing value. Inspect every entry before reserving
 * runs, and finish every rewrite before publishing any replacement. */
struct header {
    uint8_t  version, kind;
    uint16_t len;
    uint32_t offset;
    uint8_t  hash[32];
    uint64_t owner[2], dead;
};
struct arena {
    uint32_t split, used;
    uint64_t allocated;
};
_Static_assert(sizeof(struct header) == 64 && sizeof(struct arena) == 16, "object header");

struct object {
    const char*    key;
    const uint8_t* shape;
    uint8_t*       place;
    uint8_t*       value;
    uint32_t       len, n, split;
    uint64_t       guard, room;
    uint64_t       id[2];
    int64_t        handle, old;
    uint8_t        hash[32], prior[32];
    struct header* base;
    bool           found, sliced, publish, bound, owns;
    bool           owned, dropped; /* the stored entry owns fields, or has another form */
    char           name[8 + 255];
};
static struct object objects[CELL_RUNS_MAX / 2];
static uint32_t      object_count, object_roots;

static uint32_t offset(uint32_t n, bool sliced) {
    return 64 + ((n + 63) & ~63u) + (sliced ? 16 : 0);
}

static void inspect(
    uint8_t* place, const char* key, uint32_t len, const uint8_t* shape, uint32_t n) {
    cell_assert(object_count < CELL_RUNS_MAX / 2 && len <= 255);
    struct object* o = &objects[object_count++];
    cell_assert(!schema_parse(&program, shape, n));
    o->owns = program.nodes[1].owns;
    children |= o->owns;
    cell_assert(program.nodes[1].var);
    o->sliced = program.nodes[1].slices;
    cell_assert(!o->sliced || program.nodes[1].kind == SCHEMA_BUF);
    o->key = key;
    o->len = len;
    o->shape = shape;
    o->n = n;
    o->place = place;
    o->bound = binding != 0;
    memcpy(o->name, "persist ", 8);
    memcpy(o->name + 8, key, len);
    sha256(shape, n, o->hash);

    /* Leave enough unmapped blocks to catch even a write to the last
     * byte of an element that starts at the end of this root's run. */
    uint64_t bytes = 0;
    for (uint32_t i = 1; i <= program.count; i++) {
        const struct schema_node* x = &program.nodes[i];
        if (x->kind == SCHEMA_BUF || x->kind == SCHEMA_ARR)
            bytes += program.nodes[x->child].size;
    }
    o->guard = 1 + bytes / SYS_BLOCK_SIZE;
    if (empty)
        return;
    struct kvt_entry e;
    int64_t          got = kvt_get(&table, reader, (const uint8_t*)key, len, &e);
    if (got == KV_E_NOTFOUND)
        return;
    if (got < 0)
        invalid(key, "its entry cannot be read");
    o->owned = e.value_len && e.value[0] == ROOT_OWNED;
    const char* other = entry_head(key, &e, 1);
    if (other) {
        drop(key, len, (const char*)shape + n, o->owned, other);
        o->dropped = true;
        return;
    }
    memcpy(o->prior, e.value + 8, 32);
    memcpy(o->id, e.value + e.value_len - 16, 16);
    o->found = true;
}

/* An object an entry of this table named. Retire it with the commit that
 * replaces the entry, if a cell created it. Return 0 for one that is not
 * on this machine or that carries no authority to retire. */
static int64_t previous(const char* key, const uint64_t id[2]) {
    int64_t h = cell_space_open(cell_store_handle(), id);
    if (h == SYS_E_INVALID)
        return 0;
    struct sys_space_info info;
    uint64_t              va = h < 0 ? 0 : cell_space_reserve(h, 1);
    if (!va || cell_space_map_at(h, 0, 1, va, &info) < 0)
        invalid(key, "its superseded object cannot be opened");
    if (info.flags & SYS_SPACE_DELETABLE) {
        cell_space_unmap(h);
        return h;
    }
    cell_assert(!cell_space_close(h));
    return 0;
}

static void validate(struct object* o, const struct header* b, bool source) {
    uint64_t owner[2];
    if (source && o->bound)
        memcpy(owner, revision.id, sizeof owner);
    else
        cell_store_id(owner);
    if (b->version != 2 || (b->kind != 0 && b->kind != 2) || (!b->kind && b->dead) || !b->len
        || b->len > SCHEMA_BYTES_MAX || b->offset != offset(b->len, b->kind == 2))
        invalid(o->key, "its object's header is not one of this version");
    if (memcmp(owner, b->owner, 16))
        invalid(o->key, "its object is another table's, a fork's or another Garden's");
    uint8_t hash[32];
    sha256(b + 1, b->len, hash);
    if (memcmp(hash, b->hash, 32))
        invalid(o->key, "its object's schema hash is not its schema's");
    if (memcmp(hash, o->prior, 32))
        invalid(o->key, "its entry and its object hold two schemas");
}

static void initialize(struct object* o, struct header* b) {
    b->version = 2;
    b->kind = o->sliced ? 2 : 0;
    b->len = (uint16_t)o->n;
    b->offset = offset(o->n, o->sliced);
    memcpy(b->hash, o->hash, 32);
    cell_store_id(b->owner);
    memcpy(b + 1, o->shape, o->n);
    if (o->sliced) {
        struct arena* a = (struct arena*)((uint8_t*)b + b->offset) - 1;
        a->split = (uint32_t)(o->room / 2 - b->offset);
    }
    o->publish = !o->bound && !o->dropped; /* a dropped root's entry waits for its commit */
}

static void make_space(struct object* o, uint64_t blocks) {
    o->handle = cell_space_create(cell_store_handle(), blocks, 0, o->id);
    if (o->handle == SYS_E_FULL)
        invalid(o->key, "the store has no room for its object");
    if (o->handle < 0)
        invalid(o->key, "Bedrock refused to make its object");
}

/* NULL if the slots are taken. The value may fit a program with fewer roots. */
static const char SLOTS[] = "its object and its rewrite need more of the space slots than are free";
static struct header* window(
    struct object* o, int64_t handle, uint64_t blocks, struct sys_space_info* info, bool source) {
    uint64_t va = cell_space_reserve(handle, blocks);
    if (!va)
        return NULL;
    if ((source && o->bound ? cell_space_snapshot_at : cell_space_map_at)(
            handle, 0, blocks, va, info)
        < 0)
        invalid(o->key, "Bedrock refused the map of its object");
    return (struct header*)(uintptr_t)va;
}

static void report(struct object* o, const struct schema_conv* result, uint64_t start) {
    uint64_t us = (cell_ticks() - start) * 1000000 / cell_ticks_per_second();
    app_print_bytes((const uint8_t*)o->name, 8 + o->len);
    app_print_bytes((const uint8_t*)": its object rewritten from an earlier form, ", 45);
    app_print_uint(result->elements);
    app_print_bytes((const uint8_t*)" elements, ", 11);
    app_print_uint(result->end);
    app_print_bytes((const uint8_t*)" bytes, in ", 11);
    app_print_uint(us / 1000);
    app_print_bytes((const uint8_t*)".", 1);
    app_print_uint(us / 100 % 10);
    app_print_bytes((const uint8_t*)" ms", 3);
    if (result->loose) {
        app_print_bytes((const uint8_t*)", ", 2);
        app_print_uint(result->loose);
        app_print_bytes((const uint8_t*)" links that landed on no value written as none", 46);
    }
    app_print_bytes((const uint8_t*)"\n", 1);
    app_print_flush();
}

static uint64_t check_slices(
    struct object*       o,
    const struct schema* s,
    const struct header* b,
    uint64_t             extent,
    uint64_t             room,
    bool                 check_dead) {
    const uint8_t*      value = (const uint8_t*)b + b->offset;
    const struct arena* a = (const struct arena*)value - 1;
    uint64_t            end = (uint64_t)a->split + a->used;
    if (a->split < 8 || a->split % 8 || a->used % 8 || a->allocated > a->used
        || (a->used && (end > extent || end > room)))
        invalid(o->key, "invalid stored slice extent or dead-byte count");
    if (end > extent)
        end = extent;
    if (end > room)
        end = room;
    uint64_t live = 0;
    int64_t  r = schema_check_holder(s, value, end, a->split, NULL, 0, &live);
    if (r == SCHEMA_E_ORDER && a->used) {
        uint64_t bytes = ((uint64_t)a->used + 63) / 64;
        int64_t  h = cell_mem_create((bytes + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE);
        uint8_t* marks = h < 0 ? NULL : cell_mem_map(h, NULL);
        if (!marks)
            invalid(o->key, "no Memory for holder extents");
        r = schema_check_holder(s, value, end, a->split, marks, bytes, &live);
        cell_assert(!cell_cap_drop(h));
    }
    if (r || live > a->allocated || (check_dead && a->allocated - live != b->dead))
        invalid(o->key, "invalid stored slice extent or dead-byte count");
    return a->allocated - live;
}

/* Map the old value through the last byte the conversion reads. Return
 * its size, or 0 if the slots cannot hold it. No stored value is empty. */
static uint64_t source_size(
    struct object* o, struct header** base, struct sys_space_info* info, bool copy) {
    uint64_t       generation = info->generation;
    struct header* b = *base;
    uint64_t       blocks = 1;
    for (uint32_t i = 0; i <= SCHEMA_DEPTH_MAX + 1; i++) {
        uint64_t       mapped = blocks * SYS_BLOCK_SIZE - b->offset;
        uint64_t       limit = info->blocks * SYS_BLOCK_SIZE - b->offset;
        const uint8_t* value = (const uint8_t*)b + b->offset;
        int64_t        n = schema_value_prefix(&stored, value, mapped, copy);
        if (n < 0 || (uint64_t)n > limit)
            invalid(o->key, "its object runs past its blocks or has an invalid value");
        uint64_t end = (uint64_t)n;
        if (b->kind == 2) {
            const struct arena* a = (const struct arena*)value - 1;
            uint64_t            tail = (uint64_t)a->split + a->used;
            if (a->used && tail > end)
                end = tail;
            if (end > limit)
                invalid(o->key, "its slice data run past its blocks");
        }
        if (end <= mapped) {
            if (b->kind == 2)
                check_slices(o, &stored, b, end, mapped, true);
            *base = b;
            return end;
        }
        blocks = (end + b->offset + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
        cell_space_unmap(o->handle);
        b = window(o, o->handle, blocks, info, true);
        if (!b)
            return 0;
        if (o->bound && info->generation != generation)
            invalid(o->key, "its committed object changed during startup");
        validate(o, b, true);
        stored.bytes = (const uint8_t*)(b + 1);
    }
    invalid(o->key, "its object's schema cannot be read");
}

static const char FIRST[] = "its object is of version 1, which this program does not read";
static const char LARGER[] =
    "its object in this program's form is larger than its run of the space slots";

/* A bound object of identical shape is a private byte copy. Keep even
 * inactive opt payloads and dead slice allocations, leaving sparse
 * blocks between the live headers and the arena untouched. */
static const char* snapshot_copy(struct object* o, const struct header* old, uint64_t n) {
    uint32_t off = old->offset;
    if (n > o->room - off)
        return LARGER;
    int64_t  prior = o->handle;
    uint64_t blocks = (off + n + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    make_space(o, blocks);
    struct sys_space_info info;
    struct header*        b = window(o, o->handle, blocks, &info, false);
    if (!b) {
        cell_assert(!cell_space_close(o->handle));
        o->handle = prior;
        return SLOTS;
    }
    initialize(o, b);
    const uint8_t* src = (const uint8_t*)old + off;
    uint8_t*       dst = (uint8_t*)b + off;
    if (o->sliced) {
        const struct arena* from = (const struct arena*)src - 1;
        struct arena*       to = (struct arena*)dst - 1;
        int64_t             rows = schema_value_prefix(&stored, src, n, 1);
        cell_assert(rows >= 8 && (uint64_t)rows <= n && (uint64_t)rows <= from->split);
        b->dead = old->dead;
        *to = *from;
        if (to->split > o->room - off) {
            cell_assert(!to->used);
            to->split = (uint32_t)(o->room / 2 - off);
            if (to->split < (uint64_t)rows)
                to->split = padded((uint32_t)rows);
        }
        memcpy(dst, src, (uint64_t)rows);
        if (to->used)
            memcpy(dst + to->split, src + from->split, to->used);
    } else
        memcpy(dst, src, n);
    cell_space_unmap(o->handle);
    cell_assert(!cell_space_close(prior));
    return NULL;
}

/* Replace the object with one of this program's form. Otherwise return why
 * its form cannot be read, with the old object's id and handle unchanged. */
static const char* rewrite(struct object* o) {
    uint64_t              start = cell_ticks();
    struct sys_space_info info;
    struct header*        old = window(o, o->handle, 1, &info, true);
    if (!old)
        return SLOTS;
    if (old->version == 1)
        return FIRST;
    validate(o, old, true);
    if (schema_parse(&stored, (const uint8_t*)(old + 1), old->len) || !stored.nodes[1].var
        || stored.nodes[1].slices != (old->kind == 2))
        invalid(o->key, "its object's schema cannot be read");
    cell_assert(!schema_parse(&program, o->shape, o->n));
    uint32_t more;
    if (schema_compare(&stored, &program, o->key, "object", why, &more))
        return why;
    if (more & SCHEMA_MORE_FROM)
        return "its object is of a later form than this program's";
    bool     copy = o->bound && !memcmp(o->hash, o->prior, 32);
    uint64_t n = source_size(o, &old, &info, copy);
    if (!n)
        return SLOTS;
    const uint8_t* src = (const uint8_t*)old + old->offset;
    uint32_t       off = offset(o->n, o->sliced);
    uint64_t       split = o->sliced ? o->room / 2 - off : 0;
    if (copy)
        return snapshot_copy(o, old, n);
    if (o->sliced) {
        uint64_t rows;
        memcpy(&rows, src, 8);
        if (rows > (split - 8) / program.nodes[program.nodes[1].child].size)
            return "its converted rows exceed the buffer region";
    }
    struct schema_conv m;
    int64_t            r = schema_convert_tail(
        &stored, src, n, &program, NULL, o->room - off, split, SCHEMA_LOOSE, o->key, why, &m);
    if (r == SCHEMA_E_UNKNOWN)
        return why;
    if (r == SCHEMA_E_LIMIT)
        return LARGER;
    if (r)
        invalid(o->key, "its object is not a value of its schema");
    bool     retire = !o->bound && (info.flags & SYS_SPACE_DELETABLE);
    int64_t  prior = o->handle;
    uint64_t id[2] = { o->id[0], o->id[1] };
    uint64_t blocks = (off + m.end + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    make_space(o, blocks);
    struct header* b = window(o, o->handle, blocks, &info, false);
    if (!b) {
        cell_assert(!cell_space_close(o->handle)); /* no commit names it, so it is gone */
        o->handle = prior;
        memcpy(o->id, id, sizeof id);
        return SLOTS;
    }
    initialize(o, b);
    uint8_t* value = (uint8_t*)b + off;
    uint64_t room = blocks * SYS_BLOCK_SIZE - off;
    if (schema_convert_tail(
            &stored, src, n, &program, value, room, split, SCHEMA_LOOSE, o->key, why, &m))
        invalid(o->key, "a value that was measured does not convert");
    if (o->sliced) {
        struct arena* a = (struct arena*)value - 1;
        a->used = m.end > split ? padded((uint32_t)(m.end - split)) : 0;
        cell_assert(!schema_check_holder(&program, value, room, split, NULL, 0, &a->allocated));
    }
    cell_space_unmap(o->handle);
    if (retire) {
        cell_space_unmap(prior);
        o->old = prior;
    } else
        cell_assert(!cell_space_close(prior));
    memcpy(o->prior, o->hash, 32);
    if (!o->bound)
        report(o, &m, start);
    return NULL;
}

/* Open a named object and bring it to this program's form. One of an
 * equal schema can still be of version 1, which only a development start
 * has a use for telling from damage. mount refuses both. */
static const char* convert(struct object* o) {
    o->handle = cell_space_open(o->bound ? binding : cell_store_handle(), o->id);
    if (o->handle == SYS_E_INVALID)
        return "its object is not on this machine";
    if (o->handle < 0)
        invalid(o->key, "its object cannot be opened");
    if (o->bound || memcmp(o->hash, o->prior, 32))
        return rewrite(o);
    if (!discards())
        return NULL;
    struct sys_space_info info;
    struct header*        b = window(o, o->handle, 1, &info, true);
    if (!b)
        return SLOTS;
    uint8_t version = b->version;
    cell_space_unmap(o->handle);
    return version == 1 ? FIRST : NULL;
}

static void mount(struct object* o, uint64_t slots) {
    if (!o->found)
        make_space(o, 1);
    struct sys_space_info info;
    uint64_t              va;
    int64_t               r = cell_space_run(
        o->handle, slots - o->guard, o->guard, o->name, 8 + o->len, &va, &info);
    if (r == SYS_E_FULL)
        invalid(o->key, "no run of the space slots is free for its object");
    if (r < 0)
        invalid(o->key, "Bedrock refused the map of its object");
    struct header* b = (struct header*)(uintptr_t)va;
    if (o->found)
        validate(o, b, false);
    else
        initialize(o, b);
    if (b->kind != (o->sliced ? 2 : 0) || b->len != o->n || memcmp(b + 1, o->shape, o->n))
        invalid(o->key, "its entry and its object hold two schemas");
    cell_assert(!schema_parse(&program, o->shape, o->n));
    o->base = b;
    o->value = (uint8_t*)b + b->offset;
    o->room -= b->offset;
    uint64_t extent = info.blocks * SYS_BLOCK_SIZE - b->offset;
    int64_t  n = schema_value_prefix(&program, o->value, extent < o->room ? extent : o->room, 1);
    if (n < 0 || (uint64_t)n > extent)
        invalid(o->key, "its object's lengths run past its blocks");
    if ((uint64_t)n > o->room)
        invalid(o->key, "its value is larger than its run of the space slots");
    if (o->sliced) {
        check_slices(o, &program, b, extent, o->room, true);
        const struct arena* a = (const struct arena*)o->value - 1;
        o->split = a->split;
        if (o->split > o->room) {
            o->split = (uint32_t)((o->room + b->offset) / 2 - b->offset);
            if (o->split < (uint64_t)n)
                o->split = padded((uint32_t)n);
        }
    }
    memcpy(o->place, &o->value, 8);
}

static struct object* holder(const void* dst) {
    for (uint32_t i = 0; i < object_count; i++) {
        struct object* o = &objects[i];
        if (o->sliced && (uintptr_t)dst - (uintptr_t)o->value < o->split)
            return o;
    }
    fail("slice holder outside object run");
}

uint64_t app_rows_room(const void* dst) {
    struct object* o = holder(dst);
    cell_assert(dst == o->value);
    return o->split - 8;
}

uintptr_t app_slice_alloc(const void* dst, uint64_t n) {
    struct object* o = holder(dst);
    struct arena*  a = (struct arena*)o->value - 1;
    if (!a->used)
        a->split = o->split;
    uint64_t at = (uint64_t)a->split + a->used;
    if (at > o->room || n > o->room - at)
        fail("slice data past object run");
    a->used += padded((uint32_t)n);
    a->allocated += n;
    return (uintptr_t)o->value + at;
}

static void     begin(void);
static int64_t  tx[SYS_TX_SPACES_MAX], retired[SYS_TX_DELETES_MAX];
static uint32_t ntx, nret;

static void finish(uint32_t flags) {
    if (kvt_commit(&table, KV_WRITER) <= 0)
        fail("commit: the table refused the transaction");
    writing = false;
    tx[0] = cell_store_handle();
    int64_t result = cell_commit_delete(tx, ntx + 1, retired, nret, flags);
    if (result == SYS_E_FULL)
        fail("commit: the store has no room for the transaction");
    if (result <= 0)
        fail("commit: Bedrock refused the store's commit");
    ntx = nret = 0;
}

static void retire(int64_t* old) {
    if (!*old)
        return;
    if (nret == SYS_TX_DELETES_MAX)
        fail("commit: too many objects to retire in one commit");
    retired[nret++] = *old;
    *old = 0;
}

static void stage(struct object* o) {
    if (!writing)
        begin();
    uint32_t end = HEAD + padded(o->n);
    memset(entry, 0, end);
    entry[0] = o->owns ? ROOT_OWNED : ROOT_VERSION;
    entry[1] = 1;
    entry[2] = (uint8_t)o->n;
    entry[3] = (uint8_t)(o->n >> 8);
    entry[4] = 16;
    memcpy(entry + 8, o->hash, 32);
    memcpy(entry + HEAD, o->shape, o->n);
    memcpy(entry + end, o->id, 16);
    int64_t e = kvt_put(&table, KV_WRITER, (const uint8_t*)o->key, o->len, entry, end + 16);
    if (e == KV_E_FULL)
        invalid(o->key, "the store has no room for its commit");
    if (e)
        invalid(o->key, "the table refused its commit");
    cell_assert(ntx + 1 < SYS_TX_SPACES_MAX);
    tx[++ntx] = o->handle;
    retire(&o->old);
}

/* Fixed-size roots a development start dropped. The first commit of each
 * replaces its entry without reading it and retires an object it named. */
static struct {
    const uint8_t* place;
    int64_t        old;
} dropped[1024]; /* input.Program.globals */
static uint32_t drops;

static void drop_entry(
    const char*             key,
    uint32_t                len,
    const char*             label,
    const struct document*  d,
    const struct kvt_entry* e,
    const uint8_t*          place,
    const char*             other) {
    drop(key, len, label, d->owned, other);
    if (binding)
        return; /* never committed here */
    cell_assert(drops < sizeof dropped / sizeof dropped[0]);
    dropped[drops].place = place;
    if (e->value[0] == ROOT_VERSION && e->value[1] == 1) {
        uint64_t id[2];
        memcpy(id, e->value + e->value_len - 16, sizeof id);
        dropped[drops].old = previous(key, id);
    }
    drops++;
}

/* Whether this is the first commit of a dropped root. */
static bool replace_entry(const uint8_t* place) {
    for (uint32_t i = 0; i < drops; i++) {
        if (dropped[i].place != place)
            continue;
        retire(&dropped[i].old);
        dropped[i] = dropped[--drops];
        dropped[drops].old = 0;
        return true;
    }
    return false;
}

static void startup(void) {
    if (!object_count)
        return;
    cell_assert(object_count <= object_roots);
    /* As in lang/croot.c, leave half the mapping budget to children. */
    uint64_t slots = SYS_SPACE_SLOTS - KV_BLOCKS_MAX;
    if (children)
        slots -= slots / 2;
    slots /= object_roots;
    for (uint32_t i = 0; i < object_count; i++) {
        struct object* o = &objects[i];
        if (o->guard >= slots)
            invalid(o->key, "its elements are larger than its share of the space slots");
        o->room = (slots - o->guard) * SYS_BLOCK_SIZE;
        if (!o->found)
            continue;
        const char* other = convert(o);
        if (!other)
            continue;
        drop(o->key, o->len, (const char*)o->shape + o->n, o->owned, other);
        if (o->handle > 0)
            cell_assert(!cell_space_close(o->handle));
        if (!o->bound)
            o->old = previous(o->key, o->id);
        o->found = false;
        o->dropped = true;
    }
    if (binding && objects[object_count - 1].bound && !empty) {
        struct sys_space_info end;
        uint64_t              va = cell_space_reserve(binding, 1);
        if (!va || cell_space_snapshot_at(binding, 0, 1, va, &end) < 0
            || end.generation != revision.generation)
            fail("persist: binding changed while reading objects");
        cell_space_unmap(binding);
    }
    for (uint32_t i = 0; i < object_count; i++)
        mount(&objects[i], slots);
    for (uint32_t i = 0; i < object_count; i++) {
        if (!objects[i].publish)
            continue;
        if (nret == SYS_TX_DELETES_MAX)
            finish(0);
        stage(&objects[i]);
    }
    if (writing)
        finish(0);
}

static void commit_object(const uint8_t* place) {
    for (uint32_t i = 0; i < object_count; i++) {
        struct object* o = &objects[i];
        if (o->place != place)
            continue;
        cell_assert(!o->bound);
        if (o->sliced) {
            cell_assert(!schema_parse(&program, o->shape, o->n));
            o->base->dead = check_slices(o, &program, o->base, o->room, o->room, false);
        }
        stage(o);
        return;
    }
    fail("commit: unknown object");
}

void app_root_read(
    uint8_t*       place,
    const char*    key,
    uint32_t       len,
    const uint8_t* schema,
    uint32_t       n,
    uint32_t       size,
    uint32_t       slot,
    int64_t        left) {
    if (slot != UINT32_MAX)
        check_program(schema, n, size, slot);
    else {
        cell_assert(size && size <= CELL_RUNS_MAX / 2 && (!object_roots || object_roots == size));
        object_roots = size;
    }
    if (!table.s && !empty) {
        kvt_attach(&table, binding ? &snapshot : cell_store());
        reader = kv_begin_read(table.s, 0);
        if (reader < 0)
            fail("persist: the table cannot be read\n");
        struct kvt_info info;
        int64_t         tree = kvt_info(&table, reader, &info);
        if (tree == KV_E_INVALID) {
            struct kv_cursor cursor;
            if (kv_seek(table.s, reader, &cursor, NULL, 0) != KV_E_NOTFOUND)
                fail("persist: root 0 of the store holds entries and is no tree\n");
            empty = true;
        } else if (tree)
            fail("persist: the table's tree cannot be read\n");
    }
    if (slot == UINT32_MAX)
        inspect(place, key, len, schema, n);
    else if (!empty) {
        struct document  old;
        struct kvt_entry e;
        const char*      other = lookup(reader, key, len, &old, &e);
        uint32_t         used = size;
        if (old.value) {
            struct schema_conv result;
            uint64_t           cap = slot ? KVT_VALUE_MAX - HEAD - padded(n) : size;
            int64_t            r = schema_convert(
                &stored, old.value, old.size, &program, place, cap, 0, key, why, &result);
            if (r == SCHEMA_E_UNKNOWN)
                other = why;
            else if (r == SCHEMA_E_LIMIT)
                other = "its converted value exceeds its holder";
            else if (r || schema_check(&program, place, result.end))
                invalid(key, "its entry is not a value of its type");
            else {
                used = (uint32_t)result.end;
                other = old.retain ? retainable(key, old) : NULL;
            }
        }
        if (other) {
            drop_entry(key, len, (const char*)schema + n, &old, &e, place, other);
            memset(place, 0, size);
            used = size;
        }
        if (slot)
            ((uint64_t*)place)[-1] = (uintptr_t)place + padded(used);
    }
    if (left <= 0 && table.s && kv_end_read(table.s, reader))
        fail("persist: the table's reader does not end\n");
    if (!left && !binding)
        startup();
}

static void begin(void) {
    int64_t w = kvt_begin_write(&table, 0, kvt_now_ms(cell_time()));
    if (w == KV_E_INVALID) {
        uint8_t  key[SHA256_SIZE];
        uint64_t replica;
        cell_store_tree_key(key, &replica);
        if (kvt_init(&table, 0, key, replica, KVT_BRANCH_FACTOR) != 0)
            fail("commit: root 0 of the store is no tree and cannot become one\n");
        w = kvt_begin_write(&table, 0, kvt_now_ms(cell_time()));
    }
    if (w == KVT_E_CLOCK)
        fail("commit: the table's clock has no successor this millisecond\n");
    if (w == KV_E_BUSY)
        fail("commit: the table's writer is open\n");
    if (w == KV_E_READONLY)
        fail("commit: the store is mapped without WRITE\n");
    if (w != KV_WRITER)
        fail("commit: the table's tree cannot be read\n");
    writing = true;
}

/* Old and replacement tails may overlap in field order. Construct
 * the union with both tails in scratch space, then compact it once. */
static uint32_t pack(const char* key, const uint8_t* place, uint64_t used, struct document old) {
    const struct schema* target = &program;
    const uint8_t*       src = place;
    int64_t              handle = -1;
    if (old.retain) {
        const char* other = unite(key);
        if (other)
            invalid(key, other);
        target = &merged;
        uint64_t capacity = 2u * (uint64_t)KVT_VALUE_MAX;
        handle = cell_mem_create((capacity + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE);
        uint8_t* work = handle < 0 ? NULL : cell_mem_map(handle, NULL);
        if (!work)
            invalid(key, "no Memory for retained entry\n");
        struct schema_conv prior;
        if (schema_convert(
                &stored, old.value, old.size, target, work, KVT_VALUE_MAX, 0, key, why, &prior)
            || schema_convert_tail(
                &program,
                place,
                used,
                target,
                work,
                capacity,
                prior.end,
                SCHEMA_KEEP_OWNERS,
                key,
                why,
                NULL))
            invalid(key, "cannot overlay retained entry\n");
        src = work;
        used = capacity;
    }
    uint32_t           start = HEAD + padded(target->len);
    struct schema_conv result;
    if (schema_convert(target, src, used, target, NULL, INT64_MAX, 0, key, why, &result))
        invalid(key, why);
    if (result.end > KVT_VALUE_MAX - start) {
        uint64_t bytes = result.end + start - HEAD;
        char     text[80] = "value and padded schema are ";
        size_t   pos = sizeof "value and padded schema are " - 1;
        char     digits[20];
        size_t   i = 0;
        do {
            digits[i++] = (char)('0' + bytes % 10);
            bytes /= 10;
        } while (bytes);
        while (i)
            text[pos++] = digits[--i];
        memcpy(text + pos, " bytes: nothing committed", sizeof " bytes: nothing committed");
        invalid(key, text);
    }
    uint32_t count = (uint32_t)result.end;
    memset(entry, 0, start + count);
    entry[0] = target->nodes[1].owns ? ROOT_OWNED : ROOT_VERSION;
    entry[2] = (uint8_t)target->len;
    entry[3] = (uint8_t)(target->len >> 8);
    memcpy(entry + 4, &count, 4);
    sha256(target->bytes, target->len, entry + 8);
    memcpy(entry + HEAD, target->bytes, target->len);
    if (schema_convert(target, src, used, target, entry + start, count, 0, key, why, NULL)
        || schema_check(target, entry + start, count))
        invalid(key, "invalid retained value: nothing committed\n");
    if (handle >= 0)
        cell_assert(cell_cap_drop(handle) == 0);
    return start + count;
}

void app_commit(
    const uint8_t* place,
    const char*    key,
    uint32_t       len,
    const uint8_t* schema,
    uint32_t       n,
    uint32_t       size,
    uint32_t       slot,
    int64_t        left) {
    if (slot == UINT32_MAX) {
        commit_object(place);
        if (!left)
            finish(SYS_COMMIT_SYNC);
        return;
    }
    check_program(schema, n, size, slot);
    uint64_t used = size;
    if (slot) {
        used = ((const uint64_t*)place)[-1] - (uintptr_t)place;
        uint64_t live;
        if (used > SYS_DATA_STACK_SIZE - 8)
            invalid(key, "invalid slice holder: nothing committed\n");
        int64_t r = schema_check_holder(&program, place, used, size, NULL, 0, &live);
        if (r == SCHEMA_E_ORDER) {
            uint64_t bytes = (used - size + 63) / 64;
            int64_t  handle = cell_mem_create(
                (bytes + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE);
            uint8_t* marks = handle < 0 ? NULL : cell_mem_map(handle, NULL);
            if (!marks)
                invalid(key, "no Memory for holder extents\n");
            r = schema_check_holder(&program, place, used, size, marks, bytes, &live);
            cell_assert(cell_cap_drop(handle) == 0);
        }
        if (r)
            invalid(key, "invalid slice holder: nothing committed\n");
    } else if (schema_check(&program, place, size))
        invalid(key, "a link in it lands on no value of its type: nothing committed\n");
    if (!writing)
        begin();
    struct document  old = { 0 };
    struct kvt_entry stale;
    if (!replace_entry(place)) {
        const char* other = lookup(KV_WRITER, key, len, &old, &stale);
        if (other)
            invalid(key, other);
    }
    uint32_t total = pack(key, place, used, old);
    int64_t  e = kvt_put(&table, KV_WRITER, (const uint8_t*)key, len, entry, total);
    if (e != 0) {
        cell_write("persist ", 8);
        cell_write(key, len);
        fail(
            e == KV_E_FULL ? ": the store has no room for its commit\n"
                           : ": the table refused its commit\n");
    }
    if (!left)
        finish(SYS_COMMIT_SYNC);
}

/* cell_obj_open retains the descriptor while a child is touched. The
 * compiler's layout index and the schema bytes are stable for the whole
 * program. A schema's digest, never that index, identifies it on disk. */
static struct cell_obj_type* payload(
    const uint8_t* schema, uint32_t n, uint32_t id, uint32_t stride) {
    static struct cell_obj_type types[1280]; /* layout.TYPES */
    cell_assert(id < sizeof types / sizeof types[0] && !schema_parse(&program, schema, n));
    const struct schema_node* item = &program.nodes[1];
    cell_assert(!item->owns && !item->slices && !!item->var == !!stride);
    struct cell_obj_type* type = &types[id];
    if (!type->schema) {
        type->schema = schema;
        type->schema_len = n;
        type->size = item->var ? 0 : item->size;
        type->guard = item->var ? 1 + stride / SYS_BLOCK_SIZE : 0;
        sha256(schema, n, type->hash);
    } else
        cell_assert(type->schema_len == n && !memcmp(type->schema, schema, n));
    return type;
}

void app_object_new(
    uint32_t            root,
    struct cell_obj_id* field,
    const uint8_t*      schema,
    uint32_t            n,
    uint32_t            id,
    uint32_t            stride,
    const void*         src) {
    const struct cell_obj_type* type = payload(schema, n, id, stride);
    int64_t                     size = schema_value_prefix(&program, src, SYS_DATA_STACK_SIZE, 1);
    cell_assert(size >= 0 && (uint64_t)size <= SYS_DATA_STACK_SIZE);
    cell_obj_new(root, field, type, src, (uint64_t)size);
}

void app_object_open(
    uint32_t            root,
    struct cell_obj_id* field,
    const uint8_t*      schema,
    uint32_t            n,
    uint32_t            id,
    uint32_t            stride,
    int64_t*            dst) {
    dst[1] = cell_obj_open(root, field, payload(schema, n, id, stride));
    dst[0] = dst[1] > 0;
}

int64_t app_cap_drop(int64_t);

/* Open child indices start at one. A Bedrock handle always carries
 * a nonzero generation and a coroutine handle is negative. */
int64_t app_owner_drop(int64_t h) {
    if (h <= 0 || SYS_HANDLE_GENERATION(h))
        return app_cap_drop(h);
    cell_obj_drop(h);
    return 1;
}

/* Stage the selected documents first. Include replacements, moves and
 * retirements atomically in the same transaction as their parents. */
void app_owner_commit(
    const uint8_t* place,
    const char*    key,
    uint32_t       len,
    const uint8_t* schema,
    uint32_t       n,
    uint32_t       size,
    uint32_t       slot,
    uint64_t       group) {
    static uint32_t roots[1024], count; /* input.Program.globals */
    cell_assert(count < sizeof roots / sizeof roots[0]);
    roots[count++] = (uint32_t)(group >> 16);
    app_commit(place, key, len, schema, n, size, slot, 1);
    if (!(group & 65535)) {
        uint32_t total = ntx + 1; /* tx[0] is the store itself */
        cell_obj_prepare(roots, count, tx, &total, retired, &nret);
        ntx = total - 1;
        finish(SYS_COMMIT_SYNC);
        cell_obj_committed();
        count = 0;
    }
}
