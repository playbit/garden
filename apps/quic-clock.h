/* ngtcp2 expiries and the UDP alarm use absolute supervisor CLOCK_MONOTONIC.
 * Discard the sample when dispatching a new event. Packet processing and
 * all stream waiters in one dispatch can share the same timestamp. */
static uint64_t event_ns = UINT64_MAX;

static void begin_event(void) {
    event_ns = UINT64_MAX;
}

static uint64_t event_now(void) {
    if (event_ns == UINT64_MAX) {
        int64_t ns = hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
        cell_assert(ns >= 0);
        event_ns = (uint64_t)ns;
    }
    return event_ns;
}

static uint64_t deadline_after_ms(uint32_t ms) {
    return event_now() + (uint64_t)ms * 1000000;
}

static int deadline_reached(uint64_t deadline) {
    return event_now() >= deadline;
}
