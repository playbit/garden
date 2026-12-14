/* A1, docs/bedrock_plan.md. One record is four bytes (op, tables, slot, arg);
 * ignore a trailing partial record. The low nibble of op selects:
 *
 *   0 end/start the selected table       8 make Cell
 *   1 grow it one step                   9 make Clipboard
 *   2 make Memory                       10 look up a handle
 *   3 make both Channel ends            11 drop
 *   4 make Space                        12 clone to the destination
 *   5 make Display                      13 move to the destination
 *   6 make Input                        14 move into the mailbox
 *   7 make Instance                     15 take its oldest cap into the table
 *
 * Three tables start live, table 2 one allocation from generation wrap.
 * Each may grow to three steps. Tables 0 and 2 share a two-block quota,
 * table 1 has another. tables % 3 selects the source (the receiving table
 * for take), tables / 3 % 3 the destination. Select the first live slot
 * at or after 1 + slot % (top - 1), wrapping. Clone requires DUPLICATE,
 * move requires TRANSFER. Keep source rights masked by arg, or all source
 * rights if bit 7 is set. Push moves one cap into a real queue on a pair
 * held by Bedrock. Table 0 starts counted ahead on the mailbox's receiving
 * end. The table ends while Bedrock still holds its first RECV cap. Take
 * installs the oldest message's cap with the rights it carries.
 *
 * New slots have READ, WRITE and DELEGATE. Channels use SEND and RECV
 * in place of READ and WRITE. Cell has just WRITE and TRANSFER.
 * For Memory, slot % 6 selects page, align + page, block - align, block,
 * block + page or 2 blocks + page (the corresponding SYS_* sizes).
 * Channel depth is arg % (SYS_CHANNEL_DEPTH + 1), bit 7 counts the cell
 * ahead on the first endpoint. Space ids increase from zero, bit 7 gives
 * SNAPSHOT in place of WRITE. A Space object is Bedrock's, and each capability
 * to it is one object of the share of the table that holds it, a share
 * holding its objects' entries and queues with its Memory and its tables
 * (bedrock/cap.h, share_held): made,
 * cloned or taken into a share with no room is SYS_E_FULL, a move takes
 * its charge to the destination's share, and a push leaves it on the
 * pushing table's share until the take, which refuses it with SYS_E_FULL
 * and releases it when the taker's share has no room. Cell uses the table index and slot + 1 as
 * its incarnation. Lookup tries the selected handle in the destination,
 * at the next generation for arg bit 7, with kind arg % 9 (zero is any).
 *
 * The answer is the new handle (first end for Channel), lookup rights
 * (zero for a miss), close flags on drop, or message sequence on push
 * (relative to the stream's start). Toggle and grow return zero on
 * success. Unavailable operands return SYS_E_INVALID, insufficient room
 * SYS_E_FULL, insufficient rights SYS_E_RIGHTS. Hash each signed answer
 * as eight little-endian bytes with FNV-1a-64. The seed generator and
 * its two boundary cases are at the foot of this file.
 */
#include "bedrock/cap.h"
#include "bedrock/host.h"
#include "bedrock/test/host.h"

#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

/* This test links the capability table without the cells: only the share
 * and the shares it hangs from can run out, and no stack alias is there
 * to reclaim (bedrock/cell.c). */
bool cell_share_fits(const struct share* share, uint64_t limit, uint64_t bytes) {
    return bytes <= limit && share_held(share) <= limit - bytes
        && share_chain_fits(share->parent, bytes);
}

enum { TABLES = 3, SHARES = 2, BLOCK_LIMIT = 2, TOP_LIMIT = 3 * CAP_STEP, STREAM_OPS = 1024 };
/* More entries than a stream makes: two an op at the most, and the transport's. */
enum { OBJECTS = 4 * STREAM_OPS };

/* A share's limit, in blocks (bedrock/cell.c): the fixture's are BLOCK_LIMIT. */
uint32_t cell_ram_limit(const struct share* share) {
    return share->limit;
}

static bool fits(const struct share* share, uint64_t bytes) {
    return cell_share_fits(share, BLOCK_LIMIT * SYS_BLOCK_SIZE, bytes);
}
enum operation { TOGGLE, GROW, MAKE_FIRST, MAKE_LAST = 9, LOOKUP, DROP, CLONE, MOVE, PUSH, POP };
enum { TRANSPORT_RIGHTS = SYS_RIGHT_SEND | SYS_RIGHT_RECV };

/* Takes refused for the taker's share, which seed 3 makes sure of, and
 * Space capabilities refused for their maker's, which seed 1 does. */
static uint32_t refused;
static uint32_t refused_spaces;

/* A failed check identifies the record to replay in the seed's stream. */
static uint32_t       seed_now;
static size_t         byte_now;
static _Noreturn void fail(const char* expr, int line) {
    fprintf(stderr, "captest: seed %u, byte %zu, line %d: %s\n", seed_now, byte_now, line, expr);
    exit(1);
}
#define CHECK(expr) ((expr) ? (void)0 : fail(#expr, __LINE__))

struct fixture {
    struct cap_table table[TABLES];
    bool             active[TABLES];
    /* Only the rights supplied to cap_alloc, used to audit later writes to
     * live slots. All indices, handles and object counts come from cap.c. */
    uint32_t     granted[TABLES][TOP_LIMIT];
    uint32_t     next_space;
    struct share share[SHARES]; /* table 2 is a child of table 0 */
    /* Addresses returned by object_at on creation stay valid after free.
     * This lets the walk inspect the core's entries, including empty ones. */
    struct object* entry[OBJECTS];
    uint32_t       high;
    uint32_t       transport[2];
    uint64_t       seq_base;
};

struct counts {
    uint32_t holds, senders, receivers, writers, snapshots, records;
};

static void count_cap(struct fixture* f, struct counts* counts, uint32_t id, uint32_t rights) {
    CHECK(id < f->high && f->entry[id] && f->entry[id]->kind && rights);
    struct counts* n = &counts[id];
    n->holds++;
    if (f->entry[id]->kind == SYS_OBJ_CHANNEL) {
        n->senders += (rights & SYS_RIGHT_SEND) != 0;
        n->receivers += (rights & SYS_RIGHT_RECV) != 0;
    }
    if (f->entry[id]->kind == SYS_OBJ_SPACE || f->entry[id]->kind == SYS_OBJ_MEMORY)
        n->writers += (rights & SYS_RIGHT_WRITE) != 0;
    if (f->entry[id]->kind == SYS_OBJ_SPACE)
        n->snapshots += (rights & SYS_RIGHT_SNAPSHOT) != 0;
}

