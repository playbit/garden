/* A data stack belongs to the value in it. Generated code names each place
 * that can own one by the address of a byte in its machine frame, 0 for
 * none, otherwise the stack's number plus one. A global's place is its own
 * number. The first value in a place claims the lowest free stack, and the
 * function gives its stacks back when it returns. Plain buffers keep their
 * length in the first eight bytes. Growth maps on touch, and reusing a
 * stack only requires writing the new value at its base. */
#include "cell/cell.h"

/* As in lang/emit.c for programs with the scheduler. The cell runtime
 * validates this strong definition at startup and services first touches. */
const uint32_t cell_stack_count = SYS_DATA_STACKS_MAX;

uint64_t       cell_stack_used;
static uint8_t globals[SYS_DATA_STACKS_MAX];

/* The stacks of the last result, still in cell_stack_used, until the next
 * function returns. A caller that places the result takes them over. The
 * scheduler keeps one such set for each task. */
uint64_t app_stack_kept;

static uint8_t* place_of(uint64_t place) {
    return place < SYS_DATA_STACKS_MAX ? &globals[place] : (uint8_t*)(uintptr_t)place;
}

/* The stack that an address lies on, or an empty set. */
static uint64_t stack_bit(uint64_t addr) {
    uint64_t slot = (addr - SYS_DATA_STACK_VA) / SYS_DATA_STACK_STRIDE;
    return addr >= SYS_DATA_STACK_VA && slot < SYS_DATA_STACKS_MAX ? UINT64_C(1) << slot : 0;
}

/* The result of a call is private storage that no one else will read. An
 * empty place takes its stack instead of a copy. */
static bool adopt(uint64_t place, const void* base) {
    uint8_t* own = place_of(place);
    uint64_t bit = stack_bit((uintptr_t)base) & app_stack_kept;
    if (*own || !bit)
        return false;
    uint32_t k = (uint32_t)__builtin_ctzll(bit);
    if (base != cell_stack_base(k))
        return false;
    app_stack_kept &= ~bit;
    *own = (uint8_t)(k + 1);
    return true;
}

void app_failure(
    const uint8_t* name, int64_t length, int64_t statement, int64_t kind, const uint8_t* global);

/* The place's own stack, or the lowest free one. A new value on its own
 * may be a copy of the old one, so its pages stay. A call that can claim
 * passes the function's name, and where, which is the statement times 256
 * plus the name's length. The cell ends there when all stacks hold a value. */
static void* take_stack(uint64_t place, bool held, const uint8_t* name, uint64_t where) {
    uint8_t* own = place_of(place);
    if (*own) {
        /* A buffer could have had this place before the holder. The new
         * value can be a copy of what lies here, so claimed pages stay. */
        if (held)
            cell_stack_withdraw(*own - 1u);
        return cell_stack_base(*own - 1u);
    }
    uint64_t free = ~cell_stack_used;
    if (!free) {
        app_failure(name, (int64_t)(where % 256), (int64_t)(where / 256), 105, NULL);
        __builtin_trap();
    }
    uint32_t k = (uint32_t)__builtin_ctzll(free);
    cell_stack_used |= free & -free;
    *own = (uint8_t)(k + 1);
    if (!(cell_stack_stale >> k & 1))
        return cell_stack_base(k);
    return held ? cell_stack_held(k, 0) : cell_stack_activate(k, 0);
}

void* app_stack(uint64_t place, const uint8_t* name, uint64_t where) {
    return take_stack(place, false, name, where);
}

/* A sibling cell may need the pages that a large value leaves. Those of
 * small ones wait for the cell's next WAIT. */
void app_stack_give(uint64_t slots) {
    cell_stack_used &= ~slots;
    if (slots & cell_stack_stale)
        cell_stack_offer_free();
}

/* The place takes over the stack that value lies alone on, a finished
 * coroutine's result. What the place had before is dead. */
void app_own(uint64_t place, const void* value) {
    uint8_t* own = place_of(place);
    uint64_t bit = stack_bit((uintptr_t)value);
    cell_assert(bit & cell_stack_used);
    if (*own)
        app_stack_give(UINT64_C(1) << (*own - 1));
    *own = (uint8_t)(__builtin_ctzll(bit) + 1);
}

