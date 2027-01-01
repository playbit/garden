/* A prepared entry is a row in a single immutable selection. The row's
 * ordinary object holds count its owners, including pending messages and
 * running cells, plus one for the table itself. Direct bits own nothing.
 * See docs/system.md, Executable lifetime. */
#include "bedrock/program.h"
#include "bedrock/mailbox.h"
#include "bedrock/mem.h"
#include "lib/sha256.h"

/* Index only live objects, by the first byte of B. One-based links.
 * A digest bucket is a hint, never a choice by P. */
static uint32_t images[256], selections[256];
_Static_assert(
    SYS_SELECTION_MAX == 64 && SYS_SELECTION_MAX <= OBJECTS_AHEAD,
    "one visited word and one object reservation per selection");

static struct program_image* image(uint32_t ref) {
    struct object* o = object_at(ref - 1);
    if (o->kind != SYS_OBJ_IMAGE)
        bedrock_die("bug: missing prepared image");
    return &o->image;
}

static struct program_row* row(uint32_t ref) {
    struct object* o = object_at(ref - 1);
    if (o->kind != SYS_OBJ_PROGRAM)
        bedrock_die("bug: missing selection entry");
    return &o->row;
}

static void trailer(const struct program_image* p, struct sys_program* out) {
    memcpy(out, object_at(p->memory)->host + p->size - sizeof *out, sizeof *out);
}

/* Bare launch holds Bedrock-owned bytes before any cell runs. For a
 * live request, the stopped init task holds READ on the frozen bytes
 * and the caller rechecks ownership after we reacquire the lock. */
static bool program_verify(const struct program_binary* p, const uint8_t expected[32]) {
    const uint8_t* bytes = object_at(p->object)->host;
    uint8_t        digest[32];
    cell_handoff_off();
    bedrock_unlock();
    sha256(bytes, p->size, digest);
    bool match = !memcmp(digest, expected, 32);
    bedrock_lock();
    return match;
}

static uint32_t find_image(const struct sys_image_id* id, bool content) {
    for (uint32_t i = images[id->binary[0]]; i; i = image(i)->chain) {
        const struct program_image* p = image(i);
        if (!memcmp(&p->id, id, sizeof *id) && (p->blocks == 0) == content)
            return i;
    }
    return 0;
}

static void record_image(
    uint32_t n, const struct sys_image_id* id, const struct program_binary* p) {
    uint32_t* bucket = &images[id->binary[0]];
    object_hold(p->object, SYS_RIGHT_READ);
    object_at(n)->image = (struct program_image){
        .id = *id,
        .memory = p->object,
        .size = (uint32_t)p->size,
        .blocks = p->blocks,
        .assets = p->assets,
        .runtime = p->runtime,
        .runtime_size = p->runtime_size,
        .chain = *bucket
    };
    if (p->runtime)
        object_hold(p->runtime - 1, SYS_RIGHT_READ);
    *bucket = n + 1;
}

/* No cell is running yet. The line supplies frozen Bedrock-owned Memory,
 * never a cell's allocation or a private blob table. Return a held Image. */
uint32_t program_boot_image(
    uint32_t memory, uint64_t size, const uint8_t digest[32], bool content) {
    struct program_binary p = { .object = memory, .size = size };
    if (!size || size > SYS_PROGRAM_SIZE_MAX
        || (!content && (!cell_program_read(&p, NULL) || p.asset_table)))
        bedrock_die("select: invalid program interface or unbound resources");
    if (!program_verify(&p, digest))
        bedrock_die("select: binary digest mismatch");
    struct sys_image_id id;
    memcpy(id.binary, digest, 32);
    memcpy(id.code, content ? digest : p.interface.key.code, 32);
    uint32_t ref = find_image(&id, content);
    if (!ref) {
        if (!objects_room(NULL, 1))
            bedrock_die("select: no room for image");
        ref = object_create_program(SYS_OBJ_IMAGE, OBJECT_OWNER_BEDROCK, NULL) + 1;
        record_image(ref - 1, &id, &p);
    }
    object_hold(ref - 1, SYS_RIGHT_READ);
    return ref;
}

/* The runtime artifact an Image is linked against, when that is not
 * Bedrock's own. cell_program_read matches its digest to the binary's. */
static int64_t image_runtime(
    struct cell*           c,
    uint64_t               handle,
    uint64_t               size,
    struct program_binary* p,
    struct vm_runtime*     v) {
    int64_t r = cell_runtime_read(c, handle, size, v);
    if (r < 0)
        return r;
    uint32_t object = cap_lookup(&c->caps, handle, SYS_OBJ_MEMORY)->object;
    if (object_at(object)->owner != c->charged || object_at(object)->bound)
        return SYS_E_RIGHTS;
    p->runtime = object + 1;
    p->runtime_size = (uint32_t)size;
    return 0;
}

