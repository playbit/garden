/* Track C. Take the private production decision verbatim. Section GC
 * drops the rest of cell.c, including dispatch and all cell machinery. */
#include "bedrock/cell.c"
#include "bedrock/linux.h"

typedef int64_t decision(uint32_t kind, uint64_t held, uint64_t request);
extern decision g_clone_rights;
/* tests/compiler/abi.S checks SP and the preserved registers around the call. */
extern int64_t probe_abi(uint32_t, uint64_t, uint64_t, decision*);

static int64_t c_clone_rights(uint32_t kind, uint64_t held, uint64_t request) {
    const struct cap      k = { .rights = (uint32_t)held };
    const struct sys_slot s = { .b = request };
    return clone_rights(kind, &k, &s);
}

/* One thread. Use Bedrock's ordinary console operations. */
struct print_line* bedrock_print_line(void) {
    static struct print_line line;
    return &line;
}

static _Noreturn void finish(const char* message) {
    print_str(BEDROCK_STDERR, message);
    (void)linux_reboot_power_off();
    print_str(BEDROCK_STDERR, "power off returned\n");
    linux_exit_group(2);
}

static const struct sample {
    uint32_t kind, held;
    uint64_t request;
    bool     allowed;
} trace[] = {
#include "clone.inc"
};

#define COUNT  (sizeof trace / sizeof trace[0])
#define PASSES 8192

static int64_t compare(uint32_t kind, uint32_t held, uint64_t request) {
    struct cap      k = { .generation = 7, .object = 1, .rights = held, .charged = true };
    struct sys_slot s = { .op = SYS_OP_CAP_CLONE, .a = SYS_HANDLE(7ULL, 1), .b = request };
    struct cap      before;
    struct sys_slot slot;
    memcpy(&before, &k, sizeof k);
    memcpy(&slot, &s, sizeof s);
    int64_t c = clone_rights(kind, &k, &s);
    int64_t g = probe_abi(kind, k.rights, s.b, g_clone_rights);
    if (g != c || (g != 0 && g != SYS_E_RIGHTS) || memcmp(&k, &before, sizeof k)
        || memcmp(&s, &slot, sizeof s))
    {
        print_str(BEDROCK_STDERR, "clone mismatch kind/held/request/C/G ");
        print_u64(BEDROCK_STDERR, kind);
        print_str(BEDROCK_STDERR, " ");
        print_hex(BEDROCK_STDERR, held);
        print_str(BEDROCK_STDERR, " ");
        print_hex(BEDROCK_STDERR, request);
        print_str(BEDROCK_STDERR, " ");
        print_i64(BEDROCK_STDERR, c);
        print_str(BEDROCK_STDERR, " ");
        print_i64(BEDROCK_STDERR, g);
        finish("\n");
    }
    return g;
}

static uint64_t ticks(void) {
    uint64_t t;
    __asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(t) : : "memory");
    return t;
}

/* Same indirect call site, input loads and accumulation for both. */
__attribute__((noinline)) static uint64_t measure(decision* decide, uint64_t denied) {
    uint64_t sum = 0;
    uint64_t start = ticks();
    for (uint32_t pass = 0; pass < PASSES; pass++) {
        for (uint32_t i = 0; i < COUNT; i++) {
            const struct sample* x = &trace[i];
            sum += decide(x->kind, x->held, x->request) == SYS_E_RIGHTS;
        }
    }
    uint64_t elapsed = ticks() - start;
    if (sum != denied * PASSES)
        finish("wrong refusal count\n");
    return elapsed;
}

_Noreturn void bedrock_main(uint64_t* sp) {
    (void)sp;
    uint64_t denied = 0;
    for (uint32_t i = 0; i < COUNT; i++) {
        const struct sample* x = &trace[i];
        int64_t              r = compare(x->kind, x->held, x->request);
        if ((r == 0) != x->allowed)
            finish("disagreement with ring trace\n");
        denied += r != 0;
    }
    /* Space, Clipboard and ordinary are the three branches. Exercise
     * every pair of seven-bit masks and every unknown request bit. */
    const uint32_t kinds[] = { SYS_OBJ_SPACE, SYS_OBJ_CLIPBOARD, SYS_OBJ_MEMORY };
    for (uint32_t i = 0; i < 3; i++) {
        for (uint32_t held = 0; held < 128; held++) {
            for (uint64_t request = 0; request < 128; request++)
                compare(kinds[i], held, request);
            for (uint32_t bit = 7; bit < 64; bit++)
                compare(kinds[i], held, (1ULL << bit) | SYS_RIGHT_READ);
        }
        compare(kinds[i], UINT32_MAX, UINT64_MAX);
    }
    uint32_t held = SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE;
    print_str(BEDROCK_STDERR, "Space SNAPSHOT: ");
    print_i64(BEDROCK_STDERR, compare(SYS_OBJ_SPACE, held, SYS_RIGHT_SNAPSHOT));
    print_str(BEDROCK_STDERR, " with bit 63: ");
    print_i64(BEDROCK_STDERR, compare(SYS_OBJ_SPACE, held, SYS_RIGHT_SNAPSHOT | (1ULL << 63)));
    uint64_t hz;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(hz));
    print_str(BEDROCK_STDERR, "\nHz ");
    print_u64(BEDROCK_STDERR, hz);
    print_str(BEDROCK_STDERR, " decisions ");
    print_u64(BEDROCK_STDERR, COUNT * PASSES);
    print_str(BEDROCK_STDERR, "\n");
    for (uint32_t i = 0; i < 10; i++) {
        uint64_t first = measure(i & 1 ? g_clone_rights : c_clone_rights, denied);
        uint64_t next = measure(i & 1 ? c_clone_rights : g_clone_rights, denied);
        print_str(BEDROCK_STDERR, "ticks C G ");
        print_u64(BEDROCK_STDERR, i & 1 ? next : first);
        print_str(BEDROCK_STDERR, " ");
        print_u64(BEDROCK_STDERR, i & 1 ? first : next);
        print_str(BEDROCK_STDERR, "\n");
    }
    finish("clone comparison passed\n");
}
