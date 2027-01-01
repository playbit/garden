/* M13 transport conformance. The only boot capability this caller needs is
 * SEND on the service. The test peer's address and public CA are supplied at
 * build time in fixture.h. */
#include "cell/cell.h"
#include "cell/quic.h"
#include "fixture.h"

#define SAY(s) cell_write(s, sizeof(s) - 1)
#define EXPECT(ok, why)                           \
    do {                                          \
        if (!(ok)) {                              \
            SAY("quic caller: FAILED " why "\n"); \
            cell_exit(1);                         \
        }                                         \
    } while (0)

static struct {
    struct quic_message msg;
    uint8_t             bytes[QUIC_DATA_MAX];
} request, reply;

static uint32_t reply_size;
struct endpoint {
    int64_t send, recv;
};
static struct endpoint received;
static uint64_t        deadline;

static void drop(int64_t cap) {
    EXPECT(cell_cap_drop(cap) == 0, "drop");
}

static void release(struct endpoint ep) {
    drop(ep.send);
    drop(ep.recv);
}

/* Only one request is outstanding in this example. A caller with multiple
 * live requests dispatches MESSAGE and CLOSED by event.endpoint. Reserve
 * one receive credit before sending so a lost provider also wakes us. */
static uint32_t call(int64_t to, int64_t from, const void* data, uint32_t size, int64_t send_cap) {
    EXPECT(cell_ticks() < deadline, "case deadline");
    received = (struct endpoint){ 0 };
    reply_size = 0;
    int64_t pull = hcall(SYS_OP_MSG_RECV, (uint64_t)from, 1, 0, 0, 0, 0);
    EXPECT(pull >= 0 || pull == SYS_E_CLOSED, "reply credit");
    if (pull == SYS_E_CLOSED) {
        const struct sys_event* e = cell_event_wait();
        EXPECT(e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)from, "receiver closed");
        cell_event_done();
        return QUIC_LOST;
    }
    int64_t sent = cell_msg_send(
        to, data, size, send_cap ? &send_cap : NULL, send_cap ? 1 : 0, SYS_MSG_NOW);
    if (sent == SYS_E_CLOSED) {
        if (send_cap != 0) {
            drop(send_cap);
        }
        return QUIC_LOST;
    }
    EXPECT(sent == 0, "command send");
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->endpoint == (uint64_t)from, "reply endpoint");
    if (e->kind == SYS_EVENT_CLOSED) {
        cell_event_done();
        return QUIC_LOST;
    }
    EXPECT(e->kind == SYS_EVENT_MESSAGE, "reply message");
    EXPECT(e->size >= sizeof reply.msg && e->size <= sizeof reply, "reply length");
    memcpy(&reply, e->payload, e->size);
    EXPECT(reply.msg.op == ((const struct quic_message*)data)->op, "reply operation");
    if (reply.msg.op == QUIC_CONNECT || reply.msg.op == QUIC_OPEN || reply.msg.op == QUIC_ACCEPT
        || reply.msg.op == QUIC_OPEN_UNI || reply.msg.op == QUIC_ACCEPT_UNI)
    {
        struct quic_offer offer;
        EXPECT(e->size == sizeof offer, "capability reply size");
        memcpy(&offer, e->payload, sizeof offer);
        uint8_t             tag = reply.msg.status == QUIC_OK;
        struct sys_cap_slot slot = { .tag = tag };
        EXPECT(
            memcmp(&offer.send, &slot, sizeof slot) == 0
                && memcmp(&offer.recv, &slot, sizeof slot) == 0 && e->ncaps == 2u * tag,
            "capability slots");
        if (tag) {
            received = (struct endpoint){ (int64_t)e->caps[0], (int64_t)e->caps[1] };
        }
    } else {
        EXPECT(e->ncaps == 0, "unexpected reply capability");
        reply_size = e->size - sizeof reply.msg;
        EXPECT(reply.msg.status == QUIC_OK || reply_size == 0, "error shape");
    }
    cell_event_done();
    return reply.msg.status;
}

