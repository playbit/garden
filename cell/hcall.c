/* cell/hcall.c: the ring and the doorbell, and the runtime's C entry points.
 * Protocol in cell/sys.h; docs/project.md section 4 "Protocol".
 */
#include "cell/cell.h"

/* The ring and the doorbell are ABI constants, so nothing here needs
 * initialization: the fault path works from the first instruction of
 * _start. cell_init checks that the boot info sv wrote agrees. */
static volatile struct sys_ring* const  ring = (volatile struct sys_ring*)SYS_RING_IPA;
static volatile uint32_t* const         doorbell = (volatile uint32_t*)SYS_DOORBELL_IPA;
static volatile struct sys_event* const cq = (volatile struct sys_event*)SYS_CQ_IPA;

uint32_t cell_fault_depth;                       /* read by cell/vectors.S */
_Alignas(16) struct sys_fault cell_fault_record; /* written by cell/vectors.S */

extern uint8_t __binary_start[]; /* cell/cell.ld */

static uint32_t ring_next(uint32_t pos) {
    return (pos + 1 == SYS_RING_SLOT_COUNT) ? 0 : pos + 1;
}

/* The slots of pushed MSG_RECVs not yet served (cell_msg_recv): a refusal
 * other than SYS_E_CLOSED, which comes with its CLOSED event, is a bug in
 * the program and ends the cell, since nobody reads a pushed slot's
 * result. sv answers the WAIT of the same doorbell SYS_E_INVALID instead
 * of parking the cell, so the doorbell returns and the check below ends
 * the cell; a pull pushed by other means than cell_msg_recv ends it at
 * cell_wait's assertion of the WAIT's result instead. At most
 * SYS_CQ_ENTRIES pushed before a doorbell: a credit per CQ entry, the
 * runtime's own bound; a program pulling on more endpoints at once rings
 * in between (A7). */
static uint32_t pull_slots[SYS_CQ_ENTRIES];
static uint32_t pull_count;

static void ring_doorbell(void) {
    /* Every slot and head write reaches memory before the doorbell store. */
    __asm__ volatile("dmb ish" ::: "memory");
    /* A single-register store, the only form KVM can decode (cell/sys.h). It
     * traps synchronously; when execution resumes sv has drained the ring.
     * The exception discards younger speculative loads, so only a compiler
     * barrier is needed between this store and the loads of the results. */
    __asm__ volatile("str wzr, [%0]" : : "r"(doorbell) : "memory");
    for (uint32_t i = 0; i < pull_count; i++) { /* Bound: SYS_CQ_ENTRIES */
        int64_t r = ring->slots[pull_slots[i]].result;
        cell_assert(r >= 0 || r == SYS_E_CLOSED);
    }
    pull_count = 0;
}

/* Writes one slot at head and advances head past it. Returns the slot's
 * position. Rings first if the ring is full. */
static uint32_t ring_enqueue(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    uint32_t head = ring->head;
    uint32_t tail = ring->tail;
    cell_assert(head < SYS_RING_SLOT_COUNT);
    cell_assert(tail < SYS_RING_SLOT_COUNT);
    if (ring_next(head) == tail) { /* full: 1022 pending */
        ring_doorbell();
        cell_assert(ring->tail == head);
    }
    volatile struct sys_slot* s = &ring->slots[head];
    s->op = op;
    s->flags = 0;
    s->a = a;
    s->b = b;
    s->c = c;
    s->d = d;
    s->e = e;
    s->f = f;
    s->result = 0;
    ring->head = ring_next(head);
    return head;
}

int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    return hcall_flags(op, 0, a, b, c, d, e, f);
}

int64_t hcall_flags(
    uint32_t op,
    uint32_t flags,
    uint64_t a,
    uint64_t b,
    uint64_t c,
    uint64_t d,
    uint64_t e,
    uint64_t f) {
    uint32_t pos = ring_enqueue(op, a, b, c, d, e, f);
    ring->slots[pos].flags = flags; /* before the doorbell: sv reads the slot then */
    ring_doorbell();
    cell_assert(ring->tail == ring->head); /* sv drained everything */
    return ring->slots[pos].result;
}

void hcall_push(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    (void)ring_enqueue(op, a, b, c, d, e, f);
}

void hcall_flush(void) {
    if (ring->head == ring->tail) {
        return;
    }
    ring_doorbell();
    cell_assert(ring->tail == ring->head);
}

