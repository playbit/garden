/* tests/channel: the Channel test (docs/mailbox.md 11, acceptance 1). One
 * cell exercises the mailbox end to end: a Channel of depth 1 with a
 * SEND-only and a RECV-only endpoint; a buffered message that waits
 * for demand, then a send
 * taken at once, one into the buffer and one pending, with its seq, whose
 * TAKEN comes with the pull that makes room; several events from one WAIT
 * in send order; the credits' bound; CAP_CLONE with narrowed rights and
 * its refusals; a READ clone moved with a message, leaving the sender's
 * slot, mapped and read; the refusals of MSG_SEND and MSG_RECV; closing
 * by drop both ways, the queue drained after the close and then CLOSED, a
 * pull on the closed direction answered with CLOSED, and a pending
 * sender's CLOSED with its seq; a pending send's TAKEN and CLOSED naming
 * no handle once the handle it went through was dropped, and a CLOSED
 * already owed, waiting for room on the CQ, the same; a rendezvous
 * with a taker waiting; a send
 * and its WAIT in one doorbell, which a refused send does not wait in,
 * nor a refused pull, an exit that is no doorbell between the two or not;
 * the bound on pending sends and the 129 CLOSED events their discard
 * owes; twenty capabilities with RECV on one endpoint, one taker; and
 * CAP_DROP. With a boot Channel it knocks on it last, so beside
 * tests/wait it also shows a message waking another cell. */
#include "cell/cell.h"

const uint32_t cell_stack_count = 1;

#define SAY(s)   cell_write(s, sizeof s - 1)
#define MEM_SIZE 65536
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static void fail(const char* what) {
    SAY("channel: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static int same(const void* a, const void* b, uint64_t n) {
    const uint8_t* x = a;
    const uint8_t* y = b;
    for (uint64_t i = 0; i < n; i++) {
        if (x[i] != y[i]) {
            return 0;
        }
    }
    return 1;
}

/* MSG_RECV through the ring, rung, for its result, the credits left once
 * the pull has delivered what it could; the runtime's cell_msg_recv pushes
 * it for the next WAIT instead. */
static int64_t pull(int64_t endpoint, uint64_t credits) {
    return hcall(SYS_OP_MSG_RECV, (uint64_t)endpoint, credits, 0, 0, 0, 0);
}

static int64_t cancel(int64_t endpoint) {
    return hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)endpoint, 0, 0, 0, 0, 0);
}

/* Grow a previously untouched stack page while a ring slot is pending. */
static void touch_stack(uint32_t page) {
    const volatile struct sys_ring* ring = (const volatile struct sys_ring*)SYS_RING_IPA;
    uint32_t                        tail = ring->tail;
    volatile uint8_t*               stack = cell_stack_base(0);
    stack[page * SYS_PAGE_SIZE] = 1;
    EXPECT(ring->tail == tail, "stack growth served a pending slot");
}

/* The next event: of this kind, on this endpoint. */
static const struct sys_event* event(uint32_t kind, int64_t endpoint, const char* what) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == kind && e->endpoint == (uint64_t)endpoint, what);
    return e;
}

/* The next event: a message of one byte b on endpoint, released. */
static void byte(int64_t endpoint, char b, const char* what) {
    const struct sys_event* e = event(SYS_EVENT_MESSAGE, endpoint, what);
    EXPECT(e->size == 1 && e->payload[0] == (uint8_t)b && e->ncaps == 0 && e->seq != 0, what);
    cell_event_done();
}

/* The uint64_t a TAKEN or CLOSED event carries, released. */
static uint64_t word(uint32_t kind, int64_t endpoint, const char* what) {
    const struct sys_event* e = event(kind, endpoint, what);
    EXPECT(e->size == sizeof(uint64_t) && e->ncaps == 0 && e->seq == 0, what);
    uint64_t v;
    memcpy(&v, e->payload, sizeof v);
    cell_event_done();
    return v;
}

static int64_t send(int64_t endpoint, const char* b, uint32_t flags) {
    return cell_msg_send(endpoint, b, 1, NULL, 0, flags);
}

