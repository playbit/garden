/* tests/gpudeaf: a compositor's client that asks for a GPU stream and is
 * not there to take the answer (cell/scene.h, SCENE_MSG_GPU;
 * std.scene.host, gpu). The compositor answers a second ask itself, on a
 * Channel that is the client's own, and a send that waited for this cell
 * to take it would keep every client's frames and input waiting too. It
 * speaks the protocol without the library, which always takes its answer:
 *   ./run.sh compositor=0 gpu=2 _build/apps/compositor.g.bin \
 *     _build/tests/gpudeaf.bin _build/apps/gpu.g.bin
 * It makes a Channel of depth 0 and is counted on it with no credit out
 * (docs/mailbox.md 4), so that nothing sent there completes, and asks
 * twice with it. The first ask the compositor passes on: the gpu cell's
 * grant pends. The second it refuses itself. Then:
 *   - an INFO is answered within ANSWER_S: the compositor waited for
 *     nobody;
 *   - taking from the Channel at last, this cell is given the grant, two
 *     ends, and then told the Channel closed: the refusal nobody took was
 *     not kept. The compositor's log has the line that it did not go. */
#include "cell/cell.h"
#include "cell/gpu.h"

#define SAY(s)   cell_write(s, sizeof s - 1)
#define ANSWER_S 5u /* a compositor that waits for this cell would wait for good */

static int64_t compositor;

static _Noreturn void fail(const char* what) {
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    SAY("gpudeaf: FAILED: ");
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* A message of kind to the compositor, with gift in its reply slot when
 * there is one. */
static void up(uint32_t kind, int64_t* gift) {
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = kind;
    m.reply.tag = gift != NULL;
    if (cell_msg_send(compositor, &m, sizeof m, gift, gift != NULL, 0) < 0) {
        fail("a message to the compositor did not go: run with compositor=<its cell>");
    }
}

/* The next event on endpoint within ANSWER_S of t0 that is no end of a send of
 * this cell's, or NULL. Events of other endpoints are passed over. */
static const struct sys_event* next(int64_t endpoint, uint64_t t0) {
    while (cell_ticks() - t0 < ANSWER_S * cell_ticks_per_second()) { /* Bound: ANSWER_S */
        const struct sys_event* e = cell_event_next();
        if (e == NULL) {
            continue;
        }
        if (e->kind != SYS_EVENT_TAKEN && (int64_t)e->endpoint == endpoint) {
            return e;
        }
        cell_event_done();
    }
    return NULL;
}

/* An INFO asked of the compositor is answered within ANSWER_S. */
static int answers(void) {
    cell_msg_recv(compositor, 1);
    up(SCENE_MSG_INFO, NULL);
    uint64_t t0 = cell_ticks();
    for (;;) { /* Every reply shares the same deadline. */
        const struct sys_event* e = next(compositor, t0);
        if (e == NULL)
            return 0;
        if (e->kind != SYS_EVENT_MESSAGE) {
            cell_event_done();
            return 0;
        }
        uint32_t kind = 0;
        if (e->size >= sizeof kind)
            memcpy(&kind, e->payload, sizeof kind);
        cell_event_done();
        if (kind == SCENE_MSG_INFO)
            return 1;
        cell_msg_recv(compositor, 1);
        cell_ring_doorbell(); /* next polls without ringing */
    }
}

void cell_main(const struct sys_boot_info* boot) {
    compositor = (int64_t)boot->boot_cap;
    if (compositor == 0) {
        fail("no compositor: run with compositor=<cell>");
    }
    if (!answers()) {
        fail("the compositor answered no INFO before anything was asked of it");
    }
    int64_t first = -1;
    int64_t answer = cell_channel_create(
        0, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &first);
    int64_t second = cell_cap_clone(first, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    int64_t own = cell_cap_clone(first, SYS_RIGHT_SEND);
    if (answer < 0 || second < 0 || own < 0) {
        fail("a Channel for the answer");
    }
    /* Counted with nothing out: one credit, which a message of this
     * cell's own uses. */
    cell_msg_recv(answer, 1);
    if (cell_msg_send(own, "x", 1, NULL, 0, 0) < 0 || next(answer, cell_ticks()) == NULL) {
        fail("this cell's own message on its Channel");
    }
    cell_event_done();
    (void)cell_cap_drop(own);
    up(SCENE_MSG_GPU, &first);
    up(SCENE_MSG_GPU, &second);
    if (!answers()) {
        fail(
            "the compositor answers nothing while a client does not take its refusal of a GPU "
            "stream");
    }
    cell_msg_recv(answer, 2);
    cell_ring_doorbell(); /* a pull is pushed, and next rings nothing */
    struct gpu_grant        g;
    const struct sys_event* e = next(answer, cell_ticks());
    if (e == NULL || e->kind != SYS_EVENT_MESSAGE || e->size != sizeof g) {
        fail("the gpu cell's grant did not wait for this cell to take it");
    }
    memcpy(&g, e->payload, sizeof g);
    if (g.reason != 0 || e->ncaps != 2) {
        fail("the first ask was not granted a stream");
    }
    (void)cell_cap_drop((int64_t)e->caps[0]);
    (void)cell_cap_drop((int64_t)e->caps[1]);
    cell_event_done();
    e = next(answer, cell_ticks());
    if (e == NULL || e->kind != SYS_EVENT_CLOSED) {
        fail("the refusal this cell did not take was kept for it");
    }
    cell_event_done();
    SAY("gpudeaf: a client asked for a GPU stream twice on a Channel it took nothing from; the "
        "compositor answered an INFO all the same; taking at last, the client was given the gpu "
        "cell's grant, and the compositor's refusal was not kept\n");
    cell_exit(0);
}