void cell_write(const void* p, uint64_t n) {
    if ((int64_t)(uintptr_t)p >= 0) { /* in RAM: the pointer is the IPA */
        int64_t r = hcall(SYS_OP_WRITE, (uint64_t)(uintptr_t)p, n, 0, 0, 0, 0);
        cell_assert(r == (int64_t)n);
        return;
    }
    /* In the high half, the heap or a space: sv takes IPAs in RAM only, so
     * the bytes go through a buffer here. Bound: n / sizeof bounce rounds. */
    static uint8_t bounce[SYS_PAGE_SIZE];
    const uint8_t* src = p;
    while (n > 0) {
        uint64_t k = n < sizeof bounce ? n : sizeof bounce;
        memcpy(bounce, src, k);
        int64_t r = hcall(SYS_OP_WRITE, (uint64_t)(uintptr_t)bounce, k, 0, 0, 0, 0);
        cell_assert(r == (int64_t)k);
        src += k;
        n -= k;
    }
}

_Noreturn void cell_exit(int64_t code) {
    (void)hcall(SYS_OP_EXIT, (uint64_t)code, 0, 0, 0, 0, 0);
    for (;;) {
        __asm__ volatile("wfi");
    }
}

int64_t cell_channel_create(
    uint64_t depth, uint32_t rights0, uint32_t rights1, int64_t* endpoint1) {
    return hcall(
        SYS_OP_CHANNEL_CREATE, (uint64_t)(uintptr_t)endpoint1, depth, rights0, rights1, 0, 0);
}

int64_t cell_msg_send(
    int64_t        endpoint,
    const void*    payload,
    uint64_t       size,
    const int64_t* handles,
    uint64_t       count,
    uint32_t       flags) {
    return hcall_flags(
        SYS_OP_MSG_SEND,
        flags,
        (uint64_t)endpoint,
        (uint64_t)(uintptr_t)payload,
        size,
        count == 0 ? 0 : (uint64_t)(uintptr_t)handles,
        count,
        0);
}

/* Two slots and one doorbell: sv serves them in order under its lock, so
 * the message is sent before the cell waits, and a WAIT after a refused
 * send completes at once with 0 (cell/sys.h, SYS_OP_WAIT). Both slots go
 * in the same doorbell or that rule would not see the send: slots pushed
 * before are flushed first when the ring has no room for two more. */
int64_t cell_msg_send_wait(
    int64_t        endpoint,
    const void*    payload,
    uint64_t       size,
    const int64_t* handles,
    uint64_t       count,
    uint32_t       flags) {
    uint32_t head = ring->head;
    uint32_t tail = ring->tail;
    cell_assert(head < SYS_RING_SLOT_COUNT);
    cell_assert(tail < SYS_RING_SLOT_COUNT);
    uint32_t pending = head >= tail ? head - tail : head + SYS_RING_SLOT_COUNT - tail;
    if (pending + 2 > SYS_RING_SLOT_COUNT - 1) {
        hcall_flush();
    }
    uint32_t send = ring_enqueue(
        SYS_OP_MSG_SEND,
        (uint64_t)endpoint,
        (uint64_t)(uintptr_t)payload,
        size,
        count == 0 ? 0 : (uint64_t)(uintptr_t)handles,
        count,
        0);
    ring->slots[send].flags = flags; /* before the doorbell: sv reads the slot then */
    uint32_t wait = ring_enqueue(SYS_OP_WAIT, 0, 0, 0, 0, 0, 0);
    ring_doorbell();
    cell_assert(ring->tail == ring->head); /* sv drained everything */
    int64_t sent = ring->slots[send].result;
    int64_t unread = ring->slots[wait].result;
    cell_assert(sent < 0 ? unread >= 0 : unread > 0); /* it waited unless this send was refused */
    return sent;
}

void cell_msg_recv(int64_t endpoint, uint64_t credits) {
    cell_assert(pull_count < SYS_CQ_ENTRIES);
    uint32_t pos = ring_enqueue(SYS_OP_MSG_RECV, (uint64_t)endpoint, credits, 0, 0, 0, 0);
    pull_slots[pull_count++] = pos;
}

int64_t cell_cap_clone(int64_t handle, uint32_t rights) {
    return hcall(SYS_OP_CAP_CLONE, (uint64_t)handle, rights, 0, 0, 0, 0);
}

