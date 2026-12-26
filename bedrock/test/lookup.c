/* Track C. Use the production lookup and its private object table.
 * The linker drops everything else in cap.c. */
#include "bedrock/cap.c"
#include "bedrock/mem.h"
#include "bedrock/test/trial.h"

extern uint64_t g_lookup_index(uint64_t handle, uint64_t top);
extern int64_t  g_lookup_match(
    uint64_t generation, uint64_t current, uint32_t dormant, uint32_t kind, uint32_t wanted);

typedef struct cap* lookup(struct cap_table*, uint64_t, uint32_t);
extern struct cap*  probe_abi(struct cap_table*, uint64_t, uint32_t, lookup*);

/* No concurrent writer in this trial. In Bedrock the caller would have
 * to hold the lock throughout, including while using the result. */
static struct cap* shell_lookup(struct cap_table* t, uint64_t handle, uint32_t wanted) {
    uint64_t index = g_lookup_index(handle, t->top);
    if (index == 0)
        return NULL;
    if (index >= t->top || index != SYS_HANDLE_INDEX(handle))
        finish("bad index from G\n");
    struct cap* c = &t->slots[index];
    /* A free slot holds a free-list link. A dormant lender has no
     * accessible object. Never follow either as an object index. */
    uint64_t generation = SYS_HANDLE_GENERATION(handle);
    uint32_t kind = 0;
    if (c->generation == generation && !c->dormant && wanted)
        kind = objects[c->object].kind;
    int64_t match = g_lookup_match(generation, c->generation, c->dormant, kind, wanted);
    if (match != 0 && match != 1)
        finish("bad match from G\n");
    return match ? c : NULL;
}

#define LAST    (SYS_CAP_SLOTS - 1)
#define MAX_GEN SYS_HANDLE_GENERATION_MAX
#define SIGN    (1ULL << 63)
static struct cap    slots[SYS_CAP_SLOTS], before[SYS_CAP_SLOTS];
static struct object rows[2] = { { .kind = SYS_OBJ_MEMORY }, { .kind = SYS_OBJ_SPACE } };

/* The public view of the fixture. Zero in the last column means refusal. */
static const struct sample {
    uint64_t handle;
    uint32_t kind, expected;
} trace[] = {
    { SYS_HANDLE(7ULL, 3), SYS_OBJ_MEMORY, 3 },
    { SYS_HANDLE(7ULL, 3), 0, 3 },
    { SYS_HANDLE(7ULL, 3), SYS_OBJ_SPACE, 0 },
    { SYS_HANDLE(7ULL, 3), UINT32_MAX, 0 },
    { SYS_HANDLE(7ULL, 3) | SIGN, 0, 0 },
    { SYS_HANDLE(6ULL, 3), 0, 0 },
    { SYS_HANDLE(7ULL, 3) | (1ULL << 62), 0, 0 },
    { SYS_HANDLE(7ULL, 4), SYS_OBJ_MEMORY, 0 }, /* free */
    { SYS_HANDLE(8ULL, 5), 0, 0 },              /* dormant */
    { SYS_HANDLE(8ULL, 5), SYS_OBJ_MEMORY, 0 },
    { SYS_HANDLE(MAX_GEN, LAST), SYS_OBJ_SPACE, LAST },
    { SYS_HANDLE(MAX_GEN, LAST), 0, LAST },
    { SYS_HANDLE(1ULL, LAST), SYS_OBJ_SPACE, 0 },
    { SYS_HANDLE(1ULL, 1), SYS_OBJ_SPACE, 1 },
    { SYS_HANDLE(1ULL, 1), SYS_OBJ_MEMORY, 0 },
    { SYS_HANDLE(MAX_GEN, 1), 0, 0 },
    { SYS_HANDLE(7ULL, 0), 0, 0 },
    { 0, 0, 0 },
    { 4, 0, 0 },
    { UINT64_MAX, 0, 0 },
};

#define COUNT  (sizeof trace / sizeof trace[0])
#define PASSES (1U << 19)

