/* sv/stdout.c: serialized cell output, separate from sv's diagnostic writes. */
#include "sv/print.h"
#include "sv/sv.h"

#ifdef SV_STDOUT_TEST
    #include "sv/test/stdout.h"
#else
    #include "sv/linux.h"
#endif

/* Cell lines from different service threads share stdout. This lock is
 * deliberately independent of sv_lock: a back-pressured sink may stop
 * writers, but it cannot stop supervisor work for cells that are not writing. */
static volatile uint32_t stdout_word;

static void stdout_lock(void) {
    uint32_t c = 0;
    if (!__atomic_compare_exchange_n(&stdout_word, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
        if (c != 2) {
            c = __atomic_exchange_n(&stdout_word, 2, __ATOMIC_ACQUIRE);
        }
        while (c != 0) { /* Bound: each wait ends when the current stdout write does */
            (void)linux_futex_wait(&stdout_word, 2);
            c = __atomic_exchange_n(&stdout_word, 2, __ATOMIC_ACQUIRE);
        }
    }
}

static void stdout_unlock(void) {
    if (__atomic_exchange_n(&stdout_word, 0, __ATOMIC_RELEASE) == 2) {
        if (linux_futex_wake(&stdout_word, 1) < 0) {
            sv_die("futex wake failed");
        }
    }
}

int64_t write_stdout(const void* buf, uint64_t n) {
    stdout_lock();
    int64_t r = write_all(SV_STDOUT, buf, n);
    stdout_unlock();
    return r;
}

/* Only init's fatal shutdown can skip its service thread's next turn.
 * begin and wait are serialized by sv_lock. end runs before reacquiring
 * it; the ordinary end needs no syscall. 1: in flight, 2: shutdown waits. */
static volatile uint32_t init_write;

void init_stdout_begin(void) {
    __atomic_store_n(&init_write, 1, __ATOMIC_RELAXED);
}

void init_stdout_end(void) {
    if (__atomic_exchange_n(&init_write, 0, __ATOMIC_RELEASE) == 2) {
        if (linux_futex_wake(&init_write, 1) < 0)
            sv_die("init stdout wake failed");
    }
}

void init_stdout_wait(void) {
    uint32_t busy = 1;
    if (__atomic_compare_exchange_n(&init_write, &busy, 2, 0, __ATOMIC_ACQUIRE, __ATOMIC_ACQUIRE)) {
        while (__atomic_load_n(&init_write, __ATOMIC_ACQUIRE) != 0) {
            (void)linux_futex_wait(&init_write, 2);
        }
    }
}
