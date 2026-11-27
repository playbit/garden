/* Store step 4. Boot repeatedly on one disposable disk. Run storeverify
 * between boots to compare its free pages with the KV counts printed here. */
#include "cell/cell.h"

#include <stdbool.h>

#define KEYS 48
enum phase { FILL, DELETE_KEYS, INTERRUPT, COMPACT, RECOMPACT, REFILL, VERIFY };
static uint8_t value[256 * 1024 - 16]; /* a 64-page overflow run */

static void number(const char* label, uint64_t n) {
    char   digits[20];
    size_t i = sizeof digits;
    do {
        digits[--i] = '0' + n % 10;
        n /= 10;
    } while (n);
    size_t len = 0;
    while (label[len])
        len++;
    cell_write(label, len);
    cell_write(digits + i, sizeof digits - i);
    cell_write("\n", 1);
}

static void check_values(struct kv* s, enum phase step) {
    int64_t r = kv_begin_read(s, 0);
    cell_assert(r >= 0 && kv_verify(s) == 0);
    for (uint8_t k = 0; k < KEYS; k++) {
        const uint8_t* v;
        int64_t        n = kv_get(s, r, &k, 1, &v);
        int            present = step == DELETE_KEYS || (step > DELETE_KEYS && k % 16 == 0)
                              || (step == VERIFY && k < KEYS / 2);
        if (!present) {
            cell_assert(n == KV_E_NOTFOUND);
        } else {
            memset(value, k + 1, sizeof value);
            cell_assert(n == sizeof value && memcmp(v, value, sizeof value) == 0);
        }
    }
    cell_assert(kv_end_read(s, r) == 0);
}

void cell_main(const struct sys_boot_info* boot) {
    struct kv*  s = cell_store();
    enum phase* step = cell_root();
    if (!step) {
        step = cell_palloc(sizeof *step);
        *step = FILL;
        cell_set_root(step);
    }
    check_values(s, *step);
    struct kv_stat st;
    kv_stat(s, &st);
    number("kvreclaim: reopened blocks ", st.blocks);
    number("kvreclaim: reopened free blocks ", st.free_blocks);
    if (*step == VERIFY)
        return;

    struct kv_stat before = st;
    int64_t        both[] = { (int64_t)boot->heap, cell_store_handle() };
    bool           compact = *step == COMPACT || *step == RECOMPACT;
    if (*step == INTERRUPT || compact) {
        uint64_t start = cell_ticks();
        int64_t  result = kv_compact(s);
        if (result == SYS_E_RIGHTS) {
            cell_assert(*step == INTERRUPT);
            kv_stat(s, &st);
            cell_assert(st.txn == before.txn && st.frontier == before.frontier);
            check_values(s, *step);
            cell_write(
                "kvreclaim: discard refused, old roots verified\n",
                sizeof "kvreclaim: discard refused, old roots verified\n" - 1);
            return;
        }
        cell_assert(result > 0);
        uint64_t ticks = cell_ticks() - start;
        number("kvreclaim: compact us ", ticks * 1000000 / cell_ticks_per_second());
    } else {
        int64_t w = kv_begin_write(s, 0);
        cell_assert(w == KV_WRITER);
        for (uint8_t k = 0; k < KEYS; k++) {
            if (*step == DELETE_KEYS && k % 16) {
                cell_assert(kv_del(s, w, &k, 1) == 0);
            } else if (*step == FILL || (*step == REFILL && k % 16 && k < KEYS / 2)) {
                memset(value, k + 1, sizeof value);
                cell_assert(kv_put(s, w, &k, 1, value, sizeof value) == 0);
            }
        }
        cell_assert(kv_commit(s, w) > 0);
    }
    kv_stat(s, &st);
    number("kvreclaim: blocks ", st.blocks);
    number("kvreclaim: free blocks ", st.free_blocks);
    if (*step == REFILL)
        cell_assert(st.blocks == before.blocks && st.free_blocks < before.free_blocks);
    /* On boot three only the heap is committed. The next open must find
     * the previous tree and allocation, including any pages just erased. */
    enum phase phase = *step;
    uint64_t   count = phase == INTERRUPT || compact ? 1 : 2;
    (*step)++;
    uint64_t start = cell_ticks();
    /* Commit the compacted table on its own, as init does at collect().
     * Advance the test's heap counter separately so it adds no block to
     * the table's reservation on the nearly full disk. */
    cell_assert(cell_commit(compact ? &both[1] : both, count, SYS_COMMIT_SYNC) > 0);
    uint64_t ticks = cell_ticks() - start;
    number("kvreclaim: sync us ", ticks * 1000000 / cell_ticks_per_second());
    if (compact)
        cell_assert(cell_commit(both, 1, SYS_COMMIT_SYNC) > 0);
}
