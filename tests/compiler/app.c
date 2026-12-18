/* N5. The unwrapped executable enters the generated cell_main directly.
 * Link the same G object again with this file's C caller for the ABI tests. */
#include "cell/cell.h"

struct pair {
    int64_t x, y;
};

extern int64_t abi_mixed(
    int64_t, int64_t, struct pair, int64_t, int64_t, int64_t, int64_t, int64_t, int32_t, uint8_t);
extern int64_t   abi_rotate(int64_t, int64_t, int64_t);
extern int64_t   abi_sum(int64_t, int64_t);
extern void      abi_discard(int64_t, int64_t);
extern uintptr_t probe_abi(void*, uintptr_t, size_t, uintptr_t);
extern int64_t   invoke_mixed(const uint64_t*);
extern int64_t   clobber(int64_t);

void app_write(const unsigned char* data, int64_t n) {
    cell_assert(n >= 0);
    cell_write(data, n);
}

_Noreturn void app_exit(int64_t code) {
    cell_exit(code);
}

/* Returning lets the program counter identify the generated BRK. */
void app_overflow(int64_t site) {
    char msg[] = "overflow at line 0\n";
    cell_assert(site >= 1 && site <= 9);
    msg[sizeof msg - 3] += (char)site;
    cell_write(msg, sizeof msg - 1);
}

static const int64_t wide = 0x11223344556677;
static unsigned      calls;

int64_t abi_foreign(
    int64_t     a,
    int64_t     b,
    struct pair p,
    int64_t     c,
    int64_t     d,
    int64_t     e,
    int64_t     f,
    int64_t     g,
    int32_t     tag,
    uint8_t     byte) {
    uintptr_t sp;
    __asm__ volatile("mov %0, sp" : "=r"(sp));
    cell_assert(!(sp & 15));
    cell_assert(a == 11 && b == -22 && p.x == 33 && p.y == -44);
    cell_assert(c == 55 && d == -66 && e == 77 && f == -88);
    cell_assert(g == wide && tag == -1234567 && byte == 237);
    calls++;
    return clobber(a + b + p.x + p.y + c + d + e + f + g + tag + byte);
}

static void check_calls(void) {
    int64_t     want = 3 * (wide - 44 - 1234567 + 237) - 22;
    struct pair p = { 33, -44 };
    int64_t     got = abi_mixed(11, -22, p, 55, -66, 77, -88, wide, -1234567, 237);
    cell_assert(!memcmp(&got, &want, sizeof got));
    uint64_t args[] = {
        11,
        -22,
        33,
        -44,
        55,
        -66,
        77,
        -88,
        wide,
        0x0123456700000000 | (uint32_t)-1234567,
        0xabcdef01234567ed
    };
    cell_assert(probe_abi(args, 0, 0, (uintptr_t)invoke_mixed) == (uint64_t)want);
    cell_assert(calls == 4);
    for (unsigned n = 0; n < 65; n++) {
        int64_t result = n & 1 ? -wide : wide;
        cell_assert(abi_rotate(wide, -wide, n) == result);
        cell_assert(probe_abi((void*)wide, -wide, n, (uintptr_t)abi_rotate) == (uint64_t)result);
    }
    cell_assert(abi_sum(INT64_MAX - 1, 1) == INT64_MAX);
    cell_assert(abi_sum(INT64_MIN + 1, -1) == INT64_MIN);
    abi_discard(INT64_MAX - 1, 1);
    abi_discard(INT64_MIN + 1, -1);
}

static void expect_fault(unsigned entry) {
    int64_t child = cell_fork(entry, NULL, 0, NULL, 0);
    cell_assert(child > 0);
    const struct sys_event* e = cell_event_wait();
    cell_assert(e->kind == SYS_EVENT_READY && e->endpoint == (uint64_t)child);
    cell_event_done();
    e = cell_event_wait();
    struct sys_ended end;
    cell_assert(e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)child);
    cell_assert(e->size == sizeof end);
    memcpy(&end, e->payload, sizeof end);
    cell_event_done();
    cell_assert(end.code == SYS_EXIT_FAULTED && end.flags == SYS_ENDED_READY);
    cell_assert(cell_cap_drop(child) == 0);
}

void __wrap_cell_main(const struct sys_boot_info* boot) {
    if (boot->entry) {
        unsigned i = boot->entry;
        bool     max = i & 1;
        int64_t  a = max ? INT64_MAX : INT64_MIN;
        int64_t  b = max ? 1 : -1;
        cell_write(max ? "max " : "min ", 4);
        if (i <= 2) {
            cell_write("sum ", 4);
            cell_exit(abi_sum(a, b));
        }
        cell_write("discard ", 8);
        abi_discard(a, b);
        cell_exit(1);
    }
    check_calls();
    for (unsigned i = 1; i <= 4; i++)
        expect_fault(i);
    static const char ok[] = "native calls passed\n";
    cell_write(ok, sizeof ok - 1);
    cell_exit(0);
}