/* The depth-1 Channel: a send completes at once into the buffer or is
 * pending, and TAKEN says when a pending one entered the buffer. */
static void sends_and_taken(int64_t a, int64_t b) {
    EXPECT(send(a, "s", 0) == 0, "send before first pull");
    EXPECT(!cell_event_next() && pull(b, 1) == 0, "first pull takes the buffered message");
    byte(b, 's', "queued until requested");
    EXPECT(pull(b, 1) == 1, "leave one credit");
    EXPECT(send(a, "1", 0) == 0, "a send a credit takes at once");
    byte(b, '1', "message 1");
    EXPECT(send(a, "2", 0) == 0, "a send into the buffer");
    int64_t seq3 = send(a, "3", 0);
    EXPECT(seq3 > 0, "a send past the buffer is pending");
    EXPECT(send(a, "4", SYS_MSG_NOW) == SYS_E_FULL, "NOW with the buffer full and no taker");
    EXPECT(cell_event_next() == NULL, "an event before any pull");
    cell_msg_recv(b, 1); /* pushed: the WAIT's doorbell serves both */
    EXPECT(cell_wait() == 2, "one WAIT: the message and the TAKEN");
    byte(b, '2', "message 2");
    EXPECT(word(SYS_EVENT_TAKEN, a, "TAKEN for 3") == (uint64_t)seq3, "TAKEN names another seq");
    EXPECT(pull(b, 1) == 0, "the pull for 3, taken by the pull itself");
    byte(b, '3', "message 3");
    EXPECT(cell_event_next() == NULL, "an event too many");
    SAY("channel: counted, a send completes at once, into the buffer, or pending; TAKEN says "
        "when\n");

    EXPECT(pull(b, 3) == 3, "three credits");
    EXPECT(send(a, "x", 0) == 0 && send(a, "y", 0) == 0 && send(a, "z", 0) == 0, "three sends");
    EXPECT(cell_wait() == 3, "WAIT did not report three events");
    byte(b, 'x', "event x");
    byte(b, 'y', "event y");
    byte(b, 'z', "event z");
    EXPECT(pull(b, SYS_CQ_ENTRIES + 1) == SYS_E_INVALID, "a pull beyond the CQ");
    EXPECT(pull(b, SYS_CQ_ENTRIES) == SYS_CQ_ENTRIES, "credits up to the CQ");
    EXPECT(pull(b, 1) == SYS_E_INVALID, "a credit past the CQ");
    EXPECT(cancel(b) == 0, "CANCEL");
    SAY("channel: one WAIT, three events, in send order; credits are bounded by the CQ\n");
}

/* A READ clone of a Memory object moves with a message. The received
 * handle, for the refusals after. */