/* One frozen image per B and kind, with its checked bindings. Only
 * init can request reuse, after authorizing the exact build result. */
static int64_t prepare_image(struct cell* c, const struct sys_slot* s) {
    struct sys_image_id id;
    if (!cell_in_ram(c, s->b, sizeof id))
        return SYS_E_BOUNDS;
    memcpy(&id, cell_ram_at(c, s->b), sizeof id);
    bool     content = s->f == SYS_IMAGE_CONTENT;
    uint64_t runtime = content ? 0 : s->f, runtime_size = s->d >> SYS_IMAGE_RUNTIME_SHIFT;
    if (!runtime != !runtime_size || (content && (s->e || memcmp(id.code, id.binary, 32))))
        return SYS_E_INVALID;
    uint32_t live = find_image(&id, content);
    if (live) {
        if (s->c || s->d || s->e || runtime)
            return SYS_E_INVALID; /* never ignore a supplied image or asset grant */
        return cell_cap_give(c, live - 1, SYS_RIGHT_READ);
    }
    if (!s->c)
        return s->d || s->e || runtime ? SYS_E_INVALID : 0;
    struct cap* k = cap_lookup(&c->caps, s->c, SYS_OBJ_MEMORY);
    if (!k || !(k->rights & SYS_RIGHT_READ))
        return SYS_E_RIGHTS;
    const struct object* mem = object_at(k->object);
    if (mem->owner != c->charged || mem->writers || mem->bound)
        return SYS_E_RIGHTS;
    struct program_binary p = { .object = k->object, .size = (uint32_t)s->d };
    if (!p.size || p.size > SYS_PROGRAM_SIZE_MAX || p.size > mem->size)
        return SYS_E_INVALID;
    struct vm_runtime version = { 0 };
    if (runtime) {
        int64_t r = image_runtime(c, runtime, runtime_size, &p, &version);
        if (r < 0)
            return r;
    }
    if (!content
        && (!cell_program_read(&p, runtime ? &version : NULL)
            || memcmp(p.interface.key.code, id.code, 32)))
        return SYS_E_INVALID;
    if (!!p.asset_table != !!s->e || s->e == s->c || !program_verify(&p, id.binary)
        || object_at(p.object)->owner != c->charged
        || (runtime && object_at(p.runtime - 1)->owner != c->charged))
        return SYS_E_INVALID;
    /* A message may have taken the last slot while the lock was out. */
    if (cell_cap_reserve(c, 1) < 0 || !objects_room(cell_share(c), 1))
        return SYS_E_FULL;
    uint32_t n = object_create_program(SYS_OBJ_IMAGE, c->charged, cell_share(c));
    if (s->e) {
        int64_t r = cell_program_asset_install(c, &p, s->e);
        if (r < 0) {
            object_free(n, cell_share(c));
            return r;
        }
    }
    record_image(n, &id, &p);
    return cell_cap_give(c, n, SYS_RIGHT_READ);
}

/* Breadth first in a bit set. A bit is removed from pending at most once,
 * including through diamonds, cycles and self edges. */
static uint64_t reachable(const uint64_t direct[SYS_SELECTION_MAX], uint32_t entry) {
    uint64_t pending = UINT64_C(1) << entry, seen = 0;
    while (pending) {
        uint32_t i = (uint32_t)__builtin_ctzll(pending);
        seen |= UINT64_C(1) << i;
        pending = (pending | direct[i]) & ~seen;
    }
    return seen;
}

static int64_t check_rows(const struct sys_program_row rows[], uint32_t count, bool native_root) {
    bool scope_only = !image((uint32_t)rows[0].image)->blocks;
    if (scope_only && !native_root)
        return SYS_E_INVALID;
    uint64_t reached = 1; /* rows are in order of first discovery */
    uint64_t all = UINT64_MAX >> (SYS_SELECTION_MAX - count);
    for (uint32_t i = 0; i < count; i++) {
        const struct program_image* p = image((uint32_t)rows[i].image);
        if (!(reached & (UINT64_C(1) << i)) || (rows[i].direct & ~all)
            || (scope_only && (rows[i].direct & 1)) || (i && !p->blocks && rows[i].direct))
            return SYS_E_INVALID;
        for (uint32_t j = 0; j < i; j++) {
            if (!memcmp(image((uint32_t)rows[j].image)->id.code, p->id.code, 32))
                return SYS_E_INVALID;
        }
        reached |= rows[i].direct;
    }
    return 0;
}

