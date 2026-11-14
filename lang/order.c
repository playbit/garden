/* lang/order.c: the merge of a namespace's order as a list (docs/source.md
 * 5, "The order is merged as a list"), after the names: what each side
 * moved is what a longest increasing run of base positions leaves out;
 * the entries no side moved are the skeleton, in the base's order; every
 * other entry falls in the gap after the nearest skeleton entry before it
 * on the side that placed it, and a gap holds the lower head's entries,
 * then the higher head's. Nothing conflicts, and the result is a function
 * of the three lists, so a merge one way and the other is one result.
 *
 * Every array is static and sized for ORDER_IDS identities; a call is at
 * most two O(n^2) passes of n <= NS_ENTRIES_MAX, one a side. */
#include <string.h>
#include "lang/order.h"

#define HELD_LO  0x01u
#define HELD_HI  0x02u
#define MOVED_LO 0x04u
#define MOVED_HI 0x08u
#define SKELETON 0x10u

static uint32_t base_pos[ORDER_IDS]; /* ORDER_NONE for an entry the base does not hold */
static uint8_t  flags[ORDER_IDS];
static uint32_t gap_after[ORDER_IDS]; /* a skeleton entry's: 1 for the first, the head's gap 0 */

/* The base entries one side holds that it moved: those off the longest
 * increasing run of their base positions in the side's order. dp_i is the
 * run's length ending at i, pred_i the smallest j before it that one
 * shorter run ends at, and the run kept is the one from the smallest i
 * whose dp_i is the largest. */
static void side_moves(const uint32_t* side, uint32_t n, uint8_t held, uint8_t moved) {
    static uint32_t seq[NS_ENTRIES_MAX]; /* the side's base entries, in its order */
    static uint32_t dp[NS_ENTRIES_MAX];
    static uint32_t pred[NS_ENTRIES_MAX];
    static uint8_t  kept_run[NS_ENTRIES_MAX];
    uint32_t        k = 0;
    for (uint32_t i = 0; i < n; i++) {
        flags[side[i]] |= held;
        if (base_pos[side[i]] != ORDER_NONE) {
            seq[k++] = side[i];
        }
    }
    uint32_t best = 0;
    uint32_t best_len = 0;
    /* Bound: k * k / 2 turns, k <= NS_ENTRIES_MAX. */
    for (uint32_t i = 0; i < k; i++) {
        dp[i] = 1;
        pred[i] = ORDER_NONE;
        kept_run[i] = 0;
        for (uint32_t j = 0; j < i; j++) {
            if (base_pos[seq[j]] < base_pos[seq[i]] && dp[j] + 1 > dp[i]) {
                dp[i] = dp[j] + 1;
                pred[i] = j;
            }
        }
        if (dp[i] > best_len) {
            best_len = dp[i];
            best = i;
        }
    }
    /* Bound: the run is at most k long. */
    for (uint32_t i = best_len > 0 ? best : ORDER_NONE; i != ORDER_NONE; i = pred[i]) {
        kept_run[i] = 1;
    }
    for (uint32_t i = 0; i < k; i++) {
        if (!kept_run[i]) {
            flags[seq[i]] |= moved;
        }
    }
}

/* Whether the entry is lo's to place: a base entry lo moved, or one the
 * base does not hold that lo holds. When both sides moved or hold it, lo
 * places it. */
static int lo_places(uint32_t id) {
    return base_pos[id] != ORDER_NONE ? (flags[id] & MOVED_LO) != 0 : (flags[id] & HELD_LO) != 0;
}

/* The entries side places, kept and not of the skeleton, in its order,
 * each with the gap it falls in: the gap after the nearest skeleton entry
 * before it in the side's order. The gaps never decrease along the list,
 * since a side holds the skeleton in the base's order. Their count. */
