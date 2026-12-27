/* Common shell for the isolated Track C executables. */
#include "bedrock/linux.h"
#include "bedrock/print.h"

/* One thread and one console. A record needs neither the live
 * console lock nor the simulator's output observer. */
int64_t write_record(int64_t fd, const void* buf, uint64_t n) {
    return write_all(fd, buf, n);
}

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

static uint64_t ticks(void) {
    uint64_t t;
    __asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(t) : : "memory");
    return t;
}

static void begin_samples(uint64_t count) {
    uint64_t hz;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(hz));
    print_str(BEDROCK_STDERR, "Hz ");
    print_u64(BEDROCK_STDERR, hz);
    print_str(BEDROCK_STDERR, " decisions ");
    print_u64(BEDROCK_STDERR, count);
    print_str(BEDROCK_STDERR, "\n");
}

static void print_pair(uint32_t i, uint64_t first, uint64_t next) {
    print_str(BEDROCK_STDERR, "ticks C G ");
    print_u64(BEDROCK_STDERR, i & 1 ? next : first);
    print_str(BEDROCK_STDERR, " ");
    print_u64(BEDROCK_STDERR, i & 1 ? first : next);
    print_str(BEDROCK_STDERR, "\n");
}
