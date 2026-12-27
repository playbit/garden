/* Track C. The read-only part of CAP_CLONE, ending immediately before
 * cell_cap_reserve. Section GC keeps the production checks we call. */
#include "bedrock/cap.c"
#include "bedrock/cell.c"
#include "bedrock/test/trial.h"
#include "bedrock/test/clone_trace.h"
#include "bedrock/test/lookup.h"

/* object_at reports a broken fixture through the ordinary host hook. */
_Noreturn void host_exit_group(int64_t code) {
    linux_exit_group(code);
}

struct grant {
    struct cap* source;
    uint32_t    kind, rights;
};

typedef int64_t check(struct cap_table*, const struct sys_slot*, struct grant*);
extern int64_t  probe_abi(struct cap_table*, const struct sys_slot*, struct grant*, check*);
extern int64_t  g_clone_rights(uint32_t kind, uint64_t held, uint64_t request);

/* dispatch and op_cap_clone reject malformed submissions before lookup. */
static bool valid(const struct sys_slot* s) {
    return s->flags == 0 && s->b != 0 && (s->c | s->d | s->e | s->f) == 0;
}

static int64_t c_check(struct cap_table* t, const struct sys_slot* s, struct grant* out) {
    if (!valid(s))
        return SYS_E_INVALID;
    struct cap* k = cap_lookup(t, s->a, 0);
    if (!k)
        return SYS_E_INVALID;
    uint32_t kind = object_at(k->object)->kind;
    int64_t  r = clone_rights(kind, k, s);
    if (r == 0)
        *out = (struct grant){ k, kind, (uint32_t)s->b };
    return r;
}

static int64_t shell_check(struct cap_table* t, const struct sys_slot* s, struct grant* out) {
    if (!valid(s))
        return SYS_E_INVALID;
    struct cap* k = shell_lookup(t, s->a, 0);
    if (!k)
        return SYS_E_INVALID;
    uint32_t kind = object_at(k->object)->kind;
    int64_t  r = g_clone_rights(kind, k->rights, s->b);
    if (r == 0) {
        if (s->b > UINT32_MAX)
            finish("G allowed a truncated request\n");
        *out = (struct grant){ k, kind, (uint32_t)s->b };
    }
    return r;
}

/* One synthetic handle per trace row. Slot zero stays invalid. */
#define TOP ((COUNT / CAP_STEP + 1) * CAP_STEP)
_Static_assert(TOP <= SYS_CAP_SLOTS, "trace fits one table");
static struct fixture {
    struct cap_table table;
    struct cap       slots[TOP];
    struct object    rows[COUNT];
    struct sys_slot  requests[COUNT];
} data, before;

static void unchanged(void) {
    if (memcmp(&before, &data, sizeof data))
        finish("clone check changed table, objects or submissions\n");
}

static void compare(const struct sys_slot* s, int64_t expected, struct cap* source, uint32_t kind) {
    struct sys_slot saved;
    memcpy(&saved, s, sizeof saved);
    struct grant c = { 0 }, g = { 0 };
    int64_t      cr = c_check(&data.table, s, &c);
    int64_t      gr = probe_abi(&data.table, s, &g, shell_check);
    uint32_t     rights = source ? (uint32_t)s->b : 0;
    if (cr != expected || gr != expected || c.source != source || g.source != source
        || c.kind != kind || g.kind != kind || c.rights != rights || g.rights != rights
        || memcmp(&saved, s, sizeof saved))
    {
        print_str(BEDROCK_STDERR, "clone check mismatch handle/request/C/G ");
        print_hex(BEDROCK_STDERR, s->a);
        print_str(BEDROCK_STDERR, " ");
        print_hex(BEDROCK_STDERR, s->b);
        print_str(BEDROCK_STDERR, " ");
        print_i64(BEDROCK_STDERR, cr);
        print_str(BEDROCK_STDERR, " ");
        print_i64(BEDROCK_STDERR, gr);
        finish("\n");
    }
}

/* No object table yet. Even a request that would fail the rights
 * check must stop at the earlier refusal. */
static void invalid(void) {
    struct sys_slot s = { .op = SYS_OP_CAP_CLONE, .a = SYS_HANDLE(7ULL, 3), .b = UINT64_MAX };
    compare(&s, SYS_E_INVALID, NULL, 0); /* unstarted */
    unchanged();
    data.table = (struct cap_table){ .slots = data.slots, .top = CAP_STEP };
    data.slots[3] = (struct cap){ .generation = 7, .rights = SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE };
    data.slots[4].object = 6; /* free-list link */
    data.slots[5] = (struct cap){ .generation = 8, .dormant = true };
    memcpy(&before, &data, sizeof data);
    const uint64_t bad[] = {
        0,
        3,
        SYS_HANDLE(7ULL, 0),
        SYS_HANDLE(7ULL, CAP_STEP),
        SYS_HANDLE(7ULL, SYS_CAP_SLOTS - 1),
        s.a | (1ULL << 63),
        SYS_HANDLE(6ULL, 3),
        SYS_HANDLE(7ULL, 4),
        SYS_HANDLE(8ULL, 5),
    };
    for (uint32_t i = 0; i < sizeof bad / sizeof bad[0]; i++) {
        struct sys_slot x = s;
        x.a = bad[i];
        compare(&x, SYS_E_INVALID, NULL, 0);
    }
    s.flags = 1;
    compare(&s, SYS_E_INVALID, NULL, 0);
    s.flags = 0;
    s.b = 0;
    compare(&s, SYS_E_INVALID, NULL, 0);
    s.b = SYS_RIGHT_SNAPSHOT;
    uint64_t* unused[] = { &s.c, &s.d, &s.e, &s.f };
    for (uint32_t i = 0; i < 4; i++) {
        *unused[i] = 1ULL << 63;
        compare(&s, SYS_E_INVALID, NULL, 0);
        *unused[i] = 0;
    }
    unchanged();
}