static int64_t clone_moves(int64_t a, int64_t b, int64_t mem, volatile uint64_t* p) {
    EXPECT(cell_cap_clone(mem, SYS_RIGHT_WRITE) == SYS_E_RIGHTS, "a clone with WRITE");
    EXPECT(
        cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_SEND) == SYS_E_RIGHTS,
        "a clone with a right the handle lacks");
    EXPECT(cell_cap_clone(mem, 0) == SYS_E_INVALID, "a clone with no rights");
    int64_t rc = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(rc > 0, "CAP_CLONE");
    static const char text[] = "a message with a capability";
    EXPECT(pull(b, 1) == 1, "a credit for the capability");
    EXPECT(cell_msg_send(a, text, sizeof text, &rc, 1, 0) == 0, "MSG_SEND with a capability");
    EXPECT(cell_cap_drop(rc) == SYS_E_INVALID, "the sent handle is still in the table");
    const struct sys_event* e = event(SYS_EVENT_MESSAGE, b, "the message with the capability");
    EXPECT(e->size == sizeof text && same(e->payload, text, sizeof text), "the payload");
    EXPECT(e->ncaps == 1 && e->caps[0] != 0 && e->caps[0] != (uint64_t)rc, "the capability");
    int64_t got = (int64_t)e->caps[0];
    cell_event_done();
    struct sys_mem_info info;
    volatile uint64_t*  q = cell_mem_map(got, &info);
    EXPECT(q != NULL && q != p, "mapping the received capability");
    EXPECT(info.size == MEM_SIZE && info.rights == SYS_RIGHT_READ, "its size or rights");
    for (uint64_t i = 0; i < MEM_SIZE / sizeof(uint64_t); i++) {
        EXPECT(q[i] == p[i], "the received mapping shows other bytes");
    }
    SAY("channel: a READ clone moved with a message and reads the pattern\n");

    int64_t nine[SYS_MSG_CAPS + 1];
    for (uint64_t i = 0; i < SYS_MSG_CAPS + 1; i++) {
        nine[i] = mem;
    }
    int64_t twice[2] = { got, got };
    EXPECT(cell_msg_send(b, NULL, 0, NULL, 0, 0) == SYS_E_RIGHTS, "a RECV-only endpoint sent on");
    EXPECT(pull(a, 1) == SYS_E_RIGHTS, "a pull on a SEND-only endpoint");
    EXPECT(cell_msg_send(a, NULL, 0, nine, SYS_MSG_CAPS + 1, 0) == SYS_E_INVALID, "nine handles");
    EXPECT(cell_msg_send(a, NULL, 0, twice, 2, 0) == SYS_E_INVALID, "a handle twice");
    EXPECT(cell_msg_send(a, NULL, 0, &a, 1, 0) == SYS_E_INVALID, "the endpoint through itself");
    EXPECT(
        cell_msg_send(a, NULL, 0, &b, 1, 0) == SYS_E_INVALID, "the endpoint the message lands at");
    int64_t peer = cell_cap_clone(b, SYS_RIGHT_RECV | SYS_RIGHT_TRANSFER);
    EXPECT(peer > 0 && cell_msg_send(a, NULL, 0, &peer, 1, 0) == SYS_E_INVALID, "a peer clone");
    EXPECT(cell_cap_drop(peer) == 0, "the refused peer clone stays in the table");
    int64_t sender = cell_cap_clone(a, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER);
    EXPECT(sender > 0 && pull(b, 1) == 1, "a sending clone and a credit to receive it");
    EXPECT(cell_msg_send(a, NULL, 0, &sender, 1, 0) == 0, "send a clone of the sending endpoint");
    e = event(SYS_EVENT_MESSAGE, b, "the message carrying the sending clone");
    EXPECT(e->ncaps == 1, "one attached sending clone");
    int64_t moved = (int64_t)e->caps[0];
    cell_event_done();
    EXPECT(cell_cap_drop(sender) == SYS_E_INVALID && cell_cap_drop(moved) == 0, "the clone moved");
    EXPECT(cell_msg_send(a, NULL, 0, &rc, 1, 0) == SYS_E_INVALID, "a handle that left");
    EXPECT(cell_msg_send(a, NULL, 0, NULL, 1, 0) == SYS_E_INVALID, "a count with no handles");
    SAY("channel: the refusals\n");
    return got;
}

/* SYS_SENDS_PENDING_MAX: eight rendezvous Channels of 16 slots, their
 * idle receivers, take 128 pending sends; a ninth
 * Channel's first is refused. Then each RECV end dropped: its 16 messages
 * discarded, 16 CLOSED events in order, 129 in all. */
static void pending_bound(void) {
    int64_t s[9];
    int64_t r[9];
    for (uint32_t i = 0; i < 9; i++) {
        s[i] = cell_channel_create(
            0, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &r[i]);
        EXPECT(s[i] > 0, "a rendezvous Channel");
    }
    for (uint32_t i = 0; i < 8; i++) {
        for (uint32_t j = 0; j < SYS_CHANNEL_DEPTH; j++) {
            EXPECT(send(s[i], "p", 0) > 0, "a pending send");
        }
    }
    EXPECT(8 * SYS_CHANNEL_DEPTH == SYS_SENDS_PENDING_MAX, "the bound is eight queues");
    EXPECT(send(s[8], "q", 0) == SYS_E_FULL, "a send past SYS_SENDS_PENDING_MAX");
    for (uint32_t i = 0; i < 8; i++) {
        EXPECT(cell_cap_drop(r[i]) == 0, "dropping a RECV end with 16 pending");
        for (uint32_t j = 0; j < SYS_CHANNEL_DEPTH; j++) {
            EXPECT(word(SYS_EVENT_CLOSED, s[i], "CLOSED for a discarded message") != 0, "its seq");
        }
    }
    EXPECT(cell_event_next() == NULL, "an event too many");
    EXPECT(send(s[8], "q", 0) > 0, "a pending send again, under the bound");
    EXPECT(cell_cap_drop(r[8]) == 0, "dropping the ninth's RECV end");
    EXPECT(word(SYS_EVENT_CLOSED, s[8], "its CLOSED") != 0, "its seq");
    for (uint32_t i = 0; i < 9; i++) {
        EXPECT(cell_cap_drop(s[i]) == 0, "dropping a SEND end");
    }
    SAY("channel: 128 sends pending, the 129th refused; 129 CLOSED events in order\n");
}