int64_t cell_cap_drop(int64_t handle) {
    return hcall(SYS_OP_CAP_DROP, (uint64_t)handle, 0, 0, 0, 0, 0);
}

int64_t cell_spawn(
    uint64_t entry, const void* payload, uint64_t size, const int64_t* handles, uint64_t count) {
    return hcall(
        SYS_OP_SPAWN,
        entry,
        (uint64_t)(uintptr_t)payload,
        size,
        count == 0 ? 0 : (uint64_t)(uintptr_t)handles,
        count,
        0);
}

int64_t cell_pause(int64_t handle, uint64_t index, uint64_t how) {
    return hcall(SYS_OP_CELL_PAUSE, (uint64_t)handle, index, how, 0, 0, 0);
}

/* sv may append an event while the cell runs (cell/sys.h, "Protocol";
 * docs/m3.md 2): it writes the entry, then publishes cq_head, and the load
 * barrier here keeps every read of the entry after the read of the
 * counter. */
const struct sys_event* cell_event_next(void) {
    cell_sync_idle(); /* a batch deferred while the writer was open (docs/kvr.md 5) */
    for (;;) {        /* Bound: the queue's entries, one taken a turn */
        uint32_t head = ring->cq_head;
        uint32_t tail = ring->cq_tail;
        cell_assert(head - tail <= SYS_CQ_ENTRIES);
        if (head == tail) {
            return NULL;
        }
        __asm__ volatile("dmb ishld" ::: "memory");
        const struct sys_event* e = (const struct sys_event*)&cq[tail % SYS_CQ_ENTRIES];
        if (cell_sync_event(e) != 2) {
            return e;
        }
        cell_event_done(); /* the runtime's alone: the program never sees it */
    }
}

const struct sys_event* cell_event_peek(uint32_t k) {
    uint32_t head = ring->cq_head;
    uint32_t tail = ring->cq_tail;
    cell_assert(head - tail <= SYS_CQ_ENTRIES);
    if (k >= head - tail) {
        return NULL;
    }
    __asm__ volatile("dmb ishld" ::: "memory"); /* the entry is read after the head said so */
    return (const struct sys_event*)&cq[(tail + k) % SYS_CQ_ENTRIES];
}

/* The reads of the entry are done before sv may write its page again. */
void cell_event_done(void) {
    cell_assert(ring->cq_head != ring->cq_tail);
    __asm__ volatile("dmb ish" ::: "memory");
    ring->cq_tail = ring->cq_tail + 1;
}

/* The k entries before the k-th each move one page toward the newest,
 * newest first, so that each is read before it is written over, and the
 * oldest page is released: the k-th is gone, the rest in their order.
 * The pages moved between are the unread ones, [cq_tail, cq_head), which
 * are the cell's and which sv writes only once released (cell/sys.h,
 * "Protocol"); cell_event_done's barrier puts the moves before the
 * release. Only the header and the payload's size are copied. */
void cell_event_remove(uint32_t k) {
    uint32_t head = ring->cq_head;
    uint32_t tail = ring->cq_tail;
    cell_assert(head - tail <= SYS_CQ_ENTRIES && k < head - tail);
    __asm__ volatile("dmb ishld" ::: "memory"); /* the entries are read after the head said so */
    for (uint32_t j = k; j > 0; j--) {          /* Bound: k < SYS_CQ_ENTRIES */
        struct sys_event*       to = (struct sys_event*)&cq[(tail + j) % SYS_CQ_ENTRIES];
        const struct sys_event* from =
            (const struct sys_event*)&cq[(tail + j - 1) % SYS_CQ_ENTRIES];
        uint32_t size = from->size;
        cell_assert(size <= SYS_MSG_MAX);
        memcpy(to, from, offsetof(struct sys_event, payload) + size);
    }
    cell_event_done();
}

/* sv completes a WAIT with an event to show, or with 0 when the program
 * pushed a MSG_SEND into this doorbell and it was refused (cell/sys.h,
 * SYS_OP_WAIT): the caller's to tell apart. A refused pull pushed by other
 * means than cell_msg_recv is SYS_E_INVALID and ends the cell here. */
int64_t cell_wait(void) {
    int64_t n = hcall(SYS_OP_WAIT, 0, 0, 0, 0, 0, 0);
    cell_assert(n >= 0);
    return n;
}