/* Change the object and rights behind the same index. The first
 * handle must never convey the new Clipboard's authority. */
static void reuse(void) {
    data.table = (struct cap_table){ .slots = data.slots, .top = CAP_STEP };
    objects = data.rows;
    object_made = 1;
    struct cap*     k = &data.slots[3];
    struct sys_slot s = {
        .op = SYS_OP_CAP_CLONE, .a = SYS_HANDLE(7ULL, 3), .b = SYS_RIGHT_SNAPSHOT
    };
    *k = (struct cap){ .generation = 7, .rights = SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE };
    objects[0].kind = SYS_OBJ_SPACE;
    memcpy(&before, &data, sizeof data);
    compare(&s, 0, k, SYS_OBJ_SPACE);
    s.b |= 1ULL << 63;
    compare(&s, SYS_E_RIGHTS, NULL, 0);
    unchanged();

    *k = (struct cap){ .generation = 9, .rights = SYS_RIGHT_WRITE | SYS_RIGHT_DUPLICATE };
    objects[0].kind = SYS_OBJ_CLIPBOARD;
    memcpy(&before, &data, sizeof data);
    s.b = SYS_RIGHT_WRITE;
    compare(&s, SYS_E_INVALID, NULL, 0);
    s.a = SYS_HANDLE(9ULL, 3);
    compare(&s, 0, k, SYS_OBJ_CLIPBOARD);
    unchanged();
}

static uint32_t replay(void) {
    memset(&data, 0, sizeof data);
    data.table = (struct cap_table){ .slots = data.slots, .top = TOP };
    objects = data.rows;
    object_made = COUNT;
    for (uint32_t i = 0; i < COUNT; i++) {
        uint32_t object = COUNT - 1 - i;
        data.rows[object].kind = trace[i].kind;
        uint64_t generation = SYS_HANDLE_GENERATION_MAX - i;
        data.slots[i + 1] =
            (struct cap){ .generation = generation, .object = object, .rights = trace[i].held };
        data.requests[i] = (struct sys_slot){
            .op = SYS_OP_CAP_CLONE, .a = SYS_HANDLE(generation, i + 1), .b = trace[i].request
        };
    }
    memcpy(&before, &data, sizeof data);
    uint32_t denied = 0;
    for (uint32_t i = 0; i < COUNT; i++) {
        if (trace[i].allowed)
            compare(&data.requests[i], 0, &data.slots[i + 1], trace[i].kind);
        else {
            compare(&data.requests[i], SYS_E_RIGHTS, NULL, 0);
            denied++;
        }
        struct sys_slot stale = data.requests[i];
        stale.a ^= 1ULL << 62;
        compare(&stale, SYS_E_INVALID, NULL, 0);
    }
    unchanged();
    return denied;
}

#define PASSES 8192
__attribute__((noinline)) static uint64_t measure(check* decide, uint32_t denied) {
    struct grant out;
    uint64_t     sum = 0;
    uint64_t     start = ticks();
    for (uint32_t pass = 0; pass < PASSES; pass++) {
        for (uint32_t i = 0; i < COUNT; i++)
            sum += decide(&data.table, &data.requests[i], &out) == SYS_E_RIGHTS;
    }
    uint64_t elapsed = ticks() - start;
    unchanged();
    if (sum != (uint64_t)denied * PASSES)
        finish("wrong timed clone refusal count\n");
    return elapsed;
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    invalid();
    reuse();
    uint32_t denied = replay();
    print_str(BEDROCK_STDERR, "clone trace allowed/rights/stale ");
    print_u64(BEDROCK_STDERR, COUNT - denied);
    print_str(BEDROCK_STDERR, " ");
    print_u64(BEDROCK_STDERR, denied);
    print_str(BEDROCK_STDERR, " ");
    print_u64(BEDROCK_STDERR, COUNT);
    print_str(BEDROCK_STDERR, "\n");
    begin_samples(COUNT * PASSES);
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = measure(i & 1 ? shell_check : c_check, denied);
        uint64_t next = measure(i & 1 ? c_check : shell_check, denied);
        print_pair(i, first, next);
    }
    finish("clone_check comparison passed\n");
}
