/* Check the console writes made by Bedrock's diagnostic formatter. */
#include "bedrock/print.h"
#include "bedrock/test/print.h"
#include "bedrock/test/stdout.h"

#include <assert.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static struct print_line      lines[2];
static char                   bytes[sizeof lines[0].buf + sizeof "next\n"];
static size_t                 length;
static unsigned               calls;
static bool                   short_write;
static int64_t                expected_fd = BEDROCK_STDERR;
static _Thread_local unsigned thread;
static bool                   no_progress;

/* The first producer pauses after copying its first short prefix. The
 * second either waits for that record or completes on the other device. */
static struct {
    pthread_mutex_t mutex;
    pthread_cond_t  changed;
    bool            active, paused, resume, waiting, finished;
} gate = { .mutex = PTHREAD_MUTEX_INITIALIZER, .changed = PTHREAD_COND_INITIALIZER };

struct print_line* bedrock_print_line(void) {
    return &lines[thread];
}

int64_t linux_write(int64_t fd, const void* buf, uint64_t n) {
    if (gate.active) {
        assert(pthread_mutex_lock(&gate.mutex) == 0);
        if (n > 3)
            n = 3;
        assert(n <= sizeof bytes - length);
        memcpy(bytes + length, buf, n);
        length += n;
        if (thread == 0 && !gate.resume) {
            gate.paused = true;
            assert(pthread_cond_broadcast(&gate.changed) == 0);
            while (!gate.resume)
                assert(pthread_cond_wait(&gate.changed, &gate.mutex) == 0);
        }
        assert(pthread_mutex_unlock(&gate.mutex) == 0);
        return (int64_t)n;
    }
    assert(fd == expected_fd);
    calls++;
    if (no_progress)
        return 0;
    if (short_write && calls == 1)
        return -LINUX_EINTR;
    if (short_write && n > 3)
        n = 3;
    assert(n <= sizeof bytes - length);
    memcpy(bytes + length, buf, n);
    length += n;
    return (int64_t)n;
}

int64_t linux_futex_wait(volatile uint32_t* word, uint32_t value) {
    assert(gate.active && pthread_mutex_lock(&gate.mutex) == 0);
    gate.waiting = true;
    assert(pthread_cond_broadcast(&gate.changed) == 0);
    while (__atomic_load_n(word, __ATOMIC_RELAXED) == value)
        assert(pthread_cond_wait(&gate.changed, &gate.mutex) == 0);
    assert(pthread_mutex_unlock(&gate.mutex) == 0);
    return 0;
}

int64_t linux_futex_wake(volatile uint32_t* word, uint32_t count) {
    (void)word;
    assert(count == 1 && pthread_mutex_lock(&gate.mutex) == 0);
    /* Contention was registered during the first short syscall. Releasing
     * that sink before its whole record is present is already a failure,
     * regardless of which thread wins the subsequent race to run. */
    if (thread == 0)
        assert(length >= 6 && memcmp(bytes, "first\n", 6) == 0);
    assert(pthread_cond_broadcast(&gate.changed) == 0);
    assert(pthread_mutex_unlock(&gate.mutex) == 0);
    return 0;
}

_Noreturn void bedrock_die(const char* msg) {
    fprintf(stderr, "printtest: unexpected Bedrock error: %s\n", msg);
    abort();
}

_Noreturn void linux_exit_group(int64_t code) {
    fprintf(stderr, "printtest: unexpected exit %lld\n", (long long)code);
    abort();
}

struct producer {
    unsigned    id;
    int64_t     fd;
    const char* text;
};

static void* emit(void* arg) {
    const struct producer* p = arg;
    thread = p->id;
    if (p->fd == BEDROCK_STDERR)
        print_str(p->fd, p->text);
    else
        assert(write_record(p->fd, p->text, strlen(p->text)) == 0);
    if (thread == 1) {
        assert(pthread_mutex_lock(&gate.mutex) == 0);
        gate.finished = true;
        assert(pthread_cond_broadcast(&gate.changed) == 0);
        assert(pthread_mutex_unlock(&gate.mutex) == 0);
    }
    return NULL;
}

