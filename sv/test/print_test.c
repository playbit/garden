/* Check the console writes made by the supervisor's diagnostic formatter. */
#include "sv/print.h"
#include "sv/test/print.h"

#include <assert.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static struct print_line lines[2];
static char              bytes[sizeof lines[0].buf + sizeof "next\n"];
static size_t            length;
static unsigned          calls;
static bool              short_write;
static int64_t           expected_fd = SV_STDERR;
static unsigned          thread;

struct print_line* sv_print_line(void) {
    return &lines[thread];
}

int64_t linux_write(int64_t fd, const void* buf, uint64_t n) {
    assert(fd == expected_fd);
    calls++;
    if (short_write && calls == 1)
        return -LINUX_EINTR;
    if (short_write && n > 3)
        n = 3;
    assert(n <= sizeof bytes - length);
    memcpy(bytes + length, buf, n);
    length += n;
    return (int64_t)n;
}

_Noreturn void linux_exit_group(int64_t code) {
    fprintf(stderr, "printtest: unexpected exit %lld\n", (long long)code);
    abort();
}

int main(void) {
    print_str(SV_STDERR, "sv: cell ");
    print_u64(SV_STDERR, 12);
    print_str(SV_STDERR, ": exit ");
    print_i64(SV_STDERR, -3);
    assert(calls == 0);
    print_str(SV_STDERR, "\n");
    const char expected[] = "sv: cell 12: exit -3\n";
    assert(calls == 1 && length == sizeof expected - 1);
    assert(memcmp(bytes, expected, length) == 0);

    length = 0;
    calls = 0;
    print_str(SV_STDERR, "first");
    thread = 1;
    print_bytes(SV_STDERR, "a\nb\nc", 5);
    assert(calls == 2 && length == 4 && memcmp(bytes, "a\nb\n", 4) == 0);
    thread = 0;
    print_str(SV_STDERR, "\n");
    thread = 1;
    print_str(SV_STDERR, "\n");
    const char records[] = "a\nb\nfirst\nc\n";
    assert(calls == 4 && length == sizeof records - 1 && memcmp(bytes, records, length) == 0);

    expected_fd = SV_STDOUT;
    length = 0;
    calls = 0;
    print_str(SV_STDOUT, "raw");
    assert(calls == 1 && length == 3 && memcmp(bytes, "raw", 3) == 0);

    expected_fd = SV_STDERR;
    length = 0;
    calls = 0;
    short_write = true;
    print_hex(SV_STDERR, 0xab);
    print_str(SV_STDERR, "\n");
    const char hex[] = "0x00000000000000ab\n";
    assert(calls > 2 && length == sizeof hex - 1 && memcmp(bytes, hex, length) == 0);

    char full[sizeof lines[0].buf];
    memset(full, 'x', sizeof full);
    full[sizeof full - 1] = '\n';
    short_write = false;
    length = 0;
    calls = 0;
    print_bytes(SV_STDERR, full, sizeof full);
    assert(calls == 1 && length == sizeof full && memcmp(bytes, full, length) == 0);

    length = 0;
    calls = 0;
    print_str(SV_STDERR, "x");
    print_bytes(SV_STDERR, full, sizeof full);
    print_str(SV_STDERR, "next\n");
    assert(calls == 2 && length == sizeof full + 5);
    assert(memcmp(bytes, full, sizeof full - 4) == 0);
    assert(memcmp(bytes + sizeof full - 4, "...\nnext\n", 9) == 0);
    puts("printtest: diagnostic records and short writes passed");
    return 0;
}