/* dropped_sender's CLOSED once it is owed and waits for room on the CQ:
 * two rendezvous Channels with 16 sends pending on each, half of the
 * second's through a clone; the first's RECV end dropped, whose 16 CLOSED
 * fill the CQ, then the second's, whose 16 wait in the cell's notes, then
 * the clone. The clone's 8 name 0, the other 8 the SEND end still held. */
static void dropped_sender_owed(void) {
    EXPECT(SYS_CHANNEL_DEPTH >= SYS_CQ_ENTRIES, "a rendezvous queue's discard fills the CQ");
    int64_t r0;
    int64_t r1;
    int64_t s0 = cell_channel_create(
        0, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &r0);
    int64_t s1 = cell_channel_create(
        0, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &r1);
    EXPECT(s0 > 0 && s1 > 0, "two rendezvous Channels");
    int64_t t = cell_cap_clone(s1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    EXPECT(t > 0, "a clone of the second's SEND end");
    int64_t seq[SYS_CQ_ENTRIES];
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        EXPECT(send(s0, "a", 0) > 0, "a pending send on the first");
        seq[i] = send(i < SYS_CQ_ENTRIES / 2 ? t : s1, "b", 0);
        EXPECT(seq[i] > 0, "a pending send on the second");
    }
    EXPECT(cell_cap_drop(r0) == 0 && cell_cap_drop(r1) == 0, "both RECV ends dropped");
    EXPECT(cell_cap_drop(t) == 0, "the clone dropped with its CLOSED owed");
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        EXPECT(word(SYS_EVENT_CLOSED, s0, "the first's CLOSED") != 0, "its seq");
    }
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
        int64_t    named = i < SYS_CQ_ENTRIES / 2 ? 0 : s1;
        const char what[] = "an owed CLOSED naming 0 once its handle was dropped";
        EXPECT(word(SYS_EVENT_CLOSED, named, what) == (uint64_t)seq[i], "the owed CLOSED's seq");
    }
    EXPECT(cell_cap_drop(s0) == 0 && cell_cap_drop(s1) == 0, "the SEND ends dropped");
    EXPECT(cell_event_next() == NULL, "an event too many after the owed CLOSED");
    SAY("channel: an owed CLOSED names no handle once its handle was dropped\n");
}

/* Twenty capabilities with RECV on one endpoint, clones, in one cell: one
 * taker with one count of credits, whichever handle it pulls on. A message
 * arrives once, named by the handle of the latest pull; with all but one dropped
 * it still arrives, once. */
