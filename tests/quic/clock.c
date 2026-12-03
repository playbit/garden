/* Model a cell that resumes long after an earlier event sampled the clock.
 * A later WAIT_RETRY must get its full interval on the UDP clock. */
#include "cell/cell.h"
#include "apps/quic-clock.h"
#include <assert.h>

static const uint64_t ms = 1000000;
static uint64_t       wall_ns, resume_delay, samples;

int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    assert(op == SYS_OP_CLOCK && !(a | b | c | d | e | f));
    samples++;
    uint64_t sample = wall_ns;
    wall_ns += resume_delay;
    resume_delay = 0;
    return (int64_t)sample;
}

int main(void) {
    wall_ns = 1000 * ms;
    begin_event();
    resume_delay = 25 * ms;
    (void)event_now();
    uint64_t start = wall_ns;
    begin_event();
    uint64_t due = deadline_after_ms(200);
    assert(due == start + 200 * ms);
    wall_ns += 175 * ms;
    begin_event();
    assert(!deadline_reached(due));
    uint64_t reads = samples;
    for (unsigned i = 0; i < 32; i++)
        assert(!deadline_reached(due));
    assert(samples == reads);
    wall_ns += 25 * ms;
    begin_event();
    assert(deadline_reached(due));
    return 0;
}
