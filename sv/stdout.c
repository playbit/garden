/* sv/stdout.c: serialized cell output, separate from sv's diagnostic writes. */
#include "sv/print.h"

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
    if (!__atomic_compare_exchange_n(
            &stdout_word, &c, 1, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
    {
        if (c != 2) {
            c = __atomic_exchange_n(&stdout_word, 2, __ATOMIC_ACQUIRE);
        }
        while (c != 0) { /* Bound: each wait ends when the current stdout write does */
            (void)linux_futex_wait(&stdout_word, 2);
            c = __atomic_exchange_n(&stdout_word, 2, __ATOMIC_ACQUIRE);
        }
    }
}

static int64_t stdout_unlock(void) {
    if (__atomic_exchange_n(&stdout_word, 0, __ATOMIC_RELEASE) != 2) {
        return 0;
    }
    int64_t r = linux_futex_wake(&stdout_word, 1);
    return r < 0 ? r : 0;
}

int64_t write_stdout(const void* buf, uint64_t n) {
    stdout_lock();
    int64_t r = write_all(SV_STDOUT, buf, n);
    int64_t unlocked = stdout_unlock();
    return r < 0 ? r : unlocked;
}
