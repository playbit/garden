/* Included in a private copy of bedrock/cell.c for a single benchmark VM.
 * All updates are under the normal Bedrock lock. The guest uses two NOPs
 * around each interval. No logging or clock calls per message. */
#include "bedrock/linux.h"

static uint64_t bells, sends, payload_bytes, creates, child_sends, refused;

/* Linux arm64 getrusage. The first two timevals are user and system. */
static uint64_t cpu(int64_t who) {
    int64_t usage[18] = {0};
    if (linux_call6(165, who, (int64_t)(uintptr_t)usage, 0, 0, 0, 0) != 0)
        bedrock_die("channel study: getrusage failed");
    return (uint64_t)(usage[0] + usage[2]) * 1000000000u
           + (uint64_t)(usage[1] + usage[3]) * 1000u;
}

static void sample(struct cell* c) {
    static uint64_t start[8];
    static int active;
    uint32_t live = 0;
    for (uint32_t i = 0; i < bedrock_cell_count; i++) {
        struct cell* p = bedrock_cell(i);
        if (p->state == CELL_RUNNABLE || p->state == CELL_WAITING) {
            live++;
        }
    }
    uint64_t now[] = { bells, sends, payload_bytes, creates, child_sends,
                       cpu(0), share_held(cell_share(c)), refused };
    if (!active) {
        memcpy(start, now, sizeof now);
    } else {
        print_str(BEDROCK_STDERR, "STUDY ");
        print_u64(BEDROCK_STDERR, live);
        for (uint32_t i = 0; i < 8; i++) {
            print_str(BEDROCK_STDERR, " ");
            print_i64(BEDROCK_STDERR, (int64_t)now[i] - (int64_t)start[i] - (i == 0));
        }
        print_str(BEDROCK_STDERR, "\n");
    }
    active = !active;
}