/* A bounded list of distinct free slots of the right length covers them
 * all. Check the same partition for records, including the per-cell and
 * per-receiver lists of live records and slots. */
static uint32_t check_slots(
    struct fixture* f, uint32_t cell, struct counts* counts, struct share* charged) {
    struct cap_table* t = &f->table[cell];
    CHECK(t->top >= CAP_STEP && t->top <= TOP_LIMIT && t->top % CAP_STEP == 0);
    CHECK(t->next_generation && t->next_generation <= SYS_HANDLE_GENERATION_MAX);
    CHECK(!cap_lookup(t, 0, 0) && !cap_lookup(t, SYS_HANDLE(1u, t->top), 0));
    uint32_t free = 0, recv_slots = 0;
    for (uint32_t i = 1; i < t->top; i++) {
        struct cap* k = &t->slots[i];
        if (k->generation == 0) {
            CHECK(!cap_lookup_reserved(t, SYS_HANDLE(0u, i)));
            CHECK(!cap_lookup(t, SYS_HANDLE(1u, i), 0));
            free++;
            continue;
        }
        uint64_t h = SYS_HANDLE(k->generation, i);
        CHECK(k->generation <= SYS_HANDLE_GENERATION_MAX && (uint64_t)cap_handle(t, k) == h);
        struct object* o = object_at(k->object);
        CHECK(k->rights == f->granted[cell][i]);
        for (uint32_t dst = 0; dst < TABLES; dst++) {
            if (!f->active[dst])
                continue;
            struct cap_table* other = &f->table[dst];
            struct cap*       match = i < other->top ? &other->slots[i] : NULL;
            if (match && match->generation != k->generation)
                match = NULL;
            CHECK(cap_lookup(other, h, 0) == match);
        }
        CHECK(cap_lookup(t, h, o->kind) == k && !cap_lookup(t, h, o->kind + 1));
        CHECK(!cap_lookup_reserved(t, h ^ (UINT64_C(1) << SYS_HANDLE_INDEX_BITS)));
        CHECK(!cap_lookup(t, h | (UINT64_C(1) << 63), 0));
        count_cap(f, counts, k->object, k->rights);
        CHECK(k->charged == (o->kind == SYS_OBJ_SPACE)); /* every one a table's op made */
        share_add(charged, SHARE_OBJECTS, k->charged);
        if (o->kind == SYS_OBJ_CHANNEL && (k->rights & SYS_RIGHT_RECV)) {
            CHECK(cap_receiver(t, k)->cell == cell);
            recv_slots++;
        } else {
            CHECK(k->receiver == 0);
        }
    }
    CHECK(t->free == free);
    uint32_t seen = 0;
    for (uint32_t i = t->free_first; i; i = t->slots[i].object) {
        CHECK(i < t->top && !t->slots[i].generation && ++seen <= free);
    }
    CHECK(seen == free);

    return recv_slots;
}

static void check_records(
    struct fixture* f, uint32_t cell, struct counts* counts, uint32_t recv_slots) {
    struct cap_table* t = &f->table[cell];
    uint32_t          made = t->top - 1 + CAP_AHEAD_MAX;
    uint32_t          used = 0, prev = 0, held = 0, ahead = 0;
    for (uint32_t i = t->records_first; i; i = t->records[i - 1].cell_next) {
        CHECK(i <= made && ++used <= made);
        struct receiver* r = &t->records[i - 1];
        CHECK(r->cell == cell && r->cell_prev == prev);
        CHECK(endpoint_receiver_from(object_at(r->object), cell) == r);
        counts[r->object].records++;
        uint32_t slots = 0, last = 0;
        for (uint32_t j = r->slots; j; j = t->slots[j].recv_next) {
            CHECK(j < t->top && ++slots <= recv_slots);
            struct cap* k = &t->slots[j];
            CHECK(k->generation && k->receiver == i && k->recv_prev == last);
            last = j;
        }
        CHECK(slots == r->recv_held);
        if (slots) {
            struct cap* pull = cap_lookup(t, r->pull_handle, SYS_OBJ_CHANNEL);
            CHECK(pull && pull->receiver == i);
        } else {
            CHECK(r->counted == 1 && !r->credit && !r->pull_handle);
            ahead++;
        }
        held += slots;
        prev = i;
    }
    CHECK(held == recv_slots && ahead == t->ahead && ahead <= CAP_AHEAD_MAX);
    uint32_t free = 0;
    for (struct receiver* r = t->receiver_free; r; r = r->next) {
        uintptr_t offset = (uintptr_t)r - (uintptr_t)t->records;
        CHECK(offset % sizeof *r == 0 && offset / sizeof *r < made);
        CHECK(!r->recv_held && !r->counted && ++free <= made);
    }
    CHECK(free + used == made);
}

