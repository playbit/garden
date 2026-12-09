/* tests/gpumint: a stream at a client's word, as the gpu cell keeps it
 * (cell/gpu.h, GPU_NOTE_MINT; apps/gpu.c, mint; docs/m7.md 4). Its boot
 * capability is the Channel to apps/gpu:
 *   ./run.sh gpu=0 _build/apps/gpu.bin _build/tests/gpumint.bin
 * As a client init named it vouches, each time with a Channel of its own
 * for the answer, and takes the ends it is granted itself:
 *   - with the answer's Channel closed before the ask, nothing is made;
 *   - it asks until it is refused: GPU_STREAMS_MAX - 1 streams, every
 *     place but its own, and the refusal carries nothing;
 *   - the first is a client as any: it asks for its queues and is told
 *     its stream, the highest number;
 *   - the second vouches in turn: it is refused with GPU_GONE_PROTOCOL
 *     and the Channel its note brought closes, so nobody kept it;
 *   - the third closes its end, and an ask is granted again within ASKS:
 *     the gpu cell heard the close, and the place was free once vzrun
 *     had echoed it. The new stream has the number the third had.
 * Then it closes every end and exits. The gpu cell's log says "its client
 * is gone" of each of the streams and ends with "no client left": it
 * counted every one it made gone. */
#include "cell/cell.h"
#include "cell/gpu.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define ASKS   2000u /* a millisecond apart: far longer than an echo of vzrun's takes */
#define MINTS  (GPU_STREAMS_MAX - 1)

struct end {
    int64_t send, recv;
};

static int64_t gpu; /* the Channel to the GPU's cell */

static void put_u64(uint64_t v) {
    char     digits[20];
    uint32_t n = 0;
    do {
        digits[n++] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    while (n > 0) {
        cell_write(&digits[--n], 1);
    }
}

static _Noreturn void fail(const char* what) {
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    SAY("gpumint: FAILED: ");
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* The next event on endpoint that is not the end of a send of this
 * cell's, which is passed over wherever it comes: the gpu cell answers
 * each thing asked of it, and nothing else is due. */
static const struct sys_event* next(int64_t endpoint) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_TAKEN) {
        cell_event_done();
        e = cell_event_wait();
    }
    if ((int64_t)e->endpoint != endpoint) {
        fail("an event on a Channel where none was due");
    }
    return e;
}

/* A GPU_NOTE_MINT on a client's Channel to, with the SEND end of a new
 * Channel on whose other end the answer is due: that end. With deaf it
 * is closed before the ask, and there is none. */
static int64_t vouch(int64_t to, int deaf) {
    struct gpu_note n = { .kind = GPU_NOTE_MINT, .mine = { .tag = 1 } };
    int64_t         reply = -1;
    int64_t         answer = cell_channel_create(
        1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &reply);
    if (answer < 0) {
        fail("a Channel for the answer");
    }
    if (deaf) {
        (void)cell_cap_drop(answer);
        answer = -1;
    }
    if (cell_msg_send(to, &n, sizeof n, &reply, 1, 0) < 0) {
        fail("a GPU_NOTE_MINT did not go: run beside apps/gpu, with gpu=<its cell>");
    }
    return answer;
}

/* One ask of this cell's own: 1 and the granted ends, or 0 for a refusal,
 * which has the reason there is no server and carries nothing. */
static int ask(struct end* got) {
    struct gpu_grant        g;
    int64_t                 answer = vouch(gpu, 0);
    const struct sys_event* e = next(answer);
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof g) {
        fail("the answer to a GPU_NOTE_MINT is no grant");
    }
    memcpy(&g, e->payload, sizeof g);
    int granted = g.reason == 0 && e->ncaps == 2 && g.send.tag == 1 && g.recv.tag == 1;
    if (granted) {
        got->send = (int64_t)e->caps[0];
        got->recv = (int64_t)e->caps[1];
    } else if (
        g.reason != GPU_GONE_NO_SERVICE || e->ncaps != 0 || g.send.tag != 0 || g.recv.tag != 0)
    {
        fail("a grant that is neither two ends nor a refusal with nothing");
    }
    cell_event_done();
    (void)cell_cap_drop(answer);
    return granted;
}