void app_stack_idle(uint8_t* own) {
    if (*own)
        app_stack_give(UINT64_C(1) << (*own - 1));
    *own = 0;
}

/* A function returns. Its n places give their stacks back, except those
 * that the result points into: its address, or any of its words. */
void app_leave(const uint8_t* own, uint64_t n, const uint64_t* result, uint64_t words) {
    uint64_t gone = app_stack_kept, hold = words ? 0 : stack_bit((uintptr_t)result);
    for (uint64_t i = 0; i < n; i++)
        if (own[i])
            gone |= UINT64_C(1) << (own[i] - 1);
    for (uint64_t i = 0; i < words; i++)
        hold |= stack_bit(result[i]);
    app_stack_kept = hold & gone;
    app_stack_give(gone & ~hold);
}

/* Claim each new page before a write could race a reclaim of the last
 * value's tail. */
void app_claim_push(void* slot, uint64_t size) {
    uintptr_t at = (uintptr_t)slot, end = at + size;
    if ((at - 1) / SYS_PAGE_SIZE != (end - 1) / SYS_PAGE_SIZE)
        cell_stack_claim((const void*)end);
}

/* Array and buffer parameters and results are private copies. The source
 * can also be a borrowed range, including an empty or overlapping one. */
void* app_stack_copy(int64_t* dst, const void* src, int64_t n, int64_t stride, int64_t header) {
    cell_assert(
        n >= 0 && stride > 0
        && (uint64_t)n <= (SYS_DATA_STACK_SIZE - sizeof *dst) / (uint64_t)stride);
    /* The selected runtime sees the complete array assignment, including
     * its length. A slice or a fixed array supplies only elements. */
    cell_stack_claim_write(dst, 8 + (uint64_t)n * (uint64_t)stride);
    if (header) {
        if (dst != src)
            memmove(dst, src, sizeof *dst + (size_t)n * (size_t)stride);
        return dst;
    }
    if (n && dst + 1 != src)
        memmove(dst + 1, src, (size_t)n * (size_t)stride);
    *dst = n;
    return dst;
}

/* Place a private copy of an array or a buffer, or the call's own result. */
void* app_fill(
    uint64_t       place,
    const int64_t* src,
    int64_t        n,
    int64_t        stride,
    int64_t        header,
    const uint8_t* name,
    uint64_t       where) {
    const int64_t* base = header ? src : src - 1;
    int64_t* dst = adopt(place, base) ? (int64_t*)(uintptr_t)base : app_stack(place, name, where);
    return app_stack_copy(dst, src, n, stride, header);
}

/* An absent option still owns its stack. A write through a reference uses
 * the address in that same header, even if the old option was None. */
void* app_tuple_part(
    uint64_t       place,
    const int64_t* src,
    int64_t        stride,
    uint64_t       prefix,
    int            present,
    int64_t*       prior,
    const uint8_t* name,
    uint64_t       where) {
    if (prior) {
        if (!present || prior == src)
            return prior;
    } else {
        if (present && adopt(place, src))
            return (void*)(uintptr_t)src;
        prior = app_stack(place, name, where);
        if (!present || prior == src)
            return prior;
    }
    /* A sized option owns the tag and the trailing sequence in one slot. */
    cell_assert(prefix <= SYS_DATA_STACK_SIZE - 8 && stride > 0);
    uint64_t n;
    memcpy(&n, (const uint8_t*)src + prefix, 8);
    cell_assert(n <= (SYS_DATA_STACK_SIZE - 8 - prefix) / (uint64_t)stride);
    uint64_t size = prefix + 8 + n * (uint64_t)stride;
    cell_stack_claim_write(prior, size);
    return memmove(prior, src, size);
}

/* A growable buffer may be the last field of a larger value. Preserve
 * the containing prefix and the length, just as g_trim in lang/emit.c. */