static uint64_t memory_charge(uint64_t size) {
    uint64_t span = (size + SYS_MAP_ALIGN - 1) / SYS_MAP_ALIGN * SYS_MAP_ALIGN;
    return span < SYS_BLOCK_SIZE
             ? span
             : (span + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE * SYS_BLOCK_SIZE;
}

static void check(struct fixture* f) {
    struct counts counts[OBJECTS] = { 0 };
    struct share  charged[SHARES] = { 0 };
    for (uint32_t c = 0; c < TABLES; c++) {
        if (f->active[c]) {
            uint32_t recv_slots = check_slots(f, c, counts, &charged[c % SHARES]);
            check_records(f, c, counts, recv_slots);
            uint64_t bytes =
                (f->table[c].top - CAP_STEP) * (sizeof(struct cap) + sizeof(struct receiver));
            CHECK(cap_table_bytes(&f->table[c]) == bytes);
            share_add(&charged[c % SHARES], SHARE_CAP_BYTES, bytes);
        } else {
            const struct cap_table* t = &f->table[c];
            CHECK(t->top == CAP_STEP && !t->free && !t->free_first && !t->receiver_free);
            CHECK(!t->ahead && !t->records_first);
        }
    }
    for (uint32_t j = 0; j < 2; j++)
        count_cap(f, counts, f->transport[j], TRANSPORT_RIGHTS);
    uint32_t live = 0;
    for (uint32_t id = 0; id < f->high; id++) {
        struct object* o = f->entry[id];
        if (!o || !o->kind)
            continue;
        live++;
        CHECK(o->kind != SYS_OBJ_SPACE || o->owner == OBJECT_OWNER_BEDROCK);
        if (o->owner != OBJECT_OWNER_BEDROCK) {
            CHECK(o->owner < SHARES);
            struct share* s = &charged[o->owner];
            share_add(s, SHARE_OBJECTS, 1);
            share_add(s, SHARE_QUEUES, o->kind == SYS_OBJ_CHANNEL && o->queue.reserved);
            if (o->kind == SYS_OBJ_MEMORY)
                share_add(s, SHARE_BYTES, memory_charge(o->size));
        }
        if (o->kind != SYS_OBJ_CHANNEL)
            continue;
        endpoint_check(id);
        CHECK(object_at(o->peer)->peer == id);
        struct queue* q = object_queue(id);
        CHECK(q->count <= SYS_CHANNEL_DEPTH);
        uint32_t caps = 0;
        for (uint32_t j = 0; j < q->count; j++) {
            struct message* m = queue_at(q, j);
            CHECK(m->ncaps == 1 && m->size == 1 && m->caps[0].rights == m->payload[0]);
            count_cap(f, counts, m->caps[0].object, m->caps[0].rights);
            bool space = object_at(m->caps[0].object)->kind == SYS_OBJ_SPACE;
            CHECK(space ? m->payer < SHARES : m->payer == OBJECT_OWNER_BEDROCK);
            if (space)
                share_add(&charged[m->payer], SHARE_OBJECTS, 1);
            caps++;
        }
        CHECK(caps == queue_caps(q));
    }
    uint32_t free = objects_free();
    CHECK(objects_made() <= OBJECTS && free == objects_made() - live);
    for (uint32_t id = 0; id < f->high; id++) {
        struct object* o = f->entry[id];
        if (!o || !o->kind)
            continue;
        struct counts* n = &counts[id];
        CHECK(o->holds == n->holds);
        CHECK(o->senders == n->senders);
        CHECK(o->receivers == n->receivers);
        CHECK(o->writers == n->writers);
        CHECK(o->snapshot_holds == n->snapshots);
        CHECK(o->recv_count == n->records);
        CHECK(n->holds || (o->kind == SYS_OBJ_CHANNEL && object_at(o->peer)->holds));
    }
    for (uint32_t i = 0; i < SHARES; i++) {
        const struct share* s = &f->share[i];
        CHECK(s->objects == charged[i].objects && s->queues == charged[i].queues);
        CHECK(s->bytes == charged[i].bytes);
        CHECK(s->cap_bytes == charged[i].cap_bytes);
        uint64_t held = charged[i].bytes + charged[i].cap_bytes + objects_charge(s->objects)
                      + queues_charge(s->queues);
        CHECK(share_held(s) == held);
        CHECK(held <= BLOCK_LIMIT * SYS_BLOCK_SIZE);
        uint64_t left = BLOCK_LIMIT * SYS_BLOCK_SIZE - held;
        CHECK(share_room(s, 1) == (objects_charge(1) <= left));
        if (free >= OBJECTS_AHEAD) /* else the question may grow the table, and ask the room */
            CHECK(objects_room(s, OBJECTS_AHEAD) == (objects_charge(OBJECTS_AHEAD) <= left));
    }
}

static void remember(struct fixture* f, uint32_t id, uint32_t owner) {
    CHECK(id < OBJECTS);
    f->entry[id] = object_at(id);
    CHECK(f->entry[id]->owner == owner);
    if (f->high <= id)
        f->high = id + 1;
}

static int64_t install(struct fixture* f, uint32_t cell, uint32_t id, uint32_t rights) {
    struct cap_table* t = &f->table[cell];
    uint64_t          gen = t->next_generation;
    int64_t           h = cap_alloc(t, id, rights);
    struct cap*       k = cap_lookup(t, h, 0);
    CHECK(
        k && k->object == id && k->generation == gen && (uint64_t)cap_handle(t, k) == (uint64_t)h);
    CHECK(t->next_generation == (gen == SYS_HANDLE_GENERATION_MAX ? 1 : gen + 1));
    f->granted[cell][SYS_HANDLE_INDEX(h)] = rights;
    struct object* o = object_at(id);
    uint64_t       event = 0;
    if (o->kind == SYS_OBJ_CHANNEL && (rights & SYS_RIGHT_RECV)) {
        const struct receiver* r = endpoint_receiver_from(o, cell);
        event = r && r->cell == cell && r->recv_held ? r->pull_handle : (uint64_t)h;
    }
    endpoint_enter(t, k, cell);
    if (event)
        CHECK(cap_receiver(t, k)->pull_handle == event);
    return h;
}

static uint32_t release(struct fixture* f, uint32_t id, uint32_t rights) {
    uint32_t closed = object_release(id, rights);
    if (object_unheld(id)) {
        struct object* o = object_at(id);
        struct share*  s = o->owner == OBJECT_OWNER_BEDROCK ? NULL : &f->share[o->owner];
        if (o->kind == SYS_OBJ_CHANNEL)
            endpoint_pair_free(id, s);
        else
            object_free(id, s);
    }
    return closed;
}

static uint32_t drop(struct fixture* f, uint32_t cell, struct cap* k) {
    uint32_t          id = k->object, rights = k->rights;
    struct cap_table* t = &f->table[cell];
    uint64_t          h = cap_handle(t, k);
    endpoint_leave(t, k);
    cap_uncharge(&f->share[cell % SHARES], k);
    CHECK(!k->charged);
    cap_drop(t, k);
    CHECK(!cap_lookup_reserved(t, h));
    return release(f, id, rights);
}

static void end_table(struct fixture* f, uint32_t cell) {
    struct cap_table* t = &f->table[cell];
    for (uint32_t i = 1; i < t->top; i++)
        if (t->slots[i].generation)
            drop(f, cell, &t->slots[i]);
    share_sub(&f->share[cell % SHARES], SHARE_CAP_BYTES, cap_table_bytes(t));
    cap_table_end(t);
    f->active[cell] = false;
}

static int64_t create_channel(struct fixture* f, uint32_t cell, uint8_t arg) {
    struct cap_table* t = &f->table[cell];
    uint32_t          owner = cell % SHARES;
    struct share*     s = &f->share[owner];
    uint32_t          pair[2];
    if (t->free < 2
        || !object_create_channel(
            arg % (SYS_CHANNEL_DEPTH + 1), CHANNEL_BOTH, owner, s, &pair[0], &pair[1]))
        return SYS_E_FULL;
    struct receiver* ahead = NULL;
    uint32_t         pending = t->ahead;
    if (arg & 128) {
        endpoint_count_ahead(pair[0], t, cell);
        endpoint_check(pair[0]);
        ahead = endpoint_receiver_from(object_at(pair[0]), cell);
        CHECK(ahead && ahead->cell == cell && ahead->object == pair[0]);
        CHECK(t->ahead == pending + 1 && ahead->counted == 1 && !ahead->credit);
        CHECK(!ahead->recv_held && !ahead->slots && !ahead->pull_handle);
    }
    uint32_t rights = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
    int64_t  handles[2];
    for (uint32_t i = 0; i < 2; i++) {
        remember(f, pair[i], owner);
        object_hold(pair[i], rights);
        handles[i] = install(f, cell, pair[i], rights);
    }
    if (ahead) {
        struct cap* k = cap_lookup(t, handles[0], SYS_OBJ_CHANNEL);
        CHECK(k && cap_receiver(t, k) == ahead && ahead->recv_held == 1);
        CHECK(t->ahead == pending && ahead->counted == 1 && !ahead->credit);
        CHECK(
            ahead->slots == SYS_HANDLE_INDEX(handles[0])
            && ahead->pull_handle == (uint64_t)handles[0]);
    }
    return handles[0];
}

static int64_t create(struct fixture* f, uint32_t cell, uint32_t kind, uint8_t slot, uint8_t arg) {
    struct cap_table* t = &f->table[cell];
    uint32_t          owner = cell % SHARES;
    struct share*     s = &f->share[owner];
    uint32_t          rights = SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE;
    int64_t           id;
    if (!t->free)
        return SYS_E_FULL;
    switch (kind) {
        case SYS_OBJ_CHANNEL: return create_channel(f, cell, arg);
        case SYS_OBJ_MEMORY:  {
            const uint64_t sizes[] = {
                SYS_PAGE_SIZE,  SYS_MAP_ALIGN + SYS_PAGE_SIZE,  SYS_BLOCK_SIZE - SYS_MAP_ALIGN,
                SYS_BLOCK_SIZE, SYS_BLOCK_SIZE + SYS_PAGE_SIZE, 2 * SYS_BLOCK_SIZE + SYS_PAGE_SIZE
            };
            uint64_t size = sizes[slot % 6];
            bool     room = fits(s, memory_charge(size) + objects_charge(1));
            id = object_create_memory(size, owner, s);
            CHECK(room ? id >= 0 : id == SYS_E_FULL);
            if (id >= 0)
                CHECK(object_at((uint32_t)id)->size == size);
            break;
        }
        case SYS_OBJ_SPACE: {
            /* The entry is Bedrock's, the capability the share's (bedrock/space.c, new_handle). */
            if (!share_room(s, 1)) {
                refused_spaces++;
                return SYS_E_FULL;
            }
            bool had_room = objects_room(NULL, 1) != 0;
            id = object_create_space(f->next_space++);
            CHECK(had_room ? id >= 0 : id == SYS_E_FULL);
            owner = OBJECT_OWNER_BEDROCK;
            if (arg & 128)
                rights = SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DELEGATE;
            break;
        }
        case SYS_OBJ_CELL:
            id = object_create_cell(cell, slot + 1, owner, s);
            rights = SYS_RIGHT_WRITE | SYS_RIGHT_TRANSFER;
            break;
        case SYS_OBJ_DISPLAY:
            id = object_create_display();
            owner = OBJECT_OWNER_BEDROCK;
            break;
        case SYS_OBJ_INPUT:
            id = object_create_input();
            owner = OBJECT_OWNER_BEDROCK;
            break;
        case SYS_OBJ_INSTANCE:
            id = object_create_instance();
            owner = OBJECT_OWNER_BEDROCK;
            break;
        case SYS_OBJ_CLIPBOARD:
            id = object_create_clipboard();
            owner = OBJECT_OWNER_BEDROCK;
            break;
        default: abort();
    }
    if (id < 0)
        return id;
    remember(f, (uint32_t)id, owner);
    object_hold((uint32_t)id, rights);
    int64_t h = install(f, cell, (uint32_t)id, rights);
    if (kind == SYS_OBJ_SPACE)
        cap_charge(s, cap_lookup(t, h, 0));
    return h;
}

static struct cap* select_slot(struct cap_table* t, uint8_t slot) {
    uint32_t n = t->top - 1;
    for (uint32_t j = 0; j < n; j++) {
        struct cap* k = &t->slots[1 + (slot + j) % n];
        if (k->generation)
            return k;
    }
    return NULL;
}

/* cap.c takes rights chosen by its caller. Check the installed slot and
 * the actual message copy against that request while the source is known. */
static int64_t transfer(
    struct fixture* f, enum operation op, uint32_t cell, uint32_t dst, struct cap* k, uint8_t arg) {
    uint32_t id = k->object, source = k->rights;
    uint32_t rights = arg & 128 ? source : source & arg;
    uint32_t need = op == CLONE ? SYS_RIGHT_DUPLICATE : SYS_RIGHT_TRANSFER;
    if (!(source & need) || !rights)
        return SYS_E_RIGHTS;
    bool          space = object_at(id)->kind == SYS_OBJ_SPACE;
    struct share* from = &f->share[cell % SHARES];
    struct share* to = op == PUSH ? from : &f->share[dst % SHARES];
    /* What the share that pays from now on takes: a clone's new charge, a
     * move's to another share, a push's of one with no charge (bedrock/mailbox.c,
     * attachments_cost); a move within one share takes none. */
    uint32_t cost = space && (op == CLONE || (op == MOVE && to != from) || !k->charged);
    if (cost != 0 && !share_room(to, cost))
        return SYS_E_FULL;
    int64_t answer;
    if (op == PUSH) {
        uint8_t         payload = (uint8_t)rights;
        struct msg_cap  cap = { .object = id, .rights = rights };
        struct message* m = queue_push(
            object_queue(f->transport[1]),
            &payload,
            1,
            &cap,
            1,
            cell,
            1,
            cap_handle(&f->table[cell], k));
        if (!m)
            return SYS_E_FULL;
        CHECK(m->ncaps == 1 && m->caps[0].object == id && m->caps[0].rights == rights);
        CHECK(m->payer == OBJECT_OWNER_BEDROCK);
        if (space) {
            m->payer = cell % SHARES;
            if (k->charged)
                k->charged = false; /* the message has its charge */
            else
                share_pay(from, 1);
        }
        answer = (int64_t)(m->seq - f->seq_base);
    } else {
        if (!f->active[dst])
            return SYS_E_INVALID;
        if (!f->table[dst].free)
            return SYS_E_FULL;
        if (space && op == MOVE)
            cap_uncharge(from, k); /* before the destination's, which may be the same share */
        answer = install(f, dst, id, rights);
        struct cap* child = cap_lookup(&f->table[dst], answer, 0);
        CHECK((child->rights & ~source) == 0 && child->rights == rights);
        if (space)
            cap_charge(to, child);
    }
    object_hold(id, rights);
    if (op != CLONE)
        drop(f, cell, k);
    return answer;
}

static int64_t step(struct fixture* f, const uint8_t* bytes) {
    enum operation    op = bytes[0] % 16;
    uint32_t          cell = bytes[1] % TABLES, dst = bytes[1] / TABLES % TABLES;
    uint8_t           slot = bytes[2], arg = bytes[3];
    struct cap_table* t = &f->table[cell];
    if (op == TOGGLE) {
        if (f->active[cell])
            end_table(f, cell);
        else {
            cap_table_init(t);
            f->active[cell] = true;
        }
        return 0;
    }
    if (!f->active[cell])
        return SYS_E_INVALID;
    if (op == GROW) {
        struct share* s = &f->share[cell % SHARES];
        if (t->top == TOP_LIMIT
            || !cell_share_fits(s, BLOCK_LIMIT * SYS_BLOCK_SIZE, CAP_STEP_BYTES))
            return SYS_E_FULL;
        int64_t r = cap_table_grow(t);
        if (r == 0)
            share_add(s, SHARE_CAP_BYTES, CAP_STEP_BYTES);
        return r;
    }
    if (op <= MAKE_LAST)
        return create(f, cell, op - MAKE_FIRST + SYS_OBJ_MEMORY, slot, arg);
    if (op == POP) {
        struct queue*   q = object_queue(f->transport[1]);
        struct message* m = queue_peek(q);
        if (!m)
            return SYS_E_INVALID;
        if (!t->free)
            return SYS_E_FULL;
        struct msg_cap cap = m->caps[0];
        uint32_t       payer = m->payer;
        queue_pop(q);
        struct share* s = &f->share[cell % SHARES];
        if (payer != OBJECT_OWNER_BEDROCK) {
            share_repay(&f->share[payer], 1); /* bedrock/mailbox.c, take_cap */
            if (!share_room(s, 1)) {
                release(f, cap.object, cap.rights);
                refused++;
                return SYS_E_FULL;
            }
        }
        int64_t h = install(f, cell, cap.object, cap.rights);
        CHECK(cap_lookup(t, h, 0)->rights == cap.rights);
        if (payer != OBJECT_OWNER_BEDROCK)
            cap_charge(s, cap_lookup(t, h, 0));
        return h;
    }
    struct cap* k = select_slot(t, slot);
    if (op == LOOKUP) {
        if (!k || !f->active[dst])
            return 0;
        uint64_t h = cap_handle(t, k);
        if (arg & 128)
            h += UINT64_C(1) << SYS_HANDLE_INDEX_BITS;
        uint32_t    i = SYS_HANDLE_INDEX(h), kind = arg % 9;
        struct cap* want = i < f->table[dst].top ? &f->table[dst].slots[i] : NULL;
        if (want
            && (want->generation != SYS_HANDLE_GENERATION(h)
                || (kind && object_at(want->object)->kind != kind)))
            want = NULL;
        struct cap* hit = cap_lookup(&f->table[dst], h, kind);
        CHECK(hit == want);
        return hit ? hit->rights : 0;
    }
    if (!k)
        return SYS_E_INVALID;
    if (op == DROP)
        return drop(f, cell, k);
    return transfer(f, op, cell, dst, k, arg);
}

static uint64_t run(const uint8_t* bytes, size_t size) {
    byte_now = 0;
    struct fixture f = { 0 };
    for (uint32_t i = 0; i < SHARES; i++)
        share_limit_set(&f.share[i], BLOCK_LIMIT);
    for (uint32_t c = 0; c < TABLES; c++) {
        cap_table_place(&f.table[c], c);
        cap_table_init(&f.table[c]);
        f.active[c] = true;
    }
    f.table[2].next_generation = SYS_HANDLE_GENERATION_MAX;
    CHECK(object_create_channel(
        SYS_CHANNEL_DEPTH,
        CHANNEL_BOTH,
        OBJECT_OWNER_BEDROCK,
        NULL,
        &f.transport[0],
        &f.transport[1]));
    endpoint_count_ahead(f.transport[1], &f.table[0], 0);
    const struct receiver* pending = endpoint_receiver_from(object_at(f.transport[1]), 0);
    CHECK(f.table[0].ahead == 1 && pending && pending->cell == 0 && !pending->recv_held);
    for (uint32_t i = 0; i < 2; i++) {
        remember(&f, f.transport[i], OBJECT_OWNER_BEDROCK);
        object_hold(f.transport[i], TRANSPORT_RIGHTS);
    }
    f.seq_base = message_seq_next();
    uint64_t hash = UINT64_C(14695981039346656037);
    check(&f);
    for (size_t i = 0; size - i >= 4; i += 4) {
        byte_now = i;
        uint64_t answer = (uint64_t)step(&f, bytes + i);
        for (unsigned j = 0; j < 8; j++) {
            hash ^= (uint8_t)(answer >> (8 * j));
            hash *= UINT64_C(1099511628211);
        }
        check(&f);
    }
    byte_now = size;
    for (uint32_t c = 0; c < TABLES; c++)
        if (f.active[c])
            end_table(&f, c);
    struct queue* q = object_queue(f.transport[1]);
    while (q->count) {
        struct msg_cap cap = queue_peek(q)->caps[0];
        if (queue_peek(q)->payer != OBJECT_OWNER_BEDROCK)
            share_repay(&f.share[queue_peek(q)->payer], 1);
        queue_pop(q);
        release(&f, cap.object, cap.rights);
    }
    check(&f);
    release(&f, f.transport[0], TRANSPORT_RIGHTS);
    release(&f, f.transport[1], TRANSPORT_RIGHTS);
    CHECK(objects_free() == objects_made() && !memory_owed());
    return hash;
}

/* A machine with no room for a step of the table, and a table within
 * OBJECTS_AHEAD of its step's end, where each object made asks for the
 * step again and the room counts again at each ask (bedrock/test/host.c): a
 * count comes before an object's entry is taken and never after, so it
 * finds every sum with its object. */
static void edge(void) {
    uint32_t made = objects_made();
    uint32_t x[2], y[2], z[2];
    CHECK(made >= 2 * OBJECTS_AHEAD && objects_free() == made);
    CHECK(object_create_channel(1, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &x[0], &x[1]));
    CHECK(x[0] == 0 && x[1] == 1);
    for (uint32_t i = 2; i < made - OBJECTS_AHEAD; i++)
        CHECK(object_create_display() == (int64_t)i);
    CHECK(objects_free() == OBJECTS_AHEAD && objects_made() == made);
    uint32_t more[3];
    for (uint32_t i = 0; i < 2;
         i++) { /* the step is refused from the second on: made all the same */
        host_refuse = 1;
        int64_t id = object_create_display();
        CHECK(id == (int64_t)(made - OBJECTS_AHEAD + i) && objects_made() == made);
        more[i] = (uint32_t)id;
    }
    host_refuse = 0;
    /* Refuse the pool reservation at reused indices before either
     * entry is taken. A subsequent attempt can use both. */
    CHECK(endpoint_pair_free(x[0], NULL) == 1 && objects_free() == OBJECTS_AHEAD);
    host_refuse = 1;
    CHECK(!object_create_channel(1, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &y[0], &y[1]));
    CHECK(objects_free() == OBJECTS_AHEAD && !memory_owed());
    CHECK(object_create_channel(1, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &y[0], &y[1]));
    CHECK(y[0] == 0 && y[1] == 1 && objects_made() == made);
    host_refuse = 1;
    CHECK(object_queue(y[0])->count == 0 && object_queue(y[1])->count == 0);
    /* A Memory object of a block, its part owed before its entry is
     * taken, with the step refused at its start: freed, the sum holds it. */
    int64_t large = object_create_memory(SYS_BLOCK_SIZE, OBJECT_OWNER_BEDROCK, NULL);
    CHECK(large >= 0 && host_refuse == 0 && objects_made() == made);
    object_free((uint32_t)large, NULL);
    /* Reuse one entry for a Display, then grow across a step. */
    CHECK(endpoint_pair_free(y[0], NULL) == 1);
    more[2] = (uint32_t)object_create_display();
    CHECK(more[2] == 0 && objects_free() == OBJECTS_AHEAD - 1);
    CHECK(object_create_channel(1, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &z[0], &z[1]));
    CHECK(objects_made() > made);
    CHECK(z[0] == 1 && z[1] == made - OBJECTS_AHEAD + 2);
    for (uint32_t i = 0; i < 2; i++) {
        struct queue* q = object_queue(z[i]);
        uint8_t       byte = 9;
        CHECK(q->count == 0 && q->head == 0);
        CHECK(queue_push(q, &byte, 1, NULL, 0, UINT32_MAX, 0, 0) != NULL);
        CHECK(queue_peek(q)->payload[0] == byte);
        queue_pop(q);
    }
    CHECK(endpoint_pair_free(z[0], NULL) == 1);
    for (uint32_t i = 2; i < made - OBJECTS_AHEAD; i++)
        object_free(i, NULL);
    for (uint32_t i = 0; i < 3; i++)
        object_free(more[i], NULL);
    CHECK(memory_recount() == 0 && objects_free() == objects_made() && objects_made() == made);
}

/* Shares nest (bedrock/cap.h, struct share): a parent of three blocks and two
 * children of two each, four by their own limits. A Memory object of a
 * block in each, then objects paid by the first child until the parent
 * refuses the next, the child's own limit having room still: the refusal
 * is the chain's. Some given back, the sibling has the room they leave
 * and no more, far within its own; both keep their counts, and the
 * parent's below is their sum. All freed, below is 0 again, and the
 * children, holding nothing, hang from nothing. Then a chain of
 * SYS_SHARE_DEPTH_MAX shares, charged at its foot, and one of four whose
 * shares hang free once its foot gives back what it paid. */
static void nested(void) {
    struct share parent = { 0 }, child[2] = { { 0 }, { 0 } };
    share_limit_set(&parent, 3);
    uint64_t block = SYS_BLOCK_SIZE, one = objects_charge(1);
    for (uint32_t i = 0; i < 2; i++) {
        share_limit_set(&child[i], 2);
        share_parent_set(&child[i], &parent);
        CHECK(child[i].parent == &parent && share_depth(&child[i]) == 2);
    }
    int64_t memory[2];
    for (uint32_t i = 0; i < 2; i++) {
        memory[i] = object_create_memory(SYS_BLOCK_SIZE, i, &child[i]);
        CHECK(memory[i] >= 0 && share_held(&child[i]) == block + one);
    }
    CHECK(parent.below == 2 * (block + one) && share_held(&parent) == parent.below);
    uint32_t paid = 0;
    while (share_room(&child[0], 1)) { /* Bound: a block of objects */
        share_pay(&child[0], 1);
        CHECK(++paid < block / one);
    }
    CHECK(paid == (block - 2 * one) / one);
    CHECK(share_held(&child[0]) + one <= 2 * block); /* its own has room */
    CHECK(!share_chain_fits(&parent, one) && share_chain_left(&parent) < one);
    CHECK(object_create_memory(SYS_PAGE_SIZE, 0, &child[0]) == SYS_E_FULL);
    uint32_t back = 3;
    share_repay(&child[0], back);
    CHECK(share_room(&child[1], back) && !share_room(&child[1], back + 1));
    CHECK(share_held(&child[1]) + (back + 1) * one <= 2 * block); /* its own would */
    share_pay(&child[1], back);
    CHECK(child[0].objects == 1 + paid - back && child[1].objects == 1 + back);
    CHECK(parent.below == share_held(&child[0]) + share_held(&child[1]));
    CHECK(share_held(&parent) <= 3 * block);
    share_repay(&child[1], back);
    share_repay(&child[0], paid - back);
    for (uint32_t i = 0; i < 2; i++)
        object_free((uint32_t)memory[i], &child[i]);
    CHECK(parent.below == 0 && share_held(&parent) == 0);
    CHECK(child[0].parent == NULL && child[1].parent == NULL);
    CHECK(objects_free() == objects_made());
    /* A chain at the bound: an object paid at its foot is in below of
     * every share above it, and given back, in none. */
    struct share chain[SYS_SHARE_DEPTH_MAX] = { 0 };
    for (uint32_t i = 0; i < SYS_SHARE_DEPTH_MAX; i++) {
        share_limit_set(&chain[i], 3);
        if (i != 0)
            share_parent_set(&chain[i], &chain[i - 1]);
    }
    struct share* foot = &chain[SYS_SHARE_DEPTH_MAX - 1];
    CHECK(share_depth(foot) == SYS_SHARE_DEPTH_MAX && share_room(foot, 1));
    share_pay(foot, 1);
    for (uint32_t i = 0; i < SYS_SHARE_DEPTH_MAX; i++)
        CHECK(chain[i].below == (foot == &chain[i] ? 0 : one) && share_held(&chain[i]) == one);
    share_repay(foot, 1);
    for (uint32_t i = 0; i < SYS_SHARE_DEPTH_MAX; i++)
        CHECK(chain[i].below == 0 && share_held(&chain[i]) == 0 && chain[i].parent == NULL);
    /* Shares the foot's repay leaves holding nothing hang free with it,
     * the middle ones too: E under D under C under P, an object paid at
     * E and given back. Their slots reused the other way up, C under D,
     * the chain is the new one alone; a stale one would put D under C,
     * and C's hanging under D would be Bedrock's bug. */
    struct share p = { 0 }, c = { 0 }, d = { 0 }, e = { 0 };
    share_limit_set(&p, 3);
    share_limit_set(&c, 3);
    share_limit_set(&d, 3);
    share_limit_set(&e, 3);
    share_parent_set(&c, &p);
    share_parent_set(&d, &c);
    share_parent_set(&e, &d);
    share_pay(&e, 1);
    CHECK(p.below == one && c.below == one && d.below == one && share_depth(&e) == 4);
    share_repay(&e, 1);
    CHECK(e.parent == NULL && d.parent == NULL && c.parent == NULL && p.below == 0);
    share_parent_set(&c, &d);
    share_pay(&c, 1);
    CHECK(share_depth(&c) == 2 && d.below == one && share_held(&d) == one && p.below == 0);
    share_repay(&c, 1);
    CHECK(c.parent == NULL && d.below == 0 && share_held(&d) == 0);
}

/* The records that leave the share of tables 0 and 2 with room for
 * spaces objects and no more: each table grown to its three steps, a
 * Memory object of a block and one of SYS_MAP_ALIGN less, then Space
 * capabilities in the two tables by turns. The index of the record after
 * them. */
static uint32_t fill_share(uint8_t* bytes, uint32_t spaces) {
    const uint8_t start[][4] = {
        { GROW, 0, 0, 0 },
        { GROW, 0, 0, 0 },
        { GROW, 2, 0, 0 },
        { GROW, 2, 0, 0 },
        { MAKE_FIRST + SYS_OBJ_MEMORY - 1, 0, 3, 0 },
        { MAKE_FIRST + SYS_OBJ_MEMORY - 1, 0, 2, 0 },
    };
    memcpy(bytes, start, sizeof start);
    uint32_t i = sizeof start / sizeof start[0];
    for (uint32_t n = 0; n < spaces; n++, i++) {
        bytes[4 * i] = MAKE_FIRST + SYS_OBJ_SPACE - 1;
        bytes[4 * i + 1] = (i % 2) * 2;
    }
    return i;
}

/* A slow queue can hold records above the new reservation. Reclaim
 * holes below it, refill at low indices and verify both sets of bytes. */
static void io_shrink(void) {
    uint32_t     ends[9][2];
    uint8_t      bytes[SYS_MSG_MAX];
    struct share s = { 0 };
    share_limit_set(&s, BLOCK_LIMIT);
    for (uint32_t i = 0; i < 9; i++) {
        CHECK(object_create_channel(8, CHANNEL_TO_SECOND, 0, &s, &ends[i][0], &ends[i][1]));
        CHECK(share_held(&s) == objects_charge(2 * (i + 1)) + queues_charge(i + 1));
        memset(bytes, (int)i, sizeof bytes);
        for (uint32_t j = 0; j < SYS_CHANNEL_DEPTH; j++)
            CHECK(queue_push(
                object_queue(ends[i][1]), bytes, sizeof bytes, NULL, 0, UINT32_MAX, 0, 0));
    }
    for (uint32_t i = 0; i < 8; i++) {
        struct queue* q = object_queue(ends[i][1]);
        while (q->count)
            queue_pop(q);
        CHECK(endpoint_pair_free(ends[i][0], &s));
    }
    CHECK(!memory_recount());
    CHECK(object_create_channel(0, CHANNEL_TO_SECOND, 0, &s, &ends[7][0], &ends[7][1]));
    memset(bytes, 7, sizeof bytes);
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++)
        CHECK(queue_push(object_queue(ends[7][1]), bytes, sizeof bytes, NULL, 0, UINT32_MAX, 0, 0));
    CHECK(!memory_recount());
    for (uint32_t i = 7; i < 9; i++) {
        struct queue* q = object_queue(ends[i][1]);
        memset(bytes, (int)i, sizeof bytes);
        for (uint32_t j = 0; j < SYS_CHANNEL_DEPTH; j++) {
            CHECK(!memcmp(queue_peek(q)->payload, bytes, sizeof bytes));
            queue_pop(q);
        }
        CHECK(endpoint_pair_free(ends[i][0], &s));
    }
    CHECK(!share_held(&s) && !memory_recount());
}

