/* M13 transport conformance. The only boot capability this caller needs is
 * SEND on the service. The test peer's address and public CA are supplied at
 * build time in fixture.h; the same binary talks to either provider. */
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
    if (reply.msg.op == QUIC_CONNECT || reply.msg.op == QUIC_OPEN || reply.msg.op == QUIC_ACCEPT) {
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

static uint32_t memory_write(struct endpoint s, int64_t buffer, uint32_t count) {
    struct {
        struct quic_message msg;
        uint32_t            count;
    } packet = { { QUIC_WRITE_MEMORY, 0 }, count };
    int64_t gift = cell_cap_clone(buffer, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    EXPECT(gift > 0, "clone write window");
    return call(s.send, s.recv, &packet, sizeof packet, gift);
}

static void memory_echo(struct endpoint s) {
    EXPECT(command(s, QUIC_WRITE, 0) == QUIC_OK && reply_size == 0, "query write window");
    int64_t buffer = cell_mem_create(SYS_PAGE_SIZE);
    EXPECT(buffer > 0, "allocate write window");
    uint8_t* bytes = cell_mem_map(buffer, NULL);
    EXPECT(bytes, "map write window");
    for (uint32_t i = 0; i < SYS_PAGE_SIZE; i++)
        bytes[i] = value(i);
    EXPECT(memory_write(s, buffer, 0) == QUIC_INVALID, "empty window write");
    EXPECT(memory_write(s, buffer, QUIC_WRITE_WINDOW + 1) == QUIC_INVALID, "window write limit");
    EXPECT(memory_write(s, buffer, SYS_PAGE_SIZE + 1) == QUIC_INVALID, "short write window");
    EXPECT(memory_write(s, buffer, SYS_PAGE_SIZE) == QUIC_OK, "complete window write");
    memset(bytes, 0, SYS_PAGE_SIZE);
    drop(buffer);
    finish_echo(s, 0, SYS_PAGE_SIZE);
}

/* The peer drops every full-size application packet until the second
 * connection signals that the first stream accepted more than 64 KiB. */
static void send_window(int64_t service, struct endpoint data) {
    EXPECT(
        connect_peer(service, FIXTURE_NAME, sizeof(FIXTURE_NAME) - 1, fixture_ca, sizeof fixture_ca)
            == QUIC_OK,
        "window control connection");
    struct endpoint control = received;
    struct endpoint signal = stream(control, QUIC_OPEN);
    uint32_t        sent = 0, read = 0;
    while (sent < 68 * 1024) {
        uint32_t r = write_bytes(data, sent, QUIC_DATA_MAX);
        EXPECT(r == QUIC_OK || r == QUIC_AGAIN, "write during loss");
        if (r == QUIC_OK)
            sent += QUIC_DATA_MAX;
    }
    request.bytes[0] = '!';
    EXPECT(command(signal, QUIC_WRITE, 1) == QUIC_OK, "signal window growth");
    uint32_t r;
    do {
        r = command(signal, QUIC_READ, 0);
    } while (r == QUIC_AGAIN);
    EXPECT(r == QUIC_OK && reply_size == 1 && reply.bytes[0] == '!', "peer restored packets");
    release(signal);
    release(control);
    while (sent < 1 << 20) {
        r = write_bytes(data, sent, QUIC_DATA_MAX);
        EXPECT(r == QUIC_OK || r == QUIC_AGAIN, "write after loss");
        if (r == QUIC_OK)
            sent += QUIC_DATA_MAX;
        r = read_bytes(data, &read, sent);
        EXPECT(r == QUIC_OK || r == QUIC_AGAIN, "read retransmitted data");
    }
    finish_echo(data, read, sent);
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
static void bulk(struct endpoint s, int qualify) {
    const uint32_t size = 256 * 1024;
    uint32_t       sent = 0, read = 0;
    uint64_t       start = (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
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

static uint32_t read_ready(struct endpoint s) {
    uint32_t status;
    do {
        status = command(s, QUIC_READ, 0);
    } while (status == QUIC_AGAIN);
    return status;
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
    if (CASE("bulk")) {
        SAY("quic caller: CONNECT ");
        say_number((cell_ticks() - start) * 1000000000 / cell_ticks_per_second());
        SAY(" ns\n");
    }
    struct endpoint s = stream(conn, CASE("implicit") ? QUIC_ACCEPT : QUIC_OPEN);
    if (CASE("sendwindow")) {
        send_window(service, s);
    } else if (CASE("memorywrite")) {
        memory_echo(s);
    } else if (CASE("implicit")) {
        implicit(conn, s);
    } else if (CASE("receive")) {
        slow_reader(conn, s);
    } else if (CASE("bulk") || CASE("reorder")) {
        bulk(s, CASE("bulk"));
    } else if (CASE("streams")) {
        streams(conn, s);
    } else if (CASE("disconnect") || CASE("restart") || CASE("restartlong") || CASE("cleanup")) {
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
                deadline - cell_ticks() > 35 * cell_ticks_per_second(), "prompt stateless reset");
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