void app_stack_trim(int64_t* dst, int replace) {
    if (replace || (uintptr_t)dst >= SYS_SPACE_VA) {
        *dst = 0;
        return;
    }
    uint64_t off = (uintptr_t)(dst + 1) - SYS_DATA_STACK_VA;
    uint64_t slot = off / SYS_DATA_STACK_STRIDE;
    uint64_t end = off % SYS_DATA_STACK_STRIDE;
    cell_assert(slot < cell_stack_count && end >= sizeof *dst && end <= SYS_DATA_STACK_SIZE);
    *dst = 0;
    cell_stack_trim((uint32_t)slot, end);
}

/* A holder's first stack word is its next free byte. A fixed record
 * keeps a tail behind it. A growable buffer uses half of the stack for
 * inline elements and the other half for slice data, as in lang/emit.c. */
#define SPLIT (SYS_DATA_STACK_SIZE / 2)
#define KEPT  (UINT64_C(0x40) << 56)
#define SHORT (UINT64_C(0x80) << 56)
#define COUNT (SHORT / 128 - 1)

struct pair {
    uint64_t lo;
    uint64_t hi;
};

static uint64_t* top_of(const void* dst) {
    uint64_t offset = (uintptr_t)dst - SYS_DATA_STACK_VA;
    uint64_t slot = offset / SYS_DATA_STACK_STRIDE;
    cell_assert(slot < cell_stack_count && offset % SYS_DATA_STACK_STRIDE < SYS_DATA_STACK_SIZE);
    return cell_stack_base((uint32_t)slot);
}

/* The private register pair is a pointer and a length except for a short
 * snapshot. Mark its high bit so both words can pass through ordinary
 * calls and returns without leaving a pointer to a retired frame. */
struct pair app_borrow(const struct pair* field) {
    if (field->hi < (UINT64_C(16) << 56))
        return (struct pair){ field->lo, field->hi | SHORT };
    cell_assert((field->hi & ~COUNT) == KEPT);
    return (struct pair){ (uintptr_t)field + field->lo, field->hi & COUNT };
}

struct pair app_unpack(struct pair value, struct pair* scratch) {
    if (!(value.hi & SHORT))
        return value;
    *scratch = value;
    return (struct pair){ (uintptr_t)scratch, (value.hi & ~SHORT) >> 56 };
}

struct pair app_range(struct pair slice, uint64_t original, uint64_t stride) {
    if (!(original & SHORT))
        return slice;
    struct pair result = { 0 };
    cell_assert(stride && slice.hi <= 15 / stride);
    if (slice.hi)
        memcpy(&result, (const void*)(uintptr_t)slice.lo, slice.hi * stride);
    result.hi |= SHORT | (slice.hi << 56);
    return result;
}

uint64_t  app_rows_room(const void* dst);
uintptr_t app_slice_alloc(const void* dst, uint64_t n);

void app_keep(struct pair* dst, struct pair value, uint64_t stride) {
    if (value.hi & SHORT) {
        value.hi &= ~SHORT;
        *dst = value;
        return;
    }
    cell_assert(stride && value.hi <= UINT64_MAX / stride);
    uint64_t n = value.hi * stride;
    if (n <= 15) {
        struct pair small = { 0 };
        if (n)
            memcpy(&small, (const void*)(uintptr_t)value.lo, n);
        small.hi |= value.hi << 56;
        *dst = small;
        return;
    }
    if ((uintptr_t)dst >= SYS_SPACE_VA) {
        uintptr_t pos = app_slice_alloc(dst, n);
        memmove((void*)pos, (const void*)(uintptr_t)value.lo, n);
        *dst = (struct pair){ pos - (uintptr_t)dst, value.hi | KEPT };
        return;
    }
    uint64_t* top = top_of(dst);
    uint64_t  at = *top;
    uint64_t  end = (uintptr_t)top + SYS_DATA_STACK_SIZE;
    cell_assert(at > (uintptr_t)top && at <= end);
    if (n > end - at) {
        static const char msg[] = "slices past their stack\n";
        cell_write(msg, sizeof msg - 1);
        __asm__ volatile("brk #0");
        __builtin_unreachable();
    }
    *top = (at + n + 7) & ~UINT64_C(7);
    memmove((void*)(uintptr_t)at, (const void*)(uintptr_t)value.lo, n);
    *dst = (struct pair){ at - (uintptr_t)dst, value.hi | KEPT };
}

