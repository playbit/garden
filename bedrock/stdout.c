/* bedrock/stdout.c: serialize records by the console or boot-report device they reach. */
#include "bedrock/print.h"
#include "bedrock/bedrock.h"

#ifdef BEDROCK_STDOUT_TEST
    #include "bedrock/test/stdout.h"
#else
    #include "bedrock/linux.h"
    #include "bedrock/sim.h"
#endif

/* Both descriptors initially reach /dev/console. The boot report has its
 * own device and lock from startup, before any service thread is started. */
static volatile uint32_t console_word;
static volatile uint32_t report_word;
bool                     bedrock_boot_report;

/* A signal or a change since the atomic load makes the caller retry. */
static bool wait_for_change(volatile uint32_t* word, uint32_t expected) {
    int64_t r = linux_futex_wait(word, expected);
    return r == 0 || r == -LINUX_EAGAIN || r == -LINUX_EINTR;
}

static void record_lock(volatile uint32_t* word) {
    uint32_t c = 0;
    if (!__atomic_compare_exchange_n(word, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        if (c != 2) {
            c = __atomic_exchange_n(word, 2, __ATOMIC_ACQUIRE);
        }
        while (c != 0) { /* Bound: each wait ends when the current record is written. */
            if (!wait_for_change(word, 2))
                print_lock_failed();
            c = __atomic_exchange_n(word, 2, __ATOMIC_ACQUIRE);
        }
    }
}

int64_t write_record(int64_t fd, const void* buf, uint64_t n) {
#ifndef BEDROCK_STDOUT_TEST
    if (bedrock_sim && fd == BEDROCK_STDOUT) {
        sim_said(buf, n);
    }
#endif
    volatile uint32_t* word =
        fd == BEDROCK_STDERR && bedrock_boot_report ? &report_word : &console_word;
    record_lock(word);
    int64_t r = write_all(fd, buf, n);
    if (__atomic_exchange_n(word, 0, __ATOMIC_RELEASE) == 2) {
        if (linux_futex_wake(word, 1) < 0)
            print_lock_failed();
    }
    return r;
}

/* Only init's fatal shutdown can skip its service thread's next turn.
 * begin and wait are serialized by bedrock_lock. end runs before reacquiring
 * it; the ordinary end needs no syscall. 1: in flight, 2: shutdown waits. */
static volatile uint32_t init_write;

void init_stdout_begin(void) {
    __atomic_store_n(&init_write, 1, __ATOMIC_RELAXED);
}

void init_stdout_end(void) {
    if (__atomic_exchange_n(&init_write, 0, __ATOMIC_RELEASE) == 2) {
        if (linux_futex_wake(&init_write, 1) < 0)
            bedrock_die("init stdout wake failed");
    }
}

void init_stdout_wait(void) {
    uint32_t busy = 1;
    if (__atomic_compare_exchange_n(&init_write, &busy, 2, 0, __ATOMIC_ACQUIRE, __ATOMIC_ACQUIRE)) {
        while (__atomic_load_n(&init_write, __ATOMIC_ACQUIRE) != 0) {
            if (!wait_for_change(&init_write, 2))
                bedrock_die("init stdout wait failed");
        }
    }
}