/* The stream a minted client is told with its queues. */
static uint32_t queues(const struct end* c) {
    struct gpu_note n = { .kind = GPU_NOTE_QUEUE };
    if (cell_msg_send(c->send, &n, sizeof n, NULL, 0, 0) < 0) {
        fail("asking for a minted client's queues");
    }
    const struct sys_event* e = next(c->recv);
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof n) {
        fail("the answer to a minted client's GPU_NOTE_QUEUE is no note");
    }
    memcpy(&n, e->payload, sizeof n);
    if (n.kind != GPU_NOTE_QUEUE || n.head != GPU_DAWN || e->ncaps != 2 || gpu_note_slots(&n) != 2)
    {
        fail("a minted client was not given its queues");
    }
    (void)cell_cap_drop((int64_t)e->caps[0]);
    (void)cell_cap_drop((int64_t)e->caps[1]);
    cell_event_done();
    return n.stream;
}

/* A minted client vouches: the gpu cell ends its stream for the protocol,
 * in a note since it has no queues, and keeps nothing of what came. */
static void vouch_refused(const struct end* c) {
    struct gpu_note         n;
    int64_t                 answer = vouch(c->send, 0);
    const struct sys_event* e = next(c->recv);
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof n) {
        fail("a minted client that vouched was told nothing");
    }
    memcpy(&n, e->payload, sizeof n);
    if (n.kind != GPU_NOTE_REFUSED || n.head != GPU_GONE_PROTOCOL || e->ncaps != 0) {
        fail("a minted client that vouched was not refused for the protocol");
    }
    cell_event_done();
    cell_msg_recv(answer, 1); /* counted: told when no SEND is left */
    e = next(answer);
    if (e->kind != SYS_EVENT_CLOSED) {
        fail("the Channel a minted client's GPU_NOTE_MINT brought was answered on");
    }
    cell_event_done();
    (void)cell_cap_drop(answer);
}

void cell_main(const struct sys_boot_info* boot) {
    struct end made[MINTS];
    struct end over;
    uint32_t   n = 0;
    gpu = (int64_t)boot->boot_cap;
    if (gpu == 0) {
        fail(
            "no Channel to the GPU's cell: run beside apps/gpu, with gpu=<its "
            "cell>");
    }
    (void)vouch(gpu, 1); /* were a place taken for it, one ask fewer would be granted */
    while (n < MINTS && ask(&made[n])) { /* Bound: MINTS */
        n++;
    }
    if (n != MINTS || ask(&over)) {
        fail("the streams one client can have made are not every place but its own");
    }
    uint32_t first = queues(&made[0]);
    if (first != GPU_STREAMS_MAX) {
        fail("the first stream made is not the highest place");
    }
    vouch_refused(&made[1]);
    (void)cell_cap_drop(made[2].send);
    (void)cell_cap_drop(made[2].recv);
    uint32_t asks = 1;
    while (asks < ASKS && !ask(&made[2])) { /* Bound: ASKS */
        uint64_t t0 = cell_ticks();
        while ((cell_ticks() - t0) * 1000 < cell_ticks_per_second()) {}
        asks++;
    }
    if (asks == ASKS) {
        fail("the place of a minted client that closed its end was not free again");
    }
    uint32_t again = queues(&made[2]);
    if (again != GPU_STREAMS_MAX - 2) {
        fail("the stream made after a close is not in the place that closed");
    }
    for (uint32_t i = 0; i < MINTS; i++) {
        (void)cell_cap_drop(made[i].send);
        (void)cell_cap_drop(made[i].recv);
    }
    SAY("gpumint: a client vouched ");
    put_u64(MINTS);
    SAY(" times and was given a stream each time, the first number ");
    put_u64(first);
    SAY(", and then refused with nothing; an ask whose answer nobody could take "
        "made none; a "
        "minted client was given its queues, and one that vouched was refused "
        "and its Channel "
        "closed; after one closed its end stream ");
    put_u64(again);
    SAY(" was made again at ask ");
    put_u64(asks);
    SAY("\n");
    cell_exit(0);
}