/* The generated table contains only layout constants. A record has
 * count pairs of (type, offset) at first, an array has count elements
 * of type first. A slice uses first for its element size. */
enum shape { PLAIN, RECORD, ARRAY, SLICE, VECTOR, TAIL, CHOICE };
struct layout {
    uint32_t size, first, count, shape;
};

bool app_tail(const struct layout* table, uint32_t type) {
    return table[type].shape == TAIL;
}

uint32_t app_holder_size(const struct layout* table, uint32_t type) {
    cell_assert(table && (table[type].shape == RECORD || table[type].shape == TAIL));
    return table[type].size + (app_tail(table, type) ? 8 : 0);
}

struct cursor {
    uint8_t*       dst;
    const uint8_t* src;
    uint32_t       type, index;
};

/* The message form uses the same relative offsets as a holder, but
 * places only live extents after the value, in field order, with zero
 * padding. An invalid or oversized message is never published. */
static void keep_fields(
    const struct layout* table, uint32_t type, void* dst, const void* src, uint64_t* tail) {
    struct cursor path[256];
    size_t        depth = 1;
    path[0] = (struct cursor){ dst, src, type, 0 };
    while (depth) {
        struct cursor* c = &path[depth - 1];
        struct layout  t = table[c->type];
        uint64_t       count = t.shape == VECTOR ? *(const uint64_t*)c->src : t.count;
        if (c->index == count) {
            depth--;
            continue;
        }
        uint32_t i = c->index++;
        uint32_t child = t.first;
        uint64_t off;
        if (t.shape == RECORD) {
            const uint32_t* field = (const uint32_t*)table + t.first + 2 * i;
            child = field[0];
            off = field[1];
        } else {
            off = (t.shape == VECTOR ? 8 : 0) + (uint64_t)i * table[child].size;
        }
        struct layout elem = table[child];
        if (elem.shape == SLICE) {
            struct pair  value = app_borrow((const struct pair*)(c->src + off));
            struct pair* field = (struct pair*)(c->dst + off);
            if (!tail) {
                app_keep(field, value, elem.first);
            } else if (!(value.hi & SHORT)) {
                uint64_t at = (*tail + 7) & ~UINT64_C(7);
                if (at > SYS_MSG_MAX || value.hi > (SYS_MSG_MAX - at) / elem.first) {
                    *tail = SYS_MSG_MAX + 1;
                    return;
                }
                uint8_t* base = dst;
                memset(base + *tail, 0, at - *tail);
                memcpy(base + at, (const void*)(uintptr_t)value.lo, value.hi * elem.first);
                field->lo = (uintptr_t)(base + at) - (uintptr_t)field;
                *tail = at + value.hi * elem.first;
            }
        } else if (elem.shape == RECORD || elem.shape == ARRAY) {
            cell_assert(depth < 256);
            path[depth++] = (struct cursor){ c->dst + off, c->src + off, child, 0 };
        }
    }
}

uint64_t app_extent(const struct layout*, uint32_t, const uint8_t*);

uint64_t app_pack(const struct layout* table, uint32_t type, void* dst, const void* src) {
    if (table[type].shape == TAIL) {
        uint64_t n = app_extent(table, type, src);
        if (n <= SYS_MSG_MAX)
            memmove(dst, src, n);
        return n;
    }
    uint64_t size = table[type].size;
    if (size <= SYS_MSG_MAX) {
        memmove(dst, src, size);
        keep_fields(table, type, dst, src, &size);
    }
    return size;
}

/* A variable-size record can end in a packed enum or an enum with a
 * variable-size payload. Follow at most one active child per level.
 * Read the descriptor by bytes, since the literal pool is word-aligned. */
struct variant {
    uint64_t tag;
    uint32_t extent, tail, cleared, width;
};