#define RECV_HANDLES 20
static void many_receivers(void) {
    int64_t s;
    int64_t r[RECV_HANDLES];
    r[0] = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &s);
    EXPECT(r[0] > 0 && s > 0, "a Channel for twenty handles with RECV");
    for (uint32_t i = 1; i < RECV_HANDLES; i++) {
        r[i] = cell_cap_clone(r[i - 1], SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        EXPECT(r[i] > 0, "a clone with RECV");
    }
    EXPECT(send(s, "a", 0) == 0, "a send to the end held twenty times");
    EXPECT(!cell_event_next() && pull(r[0], 1) == 0, "cloning supplied no credit");
    byte(r[0], 'a', "its requested message");
    EXPECT(cell_event_next() == NULL, "the message a second time");
    for (uint32_t i = 0; i < RECV_HANDLES; i++) {
        EXPECT(pull(r[i], 1) == 1, "a pull on each handle");
        EXPECT(send(s, "b", 0) == 0, "a send the credit takes");
        byte(r[i], 'b', "the message on the handle pulled on");
        EXPECT(cell_event_next() == NULL, "the message a second time");
    }
    for (uint32_t i = 0; i + 1 < RECV_HANDLES; i++) {
        EXPECT(cell_cap_drop(r[i]) == 0, "dropping a capability with RECV");
    }
    EXPECT(send(s, "c", 0) == 0, "a send into the buffer, one handle left");
    EXPECT(cell_event_next() == NULL, "a message without a credit");
    EXPECT(pull(r[RECV_HANDLES - 1], 1) == 0, "a pull on the handle left");
    byte(r[RECV_HANDLES - 1], 'c', "the message on the handle left");
    EXPECT(cell_event_next() == NULL, "the message a second time");
    EXPECT(cell_cap_drop(r[RECV_HANDLES - 1]) == 0, "dropping the last RECV");
    EXPECT(send(s, "d", 0) == SYS_E_CLOSED, "a send with no RECV left");
    EXPECT(cell_cap_drop(s) == 0, "dropping the SEND end");
    SAY("channel: twenty capabilities with RECV on an endpoint, each receives, a message once\n");
}

/* Leaving retires unused demand even when another slot survives. */
static void named_moves(void) {
    int64_t s;
    int64_t a = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &s);
    int64_t b = cell_cap_clone(a, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    EXPECT(a > 0 && b > 0, "a Channel's RECV end and a clone of it");
    EXPECT(send(s, "a", 0) == 0, "a send to the end held twice");
    EXPECT(!cell_event_next() && pull(a, 1) == 0, "no inherited demand");
    byte(a, 'a', "the requested message");
    EXPECT(cell_cap_drop(a) == 0, "the first handle dropped");
    EXPECT(send(s, "b", 0) == 0, "a send to the end held once");
    EXPECT(!cell_event_next() && pull(b, 1) == 0, "no inherited demand");
    byte(b, 'b', "the requested message");
    int64_t c = cell_cap_clone(b, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
    EXPECT(c > 0 && pull(c, 2) == 2, "a clone, pulled on with two credits");
    EXPECT(pull(b, 1) == SYS_E_BUSY && cancel(b) == 0, "a competitor cannot take or cancel demand");
    EXPECT(send(s, "c", 0) == 0, "a send a credit takes");
    byte(c, 'c', "counted, on the handle pulled on");
    EXPECT(cell_cap_drop(c) == 0, "the handle pulled on dropped");
    EXPECT(send(s, "d", 0) == 0, "a buffered send after the requesting handle left");
    EXPECT(!cell_event_next() && pull(b, 1) == 0, "no inherited demand");
    byte(b, 'd', "the requested message");
    EXPECT(cell_event_next() == NULL, "an event too many");
    EXPECT(cell_cap_drop(b) == 0 && cell_cap_drop(s) == 0, "the Channel dropped");
    SAY("channel: unused demand expires with the requesting handle\n");
}

/* NOW returns CLOSED synchronously. Even more polls than CQ slots must
 * leave the queue empty and another Mailbox's byte ready to take. */
static void poll_closed(int64_t closed) {
    int64_t ready;
    int64_t out = cell_channel_create(1, SYS_RIGHT_SEND, SYS_RIGHT_RECV, &ready);
    EXPECT(out > 0 && ready > 0, "a second Channel");
    EXPECT(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, ready, 1, 0, 0, 0, 0) == 0, "empty poll");
    EXPECT(send(out, "*", 0) == 0 && cell_cap_drop(out) == 0, "one byte before close");
    for (uint32_t i = 0; i < 2 * SYS_CQ_ENTRIES; i++) {
        EXPECT(
            hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, closed, 1, 0, 0, 0, 0) == SYS_E_CLOSED,
            "repeated poll after close");
    }
    EXPECT(!cell_event_next(), "no event from an empty or closed poll");
    EXPECT(hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, ready, 1, 0, 0, 0, 0) == 1, "ready poll");
    byte(ready, '*', "queued byte after repeated CLOSED");
    EXPECT(cell_cap_drop(ready) == 0, "dropping the second reader");
}

