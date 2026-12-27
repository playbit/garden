/* cell/hcall.c: the ring and the doorbell, and the runtime's C entry points.
 * Protocol in cell/sys.h; docs/project.md section 4 "Protocol".
 */
#include "cell/cell.h"
#include "cell/task.h"
#include "lib/sha256.h"

/* The ring and the doorbell are ABI constants, so nothing here needs
 * initialization: the fault path works from the first instruction of
 * _start. cell_init checks that the boot info Bedrock wrote agrees. */
static volatile struct sys_ring* const  ring = (volatile struct sys_ring*)SYS_RING_IPA;
static volatile struct sys_event* const cq = (volatile struct sys_event*)SYS_CQ_IPA;

extern uint8_t __binary_start[]; /* cell/cell.ld */

static uint32_t ring_next(uint32_t pos) {
    return (pos + 1 == SYS_RING_SLOT_COUNT) ? 0 : pos + 1;
}

/* The slots of pushed MSG_RECVs not yet served (cell_msg_recv): a refusal
 * other than SYS_E_CLOSED, which comes with its CLOSED event, is a bug in
 * the program and ends the cell, since nobody reads a pushed slot's
 * result. Bedrock answers the WAIT of the same doorbell SYS_E_INVALID instead
 * of parking the cell, so the doorbell returns and the check below ends
 * the cell; a pull pushed by other means than cell_msg_recv ends it at
 * cell_wait's assertion of the WAIT's result instead. At most
 * SYS_CQ_ENTRIES pushed before a doorbell: a credit per CQ entry, the
 * runtime's own bound; a program pulling on more endpoints at once rings
 * in between (A7). */
static uint32_t pull_slots[SYS_CQ_ENTRIES];
static uint32_t pull_count;