uint64_t app_extent(const struct layout* table, uint32_t type, const uint8_t* src) {
    uint64_t n = 0;
    for (uint32_t depth = 0; depth < 256; depth++) {
        struct layout t = table[type];
        n += t.size;
        cell_assert(n <= SYS_DATA_STACK_SIZE - 8);
        if (t.shape == TAIL) {
            uint64_t count;
            memcpy(&count, src + n, 8);
            cell_assert(t.first && count <= (SYS_DATA_STACK_SIZE - n - 8) / t.first);
            return n + 8 + count * t.first;
        }
        cell_assert(t.shape == CHOICE && t.count);
        const uint8_t* cases = (const uint8_t*)table + t.first;
        struct variant arm;
        memcpy(&arm, cases, sizeof arm);
        uint64_t tag = 0;
        cell_assert(arm.width <= 8);
        memcpy(&tag, src + n, arm.width);
        for (uint32_t i = 1; i < t.count && arm.tag != tag; i++)
            memcpy(&arm, cases + i * sizeof arm, sizeof arm);
        cell_assert(arm.tag == tag && arm.extent <= SYS_DATA_STACK_SIZE - n);
        n += arm.extent;
        if (!arm.tail)
            return n;
        type = arm.tail;
    }
    cell_assert(0);
    return 0;
}

/* What the slices of a buffer's old elements held is free for the new
 * ones, as in lang/emit.c g_hcopy. Allocations of an object stay. */
static void empty_slices(void* dst) {
    if ((uintptr_t)dst >= SYS_SPACE_VA)
        return;
    uint64_t* top = top_of(dst);
    *top = (uintptr_t)top + SPLIT;
}

void app_assign(const struct layout* table, uint32_t type, void* dst, const void* src) {
    if (dst == src)
        return;
    struct layout t = table[type];
    uint64_t      n = t.size;
    if (t.shape == CHOICE)
        n = app_extent(table, type, src);
    else if (t.shape == VECTOR || t.shape == TAIL) {
        uint64_t count = *(const uint64_t*)((const uint8_t*)src + n);
        uint64_t stride = t.shape == VECTOR ? table[t.first].size : t.first;
        uint64_t room = t.shape == VECTOR ? SPLIT - 16 : SYS_DATA_STACK_SIZE - 8;
        cell_assert(stride && n <= room && count <= (room - n) / stride);
        n += 8 + count * stride;
    }
    cell_stack_claim_write(dst, n);
    memmove(dst, src, n);
    if (t.shape == VECTOR)
        empty_slices(dst);
    if (t.shape != TAIL && t.shape != CHOICE)
        keep_fields(table, type, dst, src, NULL);
}

void* app_place(
    const struct layout* table,
    uint32_t             type,
    uint64_t             place,
    const void*          src,
    const uint8_t*       name,
    uint64_t             where) {
    struct layout t = table[type];
    const void*   from = t.shape == CHOICE || t.shape == TAIL ? src : (const uint64_t*)src - 1;
    if (src && adopt(place, from))
        return (void*)(uintptr_t)src;
    uint64_t* base = take_stack(place, true, name, where);
    uint64_t  n = t.size;
    void*     dst = base;
    if (t.shape == CHOICE) {
        struct variant arm;
        memcpy(&arm, (const uint8_t*)table + t.first, sizeof arm);
        n += arm.cleared;
    } else if (t.shape == TAIL) {
        n += 8;
    } else {
        dst = base + 1;
        if (t.shape == VECTOR)
            n = 8;
    }
    if (dst == src)
        return dst;
    cell_assert(n <= SYS_DATA_STACK_SIZE - ((uintptr_t)dst - (uintptr_t)base));
    if (dst != base)
        *base = (uintptr_t)base + (t.shape == VECTOR ? SPLIT : (n + 15) & ~UINT64_C(7));
    if (src)
        app_assign(table, type, dst, src);
    else
        memset(dst, 0, n);
    return dst;
}

int64_t app_split_room(const void* dst, uint64_t n, uint64_t stride) {
    uint64_t room = (uintptr_t)dst >= SYS_SPACE_VA ? app_rows_room(dst) : SPLIT - 16;
    return stride && n < room / stride;
}

void app_split_trim(int64_t* dst, int replace) {
    app_stack_trim(dst, replace);
    empty_slices(dst);
}
