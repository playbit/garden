/* Use the provider's actual connection settings and ngtcp2's expiry decision.
 * Move the test clock while the previous event is returning from SYS_OP_CLOCK. */
#include "cell/cell.h"

static uint64_t monotonic_ns, resume_delay_ns;

static int64_t clock_hcall(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    if (op != SYS_OP_CLOCK)
        return hcall(op, a, b, c, d, e, f);
    uint64_t sampled = monotonic_ns;
    monotonic_ns += resume_delay_ns;
    resume_delay_ns = 0;
    return (int64_t)sampled;
}

#define hcall     clock_hcall
#define cell_main provider_main
#include "apps/quic.c"
#undef cell_main
#undef hcall

static void check_handshake(uint64_t prior_delay_ns) {
    const struct quic_connect request = { 0 };
    struct connection*        c = &connections[0];
    begin_event();
    resume_delay_ns = prior_delay_ns;
    cell_assert(start_transport(c, &request) == QUIC_OK);
    cell_assert(!resume_delay_ns);
    ngtcp2_conn_del(c->transport);
    c->transport = NULL;

    begin_event();
    cell_assert(start_transport(c, &request) == QUIC_OK);
    uint64_t deadline = monotonic_ns + 5 * NGTCP2_SECONDS;
    cell_assert(ngtcp2_conn_get_expiry2(c->transport) == deadline);
    monotonic_ns = deadline - 1;
    begin_event();
    cell_assert(ngtcp2_conn_handle_expiry(c->transport, event_now()) == 0);
    monotonic_ns = deadline;
    begin_event();
    cell_assert(
        ngtcp2_conn_handle_expiry(c->transport, event_now()) == NGTCP2_ERR_HANDSHAKE_TIMEOUT);
    ngtcp2_conn_del(c->transport);
    c->transport = NULL;
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    monotonic_ns = NGTCP2_SECONDS;
    check_handshake(0);
    check_handshake(25 * NGTCP2_MILLISECONDS);
    check_handshake(5 * NGTCP2_SECONDS);
    cell_exit(0);
}