/* The order, direct edges and exact typed B values together identify a
 * selection, even when a surviving descendant has let go of the root. */
static bool matches(uint32_t entry, const struct sys_program_row rows[], uint32_t count) {
    for (uint32_t i = 0; i < count; i++) {
        if (!entry)
            return false;
        const struct program_row*   r = row(entry);
        const struct program_image* p = image((uint32_t)rows[i].image);
        if (r->direct != rows[i].direct || r->content != !p->blocks
            || memcmp(r->binary, p->id.binary, 32))
            return false;
        entry = r->next;
    }
    return !entry;
}

/* Reserve all rows before linking any. The table owns one hold per row
 * until its last external owner disappears. No per-edge allocations. */
static uint32_t make_rows(uint32_t owner, const struct sys_program_row rows[], uint32_t count) {
    if (!objects_room(share_of(owner), count))
        return 0;
    uint32_t first = 0, *link = &first;
    for (uint32_t i = 0; i < count; i++) {
        uint32_t n = object_create_program(SYS_OBJ_PROGRAM, owner, share_of(owner));
        object_hold(n, SYS_RIGHT_READ);
        *link = n + 1;
        struct program_row*         r = &object_at(n)->row;
        const struct program_image* p = image((uint32_t)rows[i].image);
        memcpy(r->binary, p->id.binary, 32);
        r->content = !p->blocks;
        r->direct = rows[i].direct;
        r->index = i;
        r->first = first;
        link = &r->next;
    }
    uint32_t* bucket = &selections[row(first)->binary[0]];
    row(first)->chain = *bucket;
    *bucket = first;
    return first;
}

static int64_t select_rows(uint32_t owner, const struct sys_program_row rows[], uint32_t count) {
    int64_t status = check_rows(rows, count, owner == OBJECT_OWNER_BEDROCK);
    if (status < 0)
        return status;
    uint32_t first = selections[image((uint32_t)rows[0].image)->id.binary[0]];
    while (first && !matches(first, rows, count)) /* Bound: selections in the bucket */
        first = row(first)->chain;
    if (!first)
        first = make_rows(owner, rows, count);
    if (!first)
        return SYS_E_FULL;
    struct program_row* root = row(first);
    if (!root->scope) {
        /* Every row is reachable from the root. Restore only absent backing. */
        uint32_t entry = first;
        for (uint32_t i = 0; i < count; i++) {
            struct program_row* r = row(entry);
            if (!r->image) {
                r->image = (uint32_t)rows[i].image;
                object_hold(r->image - 1, SYS_RIGHT_READ);
            }
            entry = r->next;
        }
        root->scope = UINT64_MAX >> (SYS_SELECTION_MAX - count);
    }
    return first;
}

uint32_t program_boot_select(const struct sys_program_row rows[], uint32_t count) {
    int64_t first = select_rows(OBJECT_OWNER_BEDROCK, rows, count);
    if (first < 0)
        bedrock_die("select: invalid or oversized selection");
    program_acquire((uint32_t)first - 1);
    for (uint32_t i = 0; i < count; i++)
        program_release((uint32_t)rows[i].image - 1, SYS_RIGHT_READ);
    return (uint32_t)first;
}

