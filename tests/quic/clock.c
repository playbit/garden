/* A cell can resume well after sv sampled its clock. Such a delay during
 * packet-clock calibration must not shorten a subsequent WAIT_RETRY. */
#include "cell/cell.h"
#include "apps/quic-clock.h"
#include <assert.h>

static const uint64_t ms = 1000000;
static uint64_t       wall_ns, tick_ns, resume_delay, samples;

static void advance(uint64_t ns) {
    wall_ns += ns;
    tick_ns += ns;
}

uint64_t cell_ticks(void) {
    return tick_ns;
}

uint64_t cell_ticks_per_second(void) {
    return 1000000000;
}

int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    assert(op == SYS_OP_CLOCK && !(a | b | c | d | e | f));
    samples++;
    uint64_t sample = wall_ns;
    advance(resume_delay);
    resume_delay = 0;
    return (int64_t)sample;
}

int main(void) {
    advance(1000 * ms);
    resume_delay = 25 * ms;
    (void)packet_now();
    advance(ms);

    uint64_t start = wall_ns;
    event_ns = UINT64_MAX;
    uint64_t due = deadline_after_ms(200);
    assert(due == start + 200 * ms);
    advance(175 * ms);
    event_ns = UINT64_MAX;
    (void)packet_now(); /* The transport has reanchored by the earlier wake. */
    assert(!deadline_reached(due));
    uint64_t reads = samples;
    for (unsigned i = 0; i < 32; i++)
        assert(!deadline_reached(due));
    assert(samples == reads);
    advance(25 * ms);
    event_ns = UINT64_MAX;
    assert(deadline_reached(due));
    return 0;
}
