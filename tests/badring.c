/* tests/badring: a client that corrupts its ring's header (docs/m4.md 7,
 * acceptance 7): it is dropped by the compositor, told so, and the other
 * clients are untouched. It speaks the protocol of cell/scene.h without
 * the library, since the library never shows its ring. One box, a
 * present and its frame first, so that the drop is of a client that was
 * fine; then the magic overwritten and a present. Run beside tests/rects:
 *   ./run.sh compositor=0 gpu=3 frames=3 _build/apps/compositor.g.bin _build/tests/rects.bin
 * _build/tests/badring.bin _build/apps/gpu.g.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

static void fail(const char* what) {
    SAY("badring: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static uint32_t wait_reply(int64_t compositor) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)compositor || e->size < 4) {
        fail("an event that is not the compositor's message");
    }
    uint32_t kind;
    memcpy(&kind, e->payload, sizeof kind);
    cell_event_done();
    return kind;
}

static void send(int64_t compositor, uint32_t kind) {
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = kind;
    cell_msg_recv(compositor, 1);
    if (cell_msg_send(compositor, &m, sizeof m, NULL, 0, 0) != 0) {
        fail("a message to the compositor");
    }
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t compositor = (int64_t)boot->boot_cap;
    if (compositor == 0) {
        fail("no compositor: run with compositor=<cell>");
    }
    int64_t object = cell_mem_create(SCENE_RING_SIZE);
    if (object <= 0) {
        fail("MEM_CREATE");
    }
    volatile struct scene_ring* ring = cell_mem_map(object, NULL);
    if (ring == NULL) {
        fail("MEM_MAP");
    }
    ring->magic = SCENE_RING_MAGIC;
    ring->size = SCENE_RING_SIZE;
    ring->head = 0;
    struct scene_msg_client m;
    memset(&m, 0, sizeof m);
    m.kind = SCENE_MSG_RING;
    m.object.tag = 1;
    int64_t clone = cell_cap_clone(object, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (clone <= 0 || cell_msg_send(compositor, &m, sizeof m, &clone, 1, 0) != 0) {
        fail("the RING message");
    }
    /* One box, the record and its body written by hand. */
    uint8_t*            data = (uint8_t*)ring + sizeof *ring;
    struct scene_record r = {
        .size = (sizeof(struct scene_record) + sizeof(struct scene_node) + 15) & ~15u,
        .type = SCENE_RECORD_NODE_PUT,
        .seq = 1
    };
    struct scene_node n;
    memset(&n, 0, sizeof n);
    n.id = 1;
    n.kind = SCENE_NODE_BOX;
    n.x = 20;
    n.y = 20;
    n.w = 120;
    n.h = 120;
    n.color = 0x3C0039772A902A90ULL;
    memcpy(data, &r, sizeof r);
    memcpy(data + sizeof r, &n, sizeof n);
    __asm__ volatile("dmb ish" ::: "memory");
    ring->head = r.size;
    send(compositor, SCENE_MSG_PRESENT);
    if (wait_reply(compositor) != SCENE_MSG_FRAME) {
        fail("the first present was not shown");
    }
    SAY("badring: the rect was shown; now the header\n");
    ring->magic = 0;
    send(compositor, SCENE_MSG_PRESENT);
    if (wait_reply(compositor) != SCENE_MSG_REFUSED) {
        fail("not dropped");
    }
    SAY("badring: dropped as expected\n");
}