static uint32_t connect_peer(
    int64_t service, const char* name, uint16_t name_len, const uint8_t* ca, uint16_t ca_len) {
    static struct quic_connect q;
    memset(&q, 0, sizeof q);
    q.msg.op = QUIC_CONNECT;
    q.port = FIXTURE_PORT;
    q.name_len = name_len;
    q.alpn_len = sizeof(FIXTURE_ALPN) - 1;
    q.ca_len = ca_len;
    uint32_t used = (uint32_t)name_len + q.alpn_len;
    EXPECT(used + ca_len <= sizeof q.data, "fixture too large");
    memcpy(q.address, fixture_ip, sizeof q.address);
    memcpy(q.data, name, name_len);
    memcpy(q.data + name_len, FIXTURE_ALPN, q.alpn_len);
    memcpy(q.data + used, ca, ca_len);
    int64_t send;
    int64_t recv = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &send);
    EXPECT(recv > 0, "reply channel");
    uint32_t status = call(service, recv, &q, sizeof q, send);
    if (status != QUIC_OK) {
        char message[] = "quic caller: CONNECT status 0\n";
        message[sizeof message - 3] = status < 10 ? (char)('0' + status) : '?';
        cell_write(message, sizeof message - 1);
    }
    drop(recv);
    return status;
}

static uint32_t command(struct endpoint handle, uint32_t op, uint32_t size) {
    EXPECT(size <= sizeof request.bytes, "request data length");
    request.msg = (struct quic_message){ .op = op };
    return call(handle.send, handle.recv, &request, sizeof request.msg + size, 0);
}

static struct endpoint stream(struct endpoint conn, uint32_t op) {
    uint32_t status;
    do {
        status = command(conn, op, 0);
    } while (status == QUIC_AGAIN);
    EXPECT(
        status == QUIC_OK && received.send > 0 && received.recv > 0 && reply_size == 0,
        "stream capability");
    return received;
}

static uint8_t value(uint32_t offset) {
    return (uint8_t)((offset * 13) ^ (offset >> 8) ^ (offset >> 13));
}

static uint32_t write_bytes(struct endpoint s, uint32_t offset, uint32_t n) {
    for (uint32_t i = 0; i < n; i++) {
        request.bytes[i] = value(offset + i);
    }
    uint32_t status = command(s, QUIC_WRITE, n);
    EXPECT(received.send == 0 && reply_size == 0, "write reply");
    return status;
}

static uint32_t read_bytes(struct endpoint s, uint32_t* done, uint32_t limit) {
    uint32_t status = command(s, QUIC_READ, 0);
    EXPECT(received.send == 0, "unexpected read capability");
    if (status == QUIC_OK) {
        EXPECT(reply_size != 0 && reply_size <= limit - *done, "echo length");
        for (uint32_t i = 0; i < reply_size; i++) {
            EXPECT(reply.bytes[i] == value(*done + i), "ordered echo bytes");
        }
        *done += reply_size;
    }
    return status;
}

static void finish_echo(struct endpoint s, uint32_t read, uint32_t expected) {
    uint32_t result;
    do {
        result = command(s, QUIC_FIN, 0);
    } while (result == QUIC_AGAIN);
    EXPECT(result == QUIC_OK, "half-close");
    do {
        result = read_bytes(s, &read, expected);
    } while (result == QUIC_OK || result == QUIC_AGAIN);
    EXPECT(result == QUIC_EOF && read == expected, "complete echo before EOF");
    release(s);
}

static void one_echo(struct endpoint s) {
    uint32_t status;
    do {
        status = write_bytes(s, 0, QUIC_DATA_MAX);
    } while (status == QUIC_AGAIN);
    EXPECT(status == QUIC_OK, "first write");
    finish_echo(s, 0, QUIC_DATA_MAX);
}

static void say_number(uint64_t n) {
    char     digits[20];
    unsigned start = sizeof digits;
    do {
        digits[--start] = (char)('0' + n % 10);
        n /= 10;
    } while (n != 0);
    cell_write(digits + start, sizeof digits - start);
}

/* The clock spans application WRITE through READ of the peer's FIN. Count
 * each verified echo byte once, excluding handshake and stream allocation. */