/* Closing by drop, both ways, and a rendezvous that completes. */
static void closing(void) {
    /* For receivers: the last SEND goes while two messages wait in a
     * buffer of two; a pull takes both and then, for the credit left,
     * CLOSED; a pull after that gets SYS_E_CLOSED and a CLOSED event, so
     * that a pull pushed with a WAIT ends the WAIT. */
    int64_t d1;
    int64_t d0 = cell_channel_create(
        2, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &d1);
    EXPECT(d0 > 0 && d1 > 0, "a Channel of depth 2");
    EXPECT(send(d0, "m", 0) == 0 && send(d0, "n", 0) == 0, "two sends into a buffer of two");
    EXPECT(cell_event_next() == NULL, "a message without a credit");
    EXPECT(cell_cap_drop(d0) == 0, "dropping the last SEND with two messages queued");
    EXPECT(cell_event_next() == NULL, "an event without a credit after the drop");
    EXPECT(pull(d1, 3) == 0, "three credits: the two messages and CLOSED take them");
    byte(d1, 'm', "message m, after the close");
    byte(d1, 'n', "message n, after the close");
    EXPECT(word(SYS_EVENT_CLOSED, d1, "CLOSED for the credit left") == 0, "CLOSED's payload");
    EXPECT(pull(d1, 1) == SYS_E_CLOSED, "a pull on a closed, empty direction");
    EXPECT(word(SYS_EVENT_CLOSED, d1, "the CLOSED a refused pull leaves") == 0, "its payload");
    cell_msg_recv(d1, 1); /* pushed: the WAIT's doorbell serves it, and its CLOSED ends the WAIT */
    EXPECT(cell_wait() == 1, "a pushed pull on a closed direction ends the WAIT");
    EXPECT(word(SYS_EVENT_CLOSED, d1, "its CLOSED") == 0, "its payload");
    poll_closed(d1);
    EXPECT(cell_cap_drop(d1) == 0, "dropping the last RECV");
    SAY("channel: the last SEND dropped: the queue drains, then CLOSED, and a pull after gets "
        "CLOSED\n");

    /* For senders: the last RECV of a rendezvous Channel goes while a
     * send is pending; the sender hears CLOSED with its seq, and a send
     * after is refused. */
    int64_t r1;
    int64_t r0 = cell_channel_create(
        0, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &r1);
    EXPECT(r0 > 0 && r1 > 0, "a rendezvous Channel");
    int64_t seqp = send(r0, "p", 0);
    EXPECT(seqp > 0, "a rendezvous send pends");
    EXPECT(send(r0, "q", SYS_MSG_NOW) == SYS_E_FULL, "NOW on a rendezvous with no taker");
    EXPECT(cell_cap_drop(r1) == 0, "dropping the last RECV");
    EXPECT(word(SYS_EVENT_CLOSED, r0, "CLOSED for the pending send") == (uint64_t)seqp, "its seq");
    EXPECT(send(r0, "q", 0) == SYS_E_CLOSED, "a send with no receiver");
    EXPECT(cell_cap_drop(r0) == 0, "dropping the last SEND");
    SAY("channel: the last RECV dropped: the pending send hears CLOSED, the next is refused\n");

    /* A rendezvous with a taker waiting: taken at once, result 0, no TAKEN. */
    r0 = cell_channel_create(
        0, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &r1);
    EXPECT(r0 > 0 && pull(r1, 1) == 1, "a taker waiting");
    EXPECT(send(r0, "r", SYS_MSG_NOW) == 0, "NOW with a taker waiting");
    byte(r1, 'r', "the rendezvous message");
    EXPECT(cell_event_next() == NULL, "a TAKEN for a send taken at once");
    SAY("channel: a rendezvous send with a taker waiting completes at once\n");
}

/* A send and the WAIT for its answer in one doorbell (cell_msg_send_wait,
 * docs/mailbox.md 3). After a refused send the cell does not wait: with
 * nothing on its CQ and nobody else to send, a WAIT here would end the run
 * as a deadlock. */