static int64_t select_program(struct cell* c, const struct sys_slot* s) {
    struct sys_program_row rows[SYS_SELECTION_MAX];
    struct sys_program_key key;
    if (!s->c || s->c > SYS_SELECTION_MAX || s->e || s->f)
        return SYS_E_INVALID;
    uint32_t count = (uint32_t)s->c;
    if (!cell_in_ram(c, s->b, count * sizeof rows[0]) || !cell_in_ram(c, s->d, sizeof key))
        return SYS_E_BOUNDS;
    memcpy(rows, cell_ram_at(c, s->b), count * sizeof rows[0]);
    memcpy(&key, cell_ram_at(c, s->d), sizeof key);
    for (uint32_t i = 0; i < count; i++) {
        struct cap* k = cap_lookup(&c->caps, rows[i].image, SYS_OBJ_IMAGE);
        if (!k || !(k->rights & SYS_RIGHT_READ))
            return SYS_E_RIGHTS;
        rows[i].image = k->object + 1;
    }
    if (!image((uint32_t)rows[0].image)->blocks)
        return SYS_E_INVALID;
    struct sys_program t;
    trailer(image((uint32_t)rows[0].image), &t);
    if (memcmp(&t.key, &key, sizeof key))
        return SYS_E_INVALID;
    int64_t first = select_rows(c->charged, rows, count);
    if (first < 0)
        return first;
    return cell_cap_give(c, (uint32_t)first - 1, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
}

int64_t op_program_prepare(struct cell* c, const struct sys_slot* s) {
    struct cap* k = cap_lookup(&c->caps, s->a, SYS_OBJ_INSTANCE);
    if (c != bedrock_init_cell || !k || !(k->rights & SYS_RIGHT_WRITE))
        return SYS_E_RIGHTS;
    if (cell_cap_reserve(c, 1) < 0)
        return SYS_E_FULL;
    return s->op == SYS_OP_PROGRAM_IMAGE ? prepare_image(c, s) : select_program(c, s);
}

/* An admitted child can only narrow a live owner's scope, so it already
 * has backing. Only the first owner needs to walk this entry's edges. */
void program_acquire(uint32_t entry) {
    struct program_row* r = row(entry + 1);
    if (!r->scope) {
        uint64_t direct[SYS_SELECTION_MAX];
        for (uint32_t i = r->first; i; i = row(i)->next)
            direct[row(i)->index] = row(i)->direct;
        r->scope = reachable(direct, r->index);
    }
    object_hold(entry, SYS_RIGHT_READ);
}

static void release_image(uint32_t ref) {
    struct program_image* p = image(ref);
    (void)object_release(ref - 1, SYS_RIGHT_READ);
    if (!object_unheld(ref - 1))
        return;
    uint32_t* link = &images[p->id.binary[0]];
    while (*link != ref) /* Bound: images in the bucket */
        link = &image(*link)->chain;
    *link = p->chain;
    mailbox_release_memory(p->memory);
    if (p->assets)
        mailbox_release_memory(p->assets - 1);
    if (p->runtime)
        mailbox_release_memory(p->runtime - 1);
    object_free(ref - 1, share_of(object_at(ref - 1)->owner));
}

void program_release(uint32_t object, uint32_t rights) {
    if (object_at(object)->kind == SYS_OBJ_IMAGE) {
        release_image(object + 1);
        return;
    }
    (void)object_release(object, rights);
    if (object_at(object)->holds != 1)
        return; /* another owner of this same entry */
    struct program_row* r = row(object + 1);
    r->scope = 0;
    uint32_t first = r->first;
    uint64_t live = 0;
    for (uint32_t i = first; i; i = row(i)->next)
        live |= row(i)->scope;
    if (!live) {
        uint32_t* link = &selections[row(first)->binary[0]];
        while (*link != first) /* Bound: selections in the bucket */
            link = &row(*link)->chain;
        *link = row(first)->chain;
    }
    for (uint32_t i = first; i;) { /* Bound: SYS_SELECTION_MAX */
        struct program_row* p = row(i);
        uint32_t            next = p->next;
        if (p->image && !(live & (UINT64_C(1) << p->index))) {
            release_image(p->image);
            p->image = 0;
        }
        if (!live) {
            (void)object_release(i - 1, SYS_RIGHT_READ);
            object_free(i - 1, share_of(object_at(i - 1)->owner));
        }
        i = next;
    }
}

/* Read the exact entry held by a Program or found in a live scope. */
static int64_t program_read(uint32_t object, struct program_binary* out) {
    const struct program_row* r = row(object + 1);
    if (r->content)
        return SYS_E_INVALID;
    const struct program_image* p = image(r->image);
    *out = (struct program_binary){
        .object = p->memory,
        .size = p->size,
        .blocks = p->blocks,
        .assets = p->assets,
        .runtime = p->runtime,
        .runtime_size = p->runtime_size
    };
    trailer(p, &out->interface);
    return object;
}

int64_t program_lookup(struct cell* c, const struct sys_cell_spawn* a, struct program_binary* out) {
    if (a->binary) {
        struct cap* k = cap_lookup(&c->caps, a->binary, SYS_OBJ_PROGRAM);
        if (!k || !(k->rights & SYS_RIGHT_READ))
            return SYS_E_RIGHTS;
        if (memcmp(a->key.code, (const uint8_t[32]){ 0 }, 32))
            return SYS_E_INVALID;
        return program_read(k->object, out);
    }
    const struct program_row* owner = row(c->program);
    for (uint32_t i = owner->first; i; i = row(i)->next) {
        const struct program_row* r = row(i);
        if (!(owner->scope & (UINT64_C(1) << r->index)) || r->content)
            continue;
        if (!memcmp(image(r->image)->id.code, a->key.code, 32))
            return program_read(i - 1, out);
    }
    return SYS_E_INVALID;
}