int main(void) {
    CHECK(cap_tables_init() == 0 && objects_init() == 0);
    /* What fill_share's records before its spaces leave of a share, in objects. */
    uint64_t left = SYS_MAP_ALIGN - 4 * CAP_STEP_BYTES - objects_charge(2);
    uint32_t spaces = (uint32_t)(left / objects_charge(1));
    CHECK(left < SYS_MAP_ALIGN && spaces != 0 && spaces + 16 < STREAM_OPS);
    CHECK(spaces < CAP_STEP); /* slots free in both tables at the share's limit */
    for (uint32_t seed = 1; seed <= 4; seed++) {
        seed_now = seed;
        uint8_t  bytes[4 * STREAM_OPS];
        uint32_t x = seed;
        for (size_t i = 0; i < sizeof bytes; i++) {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            bytes[i] = (uint8_t)x;
        }
        if (seed == 1) {
            /* Fill one shared owner's share, then try a space more.
             * Parent and child still have free slots at the limit. */
            (void)fill_share(bytes, spaces + 1);
        }
        if (seed == 2) {
            /* Insert receivers in order 2, 0, 1. Give 0 two slots for one
             * record, then end it with its first handle still in transit. */
            const uint8_t receivers[][4] = {
                { MAKE_FIRST + SYS_OBJ_CHANNEL - 1, 2, 0, 128 },
                { CLONE, 2, 0, 128 },
                { CLONE, 5, 0, 128 },
                { CLONE, 0, 0, SYS_RIGHT_RECV },
                { MOVE, 5, 0, SYS_RIGHT_RECV },
                { PUSH, 0, 0, 128 },
                { TOGGLE, 0, 0, 0 },
                { POP, 1, 0, 0 },
                { DROP, 1, 0, 0 },
                { TOGGLE, 0, 0, 0 },
            };
            memcpy(bytes, receivers, sizeof receivers);
        }
        if (seed == 3) {
            /* Fill share 0, then send it a space from table 1's share: the
             * take is refused, and neither share keeps a charge. */
            uint32_t      i = fill_share(bytes, spaces);
            const uint8_t refuse[][4] = {
                { MAKE_FIRST + SYS_OBJ_SPACE - 1, 1, 0, 0 },
                { PUSH, 1, 0, 128 },
                { POP, 0, 0, 0 },
            };
            memcpy(bytes + 4 * i, refuse, sizeof refuse);
        }
        refused = 0;
        refused_spaces = 0;
        printf("captest: seed %u: %016" PRIx64 "\n", seed, run(bytes, sizeof bytes));
        CHECK(seed != 1 || refused_spaces != 0);
        CHECK(seed != 3 || refused != 0);
    }
    /* Reuse records in both directions across a recount. */
    for (uint32_t turn = 0; turn < 3; turn++) {
        uint32_t e[2];
        CHECK(object_create_channel(
            SYS_CHANNEL_DEPTH, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &e[0], &e[1]));
        for (uint32_t i = 0; i < 2; i++) {
            struct queue* q = object_queue(e[i]);
            uint8_t       byte = (uint8_t)(turn + i);
            CHECK(q->count == 0 && queue_peek(q) == NULL);
            for (uint32_t n = 0; n < SYS_CHANNEL_DEPTH; n++)
                CHECK(queue_push(q, &byte, 1, NULL, 0, UINT32_MAX, 0, 0) != NULL);
            CHECK(queue_push(q, &byte, 1, NULL, 0, UINT32_MAX, 0, 0) == NULL);
            CHECK(queue_at(q, SYS_CHANNEL_DEPTH - 1)->payload[0] == byte);
            while (q->count)
                queue_pop(q);
        }
        CHECK(endpoint_pair_free(e[0], NULL) == 1);
        if (turn == 1)
            CHECK(memory_recount() == 0);
    }
    CHECK(objects_free() == objects_made() && !memory_owed());
    /* Channels past the table's first step take the lowest entries in
     * order. Their end gives nothing back; a recount returns
     * the steps past the entries kept ahead, and the next Channel made
     * has the first two entries and empty queues again. */
    enum { PAIRS = 300 };
    static uint32_t pair[PAIRS][2];
    for (uint32_t i = 0; i < PAIRS; i++) {
        CHECK(object_create_channel(
            SYS_CHANNEL_DEPTH, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &pair[i][0], &pair[i][1]));
        CHECK(pair[i][0] == 2 * i && pair[i][1] == 2 * i + 1);
    }
    uint32_t grown = objects_made();
    CHECK(grown >= 2 * PAIRS && objects_free() == grown - 2 * PAIRS);
    for (uint32_t i = 0; i < PAIRS; i++)
        CHECK(endpoint_pair_free(pair[PAIRS - 1 - i][0], NULL) == 1);
    CHECK(objects_made() == grown && objects_free() == grown);
    CHECK(memory_recount() == 0 && objects_made() < grown && objects_made() >= OBJECTS_AHEAD);
    CHECK(objects_free() == objects_made());
    CHECK(object_create_channel(
        SYS_CHANNEL_DEPTH, CHANNEL_BOTH, OBJECT_OWNER_BEDROCK, NULL, &pair[0][0], &pair[0][1]));
    CHECK(pair[0][0] == 0 && pair[0][1] == 1);
    for (uint32_t i = 0; i < 2; i++) {
        struct queue* q = object_queue(pair[0][i]);
        uint8_t       byte = 7;
        CHECK(q->count == 0 && q->head == 0);
        CHECK(queue_push(q, &byte, 1, NULL, 0, UINT32_MAX, 0, 0) != NULL);
        CHECK(queue_peek(q)->payload[0] == byte && queue_peek(q)->size == 1);
        queue_pop(q);
    }
    CHECK(endpoint_pair_free(pair[0][0], NULL) == 1 && objects_free() == objects_made());
    io_shrink();
    edge();
    nested();
    return 0;
}