const struct sys_event* cell_event_wait(void) {
    /* Bound: a WAIT completes with an event, which the runtime may take,
     * or once with 0 behind a refused send the program pushed, after which
     * the next doorbell is the WAIT's alone. */
    for (;;) {
        const struct sys_event* e = cell_event_next();
        if (e != NULL) {
            return e;
        }
        (void)cell_wait();
    }
}

uint64_t cell_time(void) {
    int64_t r = hcall(SYS_OP_TIME, 0, 0, 0, 0, 0, 0);
    cell_assert(r > 0);
    return (uint64_t)r;
}

uint64_t cell_time_zone(struct sys_zone* zone) {
    int64_t r = hcall(SYS_OP_TIME, (uint64_t)(uintptr_t)zone, 0, 0, 0, 0, 0);
    cell_assert(r > 0);
    return (uint64_t)r;
}

uint64_t cell_ticks(void) {
    uint64_t v;
    __asm__ volatile("isb\n\tmrs %0, cntvct_el0" : "=r"(v) : : "memory");
    return v;
}

uint64_t cell_ticks_per_second(void) {
    uint64_t v;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(v));
    return v;
}

/* Called from cell/start.S once the MMU is on. .bss is zero because the
 * RAM was when sv gave it (cell/sys.h, SYS_CELL_RAM_SIZE); the checks pair
 * with what sv wrote before boot (sv/main.c). */
void cell_init(const struct sys_boot_info* boot) {
    cell_assert((uint64_t)(uintptr_t)boot == SYS_BOOT_INFO_IPA);
    cell_assert(boot->magic == SYS_BOOT_MAGIC);
    cell_assert(boot->ram_ipa == SYS_CELL_RAM_IPA);
    cell_assert(boot->ram_size == SYS_CELL_RAM_SIZE);
    cell_assert(boot->ring_ipa == SYS_RING_IPA);
    cell_assert(boot->ring_size == SYS_RING_SIZE);
    cell_assert(boot->doorbell_ipa == SYS_DOORBELL_IPA);
    cell_assert((boot->flags & ~(uint64_t)SYS_CELL_DISCARD) == 0); /* sv's write_boot_state */
    cell_assert(ring->magic == SYS_RING_MAGIC);
    cell_assert(ring->slot_count == SYS_RING_SLOT_COUNT);
    cell_assert(ring->head == 0);
    cell_assert(ring->tail == 0);
    /* Events may already be waiting: a peer can send before this cell's
     * first instruction. Nothing has been released yet. */
    cell_assert(ring->cq_tail == 0);
    cell_assert(ring->cq_head <= SYS_CQ_ENTRIES);
    cell_assert((uint64_t)(uintptr_t)__binary_start == SYS_CELL_RAM_IPA); /* link address */
    cell_stack_init();                   /* the page pool, before any stack is touched */
    cell_heap_init((int64_t)boot->heap); /* the heap at SYS_HEAP_VA before cell_main */
    cell_store_init(
        (int64_t)boot->store, boot->identity); /* the handle only: mapped at the first cell_store */
    cell_sync_init((int64_t)boot->sync);
}

/* Decision: weak and 0, as cell_stack_count is (cell/stack.c), so that a C
 * app defines nothing and its start ends at cell_init; the C the compiler
 * emits defines it 1 and rings STARTED itself. */
__attribute__((weak)) const uint32_t cell_starts_itself = 0;

/* Called from cell/start.S once cell_init is done, or from the program's
 * cell_main once its own start is (cell_starts_itself): STARTED with a
 * doorbell of its own, so that sv hears it before the program's entry
 * runs, and the holder of the cell's Cell handle with it (cell/sys.h,
 * SYS_OP_STARTED). What ends the cell before this ends it in its start. */
void cell_started(void) {
    int64_t r = hcall(SYS_OP_STARTED, 0, 0, 0, 0, 0, 0);
    cell_assert(r == 0);
}

/* Called from cell/vectors.S with the record filled in. */
_Noreturn void cell_fault(const struct sys_fault* fault) {
    cell_fault_depth = 1;
    cell_stack_refused(fault); /* a unit of RAM sv refused a stack: which, and where */
    (void)hcall(
        SYS_OP_PANIC, (uint64_t)(uintptr_t)fault, 0, 0, 0, 0, 0); /* sv terminates the cell */
    for (;;) {
        __asm__ volatile("wfi");
    }
}