static void compare(struct cap_table* t, uint64_t handle, uint32_t kind, uint32_t expected) {
    struct cap* want = expected ? &slots[expected] : NULL;
    struct cap* c = cap_lookup(t, handle, kind);
    struct cap* g = probe_abi(t, handle, kind, shell_lookup);
    if (c != want || g != want) {
        print_str(BEDROCK_STDERR, "lookup mismatch handle ");
        print_hex(BEDROCK_STDERR, handle);
        print_str(BEDROCK_STDERR, " kind ");
        print_u64(BEDROCK_STDERR, kind);
        finish("\n");
    }
}

static void check(uint32_t top) {
    struct cap_table t = { .slots = top ? slots : NULL, .top = top };
    struct cap_table saved;
    struct object    original[2];
    memcpy(&saved, &t, sizeof t);
    memcpy(original, rows, sizeof rows);
    memcpy(before, slots, sizeof slots);
    /* At generation 7 only slot 3 is visible. Check even the index
     * decisions which a later refusal could otherwise hide. */
    for (uint32_t i = 0; i < SYS_CAP_SLOTS; i++) {
        uint64_t h = SYS_HANDLE(7ULL, i);
        if (g_lookup_index(h, top) != (i < top ? i : 0) || g_lookup_index(h | SIGN, top) != 0
            || g_lookup_index(i, top) != 0)
            finish("bad handle validation\n");
        compare(&t, h, 0, i == 3 && i < top ? 3 : 0);
    }
    for (uint32_t i = 0; i < COUNT; i++) {
        const struct sample* x = &trace[i];
        compare(&t, x->handle, x->kind, x->expected < top ? x->expected : 0);
    }
    if (memcmp(&saved, &t, sizeof t) || memcmp(original, rows, sizeof rows)
        || memcmp(before, slots, sizeof slots))
        finish("lookup changed state\n");
}

__attribute__((noinline)) static uint64_t measure(lookup* find, struct cap_table* t) {
    uint64_t sum = 0, denied = 0;
    for (uint32_t i = 0; i < COUNT; i++)
        denied += trace[i].expected == 0;
    uint64_t start = ticks();
    for (uint32_t pass = 0; pass < PASSES; pass++) {
        for (uint32_t i = 0; i < COUNT; i++)
            sum += find(t, trace[i].handle, trace[i].kind) == NULL;
    }
    uint64_t elapsed = ticks() - start;
    if (sum != denied * PASSES)
        finish("wrong lookup refusal count\n");
    return elapsed;
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    slots[1] = (struct cap){ .generation = 1, .object = 1, .rights = SYS_RIGHT_READ };
    slots[3] = (struct cap){ .generation = 7, .object = 0, .rights = SYS_RIGHT_WRITE };
    slots[4].object = 6;
    slots[5] = (struct cap){ .generation = 8, .dormant = true };
    slots[LAST] = (struct cap){ .generation = MAX_GEN, .object = 1, .rights = SYS_RIGHT_READ };
    /* No object storage at all. The wildcard, stale, free and dormant
     * cases below must be decided without consulting it. */
    struct cap_table t = { .slots = slots, .top = SYS_CAP_SLOTS };
    compare(&t, SYS_HANDLE(7ULL, 3), 0, 3);
    compare(&t, SYS_HANDLE(6ULL, 3), SYS_OBJ_MEMORY, 0);
    compare(&t, SYS_HANDLE(7ULL, 4), SYS_OBJ_MEMORY, 0);
    compare(&t, SYS_HANDLE(8ULL, 5), SYS_OBJ_MEMORY, 0);
    objects = rows;
    check(0);
    check(CAP_STEP);
    check(SYS_CAP_SLOTS);
    begin_samples(COUNT * PASSES);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = measure(i & 1 ? shell_lookup : cap_lookup, &t);
        uint64_t next = measure(i & 1 ? cap_lookup : shell_lookup, &t);
        print_pair(i, first, next);
    }
    finish("lookup comparison passed\n");
}