static void concurrent_records(int64_t first_fd, int64_t next_fd, bool same_device) {
    struct producer first = { 0, first_fd, "first\n" }, next = { 1, next_fd, "second\n" };
    pthread_t       a, b;
    length = 0;
    gate.active = true;
    gate.paused = gate.resume = gate.waiting = gate.finished = false;
    assert(pthread_create(&a, NULL, emit, &first) == 0);
    assert(pthread_mutex_lock(&gate.mutex) == 0);
    while (!gate.paused)
        assert(pthread_cond_wait(&gate.changed, &gate.mutex) == 0);
    assert(pthread_create(&b, NULL, emit, &next) == 0);
    while (!gate.waiting && !gate.finished)
        assert(pthread_cond_wait(&gate.changed, &gate.mutex) == 0);
    assert(gate.waiting == same_device && gate.finished != same_device);
    gate.resume = true;
    assert(pthread_cond_broadcast(&gate.changed) == 0);
    assert(pthread_mutex_unlock(&gate.mutex) == 0);
    assert(pthread_join(a, NULL) == 0 && pthread_join(b, NULL) == 0);
    gate.active = false;
    const char* expected = same_device ? "first\nsecond\n" : "firsecond\nst\n";
    assert(length == strlen(expected) && memcmp(bytes, expected, length) == 0);
}

int main(void) {
    print_str(BEDROCK_STDERR, "bedrock: cell ");
    print_u64(BEDROCK_STDERR, 12);
    print_str(BEDROCK_STDERR, ": exit ");
    print_i64(BEDROCK_STDERR, -3);
    assert(calls == 0);
    print_str(BEDROCK_STDERR, "\n");
    const char expected[] = "bedrock: cell 12: exit -3\n";
    assert(calls == 1 && length == sizeof expected - 1);
    assert(memcmp(bytes, expected, length) == 0);

    length = 0;
    calls = 0;
    print_str(BEDROCK_STDERR, "first");
    thread = 1;
    print_bytes(BEDROCK_STDERR, "a\nb\nc", 5);
    assert(calls == 2 && length == 4 && memcmp(bytes, "a\nb\n", 4) == 0);
    thread = 0;
    print_str(BEDROCK_STDERR, "\n");
    thread = 1;
    print_str(BEDROCK_STDERR, "\n");
    const char records[] = "a\nb\nfirst\nc\n";
    assert(calls == 4 && length == sizeof records - 1 && memcmp(bytes, records, length) == 0);

    expected_fd = BEDROCK_STDOUT;
    length = 0;
    calls = 0;
    print_str(BEDROCK_STDOUT, "raw");
    assert(calls == 1 && length == 3 && memcmp(bytes, "raw", 3) == 0);

    expected_fd = BEDROCK_STDERR;
    length = 0;
    calls = 0;
    short_write = true;
    print_hex(BEDROCK_STDERR, 0xab);
    print_str(BEDROCK_STDERR, "\n");
    const char hex[] = "0x00000000000000ab\n";
    assert(calls > 2 && length == sizeof hex - 1 && memcmp(bytes, hex, length) == 0);

    char full[sizeof lines[0].buf];
    memset(full, 'x', sizeof full);
    full[sizeof full - 1] = '\n';
    short_write = false;
    length = 0;
    calls = 0;
    print_bytes(BEDROCK_STDERR, full, sizeof full);
    assert(calls == 1 && length == sizeof full && memcmp(bytes, full, length) == 0);

    length = 0;
    calls = 0;
    print_str(BEDROCK_STDERR, "x");
    print_bytes(BEDROCK_STDERR, full, sizeof full);
    print_str(BEDROCK_STDERR, "next\n");
    assert(calls == 2 && length == sizeof full + 5);
    assert(memcmp(bytes, full, sizeof full - 4) == 0);
    assert(memcmp(bytes + sizeof full - 4, "...\nnext\n", 9) == 0);
    no_progress = true;
    assert(write_record(BEDROCK_STDERR, "x", 1) == -LINUX_EFAULT);
    no_progress = false;
    concurrent_records(BEDROCK_STDERR, BEDROCK_STDOUT, true);
    bedrock_boot_report = true;
    concurrent_records(BEDROCK_STDOUT, BEDROCK_STDERR, false);
    concurrent_records(BEDROCK_STDERR, BEDROCK_STDERR, true);
    puts("printtest: short writes serialize on each output device");
    return 0;
}
