/* Packet pacing tolerates interpolation between supervisor samples. A caller's
 * wait starts and expires on the same CLOCK_MONOTONIC that drives the UDP timer. */
static uint64_t supervisor_now(void) {
    int64_t ns = hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    cell_assert(ns >= 0);
    return (uint64_t)ns;
}

/* Invalidated for each event. All application deadlines handled in that
 * dispatch share one authoritative sample, even with 32 readers waiting. */
static uint64_t event_ns = UINT64_MAX;

static uint64_t event_now(void) {
    if (event_ns == UINT64_MAX)
        event_ns = supervisor_now();
    return event_ns;
}

static uint64_t deadline_after_ms(uint32_t ms) {
    return event_now() + (uint64_t)ms * 1000000;
}

static int deadline_reached(uint64_t deadline) {
    return event_now() >= deadline;
}

static uint64_t packet_now(void) {
    /* The UDP timer uses Linux CLOCK_MONOTONIC. Interpolate its short intervals
     * with the cell's architectural counter. Reanchor every 100 ms so Linux
     * clock adjustments or a VM pause do not accumulate over a connection. */
    static uint64_t hz, anchor_tick, anchor_ns, last_ns;
    uint64_t        tick = cell_ticks();
    if (!hz || tick < anchor_tick || tick - anchor_tick >= hz / 10) {
        hz = cell_ticks_per_second();
        cell_assert(hz >= 10 && hz <= UINT32_MAX);
        anchor_ns = supervisor_now();
        anchor_tick = tick = cell_ticks();
    }
    uint64_t ns = anchor_ns + (tick - anchor_tick) * UINT64_C(1000000000) / hz;
    /* Sampling either side of a doorbell can momentarily put the new anchor
     * behind the previous estimate. ngtcp2 timestamps never run backward. */
    if (ns > last_ns)
        last_ns = ns;
    return last_ns;
}