static uint32_t side_placed(
    const uint32_t* side, uint32_t n, int lo, const uint8_t* kept, uint32_t* id, uint32_t* gap) {
    uint32_t count = 0;
    uint32_t at = 0;
    for (uint32_t i = 0; i < n; i++) {
        uint32_t x = side[i];
        if (flags[x] & SKELETON) {
            at = gap_after[x];
        } else if (kept[x] && lo_places(x) == lo) {
            id[count] = x;
            gap[count++] = at;
        }
    }
    return count;
}

static int list_ok(const uint32_t* list, uint32_t n, uint32_t ids, uint8_t bit) {
    if (n > NS_ENTRIES_MAX) {
        return 0;
    }
    for (uint32_t i = 0; i < n; i++) {
        if (list[i] >= ids || (flags[list[i]] & bit) != 0) {
            return 0;
        }
        flags[list[i]] |= bit;
    }
    return 1;
}

uint32_t order_merge(
    const uint32_t* base,
    uint32_t        base_n,
    const uint32_t* lo,
    uint32_t        lo_n,
    const uint32_t* hi,
    uint32_t        hi_n,
    const uint8_t*  kept,
    uint32_t        ids,
    uint32_t*       out,
    struct out*     err) {
    static uint32_t skeleton[NS_ENTRIES_MAX];
    static uint32_t lo_id[NS_ENTRIES_MAX];
    static uint32_t lo_gap[NS_ENTRIES_MAX];
    static uint32_t hi_id[NS_ENTRIES_MAX];
    static uint32_t hi_gap[NS_ENTRIES_MAX];
    if (ids > ORDER_IDS) {
        out_printf(err, "lang: internal: an order merge of %u identities\n", ids);
        return ORDER_NONE;
    }
    memset(flags, 0, ids);
    /* each list's identities in range and none twice, the bits cleared after */
    if (!list_ok(base, base_n, ids, HELD_LO) || !list_ok(lo, lo_n, ids, HELD_HI)
        || !list_ok(hi, hi_n, ids, MOVED_LO))
    {
        out_put(err, "lang: internal: an order merge of lists that are not ones\n");
        return ORDER_NONE;
    }
    memset(flags, 0, ids);
    for (uint32_t i = 0; i < ids; i++) {
        base_pos[i] = ORDER_NONE;
    }
    for (uint32_t i = 0; i < base_n; i++) {
        base_pos[base[i]] = i;
    }
    side_moves(lo, lo_n, HELD_LO, MOVED_LO);
    side_moves(hi, hi_n, HELD_HI, MOVED_HI);
    uint32_t skeleton_n = 0;
    for (uint32_t i = 0; i < base_n; i++) {
        uint32_t x = base[i];
        if (kept[x] && (flags[x] & (MOVED_LO | MOVED_HI)) == 0) {
            flags[x] |= SKELETON;
            skeleton[skeleton_n++] = x;
            gap_after[x] = skeleton_n;
        }
    }
    uint32_t lo_count = side_placed(lo, lo_n, 1, kept, lo_id, lo_gap);
    uint32_t hi_count = side_placed(hi, hi_n, 0, kept, hi_id, hi_gap);
    uint32_t n = 0;
    uint32_t a = 0;
    uint32_t b = 0;
    /* Bound: the head's gap and one a skeleton entry; each entry once. */
    for (uint32_t g = 0; g <= skeleton_n; g++) {
        if (g > 0) {
            out[n++] = skeleton[g - 1];
        }
        while (a < lo_count && lo_gap[a] == g) {
            out[n++] = lo_id[a++];
        }
        while (b < hi_count && hi_gap[b] == g) {
            out[n++] = hi_id[b++];
        }
    }
    uint32_t want = 0;
    for (uint32_t i = 0; i < ids; i++) {
        want += kept[i] != 0;
    }
    if (a != lo_count || b != hi_count || n != want) {
        out_printf(err, "lang: internal: an order merge placed %u of %u entries\n", n, want);
        return ORDER_NONE;
    }
    return n;
}