void cell_ring_doorbell(void) {
    __asm__ volatile("dmb ish" ::: "memory");
    task_doorbell();
    __asm__ volatile("dmb ish" ::: "memory");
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
    if (ring_next(head) == tail) { /* full */
        cell_ring_doorbell();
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

int64_t hcall_fault(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    volatile struct sys_slot* slot = (volatile struct sys_slot*)SYS_FAULT_SLOT_IPA;
    *slot = (struct sys_slot){ .op = op, .a = a, .b = b, .c = c, .d = d, .e = e, .f = f };
    __asm__ volatile("dmb ish" ::: "memory");
    task_fault_call();
    __asm__ volatile("dmb ishld" ::: "memory");
    return slot->result;
}

volatile _Bool cell_handling_fault;

int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    if (cell_handling_fault) {
        return hcall_fault(op, a, b, c, d, e, f);
    }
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
    ring->slots[pos].flags = flags; /* before the doorbell: Bedrock reads the slot then */
    cell_ring_doorbell();
    cell_assert(ring->tail == ring->head); /* Bedrock drained everything */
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
    cell_ring_doorbell();
    cell_assert(ring->tail == ring->head);
}

void cell_write(const void* p, uint64_t n) {
    if ((uintptr_t)p >= SYS_CELL_RAM_IPA && (uintptr_t)p < SYS_CELL_RAM_END
        && n <= SYS_CELL_RAM_END - (uintptr_t)p)
    {
        const uint8_t* src = p;
        do {
            uint64_t k = n < SYS_WRITE_MAX ? n : SYS_WRITE_MAX;
            int64_t  r = hcall(SYS_OP_WRITE, (uint64_t)(uintptr_t)src, k, 0, 0, 0, 0);
            cell_assert(r == (int64_t)k);
            src += k;
            n -= k;
        } while (n > 0);
        return;
    }
    /* The heap, a data stack or the launcher's signal stack passes through
     * cell RAM, the only range Bedrock accepts for WRITE. */
    static uint8_t bounce[SYS_WRITE_MAX];
    const uint8_t* src = p;
    while (n > 0) {
        uint64_t k = n < SYS_WRITE_MAX ? n : SYS_WRITE_MAX;
        memcpy(bounce, src, k);
        int64_t r = hcall(SYS_OP_WRITE, (uint64_t)(uintptr_t)bounce, k, 0, 0, 0, 0);
        cell_assert(r == (int64_t)k);
        src += k;
        n -= k;
    }
}

_Noreturn void cell_exit(int64_t code) {
    (void)hcall(SYS_OP_EXIT, (uint64_t)code, 0, 0, 0, 0, 0);
    __builtin_trap();
}

int64_t cell_channel_create(
    uint64_t depth, uint32_t rights0, uint32_t rights1, int64_t* endpoint1) {
    return hcall(
        SYS_OP_CHANNEL_CREATE, (uint64_t)(uintptr_t)endpoint1, depth, rights0, rights1, 0, 0);
}

/* The simple send/spawn entry points move each handle with all its rights. */
static void move_handles(struct sys_attachment* out, const int64_t* handles, uint64_t count) {
    for (uint64_t i = 0; i < count; i++) { /* callers checked SYS_MSG_CAPS */
        out[i] = (struct sys_attachment){ (uint64_t)handles[i], SYS_RIGHT_SAME, SYS_CAP_MOVE };
    }
}

int64_t cell_msg_send_attached(
    int64_t                      endpoint,
    const void*                  payload,
    uint64_t                     size,
    const struct sys_attachment* handles,
    uint64_t                     count,
    uint32_t                     flags) {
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

int64_t cell_msg_send(
    int64_t        endpoint,
    const void*    payload,
    uint64_t       size,
    const int64_t* handles,
    uint64_t       count,
    uint32_t       flags) {
    if (count > SYS_MSG_CAPS || (handles == NULL && count != 0)) {
        return SYS_E_INVALID;
    }
    struct sys_attachment caps[SYS_MSG_CAPS];
    move_handles(caps, handles, count);
    return cell_msg_send_attached(endpoint, payload, size, caps, count, flags);
}

/* Two slots and one doorbell: Bedrock serves them in order under its lock, so
 * the message is sent before the cell waits, and a WAIT after a refused
 * send completes at once with 0 (cell/sys.h, SYS_OP_WAIT). Both slots go
 * in the same doorbell or that rule would not see the send: slots pushed
 * before are flushed first when the ring has no room for two more, or
 * three with pull, a MSG_RECV of one credit between the two with
 * SYS_RECV_IF_SENT, skipped after refusal or a pending send, and
 * checked as a pushed pull is (cell_ring_doorbell). */
int64_t cell_msg_send_pull_wait(
    int64_t                      endpoint,
    const void*                  payload,
    uint64_t                     size,
    const struct sys_attachment* caps,
    uint64_t                     count,
    uint32_t                     flags,
    int64_t                      pull,
    uint64_t                     until) {
    cell_stack_offer_free();
    cell_assert(count <= SYS_MSG_CAPS && (caps != NULL || count == 0));
    uint32_t head = ring->head;
    uint32_t tail = ring->tail;
    cell_assert(head < SYS_RING_SLOT_COUNT);
    cell_assert(tail < SYS_RING_SLOT_COUNT);
    uint32_t pending = head >= tail ? head - tail : head + SYS_RING_SLOT_COUNT - tail;
    uint32_t slots = pull != 0 ? 3 : 2;
    if (pending + slots > SYS_RING_SLOT_COUNT - 1 || (pull != 0 && pull_count == SYS_CQ_ENTRIES)) {
        hcall_flush();
    }
    uint32_t send = ring_enqueue(
        SYS_OP_MSG_SEND,
        (uint64_t)endpoint,
        (uint64_t)(uintptr_t)payload,
        size,
        count == 0 ? 0 : (uint64_t)(uintptr_t)caps,
        count,
        0);
    ring->slots[send].flags = flags; /* before the doorbell: Bedrock reads the slot then */
    if (pull != 0) {
        uint32_t pos = ring_enqueue(SYS_OP_MSG_RECV, (uint64_t)pull, 1, 0, 0, 0, 0);
        ring->slots[pos].flags = SYS_RECV_IF_SENT;
        pull_slots[pull_count++] = pos;
    }
    uint32_t wait = ring_enqueue(SYS_OP_WAIT, until, 0, 0, 0, 0, 0);
    cell_ring_doorbell();
    cell_assert(ring->tail == ring->head); /* Bedrock drained everything */
    int64_t sent = ring->slots[send].result;
    int64_t unread = ring->slots[wait].result;
    /* It waited for an event unless this send was refused or the deadline came first. */
    cell_assert(sent < 0 || until != 0 ? unread >= 0 : unread > 0);
    /* Only sent == 0 issues the requested pull. Its own result can
     * also be zero when the reply has already reached the CQ. */
    return sent;
}

int64_t cell_msg_send_wait(
    int64_t        endpoint,
    const void*    payload,
    uint64_t       size,
    const int64_t* handles,
    uint64_t       count,
    uint32_t       flags) {
    if (count > SYS_MSG_CAPS || (handles == NULL && count != 0)) {
        return SYS_E_INVALID;
    }
    struct sys_attachment caps[SYS_MSG_CAPS];
    move_handles(caps, handles, count);
    return cell_msg_send_pull_wait(endpoint, payload, size, caps, count, flags, 0, 0);
}

void cell_msg_recv(int64_t endpoint, uint64_t credits) {
    if (pull_count == SYS_CQ_ENTRIES)
        hcall_flush();
    uint32_t pos = ring_enqueue(SYS_OP_MSG_RECV, (uint64_t)endpoint, credits, 0, 0, 0, 0);
    pull_slots[pull_count++] = pos;
}

int64_t cell_cap_clone(int64_t handle, uint32_t rights) {
    return hcall(SYS_OP_CAP_CLONE, (uint64_t)handle, rights, 0, 0, 0, 0);
}

int64_t cell_cap_drop(int64_t handle) {
    if (handle < 0) {
        return 0; /* a refused capability's place in an event (cell/sys.h, SYS_EVENT_MESSAGE) */
    }
    return hcall(SYS_OP_CAP_DROP, (uint64_t)handle, 0, 0, 0, 0, 0);
}

int64_t cell_fork(
    uint64_t entry, const void* payload, uint64_t size, const int64_t* handles, uint64_t count) {
    if (count > SYS_MSG_CAPS || (handles == NULL && count != 0)) {
        return SYS_E_INVALID;
    }
    struct sys_attachment caps[SYS_MSG_CAPS];
    move_handles(caps, handles, count);
    return cell_fork_attached(entry, payload, size, caps, count, NULL);
}

int64_t cell_fork_attached(
    uint64_t                     entry,
    const void*                  payload,
    uint64_t                     size,
    const struct sys_attachment* handles,
    uint64_t                     count,
    const char*                  word) {
    return hcall(
        SYS_OP_CELL_FORK,
        entry,
        (uint64_t)(uintptr_t)payload,
        size,
        count == 0 ? 0 : (uint64_t)(uintptr_t)handles,
        count,
        (uint64_t)(uintptr_t)word);
}

int64_t cell_spawn(
    const struct sys_program_key* key,
    const char*                   word,
    const void*                   names,
    uint64_t                      count,
    int64_t                       endpoint,
    uint32_t                      rights) {
    /* Static: Bedrock reads the struct in RAM and writes its out fields there,
     * and a caller's stack may be a window outside it (lang/crtbedrock). */
    static struct sys_cell_spawn a;
    memset(&a, 0, sizeof a);
    memcpy(&a.key, key, sizeof a.key);
    static const uint64_t        slot = 0;
    static struct sys_attachment cap;
    cap = (struct sys_attachment){ .handle = (uint64_t)endpoint, .rights = rights };
    a.payload = (uintptr_t)&slot;
    a.bytes = sizeof slot;
    a.caps = (uintptr_t)&cap;
    a.ncaps = 1;
    a.names = (uint64_t)(uintptr_t)names;
    a.names_count = count;
    a.slot = SYS_CELL_ANY;
    /* A word past the limit keeps no NUL within it, which Bedrock refuses. */
    for (uint32_t i = 0; word != NULL && word[i] != 0 && i < SYS_SPAWN_WORD_MAX; i++) {
        a.name[i] = word[i]; /* Bound: SYS_SPAWN_WORD_MAX */
    }
    return hcall(SYS_OP_CELL_SPAWN, (uint64_t)(uintptr_t)&a, sizeof a, 0, 0, 0, 0);
}

int64_t cell_start_label(struct sys_cell_spawn* a, const void* label, uint64_t len) {
    if (!len || len >= sizeof a->name)
        return SYS_E_INVALID;
    memcpy(a->name, label, len);
    for (uint32_t i = 0; i < len; i++)
        if (!a->name[i])
            return SYS_E_INVALID;
    a->name[len] = 0;
    /* The original chain in bedrock/space.c includes the NUL of the salt. */
    static const char salt[] = "garden table root";
    struct sha256     key;
    uint8_t           digest[SHA256_SIZE];
    sha256_init(&key);
    sha256_update(&key, salt, sizeof salt);
    sha256_update(&key, a->name, len);
    sha256_final(&key, digest);
    memcpy(a->spawn_root, digest, sizeof a->spawn_root);
    return 0;
}

int64_t cell_start_spaces(
    int64_t     instance,
    const void* label,
    uint64_t    len,
    uint32_t    kind,
    int64_t*    heap,
    int64_t*    store) {
    static char name[SYS_BOOT_PATH_MAX]; /* A G slice may be outside cell RAM. */
    if (!len || len >= sizeof name)
        return SYS_E_INVALID;
    uint64_t address = (uintptr_t)name;
    uint32_t heap_kind = SYS_SPACE_OPEN_HEAP;
    if (kind == SYS_SPACE_OPEN_TEMPORARY) {
        heap_kind = kind;
        address = len = 0;
    } else {
        memcpy(name, label, len);
    }
    int64_t h = hcall(SYS_OP_SPACE_OPEN, instance, address, len, heap_kind, 0, 0);
    if (h < 0)
        return h;
    int64_t s = hcall(SYS_OP_SPACE_OPEN, instance, address, len, kind, 0, 0);
    if (s < 0) {
        cell_assert(cell_cap_drop(h) == 0);
        return s;
    }
    *heap = h;
    *store = s;
    return 0;
}

int64_t cell_pause(int64_t handle, uint64_t index, uint64_t how) {
    return hcall(SYS_OP_CELL_PAUSE, (uint64_t)handle, index, how, 0, 0, 0);
}

/* Bedrock may append an event while the cell runs (cell/sys.h, "Protocol";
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

/* The reads of the entry are done before Bedrock may write its page again. */
void cell_event_done(void) {
    cell_assert(ring->cq_head != ring->cq_tail);
    __asm__ volatile("dmb ish" ::: "memory");
    ring->cq_tail = ring->cq_tail + 1;
}

/* The k entries before the k-th each move one page toward the newest,
 * newest first, so that each is read before it is written over, and the
 * oldest page is released: the k-th is gone, the rest in their order.
 * The pages moved between are the unread ones, [cq_tail, cq_head), which
 * are the cell's and which Bedrock writes only once released (cell/sys.h,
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

/* Bedrock completes a WAIT with an event to show, or with 0 when the program
 * pushed a MSG_SEND into this doorbell and it was refused (cell/sys.h,
 * SYS_OP_WAIT): the caller's to tell apart. A refused pull pushed by other
 * means than cell_msg_recv is SYS_E_INVALID and ends the cell here. */
int64_t cell_wait(void) {
    cell_stack_offer_free();
    int64_t n = hcall(SYS_OP_WAIT, 0, 0, 0, 0, 0, 0);
    cell_assert(n >= 0);
    return n;
}

int64_t cell_wait_until(uint64_t deadline) {
    cell_stack_offer_free();
    cell_assert(deadline != 0); /* 0 is no deadline: cell_wait */
    int64_t n = hcall(SYS_OP_WAIT, deadline, 0, 0, 0, 0, 0);
    cell_assert(n >= 0);
    return n;
}

/* Bedrock stops the drain at WAIT and resumes there before serving CLOCK.
 * If only one slot was free, ring_enqueue rings between them. CLOCK still
 * occupies the next slot, so the WAIT result is intact in either case. */
int64_t cell_wait_clock(uint64_t deadline) {
    cell_stack_offer_free();
    cell_assert(deadline != 0 && !cell_handling_fault);
    uint32_t wait = ring_enqueue(SYS_OP_WAIT, deadline, 0, 0, 0, 0, 0);
    int64_t  now = hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    cell_assert(ring->slots[wait].result >= 0 && now >= 0);
    return now;
}

uint32_t cell_event_head(void) {
    return ring->cq_head;
}

int64_t cell_wait_after(uint32_t head, uint64_t deadline) {
    cell_stack_offer_free();
    int64_t n = hcall(SYS_OP_WAIT, deadline, (uint64_t)head + 1, 0, 0, 0, 0);
    cell_assert(n >= 0 || n == SYS_E_FULL);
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

/* Called from cell/start.S after the launcher entered the app. .bss is zero because the
 * RAM was when Bedrock gave it (cell/sys.h, SYS_CELL_RAM_SIZE); the checks pair
 * with what Bedrock wrote before boot (bedrock/main.c). */
void cell_init(const struct sys_boot_info* boot) {
    cell_assert((uint64_t)(uintptr_t)boot == SYS_BOOT_INFO_IPA);
    cell_assert(boot->magic == SYS_BOOT_MAGIC);
    cell_assert(boot->ram_ipa == SYS_CELL_RAM_IPA);
    cell_assert(boot->ram_size == SYS_CELL_RAM_SIZE);
    cell_assert(boot->ring_ipa == SYS_RING_IPA);
    cell_assert(boot->ring_size == SYS_RING_SIZE);
    cell_assert((boot->flags & ~(uint64_t)SYS_CELL_DISCARD) == 0); /* Bedrock's write_boot_state */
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
 * emits defines it 1 and rings CELL_READY itself. */
__attribute__((weak)) const uint32_t cell_starts_itself = 0;

/* Called from cell/start.S once cell_init is done, or from the program's
 * cell_main once its own start is (cell_starts_itself): CELL_READY with a
 * doorbell of its own, so that Bedrock hears it before the program's entry
 * runs, and the holder of the cell's Cell handle with it (cell/sys.h,
 * SYS_OP_CELL_READY). What ends the cell before this ends it in its start. */
void cell_ready(void) {
    int64_t r = hcall(SYS_OP_CELL_READY, 0, 0, 0, 0, 0, 0);
    cell_assert(r == 0);
}

/* Arm ARM, ESR_EL1, "ISS encoding for an exception from a Data Abort".
 * Only translation, access flag and permission faults at levels 0..3 in
 * Garden's 48-bit address space can be resolved by granting a mapping. An
 * alignment fault in already committed RAM must take the record path.
 * An access flag fault reaches the cell only for an access its grant does
 * not allow, as a permission fault does: Linux sets a clear flag itself
 * where the mapping allows the access, and signals the fault where it
 * does not (arch/arm64/mm/fault.c, do_page_fault). A store into a clean
 * block's read-only grant (bedrock/space.c, window_update) reports one when
 * its page's entry is old, esr 0x9200004b. Garden's Linux kernel leaves the
 * flag to software (no ARM64_HW_AFDBM) and makes old every page that
 * compaction moves (no SWAP, so a migration entry keeps no young bit),
 * as it moves most of them during a large read of the store. A store
 * into the binary's shared code (cell/sys.h, SYS_BINARY_SHARED) reports
 * either, by whether its page is old: Bedrock refuses both alike, by address
 * and direction (bedrock/cell.c, ram_access), and the cell ends with its fault
 * record. */
static int resolve_fault(const struct sys_fault* fault) {
    uint64_t at = fault->far;
    uint32_t ec = (uint32_t)(fault->esr >> 26) & 0x3f;
    uint32_t fsc_type = (uint32_t)fault->esr & 0x3c; /* DFSC without the two level bits */
    if (ec == 0x24 && (fsc_type == 0x04 || fsc_type == 0x08 || fsc_type == 0x0c)) {
        uint32_t write = (uint32_t)((fault->esr >> 6) & 1);
        uint64_t off = at - SYS_DATA_STACK_VA;
        if (off / SYS_DATA_STACK_STRIDE < cell_stack_count
            && off % SYS_DATA_STACK_STRIDE < SYS_DATA_STACK_SIZE)
        {
            return cell_stack_fault(at) == 0;
        } else if (at - SYS_SPACE_VA < SYS_SPACE_SLOTS * SYS_BLOCK_SIZE) {
            return cell_space_fault(at, write) == 0;
        } else if (at - SYS_EXTENT_VA < SYS_EXTENT_BLOCKS * SYS_BLOCK_SIZE) {
            return cell_extent_fault(at, write) == 0;
        } else if (
            (at - SYS_CELL_RAM_IPA < SYS_CELL_RAM_SIZE
             || at - SYS_HEAP_VA < SYS_HEAP_BLOCKS_MAX * SYS_BLOCK_SIZE)
            && task_page_fault(at, write))
        {
            return 1;
        }
    }
    return 0;
}

void cell_handle_fault(const struct sys_fault* fault) {
    _Bool interrupted_fault = cell_handling_fault;
    cell_handling_fault = 1;
    if (resolve_fault(fault)) {
        cell_handling_fault = interrupted_fault;
        return;
    }
    static struct sys_fault saved;
    saved = *fault;
    (void)hcall(SYS_OP_PANIC, (uint64_t)(uintptr_t)&saved, 0, 0, 0, 0, 0);
    __builtin_trap();
}
