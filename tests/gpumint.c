/* tests/gpumint: a stream at a client's word, as the gpu cell keeps it
 * (cell/gpu.h, GPU_NOTE_MINT; src/sys/gpu.g, mint; docs/m7.md 4). Its boot
 * capability is the Channel to apps/gpu:
 *   ./run.sh gpu=0 _build/apps/gpu.g.bin _build/tests/gpumint.bin
 * As a client init named it vouches, each time with a Channel of its own
 * for the answer, and takes the ends it is granted itself:
 *   - with the answer's Channel closed before the ask, nothing is made;
 *   - a grant left pending on an uncredited reply channel does not delay the next ask;
 *   - it asks until it is refused: GPU_STREAMS_MAX - 2 streams, every
 *     place but its own and the one kept for a client init names, and
 *     the refusal carries nothing;
 *   - the first is a client as any: it asks for its queues and is told
 *     its stream, the highest number;
 *   - the second vouches in turn: it is refused with GPU_GONE_PROTOCOL
 *     and the Channel its note brought closes, so nobody kept it;
 *   - a short message on the third stream gets a protocol refusal. It closes its end, and an ask is
 * granted again within ASKS: the gpu cell heard the close, and the place was free once vzrun had
 * echoed it. The new stream has the number the third had;
 *   - every one that has no queues yet asks for them, and then all send
 *     notes, one of each a round and NOTES rounds, each note taken
 *     within NOTES_S: more of one client than the gpu cell's credits on
 *     its Channel, so that it asked for them again, and of more clients
 *     at once than the cell could ask again for a note at a time.
 * Then it closes every end and exits. The gpu cell's log says "its client
 * is gone" of each stream that was not over, and ends with "no client
 * left": it counted every one it made gone. */
#include "cell/cell.h"
#include "cell/gpu.h"

#define SAY(s)  cell_write(s, sizeof s - 1)
#define ASKS    2000u /* a millisecond apart: far longer than an echo of vzrun's takes */
#define MINTS   (GPU_STREAMS_MAX - 2)
#define NOTES   300u /* rounds: a note of each client's in each */
#define NOTES_S 5u   /* for a round's notes to be taken, which takes microseconds */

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

enum reply_mode { READY, CLOSED, DELAYED };

/* A GPU_NOTE_MINT on a client's Channel to, with the SEND end of a new
 * Channel on whose other end the answer is due: that end. With CLOSED it
 * is closed before the ask, and there is none. */
static int64_t vouch(int64_t to, enum reply_mode mode) {
    struct gpu_note n = { .kind = GPU_NOTE_MINT, .mine = { .tag = 1 } };
    int64_t         reply = -1;
    int64_t         answer = cell_channel_create(
        mode == DELAYED ? 0 : 1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &reply);
    if (answer < 0) {
        fail("a Channel for the answer");
    }
    if (mode == DELAYED
        && hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, answer, 0, 0, 0, 0, 0) != 0)
    {
        fail("counting the delayed reply with no receive credit");
    }
    if (mode == READY)
        cell_msg_recv(answer, 1);
    if (mode == CLOSED) {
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
static int grant(int64_t answer, struct end* got) {
    struct gpu_grant        g;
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

static int ask(struct end* got) {
    return grant(vouch(gpu, READY), got);
}

/* The stream a minted client is told with its queues. */
static uint32_t queues(const struct end* c) {
    struct gpu_note n = { .kind = GPU_NOTE_QUEUE };
    cell_msg_recv(c->recv, 1);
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
    struct gpu_note n;
    cell_msg_recv(c->recv, 1);
    int64_t                 answer = vouch(c->send, DELAYED);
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

/* A round of notes NOTES times: one of each client's, sent before any is
 * waited for, saying that nothing moved, which a client with queues may
 * say as often as it likes; the one whose stream is over is heard and
 * not answered. Every note is taken, at once or within NOTES_S: a client
 * whose credit the gpu cell did not ask for again has its next note
 * pending for good, and a gpu cell that ended has closed the Channel. The count
 * of those that were not taken at once. */
static uint32_t notes(const struct end* made) {
    struct gpu_note n = { .kind = GPU_NOTE_MOVED };
    uint32_t        waited = 0;
    for (uint32_t round = 0; round < NOTES; round++) { /* Bound: NOTES */
        uint32_t pending = 0;
        for (uint32_t i = 0; i < MINTS; i++) {
            int64_t r = cell_msg_send(made[i].send, &n, sizeof n, NULL, 0, 0);
            if (r < 0) {
                fail("a minted client's note did not go: the gpu cell ended");
            }
            pending += r != 0;
        }
        waited += pending;
        uint64_t t0 = cell_ticks();
        while (pending != 0) { /* Bound: NOTES_S */
            const struct sys_event* e = cell_event_next();
            if (e == NULL) {
                if (cell_ticks() - t0 > NOTES_S * cell_ticks_per_second()) {
                    fail(
                        "a minted client's note was not taken: its credit was not asked for again");
                }
                continue;
            }
            if (e->kind != SYS_EVENT_TAKEN) {
                fail(
                    "a minted client's Channel closed, or brought an answer to a note that has "
                    "none");
            }
            pending--;
            cell_event_done();
        }
    }
    return waited;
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
    (void)vouch(gpu, CLOSED); /* were a place taken for it, one ask fewer would be granted */
    int64_t delayed = vouch(gpu, DELAYED);
    if (!ask(&made[1]))
        fail("another ask while a grant is pending");
    cell_msg_recv(delayed, 1);
    if (!grant(delayed, &made[0]))
        fail("taking the delayed grant");
    n = 2;
    while (n < MINTS && ask(&made[n])) { /* Bound: MINTS */
        n++;
    }
    if (n != MINTS || ask(&over)) {
        fail("the streams one client can have made are not every place but its own and one");
    }
    uint32_t first = queues(&made[0]);
    if (first != GPU_STREAMS_MAX) {
        fail("the first stream made is not the highest place");
    }
    vouch_refused(&made[1]);
    cell_msg_recv(made[2].recv, 1);
    if (cell_msg_send(made[2].send, "?", 1, NULL, 0, 0) < 0)
        fail("posting a short note");
    const struct sys_event* e = next(made[2].recv);
    struct gpu_note         refusal;
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof refusal || e->ncaps != 0)
        fail("missing refusal for a short note");
    memcpy(&refusal, e->payload, sizeof refusal);
    if (refusal.kind != GPU_NOTE_REFUSED || refusal.head != GPU_GONE_PROTOCOL)
        fail("wrong refusal for a short note");
    cell_event_done();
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
    for (uint32_t i = 3; i < MINTS; i++) { /* 0 and 2 have theirs; 1's stream is over */
        (void)queues(&made[i]);
    }
    uint32_t waited = notes(made);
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
    SAY("; then each of the ");
    put_u64(MINTS);
    SAY(" sent ");
    put_u64(NOTES);
    SAY(" notes, one of each at a time, and every one was taken, ");
    put_u64(waited);
    SAY(" not at once\n");
    cell_exit(0);
}