static void bulk(struct endpoint s, uint32_t size, int qualify) {
    uint32_t sent = 0, read = 0;
    uint64_t start = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    while (sent < size) {
        uint32_t r = write_bytes(s, sent, QUIC_DATA_MAX);
        EXPECT(r == QUIC_OK || r == QUIC_AGAIN, "bulk send");
        if (r == QUIC_OK) {
            sent += QUIC_DATA_MAX;
        }
        r = read_bytes(s, &read, sent);
        EXPECT(r == QUIC_OK || r == QUIC_AGAIN, "bulk receive");
    }
    finish_echo(s, read, size);
    uint64_t elapsed = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0) - start;
    EXPECT(elapsed != 0, "bulk duration");
    SAY("quic caller: ");
    say_number(size);
    SAY(" echoed bytes in ");
    say_number(elapsed);
    SAY(" ns, ");
    say_number((uint64_t)size * 1000000000 / elapsed);
    SAY(" bytes/s\n");
    if (qualify)
        EXPECT((uint64_t)size * 1000000000 / elapsed >= 128 * 1024, "128 KiB/s transport budget");
}

static uint64_t now_ns(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

static void checked_reply(struct endpoint s, uint8_t expected) {
    uint32_t status;
    do {
        status = command(s, QUIC_WAIT_READ, 0);
    } while (status == QUIC_AGAIN);
    EXPECT(status == QUIC_OK && reply_size == 1 && reply.bytes[0] == expected, "peer receipt");
}

/* A probe pauses the producer after a write. The provider and peer can
 * still have bulk data in flight. Sort outside the measured interval. */
static uint64_t probe(struct endpoint s, uint32_t i) {
    uint64_t start = now_ns();
    EXPECT(write_bytes(s, i, 1) == QUIC_OK, "probe write");
    checked_reply(s, value(i));
    return now_ns() - start;
}

static void percentiles(uint64_t* times, uint32_t n) {
    for (uint32_t i = 1; i < n; i++) {
        uint64_t sample = times[i];
        uint32_t j = i;
        while (j && times[j - 1] > sample) {
            times[j] = times[j - 1];
            j--;
        }
        times[j] = sample;
    }
    say_number(times[(n * 50 + 99) / 100 - 1]);
    SAY("/");
    say_number(times[(n * 95 + 99) / 100 - 1]);
    SAY("/");
    say_number(times[(n * 99 + 99) / 100 - 1]);
}

/* The peer checks a warmup, then every byte up to FIN before replying.
 * Include the receipt and FIN in the rate. Report the final drain separately.
 */
static void upload(struct endpoint conn, struct endpoint s, int mixed) {
    enum { warm = 256 << 10, size = 32 << 20, stride = 64 << 10, samples = size / stride };
    uint64_t        idle[samples], loaded[samples];
    struct endpoint ping = { 0 };
    uint32_t        retries = 0;
    uint64_t        start = now_ns();
    for (uint32_t pos = 0; pos < warm + size; pos += QUIC_DATA_MAX) {
        if (pos == warm) {
            checked_reply(s, 'W');
            if (mixed) {
                ping = stream(conn, QUIC_OPEN);
                for (uint32_t i = 0; i < samples; i++)
                    idle[i] = probe(ping, i);
            }
            retries = 0;
            start = now_ns();
        }
        uint32_t status;
        do {
            status = write_bytes(s, pos, QUIC_DATA_MAX);
            retries += status == QUIC_AGAIN;
        } while (status == QUIC_AGAIN);
        EXPECT(status == QUIC_OK, "upload write");
        if (mixed && pos >= warm && (pos + QUIC_DATA_MAX) % stride == 0) {
            uint32_t i = (pos - warm) / stride;
            loaded[i] = probe(ping, samples + i);
        }
    }
    uint64_t drain = now_ns();
    uint32_t status;
    do {
        status = command(s, QUIC_FIN, 0);
    } while (status == QUIC_AGAIN);
    EXPECT(status == QUIC_OK, "upload FIN");
    checked_reply(s, 'K');
    do {
        status = command(s, QUIC_WAIT_READ, 0);
    } while (status == QUIC_AGAIN);
    EXPECT(status == QUIC_EOF, "upload receipt FIN");
    uint64_t end = now_ns();
    release(s);
    SAY("quic caller: verified ");
    say_number(size);
    SAY(" bytes in ");
    say_number(end - start);
    SAY(" ns including drain ");
    say_number(end - drain);
    SAY(" ns, write retries ");
    say_number(retries);
    SAY("\n");
    if (mixed) {
        release(ping);
        SAY("quic caller: probe p50/p95/p99 ns idle ");
        percentiles(idle, samples);
        SAY(" loaded ");
        percentiles(loaded, samples);
        SAY("\n");
    }
}

static void slow_reader(struct endpoint conn, struct endpoint first) {
    EXPECT(write_bytes(first, 0, 1) == QUIC_OK, "announce receive test");
    struct endpoint signal = stream(conn, QUIC_OPEN);
    EXPECT(write_bytes(signal, 0, 1) == QUIC_OK, "announce independent stream");
    uint32_t r;
    do {
        r = command(signal, QUIC_READ, 0);
    } while (r == QUIC_AGAIN);
    EXPECT(r == QUIC_OK && reply_size == 1 && reply.bytes[0] == 'b', "peer write blocked");
    release(signal);
    finish_echo(first, 0, (1 << 20) + 17);
}

static void streams(struct endpoint conn, struct endpoint first) {
    uint32_t sent = 0;
    uint32_t read = 0;
    // The host holds its first receive window at 4 KiB until another stream
    // finishes.
    for (; sent < 512 * 1024; sent += QUIC_DATA_MAX) {
        uint32_t result = write_bytes(first, sent, QUIC_DATA_MAX);
        if (result == QUIC_AGAIN) {
            break;
        }
        EXPECT(result == QUIC_OK, "write while peer stalled");
    }
    EXPECT(sent >= QUIC_DATA_MAX && sent < 512 * 1024, "bounded backpressure");
    one_echo(stream(conn, QUIC_OPEN));
    uint32_t result;
    while ((result = write_bytes(first, sent, 1)) == QUIC_AGAIN) {
        result = read_bytes(first, &read, sent);
        EXPECT(result == QUIC_OK || result == QUIC_AGAIN, "read during blocked write");
    }
    EXPECT(result == QUIC_OK, "write after backpressure");
    finish_echo(first, read, sent + 1);

    struct endpoint reset = stream(conn, QUIC_OPEN);
    EXPECT(write_bytes(reset, 0, 1) == QUIC_OK, "open reset stream");
    do {
        result = command(reset, QUIC_READ, 0);
    } while (result == QUIC_AGAIN);
    EXPECT(result == QUIC_STREAM_RESET, "peer stream reset");
    release(reset);

    struct endpoint incoming = stream(conn, QUIC_ACCEPT);
    do {
        result = command(incoming, QUIC_READ, 0);
    } while (result == QUIC_AGAIN);
    EXPECT(result == QUIC_OK && reply_size == 1 && reply.bytes[0] == '?', "incoming stream");
    one_echo(incoming);

    struct endpoint local_reset = stream(conn, QUIC_OPEN);
    EXPECT(write_bytes(local_reset, 0, 1) == QUIC_OK, "open local reset stream");
    do {
        result = command(local_reset, QUIC_READ, 0);
    } while (result == QUIC_AGAIN);
    EXPECT(result == QUIC_OK && reply_size == 1 && reply.bytes[0] == 'r', "local reset rendezvous");
    EXPECT(command(local_reset, QUIC_RESET, 0) == QUIC_OK, "local reset");
    // Wait for the peer's receipt on a separate stream before dropping the
    // connection.
    struct endpoint confirmed = stream(conn, QUIC_ACCEPT);
    do {
        result = command(confirmed, QUIC_READ, 0);
    } while (result == QUIC_AGAIN);
    EXPECT(result == QUIC_OK && reply_size == 1 && reply.bytes[0] == '!', "peer observed reset");
    release(confirmed);
    release(local_reset);
}

/* The provider's ENDPOINTS (src/sys/quic.g). */
#define ENDPOINTS 32

/* Write until the unread echo fills every buffer on the way. */
static uint32_t stuff(struct endpoint s) {
    uint32_t sent = 0;
    for (unsigned idle = 0; idle < 64;) {
        uint32_t r = write_bytes(s, sent, QUIC_DATA_MAX);
        EXPECT(r == QUIC_OK || r == QUIC_AGAIN, "write without reading");
        sent += r == QUIC_OK ? QUIC_DATA_MAX : 0;
        idle = r == QUIC_OK ? 0 : idle + 1;
        EXPECT(sent < 1 << 20, "unread echo is bounded");
    }
    return sent;
}

/* Open 1, 5, 12 and every stream the provider can issue, and reuse each
 * place. Then leave all but one unread, and lose the connection. */
static void capacity(int64_t service, struct endpoint conn) {
    static struct endpoint open[ENDPOINTS];
    static uint32_t        sent[ENDPOINTS];
    const uint32_t         counts[] = { 1, 5, 12, ENDPOINTS, ENDPOINTS };
    for (unsigned c = 0; c < sizeof counts / sizeof counts[0]; c++) {
        uint64_t start = now_ns();
        for (uint32_t i = 0; i < counts[c]; i++) {
            open[i] = stream(conn, QUIC_OPEN);
            EXPECT(write_bytes(open[i], 0, QUIC_DATA_MAX) == QUIC_OK, "write on each stream");
        }
        if (counts[c] == ENDPOINTS) {
            EXPECT(command(conn, QUIC_OPEN, 0) == QUIC_AGAIN, "one stream too many");
            finish_echo(open[0], 0, QUIC_DATA_MAX);
            /* The provider can read the next request before it learns that
             * the last handle of the stream is gone. */
            open[0] = stream(conn, QUIC_OPEN);
            EXPECT(write_bytes(open[0], 0, QUIC_DATA_MAX) == QUIC_OK, "write on its successor");
        }
        for (uint32_t i = counts[c]; i-- > 0;)
            finish_echo(open[i], 0, QUIC_DATA_MAX);
        SAY("quic caller: ");
        say_number(counts[c]);
        SAY(" streams opened, echoed and closed in ");
        say_number(now_ns() - start);
        SAY(" ns\n");
    }
    uint32_t unread = 0;
    for (uint32_t i = 0; i < ENDPOINTS; i++)
        open[i] = stream(conn, QUIC_OPEN);
    struct endpoint live = open[ENDPOINTS - 1];
    /* Every connection beside every stream is the most Channels it holds. */
    struct endpoint others[4];
    for (uint32_t i = 0; i < 4; i++) {
        uint32_t status = connect_peer(
            service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca);
        EXPECT(status == (i < 3 ? QUIC_OK : QUIC_AGAIN), "all connections beside all streams");
        others[i] = received;
    }
    for (uint32_t i = 0; i < 3; i++) {
        EXPECT(command(others[i], QUIC_OPEN, 0) == QUIC_AGAIN, "streams are shared");
        release(others[i]);
    }
    for (uint32_t i = 0; i < ENDPOINTS - 1; i++) {
        sent[i] = stuff(open[i]);
        unread += sent[i];
    }
    uint32_t done = 0;
    uint64_t longest = 0;
    for (uint32_t i = 0; i < 64; i++) {
        uint64_t start = now_ns();
        EXPECT(write_bytes(live, i, 1) == QUIC_OK, "write beside unread streams");
        uint32_t r;
        do {
            r = read_bytes(live, &done, i + 1);
        } while (r == QUIC_AGAIN);
        EXPECT(r == QUIC_OK && done == i + 1, "echo beside unread streams");
        uint64_t took = now_ns() - start;
        longest = took > longest ? took : longest;
    }
    SAY("quic caller: ");
    say_number(unread);
    SAY(" bytes written on 31 unread streams, longest echo beside them ");
    say_number(longest);
    SAY(" ns\n");
    /* Half are read to their end. The peer then closes the connection, and
     * what had arrived for the others is still theirs to read. */
    for (uint32_t i = 0; i < ENDPOINTS / 2; i++)
        finish_echo(open[i], 0, sent[i]);
    EXPECT(write_bytes(live, 64, 1) == QUIC_OK, "ask for the close");
    uint32_t r;
    do {
        r = command(live, QUIC_READ, 0);
    } while (r == QUIC_AGAIN || r == QUIC_OK);
    EXPECT(r == QUIC_LOST, "the peer closed");
    release(live);
    /* The 15 unread streams still hold their places on a new connection. */
    EXPECT(
        connect_peer(service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
            == QUIC_OK,
        "connect beside unread streams");
    struct endpoint        next = received;
    static struct endpoint fresh[ENDPOINTS];
    uint32_t               count = 0;
    while ((r = command(next, QUIC_OPEN, 0)) == QUIC_OK)
        fresh[count++] = received;
    EXPECT(r == QUIC_AGAIN && count == ENDPOINTS / 2 + 1, "unread streams keep their places");
    release(open[ENDPOINTS - 2]);
    one_echo(stream(next, QUIC_OPEN));
    while (count > 0)
        release(fresh[--count]);
    release(next);
    uint32_t kept = 0;
    for (uint32_t i = ENDPOINTS / 2; i < ENDPOINTS - 2; i++) {
        done = 0;
        do {
            r = read_bytes(open[i], &done, sent[i]);
        } while (r == QUIC_OK);
        EXPECT(r == QUIC_LOST && done != 0, "unread bytes outlive the connection");
        kept += done;
        release(open[i]);
    }
    SAY("quic caller: ");
    say_number(kept);
    SAY(" unread bytes on 14 streams outlived their connection\n");
}

static uint32_t read_ready(struct endpoint s) {
    uint32_t status;
    do {
        status = command(s, QUIC_READ, 0);
    } while (status == QUIC_AGAIN);
    return status;
}

static void drain(int64_t service) {
    struct endpoint saved[5];
    for (unsigned i = 0; i < 5; i++) {
        EXPECT(
            connect_peer(
                service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
                == QUIC_OK,
            "reconnect with unread endpoints");
        struct endpoint conn = received;
        saved[i] = stream(conn, QUIC_OPEN);
        request.bytes[0] = (uint8_t)(i % 3);
        EXPECT(command(saved[i], QUIC_WRITE, 1) == QUIC_OK, "select drain case");
        EXPECT(command(saved[i], QUIC_FIN, 0) == QUIC_OK, "drain request FIN");
        if (i % 3 == 0)
            EXPECT(
                read_ready(saved[i]) == QUIC_OK && reply_size == 1 && reply.bytes[0] == value(0),
                "read last DATA before connection close");

        struct endpoint stopped = { 0 };
        if (i % 3 == 2) {
            stopped = stream(conn, QUIC_OPEN_UNI);
            EXPECT(write_bytes(stopped, 0, 1) == QUIC_OK, "announce send-only stream");
            struct endpoint confirmed = stream(conn, QUIC_OPEN_UNI);
            EXPECT(write_bytes(confirmed, 0, 1) == QUIC_OK, "confirm STOP_SENDING");
            EXPECT(command(confirmed, QUIC_FIN, 0) == QUIC_OK, "finish confirmation");
            release(confirmed);
        }
        struct endpoint signal = stream(conn, QUIC_OPEN);
        EXPECT(write_bytes(signal, 0, 1) == QUIC_OK, "authorize peer close");
        uint32_t status;
        do {
            status = command(signal, QUIC_WAIT_READ, 0);
        } while (status == QUIC_AGAIN);
        EXPECT(status == QUIC_LOST, "connection closed with unfinished receive stream");
        release(signal);
        if (i % 3 == 2) {
            EXPECT(
                command(stopped, QUIC_SEND_STATUS, 0) == QUIC_STREAM_RESET,
                "retain peer STOP_SENDING after connection close");
            release(stopped);
            struct endpoint pending = stream(conn, QUIC_ACCEPT_UNI);
            EXPECT(
                read_ready(pending) == QUIC_OK && reply_size == 1 && reply.bytes[0] == 'u',
                "accept queued peer stream after connection close");
            EXPECT(read_ready(pending) == QUIC_EOF, "queued peer stream FIN");
            release(pending);
        }
        release(conn);
    }
    // Five dead connections have reused the four transport slots. Each saved
    // stream must still report its own bytes and terminal receive status.
    for (unsigned i = 0; i < 5; i++) {
        if (i % 3 == 1) {
            uint32_t n = 0;
            while (n < 4097)
                EXPECT(read_bytes(saved[i], &n, 4097) == QUIC_OK, "drain buffered response");
        }
        EXPECT(
            command(saved[i], QUIC_WAIT_READ, 0) == (i % 3 == 2 ? QUIC_STREAM_RESET : QUIC_EOF),
            "preserve terminal receive status");
        release(saved[i]);
    }
}

/* ACCEPT may offer the implicit lower stream before or after the one
 * carrying 'H'. Only the higher stream can supply data at this point. */
static void implicit(struct endpoint conn, struct endpoint first) {
    struct endpoint offered[2] = { first, stream(conn, QUIC_ACCEPT) };
    unsigned        high = 2;
    while (high == 2) {
        for (unsigned i = 0; i < 2; i++) {
            uint32_t status = command(offered[i], QUIC_READ, 0);
            if (status == QUIC_AGAIN)
                continue;
            EXPECT(status == QUIC_OK && reply_size == 1 && reply.bytes[0] == 'H', "higher stream");
            high = i;
            break;
        }
    }
    unsigned low = 1 - high;
    for (unsigned i = 0; i < 2; i++) {
        struct endpoint s = offered[i == 0 ? low : high];
        request.bytes[0] = i == 0 ? 'l' : 'h';
        EXPECT(command(s, QUIC_WRITE, 1) == QUIC_OK, "write on accepted stream");
        EXPECT(command(s, QUIC_FIN, 0) == QUIC_OK, "accepted stream FIN");
    }
    EXPECT(read_ready(offered[high]) == QUIC_EOF, "higher stream EOF");
    EXPECT(
        read_ready(offered[low]) == QUIC_OK && reply_size == 1 && reply.bytes[0] == 'L',
        "lower stream response");
    EXPECT(read_ready(offered[low]) == QUIC_EOF, "lower stream EOF");
    release(offered[low]);
    release(offered[high]);
}

/* All four connections share the same remote address and the same local
 * socket. Send a different byte on each and collect replies in reverse. */
static void connections(int64_t service) {
    struct endpoint conns[4], streams[4];
    for (unsigned i = 0; i < 4; i++) {
        EXPECT(
            connect_peer(
                service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
                == QUIC_OK,
            "four connections");
        conns[i] = received;
        streams[i] = stream(conns[i], QUIC_OPEN);
        EXPECT(write_bytes(streams[i], i + 1, 1) == QUIC_OK, "write distinct marker");
        EXPECT(command(streams[i], QUIC_FIN, 0) == QUIC_OK, "connection stream FIN");
    }
    EXPECT(
        connect_peer(service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
            == QUIC_AGAIN,
        "connection admission limit");
    for (unsigned i = 4; i-- > 0;) {
        uint32_t r;
        do {
            r = command(streams[i], QUIC_READ, 0);
        } while (r == QUIC_AGAIN);
        EXPECT(r == QUIC_OK && reply_size == 1 && reply.bytes[0] == value(i + 1), "CID routing");
        do {
            r = command(streams[i], QUIC_READ, 0);
        } while (r == QUIC_AGAIN);
        EXPECT(r == QUIC_EOF, "each stream ends");
        release(streams[i]);
        release(conns[i]);
    }
}

#define CASE(s) (sizeof(FIXTURE_CASE) == sizeof(s) && memcmp(FIXTURE_CASE, s, sizeof(s)) == 0)

void cell_main(const struct sys_boot_info* boot) {
    deadline = cell_ticks() + 40 * cell_ticks_per_second();
    int64_t service = (int64_t)boot->boot_cap;
    EXPECT(service > 0, "service grant");
    if (CASE("drain")) {
        drain(service);
        drop(service);
        SAY("quic caller: PASS drain\n");
        cell_exit(0);
    }
    if (CASE("classical")) {
        EXPECT(
            connect_peer(
                service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
                == QUIC_LOST,
            "classical-only AP must fail the handshake");
        drop(service);
        SAY("quic caller: PASS classical\n");
        cell_exit(0);
    }
    /* No server the harness controls has the name, so LOST is all this can
     * ask for. It shows that the lookup still waited when the network was
     * released, not that the route then served it. */
    if (CASE("latename")) {
        EXPECT(
            connect_peer(
                service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
                == QUIC_LOST,
            "no server has the fixture's name");
        drop(service);
        SAY("quic caller: PASS latename\n");
        cell_exit(0);
    }
    if (CASE("connections")) {
        connections(service);
        drop(service);
        SAY("quic caller: PASS connections\n");
        cell_exit(0);
    }
    if (CASE("verify")) {
        EXPECT(
            connect_peer(
                service,
                FIXTURE_NAME,
                sizeof(FIXTURE_NAME) - 1,
                fixture_wrong_ca,
                sizeof fixture_wrong_ca)
                == QUIC_VERIFY,
            "untrusted CA");
        EXPECT(
            connect_peer(service, "wrong.garden.test", 17, fixture_ca, sizeof fixture_ca)
                == QUIC_VERIFY,
            "wrong DNS identity");
        EXPECT(
            connect_peer(
                service,
                "expired.garden.test",
                sizeof("expired.garden.test") - 1,
                fixture_ca,
                sizeof fixture_ca)
                == QUIC_VERIFY,
            "expired server certificate");
        const char* invalid[] = { "cn.garden.test", "wild.garden.test" };
        for (unsigned i = 0; i < 2; i++)
            EXPECT(
                connect_peer(service, invalid[i], i == 0 ? 14 : 16, fixture_ca, sizeof fixture_ca)
                    == QUIC_VERIFY,
                "DNS SAN required, partial wildcards rejected");
    }
    uint64_t start = cell_ticks();
    EXPECT(
        connect_peer(service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
                == QUIC_OK
            && received.send > 0 && received.recv > 0 && reply_size == 0,
        "authenticated connection");
    struct endpoint conn = received;
    if (CASE("bulk") || CASE("stream") || CASE("upload") || CASE("mixed")) {
        SAY("quic caller: CONNECT ");
        say_number((cell_ticks() - start) * 1000000000 / cell_ticks_per_second());
        SAY(" ns\n");
    }
    if (CASE("capacity")) {
        capacity(service, conn);
        release(conn);
        drop(service);
        SAY("quic caller: PASS capacity\n");
        cell_exit(0);
    }
    struct endpoint s = stream(conn, CASE("implicit") ? QUIC_ACCEPT : QUIC_OPEN);
    if (CASE("implicit")) {
        implicit(conn, s);
    } else if (CASE("receive")) {
        slow_reader(conn, s);
    } else if (CASE("bulk") || CASE("stream") || CASE("reorder")) {
        bulk(s, CASE("stream") ? 4 * 1024 * 1024 : 256 * 1024, !CASE("reorder"));
    } else if (CASE("upload") || CASE("mixed")) {
        upload(conn, s, CASE("mixed"));
    } else if (CASE("streams")) {
        streams(conn, s);
    } else if (CASE("disconnect") || CASE("restart") || CASE("restartlong") || CASE("cleanup")) {
        /* The peer resets or closes on this byte. A clock from the caller's
         * start would count the wait for the host's network too. */
        uint64_t announced = cell_ticks();
        EXPECT(write_bytes(s, 0, 1) == QUIC_OK, "announce stream");
        uint32_t r;
        do {
            r = command(s, QUIC_READ, 0);
        } while (r == QUIC_AGAIN);
        if (CASE("cleanup")) {
            EXPECT(r == QUIC_OK && reply_size == 1 && reply.bytes[0] == '!', "cleanup rendezvous");
            SAY("quic caller: PASS " FIXTURE_CASE "\n");
            cell_exit(0); /* the service, connection and stream all still have handles */
        }
        if (CASE("restart") || CASE("restartlong"))
            EXPECT(
                cell_ticks() - announced < 5 * cell_ticks_per_second(), "prompt stateless reset");
        EXPECT(r == QUIC_LOST, "connection loss");
        release(s);
    } else {
        one_echo(s);
    }
    release(conn);
    drop(service);
    SAY("quic caller: PASS " FIXTURE_CASE "\n");
    cell_exit(0);
}