static void send_and_wait(void) {
    int64_t w1;
    int64_t w0 = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &w1);
    EXPECT(w0 > 0 && w1 > 0, "a Channel to send and wait on");
    cell_msg_recv(w1, 1);
    EXPECT(cell_msg_send_wait(w0, "w", 1, NULL, 0, 0) == 0, "a send and its WAIT");
    EXPECT(cell_event_next() != NULL, "the WAIT of a send that completed found no event");
    byte(w1, 'w', "the message the WAIT found");

    EXPECT(cell_event_next() == NULL, "an event before the refused sends");
    EXPECT(
        cell_msg_send_wait(w1, "x", 1, NULL, 0, 0) == SYS_E_RIGHTS,
        "a send on a RECV-only endpoint, with its WAIT");
    EXPECT(send(w0, "1", 0) == 0, "a send into the buffer");
    EXPECT(
        cell_msg_send_wait(w0, "2", 1, NULL, 0, SYS_MSG_NOW) == SYS_E_FULL,
        "NOW with the buffer full, with its WAIT");
    EXPECT(cell_event_next() == NULL, "an event after the refused sends");

    /* A pull, a send and the WAIT in one doorbell: the pull takes 1, which
     * makes room in the buffer for 2, and the WAIT finds 1. */
    cell_msg_recv(w1, 1);
    EXPECT(cell_msg_send_wait(w0, "2", 1, NULL, 0, 0) == 0, "a pull, a send and the WAIT");
    byte(w1, '1', "message 1, taken by the pushed pull");
    EXPECT(pull(w1, 1) == 0, "the pull for 2");
    byte(w1, '2', "message 2");

    EXPECT(cell_cap_drop(w1) == 0, "dropping the last RECV");
    EXPECT(
        cell_msg_send_wait(w0, "3", 1, NULL, 0, 0) == SYS_E_CLOSED,
        "a send with no receiver, with its WAIT");
    /* A refused send the program pushed itself, then cell_wait: 0, and
     * the cell is not ended for it. */
    hcall_push(SYS_OP_MSG_SEND, (uint64_t)w0, (uint64_t)(uintptr_t)"5", 1, 0, 0, 0);
    EXPECT(cell_wait() == 0, "cell_wait behind a refused send pushed by hand");
    /* The same with an exit between the push and the doorbell, which
     * serves nothing: the send is still of the WAIT's doorbell, and the
     * cell does not wait. */
    hcall_push(SYS_OP_MSG_SEND, (uint64_t)w0, (uint64_t)(uintptr_t)"6", 1, 0, 0, 0);
    touch_stack(0);
    EXPECT(cell_wait() == 0, "cell_wait behind a refused send, an exit between the two");
    /* And a refused pull (docs/mailbox.md 4): its WAIT is SYS_E_INVALID,
     * asked through the ring, since the runtime's cell_wait ends the cell
     * for it. */
    hcall_push(SYS_OP_MSG_RECV, (uint64_t)w0, 1, 0, 0, 0, 0);
    touch_stack(1);
    EXPECT(
        hcall(SYS_OP_WAIT, 0, 0, 0, 0, 0, 0) == SYS_E_INVALID,
        "a WAIT behind a refused pull, an exit between the two");

    /* A ring with room for one slot more: what was pushed is flushed
     * first, so that the send and its WAIT still share a doorbell. */
    for (uint32_t i = 0; i < SYS_RING_SLOT_COUNT - 2; i++) {
        hcall_push(SYS_OP_NOP, 0, 0, 0, 0, 0, 0);
    }
    EXPECT(
        cell_msg_send_wait(w0, "4", 1, NULL, 0, 0) == SYS_E_CLOSED,
        "a refused send and its WAIT behind a ring nearly full");
    EXPECT(cell_cap_drop(w0) == 0, "dropping the last SEND");
    SAY("channel: a send and its WAIT in one doorbell; a refused send does not wait\n");
}

/* A pending send through a handle the cell drops before its TAKEN, and
 * one before its CLOSED: each event names 0, not the dropped handle,
 * which a later capability may have once the table has gone round its
 * generations, and its seq says which send (docs/mailbox.md 3, "Who is
 * told"). */
static void dropped_sender(void) {
    int64_t r;
    int64_t s = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &r);
    EXPECT(s > 0 && r > 0, "CHANNEL_CREATE for the dropped sender");
    EXPECT(pull(r, 1) == 1, "a credit");
    EXPECT(send(s, "1", 0) == 0, "a send the credit takes");
    byte(r, '1', "message 1");
    EXPECT(send(s, "2", 0) == 0, "a send into the buffer");
    int64_t t = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    EXPECT(t > 0, "a clone of the SEND end");
    int64_t seq3 = send(t, "3", 0);
    EXPECT(seq3 > 0, "a send through the clone past the buffer is pending");
    EXPECT(cell_cap_drop(t) == 0, "the clone dropped with its send pending");
    cell_msg_recv(r, 1); /* pushed: the WAIT's doorbell serves both */
    EXPECT(cell_wait() == 2, "one WAIT: message 2 and the TAKEN");
    byte(r, '2', "message 2");
    EXPECT(word(SYS_EVENT_TAKEN, 0, "TAKEN naming no handle") == (uint64_t)seq3, "TAKEN's seq");
    EXPECT(pull(r, 1) == 0, "the pull for 3, taken by the pull itself");
    byte(r, '3', "message 3");
    EXPECT(send(s, "4", 0) == 0, "a send into the buffer again");
    t = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    int64_t seq5 = t > 0 ? send(t, "5", 0) : 0;
    EXPECT(seq5 > 0, "a pending send through a second clone");
    EXPECT(cell_cap_drop(t) == 0 && cell_cap_drop(r) == 0, "the clone dropped, then the RECV end");
    EXPECT(word(SYS_EVENT_CLOSED, 0, "CLOSED naming no handle") == (uint64_t)seq5, "CLOSED's seq");
    EXPECT(send(s, "6", 0) == SYS_E_CLOSED, "a send with no receiver left");
    EXPECT(cell_cap_drop(s) == 0, "the SEND end dropped");
    EXPECT(cell_event_next() == NULL, "an event too many after the dropped sender");
    SAY("channel: a pending send's TAKEN and CLOSED name no handle once it was dropped\n");
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t b;
    int64_t a = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &b);
    EXPECT(a > 0 && b > 0 && a != b, "CHANNEL_CREATE");
    EXPECT(
        cell_channel_create(
            SYS_CHANNEL_DEPTH + 1,
            SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
            SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
            &b)
            == SYS_E_INVALID,
        "a depth past the slots");
    EXPECT(
        cell_channel_create(1, 0, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &b) == SYS_E_INVALID,
        "an end with no rights");
    sends_and_taken(a, b);

    int64_t mem = cell_mem_create(MEM_SIZE);
    EXPECT(mem > 0, "MEM_CREATE");
    volatile uint64_t* p = cell_mem_map(mem, NULL);
    EXPECT(p != NULL, "MEM_MAP");
    for (uint64_t i = 0; i < MEM_SIZE / sizeof(uint64_t); i++) {
        p[i] = i ^ 0x5a5a5a5a5a5a5a5aull;
    }
    int64_t got = clone_moves(a, b, mem, p);
    closing();
    dropped_sender();
    send_and_wait();
    pending_bound();
    dropped_sender_owed();
    many_receivers();
    named_moves();

    /* CAP_DROP retires the slot: the handle is dead for every later use. */
    EXPECT(cell_cap_drop(got) == 0, "CAP_DROP");
    EXPECT(cell_cap_drop(got) == SYS_E_INVALID, "a dropped handle dropped again");
    EXPECT(cell_msg_send(a, NULL, 0, &got, 1, 0) == SYS_E_INVALID, "a dropped handle sent");
    SAY("channel: CAP_DROP retires the handle\n");

    if (boot->boot_cap != 0) {
        EXPECT(
            cell_msg_send((int64_t)boot->boot_cap, "knock", 5, NULL, 0, 0) == 0,
            "knocking on the boot channel");
        SAY("channel: knocked on the boot channel\n");
    }
    SAY("channel: ok\n");
    cell_exit(0);
}
